//! End-to-end tests for Slice 3 CLI auto-start, concurrent cold-start serialization,
//! restart-gap waiting, and stale restart-marker recovery.

use std::{
    fs,
    os::unix::fs::PermissionsExt,
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use tempfile::TempDir;

fn spiti_bin() -> PathBuf {
    let raw = PathBuf::from(env!("CARGO_BIN_EXE_spiti"));
    if raw.is_absolute() {
        raw
    } else {
        std::env::current_dir().unwrap().join(raw)
    }
}

fn now_epoch_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

fn create_group_fixture(root: &Path) -> (PathBuf, PathBuf, PathBuf, PathBuf) {
    let state_dir = root.join("state");
    let cfg_path = root.join("config.toml");
    let socket = root.join("daemon.sock");
    let restart_dir = root.join("mac-restart");
    fs::create_dir_all(&state_dir).unwrap();
    fs::create_dir_all(&restart_dir).unwrap();

    let out = Command::new(spiti_bin())
        .args(["group", "create", "Personal", "--display-name", "Test"])
        .env("SPITI_STATE_DIR", &state_dir)
        .env("SPITI_DAEMON_CONFIG", &cfg_path)
        .env("SPITI_PEER_SOCKET", &socket)
        .env("SPITI_NO_AUTOSTART", "1")
        .env("SPITI_MAC_RESTART_DIR", &restart_dir)
        .output()
        .expect("spiti group create");
    assert!(
        out.status.success(),
        "group create failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    (state_dir, cfg_path, socket, restart_dir)
}

fn write_autostart_script(
    root: &Path,
    state_dir: &Path,
    cfg_path: &Path,
    socket: &Path,
    counter_file: &Path,
    pid_file: &Path,
) -> PathBuf {
    let script = root.join("autostart.sh");
    let body = format!(
        "#!/bin/sh\n\
         echo 1 >> '{}'\n\
         SPITI_STATE_DIR='{}' SPITI_DAEMON_CONFIG='{}' SPITI_PEER_SOCKET='{}' '{}' headless >/dev/null 2>&1 &\n\
         echo $! > '{}'\n",
        counter_file.display(),
        state_dir.display(),
        cfg_path.display(),
        socket.display(),
        spiti_bin().display(),
        pid_file.display(),
    );
    fs::write(&script, body).unwrap();
    fs::set_permissions(&script, fs::Permissions::from_mode(0o755)).unwrap();
    script
}

fn cleanup_pid_file(pid_file: &Path) {
    if let Ok(raw) = fs::read_to_string(pid_file)
        && let Ok(pid) = raw.trim().parse::<i32>()
    {
        let _ = Command::new("/bin/kill")
            .args(["-TERM", &pid.to_string()])
            .status();
    }
}

#[test]
fn concurrent_cold_start_launches_host_once_and_all_callers_succeed() {
    let tmp = TempDir::new().unwrap();
    let (state_dir, cfg_path, socket, restart_dir) = create_group_fixture(tmp.path());
    let counter_file = tmp.path().join("launch-count.txt");
    let pid_file = tmp.path().join("host.pid");
    let script = write_autostart_script(
        tmp.path(),
        &state_dir,
        &cfg_path,
        &socket,
        &counter_file,
        &pid_file,
    );

    let mut children: Vec<Child> = Vec::new();
    for _ in 0..5 {
        let child = Command::new(spiti_bin())
            .args(["ls", "--socket", socket.to_str().unwrap(), "-g", "personal"])
            .env("SPITI_AUTOSTART_CMD", script.to_str().unwrap())
            .env("SPITI_MAC_RESTART_DIR", &restart_dir)
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .expect("spawn concurrent spiti ls");
        children.push(child);
    }

    for (idx, child) in children.into_iter().enumerate() {
        let out = child.wait_with_output().expect("wait spiti ls");
        assert!(
            out.status.success(),
            "caller #{idx} failed: stdout={} stderr={}",
            String::from_utf8_lossy(&out.stdout),
            String::from_utf8_lossy(&out.stderr)
        );
    }

    let launches = fs::read_to_string(&counter_file)
        .unwrap_or_default()
        .lines()
        .count();
    assert_eq!(
        launches, 1,
        "expected exactly one host launch across 5 concurrent cold-start CLI callers"
    );

    cleanup_pid_file(&pid_file);
}

#[test]
fn restart_gap_waits_for_replacement_without_double_launch() {
    let tmp = TempDir::new().unwrap();
    let (state_dir, cfg_path, socket, restart_dir) = create_group_fixture(tmp.path());
    let counter_file = tmp.path().join("launch-count.txt");
    let pid_file = tmp.path().join("host.pid");
    let script = write_autostart_script(
        tmp.path(),
        &state_dir,
        &cfg_path,
        &socket,
        &counter_file,
        &pid_file,
    );

    // Write a fresh restart marker owned by our current (live) test process.
    let marker_path = restart_dir.join("restarting.json");
    let marker = serde_json::json!({
        "relauncherPid": std::process::id(),
        "startedAtMs": now_epoch_ms(),
        "headless": true,
        "socketPath": socket.to_string_lossy(),
    });
    fs::write(&marker_path, serde_json::to_vec(&marker).unwrap()).unwrap();

    // Start the CLI call while the socket is absent (simulating the restart gap).
    let cli = Command::new(spiti_bin())
        .args(["ls", "--socket", socket.to_str().unwrap(), "-g", "personal"])
        .env("SPITI_AUTOSTART_CMD", script.to_str().unwrap())
        .env("SPITI_MAC_RESTART_DIR", &restart_dir)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("spawn spiti ls during restart gap");

    // 250ms later, the replacement host binds the socket.
    std::thread::sleep(Duration::from_millis(250));
    let mut replacement = Command::new(spiti_bin())
        .args(["headless"])
        .env("SPITI_STATE_DIR", &state_dir)
        .env("SPITI_DAEMON_CONFIG", &cfg_path)
        .env("SPITI_PEER_SOCKET", &socket)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .expect("spawn replacement host");

    let out = cli.wait_with_output().expect("wait cli");
    let _ = replacement.kill();
    let _ = replacement.wait();

    assert!(
        out.status.success(),
        "CLI during restart gap failed: stderr={}",
        String::from_utf8_lossy(&out.stderr)
    );
    assert!(
        !counter_file.exists(),
        "CLI must wait for the replacement instead of double-launching via SPITI_AUTOSTART_CMD"
    );
}

#[test]
fn stale_restart_marker_from_dead_replacement_is_cleaned_and_recovers() {
    let tmp = TempDir::new().unwrap();
    let (_state_dir, _cfg_path, socket, restart_dir) = create_group_fixture(tmp.path());

    // Spawn and immediately reap a short-lived process to get a guaranteed-dead PID.
    let mut dead_child = Command::new("/usr/bin/true").spawn().unwrap();
    let dead_pid = dead_child.id();
    let _ = dead_child.wait();

    let marker_path = restart_dir.join("restarting.json");
    let marker = serde_json::json!({
        "relauncherPid": dead_pid,
        "startedAtMs": now_epoch_ms(),
        "headless": true,
        "socketPath": socket.to_string_lossy(),
    });
    fs::write(&marker_path, serde_json::to_vec(&marker).unwrap()).unwrap();

    // With auto-start disabled, CLI must clean up the stale marker immediately and fail
    // fast with an actionable error instead of stalling until TTL expiry.
    let started = std::time::Instant::now();
    let out = Command::new(spiti_bin())
        .args(["ls", "--socket", socket.to_str().unwrap(), "-g", "personal"])
        .env("SPITI_NO_AUTOSTART", "1")
        .env("SPITI_MAC_RESTART_DIR", &restart_dir)
        .output()
        .expect("run spiti ls with stale marker");

    assert!(
        !out.status.success(),
        "expected failure when host is down and auto-start is disabled"
    );
    assert!(
        started.elapsed() < Duration::from_secs(3),
        "stale marker caused unexpected stall: {:?}",
        started.elapsed()
    );
    assert!(
        !marker_path.exists(),
        "stale restart marker should be cleaned up automatically"
    );
}

#[test]
fn run_list_and_complete_are_connect_only_and_never_autostart() {
    let tmp = TempDir::new().unwrap();
    let (state_dir, cfg_path, socket, restart_dir) = create_group_fixture(tmp.path());
    let counter_file = tmp.path().join("launch-count.txt");
    let pid_file = tmp.path().join("host.pid");
    let script = write_autostart_script(
        tmp.path(),
        &state_dir,
        &cfg_path,
        &socket,
        &counter_file,
        &pid_file,
    );
    let unused_app_sock = tmp.path().join("unused-app.sock");

    let _ = Command::new(spiti_bin())
        .args(["run", "--complete", "--socket", socket.to_str().unwrap()])
        .env("SPITI_AUTOSTART_CMD", script.to_str().unwrap())
        .env("SPITI_APP_SOCKET", unused_app_sock.to_str().unwrap())
        .env("SPITI_MAC_RESTART_DIR", &restart_dir)
        .output()
        .expect("spiti run --complete");

    let _ = Command::new(spiti_bin())
        .args(["run", "--list", "--socket", socket.to_str().unwrap()])
        .env("SPITI_AUTOSTART_CMD", script.to_str().unwrap())
        .env("SPITI_APP_SOCKET", unused_app_sock.to_str().unwrap())
        .env("SPITI_MAC_RESTART_DIR", &restart_dir)
        .output()
        .expect("spiti run --list");

    assert!(
        !counter_file.exists(),
        "spiti run --list and --complete must remain connect-only and never invoke auto-start"
    );
}
