mod spiti_commands;
mod spiti_pair;

use std::{
    env, fs,
    io::{Read, Write, stdin, stdout},
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use notes_peer::{
    LocalNotes,
    checkpoint::CheckpointStore,
    group::{GroupInvite, PEOPLE_ROOM, People, label},
    workspace::{CATALOG_ROOM, Catalog},
};
use spiti::{
    cli_path::{
        display_path_without_catalog, load_path_resolver, missing_note_error,
        resolve_existing_with_hint,
    },
    cli_session::{ResolvedCliSession, resolve_current_cli_session},
    config::{HookEvent, ResolvedConfig, slugify_group_name, sync_group_symlinks},
    control_socket::{ControlRequest, ControlSocketServer},
    daemon::{DaemonLock, GroupManager},
    force::{ForceFlags, ForceOption, consume_cli_force_arg, format_force_help},
    hooks::{
        HookPayload, MatchDecision, SearchRoster, build_note_context_from_store, evaluate_hook,
        evaluate_search_query, execute_hook, load_view_notes_from_store, read_hook_log,
    },
    outline::{ContentInput, ItemInput, NodePatch, OrderedPatches, ReplaceSpec},
    write_tx::EditSession,
};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    net::UnixStream,
    signal::unix::{SignalKind, signal},
    time::timeout,
};
use uuid::Uuid;

pub(crate) const MAX_STDIN_BYTES: u64 = 4 * 1024 * 1024;

const USAGE: &str = "Usage:
  spiti [--config PATH] [--state-dir PATH] [--socket PATH] daemon
  spiti [--config PATH] [--state-dir PATH] [--socket PATH] join [INVITE|-]
  spiti [--config PATH] [--state-dir PATH] [--socket PATH] pair [--name NAME] [LINK|-]
  spiti [--config PATH] [--state-dir PATH] [--socket PATH] groups [--json]
  spiti [--config PATH] [--state-dir PATH] [--socket PATH] leave GROUP
  spiti [--config PATH] [--state-dir PATH] group create NAME --display-name CREATOR
  spiti [--config PATH] [--state-dir PATH] group invite GROUP [--name RECIPIENT]
  spiti [--config PATH] [--state-dir PATH] hooks list [--json]
  spiti [--config PATH] [--state-dir PATH] hooks test HOOK_ID --group GROUP --path PATH [--event note.created|note.updated|note.saved|note.deleted] [--dry-run] [--force OPTION] [--json]
  spiti [--config PATH] [--state-dir PATH] hooks log [--limit N] [--json]
  spiti [--socket PATH] [--group GROUP] list [PREFIX] [--json]
  spiti [--socket PATH] [--group GROUP] read PATH [--json] [--depth N]
  spiti [--socket PATH] [--group GROUP] edit --json [--dry-run] [--force OPTION]
  spiti [--socket PATH] [--group GROUP] edit --manifest FILE [--dry-run] [--force OPTION]
  spiti [--socket PATH] [--group GROUP] edit TREE_PATH [--check | --uncheck | --delete | --add TEXT | --title TEXT | --prop KEY=VALUE | --unset-prop KEY | --replace OLD NEW | --dry-run | --force OPTION]
  spiti [--socket PATH] [--group GROUP] mv SRC DST [--add-to TARGET] [--remove-from SOURCE] [--dry-run] [--force OPTION]
  spiti [--socket PATH] --group GROUP search ...
  spiti --force-help

Global flags (--config, --state-dir, --socket, --group) must appear before the subcommand.
Config defaults to ~/.spiti/daemon/config.json (state_dir: ~/spiti, socket_path: ~/.spiti/daemon/spiti.sock).
Override with SPITI_DAEMON_CONFIG, SPITI_STATE_DIR, SPITI_PEER_SOCKET, or SPITI_GROUP.";

