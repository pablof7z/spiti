//! End-to-end tests for smart `spiti open` resolution over the unified `spiti.sock`
//! control socket with zero joined groups.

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

fn spawn_mock_control_socket(
    sock_path: PathBuf,
) -> (mpsc::Receiver<Value>, thread::JoinHandle<()>) {
    let listener = UnixListener::bind(&sock_path).expect("bind mock spiti.sock");
    let (tx, rx) = mpsc::channel();
    let handle = thread::spawn(move || {
        let mut ui_commands = 0usize;
        for stream in listener.incoming() {
            let mut stream = stream.expect("accept client");
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            let mut line = String::new();
            reader.read_line(&mut line).unwrap();
            let val: Value = serde_json::from_str(&line).expect("valid JSON request");
            if val["op"] == "list_groups" {
                stream.write_all(b"{\"ok\":true,\"groups\":[]}\n").unwrap();
                stream.flush().unwrap();
                continue;
            }
            assert_eq!(val["op"], "ui_command", "unexpected op: {val}");
            tx.send(val).unwrap();
            stream.write_all(b"{\"ok\":true}\n").unwrap();
            stream.flush().unwrap();
            ui_commands += 1;
            if ui_commands >= 5 {
                break;
            }
        }
    });
    (rx, handle)
}

