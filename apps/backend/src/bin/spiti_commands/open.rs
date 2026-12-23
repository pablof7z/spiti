use std::{
    collections::{BTreeMap, BTreeSet},
    env,
    fmt::Write as _,
    io::{Write, stdout},
    path::{Path, PathBuf},
    time::Duration,
};

use anyhow::{Context, Result, bail};
use notes_peer::plugins::spiti_plugin_api::{
    CommandDescriptor, CommandExecutionMode, CommandScope,
};
use serde::{Deserialize, Serialize};
use spiti_host::{
    config::ResolvedConfig,
    control_socket::ControlRequest,
    local_workspaces,
    open_resolver::{
        KnownWorkspaceRoot, OpenResolveInput, ResolvedOpenTarget, needs_default_workspace_probe,
        resolve_open_target,
    },
};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    net::UnixStream,
    time::timeout,
};
use uuid::Uuid;

use super::{resolve_group, rpc};
use crate::spiti_cli::{OpenArgs, RunArgs};

const MAC_APP_BUNDLE_ID: &str = "app.pfer.spiti";
const IPC_IO_TIMEOUT: Duration = Duration::from_secs(5);
const DISCOVERY_TIMEOUT: Duration = Duration::from_secs(2);
const COMPLETION_TIMEOUT: Duration = Duration::from_millis(500);

use spiti_host::mac_ipc::{MacUiCommandRequest, MacUiCommandResponse};

#[derive(Debug, Serialize)]
struct NavigateParams<'a> {
    #[serde(skip_serializing_if = "Option::is_none")]
    group: Option<String>,
    path: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    disposition: Option<&'static str>,
    activate: bool,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct OpenFolderParams<'a> {
    folder: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    path: Option<&'a str>,
    create_if_missing: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    disposition: Option<&'static str>,
    activate: bool,
}

#[derive(Debug, Serialize)]
struct OpenUriParams<'a> {
    uri: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    disposition: Option<&'static str>,
    activate: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
struct EndpointDiscoveryStatus {
    status: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    detail: Option<String>,
    command_count: usize,
}

#[derive(Debug, Clone, Serialize)]
struct DiscoveryReport {
    ok: bool,
    commands: Vec<CommandDescriptor>,
    endpoints: BTreeMap<String, EndpointDiscoveryStatus>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    collisions: Vec<String>,
}