#[tokio::main]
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

    if has_standalone_force_help(&raw_args) {
        print!("{}", format_force_help());
        return Ok(());
    }

    let mut config_override: Option<PathBuf> = None;
    let mut state_dir_override: Option<PathBuf> = None;
    let mut socket_override: Option<PathBuf> = None;
    let mut group_override: Option<String> = env::var("SPITI_GROUP")
        .ok()
        .map(|v| v.trim().to_owned())
        .filter(|v| !v.is_empty());

    let mut i = 0;
    while i < raw_args.len() {
        match raw_args[i].as_str() {
            "--config" => {
                let value = raw_args
                    .get(i + 1)
                    .context("--config requires a path argument")?;
                config_override = Some(PathBuf::from(value));
                i += 2;
            }
            "--state-dir" => {
                let value = raw_args
                    .get(i + 1)
                    .context("--state-dir requires a path argument")?;
                state_dir_override = Some(PathBuf::from(value));
                i += 2;
            }
            "--socket" => {
                let value = raw_args
                    .get(i + 1)
                    .context("--socket requires a path argument")?;
                socket_override = Some(PathBuf::from(value));
                i += 2;
            }
            "--group" => {
                let value = raw_args
                    .get(i + 1)
                    .context("--group requires a group id or slug")?;
                group_override = Some(value.clone());
                i += 2;
            }
            _ => break,
        }
    }
    let args: Vec<String> = raw_args[i..].to_vec();

    if args.is_empty() || matches!(args[0].as_str(), "--help" | "-h") {
        println!("{USAGE}");
        return Ok(());
    }
    if args.len() == 2 && matches!(args[1].as_str(), "--help" | "-h") {
        let usage = match args[0].as_str() {
            "properties" => spiti_commands::PROPERTY_USAGE,
            "search" => spiti_commands::SEARCH_USAGE,
            "pair" => spiti_pair::USAGE,
            _ => USAGE,
        };
        println!("{usage}");
        return Ok(());
    }

    // Socket-only commands do not need state_dir or config.json when --socket / SPITI_PEER_SOCKET is given.
    if matches!(
        args[0].as_str(),
        "list" | "read" | "edit" | "mv" | "properties" | "search"
    ) {
        let socket_path = if let Some(p) = socket_override.as_deref() {
            spiti::config::expand_tilde(&p.to_string_lossy())?
        } else if let Some(env_sock) = env::var_os("SPITI_PEER_SOCKET").filter(|v| !v.is_empty()) {
            spiti::config::expand_tilde(&env_sock.to_string_lossy())?
        } else {
            ResolvedConfig::load(
                config_override.as_deref(),
                state_dir_override.as_deref(),
                None,
            )?
            .socket_path
        };
        return match args[0].as_str() {
            "list" => run_list(&socket_path, group_override, &args[1..]).await,
            "read" => run_read(&socket_path, group_override, &args[1..]).await,
            "search" => {
                let group = group_override
                    .as_deref()
                    .context("specify --group NAME_OR_UUID")?;
                spiti_commands::search(&socket_path, group, &args[1..]).await
            }
            "properties" => {
                let group = group_override
                    .as_deref()
                    .context("specify --group NAME_OR_UUID")?;
                spiti_commands::guarded(&socket_path, group, "properties", &args[1..]).await
            }
            "edit" if args[1..].iter().any(|arg| arg == "--manifest") => {
                let group = group_override
                    .as_deref()
                    .context("specify --group NAME_OR_UUID")?;
                spiti_commands::guarded(&socket_path, group, "edit", &args[1..]).await
            }
            "edit" => run_edit(&socket_path, group_override, &args[1..]).await,
            "mv" => run_move(&socket_path, group_override, &args[1..]).await,
            _ => unreachable!(),
        };
    }

    let cfg = ResolvedConfig::load(
        config_override.as_deref(),
        state_dir_override.as_deref(),
        socket_override.as_deref(),
    )?;

    match args[0].as_str() {
        "daemon" => {
            ensure!(args.len() == 1, "{USAGE}");
            run_daemon(&cfg).await
        }
        "join" => run_join(&cfg, &args[1..]).await,
        "pair" => spiti_pair::run(&cfg, &args[1..]).await,
        "groups" => run_groups(&cfg, &args[1..]).await,
        "leave" => run_leave(&cfg, &args[1..]).await,
        "group" => run_group(&cfg, &args[1..]).await,
        "hooks" => run_hooks(&cfg, group_override, &args[1..]).await,
        _ => bail!("{USAGE}"),
    }
}

pub(crate) fn env_session() -> Option<EditSession> {
    resolve_current_cli_session().and_then(|resolved| resolved.attribution)
}

fn resolved_cli_session() -> Option<ResolvedCliSession> {
    resolve_current_cli_session()
}

pub(crate) async fn send_rpc(socket: &Path, request: &ControlRequest) -> Result<serde_json::Value> {
    rpc_call(socket, request).await
}

async fn run_daemon(cfg: &ResolvedConfig) -> Result<()> {
    let _lock = DaemonLock::acquire(&cfg.lock_path)?;
    if let Some(qos) = spiti::daemon::macos_thread_qos_class()
        && spiti::daemon::is_throttled_macos_qos(qos)
    {
        eprintln!(
            "WARNING: spiti daemon started with throttled macOS QoS (0x{qos:x}); set ProcessType=Interactive in LaunchAgent plist to avoid multi-second CLI stalls under load"
        );
    }
    let manager = Arc::new(
        GroupManager::new(cfg.groups_dir.clone(), cfg.reconcile_interval).with_hooks(
            cfg.hooks_enabled,
            cfg.hooks.clone(),
            cfg.hooks_log_path.clone(),
        ),
    );
    manager.load_all().await?;

    let server = ControlSocketServer::bind(&cfg.socket_path, manager.clone())?;
    let server_task = tokio::spawn(async move {
        if let Err(err) = server.run().await {
            eprintln!("spiti daemon socket stopped: {err:#}");
        }
    });

    let mut sigterm = signal(SignalKind::terminate()).context("listen for SIGTERM")?;
    let shutdown = tokio::signal::ctrl_c();
    tokio::pin!(shutdown);

    tokio::select! {
        _ = sigterm.recv() => {}
        result = &mut shutdown => {
            result.context("listen for shutdown")?;
        }
    }

    server_task.abort();
    manager.shutdown_all().await;
    Ok(())
}

