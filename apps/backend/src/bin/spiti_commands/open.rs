use std::{
    collections::{BTreeMap, BTreeSet},
    env,
    fmt::Write as _,
    io::{Write, stdout},
    path::{Path, PathBuf},
    time::Duration,
};

use anyhow::{Context, Result, bail};
use notes_peer::{
    logical_path::LogicalPath,
    plugins::spiti_plugin_api::{CommandDescriptor, CommandExecutionMode, CommandScope},
};
use serde::{Deserialize, Serialize};
use spiti_host::control_socket::ControlRequest;
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    net::UnixStream,
    time::{Instant, sleep, timeout},
};
use uuid::Uuid;

use super::{resolve_group, rpc};
use crate::spiti_cli::{OpenArgs, RunArgs};

const MAC_APP_BUNDLE_ID: &str = "app.pfer.spiti";
const COLD_START_WAIT: Duration = Duration::from_secs(6);
const IPC_IO_TIMEOUT: Duration = Duration::from_secs(5);
const DISCOVERY_TIMEOUT: Duration = Duration::from_secs(2);
const COMPLETION_TIMEOUT: Duration = Duration::from_millis(500);

#[derive(Debug, Serialize)]
struct AppCommandRequest<P> {
    command: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    params: Option<P>,
}

#[derive(Debug, Serialize)]
struct NavigateParams<'a> {
    group: String,
    path: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    disposition: Option<&'static str>,
    activate: bool,
}

#[derive(Debug, Serialize)]
struct RunParams<'a> {
    id: &'a str,
    activate: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    path: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    payload: Option<&'a str>,
}