pub(crate) async fn open(
    socket: &Path,
    explicit_flag: Option<&str>,
    env_selector: Option<&str>,
    args: OpenArgs,
) -> Result<()> {
    let cwd = env::current_dir().context("could not determine current working directory")?;
    let home_dir = env::var_os("HOME")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from);
    let known_roots = collect_known_workspace_roots();

    let needs_default_probe = needs_default_workspace_probe(&args.path, &cwd, explicit_flag);

    let (default_group_id, default_logical_paths) = if needs_default_probe {
        probe_default_workspace_paths(socket, env_selector).await
    } else {
        (None, BTreeSet::new())
    };

    let resolved = resolve_open_target(
        &OpenResolveInput {
            raw_target: &args.path,
            cwd: &cwd,
            home_dir: home_dir.as_deref(),
            explicit_workspace_flag: explicit_flag,
            env_workspace: env_selector,
            known_roots: &known_roots,
            has_default_workspace: default_group_id.is_some(),
        },
        |candidate| default_logical_paths.contains(candidate.as_str()),
    )?;

    let disposition = disposition_query_value(&args);

    match resolved {
        ResolvedOpenTarget::WorkspacePath {
            group_id,
            selector,
            logical_path,
        } => {
            let (resolved_group_id, resolved_group_label) = match group_id.or(default_group_id) {
                Some(id) if selector.is_none() && !args.print_url => (Some(id), None),
                Some(id) if selector.is_none() => {
                    let id_str = id.hyphenated().to_string();
                    match resolve_group(socket, Some(&id_str)).await {
                        Ok((resolved_id, label)) => (Some(resolved_id), Some(label)),
                        Err(err) => return Err(err),
                    }
                }
                _ => match resolve_group(socket, selector.as_deref()).await {
                    Ok((id, label)) => (Some(id), Some(label)),
                    // Allow `spiti open /` without -w when daemon is stopped (Mac app navigates active workspace).
                    Err(_)
                        if explicit_flag.is_none()
                            && logical_path.as_str() == "/"
                            && !args.print_url =>
                    {
                        (None, None)
                    }
                    Err(err) => return Err(err),
                },
            };

            if args.print_url {
                let label = resolved_group_label.context(
                    "could not resolve workspace name for --print-url; pass -w <workspace> or start `spiti headless`",
                )?;
                let url = build_open_url(&label, logical_path.as_str(), disposition);
                writeln!(stdout().lock(), "{url}")?;
                return Ok(());
            }

            let request = MacUiCommandRequest {
                command: "navigate".to_owned(),
                params: Some(NavigateParams {
                    group: resolved_group_id.map(|id| id.hyphenated().to_string()),
                    path: logical_path.as_str(),
                    disposition,
                    activate: !args.background,
                }),
            };
            let _ = send_app_command(&request, args.background, "open").await?;
            Ok(())
        }
        ResolvedOpenTarget::LocalDirectory {
            canonical_dir,
            relative_path,
            create_if_missing,
        } => {
            let folder_str = canonical_dir.to_string_lossy().into_owned();
            if args.print_url {
                let url = build_open_folder_url(
                    &folder_str,
                    relative_path.as_deref(),
                    create_if_missing,
                    disposition,
                );
                writeln!(stdout().lock(), "{url}")?;
                return Ok(());
            }

            let request = MacUiCommandRequest {
                command: "open-folder".to_owned(),
                params: Some(OpenFolderParams {
                    folder: &folder_str,
                    path: relative_path.as_deref(),
                    create_if_missing,
                    disposition,
                    activate: !args.background,
                }),
            };
            let _ = send_app_command(&request, args.background, "open").await?;
            Ok(())
        }
        ResolvedOpenTarget::Uri { uri } => {
            if args.print_url {
                let printed = format_uri_for_print(&uri, disposition);
                writeln!(stdout().lock(), "{printed}")?;
                return Ok(());
            }

            let request = MacUiCommandRequest {
                command: "open-uri".to_owned(),
                params: Some(OpenUriParams {
                    uri: &uri,
                    disposition,
                    activate: !args.background,
                }),
            };
            let _ = send_app_command(&request, args.background, "open").await?;
            Ok(())
        }
    }
}

fn format_uri_for_print(uri: &str, disposition: Option<&str>) -> String {
    match disposition {
        Some(disp) => notes_peer::workspace_url::apply_spiti_uri_disposition(uri, disp),
        None => uri.to_owned(),
    }
}

fn collect_known_workspace_roots() -> Vec<KnownWorkspaceRoot> {
    let mut roots = Vec::new();
    // 1. Daemon-managed synced group markdown roots (~/spiti/groups/<uuid>/markdown).
    if let Ok(cfg) = ResolvedConfig::load(None, None, None)
        && let Ok(entries) = std::fs::read_dir(&cfg.groups_dir)
    {
        for entry in entries.flatten() {
            let name = entry.file_name();
            let Some(name_str) = name.to_str() else {
                continue;
            };
            let Ok(group_id) = Uuid::parse_str(name_str) else {
                continue;
            };
            let md_dir = entry.path().join("markdown");
            if let Ok(canonical) = std::fs::canonicalize(&md_dir)
                && canonical.is_dir()
            {
                roots.push(KnownWorkspaceRoot {
                    canonical_root: canonical,
                    synced_group_id: Some(group_id),
                });
            }
        }
    }
    // 2. Registered local directory workspaces (~/.spiti/workspaces.json).
    if let Ok(base_dir) = local_workspaces::default_workspaces_base_dir()
        && let Ok(records) = local_workspaces::load_registry(&base_dir)
    {
        for record in records {
            let canonical = std::fs::canonicalize(&record.root_path)
                .unwrap_or_else(|_| PathBuf::from(&record.root_path));
            let synced_group_id = record
                .group_id
                .as_deref()
                .and_then(|raw| Uuid::parse_str(raw).ok());
            roots.push(KnownWorkspaceRoot {
                canonical_root: canonical,
                synced_group_id,
            });
        }
    }
    roots
}