async fn run_join(cfg: &ResolvedConfig, args: &[String]) -> Result<()> {
    let raw_invite = match args {
        [] => read_stdin_string()?,
        [arg] if arg == "-" => read_stdin_string()?,
        [arg] => arg.clone(),
        _ => bail!("{USAGE}"),
    };
    let invite_trimmed = raw_invite.trim();
    ensure!(!invite_trimmed.is_empty(), "invite token is empty");
    let token = invite_trimmed
        .split_once("#peer.")
        .map_or(invite_trimmed, |(_, t)| t);
    let parsed = GroupInvite::decode(token).context("invalid Spiti invite")?;
    let group_id = parsed.group.id;
    let group_name = parsed.group.name.clone();

    let _lock = lock_group_changes(&cfg.groups_dir)?;
    let final_dir = cfg.groups_dir.join(group_id.to_string());
    ensure!(
        !final_dir.join("workspace.sqlite").exists(),
        "already joined group '{}' ({group_id})",
        group_name
    );

    let staging_dir = cfg
        .groups_dir
        .join(format!(".join-{group_id}-{}", std::process::id()));
    if staging_dir.exists() {
        let _ = fs::remove_dir_all(&staging_dir);
    }
    fs::create_dir_all(staging_dir.join("markdown"))?;

    let allow_loopback = env::var("SPITI_ALLOW_LOOPBACK").is_ok_and(|v| v == "1");
    let enroll_result: Result<bool> = async {
        let db_path = staging_dir.join("workspace.sqlite");
        let peer = LocalNotes::open(db_path.to_string_lossy().into_owned())?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(&db_path, fs::Permissions::from_mode(0o600));
        }
        peer.enroll(token.to_owned(), allow_loopback).await?;
        let mut auto_hidden = false;
        if let Some(person_id) = peer.current_person_id()? {
            peer.set_member_hidden(person_id, true)?;
            auto_hidden = true;
        }
        if !cfg.socket_path.exists() {
            let _ = timeout(Duration::from_secs(10), peer.synchronize()).await;
        }
        peer.pause().await;
        Ok(auto_hidden)
    }
    .await;

    let auto_hidden = match enroll_result {
        Ok(v) => v,
        Err(err) => {
            let _ = fs::remove_dir_all(&staging_dir);
            return Err(err);
        }
    };

    if final_dir.exists() {
        let _ = fs::remove_dir_all(&staging_dir);
        bail!("already joined group '{}' ({group_id})", group_name);
    }
    fs::rename(&staging_dir, &final_dir)
        .with_context(|| format!("move enrolled group into {}", final_dir.display()))?;

    refresh_disk_symlinks(&cfg.groups_dir)?;

    let mut hot_reloaded = false;
    if cfg.socket_path.exists() {
        if rpc_call(
            &cfg.socket_path,
            &ControlRequest::ReloadGroup {
                group_id: group_id.to_string(),
            },
        )
        .await
        .is_ok()
        {
            hot_reloaded = true;
        }
    }

    let slug = slugify_group_name(&group_name);
    let slug_note = if slug.is_empty() {
        String::new()
    } else {
        format!(" (slug: {slug})")
    };
    println!(
        "Joined '{}' [{}]{slug_note}{}{}",
        group_name,
        group_id,
        if auto_hidden {
            " — marked hidden"
        } else {
            ""
        },
        if hot_reloaded {
            " — daemon syncing"
        } else {
            " — start `spiti daemon` to sync"
        }
    );
    Ok(())
}

async fn run_groups(cfg: &ResolvedConfig, args: &[String]) -> Result<()> {
    let as_json = match args {
        [] => false,
        [flag] if flag == "--json" => true,
        _ => bail!("{USAGE}"),
    };

    if cfg.socket_path.exists()
        && let Ok(resp) = rpc_call(&cfg.socket_path, &ControlRequest::ListGroups).await
    {
        if as_json {
            println!("{}", serde_json::to_string_pretty(&resp)?);
            return Ok(());
        }
        let groups = resp
            .get("groups")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        if groups.is_empty() {
            println!("No groups joined.");
            return Ok(());
        }
        for g in groups {
            let id = g.get("id").and_then(|v| v.as_str()).unwrap_or("");
            let name = g
                .get("name")
                .and_then(|v| v.as_str())
                .unwrap_or("(unnamed)");
            let slug = g.get("slug").and_then(|v| v.as_str()).unwrap_or("-");
            let md = g.get("markdown_dir").and_then(|v| v.as_str()).unwrap_or("");
            println!("{slug}\t{id}\t{name}\t{md}");
        }
        return Ok(());
    }

    let scanned = scan_disk_groups(&cfg.groups_dir)?;
    if as_json {
        let items: Vec<serde_json::Value> = scanned
            .iter()
            .map(|(id, name)| {
                let slug = name
                    .as_deref()
                    .map(slugify_group_name)
                    .filter(|s| !s.is_empty());
                serde_json::json!({
                    "id": id.to_string(),
                    "name": name,
                    "slug": slug,
                    "markdown_dir": cfg.groups_dir.join(id.to_string()).join("markdown").to_string_lossy(),
                })
            })
            .collect();
        println!(
            "{}",
            serde_json::to_string_pretty(&serde_json::json!({ "ok": true, "groups": items }))?
        );
        return Ok(());
    }
    if scanned.is_empty() {
        println!("No groups joined.");
        return Ok(());
    }
    for (id, name) in scanned {
        let display = name.as_deref().unwrap_or("(unnamed)");
        let slug = name
            .as_deref()
            .map(slugify_group_name)
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "-".into());
        println!(
            "{slug}\t{id}\t{display}\t{}",
            cfg.groups_dir
                .join(id.to_string())
                .join("markdown")
                .display()
        );
    }
    Ok(())
}

async fn run_leave(cfg: &ResolvedConfig, args: &[String]) -> Result<()> {
    let [selector] = args else {
        bail!("{USAGE}");
    };
    let _lock = lock_group_changes(&cfg.groups_dir)?;
    let group_id = resolve_disk_group_id(&cfg.groups_dir, selector)?;
    if cfg.socket_path.exists() {
        match UnixStream::connect(&cfg.socket_path).await {
            Ok(_) => {
                rpc_call(
                    &cfg.socket_path,
                    &ControlRequest::RemoveGroup {
                        group_id: group_id.to_string(),
                    },
                )
                .await
                .context("stop group in running spiti daemon before removing files")?;
            }
            Err(_) => {}
        }
    }
    let dir = cfg.groups_dir.join(group_id.to_string());
    if dir.exists() {
        fs::remove_dir_all(&dir)
            .with_context(|| format!("remove group directory {}", dir.display()))?;
    }
    refresh_disk_symlinks(&cfg.groups_dir)?;
    println!("Left group {group_id}");
    Ok(())
}

