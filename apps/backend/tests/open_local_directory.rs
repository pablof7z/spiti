//! End-to-end tests for smart `spiti open` resolution over the real Mac app Unix socket
//! with zero joined groups and the peer daemon stopped.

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
        for stream in listener.incoming().take(5) {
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
    fs::write(work.join("home.md"), "# Repo\n").unwrap();
    let canonical_work = fs::canonicalize(&work).unwrap();

    let sock_path = tmp.path().join("mac-app.sock");
    let daemon_sock = tmp.path().join("nonexistent-daemon.sock");
    let ws_base = tmp.path().join("spiti-home");
    let (rx, handle) = spawn_mock_mac_socket(sock_path.clone());

    // 1. `spiti open .` with daemon stopped routes through `"run"` (`workspace.open-uri`)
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
        .env("SPITI_APP_SOCKET", &sock_path)
        .env("SPITI_PEER_SOCKET", &daemon_sock)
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
    assert_eq!(msg4["command"], "run");
    assert_eq!(msg4["params"]["id"], "workspace.open-uri");
    assert_eq!(msg4["params"]["arguments"]["uri"], "spiti://local/");

    // 5. `spiti open home.md --split=right:33%`
    let out = Command::new(spiti_bin())
        .current_dir(&work)
        .env("SPITI_APP_SOCKET", &sock_path)
        .env("SPITI_PEER_SOCKET", &daemon_sock)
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
        .env("SPITI_PEER_SOCKET", &daemon_sock)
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

#[test]
fn saved_command_run_passes_registered_workspace_and_prompt_policy_over_ipc() {
    let tmp = TempDir::new().unwrap();
    let home = tmp.path().join("Home");
    let descendant = home.join("Projects");
    let studio = tmp.path().join("Studio");
    fs::create_dir_all(&descendant).unwrap();
    fs::create_dir(&studio).unwrap();
    let ws_base = tmp.path().join("spiti");
    let home_id = spiti_host::local_workspaces::register_or_resolve_in(&ws_base, &home)
        .unwrap()
        .record
        .id;
    spiti_host::local_workspaces::register_or_resolve_in(&ws_base, &studio).unwrap();
    let socket = tmp.path().join("mac-app.sock");
    let listener = UnixListener::bind(&socket).unwrap();
    let peer = thread::spawn(move || {
        for allow_prompt in [false, true] {
            let (mut stream, _) = listener.accept().unwrap();
            let mut line = String::new();
            BufReader::new(&stream).read_line(&mut line).unwrap();
            let request: Value = serde_json::from_str(&line).unwrap();
            assert_eq!(request["command"], "run-local-command");
            assert_eq!(request["params"]["local_workspace_id"], home_id);
            assert!(request["params"]["workspace_address"].is_null());
            assert_eq!(request["params"]["id"], "/.commands/capture");
            assert_eq!(request["params"]["path"], "/Projects/Trip");
            assert_eq!(request["params"]["allow_prompt"], allow_prompt);
            assert_eq!(request["params"]["arguments"]["1.uri"], "/Inbox");
            writeln!(stream, "{{\"ok\":true,\"result\":\"home\"}}").unwrap();
        }
    });
    for flags in [&["--no-prompt"][..], &[]] {
        let run = Command::new(spiti_bin())
            .env("SPITI_APP_SOCKET", &socket)
            .env("SPITI_WORKSPACES_BASE_DIR", &ws_base)
            .env("SPITI_NO_AUTOSTART", "1")
            .env("SPITI_WORKSPACE", "Studio")
            .args([
                "run",
                "/.commands/capture",
                "1.uri=/Inbox",
                "--path",
                "/Projects/Trip",
                "--folder",
            ])
            .arg(&descendant)
            .args(flags)
            .output()
            .unwrap();
        assert!(
            run.status.success(),
            "{}",
            String::from_utf8_lossy(&run.stderr)
        );
        assert_eq!(String::from_utf8(run.stdout).unwrap().trim(), "home");
    }
    peer.join().unwrap();
}

#[test]
fn command_file_cli_routes_descendants_to_the_registered_workspace_and_passes_revisions() {
    let tmp = TempDir::new().unwrap();
    let workspace = tmp.path().join("Workspace");
    let descendant = workspace.join("Projects");
    fs::create_dir_all(&descendant).unwrap();
    let ws_base = tmp.path().join("spiti");
    let registered =
        spiti_host::local_workspaces::register_or_resolve_in(&ws_base, &workspace).unwrap();
    let socket = tmp.path().join("mac-app.sock");
    let listener = UnixListener::bind(&socket).unwrap();
    let peer = thread::spawn(move || {
        for response in [
            serde_json::json!({"ok": true, "result": {"revision": "new"}}),
            serde_json::json!({"ok": false, "error": "Command file revision conflict"}),
        ] {
            let (mut stream, _) = listener.accept().unwrap();
            let mut line = String::new();
            BufReader::new(&stream).read_line(&mut line).unwrap();
            let request: Value = serde_json::from_str(&line).unwrap();
            assert_eq!(request["command"], "command-file");
            assert_eq!(request["params"]["workspace"], registered.record.id);
            assert_eq!(request["params"]["operation"], "replace");
            assert_eq!(request["params"]["path"], "/.commands/focus-layout");
            assert_eq!(request["params"]["revision"], "old");
            assert_eq!(request["params"]["document"], "{}");
            writeln!(stream, "{response}").unwrap();
        }
    });
    let document = tmp.path().join("edited.json");
    fs::write(&document, "{}").unwrap();
    let replace = || {
        Command::new(spiti_bin())
            .env("SPITI_APP_SOCKET", &socket)
            .env("SPITI_WORKSPACES_BASE_DIR", &ws_base)
            .env("SPITI_NO_AUTOSTART", "1")
            .args(["command-file", "--folder"])
            .arg(&descendant)
            .args(["replace", "/.commands/focus-layout", "--revision", "old"])
            .arg(&document)
            .output()
            .unwrap()
    };
    let edited = replace();
    assert!(
        edited.status.success(),
        "{}",
        String::from_utf8_lossy(&edited.stderr)
    );
    assert_eq!(
        serde_json::from_slice::<Value>(&edited.stdout).unwrap()["revision"],
        "new"
    );
    let stale = replace();
    assert!(!stale.status.success());
    assert!(String::from_utf8_lossy(&stale.stderr).contains("revision conflict"));
    peer.join().unwrap();

    let moved = Command::new(spiti_bin())
        .env("SPITI_NO_AUTOSTART", "1")
        .args(["mv", "/.commands/focus-layout", "/.commands/new-title"])
        .output()
        .unwrap();
    assert!(!moved.status.success());
    assert!(String::from_utf8_lossy(&moved.stderr).contains("paths are immutable"));
}

#[test]
#[cfg(target_os = "macos")]
fn command_file_copy_routes_only_to_a_registered_local_destination() {
    let tmp = TempDir::new().unwrap();
    let home = tmp.path().join("Home");
    let studio = tmp.path().join("Studio");
    let archive = tmp.path().join("Archive");
    let denied_folder = tmp.path().join("Denied");
    for folder in [&home, &studio, &archive, &denied_folder] {
        fs::create_dir(folder).unwrap();
    }
    let base = tmp.path().join("spiti");
    let source = spiti_host::local_workspaces::register_or_resolve_in(&base, &home)
        .unwrap()
        .record;
    let destination = spiti_host::local_workspaces::register_or_resolve_in(&base, &studio)
        .unwrap()
        .record;
    let archive_record = spiti_host::local_workspaces::register_or_resolve_in(&base, &archive)
        .unwrap()
        .record;
    let review = tmp.path().join("review.json");
    fs::write(
        &review,
        serde_json::json!({
            studio.to_str().unwrap(): {"0.uri": "/Projects/Trip"}
        })
        .to_string(),
    )
    .unwrap();
    let socket = tmp.path().join("mac-app.sock");
    let listener = UnixListener::bind(&socket).unwrap();
    let peer = thread::spawn(move || {
        let copied = serde_json::json!({"ok": true, "result": {"path": "/.commands/studio-copy"}});
        let conflict = serde_json::json!({"ok": false, "error": "Command file revision conflict"});
        for (destination_id, response) in [
            (&destination.id, &copied),
            (&destination.id, &copied),
            (&archive_record.id, &conflict),
        ] {
            let (mut stream, _) = listener.accept().unwrap();
            let mut line = String::new();
            BufReader::new(&stream).read_line(&mut line).unwrap();
            let request: Value = serde_json::from_str(&line).unwrap();
            assert_eq!(request["command"], "command-file");
            assert_eq!(request["params"]["operation"], "copy");
            assert_eq!(request["params"]["workspace"], source.id);
            assert_eq!(request["params"]["destination"], destination_id.as_str());
            assert_eq!(request["params"]["path"], "/.commands/focus-layout");
            assert_eq!(request["params"]["revision"], "approved");
            if destination_id == &destination.id {
                assert_eq!(
                    request["params"]["reviewed_note_paths"],
                    serde_json::json!({"0.uri": "/Projects/Trip"})
                );
            } else {
                assert!(request["params"]["reviewed_note_paths"].is_null());
            }
            assert_eq!(
                request["params"]["operation_id"],
                "59d7404b-fbbb-4aa3-8a4c-42d107cb227a"
            );
            writeln!(stream, "{response}").unwrap();
        }
        listener.set_nonblocking(true).unwrap();
        assert_eq!(
            listener.accept().unwrap_err().kind(),
            std::io::ErrorKind::WouldBlock
        );
    });

    let copy = |destinations: &[&PathBuf]| {
        let mut command = Command::new(spiti_bin());
        command
            .env("SPITI_APP_SOCKET", &socket)
            .env("SPITI_WORKSPACES_BASE_DIR", &base)
            .env("SPITI_NO_AUTOSTART", "1")
            .args(["command-file", "--folder"])
            .arg(&home)
            .args([
                "copy",
                "/.commands/focus-layout",
                "--revision",
                "approved",
                "--operation-id",
                "59d7404b-fbbb-4aa3-8a4c-42d107cb227a",
            ]);
        for destination in destinations {
            command.arg("--to").arg(destination);
        }
        if destinations.contains(&&studio) {
            command.arg("--binding-review").arg(&review);
        }
        command.output().unwrap()
    };
    let copied = copy(&[&studio]);
    assert!(
        copied.status.success(),
        "{}",
        String::from_utf8_lossy(&copied.stderr)
    );
    assert_eq!(
        serde_json::from_slice::<Value>(&copied.stdout).unwrap()["path"],
        "/.commands/studio-copy"
    );
    let retried = copy(&[&denied_folder, &studio, &archive]);
    assert!(!retried.status.success());
    let outcomes: Value = serde_json::from_slice(&retried.stdout).unwrap();
    assert_eq!(outcomes[0]["destination"], denied_folder.to_str().unwrap());
    assert_eq!(
        outcomes[0]["error"],
        "The requested destination workspace is unavailable."
    );
    assert_eq!(outcomes[1]["receipt"]["path"], "/.commands/studio-copy");
    assert_eq!(outcomes[2]["error"], "Command file revision conflict");
    peer.join().unwrap();

    let denied = copy(&[&denied_folder]);
    assert!(!denied.status.success());
    let error = String::from_utf8_lossy(&denied.stderr);
    assert!(error.contains("destination workspace is unavailable"));
    assert!(!error.contains("focus-layout"));
}