async fn probe_default_workspace_paths(
    socket: &Path,
    env_selector: Option<&str>,
) -> (Option<Uuid>, BTreeSet<String>) {
    let Ok((group_id, _)) = resolve_group(socket, env_selector).await else {
        return (None, BTreeSet::new());
    };
    let mut prefixes = BTreeSet::new();
    let req = ControlRequest::List {
        group: Some(group_id.hyphenated().to_string()),
        prefix: None,
    };
    if let Ok(value) = rpc(socket, &req).await
        && let Some(notes) = value.get("notes").and_then(|v| v.as_array())
    {
        for note in notes {
            let Some(raw) = note
                .get("path")
                .or_else(|| note.get("logical_path"))
                .and_then(|v| v.as_str())
            else {
                continue;
            };
            let normalized = raw
                .strip_suffix(".md")
                .or_else(|| raw.strip_suffix(".MD"))
                .unwrap_or(raw);
            let clean = if normalized.starts_with('/') {
                normalized.to_owned()
            } else {
                format!("/{normalized}")
            };
            let segments: Vec<&str> = clean
                .trim_start_matches('/')
                .split('/')
                .filter(|s| !s.is_empty())
                .collect();
            for len in 1..=segments.len() {
                prefixes.insert(format!("/{}", segments[..len].join("/")));
            }
        }
    }
    (Some(group_id), prefixes)
}

pub(crate) async fn run_app_command(
    daemon_socket: &Path,
    selector: Option<&str>,
    args: RunArgs,
) -> Result<()> {
    if args.complete {
        let prefix = args
            .command
            .as_deref()
            .unwrap_or("")
            .trim()
            .to_ascii_lowercase();
        let report = discover_commands(daemon_socket, COMPLETION_TIMEOUT).await;
        let mut out = stdout().lock();
        for cmd in report.commands {
            if prefix.is_empty() || cmd.id.starts_with(&prefix) {
                writeln!(out, "{}", cmd.id)?;
            }
        }
        return Ok(());
    }

    if args.list {
        let report = discover_commands(daemon_socket, DISCOVERY_TIMEOUT).await;
        if report.commands.is_empty() && report.endpoints.values().all(|ep| ep.status != "ok") {
            let summary = report
                .endpoints
                .iter()
                .map(|(k, v)| {
                    format!(
                        "{k}: {}{}",
                        v.status,
                        v.detail
                            .as_deref()
                            .map(|d| format!(" ({d})"))
                            .unwrap_or_default()
                    )
                })
                .collect::<Vec<_>>()
                .join("; ");
            bail!("no command registries reachable ({summary})");
        }
        if args.json {
            writeln!(
                stdout().lock(),
                "{}",
                serde_json::to_string_pretty(&report)?
            )?;
        } else {
            print_command_table(&report)?;
        }
        return Ok(());
    }

    let raw_command = args.command.as_deref().unwrap_or("").trim();
    if raw_command.is_empty() {
        bail!("command ID cannot be empty");
    }
    let command_id = raw_command.to_ascii_lowercase();

    // Connect-only discovery to check ownership and reject cross-endpoint collisions
    // without launching the Mac app.
    let discovery = discover_commands(daemon_socket, DISCOVERY_TIMEOUT).await;
    if discovery.collisions.contains(&command_id) {
        bail!(
            "command ID '{command_id}' is registered by both the daemon and the Mac app; resolve the duplicate registration before executing"
        );
    }

    let parsed_arguments = parse_run_arguments(&args.args)?;

    let daemon_owned = discovery
        .commands
        .iter()
        .find(|c| c.id == command_id && c.source.as_deref() == Some("daemon"))
        .cloned();

    if let Some(desc) = daemon_owned {
        return execute_daemon_plugin_command(
            daemon_socket,
            selector,
            &desc.id,
            &args,
            &parsed_arguments,
        )
        .await;
    }

    // Fallback: if daemon wasn't reachable for discovery or predates `list_commands`,
    // check if `command_id` matches a compiled Rust plugin action (`plugin.<id>.<action>`).
    if let Some((plugin_id, action)) = parse_compiled_daemon_plugin_command(&command_id) {
        return execute_daemon_plugin_action(
            daemon_socket,
            selector,
            &plugin_id,
            &action,
            &args,
            &parsed_arguments,
        )
        .await;
    }

    let request = spiti_host::mac_ipc::MacUiCommandRequest {
        command: "run".to_owned(),
        params: Some(spiti_host::mac_ipc::MacUiRunParams {
            id: command_id.clone(),
            activate: !args.background,
            path: args.path.clone(),
            invocation_context: None,
            arguments: parsed_arguments,
        }),
    };
    let response = send_app_command(&request, args.background, "run").await?;
    render_command_result(&command_id, response.result.as_ref(), args.json)
}