async fn run_group(cfg: &ResolvedConfig, args: &[String]) -> Result<()> {
    match args {
        [action, name, flag, display_name] if action == "create" && flag == "--display-name" => {
            let name = label(name)?;
            let display_name = label(display_name)?;
            let _lock = lock_group_changes(&cfg.groups_dir)?;
            let staging = cfg
                .groups_dir
                .join(format!(".create-{}", std::process::id()));
            if staging.exists() {
                let _ = fs::remove_dir_all(&staging);
            }
            fs::create_dir_all(staging.join("markdown"))?;
            let db_path = staging.join("workspace.sqlite");
            let peer = LocalNotes::open(db_path.to_string_lossy().into_owned())?;
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                let _ = fs::set_permissions(&db_path, fs::Permissions::from_mode(0o600));
            }
            peer.create_group(name.to_owned(), display_name.to_owned(), false)?;
            let group_id = peer.group_id()?.context("group created without group id")?;
            let parsed_id = Uuid::parse_str(&group_id)?;
            peer.pause().await;
            let final_dir = cfg.groups_dir.join(parsed_id.to_string());
            fs::rename(&staging, &final_dir)?;
            refresh_disk_symlinks(&cfg.groups_dir)?;
            if cfg.socket_path.exists() {
                let _ = rpc_call(
                    &cfg.socket_path,
                    &ControlRequest::ReloadGroup {
                        group_id: parsed_id.to_string(),
                    },
                )
                .await;
            }
            println!("{parsed_id}");
            Ok(())
        }
        [action, group_sel, flag, recipient] if action == "invite" && flag == "--name" => {
            let group_id = resolve_disk_group_id(&cfg.groups_dir, group_sel)?;
            let db_path = cfg
                .groups_dir
                .join(group_id.to_string())
                .join("workspace.sqlite");
            let peer = LocalNotes::open(db_path.to_string_lossy().into_owned())?;
            let token = peer.issue_invite(label(recipient)?.to_owned())?;
            println!("{token}");
            Ok(())
        }
        [action, group_sel] if action == "invite" => {
            let group_id = resolve_disk_group_id(&cfg.groups_dir, group_sel)?;
            let db_path = cfg
                .groups_dir
                .join(group_id.to_string())
                .join("workspace.sqlite");
            let peer = LocalNotes::open(db_path.to_string_lossy().into_owned())?;
            let token = peer.issue_folder_invite()?;
            println!("{token}");
            Ok(())
        }
        _ => bail!("{USAGE}"),
    }
}

async fn run_hooks(
    cfg: &ResolvedConfig,
    global_group: Option<String>,
    args: &[String],
) -> Result<()> {
    let Some((sub, rest)) = args.split_first() else {
        bail!("{USAGE}");
    };
    match sub.as_str() {
        "list" => run_hooks_list(cfg, rest),
        "test" => run_hooks_test(cfg, global_group, rest).await,
        "log" => run_hooks_log(cfg, rest),
        _ => bail!("{USAGE}"),
    }
}

fn run_hooks_list(cfg: &ResolvedConfig, args: &[String]) -> Result<()> {
    let as_json = match args {
        [] => false,
        [flag] if flag == "--json" => true,
        _ => bail!("{USAGE}"),
    };
    if as_json {
        println!(
            "{}",
            serde_json::to_string_pretty(&serde_json::json!({
                "ok": true,
                "hooks_enabled": cfg.hooks_enabled,
                "hooks_log_path": cfg.hooks_log_path.to_string_lossy(),
                "hooks": cfg.hooks,
            }))?
        );
        return Ok(());
    }
    println!(
        "Hooks globally: {}",
        if cfg.hooks_enabled {
            "enabled"
        } else {
            "paused"
        }
    );
    println!("Log file: {}", cfg.hooks_log_path.display());
    if cfg.hooks.is_empty() {
        println!("No hooks configured.");
        return Ok(());
    }
    for hook in &cfg.hooks {
        let state = if !cfg.hooks_enabled {
            "paused"
        } else if hook.enabled {
            "enabled"
        } else {
            "disabled"
        };
        let group = hook.group.as_deref().unwrap_or("*");
        let events: Vec<&str> = hook.events.iter().map(|e| e.as_str()).collect();
        let paths = if hook.paths.is_empty() {
            "*".to_owned()
        } else {
            hook.paths.join(", ")
        };
        let fm = if hook.frontmatter.is_empty() {
            "-".to_owned()
        } else {
            hook.frontmatter
                .iter()
                .map(|(k, v)| format!("{k}={v}"))
                .collect::<Vec<_>>()
                .join(", ")
        };
        let query = if let Some(vp) = &hook.view_path {
            format!("view_path={vp}")
        } else if let Some(w) = &hook.where_clause {
            let compact = serde_json::to_string(w).unwrap_or_else(|_| "...".to_owned());
            let view_prefix = hook
                .view_as
                .as_deref()
                .map(|v| format!("view_as={v} "))
                .unwrap_or_default();
            format!("{view_prefix}where={compact}")
        } else {
            "-".to_owned()
        };
        println!(
            "{}\t[{}]\tgroup={}\tevents={}\tpaths={}\tfrontmatter={}\tquery={}\tcmd={}",
            hook.id,
            state,
            group,
            events.join(","),
            paths,
            fm,
            query,
            hook.command.join(" ")
        );
    }
    Ok(())
}

