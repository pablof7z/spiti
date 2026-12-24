use std::{
    collections::{BTreeMap, BTreeSet},
    env,
    io::{Write, stdout},
    path::Path,
    time::Duration,
};

use anyhow::{Context, Result, bail};
use notes_peer::plugins::spiti_plugin_api::{
    CommandDescriptor, CommandExecutionMode, CommandScope,
};
use serde::{Deserialize, Serialize};
use spiti_host::{
    control_socket::ControlRequest,
    mac_ipc::{MacUiCommandRequest, MacUiRunParams},
};
use tokio::time::timeout;

#[cfg(any(target_os = "macos", target_abi = "macabi"))]
use super::mac_app::{exchange_connect_only, resolve_app_socket_path};
use super::{
    group_selector_id,
    mac_app::{ResponseWait, send_app_command},
    resolve_group, rpc,
};
use crate::spiti_cli::RunArgs;

const DISCOVERY_TIMEOUT: Duration = Duration::from_secs(2);
const COMPLETION_TIMEOUT: Duration = Duration::from_millis(500);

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
    let parsed_arguments = parse_run_arguments(&args.args)?;

    // Connect-only discovery to check ownership and reject cross-endpoint collisions
    // without launching the Mac app.
    let mut discovery = discover_commands(daemon_socket, DISCOVERY_TIMEOUT).await;
    let plugin_command =
        notes_peer::spiti_plugin_api::parse_canonical_plugin_command_id(&command_id).is_some();
    if plugin_command
        && !daemon_catalog_available(&discovery)
        && !discovery.commands.iter().any(|cmd| cmd.id == command_id)
    {
        rpc(daemon_socket, &ControlRequest::ListCommands)
            .await
            .with_context(|| format!("could not discover the owner of '{command_id}'"))?;
        discovery = discover_commands(daemon_socket, DISCOVERY_TIMEOUT).await;
        if !daemon_catalog_available(&discovery)
            && !discovery.commands.iter().any(|cmd| cmd.id == command_id)
        {
            bail!("command ownership is unavailable for '{command_id}'");
        }
    }
    if discovery.collisions.contains(&command_id) {
        bail!(
            "command ID '{command_id}' is registered by both the daemon and the Mac app; resolve the duplicate registration before executing"
        );
    }

    let daemon_owns_command = discovery
        .commands
        .iter()
        .any(|command| command.id == command_id && command.source.as_deref() == Some("daemon"));

    if daemon_owns_command {
        return execute_daemon_plugin_command(
            daemon_socket,
            selector,
            &command_id,
            &args,
            &parsed_arguments,
        )
        .await;
    }

    let workspace_group_id = match selector {
        Some(group) => match group_selector_id(group) {
            Some(id) => Some(id),
            None => Some(resolve_group(daemon_socket, Some(group)).await?.0),
        },
        None => None,
    };
    let request = MacUiCommandRequest {
        command: "run".to_owned(),
        params: Some(MacUiRunParams {
            id: command_id.clone(),
            activate: !args.background,
            path: args.path.clone(),
            workspace_group_id,
            invocation_context: None,
            arguments: parsed_arguments,
        }),
    };
    // A submitted run may still be mutating the workspace after the normal IPC deadline.
    let response = send_app_command(
        &request,
        args.background,
        "run",
        ResponseWait::UntilComplete,
    )
    .await?;
    render_command_result(&command_id, response.result.as_ref(), args.json)
}

fn daemon_catalog_available(discovery: &DiscoveryReport) -> bool {
    discovery
        .endpoints
        .get("daemon")
        .is_some_and(|endpoint| endpoint.status == "ok")
}

fn parse_run_arguments(raw_args: &[String]) -> Result<serde_json::Map<String, serde_json::Value>> {
    let mut map = serde_json::Map::new();
    for token in raw_args {
        let Some((raw_key, raw_value)) = token.split_once('=') else {
            bail!("invalid argument '{token}': expected `key=value` or `key:=<json>`");
        };
        let typed_key = raw_key.strip_suffix(':');
        let key = typed_key.unwrap_or(raw_key).trim().to_owned();
        if key.is_empty() {
            bail!("invalid argument '{token}': key cannot be empty");
        }
        let value = if typed_key.is_some() {
            serde_json::from_str(raw_value)
                .with_context(|| format!("invalid JSON value for argument '{key}'"))?
        } else {
            serde_json::Value::String(raw_value.to_owned())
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

async fn execute_daemon_plugin_command(
    daemon_socket: &Path,
    selector: Option<&str>,
    command_id: &str,
    args: &RunArgs,
    parsed_arguments: &serde_json::Map<String, serde_json::Value>,
) -> Result<()> {
    let (plugin_id, action) =
        notes_peer::spiti_plugin_api::parse_canonical_plugin_command_id(command_id)
            .context("daemon command must use plugin.<plugin_id>.<action>")?;
    execute_daemon_plugin_action(
        daemon_socket,
        selector,
        command_id,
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
    command_id: &str,
    plugin_id: &str,
    action: &str,
    args: &RunArgs,
    parsed_arguments: &serde_json::Map<String, serde_json::Value>,
) -> Result<()> {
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
    match timeout(io_timeout, exchange_connect_only(&sock_path, &req)).await {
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