fn parse_run_arguments(raw_args: &[String]) -> Result<serde_json::Map<String, serde_json::Value>> {
    let mut map = serde_json::Map::new();
    for token in raw_args {
        let (key, value) = if let Some((k, v)) = token.split_once(":=") {
            let trimmed_key = k.trim();
            if trimmed_key.is_empty() {
                bail!("invalid argument '{token}': key cannot be empty");
            }
            let parsed: serde_json::Value = serde_json::from_str(v)
                .with_context(|| format!("invalid JSON value for argument '{trimmed_key}': {v}"))?;
            (trimmed_key.to_owned(), parsed)
        } else if let Some((k, v)) = token.split_once('=') {
            let trimmed_key = k.trim();
            if trimmed_key.is_empty() {
                bail!("invalid argument '{token}': key cannot be empty");
            }
            (
                trimmed_key.to_owned(),
                serde_json::Value::String(v.to_owned()),
            )
        } else {
            bail!("invalid argument '{token}': expected `key=value` or `key:=<json>`");
        };
        if map.contains_key(&key) {
            bail!("duplicate argument key '{key}'");
        }
        map.insert(key, value);
    }
    Ok(map)
}

fn render_command_result(
    command_id: &str,
    result: Option<&serde_json::Value>,
    as_json: bool,
) -> Result<()> {
    let mut out = stdout().lock();
    if as_json {
        let envelope = serde_json::json!({
            "ok": true,
            "command": command_id,
            "result": result.cloned().unwrap_or(serde_json::Value::Null),
        });
        writeln!(out, "{}", serde_json::to_string_pretty(&envelope)?)?;
        return Ok(());
    }
    match result {
        None | Some(serde_json::Value::Null) => {}
        Some(serde_json::Value::String(s)) => {
            writeln!(out, "{s}")?;
        }
        Some(other) => {
            writeln!(out, "{}", serde_json::to_string_pretty(other)?)?;
        }
    }
    Ok(())
}

fn parse_compiled_daemon_plugin_command(command_id: &str) -> Option<(String, String)> {
    let (plugin_id, action) =
        notes_peer::spiti_plugin_api::parse_canonical_plugin_command_id(command_id)?;
    let registry = notes_peer::plugins::PluginRegistry::from_compiled();
    let desc = registry.descriptor(plugin_id)?;
    if desc.capabilities.provides_note_actions {
        Some((plugin_id.to_owned(), action.to_owned()))
    } else {
        None
    }
}

async fn execute_daemon_plugin_command(
    daemon_socket: &Path,
    selector: Option<&str>,
    command_id: &str,
    args: &RunArgs,
    parsed_arguments: &serde_json::Map<String, serde_json::Value>,
) -> Result<()> {
    let rest = command_id
        .strip_prefix("plugin.")
        .context("daemon command must use plugin.<plugin_id>.<action>")?;
    let (plugin_id, action) = rest
        .split_once('.')
        .context("daemon command must use plugin.<plugin_id>.<action>")?;
    execute_daemon_plugin_action(
        daemon_socket,
        selector,
        plugin_id,
        action,
        args,
        parsed_arguments,
    )
    .await
}