async fn run_hooks_test(
    cfg: &ResolvedConfig,
    global_group: Option<String>,
    args: &[String],
) -> Result<()> {
    let mut hook_id: Option<String> = None;
    let mut group_sel: Option<String> = global_group;
    let mut note_path: Option<String> = None;
    let mut event = HookEvent::NoteUpdated;
    let mut dry_run = false;
    let mut force_flags = ForceFlags::default();
    let mut as_json = false;

    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--group" => {
                group_sel = Some(
                    args.get(i + 1)
                        .context("--group requires a group id or slug")?
                        .clone(),
                );
                i += 2;
            }
            "--path" => {
                note_path = Some(
                    args.get(i + 1)
                        .context("--path requires a note path")?
                        .clone(),
                );
                i += 2;
            }
            "--event" => {
                let raw = args.get(i + 1).context("--event requires an event name")?;
                event = HookEvent::parse(raw)?;
                i += 2;
            }
            "--dry-run" => {
                dry_run = true;
                i += 1;
            }
            arg if arg == "--force" || arg.starts_with("--force=") => {
                force_flags.extend(consume_cli_force_arg(args, &mut i)?);
            }
            "--json" => {
                as_json = true;
                i += 1;
            }
            arg if hook_id.is_none() && !arg.starts_with("--") => {
                hook_id = Some(arg.to_owned());
                i += 1;
            }
            _ => bail!("{USAGE}"),
        }
    }
    let force = force_flags.has(ForceOption::IgnoreHookFilter);

    let hook_id = hook_id.context("hooks test requires HOOK_ID")?;
    let group_sel = group_sel.context("hooks test requires --group GROUP")?;
    let raw_path = note_path.context("hooks test requires --path PATH")?;

    let hook = cfg
        .hooks
        .iter()
        .find(|h| h.id == hook_id)
        .with_context(|| format!("unknown hook '{hook_id}'"))?
        .clone();

    let group_id = resolve_disk_group_id(&cfg.groups_dir, &group_sel)?;
    let group_dir = cfg.groups_dir.join(group_id.to_string());
    let db_path = group_dir.join("workspace.sqlite");
    let markdown_dir = group_dir.join("markdown");

    let peer = LocalNotes::open(db_path.to_string_lossy().into_owned())?;
    let local_endpoint: iroh::EndpointId = peer
        .endpoint_id()
        .parse()
        .context("parse local endpoint id")?;
    let store = CheckpointStore::open(&db_path)?;
    let group_name = if store.contains(PEOPLE_ROOM)? {
        Some(People::load(&store.load(PEOPLE_ROOM)?.document)?.group.name)
    } else {
        None
    };

    let resolver = load_path_resolver(&store)?;
    let (logical_path, existing_storage, hint) = resolve_existing_with_hint(&raw_path, &resolver)?;
    let (canonical_path, note_uuid) = match existing_storage {
        Some(storage) => {
            let uuid = if store.contains(CATALOG_ROOM)? {
                let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
                catalog
                    .entries()
                    .find(|e| e.path.comparison_key() == storage.comparison_key())
                    .map(|e| e.document)
            } else {
                None
            };
            (storage.as_str().to_owned(), uuid.unwrap_or_else(Uuid::nil))
        }
        None if event == HookEvent::NoteDeleted => (
            logical_path.storage_path_for_create()?.as_str().to_owned(),
            Uuid::nil(),
        ),
        None => bail!(
            "{} in group '{group_sel}'",
            missing_note_error(&logical_path, hint.as_ref())
        ),
    };

    let ctx = build_note_context_from_store(
        &store,
        group_id,
        group_name,
        &markdown_dir,
        local_endpoint,
        note_uuid,
        canonical_path,
        event,
        false,
    )?;
    let mut decision = evaluate_hook(&hook, &ctx);
    let mut search_error: Option<String> = None;
    if decision.matched && hook.has_search_query() {
        let roster = SearchRoster::from_peer(&peer);
        let extra_notes_res = if let Some(ref vp) = hook.view_path {
            load_view_notes_from_store(&store, vp, &ctx.path)
        } else {
            Ok(Vec::new())
        };
        let search_outcome = match extra_notes_res {
            Ok(extra_notes) => {
                evaluate_search_query(&hook, &ctx, roster.as_ref(), extra_notes).await
            }
            Err(err) => Err(err),
        };
        match search_outcome {
            Ok(true) => {}
            Ok(false) => {
                decision = MatchDecision {
                    matched: false,
                    reason: Some("note did not match hook where/view_path query".to_owned()),
                };
            }
            Err(err) => {
                let msg = format!("{err:#}");
                decision = MatchDecision {
                    matched: false,
                    reason: Some(format!("search query error: {msg}")),
                };
                search_error = Some(msg);
            }
        }
    }
    let payload = HookPayload::from_context(&hook, &ctx);

    let should_execute = !dry_run && (decision.matched || force);
    let execution = if !should_execute {
        None
    } else {
        Some(
            execute_hook(
                hook.clone(),
                payload.clone(),
                Some(cfg.hooks_log_path.clone()),
            )
            .await
            .entry,
        )
    };

    if as_json {
        println!(
            "{}",
            serde_json::to_string_pretty(&serde_json::json!({
                "ok": search_error.is_none(),
                "hook_id": hook.id,
                "matched": decision.matched,
                "reason": decision.reason,
                "search_error": search_error,
                "dry_run": dry_run,
                "force": force,
                "payload": payload,
                "execution": execution,
            }))?
        );
        if let Some(err) = search_error {
            bail!("search query evaluation failed: {err}");
        }
        return Ok(());
    }

    println!(
        "Hook '{}': {}",
        hook.id,
        if decision.matched {
            "MATCHED".to_owned()
        } else if let Some(ref err) = search_error {
            format!("SEARCH ERROR ({err})")
        } else {
            format!(
                "NOT MATCHED ({})",
                decision.reason.as_deref().unwrap_or("filtered")
            )
        }
    );
    println!("Payload:\n{}", serde_json::to_string_pretty(&payload)?);
    if let Some(entry) = execution {
        println!(
            "Execution: status={} exit_code={} duration_ms={}{}",
            entry.status,
            entry
                .exit_code
                .map(|c| c.to_string())
                .unwrap_or_else(|| "-".to_owned()),
            entry.duration_ms,
            entry
                .error
                .as_deref()
                .map(|e| format!(" error={e}"))
                .unwrap_or_default()
        );
    } else if search_error.is_some() {
        println!(
            "Skipped: search query evaluation failed (pass --force ignore-hook-filter to execute anyway)."
        );
    } else if dry_run {
        println!("Dry run: command not executed.");
    } else {
        println!(
            "Skipped: hook did not match (pass --force ignore-hook-filter to execute anyway)."
        );
    }
    if let Some(err) = search_error {
        bail!("search query evaluation failed: {err}");
    }
    Ok(())
}