#[test]
fn spiti_open_resolves_local_dirs_files_drafts_and_bare_slash_over_unified_socket() {
    let tmp = TempDir::new().unwrap();
    let work = tmp.path().join("my-repo");
    fs::create_dir_all(&work).unwrap();
    fs::write(work.join("home.md"), "# Repo\n").unwrap();
    let canonical_work = fs::canonicalize(&work).unwrap();

    let sock_path = tmp.path().join("spiti.sock");
    let ws_base = tmp.path().join("spiti-home");
    let (rx, handle) = spawn_mock_control_socket(sock_path.clone());

    // 1. `spiti open .` routes through `ui_command` -> `"run"` (`workspace.open-uri`)
    let out = Command::new(spiti_bin())
        .current_dir(&work)
        .env_remove("SPITI_APP_SOCKET")
        .env("SPITI_PEER_SOCKET", &sock_path)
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
    assert_eq!(msg1["op"], "ui_command");
    assert_eq!(msg1["command"], "run");
    assert_eq!(msg1["params"]["id"], "workspace.open-uri");
    assert!(msg1["params"]["workspace_address"].is_null());
    let uri1 = msg1["params"]["arguments"]["uri"].as_str().unwrap();
    let notes_peer::workspace_url::FfiSpitiUrlParseResult::Valid {
        url: notes_peer::workspace_url::FfiSpitiUrl::Folder { link: parsed1 },
    } = notes_peer::workspace_url::parse_spiti_url(uri1.to_owned())
    else {
        panic!("expected valid folder URI, got {uri1}");
    };
    assert_eq!(parsed1.folder_path, canonical_work.to_string_lossy());
    assert_eq!(parsed1.relative_path, None);
    assert!(!parsed1.create_if_missing);

    // 2. `spiti open home.md` (existing file in cwd)
    let out = Command::new(spiti_bin())
        .current_dir(&work)
        .env_remove("SPITI_APP_SOCKET")
        .env("SPITI_PEER_SOCKET", &sock_path)
        .env("SPITI_WORKSPACES_BASE_DIR", &ws_base)
        .env("SPITI_NO_AUTOSTART", "1")
        .args(["open", "home.md"])
        .output()
        .unwrap();
    assert!(
        out.status.success(),
        "spiti open home.md failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    let msg2 = rx.recv().unwrap();
    assert_eq!(msg2["op"], "ui_command");
    assert_eq!(msg2["command"], "run");
    assert_eq!(msg2["params"]["id"], "workspace.open-uri");
    let uri2 = msg2["params"]["arguments"]["uri"].as_str().unwrap();
    let notes_peer::workspace_url::FfiSpitiUrlParseResult::Valid {
        url: notes_peer::workspace_url::FfiSpitiUrl::Folder { link: parsed2 },
    } = notes_peer::workspace_url::parse_spiti_url(uri2.to_owned())
    else {
        panic!("expected valid folder URI, got {uri2}");
    };
    assert_eq!(parsed2.folder_path, canonical_work.to_string_lossy());
    assert_eq!(parsed2.relative_path.as_deref(), Some("home.md"));
    assert!(!parsed2.create_if_missing);

    // 3. `spiti open ./draft.md --new-window`
    let out = Command::new(spiti_bin())
        .current_dir(&work)
        .env_remove("SPITI_APP_SOCKET")
        .env("SPITI_PEER_SOCKET", &sock_path)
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
    assert_eq!(msg3["op"], "ui_command");
    assert_eq!(msg3["command"], "run");
    assert_eq!(msg3["params"]["id"], "workspace.open-uri");
    assert_eq!(msg3["params"]["arguments"]["disposition"], "new-window");
    let uri3 = msg3["params"]["arguments"]["uri"].as_str().unwrap();
    let notes_peer::workspace_url::FfiSpitiUrlParseResult::Valid {
        url: notes_peer::workspace_url::FfiSpitiUrl::Folder { link: parsed3 },
    } = notes_peer::workspace_url::parse_spiti_url(uri3.to_owned())
    else {
        panic!("expected valid folder URI, got {uri3}");
    };
    assert_eq!(parsed3.relative_path.as_deref(), Some("draft.md"));
    assert!(parsed3.create_if_missing);
    assert_eq!(parsed3.disposition.as_deref(), Some("new-window"));

    // 4. `spiti open /` NEVER opens macOS `/` as a local folder; sends `spiti://local/`
    let out = Command::new(spiti_bin())
        .current_dir(&work)
        .env_remove("SPITI_APP_SOCKET")
        .env("SPITI_PEER_SOCKET", &sock_path)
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
    assert_eq!(msg4["op"], "ui_command");
    assert_eq!(msg4["command"], "run");
    assert_eq!(msg4["params"]["id"], "workspace.open-uri");
    assert_eq!(msg4["params"]["arguments"]["uri"], "spiti://local/");

    // 5. `spiti open home.md --split=right:33%`
    let out = Command::new(spiti_bin())
        .current_dir(&work)
        .env_remove("SPITI_APP_SOCKET")
        .env("SPITI_PEER_SOCKET", &sock_path)
        .env("SPITI_WORKSPACES_BASE_DIR", &ws_base)
        .env("SPITI_NO_AUTOSTART", "1")
        .args(["open", "home.md", "--split=right:33%"])
        .output()
        .unwrap();
    assert!(
        out.status.success(),
        "spiti open --split=right:33% failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    let msg5 = rx.recv().unwrap();
    assert_eq!(msg5["op"], "ui_command");
    assert_eq!(msg5["command"], "run");
    assert_eq!(msg5["params"]["id"], "workspace.open-uri");
    assert_eq!(
        msg5["params"]["arguments"]["disposition"],
        "split-right:33%"
    );
    assert_eq!(msg5["params"]["arguments"].as_object().unwrap().len(), 2);

    handle.join().unwrap();

    // 6. `--print-url` prints canonical `spiti://folder?path=...&file=home.md`
    let out = Command::new(spiti_bin())
        .current_dir(&work)
        .env_remove("SPITI_APP_SOCKET")
        .env("SPITI_PEER_SOCKET", tmp.path().join("nonexistent.sock"))
        .env("SPITI_WORKSPACES_BASE_DIR", &ws_base)
        .args(["open", "home.md", "--print-url"])
        .output()
        .unwrap();
    assert!(out.status.success());
    let printed = String::from_utf8(out.stdout).unwrap();
    assert!(
        printed.trim().starts_with("spiti://folder?path=") && printed.contains("&file=home.md"),
        "unexpected --print-url output: {printed}"
    );
}
