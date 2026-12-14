mod spiti_commands;

use std::{
    env,
    fs::{self, File},
    io::{Read, Write, stdin, stdout},
    os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt},
    path::{Path, PathBuf},
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use notes_kind2::{
    control_socket::ControlRequest,
    live_edit::{EditAfter, EditBase, EditItem, EditRequest, EditSession, sha256_hex},
};
use notes_peer::{LocalNotes, group::label};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    net::UnixStream,
    signal::unix::{SignalKind, signal},
    time::timeout,
};
use uuid::Uuid;

const DEFAULT_PEER_SOCKET: &str = "/run/spiti/peer.sock";
const MAX_STDIN_BYTES: u64 = 4 * 1024 * 1024;

const USAGE: &str = "Usage:
  spiti group create GROUP --display-name CREATOR
  spiti group invite GROUP --name RECIPIENT
  spiti group serve GROUP
  spiti [--socket PATH] groups [--json]
  spiti [--socket PATH] --group NAME_OR_UUID search [--text TEXT] [--view FILE|-] [--as-member UUID] [--time-zone IANA_ZONE]
  spiti [--socket PATH] --group NAME_OR_UUID edit --manifest FILE [--dry-run]
  spiti [--socket PATH] --group NAME_OR_UUID properties list|get|create|update|delete ...
  spiti [--socket PATH] list [PREFIX] [--json]
  spiti [--socket PATH] read PATH [--json]
  spiti [--socket PATH] edit --json
  spiti [--socket PATH] edit PATH (--replace-file FILE [--base-sha256 HEX] | --append TEXT | --create --content-file FILE)

Set SPITI_STATE_DIR for group storage, SPITI_PEER_SOCKET for the live peer socket,
and SPITI_SESSION_ID / SPITI_SESSION_TITLE for agent session attribution.";

#[tokio::main(flavor = "current_thread")]
async fn main() {
    if let Err(error) = run().await {
        eprintln!("spiti: {error:#}");
        std::process::exit(1);
    }
}

async fn run() -> Result<()> {
    let raw_args = env::args_os()
        .skip(1)
        .map(|arg| arg.into_string().ok().context("arguments must be UTF-8"))
        .collect::<Result<Vec<_>>>()?;

    // Extract optional global --socket PATH before dispatching subcommands.
    let mut socket_override: Option<PathBuf> = None;
    let mut selected_group: Option<String> = None;
    let mut args = Vec::with_capacity(raw_args.len());
    let mut i = 0;
    while i < raw_args.len() {
        if raw_args[i] == "--socket" {
            let value = raw_args
                .get(i + 1)
                .context("--socket requires a path argument")?;
            socket_override = Some(PathBuf::from(value));
            i += 2;
        } else if raw_args[i] == "--group" {
            let value = raw_args
                .get(i + 1)
                .context("--group requires a name or UUID")?;
            ensure!(
                selected_group.replace(value.clone()).is_none(),
                "--group may only be specified once"
            );
            i += 2;
        } else {
            args.push(raw_args[i].clone());
            i += 1;
        }
    }

    let help = |arg: &String| matches!(arg.as_str(), "--help" | "-h");
    let show_help = match args.as_slice() {
        [] => true,
        [arg] => help(arg),
        [sub, arg]
            if matches!(
                sub.as_str(),
                "group" | "groups" | "properties" | "list" | "read" | "edit" | "search"
            ) =>
        {
            help(arg)
        }
        [group, action, arg] => {
            group == "group"
                && matches!(action.as_str(), "create" | "invite" | "serve")
                && help(arg)
        }
        _ => false,
    };
    if show_help {
        if args.first().is_some_and(|arg| arg == "properties") {
            println!("{}", spiti_commands::PROPERTY_USAGE);
        } else {
            println!("{USAGE}");
        }
        return Ok(());
    }

    if let [command, rest @ ..] = args.as_slice() {
        let socket = resolve_socket(socket_override.clone());
        if command == "groups" {
            ensure!(
                selected_group.is_none(),
                "groups lists the configured socket; omit --group"
            );
            return spiti_commands::groups(&socket, rest).await;
        }
        if command == "search" {
            let group = selected_group
                .as_deref()
                .context("specify --group NAME_OR_UUID")?;
            return spiti_commands::search(&socket, group, rest).await;
        }
        if command == "properties"
            || (command == "edit" && rest.first().is_some_and(|arg| arg == "--manifest"))
        {
            let group = selected_group
                .as_deref()
                .context("specify --group NAME_OR_UUID")?;
            return spiti_commands::guarded(&socket, group, command, rest).await;
        }
    }
    ensure!(
        selected_group.is_none(),
        "--group is supported by search, edit --manifest, and properties"
    );
    match args.first().map(String::as_str) {
        Some("group") => run_group(&args).await,
        Some("list") => run_list(resolve_socket(socket_override), &args[1..]).await,
        Some("read") => run_read(resolve_socket(socket_override), &args[1..]).await,
        Some("edit") => run_edit(resolve_socket(socket_override), &args[1..]).await,
        _ => bail!("{USAGE}"),
    }
}