async fn execute_daemon_plugin_action(
    daemon_socket: &Path,
    selector: Option<&str>,
    plugin_id: &str,
    action: &str,
    args: &RunArgs,
    parsed_arguments: &serde_json::Map<String, serde_json::Value>,
) -> Result<()> {
    let command_id = format!("plugin.{plugin_id}.{action}");
    let path = args
        .path
        .as_deref()
        .map(str::trim)
        .filter(|p| !p.is_empty())
        .with_context(|| format!("`spiti run {command_id}` requires `--path <PATH>`"))?
        .to_owned();
    let payload_json = serde_json::Value::Object(parsed_arguments.clone()).to_string();
    let author = args
        .author
        .clone()
        .or_else(|| env::var("SPITI_SESSION_ID").ok())
        .unwrap_or_else(|| "agent".to_string());
    let role = args.role.clone().unwrap_or_else(|| "agent".to_string());
    let resp = rpc(
        daemon_socket,
        &ControlRequest::PluginAction {
            group: selector.map(str::to_owned),
            plugin_id: plugin_id.to_owned(),
            action: action.to_owned(),
            path,
            payload_json,
            author,
            role,
        },
    )
    .await?;
    let ok = resp
        .get("ok")
        .and_then(serde_json::Value::as_bool)
        .unwrap_or(true);
    let inner = resp.get("result");
    if !ok {
        let detail = inner
            .and_then(|v| v.get("error").and_then(serde_json::Value::as_str))
            .map(ToOwned::to_owned)
            .or_else(|| inner.map(|v| v.to_string()))
            .unwrap_or_else(|| format!("command '{command_id}' failed"));
        bail!("{detail}");
    }
    render_command_result(&command_id, inner, args.json)
}

async fn discover_commands(daemon_socket: &Path, io_timeout: Duration) -> DiscoveryReport {
    let (daemon_res, mac_res) = tokio::join!(
        query_daemon_commands(daemon_socket, io_timeout),
        query_mac_app_commands_connect_only(io_timeout),
    );
    merge_discovery_results(daemon_res, mac_res)
}

async fn query_daemon_commands(
    daemon_socket: &Path,
    io_timeout: Duration,
) -> (Vec<CommandDescriptor>, EndpointDiscoveryStatus) {
    match timeout(
        io_timeout,
        super::super::send_rpc_connect_only(daemon_socket, &ControlRequest::ListCommands),
    )
    .await
    {
        Ok(Ok(val)) => {
            if let Some(cmds_val) = val.get("commands").cloned() {
                match serde_json::from_value::<Vec<CommandDescriptor>>(cmds_val) {
                    Ok(mut cmds) => {
                        for c in &mut cmds {
                            if c.source.is_none() {
                                c.source = Some("daemon".to_string());
                            }
                        }
                        let count = cmds.len();
                        (
                            cmds,
                            EndpointDiscoveryStatus {
                                status: "ok".to_string(),
                                detail: None,
                                command_count: count,
                            },
                        )
                    }
                    Err(err) => (
                        Vec::new(),
                        EndpointDiscoveryStatus {
                            status: "error".to_string(),
                            detail: Some(format!("invalid commands payload: {err}")),
                            command_count: 0,
                        },
                    ),
                }
            } else {
                (
                    Vec::new(),
                    EndpointDiscoveryStatus {
                        status: "unsupported".to_string(),
                        detail: Some("daemon response missing commands array".to_string()),
                        command_count: 0,
                    },
                )
            }
        }
        Ok(Err(err)) => {
            let msg = err.to_string();
            let status = if msg.contains("unknown variant") || msg.contains("invalid_request") {
                "unsupported"
            } else {
                "unreachable"
            };
            (
                Vec::new(),
                EndpointDiscoveryStatus {
                    status: status.to_string(),
                    detail: Some(msg),
                    command_count: 0,
                },
            )
        }
        Err(_) => (
            Vec::new(),
            EndpointDiscoveryStatus {
                status: "unreachable".to_string(),
                detail: Some("timed out waiting for daemon".to_string()),
                command_count: 0,
            },
        ),
    }
}