#[derive(Debug, Deserialize)]
struct AppCommandResponse {
    ok: bool,
    #[serde(default)]
    error: Option<String>,
    #[serde(default)]
    result: Option<String>,
    #[serde(default)]
    commands: Option<Vec<CommandDescriptor>>,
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

pub(crate) async fn open(socket: &Path, selector: Option<&str>, args: OpenArgs) -> Result<()> {
    let logical_path = LogicalPath::parse(&args.path)
        .with_context(|| format!("invalid Spiti+ path {:?}", args.path))?;
    let (group_id, _) = resolve_group(socket, selector).await?;
    let disposition = disposition_query_value(&args);

    if args.print_url {
        let url = build_open_url(group_id, logical_path.as_str(), disposition);
        writeln!(stdout().lock(), "{url}")?;
        return Ok(());
    }

    let request = AppCommandRequest {
        command: "navigate",
        params: Some(NavigateParams {
            group: group_id.hyphenated().to_string(),
            path: logical_path.as_str(),
            disposition,
            activate: !args.background,
        }),
    };
    let _ = send_app_command(&request, args.background, "open").await?;
    Ok(())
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

    let daemon_owned = discovery
        .commands
        .iter()
        .find(|c| c.id == command_id && c.source.as_deref() == Some("daemon"))
        .cloned();

    if let Some(desc) = daemon_owned {
        return execute_daemon_plugin_command(daemon_socket, selector, &desc.id, &args).await;
    }

    // Fallback: if daemon wasn't reachable for discovery or predates `list_commands`,
    // check if `command_id` matches a compiled Rust plugin action (`plugin.<id>.<action>`).
    if let Some((plugin_id, action)) = parse_compiled_daemon_plugin_command(&command_id) {
        return execute_daemon_plugin_action(daemon_socket, selector, &plugin_id, &action, &args)
            .await;
    }

    let request = AppCommandRequest {
        command: "run",
        params: Some(RunParams {
            id: &command_id,
            activate: !args.background,
            path: args.path.as_deref(),
            payload: args.payload.as_deref(),
        }),
    };
    let response = send_app_command(&request, args.background, "run").await?;
    if args.json {
        let out = serde_json::json!({
            "ok": true,
            "command": command_id,
            "result": response.result,
        });
        writeln!(stdout().lock(), "{}", serde_json::to_string_pretty(&out)?)?;
    } else if let Some(result) = response.result {
        writeln!(stdout().lock(), "{result}")?;
    }
    Ok(())
}

fn parse_compiled_daemon_plugin_command(command_id: &str) -> Option<(String, String)> {
    let rest = command_id.strip_prefix("plugin.")?;
    let (plugin_id, action) = rest.split_once('.')?;
    if plugin_id.is_empty() || action.is_empty() || action.contains('.') {
        return None;
    }
    let registry = notes_peer::plugins::PluginRegistry::from_compiled();
    let plugin = registry.get(plugin_id)?;
    if plugin.descriptor().capabilities.provides_note_actions {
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
) -> Result<()> {
    let rest = command_id
        .strip_prefix("plugin.")
        .context("daemon command must use plugin.<plugin_id>.<action>")?;
    let (plugin_id, action) = rest
        .split_once('.')
        .context("daemon command must use plugin.<plugin_id>.<action>")?;
    execute_daemon_plugin_action(daemon_socket, selector, plugin_id, action, args).await
}

async fn execute_daemon_plugin_action(
    daemon_socket: &Path,
    selector: Option<&str>,
    plugin_id: &str,
    action: &str,
    args: &RunArgs,
) -> Result<()> {
    let path = args
        .path
        .as_deref()
        .map(str::trim)
        .filter(|p| !p.is_empty())
        .with_context(|| {
            format!("`spiti run plugin.{plugin_id}.{action}` requires `--path <PATH>`")
        })?
        .to_owned();
    let payload_json = args.payload.clone().unwrap_or_else(|| "{}".to_string());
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
    writeln!(stdout().lock(), "{}", serde_json::to_string_pretty(&resp)?)?;
    Ok(())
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
        super::super::send_rpc(daemon_socket, &ControlRequest::ListCommands),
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
    let req: AppCommandRequest<()> = AppCommandRequest {
        command: "list-commands",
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
    group_id: Uuid,
    logical_path: &str,
    disposition: Option<&str>,
) -> String {
    let mut url = format!(
        "spiti://note?group={}&path={}",
        group_id.hyphenated(),
        percent_encode_query_value(logical_path)
    );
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
    Ok(PathBuf::from(home)
        .join("Library/Containers")
        .join(MAC_APP_BUNDLE_ID)
        .join("Data/tmp/spiti.sock"))
}

#[cfg(any(target_os = "macos", target_abi = "macabi"))]
fn resolve_mac_app_path() -> Option<PathBuf> {
    if let Some(raw) = env::var_os("SPITI_APP_PATH").filter(|v| !v.is_empty()) {
        let path = PathBuf::from(raw);
        if path.exists() {
            return Some(path);
        }
    }
    let mut candidates = Vec::new();
    if let Some(home) = env::var_os("HOME").filter(|v| !v.is_empty()) {
        let home_apps = PathBuf::from(home).join("Applications");
        candidates.push(home_apps.join("Spiti+.app"));
        candidates.push(home_apps.join("Spiti.app"));
    }
    candidates.push(PathBuf::from("/Applications/Spiti+.app"));
    candidates.push(PathBuf::from("/Applications/Spiti.app"));
    candidates.into_iter().find(|p| p.exists())
}

#[cfg(any(target_os = "macos", target_abi = "macabi"))]
fn launch_mac_app(background: bool) -> Result<()> {
    let mut cmd = std::process::Command::new("/usr/bin/open");
    let target_label = if let Some(app_path) = resolve_mac_app_path() {
        cmd.arg("-a").arg(&app_path);
        app_path.display().to_string()
    } else {
        cmd.args(["-b", MAC_APP_BUNDLE_ID]);
        MAC_APP_BUNDLE_ID.to_owned()
    };
    if background {
        cmd.arg("-g");
    }
    let output = cmd
        .output()
        .context("failed to launch Spiti+ via /usr/bin/open")?;
    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr).trim().to_owned();
        if stderr.is_empty() {
            bail!(
                "macOS open exited with status {} for {target_label}",
                output.status
            );
        }
        bail!("failed to launch Spiti+ ({target_label}): {stderr}");
    }
    Ok(())
}

#[cfg(any(target_os = "macos", target_abi = "macabi"))]
async fn send_once(sock_path: &Path, payload: &[u8]) -> std::io::Result<AppCommandResponse> {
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
    request: &AppCommandRequest<P>,
    background: bool,
    verb: &str,
) -> Result<AppCommandResponse> {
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
            launch_mac_app(background)?;
            let deadline = Instant::now() + COLD_START_WAIT;
            loop {
                match timeout(IPC_IO_TIMEOUT, send_once(&sock_path, &payload)).await {
                    Ok(Ok(resp)) => break resp,
                    Ok(Err(retry_err))
                        if matches!(
                            retry_err.kind(),
                            std::io::ErrorKind::NotFound | std::io::ErrorKind::ConnectionRefused
                        ) && Instant::now() < deadline =>
                    {
                        sleep(Duration::from_millis(100)).await;
                    }
                    Ok(Err(retry_err)) => {
                        bail!(
                            "Spiti+ app IPC socket {} did not become ready: {retry_err}",
                            sock_path.display()
                        );
                    }
                    Err(_) => {
                        bail!(
                            "timed out waiting for Spiti+ app IPC response on {}",
                            sock_path.display()
                        );
                    }
                }
            }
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
    _request: &AppCommandRequest<P>,
    _background: bool,
    verb: &str,
) -> Result<AppCommandResponse> {
    bail!("`spiti {verb}` requires macOS");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_canonical_logical_path_url() {
        let id = Uuid::parse_str("11111111-2222-3333-4444-555555555555").unwrap();
        assert_eq!(
            build_open_url(id, "/projects/spiti", None),
            "spiti://note?group=11111111-2222-3333-4444-555555555555&path=/projects/spiti"
        );
        assert_eq!(
            build_open_url(id, "/", Some("new-window")),
            "spiti://note?group=11111111-2222-3333-4444-555555555555&path=/&disposition=new-window"
        );
        assert_eq!(
            build_open_url(id, "/notes/my doc & more", Some("split-right")),
            "spiti://note?group=11111111-2222-3333-4444-555555555555&path=/notes/my%20doc%20%26%20more&disposition=split-right"
        );
    }
}