fn resolve_socket(override_path: Option<PathBuf>) -> PathBuf {
    override_path
        .or_else(|| env::var_os("SPITI_PEER_SOCKET").map(PathBuf::from))
        .unwrap_or_else(|| PathBuf::from(DEFAULT_PEER_SOCKET))
}

fn env_session() -> Option<EditSession> {
    let id = env::var("SPITI_SESSION_ID").ok()?;
    let trimmed = id.trim().to_owned();
    if trimmed.is_empty() {
        return None;
    }
    let title = env::var("SPITI_SESSION_TITLE")
        .ok()
        .map(|t| t.trim().to_owned())
        .filter(|t| !t.is_empty());
    Some(EditSession { id: trimmed, title })
}

async fn send_rpc(socket: &Path, request: &ControlRequest) -> Result<serde_json::Value> {
    let mut stream = UnixStream::connect(socket).await.with_context(|| {
        format!(
            "could not connect to Spiti peer socket {}",
            socket.display()
        )
    })?;
    let mut payload = serde_json::to_vec(request)?;
    payload.push(b'\n');
    stream.write_all(&payload).await?;
    stream.flush().await?;

    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    let n = reader.read_line(&mut line).await?;
    ensure!(n > 0, "empty response from Spiti peer socket");
    let value: serde_json::Value = serde_json::from_str(&line)?;
    if value.get("ok").and_then(|v| v.as_bool()) == Some(false) {
        let code = value
            .get("error")
            .and_then(|v| v.as_str())
            .unwrap_or("rpc_error");
        let message = value
            .get("message")
            .and_then(|v| v.as_str())
            .unwrap_or("request failed");
        if code == "invalid_path" {
            eprintln!("spiti: {code}: {message}");
            std::process::exit(2);
        }
        bail!("{code}: {message}");
    }
    Ok(value)
}

async fn run_list(socket: PathBuf, rest: &[String]) -> Result<()> {
    let mut json_mode = false;
    let mut prefix: Option<String> = None;
    for arg in rest {
        if arg == "--json" {
            json_mode = true;
        } else if !arg.starts_with('-') && prefix.is_none() {
            prefix = Some(arg.clone());
        } else {
            bail!("{USAGE}");
        }
    }
    let response = send_rpc(&socket, &ControlRequest::List { prefix }).await?;
    if json_mode {
        writeln!(
            stdout().lock(),
            "{}",
            serde_json::to_string_pretty(&response)?
        )?;
    } else if let Some(notes) = response.get("notes").and_then(|v| v.as_array()) {
        let mut out = stdout().lock();
        for item in notes {
            if let Some(path) = item.get("path").and_then(|v| v.as_str()) {
                let locked = item
                    .get("locked")
                    .and_then(|v| v.as_bool())
                    .unwrap_or(false);
                if locked {
                    writeln!(out, "{path} [locked]")?;
                } else {
                    writeln!(out, "{path}")?;
                }
            }
        }
    }
    Ok(())
}

async fn run_read(socket: PathBuf, rest: &[String]) -> Result<()> {
    let mut json_mode = false;
    let mut path: Option<String> = None;
    for arg in rest {
        if arg == "--json" {
            json_mode = true;
        } else if !arg.starts_with('-') && path.is_none() {
            path = Some(arg.clone());
        } else {
            bail!("{USAGE}");
        }
    }
    let path = path.context("spiti read requires a note path")?;
    let response = send_rpc(&socket, &ControlRequest::Read { path }).await?;
    if json_mode {
        writeln!(
            stdout().lock(),
            "{}",
            serde_json::to_string_pretty(&response)?
        )?;
    } else if response.get("exists").and_then(|v| v.as_bool()) == Some(true) {
        let text = response
            .get("text")
            .and_then(|v| v.as_str())
            .unwrap_or_default();
        write!(stdout().lock(), "{text}")?;
    } else {
        bail!("note not found");
    }
    Ok(())
}