#[cfg(any(target_os = "macos", target_abi = "macabi"))]
async fn query_mac_app_commands_connect_only(
    io_timeout: Duration,
) -> (Vec<CommandDescriptor>, EndpointDiscoveryStatus) {
    let sock_path = match resolve_app_socket_path() {
        Ok(p) => p,
        Err(err) => {
            return (
                Vec::new(),
                EndpointDiscoveryStatus {
                    status: "unreachable".to_string(),
                    detail: Some(err.to_string()),
                    command_count: 0,
                },
            );
        }
    };
    let req: MacUiCommandRequest<()> = MacUiCommandRequest {
        command: "list-commands".to_owned(),
        params: None,
    };
    let mut payload = match serde_json::to_vec(&req) {
        Ok(p) => p,
        Err(err) => {
            return (
                Vec::new(),
                EndpointDiscoveryStatus {
                    status: "error".to_string(),
                    detail: Some(err.to_string()),
                    command_count: 0,
                },
            );
        }
    };
    payload.push(b'\n');

    match timeout(io_timeout, send_once(&sock_path, &payload)).await {
        Ok(Ok(resp)) if resp.ok => {
            let mut cmds = resp.commands.unwrap_or_default();
            for c in &mut cmds {
                if c.source.is_none() {
                    c.source = Some("mac_app".to_string());
                }
            }
            let count = cmds.len();
            (
                cmds,
                EndpointDiscoveryStatus {
                    status: "ok".to_string(),
                    detail: None,
                    command_count: count,
                },
            )
        }
        Ok(Ok(resp)) => {
            let msg = resp
                .error
                .unwrap_or_else(|| "list-commands rejected".to_string());
            let status = if msg.to_ascii_lowercase().contains("unknown command") {
                "unsupported"
            } else {
                "error"
            };
            (
                Vec::new(),
                EndpointDiscoveryStatus {
                    status: status.to_string(),
                    detail: Some(msg),
                    command_count: 0,
                },
            )
        }
        Ok(Err(err)) => (
            Vec::new(),
            EndpointDiscoveryStatus {
                status: "unreachable".to_string(),
                detail: Some(err.to_string()),
                command_count: 0,
            },
        ),
        Err(_) => (
            Vec::new(),
            EndpointDiscoveryStatus {
                status: "unreachable".to_string(),
                detail: Some("timed out waiting for Mac app".to_string()),
                command_count: 0,
            },
        ),
    }
}

#[cfg(not(any(target_os = "macos", target_abi = "macabi")))]
async fn query_mac_app_commands_connect_only(
    _io_timeout: Duration,
) -> (Vec<CommandDescriptor>, EndpointDiscoveryStatus) {
    (
        Vec::new(),
        EndpointDiscoveryStatus {
            status: "unsupported".to_string(),
            detail: Some("Mac app IPC requires macOS".to_string()),
            command_count: 0,
        },
    )
}

fn merge_discovery_results(
    daemon: (Vec<CommandDescriptor>, EndpointDiscoveryStatus),
    mac_app: (Vec<CommandDescriptor>, EndpointDiscoveryStatus),
) -> DiscoveryReport {
    let mut endpoints = BTreeMap::new();
    endpoints.insert("daemon".to_string(), daemon.1);
    endpoints.insert("mac_app".to_string(), mac_app.1);

    let mut by_id: BTreeMap<String, CommandDescriptor> = BTreeMap::new();
    let mut collisions = BTreeSet::new();

    for cmd in daemon.0 {
        if by_id.contains_key(&cmd.id) {
            collisions.insert(cmd.id.clone());
        } else {
            by_id.insert(cmd.id.clone(), cmd);
        }
    }
    for cmd in mac_app.0 {
        if by_id.contains_key(&cmd.id) {
            collisions.insert(cmd.id.clone());
        } else {
            by_id.insert(cmd.id.clone(), cmd);
        }
    }

    DiscoveryReport {
        ok: collisions.is_empty(),
        commands: by_id.into_values().collect(),
        endpoints,
        collisions: collisions.into_iter().collect(),
    }
}

fn format_scope(scope: CommandScope) -> &'static str {
    match scope {
        CommandScope::App => "app",
        CommandScope::Window => "window",
        CommandScope::Path => "path",
    }
}

fn format_mode(mode: CommandExecutionMode) -> &'static str {
    match mode {
        CommandExecutionMode::Headless => "headless",
        CommandExecutionMode::Ui => "ui",
    }
}

fn print_command_table(report: &DiscoveryReport) -> Result<()> {
    let mut out = stdout().lock();
    let id_w = report
        .commands
        .iter()
        .map(|c| c.id.len())
        .max()
        .unwrap_or(10)
        .max(2);
    writeln!(
        out,
        "{:<id_w$}  {:<6}  {:<8}  {:<11}  TITLE",
        "ID", "SCOPE", "MODE", "STATUS"
    )?;
    for cmd in &report.commands {
        let status = if cmd.available {
            "available"
        } else {
            "unavailable"
        };
        let suffix = cmd
            .unavailable_reason
            .as_deref()
            .filter(|_| !cmd.available)
            .map(|r| format!(" ({r})"))
            .unwrap_or_default();
        writeln!(
            out,
            "{:<id_w$}  {:<6}  {:<8}  {:<11}  {}{}",
            cmd.id,
            format_scope(cmd.scope),
            format_mode(cmd.execution_mode),
            status,
            cmd.title,
            suffix
        )?;
    }
    if !report.collisions.is_empty() {
        writeln!(
            out,
            "\nWARNING: duplicate command IDs across registries: {}",
            report.collisions.join(", ")
        )?;
    }
    Ok(())
}