fn run_hooks_log(cfg: &ResolvedConfig, args: &[String]) -> Result<()> {
    let mut limit: usize = 20;
    let mut as_json = false;
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--json" => {
                as_json = true;
                i += 1;
            }
            "--limit" => {
                let raw = args.get(i + 1).context("--limit requires an integer")?;
                limit = raw
                    .parse::<usize>()
                    .context("--limit must be a non-negative integer")?;
                i += 2;
            }
            _ => bail!("{USAGE}"),
        }
    }
    let mut entries = read_hook_log(&cfg.hooks_log_path, limit)?;
    for entry in &mut entries {
        entry.path = display_path_without_catalog(&entry.path);
    }
    if as_json {
        println!(
            "{}",
            serde_json::to_string_pretty(&serde_json::json!({
                "ok": true,
                "log_path": cfg.hooks_log_path.to_string_lossy(),
                "entries": entries,
            }))?
        );
        return Ok(());
    }
    if entries.is_empty() {
        println!("No hook executions logged.");
        return Ok(());
    }
    for entry in entries {
        let code = entry
            .exit_code
            .map(|c| c.to_string())
            .unwrap_or_else(|| "-".to_owned());
        let err = entry.error.as_deref().unwrap_or("");
        println!(
            "{}\t{}\t{}\t{}\t{}\t{}\texit={}\t{}ms{}",
            entry.timestamp_ms,
            entry.hook_id,
            entry.event.as_str(),
            entry.group,
            entry.path,
            entry.status,
            code,
            entry.duration_ms,
            if err.is_empty() {
                String::new()
            } else {
                format!("\t{err}")
            }
        );
    }
    Ok(())
}

fn lock_group_changes(groups_dir: &Path) -> Result<fs::File> {
    fs::create_dir_all(groups_dir)
        .with_context(|| format!("create groups directory {}", groups_dir.display()))?;
    let lock = fs::OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(false)
        .open(groups_dir.join(".membership.lock"))?;
    lock.try_lock().context(
        "another Spiti command is changing group membership; try again when it finishes",
    )?;
    Ok(lock)
}

fn scan_disk_groups(groups_dir: &Path) -> Result<Vec<(Uuid, Option<String>)>> {
    if !groups_dir.exists() {
        return Ok(Vec::new());
    }
    let mut out = Vec::new();
    for entry in fs::read_dir(groups_dir)? {
        let entry = entry?;
        let meta = fs::symlink_metadata(entry.path())?;
        if !meta.file_type().is_dir() {
            continue;
        }
        let Ok(id) = Uuid::parse_str(&entry.file_name().to_string_lossy()) else {
            continue;
        };
        let db = entry.path().join("workspace.sqlite");
        if !db.exists() {
            continue;
        }
        let name = LocalNotes::open(db.to_string_lossy().into_owned())
            .ok()
            .and_then(|peer| peer.group_name().ok().flatten());
        out.push((id, name));
    }
    out.sort_by_key(|(id, _)| *id);
    Ok(out)
}

fn refresh_disk_symlinks(groups_dir: &Path) -> Result<()> {
    let groups = scan_disk_groups(groups_dir)?;
    #[cfg(unix)]
    {
        sync_group_symlinks(groups_dir, &groups)?;
    }
    Ok(())
}

fn resolve_disk_group_id(groups_dir: &Path, selector: &str) -> Result<Uuid> {
    let trimmed = selector.trim();
    if let Ok(id) = Uuid::parse_str(trimmed) {
        ensure!(
            groups_dir
                .join(id.to_string())
                .join("workspace.sqlite")
                .exists(),
            "unknown group '{trimmed}'"
        );
        return Ok(id);
    }
    let link = groups_dir.join(trimmed);
    if let Ok(target) = fs::read_link(&link)
        && let Ok(id) = Uuid::parse_str(&target.to_string_lossy())
    {
        return Ok(id);
    }
    let needle = trimmed.to_ascii_lowercase();
    let groups = scan_disk_groups(groups_dir)?;
    let matches: Vec<Uuid> = groups
        .into_iter()
        .filter(|(_, name)| {
            name.as_deref()
                .is_some_and(|n| n.eq_ignore_ascii_case(trimmed) || slugify_group_name(n) == needle)
        })
        .map(|(id, _)| id)
        .collect();
    match matches.as_slice() {
        [single] => Ok(*single),
        [] => bail!("unknown group '{trimmed}'"),
        _ => bail!("ambiguous group '{trimmed}'; specify the group UUID"),
    }
}