async fn run_edit(socket: PathBuf, rest: &[String]) -> Result<()> {
    if rest == ["--json"] {
        let mut input = String::new();
        stdin()
            .take(MAX_STDIN_BYTES + 1)
            .read_to_string(&mut input)
            .context("read JSON edit request from stdin")?;
        ensure!(
            input.len() as u64 <= MAX_STDIN_BYTES,
            "edit request exceeds 4 MiB limit"
        );
        let mut request: EditRequest =
            serde_json::from_str(&input).context("invalid edit request JSON")?;
        if request.session.is_none() {
            request.session = env_session();
        }
        let response = send_rpc(
            &socket,
            &ControlRequest::Edit {
                request,
                pace_ms: None,
            },
        )
        .await?;
        writeln!(
            stdout().lock(),
            "{}",
            serde_json::to_string_pretty(&response)?
        )?;
        return Ok(());
    }

    // Ergonomic shorthand: spiti edit <path> (--replace-file FILE [--base-sha256 HEX] | --append TEXT | --create --content-file FILE)
    let path = rest
        .first()
        .context("spiti edit requires --json or a note path")?
        .clone();
    let mut replace_file: Option<String> = None;
    let mut content_file: Option<String> = None;
    let mut append_text: Option<String> = None;
    let mut base_sha256: Option<String> = None;
    let mut create = false;
    let mut session_id: Option<String> = None;
    let mut session_title: Option<String> = None;

    let mut i = 1;
    while i < rest.len() {
        match rest[i].as_str() {
            "--replace-file" => {
                replace_file = Some(
                    rest.get(i + 1)
                        .context("--replace-file requires a path")?
                        .clone(),
                );
                i += 2;
            }
            "--content-file" => {
                content_file = Some(
                    rest.get(i + 1)
                        .context("--content-file requires a path")?
                        .clone(),
                );
                i += 2;
            }
            "--append" => {
                append_text = Some(rest.get(i + 1).context("--append requires text")?.clone());
                i += 2;
            }
            "--base-sha256" => {
                base_sha256 = Some(
                    rest.get(i + 1)
                        .context("--base-sha256 requires a hex hash")?
                        .clone(),
                );
                i += 2;
            }
            "--create" => {
                create = true;
                i += 1;
            }
            "--session-id" => {
                session_id = Some(
                    rest.get(i + 1)
                        .context("--session-id requires a value")?
                        .clone(),
                );
                i += 2;
            }
            "--session-title" => {
                session_title = Some(
                    rest.get(i + 1)
                        .context("--session-title requires a value")?
                        .clone(),
                );
                i += 2;
            }
            other => bail!("unknown flag {other:?}\n{USAGE}"),
        }
    }

    let session = match session_id {
        Some(id) => Some(EditSession {
            id,
            title: session_title,
        }),
        None => env_session(),
    };

    let edit_item = if create {
        let file = content_file
            .or(replace_file)
            .context("--create requires --content-file")?;
        let text = fs::read_to_string(&file).with_context(|| format!("read {file}"))?;
        EditItem {
            id: "e1".into(),
            path,
            base: None,
            after: Some(EditAfter { text }),
        }
    } else {
        let current = send_rpc(&socket, &ControlRequest::Read { path: path.clone() }).await?;
        ensure!(
            current.get("exists").and_then(|v| v.as_bool()) == Some(true),
            "note {path:?} does not exist (use --create to create it)"
        );
        let current_text = current
            .get("text")
            .and_then(|v| v.as_str())
            .unwrap_or_default()
            .to_owned();
        let current_sha = current
            .get("sha256")
            .and_then(|v| v.as_str())
            .map(str::to_owned)
            .unwrap_or_else(|| sha256_hex(&current_text));
        if let Some(expected) = base_sha256 {
            ensure!(
                expected.eq_ignore_ascii_case(&current_sha),
                "base sha256 mismatch (current is {current_sha})"
            );
        }
        let after_text = if let Some(file) = replace_file {
            fs::read_to_string(&file).with_context(|| format!("read {file}"))?
        } else if let Some(append) = append_text {
            if current_text.is_empty() || current_text.ends_with('\n') {
                format!("{current_text}{append}\n")
            } else {
                format!("{current_text}\n{append}\n")
            }
        } else {
            bail!("specify --replace-file, --append, or --create --content-file");
        };
        EditItem {
            id: "e1".into(),
            path,
            base: Some(EditBase {
                sha256: current_sha,
                text: current_text,
            }),
            after: Some(EditAfter { text: after_text }),
        }
    };

    let request = EditRequest {
        version: 1,
        id: Uuid::new_v4().to_string(),
        session,
        edits: vec![edit_item],
    };
    let response = send_rpc(
        &socket,
        &ControlRequest::Edit {
            request,
            pace_ms: None,
        },
    )
    .await?;
    writeln!(
        stdout().lock(),
        "{}",
        serde_json::to_string_pretty(&response)?
    )?;
    Ok(())
}