fn disposition_query_value(args: &OpenArgs) -> Option<&'static str> {
    if args.new_window {
        Some("new-window")
    } else if args.new_tab {
        Some("new-tab")
    } else if args.background_tab {
        Some("background-tab")
    } else {
        args.split.map(|dir| dir.query_value())
    }
}

pub(crate) fn build_open_url(
    group_label: &str,
    logical_path: &str,
    disposition: Option<&str>,
) -> String {
    let encoded_path = percent_encode_query_value(logical_path);
    let normalized_path = if encoded_path.starts_with('/') {
        encoded_path
    } else {
        format!("/{encoded_path}")
    };
    let mut url = format!("spiti://{group_label}{normalized_path}");
    if let Some(disposition) = disposition {
        let _ = write!(url, "?disposition={disposition}");
    }
    url
}

pub(crate) fn build_open_folder_url(
    folder_path: &str,
    relative_path: Option<&str>,
    create_if_missing: bool,
    disposition: Option<&str>,
) -> String {
    let mut url = format!(
        "spiti://folder?path={}",
        percent_encode_query_value(folder_path)
    );
    if let Some(file) = relative_path {
        let _ = write!(url, "&file={}", percent_encode_query_value(file));
    }
    if create_if_missing {
        url.push_str("&create=1");
    }
    if let Some(disposition) = disposition {
        let _ = write!(url, "&disposition={disposition}");
    }
    url
}

fn percent_encode_query_value(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    for byte in raw.bytes() {
        let is_unreserved =
            byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~' | b'/');
        if is_unreserved {
            out.push(byte as char);
        } else {
            let _ = write!(out, "%{byte:02X}");
        }
    }
    out
}

#[cfg(any(target_os = "macos", target_abi = "macabi"))]
fn resolve_app_socket_path() -> Result<PathBuf> {
    if let Some(raw) = env::var_os("SPITI_APP_SOCKET").filter(|v| !v.is_empty()) {
        return Ok(PathBuf::from(raw));
    }
    let home = env::var_os("HOME")
        .filter(|v| !v.is_empty())
        .context("HOME is not set; cannot locate Spiti+ app socket")?;
    let home_path = PathBuf::from(home);
    if env::var("SPITI_DEV_ISOLATION").is_ok_and(|v| v == "1") {
        return Ok(home_path.join(".spiti/dev/mac-app.sock"));
    }
    let canonical = home_path.join(".spiti/mac-app.sock");
    if canonical.exists() {
        return Ok(canonical);
    }
    let container_fallback = home_path
        .join("Library/Containers")
        .join(MAC_APP_BUNDLE_ID)
        .join("Data/tmp/spiti.sock");
    if container_fallback.exists() {
        return Ok(container_fallback);
    }
    Ok(canonical)
}

#[cfg(any(target_os = "macos", target_abi = "macabi"))]
async fn send_once(sock_path: &Path, payload: &[u8]) -> std::io::Result<MacUiCommandResponse> {
    let mut stream = UnixStream::connect(sock_path).await?;
    stream.write_all(payload).await?;
    stream.flush().await?;
    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    let n = reader.read_line(&mut line).await?;
    if n == 0 {
        return Err(std::io::Error::new(
            std::io::ErrorKind::UnexpectedEof,
            "Spiti+ app closed the IPC socket without responding",
        ));
    }
    serde_json::from_str(&line).map_err(|err| {
        std::io::Error::new(
            std::io::ErrorKind::InvalidData,
            format!("invalid JSON response from Spiti+ app: {err}"),
        )
    })
}

