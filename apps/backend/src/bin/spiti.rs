mod spiti_cli;
mod spiti_commands;
mod spiti_pair;

use std::{
    env, fs,
    io::{Read, Write, stdin, stdout},
    path::Path,
    sync::Arc,
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use notes_peer::{
    LocalNotes,
    checkpoint::CheckpointStore,
    group::{GroupInvite, PEOPLE_ROOM, People, label},
};
use spiti_cli::{
    ApplyArgs, AttachArgs, AttachmentsArgs, Cli, Command, DeviceCommand, DoctorArgs, EditArgs,
    GroupCommand, GroupJoinArgs, GroupLeaveArgs, GroupListArgs, HookCommand, HookLogArgs,
    HookTestArgs, ListArgs, MoveArgs, ParseOutcome, PresenceCommand, ReadArgs, WatchArgs,
    build_cli_command, cli_styles, generate_completions, parse_cli_from,
};
use spiti_host::{
    cli_path::{display_path_without_catalog, missing_note_error},
    cli_session::{
        ResolvedCliSession, resolve_current_cli_session, resolve_current_cli_write_session,
    },
    config::{HookEvent, ResolvedConfig, slugify_group_name, sync_group_symlinks},
    control_socket::{ControlRequest, ControlSocketServer},
    daemon::{DaemonLock, GroupManager},
    force::{ForceFlags, ForceOption},
    hooks::{
        HookPayload, HookSearchCatalog, MatchDecision, build_note_context_from_store,
        evaluate_hook, evaluate_search_query, execute_hook, read_hook_log,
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

#[tokio::main]
async fn main() {
    match parse_cli_from(env::args_os()) {
        ParseOutcome::RootHelp => {
            if let Err(err) = build_cli_command().print_help() {
                print_runtime_error(&err.into());
                std::process::exit(1);
            }
            println!();
        }
        ParseOutcome::DisplayAndExitZero(err) => {
            let _ = err.print();
        }
        ParseOutcome::UsageError(err) => {
            let _ = err.print();
            std::process::exit(err.exit_code());
        }
        ParseOutcome::Run(cli) => {
            if let Err(error) = run(*cli).await {
                print_runtime_error(&error);
                std::process::exit(1);
            }
        }
    }
}

fn print_runtime_error(error: &anyhow::Error) {
    let err_style = cli_styles().get_error().to_owned();
    let mut stderr = anstream::stderr().lock();
    let _ = writeln!(stderr, "{err_style}spiti:{err_style:#} {error:#}");
}

async fn run(cli: Cli) -> Result<()> {
    let command = cli.command.expect("ParseOutcome::Run always has a command");

    match command {
        Command::CommandFile(args) => spiti_commands::command_file::run(args).await,
        Command::Completions(args) => {
            generate_completions(args.shell);
            Ok(())
        }
        Command::Ls(args) => {
            let socket_path = args.socket.resolve_socket_path()?;
            let group = args.group.resolved();
            if args.query.is_empty() {
                run_list(&socket_path, group, args).await
            } else {
                spiti_commands::list_query(&socket_path, group.as_deref(), args).await
            }
        }
        Command::Read(args) => {
            let socket_path = args.socket.resolve_socket_path()?;
            if args.query.is_empty() {
                run_read(&socket_path, args).await
            } else {
                let group = args.group.resolved();
                spiti_commands::read_query(&socket_path, group.as_deref(), args).await
            }
        }
        Command::Edit(args) => {
            let socket_path = args.socket.resolve_socket_path()?;
            let group = args.group.resolved();
            run_edit(&socket_path, group, args).await
        }
        Command::Apply(args) => {
            let socket_path = args.socket.resolve_socket_path()?;
            let group = args.group.resolved();
            run_apply(&socket_path, group, args).await
        }
        Command::Attach(args) => run_attach(args).await,
        Command::Attachments(args) => run_attachments(args).await,
        Command::Mv(args) => {
            let socket_path = args.socket.resolve_socket_path()?;
            let group = args.group.resolved();
            run_move(&socket_path, group, args).await
        }
        Command::Search(args) => {
            let socket_path = args.socket.resolve_socket_path()?;
            let group = args.group.resolved();
            spiti_commands::search(&socket_path, group.as_deref(), args).await
        }
        Command::Open(args) => {
            let socket_path = args.socket.resolve_socket_path()?;
            let explicit_flag = args.group.explicit_flag();
            let env_selector = args.group.env_selector();
            spiti_commands::open(
                &socket_path,
                explicit_flag.as_deref(),
                env_selector.as_deref(),
                args,
            )
            .await
        }
        Command::Run(args) => {
            let socket_path = args.socket.resolve_socket_path()?;
            let group = args.group.resolved();
            spiti_commands::run_app_command(&socket_path, group.as_deref(), args).await
        }
        Command::Watch(args) => {
            let socket_path = args.socket.resolve_socket_path()?;
            let group = args.group.resolved();
            run_watch(&socket_path, group, args).await
        }
        Command::Doctor(args) => run_doctor(args).await,
        Command::Group { action } => run_group(action).await,
        Command::Device { action } => match action {
            DeviceCommand::Pair(args) => {
                let cfg = args.daemon.load_config()?;
                spiti_pair::run_pair(&cfg, args).await
            }
            DeviceCommand::Ls(args) => {
                let cfg = args.daemon.load_config()?;
                spiti_pair::run_list(&cfg, args)
            }
            DeviceCommand::Rm(args) => {
                let cfg = args.daemon.load_config()?;
                spiti_pair::run_remove(&cfg, args).await
            }
        },
        Command::Headless(args) => {
            let cfg = args.daemon.load_config()?;
            run_daemon(&cfg).await
        }
        Command::Hook { action } => run_hooks(action).await,
        Command::Presence { action } => run_presence(action).await,
    }
}

async fn run_presence(action: PresenceCommand) -> Result<()> {
    match action {
        PresenceCommand::Set(args) => {
            let socket = args.socket.resolve_socket_path()?;
            let group = args.group.resolved();
            let activity = if args.working || args.status.is_some() {
                notes_peer::presence::PresenceActivity::Working {
                    status: args.status,
                }
            } else if args.editing {
                notes_peer::presence::PresenceActivity::Editing
            } else {
                notes_peer::presence::PresenceActivity::Viewing
            };
            let resp = rpc_call(
                &socket,
                &ControlRequest::PresenceSet {
                    group,
                    path: args.path,
                    system: args.system,
                    id: args.id,
                    name: args.name,
                    activity,
                    ttl_secs: args.ttl,
                },
            )
            .await?;
            if args.json {
                println!("{}", serde_json::to_string_pretty(&resp)?);
            }
            Ok(())
        }
        PresenceCommand::Clear(args) => {
            let socket = args.socket.resolve_socket_path()?;
            let group = args.group.resolved();
            let resp = rpc_call(
                &socket,
                &ControlRequest::PresenceClear {
                    group,
                    path: args.path,
                    system: args.system,
                    id: args.id,
                },
            )
            .await?;
            if args.json {
                println!("{}", serde_json::to_string_pretty(&resp)?);
            }
            Ok(())
        }
        PresenceCommand::Ls(args) => {
            let socket = args.socket.resolve_socket_path()?;
            let group = args.group.resolved();
            let resp = rpc_call(&socket, &ControlRequest::PresenceList { group }).await?;
            if args.json {
                println!("{}", serde_json::to_string_pretty(&resp)?);
                return Ok(());
            }
            let entries = resp
                .get("presence")
                .and_then(|v| v.as_array())
                .cloned()
                .unwrap_or_default();
            for entry in entries {
                let path = entry.get("path").and_then(|v| v.as_str()).unwrap_or("");
                let active = entry
                    .get("active")
                    .and_then(|v| v.as_array())
                    .map(|arr| {
                        arr.iter()
                            .filter_map(|p| p.get("name").and_then(|v| v.as_str()))
                            .collect::<Vec<_>>()
                            .join(",")
                    })
                    .unwrap_or_default();
                let last_name = entry
                    .get("last_name")
                    .and_then(|v| v.as_str())
                    .unwrap_or("");
                let last_seen_ms = entry
                    .get("last_seen_ms")
                    .and_then(|v| v.as_u64())
                    .unwrap_or(0);
                println!(
                    "{path}\tactive=[{active}]\tlast={last_name}\tlast_seen_ms={last_seen_ms}"
                );
            }
            Ok(())
        }
    }
}

pub(crate) fn env_session() -> Option<EditSession> {
    resolve_current_cli_write_session().and_then(|resolved| resolved.attribution)
}

fn resolved_cli_session() -> Option<ResolvedCliSession> {
    resolve_current_cli_session()
}

fn resolved_cli_write_session() -> Option<ResolvedCliSession> {
    resolve_current_cli_write_session()
}

pub(crate) async fn send_rpc(socket: &Path, request: &ControlRequest) -> Result<serde_json::Value> {
    rpc_call(socket, request).await
}

pub(crate) async fn send_rpc_typed<T: serde::de::DeserializeOwned>(
    socket: &Path,
    request: &ControlRequest,
) -> Result<T> {
    rpc_call_typed_inner(socket, request, Some(Duration::from_secs(60)), true).await
}

pub(crate) async fn send_rpc_connect_only(
    socket: &Path,
    request: &ControlRequest,
) -> Result<serde_json::Value> {
    rpc_call_inner(socket, request, Some(Duration::from_secs(5)), false).await
}

async fn run_daemon(cfg: &ResolvedConfig) -> Result<()> {
    let _lock = DaemonLock::acquire(&cfg.lock_path)?;
    if let Some(qos) = spiti_host::daemon::macos_thread_qos_class()
        && spiti_host::daemon::is_throttled_macos_qos(qos)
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

async fn run_join(cfg: &ResolvedConfig, args: GroupJoinArgs) -> Result<()> {
    let raw_invite = match args.invite.as_deref() {
        None | Some("-") => read_stdin_string()?,
        Some(arg) => arg.to_owned(),
    };
    let invite_trimmed = raw_invite.trim();
    ensure!(!invite_trimmed.is_empty(), "invite token is empty");
    let token = match notes_peer::workspace_url::parse_spiti_url(invite_trimmed.to_owned()) {
        notes_peer::workspace_url::FfiSpitiUrlParseResult::Valid {
            url:
                notes_peer::workspace_url::FfiSpitiUrl::Capability {
                    link: notes_peer::workspace_url::FfiSpitiCapabilityLink::GroupInvite { token },
                },
        } => token,
        notes_peer::workspace_url::FfiSpitiUrlParseResult::NotSpiti => invite_trimmed.to_owned(),
        notes_peer::workspace_url::FfiSpitiUrlParseResult::InvalidSpiti
        | notes_peer::workspace_url::FfiSpitiUrlParseResult::Valid { .. } => {
            bail!("invalid Spiti invite URL")
        }
    };
    let parsed = GroupInvite::decode(&token).context("invalid Spiti invite")?;
    let group_id = parsed.group.id;
    let group_name = parsed.group.name.clone();

    let _lock = lock_group_changes(&cfg.groups_dir)?;
    let final_dir = cfg.groups_dir.join(group_id.to_string());
    ensure!(
        !final_dir.join("workspace.sqlite").exists(),
        "already joined group '{group_name}'"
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
        let hide_peer = args.headless || env::var("SPITI_HEADLESS_PEER").is_ok_and(|v| v == "1");
        if hide_peer && let Some(person_id) = peer.current_person_id()? {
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
        bail!("already joined group '{group_name}'");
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
        format!(" ({slug})")
    };
    println!(
        "Joined '{}'{slug_note}{}{}",
        group_name,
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

async fn run_groups(cfg: &ResolvedConfig, args: GroupListArgs) -> Result<()> {
    let as_json = args.json;

    if cfg.socket_path.exists()
        && let Ok(resp) = rpc_call(&cfg.socket_path, &ControlRequest::ListGroups).await
    {
        let groups = resp
            .get("groups")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        if as_json {
            let items: Vec<serde_json::Value> = groups
                .iter()
                .map(|g| {
                    serde_json::json!({
                        "slug": g.get("slug").and_then(|v| v.as_str()),
                        "name": g.get("name").and_then(|v| v.as_str()),
                        "markdown_dir": g.get("markdown_dir").and_then(|v| v.as_str()),
                    })
                })
                .collect();
            println!(
                "{}",
                serde_json::to_string_pretty(&serde_json::json!({ "ok": true, "groups": items }))?
            );
            return Ok(());
        }
        if groups.is_empty() {
            println!("No groups joined.");
            return Ok(());
        }
        for g in groups {
            let name = g
                .get("name")
                .and_then(|v| v.as_str())
                .unwrap_or("(unnamed)");
            let slug = g.get("slug").and_then(|v| v.as_str()).unwrap_or("-");
            let md = g.get("markdown_dir").and_then(|v| v.as_str()).unwrap_or("");
            println!("{slug}\t{name}\t{md}");
        }
        return Ok(());
    }

    let scanned = scan_disk_groups(&cfg.groups_dir)?;
    let slugs = spiti_host::config::compute_group_slugs(&scanned);
    if as_json {
        let items: Vec<serde_json::Value> = scanned
            .iter()
            .map(|(id, name)| {
                let slug = slugs.get(id).cloned().flatten();
                let md = slug
                    .as_deref()
                    .map(|s| cfg.groups_dir.join(s).join("markdown"))
                    .unwrap_or_else(|| cfg.groups_dir.join(id.to_string()).join("markdown"));
                serde_json::json!({
                    "slug": slug,
                    "name": name,
                    "markdown_dir": md.to_string_lossy(),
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
        let slug = slugs
            .get(&id)
            .cloned()
            .flatten()
            .unwrap_or_else(|| "-".into());
        let md = if slug != "-" {
            cfg.groups_dir.join(&slug).join("markdown")
        } else {
            cfg.groups_dir.join(id.to_string()).join("markdown")
        };
        println!("{slug}\t{display}\t{}", md.display());
    }
    Ok(())
}

async fn run_leave(cfg: &ResolvedConfig, args: GroupLeaveArgs) -> Result<()> {
    let selector = args.group.as_str();
    let _lock = lock_group_changes(&cfg.groups_dir)?;
    let group_id = resolve_disk_group_id(&cfg.groups_dir, selector)?;
    let scanned = scan_disk_groups(&cfg.groups_dir)?;
    let slugs = spiti_host::config::compute_group_slugs(&scanned);
    let label = slugs
        .get(&group_id)
        .cloned()
        .flatten()
        .unwrap_or_else(|| selector.trim().to_owned());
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
    println!("Left group {label}");
    Ok(())
}

async fn run_group(action: GroupCommand) -> Result<()> {
    match action {
        GroupCommand::List(args) => {
            let cfg = args.daemon.load_config()?;
            run_groups(&cfg, args).await
        }
        GroupCommand::Join(args) => {
            let cfg = args.daemon.load_config()?;
            run_join(&cfg, args).await
        }
        GroupCommand::Leave(args) => {
            let cfg = args.daemon.load_config()?;
            run_leave(&cfg, args).await
        }
        GroupCommand::Create(args) => {
            let cfg = args.daemon.load_config()?;
            let name = label(&args.name)?;
            let display_name = label(&args.display_name)?;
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
            let scanned = scan_disk_groups(&cfg.groups_dir)?;
            let slugs = spiti_host::config::compute_group_slugs(&scanned);
            let label = slugs
                .get(&parsed_id)
                .cloned()
                .flatten()
                .unwrap_or_else(|| slugify_group_name(name));
            if cfg.socket_path.exists() {
                let _ = rpc_call(
                    &cfg.socket_path,
                    &ControlRequest::ReloadGroup {
                        group_id: parsed_id.to_string(),
                    },
                )
                .await;
            }
            println!("{label}");
            Ok(())
        }
        GroupCommand::Invite(args) => {
            let cfg = args.daemon.load_config()?;
            let group_id = resolve_disk_group_id(&cfg.groups_dir, &args.group)?;
            let db_path = cfg
                .groups_dir
                .join(group_id.to_string())
                .join("workspace.sqlite");
            let peer = LocalNotes::open(db_path.to_string_lossy().into_owned())?;
            let token = match args.name {
                Some(recipient) => peer.issue_invite(label(&recipient)?.to_owned())?,
                None => peer.issue_folder_invite()?,
            };
            println!("{token}");
            Ok(())
        }
    }
}

async fn run_hooks(action: HookCommand) -> Result<()> {
    match action {
        HookCommand::List(args) => {
            let cfg = args.daemon.load_config()?;
            run_hooks_list(&cfg, args.json)
        }
        HookCommand::Test(args) => {
            let cfg = args.daemon.load_config()?;
            run_hooks_test(&cfg, args).await
        }
        HookCommand::Log(args) => {
            let cfg = args.daemon.load_config()?;
            run_hooks_log(&cfg, args)
        }
    }
}

fn run_hooks_list(cfg: &ResolvedConfig, as_json: bool) -> Result<()> {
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
        let action_summary = match &hook.action {
            spiti_host::config::HookAction::Command(cmd) => cmd.join(" "),
            spiti_host::config::HookAction::AppCommand(ac) => {
                format!("app:{}", ac.command_id)
            }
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
            action_summary
        );
    }
    Ok(())
}

async fn run_hooks_test(cfg: &ResolvedConfig, args: HookTestArgs) -> Result<()> {
    let hook_id = args.hook_id;
    let group_id = match args.group.resolved() {
        Some(sel) => resolve_disk_group_id(&cfg.groups_dir, &sel)?,
        None => {
            let groups = scan_disk_groups(&cfg.groups_dir)?;
            match groups.as_slice() {
                [] => bail!("no groups are joined yet; run 'spiti group join <invite>' first"),
                [(only, _)] => *only,
                many => {
                    let slugs = spiti_host::config::compute_group_slugs(many);
                    let mut available: Vec<String> = many
                        .iter()
                        .map(|(id, name)| {
                            slugs
                                .get(id)
                                .cloned()
                                .flatten()
                                .or_else(|| name.clone())
                                .unwrap_or_else(|| id.to_string())
                        })
                        .collect();
                    available.sort();
                    bail!(
                        "multiple groups are active; pass --group <GROUP> or set SPITI_GROUP. Available: {}",
                        available.join(", ")
                    );
                }
            }
        }
    };
    let scanned_for_label = scan_disk_groups(&cfg.groups_dir)?;
    let group_sel = spiti_host::config::compute_group_slugs(&scanned_for_label)
        .get(&group_id)
        .cloned()
        .flatten()
        .unwrap_or_else(|| group_id.to_string());
    let raw_path = args.path;
    let event = args.event;
    let dry_run = args.dry_run;
    let force_vec: Vec<ForceOption> = args.force.into_iter().map(ForceOption::from).collect();
    let force_flags = ForceFlags::from_slice(&force_vec);
    let force = force_flags.has(ForceOption::IgnoreHookFilter);
    let as_json = args.json;

    let hook = cfg
        .hooks
        .iter()
        .find(|h| h.id == hook_id)
        .with_context(|| format!("unknown hook '{hook_id}'"))?
        .clone();

    let group_dir = cfg.groups_dir.join(group_id.to_string());
    let db_path = group_dir.join("workspace.sqlite");
    let markdown_dir = group_dir.join("markdown");

    let peer = std::sync::Arc::new(LocalNotes::open(db_path.to_string_lossy().into_owned())?);
    let local_endpoint: iroh::EndpointId = peer
        .endpoint_id()
        .parse()
        .context("parse local endpoint id")?;
    let mut store = CheckpointStore::open(&db_path)?;
    let group_name = if store.contains(PEOPLE_ROOM)? {
        Some(People::load(&store.load(PEOPLE_ROOM)?.document)?.group.name)
    } else {
        None
    };

    let catalog = HookSearchCatalog::load(&mut store)?;
    let (logical_path, existing, hint) = catalog.resolve_note_with_hint(&raw_path)?;
    let (canonical_path, note_uuid) = match existing {
        Some(entry) => (entry.path.as_str().to_owned(), entry.document),
        None if event == HookEvent::NoteDeleted => (
            logical_path.storage_path_for_create()?.as_str().to_owned(),
            Uuid::nil(),
        ),
        None => bail!(
            "{} in group '{group_sel}'",
            missing_note_error(&logical_path, hint.as_ref())
        ),
    };

    let mut ctx = build_note_context_from_store(
        &peer,
        &store,
        &catalog,
        group_id,
        group_name,
        &markdown_dir,
        local_endpoint,
        note_uuid,
        canonical_path,
        event,
        false,
    )?;
    if hook.enabled && !hook.attachment_kinds.is_empty() {
        catalog.populate_attachment_kinds(&store, &mut ctx);
    }
    let mut decision = evaluate_hook(&hook, &ctx);
    let mut search_error: Option<String> = None;
    if decision.matched {
        let scope = catalog.scope(&mut store, hook.view_path.as_deref(), &ctx.path, None);
        let search_outcome = match scope {
            Ok(scope) if scope.is_archived() => Ok(false),
            Ok(scope) if hook.has_search_query() => {
                evaluate_search_query(&hook, &ctx, &ctx.search_roster, scope).await
            }
            Ok(_) => Ok(true),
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
                Some(std::sync::Arc::clone(&peer)),
                None,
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

fn run_hooks_log(cfg: &ResolvedConfig, args: HookLogArgs) -> Result<()> {
    let limit = args.limit;
    let as_json = args.json;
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
        _ => bail!("ambiguous group '{trimmed}'; specify the disambiguated slug"),
    }
}

async fn rpc_call(socket: &Path, request: &ControlRequest) -> Result<serde_json::Value> {
    rpc_call_with_timeout(socket, request, Some(Duration::from_secs(60))).await
}

async fn rpc_call_with_timeout(
    socket: &Path,
    request: &ControlRequest,
    read_timeout: Option<Duration>,
) -> Result<serde_json::Value> {
    rpc_call_inner(socket, request, read_timeout, true).await
}

async fn rpc_call_inner(
    socket: &Path,
    request: &ControlRequest,
    read_timeout: Option<Duration>,
    allow_autostart: bool,
) -> Result<serde_json::Value> {
    let line = rpc_exchange_line(socket, request, read_timeout, allow_autostart).await?;
    decode_rpc_reply(&line)
}

fn decode_rpc_reply(line: &str) -> Result<serde_json::Value> {
    let value: serde_json::Value = serde_json::from_str(line)?;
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

struct TrueOnly;

impl<'de> serde::Deserialize<'de> for TrueOnly {
    fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let value = bool::deserialize(deserializer)?;
        if value {
            Ok(Self)
        } else {
            Err(serde::de::Error::custom("expected ok=true"))
        }
    }
}

#[derive(serde::Deserialize)]
#[serde(untagged)]
enum RpcReply<T> {
    Ok {
        #[allow(dead_code)]
        ok: TrueOnly,
        #[serde(flatten)]
        body: T,
    },
    Err {
        #[allow(dead_code)]
        ok: bool,
        #[serde(default)]
        error: Option<String>,
        #[serde(default)]
        message: Option<String>,
    },
}

async fn rpc_call_typed_inner<T: serde::de::DeserializeOwned>(
    socket: &Path,
    request: &ControlRequest,
    read_timeout: Option<Duration>,
    allow_autostart: bool,
) -> Result<T> {
    let line = rpc_exchange_line(socket, request, read_timeout, allow_autostart).await?;
    match serde_json::from_str::<RpcReply<T>>(&line)? {
        RpcReply::Ok { body, .. } => Ok(body),
        RpcReply::Err { error, message, .. } => {
            let code = error.as_deref().unwrap_or("error");
            let msg = message.as_deref().unwrap_or("request failed");
            bail!("{code}: {msg}");
        }
    }
}

async fn rpc_exchange_line(
    socket: &Path,
    request: &ControlRequest,
    read_timeout: Option<Duration>,
    allow_autostart: bool,
) -> Result<String> {
    let stream = match timeout(Duration::from_secs(5), UnixStream::connect(socket)).await {
        Ok(Ok(stream)) => stream,
        Ok(Err(err))
            if allow_autostart
                && matches!(
                    err.kind(),
                    std::io::ErrorKind::NotFound | std::io::ErrorKind::ConnectionRefused
                ) =>
        {
            spiti_host::node_launch::ensure_socket_ready_or_autostart(
                socket,
                spiti_host::node_launch::AutoStartTarget::ControlHost,
            )
            .await?;
            timeout(Duration::from_secs(5), UnixStream::connect(socket))
                .await
                .with_context(|| {
                    format!("timed out connecting to Spiti socket {}", socket.display())
                })?
                .with_context(|| {
                    format!("could not connect to Spiti socket {}", socket.display())
                })?
        }
        Ok(Err(err)) => {
            return Err(err).with_context(|| {
                format!("could not connect to Spiti socket {}", socket.display())
            });
        }
        Err(_) => {
            bail!("timed out connecting to Spiti socket {}", socket.display());
        }
    };
    exchange_rpc_on_stream(stream, request, read_timeout).await
}

pub(crate) async fn send_run_request(
    socket: &Path,
    request: &ControlRequest,
) -> Result<serde_json::Value> {
    let stream = timeout(Duration::from_secs(5), UnixStream::connect(socket))
        .await
        .context("command owner unavailable (daemon connection timed out)")?
        .context("command owner unavailable (could not connect to daemon)")?;
    let line = exchange_rpc_on_stream(stream, request, Some(Duration::from_secs(60)))
        .await
        .context("lost the daemon response to run; execution outcome is unknown")?;
    ensure!(
        line.ends_with('\n'),
        "incomplete daemon response to run; execution outcome is unknown"
    );
    decode_rpc_reply(&line)
}

async fn exchange_rpc_on_stream(
    stream: UnixStream,
    request: &ControlRequest,
    read_timeout: Option<Duration>,
) -> Result<String> {
    let (read_half, mut write_half) = stream.into_split();
    let mut payload = serde_json::to_vec(request)?;
    payload.push(b'\n');
    write_half.write_all(&payload).await?;
    write_half.flush().await?;
    let mut reader = BufReader::new(read_half);
    let mut line = String::new();
    let n = match read_timeout {
        Some(dur) => timeout(dur, reader.read_line(&mut line))
            .await
            .context("timed out waiting for Spiti daemon response")??,
        None => reader.read_line(&mut line).await?,
    };
    ensure!(n > 0, "empty response from Spiti daemon socket");
    Ok(line)
}

async fn run_watch(socket: &Path, group: Option<String>, args: WatchArgs) -> Result<()> {
    let deadline = args
        .timeout
        .map(|secs| std::time::Instant::now() + Duration::from_secs(secs));
    let mut attempts = 0usize;
    let resp = loop {
        let remaining_secs = deadline.map(|dl| {
            dl.saturating_duration_since(std::time::Instant::now())
                .as_secs()
                .max(1)
        });
        let read_timeout = remaining_secs.map(|secs| Duration::from_secs(secs.saturating_add(10)));
        match rpc_call_with_timeout(
            socket,
            &ControlRequest::Watch {
                group: group.clone(),
                path: args.path.clone(),
                ignore_agent_edits: args.ignore_agent_edits,
                timeout_secs: remaining_secs,
            },
            read_timeout,
        )
        .await
        {
            Ok(resp) => break resp,
            Err(err) if attempts < 3 && spiti_host::node_launch::is_restart_in_flight(socket) => {
                attempts += 1;
                if let Some(dl) = deadline
                    && std::time::Instant::now() >= dl
                {
                    return Err(err);
                }
                spiti_host::node_launch::ensure_socket_ready_or_autostart(
                    socket,
                    spiti_host::node_launch::AutoStartTarget::ControlHost,
                )
                .await?;
            }
            Err(err) => return Err(err),
        }
    };

    let status = resp
        .get("status")
        .and_then(|v| v.as_str())
        .unwrap_or("changed");
    if status == "timed_out" {
        if args.json {
            println!("{}", serde_json::to_string_pretty(&resp)?);
        } else {
            let watch_path = resp
                .get("watch_path")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            eprintln!("spiti watch: timed out waiting for {watch_path}");
        }
        std::process::exit(124);
    }

    if args.json {
        println!("{}", serde_json::to_string_pretty(&resp)?);
    } else {
        let event = resp
            .get("event")
            .and_then(|v| v.as_str())
            .unwrap_or("updated");
        let path = resp.get("path").and_then(|v| v.as_str()).unwrap_or("");
        println!("{event} {path}");
    }
    Ok(())
}

async fn run_list(socket: &Path, group: Option<String>, args: ListArgs) -> Result<()> {
    let resp = rpc_call(
        socket,
        &ControlRequest::List {
            group,
            prefix: args.prefix,
        },
    )
    .await?;
    if args.json {
        println!("{}", serde_json::to_string_pretty(&resp)?);
    } else if let Some(notes) = resp.get("notes").and_then(|v| v.as_array()) {
        for note in notes {
            let path = note.get("path").and_then(|v| v.as_str()).unwrap_or("");
            println!("{path}");
        }
    }
    Ok(())
}

async fn run_read(socket: &Path, args: ReadArgs) -> Result<()> {
    let path = args.path.context("specify a note path or a Notes query")?;
    let (group, path) = match notes_peer::workspace_url::parse_spiti_url(path.trim().to_owned()) {
        notes_peer::workspace_url::FfiSpitiUrlParseResult::Valid {
            url: notes_peer::workspace_url::FfiSpitiUrl::Note { link: parsed },
        } => {
            ensure!(
                parsed.path != "/",
                "expected spiti://<workspace-address>/<path>"
            );
            let url_group = match parsed.workspace_address {
                notes_peer::workspace_url::FfiWorkspaceAddress::DefaultLocal => None,
                notes_peer::workspace_url::FfiWorkspaceAddress::Slug { slug } => Some(slug),
            };
            if let Some(flag) = args.group.explicit_flag() {
                let (selected, _) = spiti_commands::resolve_group(socket, Some(&flag)).await?;
                if let Some(ref linked_id) = url_group {
                    let (linked, _) =
                        spiti_commands::resolve_group(socket, Some(linked_id)).await?;
                    ensure!(
                        selected == linked,
                        "workspace flag conflicts with Spiti URL"
                    );
                }
            }
            (url_group, parsed.path)
        }
        notes_peer::workspace_url::FfiSpitiUrlParseResult::NotSpiti => {
            (args.group.resolved(), path)
        }
        notes_peer::workspace_url::FfiSpitiUrlParseResult::InvalidSpiti
        | notes_peer::workspace_url::FfiSpitiUrlParseResult::Valid { .. } => {
            bail!("expected canonical spiti://<workspace-address>/<path> URL")
        }
    };
    let as_json = args.json;
    let session_id = resolved_cli_session().map(|s| s.baseline_session_id);
    let mut resp = rpc_call(
        socket,
        &ControlRequest::Read {
            group,
            path,
            depth: args.depth,
            session_id,
            structured: as_json,
        },
    )
    .await?;
    if as_json {
        let exists = resp.get("exists").and_then(|v| v.as_bool()) != Some(false);
        if let Some(obj) = resp.as_object_mut()
            && obj.contains_key("content")
        {
            obj.remove("text");
            obj.remove("exists");
        }
        println!("{}", serde_json::to_string_pretty(&resp)?);
        if !exists {
            std::process::exit(1);
        }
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

async fn run_move(socket: &Path, group: Option<String>, args: MoveArgs) -> Result<()> {
    ensure!(
        !notes_peer::is_command_file_path(&args.src)
            && !notes_peer::is_command_file_path(&args.dst),
        "Use the command file editor to change a command title. Command file paths are immutable."
    );
    let resolved = resolved_cli_write_session();
    let session = resolved.as_ref().and_then(|s| s.attribution.clone());
    let baseline_session_id = resolved.map(|s| s.baseline_session_id);
    let force: Vec<ForceOption> = args.force.into_iter().map(ForceOption::from).collect();

    let resp = rpc_call(
        socket,
        &ControlRequest::Move {
            group,
            from: args.src,
            to: args.dst,
            dry_run: args.dry_run,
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

async fn run_attach(args: AttachArgs) -> Result<()> {
    let socket = args.socket.resolve_socket_path()?;
    let group = args.group.resolved();
    let mut bytes = Vec::new();
    if args.file.as_os_str() == "-" {
        stdin().read_to_end(&mut bytes)?;
    } else {
        ensure!(
            fs::metadata(&args.file)?.is_file(),
            "photo must be a regular file"
        );
        let mut file =
            fs::File::open(&args.file).with_context(|| format!("open {}", args.file.display()))?;
        file.read_to_end(&mut bytes)?;
    }
    ensure!(!bytes.is_empty(), "photo must not be empty");
    let response = rpc_call(
        &socket,
        &ControlRequest::Attach {
            group,
            path: args.path,
            image_base64: STANDARD.encode(bytes),
            alt: args.alt,
            session: env_session(),
        },
    )
    .await?;
    println!("{}", serde_json::to_string_pretty(&response)?);
    if has_blocked_tree_result(&response) {
        std::process::exit(3);
    }
    Ok(())
}

async fn run_attachments(args: AttachmentsArgs) -> Result<()> {
    let socket = args.socket.resolve_socket_path()?;
    let group = args.group.resolved();
    let response = rpc_call(
        &socket,
        &ControlRequest::Attachments {
            group,
            path: args.path,
            kind: args.kind.map(Into::into),
            materialize: args.materialize,
        },
    )
    .await?;
    if args.json {
        println!("{}", serde_json::to_string_pretty(&response)?);
    } else if let Some(items) = response.get("attachments").and_then(|v| v.as_array()) {
        for item in items {
            let kind = item.get("kind").and_then(|v| v.as_str()).unwrap_or("");
            let asset_path = item
                .get("asset_path")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            let local_path = item
                .get("local_path")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            if local_path.is_empty() {
                println!("{kind}\t{asset_path}");
            } else {
                println!("{kind}\t{asset_path}\t{local_path}");
            }
        }
    }
    Ok(())
}

async fn run_doctor(args: DoctorArgs) -> Result<()> {
    let socket = args.socket.resolve_socket_path()?;
    let group = args.group.resolved();
    let response = rpc_call(
        &socket,
        &ControlRequest::Doctor {
            group,
            fix: args.fix,
            prune_orphans: args.prune_orphans,
        },
    )
    .await?;
    let healthy = response
        .get("healthy")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);
    if args.json {
        println!("{}", serde_json::to_string_pretty(&response)?);
    } else {
        let checked_notes = response
            .get("checked_notes")
            .and_then(|v| v.as_u64())
            .unwrap_or(0);
        let checked_assets = response
            .get("checked_assets")
            .and_then(|v| v.as_u64())
            .unwrap_or(0);
        let error_count = response
            .get("error_count")
            .and_then(|v| v.as_u64())
            .unwrap_or(0);
        let warning_count = response
            .get("warning_count")
            .and_then(|v| v.as_u64())
            .unwrap_or(0);
        if let Some(fixed) = response.get("fixed").and_then(|v| v.as_array())
            && !fixed.is_empty()
        {
            println!("Fixed ({}):", fixed.len());
            for item in fixed {
                let msg = item.get("message").and_then(|v| v.as_str()).unwrap_or("");
                println!("  fixed: {msg}");
            }
        }
        if let Some(issues) = response.get("issues").and_then(|v| v.as_array())
            && !issues.is_empty()
        {
            println!("Issues ({error_count} error(s), {warning_count} warning(s)):");
            for item in issues {
                let severity = item
                    .get("severity")
                    .and_then(|v| v.as_str())
                    .unwrap_or("error");
                let msg = item.get("message").and_then(|v| v.as_str()).unwrap_or("");
                println!("  [{severity}] {msg}");
            }
            let has_fixable_errors = issues.iter().any(|i| {
                i.get("severity").and_then(|v| v.as_str()) == Some("error")
                    && i.get("fixable").and_then(|v| v.as_bool()) == Some(true)
            });
            if !args.fix && has_fixable_errors {
                println!("Run `spiti doctor --fix` to repair unambiguous issues.");
            }
        }
        if healthy && warning_count == 0 {
            println!("Healthy ({checked_notes} notes, {checked_assets} assets checked).");
        } else if healthy {
            println!(
                "No errors ({checked_notes} notes, {checked_assets} assets checked; {warning_count} warning(s))."
            );
        }
    }
    if !healthy {
        std::process::exit(1);
    }
    Ok(())
}

async fn run_apply(socket: &Path, group: Option<String>, args: ApplyArgs) -> Result<()> {
    let resolved = resolved_cli_write_session();
    let session = resolved.as_ref().and_then(|s| s.attribution.clone());
    let baseline_session_id = resolved.map(|s| s.baseline_session_id);
    let force: Vec<ForceOption> = args.force.into_iter().map(ForceOption::from).collect();

    let raw = match args.file.as_deref() {
        None | Some("-") => read_stdin_string()?,
        Some(path) => fs::read_to_string(path).with_context(|| format!("read {path}"))?,
    };
    let patches: OrderedPatches =
        serde_json::from_str(&raw).context("parse path-keyed JSON patch map")?;
    let resp = rpc_call(
        socket,
        &ControlRequest::TreeEdit {
            group,
            patches,
            dry_run: args.dry_run,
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

async fn run_edit(socket: &Path, group: Option<String>, args: EditArgs) -> Result<()> {
    let resolved = resolved_cli_write_session();
    let session = resolved.as_ref().and_then(|s| s.attribution.clone());
    let baseline_session_id = resolved.map(|s| s.baseline_session_id);
    let force: Vec<ForceOption> = args.force.into_iter().map(ForceOption::from).collect();

    let target_path = args.tree_path;
    let mut patch = NodePatch::default();
    if args.check {
        patch.checked = Some(true);
    } else if args.uncheck {
        patch.checked = Some(false);
    }
    if args.delete {
        patch.delete = Some(true);
    }
    if !args.add.is_empty() {
        patch.add = Some(args.add.into_iter().map(ItemInput::Plain).collect());
    }
    if !args.add_to.is_empty() {
        patch.add_to = args.add_to;
    }
    for kv in args.prop {
        patch
            .properties
            .insert(kv.key, serde_json::Value::String(kv.value));
    }
    for kv in args.prop_json {
        patch.properties.insert(kv.key, kv.value);
    }
    for key in args.unset_prop {
        patch.properties.insert(key, serde_json::Value::Null);
    }
    for pair in args.replace.chunks_exact(2) {
        patch.replace.push(ReplaceSpec {
            old: pair[0].clone(),
            new: pair[1].clone(),
        });
    }
    if let Some(file) = args.content_file {
        let text = read_file_or_stdin(&file)?;
        patch.content = Some(ContentInput::Markdown(text));
    }

    let patches = OrderedPatches(vec![(target_path, patch)]);
    let resp = rpc_call(
        socket,
        &ControlRequest::TreeEdit {
            group,
            patches,
            dry_run: args.dry_run,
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