async fn rpc_call(socket: &Path, request: &ControlRequest) -> Result<serde_json::Value> {
    let stream = timeout(Duration::from_secs(5), UnixStream::connect(socket))
        .await
        .with_context(|| format!("timed out connecting to Spiti socket {}", socket.display()))?
        .with_context(|| format!("could not connect to Spiti socket {}", socket.display()))?;
    let (read_half, mut write_half) = stream.into_split();
    let mut payload = serde_json::to_vec(request)?;
    payload.push(b'\n');
    write_half.write_all(&payload).await?;
    write_half.flush().await?;
    let mut reader = BufReader::new(read_half);
    let mut line = String::new();
    let n = timeout(Duration::from_secs(60), reader.read_line(&mut line))
        .await
        .context("timed out waiting for Spiti daemon response")??;
    ensure!(n > 0, "empty response from Spiti daemon socket");
    let value: serde_json::Value = serde_json::from_str(&line)?;
    if value.get("ok").and_then(|v| v.as_bool()) == Some(true) {
        Ok(value)
    } else {
        let code = value
            .get("error")
            .and_then(|v| v.as_str())
            .unwrap_or("error");
        let msg = value
            .get("message")
            .and_then(|v| v.as_str())
            .unwrap_or("request failed");
        bail!("{code}: {msg}");
    }
}

async fn run_list(socket: &Path, group: Option<String>, args: &[String]) -> Result<()> {
    let mut prefix: Option<String> = None;
    let mut as_json = false;
    for arg in args {
        if arg == "--json" {
            as_json = true;
        } else if prefix.is_none() && !arg.starts_with("--") {
            prefix = Some(arg.clone());
        } else {
            bail!("{USAGE}");
        }
    }
    let resp = rpc_call(socket, &ControlRequest::List { group, prefix }).await?;
    if as_json {
        println!("{}", serde_json::to_string_pretty(&resp)?);
    } else if let Some(notes) = resp.get("notes").and_then(|v| v.as_array()) {
        for note in notes {
            let path = note.get("path").and_then(|v| v.as_str()).unwrap_or("");
            println!("{path}");
        }
    }
    Ok(())
}

async fn run_read(socket: &Path, group: Option<String>, args: &[String]) -> Result<()> {
    let mut path: Option<String> = None;
    let mut as_json = false;
    let mut depth: Option<u32> = None;
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--json" => {
                as_json = true;
                i += 1;
            }
            "--depth" => {
                let raw = args.get(i + 1).context("--depth requires an integer")?;
                depth = Some(
                    raw.parse::<u32>()
                        .context("--depth must be a non-negative integer")?,
                );
                i += 2;
            }
            arg if path.is_none() && !arg.starts_with("--") => {
                path = Some(arg.to_owned());
                i += 1;
            }
            _ => bail!("{USAGE}"),
        }
    }
    let path = path.context("read requires a note PATH")?;
    let session_id = resolved_cli_session().map(|s| s.baseline_session_id);
    let mut resp = rpc_call(
        socket,
        &ControlRequest::Read {
            group,
            path,
            depth,
            session_id,
            structured: as_json,
        },
    )
    .await?;
    if as_json {
        if let Some(obj) = resp.as_object_mut()
            && obj.contains_key("content")
        {
            obj.remove("text");
            obj.remove("exists");
        }
        println!("{}", serde_json::to_string_pretty(&resp)?);
    } else if resp.get("exists").and_then(|v| v.as_bool()) == Some(true) {
        let text = resp.get("text").and_then(|v| v.as_str()).unwrap_or("");
        stdout().write_all(text.as_bytes())?;
    } else {
        let missing_path = resp.get("path").and_then(|v| v.as_str()).unwrap_or("/");
        if let Some(hint) = resp.get("hint").and_then(|v| v.as_str()) {
            bail!("note not found: {missing_path} (did you mean {hint}? Spiti paths omit .md)");
        }
        bail!("note not found: {missing_path}");
    }
    Ok(())
}

fn has_blocked_tree_result(resp: &serde_json::Value) -> bool {
    resp.get("results")
        .and_then(|v| v.as_array())
        .is_some_and(|results| {
            results.iter().any(|r| {
                !matches!(
                    r.get("status").and_then(|s| s.as_str()),
                    Some(
                        "created"
                            | "applied"
                            | "deleted"
                            | "moved"
                            | "would_create"
                            | "would_apply"
                            | "would_delete"
                            | "would_move"
                    )
                )
            })
        })
}

async fn run_move(socket: &Path, group: Option<String>, args: &[String]) -> Result<()> {
    let resolved = resolved_cli_session();
    let session = resolved.as_ref().and_then(|s| s.attribution.clone());
    let baseline_session_id = resolved.map(|s| s.baseline_session_id);

    let mut positionals: Vec<String> = Vec::new();
    let mut add_to = Vec::new();
    let mut remove_from = Vec::new();
    let mut dry_run = false;
    let mut force = Vec::new();

    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--add-to" => {
                let target = args
                    .get(i + 1)
                    .context("--add-to requires a note or section path")?
                    .clone();
                add_to.push(target);
                i += 2;
            }
            "--remove-from" => {
                let source = args
                    .get(i + 1)
                    .context("--remove-from requires a note or section path")?
                    .clone();
                remove_from.push(source);
                i += 2;
            }
            "--dry-run" => {
                dry_run = true;
                i += 1;
            }
            arg if arg == "--force" || arg.starts_with("--force=") => {
                force.extend(consume_cli_force_arg(args, &mut i)?);
            }
            arg if arg.starts_with('-') => bail!("{USAGE}"),
            other => {
                positionals.push(other.to_owned());
                i += 1;
            }
        }
    }
    ensure!(positionals.len() == 2, "{USAGE}");
    let from = positionals.remove(0);
    let to = positionals.remove(0);

    let resp = rpc_call(
        socket,
        &ControlRequest::Move {
            group,
            from,
            to,
            add_to,
            remove_from,
            dry_run,
            force,
            session,
            baseline_session_id,
        },
    )
    .await?;
    println!("{}", serde_json::to_string_pretty(&resp)?);
    let has_blocked = resp
        .get("blocked")
        .and_then(|v| v.as_array())
        .is_some_and(|arr| !arr.is_empty());
    if has_blocked {
        std::process::exit(3);
    }
    Ok(())
}