#[cfg(any(target_os = "macos", target_abi = "macabi"))]
async fn send_app_command<P: Serialize>(
    request: &MacUiCommandRequest<P>,
    background: bool,
    verb: &str,
) -> Result<MacUiCommandResponse> {
    let sock_path = resolve_app_socket_path()?;
    let mut payload = serde_json::to_vec(request)?;
    payload.push(b'\n');

    let response = match timeout(IPC_IO_TIMEOUT, send_once(&sock_path, &payload)).await {
        Ok(Ok(resp)) => resp,
        Ok(Err(err))
            if matches!(
                err.kind(),
                std::io::ErrorKind::NotFound | std::io::ErrorKind::ConnectionRefused
            ) =>
        {
            spiti_host::node_launch::ensure_socket_ready_or_autostart(
                &sock_path,
                spiti_host::node_launch::AutoStartTarget::MacApp { background },
            )
            .await?;
            timeout(IPC_IO_TIMEOUT, send_once(&sock_path, &payload))
                .await
                .with_context(|| {
                    format!(
                        "timed out waiting for Spiti+ app IPC response on {}",
                        sock_path.display()
                    )
                })?
                .with_context(|| {
                    format!(
                        "Spiti+ app IPC socket {} did not become ready",
                        sock_path.display()
                    )
                })?
        }
        Ok(Err(err)) => {
            bail!(
                "failed to talk to Spiti+ app IPC socket {}: {err}",
                sock_path.display()
            );
        }
        Err(_) => {
            bail!(
                "timed out waiting for Spiti+ app IPC response on {}",
                sock_path.display()
            );
        }
    };

    if !response.ok {
        bail!(
            "{}",
            response
                .error
                .unwrap_or_else(|| format!("Spiti+ rejected the {verb} command"))
        );
    }
    Ok(response)
}

#[cfg(not(any(target_os = "macos", target_abi = "macabi")))]
async fn send_app_command<P: Serialize>(
    _request: &MacUiCommandRequest<P>,
    _background: bool,
    verb: &str,
) -> Result<AppCommandResponse> {
    bail!("`spiti {verb}` requires macOS");
}

#[cfg(test)]
mod tests {
    use clap::Parser;

    use super::*;
    use crate::spiti_cli::{Cli, Command, OpenSplitDirection};

    #[test]
    fn builds_canonical_logical_path_url() {
        assert_eq!(
            build_open_url("personal", "/projects/spiti", None),
            "spiti://personal/projects/spiti"
        );
        assert_eq!(
            build_open_url("personal", "/", Some("new-window")),
            "spiti://personal/?disposition=new-window"
        );
        assert_eq!(
            build_open_url("family-notes", "/notes/my doc & more", Some("split-right")),
            "spiti://family-notes/notes/my%20doc%20%26%20more?disposition=split-right"
        );
    }

    #[test]
    fn formats_uri_for_print_with_and_without_disposition() {
        assert_eq!(
            format_uri_for_print("spiti://personal/projects/spiti", Some("new-tab")),
            "spiti://personal/projects/spiti?disposition=new-tab"
        );
        assert_eq!(
            format_uri_for_print(
                "spiti://personal/projects/spiti?disposition=split-left&item=abc#top",
                Some("new-window")
            ),
            "spiti://personal/projects/spiti?item=abc&disposition=new-window#top"
        );
        assert_eq!(
            format_uri_for_print("spiti://invite#secret", Some("new-tab")),
            "spiti://invite#secret"
        );
        assert_eq!(
            format_uri_for_print("spiti://pair#pair.token", Some("new-tab")),
            "spiti://pair#pair.token"
        );
        assert_eq!(
            format_uri_for_print("https://example.com/docs", Some("new-tab")),
            "https://example.com/docs"
        );
        assert_eq!(
            format_uri_for_print("https://example.com/docs", None),
            "https://example.com/docs"
        );
    }

    #[test]
    fn cli_parses_open_with_uri_and_flags() {
        let parsed = Cli::try_parse_from([
            "spiti",
            "open",
            "https://example.com/docs?q=1",
            "--split=right",
            "--print-url",
        ])
        .unwrap();
        let Some(Command::Open(args)) = parsed.command else {
            panic!("expected open subcommand");
        };
        assert_eq!(args.path, "https://example.com/docs?q=1");
        assert_eq!(args.split, Some(OpenSplitDirection::Right));
        assert!(args.print_url);
    }
}
