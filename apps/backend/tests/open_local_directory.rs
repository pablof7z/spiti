//! End-to-end tests for smart `spiti open` resolution over the real Mac app Unix socket
//! with zero joined groups and the peer daemon stopped.

#![cfg(target_os = "macos")]

use std::{
    fs,
    io::{BufRead, BufReader, Write},
    os::unix::net::UnixListener,
    path::PathBuf,
    process::Command,
    sync::mpsc,
    thread,
};

use serde_json::Value;
use tempfile::TempDir;

fn spiti_bin() -> PathBuf {
    let raw = PathBuf::from(env!("CARGO_BIN_EXE_spiti"));
    if raw.is_absolute() {
        raw
    } else {
        std::env::current_dir().unwrap().join(raw)
    }
}

fn spawn_mock_mac_socket(sock_path: PathBuf) -> (mpsc::Receiver<Value>, thread::JoinHandle<()>) {
    let listener = UnixListener::bind(&sock_path).expect("bind mock mac-app.sock");
    let (tx, rx) = mpsc::channel();
    let handle = thread::spawn(move || {
        for stream in listener.incoming().take(4) {
            let mut stream = stream.expect("accept client");
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            let mut line = String::new();
            reader.read_line(&mut line).unwrap();
            let val: Value = serde_json::from_str(&line).expect("valid JSON request");
            tx.send(val).unwrap();
            stream.write_all(b"{\"ok\":true}\n").unwrap();
            stream.flush().unwrap();
        }
    });
    (rx, handle)
}

#[test]
fn spiti_open_resolves_local_dirs_files_drafts_and_bare_slash_without_daemon() {
    let tmp = TempDir::new().unwrap();
    let work = tmp.path().join("my-repo");
    fs::create_dir_all(&work).unwrap();
    fs::write(work.join("README.md"), "# Repo\n").unwrap();
    let canonical_work = fs::canonicalize(&work).unwrap();

    let sock_path = tmp.path().join("mac-app.sock");
    let daemon_sock = tmp.path().join("nonexistent-daemon.sock");
    let ws_base = tmp.path().join("spiti-home");
    let (rx, handle) = spawn_mock_mac_socket(sock_path.clone());

    // 1. `spiti open .` with daemon stopped and SPITI_GROUP set
    let out = Command::new(spiti_bin())
        .current_dir(&work)
        .env("SPITI_APP_SOCKET", &sock_path)
        .env("SPITI_PEER_SOCKET", &daemon_sock)
        .env("SPITI_WORKSPACES_BASE_DIR", &ws_base)
        .env("SPITI_GROUP", "personal")
        .env("SPITI_NO_AUTOSTART", "1")
        .args(["open", "."])
        .output()
        .unwrap();
    assert!(
        out.status.success(),
        "spiti open . failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    let msg1 = rx.recv().unwrap();
    assert_eq!(msg1["command"], "open-folder");
    assert_eq!(
        msg1["params"]["folder"],
        canonical_work.to_string_lossy().as_ref()
    );
    assert!(msg1["params"]["path"].is_null());
    assert_eq!(msg1["params"]["createIfMissing"], false);

    // 2. `spiti open README.md` (existing file in cwd)
    let out = Command::new(spiti_bin())
        .current_dir(&work)
        .env("SPITI_APP_SOCKET", &sock_path)
        .env("SPITI_PEER_SOCKET", &daemon_sock)
        .env("SPITI_WORKSPACES_BASE_DIR", &ws_base)
        .env("SPITI_NO_AUTOSTART", "1")
        .args(["open", "README.md"])
        .output()
        .unwrap();
    assert!(
        out.status.success(),
        "spiti open README.md failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    let msg2 = rx.recv().unwrap();
    assert_eq!(msg2["command"], "open-folder");
    assert_eq!(
        msg2["params"]["folder"],
        canonical_work.to_string_lossy().as_ref()
    );
    assert_eq!(msg2["params"]["path"], "README.md");
    assert_eq!(msg2["params"]["createIfMissing"], false);

    // 3. `spiti open ./draft.md` (missing file in existing cwd -> draft buffer)
    let out = Command::new(spiti_bin())
        .current_dir(&work)
        .env("SPITI_APP_SOCKET", &sock_path)
        .env("SPITI_PEER_SOCKET", &daemon_sock)
        .env("SPITI_WORKSPACES_BASE_DIR", &ws_base)
        .env("SPITI_NO_AUTOSTART", "1")
        .args(["open", "./draft.md", "--new-window"])
        .output()
        .unwrap();
    assert!(
        out.status.success(),
        "spiti open ./draft.md failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    let msg3 = rx.recv().unwrap();
    assert_eq!(msg3["command"], "open-folder");
    assert_eq!(msg3["params"]["path"], "draft.md");
    assert_eq!(msg3["params"]["createIfMissing"], true);
    assert_eq!(msg3["params"]["disposition"], "new-window");

    // 4. `spiti open /` NEVER opens macOS `/` as a local folder; sends logical navigate `/`
    let out = Command::new(spiti_bin())
        .current_dir(&work)
        .env("SPITI_APP_SOCKET", &sock_path)
        .env("SPITI_PEER_SOCKET", &daemon_sock)
        .env("SPITI_WORKSPACES_BASE_DIR", &ws_base)
        .env("SPITI_NO_AUTOSTART", "1")
        .args(["open", "/"])
        .output()
        .unwrap();
    assert!(
        out.status.success(),
        "spiti open / failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    let msg4 = rx.recv().unwrap();
    assert_eq!(msg4["command"], "navigate");
    assert_eq!(msg4["params"]["path"], "/");

    handle.join().unwrap();

    // 5. `--print-url` prints spiti://folder?path=...
    let out = Command::new(spiti_bin())
        .current_dir(&work)
        .env("SPITI_PEER_SOCKET", &daemon_sock)
        .env("SPITI_WORKSPACES_BASE_DIR", &ws_base)
        .args(["open", "README.md", "--print-url"])
        .output()
        .unwrap();
    assert!(out.status.success());
    let printed = String::from_utf8(out.stdout).unwrap();
    assert!(
        printed.trim().starts_with("spiti://folder?path=") && printed.contains("&file=README.md"),
        "unexpected --print-url output: {printed}"
    );
}
