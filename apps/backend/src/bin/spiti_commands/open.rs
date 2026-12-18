use std::{
    env,
    fmt::Write as _,
    io::{Write, stdout},
    path::{Path, PathBuf},
    time::Duration,
};

use anyhow::{Context, Result, bail};
use notes_peer::logical_path::LogicalPath;
use serde::{Deserialize, Serialize};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    net::UnixStream,
    time::{Instant, sleep, timeout},
};
use uuid::Uuid;

use super::resolve_group;
use crate::spiti_cli::{OpenArgs, RunArgs};

const MAC_APP_BUNDLE_ID: &str = "app.pfer.spiti";
const COLD_START_WAIT: Duration = Duration::from_secs(6);
const IPC_IO_TIMEOUT: Duration = Duration::from_secs(5);

#[derive(Debug, Serialize)]
struct AppCommandRequest<P> {
    command: &'static str,
    params: P,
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
}

#[derive(Debug, Deserialize)]
struct AppCommandResponse {
    ok: bool,
    #[serde(default)]
    error: Option<String>,
    #[serde(default)]
    result: Option<String>,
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
        params: NavigateParams {
            group: group_id.hyphenated().to_string(),
            path: logical_path.as_str(),
            disposition,
            activate: !args.background,
        },
    };
    let _ = send_app_command(&request, args.background, "open").await?;
    Ok(())
}

pub(crate) async fn run_app_command(args: RunArgs) -> Result<()> {
    let command_id = args.command.trim();
    if command_id.is_empty() {
        bail!("command ID cannot be empty");
    }
    let request = AppCommandRequest {
        command: "run",
        params: RunParams {
            id: command_id,
            activate: !args.background,
        },
    };
    let response = send_app_command(&request, args.background, "run").await?;
    if let Some(result) = response.result {
        writeln!(stdout().lock(), "{result}")?;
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

#[cfg(target_os = "macos")]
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

#[cfg(target_os = "macos")]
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

#[cfg(target_os = "macos")]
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

#[cfg(target_os = "macos")]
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

#[cfg(target_os = "macos")]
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

#[cfg(not(target_os = "macos"))]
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