async fn run_group(args: &[String]) -> Result<()> {
    match args {
        [group, action, name, flag, creator]
            if group == "group" && action == "create" && flag == "--display-name" =>
        {
            let name = label(name).context("check the group name")?;
            let creator = label(creator).context("check the creator display name")?;
            let (peer, _lock) = open_group(name, true)?;
            if peer.group_id()?.is_none() {
                peer.create_group(name.to_owned(), creator.to_owned(), false)
                    .with_context(|| format!("could not create group {name:?}"))?;
            }
            let id = peer.group_id()?.context("group ID was not recorded")?;
            writeln!(stdout().lock(), "{id}")?;
        }
        [group, action, name, flag, recipient]
            if group == "group" && action == "invite" && flag == "--name" =>
        {
            let name = label(name).context("check the group name")?;
            let recipient = label(recipient).context("check the recipient name")?;
            let (peer, _lock) = open_group(name, false)?;
            let token = peer
                .issue_named_invite_once(recipient)
                .with_context(|| format!("could not invite to group {name:?}"))?;
            writeln!(stdout().lock(), "https://notes.f7z.io/invite#peer.{token}")?;
        }
        [group, action, name] if group == "group" && action == "serve" => {
            let name = label(name).context("check the group name")?;
            let (peer, _lock) = open_group(name, false)?;
            serve(&peer, name).await?;
        }
        _ => bail!("{USAGE}"),
    }
    Ok(())
}

fn open_group(name: &str, create: bool) -> Result<(LocalNotes, File)> {
    let directory = state_dir()?.join(blake3::hash(name.as_bytes()).to_hex().as_str());
    let database = directory.join("workspace.sqlite");
    if create {
        fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(&directory)
            .with_context(|| format!("could not create storage for group {name:?}"))?;
    } else {
        ensure!(
            database.is_file(),
            "group {name:?} does not exist; run spiti group create"
        );
    }

    let metadata = fs::symlink_metadata(&directory)?;
    ensure!(
        metadata.is_dir() && metadata.permissions().mode() & 0o077 == 0,
        "group storage must be a private directory: {}",
        directory.display()
    );
    let lock = fs::OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .open(directory.join("workspace.lock"))?;
    match lock.try_lock() {
        Ok(()) => {}
        Err(std::fs::TryLockError::WouldBlock) => {
            bail!(
                "group {name:?} is in use; stop its host or wait for the other command to finish"
            );
        }
        Err(std::fs::TryLockError::Error(error)) => {
            return Err(error).context("lock group storage");
        }
    }

    let path = database
        .to_str()
        .context("the group storage path must be UTF-8")?;
    let peer = LocalNotes::open(path.to_owned())?;
    if !create {
        ensure!(
            peer.group_id()?.is_some(),
            "group {name:?} was not created; run spiti group create"
        );
    }
    Ok((peer, lock))
}

fn state_dir() -> Result<PathBuf> {
    if let Some(path) = env::var_os("SPITI_STATE_DIR") {
        ensure!(!path.is_empty(), "SPITI_STATE_DIR is empty");
        return Ok(path.into());
    }
    let home = PathBuf::from(env::var_os("HOME").context("set HOME or SPITI_STATE_DIR")?);
    Ok(if cfg!(target_os = "macos") {
        home.join("Library/Application Support/Spiti CLI")
    } else {
        home.join(".local/share/spiti")
    })
}

async fn serve(peer: &LocalNotes, name: &str) -> Result<()> {
    let mut interrupt = signal(SignalKind::interrupt())?;
    let mut terminate = signal(SignalKind::terminate())?;
    let shutdown = async {
        tokio::select! {
            _ = interrupt.recv() => {}
            _ = terminate.recv() => {}
        }
    };
    tokio::pin!(shutdown);
    tokio::select! {
        result = timeout(Duration::from_secs(30), peer.wait_for_relay()) => {
            result.context("relay connection timed out; check the network and retry")??;
            eprintln!("Relay connected. Serving {name:?}.");
            shutdown.await;
        }
        _ = &mut shutdown => {}
    }
    peer.pause().await;
    Ok(())
}