async fn run_edit(socket: &Path, group: Option<String>, args: &[String]) -> Result<()> {
    let resolved = resolved_cli_session();
    let session = resolved.as_ref().and_then(|s| s.attribution.clone());
    let baseline_session_id = resolved.map(|s| s.baseline_session_id);

    if args.iter().any(|a| a == "--json") {
        let mut dry_run = false;
        let mut force = Vec::new();
        let mut i = 0;
        while i < args.len() {
            match args[i].as_str() {
                "--json" => i += 1,
                "--dry-run" => {
                    dry_run = true;
                    i += 1;
                }
                arg if arg == "--force" || arg.starts_with("--force=") => {
                    force.extend(consume_cli_force_arg(args, &mut i)?);
                }
                _ => bail!("{USAGE}"),
            }
        }
        let raw = read_stdin_string()?;
        let patches: OrderedPatches =
            serde_json::from_str(&raw).context("parse path-keyed JSON patch map from stdin")?;
        let resp = rpc_call(
            socket,
            &ControlRequest::TreeEdit {
                group,
                patches,
                dry_run,
                force,
                session,
                baseline_session_id,
            },
        )
        .await?;
        println!("{}", serde_json::to_string_pretty(&resp)?);
        if has_blocked_tree_result(&resp) {
            std::process::exit(3);
        }
        return Ok(());
    }

    ensure!(args.len() >= 2, "{USAGE}");
    let target_path = args[0].clone();
    let mut patch = NodePatch::default();
    let mut dry_run = false;
    let mut force = Vec::new();
    let mut create_file: Option<String> = None;

    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--check" => {
                patch.checked = Some(true);
                i += 1;
            }
            "--uncheck" => {
                patch.checked = Some(false);
                i += 1;
            }
            "--delete" => {
                patch.delete = Some(true);
                i += 1;
            }
            "--dry-run" => {
                dry_run = true;
                i += 1;
            }
            arg if arg == "--force" || arg.starts_with("--force=") => {
                force.extend(consume_cli_force_arg(args, &mut i)?);
            }
            "--add" => {
                let text = args.get(i + 1).context("--add requires item text")?.clone();
                patch
                    .add
                    .get_or_insert_with(Vec::new)
                    .push(ItemInput::Plain(text));
                i += 2;
            }
            "--title" => {
                patch.title = Some(args.get(i + 1).context("--title requires text")?.clone());
                i += 2;
            }
            "--prop" => {
                let raw = args.get(i + 1).context("--prop requires KEY=VALUE")?;
                let (k, v) = raw
                    .split_once('=')
                    .context("--prop requires KEY=VALUE format")?;
                patch
                    .properties
                    .insert(k.trim().to_owned(), serde_json::Value::String(v.to_owned()));
                i += 2;
            }
            "--unset-prop" => {
                let key = args
                    .get(i + 1)
                    .context("--unset-prop requires a KEY")?
                    .trim();
                patch
                    .properties
                    .insert(key.to_owned(), serde_json::Value::Null);
                i += 2;
            }
            "--replace" => {
                let old = args
                    .get(i + 1)
                    .context("--replace requires OLD and NEW")?
                    .clone();
                let new = args
                    .get(i + 2)
                    .context("--replace requires OLD and NEW")?
                    .clone();
                patch.replace = Some(ReplaceSpec { old, new });
                i += 3;
            }
            "--content-file" => {
                create_file = Some(
                    args.get(i + 1)
                        .context("--content-file requires a path")?
                        .clone(),
                );
                i += 2;
            }
            _ => bail!("{USAGE}"),
        }
    }

    if let Some(file) = create_file {
        let text = read_file_or_stdin(&file)?;
        patch.content = Some(ContentInput::Markdown(text));
    }

    let patches = OrderedPatches(vec![(target_path, patch)]);
    let resp = rpc_call(
        socket,
        &ControlRequest::TreeEdit {
            group,
            patches,
            dry_run,
            force,
            session,
            baseline_session_id,
        },
    )
    .await?;
    println!("{}", serde_json::to_string_pretty(&resp)?);
    if has_blocked_tree_result(&resp) {
        std::process::exit(3);
    }
    Ok(())
}

fn has_standalone_force_help(args: &[String]) -> bool {
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--force-help" => return true,
            // Flags taking 2 values:
            "--replace" => i += 3,
            // Flags taking 1 value:
            "--config" | "--state-dir" | "--socket" | "--group" | "--path" | "--event"
            | "--limit" | "--depth" | "--title" | "--add" | "--add-to" | "--remove-from"
            | "--prop" | "--unset-prop" | "--content-file" | "--manifest" | "--force"
            | "--view" | "--text" | "--as-member" | "--time-zone" | "--value" | "--base-sha256"
            | "--display-name" | "--name" => {
                i += 2;
            }
            _ => i += 1,
        }
    }
    false
}

fn read_stdin_string() -> Result<String> {
    let mut buf = String::new();
    stdin()
        .take(MAX_STDIN_BYTES + 1)
        .read_to_string(&mut buf)
        .context("read stdin")?;
    ensure!(
        (buf.len() as u64) <= MAX_STDIN_BYTES,
        "stdin exceeds {MAX_STDIN_BYTES} bytes"
    );
    Ok(buf)
}

fn read_file_or_stdin(path: &str) -> Result<String> {
    if path == "-" {
        read_stdin_string()
    } else {
        fs::read_to_string(path).with_context(|| format!("read {path}"))
    }
}
