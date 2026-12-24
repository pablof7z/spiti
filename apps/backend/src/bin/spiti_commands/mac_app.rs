use anyhow::{Result, bail};
use serde::Serialize;
use spiti_host::mac_ipc::{MacUiCommandRequest, MacUiCommandResponse};

#[cfg(any(target_os = "macos", target_abi = "macabi"))]
use anyhow::Context;
#[cfg(any(target_os = "macos", target_abi = "macabi"))]
use std::{
    env,
    path::{Path, PathBuf},
    time::Duration,
};
#[cfg(any(target_os = "macos", target_abi = "macabi"))]
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    net::UnixStream,
    time::timeout,
};

pub(super) enum ResponseWait {
    Deadline,
    UntilComplete,
}

#[cfg(any(target_os = "macos", target_abi = "macabi"))]
const MAC_APP_BUNDLE_ID: &str = "app.pfer.spiti";
#[cfg(any(target_os = "macos", target_abi = "macabi"))]
const IPC_IO_TIMEOUT: Duration = Duration::from_secs(5);

#[cfg(any(target_os = "macos", target_abi = "macabi"))]
pub(super) fn resolve_app_socket_path() -> Result<PathBuf> {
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
pub(super) async fn exchange_connect_only<P: Serialize>(
    sock_path: &Path,
    request: &MacUiCommandRequest<P>,
) -> std::io::Result<MacUiCommandResponse> {
    exchange_app_command(UnixStream::connect(sock_path).await?, request).await
}

#[cfg(any(target_os = "macos", target_abi = "macabi"))]
async fn exchange_app_command<P: Serialize>(
    mut stream: UnixStream,
    request: &MacUiCommandRequest<P>,
) -> std::io::Result<MacUiCommandResponse> {
    let mut payload = serde_json::to_vec(request)?;
    payload.push(b'\n');
    stream.write_all(&payload).await?;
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
pub(super) async fn send_app_command<P: Serialize>(
    request: &MacUiCommandRequest<P>,
    background: bool,
    verb: &str,
    wait: ResponseWait,
) -> Result<MacUiCommandResponse> {
    let sock_path = resolve_app_socket_path()?;
    let connect = || async {
        timeout(IPC_IO_TIMEOUT, UnixStream::connect(&sock_path))
            .await
            .map_err(std::io::Error::from)?
    };
    let stream = match connect().await {
        Ok(stream) => stream,
        Err(err)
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
            connect().await.with_context(|| {
                format!(
                    "Spiti+ app IPC socket {} did not become ready",
                    sock_path.display()
                )
            })?
        }
        Err(err) => bail!(
            "failed to connect to Spiti+ app IPC socket {}: {err}",
            sock_path.display()
        ),
    };

    let exchange = exchange_app_command(stream, request);
    let response = match wait {
        ResponseWait::UntilComplete => exchange.await.with_context(|| {
            format!(
                "lost the response to {verb} on {}; execution outcome is unknown",
                sock_path.display()
            )
        })?,
        ResponseWait::Deadline => timeout(IPC_IO_TIMEOUT, exchange)
            .await
            .with_context(|| {
                format!(
                    "timed out waiting for Spiti+ app IPC response on {}",
                    sock_path.display()
                )
            })?
            .with_context(|| {
                format!(
                    "failed to talk to Spiti+ app IPC socket {}",
                    sock_path.display()
                )
            })?,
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
pub(super) async fn send_app_command<P: Serialize>(
    _request: &MacUiCommandRequest<P>,
    _background: bool,
    verb: &str,
    _wait: ResponseWait,
) -> Result<MacUiCommandResponse> {
    bail!("`spiti {verb}` requires macOS");
}
