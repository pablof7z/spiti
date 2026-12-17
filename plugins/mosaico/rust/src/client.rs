//! Direct NDJSON Unix domain socket client for `~/.mosaico/daemon.sock`.

use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::time::Duration;

use serde_json::{Value, json};
use spiti_plugin_api::PluginError;

use crate::signer::resolve_mosaico_home;

const CLIENT_PROTOCOL_VERSION: u64 = 72;
const CLIENT_VERSION: &str = "spiti-mosaico-0.1.0";
const DEFAULT_RPC_TIMEOUT: Duration = Duration::from_secs(5);

#[derive(Debug, Clone)]
pub struct MosaicoSocketClient {
    socket_override: Option<PathBuf>,
}

impl MosaicoSocketClient {
    pub fn new(socket_override: Option<PathBuf>) -> Self {
        Self { socket_override }
    }

    pub fn socket_path(&self) -> Result<PathBuf, PluginError> {
        if let Some(path) = &self.socket_override {
            return Ok(path.clone());
        }
        Ok(resolve_mosaico_home()?.join("daemon.sock"))
    }

    fn connect_and_handshake(&self, read_timeout: Duration) -> Result<UnixStream, PluginError> {
        let path = self.socket_path()?;
        let mut stream = UnixStream::connect(&path).map_err(|e| {
            PluginError::ProviderFailure(format!(
                "Mosaico daemon unavailable at {}: {e}",
                path.display()
            ))
        })?;
        stream
            .set_write_timeout(Some(DEFAULT_RPC_TIMEOUT))
            .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        stream
            .set_read_timeout(Some(read_timeout))
            .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;

        let hello = json!({
            "protocol": CLIENT_PROTOCOL_VERSION,
            "client_version": CLIENT_VERSION,
        });
        writeln!(stream, "{hello}").map_err(|e| {
            PluginError::ProviderFailure(format!("Mosaico handshake write failed: {e}"))
        })?;
        stream.flush().map_err(|e| {
            PluginError::ProviderFailure(format!("Mosaico handshake flush failed: {e}"))
        })?;

        let mut reader = BufReader::new(
            stream
                .try_clone()
                .map_err(|e| PluginError::ProviderFailure(e.to_string()))?,
        );
        let mut line = String::new();
        let n = reader.read_line(&mut line).map_err(|e| {
            PluginError::ProviderFailure(format!("Mosaico handshake read failed: {e}"))
        })?;
        if n == 0 {
            return Err(PluginError::ProviderFailure(
                "Mosaico daemon closed connection during handshake".to_string(),
            ));
        }

        let welcome: Value = serde_json::from_str(line.trim()).map_err(|e| {
            PluginError::ProviderFailure(format!("Invalid Mosaico handshake response: {e}"))
        })?;
        if let Some(err) = welcome.get("error") {
            let msg = err
                .get("message")
                .and_then(Value::as_str)
                .unwrap_or("handshake error");
            // Never send PleaseExit on protocol skew — just fail cleanly.
            return Err(PluginError::ProviderFailure(format!(
                "Mosaico handshake rejected: {msg}"
            )));
        }
        let server_proto = welcome.get("protocol").and_then(Value::as_u64);
        if let Some(proto) = server_proto {
            if proto < CLIENT_PROTOCOL_VERSION {
                // Never trigger daemon shutdown via PleaseExit; report skew cleanly.
                return Err(PluginError::ProviderFailure(format!(
                    "Mosaico daemon protocol {proto} is older than client protocol {CLIENT_PROTOCOL_VERSION}"
                )));
            }
        }
        Ok(stream)
    }

