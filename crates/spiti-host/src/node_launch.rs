//! Exclusive cold-start and restart-gap coordination for the Spiti+ host node.
//!
//! Ensures that concurrent CLI invocations against a stopped or restarting node:
//! 1. Serialize under an exclusive `flock` on `<socket>.launch.lock`.
//! 2. Respect a fresh `~/.spiti/mac-restart/restarting.json` marker when the relauncher
//!    is mid-swap (matching socket path and waiting for the replacement socket instead
//!    of double-launching).
//! 3. Clean up stale restart markers whose owner PID has died, then recover cleanly via
//!    silent headless launch (or return a bounded, actionable error when auto-start is off).

use std::{
    env,
    fs::{self, File, OpenOptions},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

use anyhow::{Context, Result, bail};
use serde::{Deserialize, Serialize};
use tokio::net::UnixStream;

const RESTART_MARKER_TTL_MS: u64 = 15_000;
const COLD_START_TIMEOUT: Duration = Duration::from_secs(8);
const RESTART_WAIT_TIMEOUT: Duration = Duration::from_secs(8);
const POLL_INTERVAL: Duration = Duration::from_millis(40);
const MAC_APP_BUNDLE_ID: &str = "app.pfer.spiti";

#[cfg(unix)]
const LOCK_EX: i32 = 2;
#[cfg(unix)]
const LOCK_UN: i32 = 8;

#[cfg(unix)]
unsafe extern "C" {
    fn flock(fd: i32, operation: i32) -> i32;
    fn kill(pid: i32, sig: i32) -> i32;
}

/// Which host target should be launched when a socket is not yet listening.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AutoStartTarget {
    /// The Mac Catalyst UI app (`Spiti+.app`), speaking the unified `spiti.sock` protocol.
    MacApp { background: bool },
    /// The headless/control socket host (`spiti.sock`), launched only via
    /// `SPITI_AUTOSTART_CMD` or an explicit host launcher.
    ControlHost,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct RestartMarker {
    #[serde(default)]
    pub pid: Option<i32>,
    #[serde(default)]
    pub relauncher_pid: Option<i32>,
    #[serde(default)]
    pub started_at_ms: u64,
    #[serde(default)]
    pub headless: bool,
    #[serde(default)]
    pub socket_path: Option<String>,
    #[serde(default)]
    pub control_socket_path: Option<String>,
}

impl RestartMarker {
    pub fn is_fresh(&self, now_ms: u64) -> bool {
        now_ms.saturating_sub(self.started_at_ms) <= RESTART_MARKER_TTL_MS
    }

    pub fn is_owner_alive(&self) -> bool {
        if let Some(pid) = self.relauncher_pid
            && pid > 0
            && is_pid_alive(pid)
        {
            return true;
        }
        if let Some(pid) = self.pid
            && pid > 0
            && is_pid_alive(pid)
        {
            return true;
        }
        false
    }

    pub fn matches_socket(&self, socket: &Path) -> bool {
        let mut any_recorded = false;
        if let Some(recorded) = self.socket_path.as_deref()
            && !recorded.is_empty()
        {
            any_recorded = true;
            if Path::new(recorded) == socket {
                return true;
            }
        }
        if let Some(recorded) = self.control_socket_path.as_deref()
            && !recorded.is_empty()
        {
            any_recorded = true;
            if Path::new(recorded) == socket {
                return true;
            }
        }
        !any_recorded
    }
}

/// Returns `true` when a graceful restart targeting `socket` is currently in progress
/// (fresh marker + live relauncher/app PID).
pub fn is_restart_in_flight(socket: &Path) -> bool {
    let Some(marker_path) = restart_marker_path() else {
        return false;
    };
    let Some(marker) = read_restart_marker(&marker_path) else {
        return false;
    };
    marker.matches_socket(socket) && marker.is_fresh(now_epoch_ms()) && marker.is_owner_alive()
}

#[cfg(unix)]
fn is_pid_alive(pid: i32) -> bool {
    // SAFETY: POSIX kill(pid, 0) checks process existence without sending a signal.
    let rc = unsafe { kill(pid, 0) };
    if rc == 0 {
        return true;
    }
    std::io::Error::last_os_error().raw_os_error() == Some(1) // EPERM: alive, owned by another user
}

#[cfg(not(unix))]
fn is_pid_alive(_pid: i32) -> bool {
    false
}

fn now_epoch_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

pub fn restart_marker_path() -> Option<PathBuf> {
    if let Some(override_dir) = env::var_os("SPITI_MAC_RESTART_DIR").filter(|v| !v.is_empty()) {
        return Some(PathBuf::from(override_dir).join("restarting.json"));
    }
    let home = env::var_os("HOME").filter(|v| !v.is_empty())?;
    let home_path = PathBuf::from(home);
    if env::var("SPITI_DEV_ISOLATION").is_ok_and(|v| v == "1") {
        return Some(home_path.join(".spiti/dev/mac-restart/restarting.json"));
    }
    Some(home_path.join(".spiti/mac-restart/restarting.json"))
}

fn read_restart_marker(path: &Path) -> Option<RestartMarker> {
    let raw = fs::read_to_string(path).ok()?;
    serde_json::from_str(&raw).ok()
}

pub fn launch_lock_path(socket: &Path) -> PathBuf {
    let mut os = socket.as_os_str().to_os_string();
    os.push(".launch.lock");
    PathBuf::from(os)
}

#[cfg(unix)]
struct LaunchLockGuard {
    file: File,
}

#[cfg(unix)]
impl LaunchLockGuard {
    fn acquire(lock_path: &Path) -> Result<Self> {
        use std::os::fd::AsRawFd;
        if let Some(parent) = lock_path.parent() {
            let _ = fs::create_dir_all(parent);
        }
        let file = OpenOptions::new()
            .create(true)
            .read(true)
            .write(true)
            .truncate(false)
            .open(lock_path)
            .with_context(|| format!("open launch lock {}", lock_path.display()))?;
        // SAFETY: Valid file descriptor from OpenOptions::open.
        let rc = unsafe { flock(file.as_raw_fd(), LOCK_EX) };
        if rc != 0 {
            return Err(std::io::Error::last_os_error())
                .with_context(|| format!("flock {}", lock_path.display()));
        }
        Ok(Self { file })
    }
}

#[cfg(unix)]
impl Drop for LaunchLockGuard {
    fn drop(&mut self) {
        use std::os::fd::AsRawFd;
        // SAFETY: Valid file descriptor owned by self.
        unsafe {
            let _ = flock(self.file.as_raw_fd(), LOCK_UN);
        }
    }
}

#[cfg(any(target_os = "macos", target_abi = "macabi"))]
fn resolve_mac_app_bundle() -> Option<PathBuf> {
    if let Some(raw) = env::var_os("SPITI_APP_PATH").filter(|v| !v.is_empty()) {
        let path = PathBuf::from(raw);
        if path.exists() {
            return Some(path);
        }
    }
    let mut candidates = Vec::new();
    if let Some(home) = env::var_os("HOME").filter(|v| !v.is_empty()) {
        let apps = PathBuf::from(home).join("Applications");
        candidates.push(apps.join("Spiti+.app"));
        candidates.push(apps.join("Spiti.app"));
    }
    candidates.push(PathBuf::from("/Applications/Spiti+.app"));
    candidates.push(PathBuf::from("/Applications/Spiti.app"));
    candidates.into_iter().find(|p| p.exists())
}

#[cfg(any(target_os = "macos", target_abi = "macabi"))]
fn is_default_mac_control_socket(socket: &Path) -> bool {
    let Some(home) = env::var_os("HOME").filter(|v| !v.is_empty()) else {
        return false;
    };
    let home_path = PathBuf::from(home);
    if env::var("SPITI_DEV_ISOLATION").is_ok_and(|v| v == "1") {
        return socket == home_path.join(".spiti/dev/spiti.sock");
    }
    socket == home_path.join(".spiti/daemon/spiti.sock")
}

#[cfg(any(target_os = "macos", target_abi = "macabi"))]
fn launch_mac_app(background: bool) -> Result<()> {
    let mut cmd = Command::new("/usr/bin/open");
    if background {
        cmd.args(["-g", "-j"]);
    }
    if let Some(app_path) = resolve_mac_app_bundle() {
        cmd.arg("-a").arg(app_path);
    } else {
        cmd.args(["-b", MAC_APP_BUNDLE_ID]);
    }
    if background {
        cmd.args(["--args", "--headless-launch"]);
        cmd.env("SPITI_HEADLESS_LAUNCH", "1");
    }
    cmd.stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    let status = cmd
        .status()
        .context("launch Spiti+.app via /usr/bin/open")?;
    if !status.success() {
        bail!(
            "failed to launch Spiti+.app (exit status {:?})",
            status.code()
        );
    }
    Ok(())
}

fn spawn_host(socket: &Path, target: AutoStartTarget) -> Result<()> {
    if let Some(custom_cmd) = env::var_os("SPITI_AUTOSTART_CMD").filter(|v| !v.is_empty()) {
        let cmd_str = custom_cmd.to_string_lossy();
        let _child = Command::new("/bin/sh")
            .arg("-c")
            .arg(cmd_str.as_ref())
            .env("SPITI_HEADLESS_LAUNCH", "1")
            .env("SPITI_SOCKET", socket)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .with_context(|| format!("spawn SPITI_AUTOSTART_CMD for {}", socket.display()))?;
        return Ok(());
    }

    match target {
        AutoStartTarget::MacApp { background } => {
            #[cfg(any(target_os = "macos", target_abi = "macabi"))]
            {
                launch_mac_app(background)
            }
            #[cfg(not(any(target_os = "macos", target_abi = "macabi")))]
            {
                let _ = (socket, background);
                bail!("Spiti+.app auto-start requires macOS");
            }
        }
        AutoStartTarget::ControlHost => {
            #[cfg(any(target_os = "macos", target_abi = "macabi"))]
            {
                if is_default_mac_control_socket(socket) {
                    return launch_mac_app(true);
                }
            }
            bail!(
                "Spiti host is not running at {}; start it with `spiti headless`",
                socket.display()
            );
        }
    }
}

/// Ensures a Spiti host is listening on `socket`, handling concurrent cold starts and
/// active restart gaps without double-launching.
pub async fn ensure_socket_ready_or_autostart(
    socket: &Path,
    target: AutoStartTarget,
) -> Result<()> {
    // Fast path: socket is already live.
    if UnixStream::connect(socket).await.is_ok() {
        return Ok(());
    }

    let autostart_disabled = env::var("SPITI_NO_AUTOSTART").is_ok_and(|v| v == "1");
    let has_custom_autostart = env::var_os("SPITI_AUTOSTART_CMD").is_some_and(|v| !v.is_empty());

    let mac_autostart = {
        #[cfg(any(target_os = "macos", target_abi = "macabi"))]
        {
            match target {
                AutoStartTarget::MacApp { .. } => true,
                AutoStartTarget::ControlHost => is_default_mac_control_socket(socket),
            }
        }
        #[cfg(not(any(target_os = "macos", target_abi = "macabi")))]
        {
            let _ = target;
            false
        }
    };

    let can_autostart = !autostart_disabled && (has_custom_autostart || mac_autostart);

    let lock_path = launch_lock_path(socket);
    #[cfg(unix)]
    let _guard = tokio::task::spawn_blocking(move || LaunchLockGuard::acquire(&lock_path))
        .await
        .context("launch lock task panicked")??;

    // Re-check under the exclusive launch lock: another concurrent CLI caller may have
    // just finished starting the node.
    if UnixStream::connect(socket).await.is_ok() {
        return Ok(());
    }

    // Check whether a graceful restart for THIS socket is currently in flight.
    if let Some(marker_path) = restart_marker_path()
        && let Some(marker) = read_restart_marker(&marker_path)
        && marker.matches_socket(socket)
    {
        if marker.is_fresh(now_epoch_ms()) && marker.is_owner_alive() {
            let deadline = Instant::now() + RESTART_WAIT_TIMEOUT;
            while Instant::now() < deadline {
                if UnixStream::connect(socket).await.is_ok() {
                    return Ok(());
                }
                let still_alive = read_restart_marker(&marker_path).is_some_and(|m| {
                    m.matches_socket(socket) && m.is_fresh(now_epoch_ms()) && m.is_owner_alive()
                });
                if !still_alive {
                    break;
                }
                tokio::time::sleep(POLL_INTERVAL).await;
            }
            if UnixStream::connect(socket).await.is_ok() {
                return Ok(());
            }
        }
        // Marker is stale or replacement died: clean it up so future callers don't stall.
        let _ = fs::remove_file(&marker_path);
    }

    if !can_autostart {
        bail!(
            "Spiti host is not running at {}; start Spiti+ or `spiti headless`",
            socket.display()
        );
    }

    spawn_host(socket, target)?;

    let deadline = Instant::now() + COLD_START_TIMEOUT;
    while Instant::now() < deadline {
        if UnixStream::connect(socket).await.is_ok() {
            return Ok(());
        }
        tokio::time::sleep(POLL_INTERVAL).await;
    }

    bail!(
        "timed out waiting {}s for Spiti host to bind {}",
        COLD_START_TIMEOUT.as_secs(),
        socket.display()
    );
}