    /// Executes a one-shot RPC returning the `"ok"` JSON payload.
    pub fn call(&self, method: &str, params: Value) -> Result<Value, PluginError> {
        let mut stream = self.connect_and_handshake(DEFAULT_RPC_TIMEOUT)?;
        let req = json!({
            "id": 1,
            "method": method,
            "params": params,
        });
        writeln!(stream, "{req}")
            .map_err(|e| PluginError::ProviderFailure(format!("Mosaico RPC write failed: {e}")))?;
        stream
            .flush()
            .map_err(|e| PluginError::ProviderFailure(format!("Mosaico RPC flush failed: {e}")))?;

        let mut reader = BufReader::new(stream);
        let mut line = String::new();
        let n = reader
            .read_line(&mut line)
            .map_err(|e| PluginError::ProviderFailure(format!("Mosaico RPC read failed: {e}")))?;
        if n == 0 {
            return Err(PluginError::ProviderFailure(format!(
                "Mosaico daemon closed connection on `{method}`"
            )));
        }
        let resp: Value = serde_json::from_str(line.trim()).map_err(|e| {
            PluginError::ProviderFailure(format!(
                "Invalid Mosaico JSON response on `{method}`: {e}"
            ))
        })?;
        if let Some(err) = resp.get("error") {
            let msg = err
                .get("message")
                .and_then(Value::as_str)
                .unwrap_or("unknown rpc error");
            return Err(PluginError::ProviderFailure(format!(
                "Mosaico `{method}` error: {msg}"
            )));
        }
        resp.get("ok").cloned().ok_or_else(|| {
            PluginError::ProviderFailure(format!("Mosaico `{method}` response missing `ok` field"))
        })
    }

    /// Streams `tail` events up to `timeout`, returning any `TailEvent` items received
    /// before timeout or clean end-of-stream.
    pub fn poll_tail(
        &self,
        channel: &str,
        since: Option<u64>,
        backfill: u64,
        timeout: Duration,
    ) -> Result<Vec<Value>, PluginError> {
        let read_timeout = timeout.max(Duration::from_millis(50));
        let mut stream = self.connect_and_handshake(read_timeout)?;
        let mut params = json!({
            "channel": ensure_hash_prefix(channel),
            "backfill": backfill,
        });
        if let Some(ts) = since {
            params["since"] = json!(ts);
        }
        let req = json!({
            "id": 1,
            "method": "tail",
            "params": params,
        });
        writeln!(stream, "{req}")
            .map_err(|e| PluginError::ProviderFailure(format!("Mosaico tail write failed: {e}")))?;
        stream
            .flush()
            .map_err(|e| PluginError::ProviderFailure(format!("Mosaico tail flush failed: {e}")))?;

        let mut reader = BufReader::new(stream);
        let mut items = Vec::new();
        let deadline = std::time::Instant::now() + read_timeout;

        loop {
            let remaining = deadline.saturating_duration_since(std::time::Instant::now());
            if remaining.is_zero() {
                break;
            }
            let _ = reader.get_ref().set_read_timeout(Some(remaining));
            let mut line = String::new();
            match reader.read_line(&mut line) {
                Ok(0) => {
                    // Mosaico's `tail` closes the socket without an error frame on invalid params;
                    // treat clean EOF with 0 items as recoverable empty poll.
                    break;
                }
                Ok(_) => {
                    let frame: Value = serde_json::from_str(line.trim()).map_err(|e| {
                        PluginError::ProviderFailure(format!("Invalid Mosaico tail frame: {e}"))
                    })?;
                    if let Some(err) = frame.get("error") {
                        let msg = err
                            .get("message")
                            .and_then(Value::as_str)
                            .unwrap_or("tail error");
                        return Err(PluginError::ProviderFailure(format!(
                            "Mosaico tail error: {msg}"
                        )));
                    }
                    if frame.get("end").and_then(Value::as_bool) == Some(true) {
                        break;
                    }
                    if let Some(item) = frame.get("item") {
                        items.push(item.clone());
                        // Once we have received at least one live/backfill item, switch to a short
                        // drain window so we don't stall the full poll timeout.
                        let drain = Duration::from_millis(25).min(remaining);
                        let _ = reader.get_ref().set_read_timeout(Some(drain));
                    }
                }
                Err(e)
                    if matches!(
                        e.kind(),
                        std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
                    ) =>
                {
                    break;
                }
                Err(e) => {
                    return Err(PluginError::ProviderFailure(format!(
                        "Mosaico tail read failed: {e}"
                    )));
                }
            }
        }
        Ok(items)
    }
}

/// Ensures channel paths always carry Mosaico's required leading `#`.
pub fn ensure_hash_prefix(channel: &str) -> String {
    let trimmed = channel.trim().trim_start_matches('/');
    if trimmed.starts_with('#') {
        trimmed.to_string()
    } else {
        format!("#{trimmed}")
    }
}

/// Strips leading `#` for mount-relative path segments (`channels/household/android`).
pub fn strip_hash_prefix(channel: &str) -> &str {
    channel.trim().trim_start_matches('#')
}
