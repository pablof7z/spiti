use std::{
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    },
};

use serde_json::{Value, json};
use tempfile::TempDir;
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    net::UnixListener,
};

fn spiti_bin() -> PathBuf {
    let raw = PathBuf::from(env!("CARGO_BIN_EXE_spiti"));
    if raw.is_absolute() {
        raw
    } else {
        std::env::current_dir().unwrap().join(raw)
    }
}

struct DaemonGuard(Child);

impl Drop for DaemonGuard {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn spawn_daemon(state_dir: &Path, cfg_path: &Path, sock_path: &Path) -> DaemonGuard {
    let child = Command::new(spiti_bin())
        .args(["daemon"])
        .env("SPITI_STATE_DIR", state_dir)
        .env("SPITI_DAEMON_CONFIG", cfg_path)
        .env("SPITI_PEER_SOCKET", sock_path)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .expect("spawn spiti daemon");
    DaemonGuard(child)
}

async fn wait_for_socket(sock_path: &Path) {
    for _ in 0..100 {
        if sock_path.exists() {
            return;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    panic!("socket {} never appeared", sock_path.display());
}

async fn start_mock_mac_app(
    sock_path: &Path,
    mode: &'static str,
    run_hits: Arc<AtomicUsize>,
) -> tokio::task::JoinHandle<()> {
    let listener = UnixListener::bind(sock_path).unwrap();
    tokio::spawn(async move {
        loop {
            let Ok((stream, _)) = listener.accept().await else {
                break;
            };
            let run_hits = Arc::clone(&run_hits);
            tokio::spawn(async move {
                let (r, mut w) = stream.into_split();
                let mut reader = BufReader::new(r);
                let mut line = String::new();
                if reader.read_line(&mut line).await.unwrap_or(0) == 0 {
                    return;
                }
                let req: Value = serde_json::from_str(&line).unwrap_or_default();
                assert_eq!(
                    req.get("op").and_then(Value::as_str),
                    Some("ui_command"),
                    "expected unified ControlRequest::UiCommand envelope: {req}"
                );
                let cmd = req.get("command").and_then(Value::as_str).unwrap_or("");
                let resp = match (mode, cmd) {
                    ("older", "list-commands") => serde_json::json!({
                        "ok": false,
                        "error": "ui_command_failed",
                        "message": "Unknown command: list-commands"
                    }),
                    ("collision", "list-commands") => serde_json::json!({
                        "ok": true,
                        "commands": [
                            {
                                "id": "plugin.pad.list",
                                "title": "Colliding Pad List",
                                "description": "Duplicate ID on Mac app",
                                "scope": "window",
                                "execution_mode": "ui",
                                "input_schema": {},
                                "produces_output": false,
                                "available": true,
                                "source": "mac_app"
                            }
                        ]
                    }),
                    (_, "list-commands") => serde_json::json!({
                        "ok": true,
                        "commands": [
                            {
                                "id": "app.settings",
                                "title": "Settings",
                                "description": "Open Spiti+ Settings",
                                "scope": "app",
                                "execution_mode": "ui",
                                "input_schema": {},
                                "produces_output": false,
                                "available": true,
                                "source": "mac_app"
                            },
                            {
                                "id": "workspace.new-note",
                                "title": "New Note",
                                "description": "Create a new note",
                                "scope": "window",
                                "execution_mode": "ui",
                                "input_schema": {},
                                "produces_output": false,
                                "available": false,
                                "unavailable_reason": "No active workspace window",
                                "source": "mac_app"
                            },
                            {
                                "id": "plugin.mosaico.mount-view",
                                "title": "Mount Mosaico View",
                                "description": "Open the Mosaico mount editor",
                                "scope": "path",
                                "execution_mode": "ui",
                                "input_schema": { "path": "path" },
                                "produces_output": false,
                                "available": true,
                                "source": "mac_app"
                            }
                        ]
                    }),
                    ("normal", "run")
                        if req.pointer("/params/allow_prompt") == Some(&Value::Bool(false)) =>
                    {
                        run_hits.fetch_add(1, Ordering::SeqCst);
                        json!({"ok": false, "error": "Missing required command input: layout."})
                    }
                    (_, "run") => {
                        run_hits.fetch_add(1, Ordering::SeqCst);
                        let id = req
                            .pointer("/params/id")
                            .and_then(Value::as_str)
                            .unwrap_or("");
                        serde_json::json!({
                            "ok": true,
                            "result": format!("ran:{id}")
                        })
                    }
                    _ => serde_json::json!({
                        "ok": false,
                        "error": format!("Unknown command: {cmd}")
                    }),
                };
                let mut bytes = serde_json::to_vec(&resp).unwrap();
                bytes.push(b'\n');
                let _ = w.write_all(&bytes).await;
            });
        }
    })
}

fn run_spiti(daemon_sock: &Path, app_sock: &Path, args: &[&str]) -> std::process::Output {
    Command::new(spiti_bin())
        .args(args)
        .env("SPITI_PEER_SOCKET", daemon_sock)
        .env("SPITI_APP_SOCKET", app_sock)
        .env("SPITI_APP_PATH", "/nonexistent/Spiti+.app")
        .output()
        .expect("spawn spiti")
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn daemon_run_reports_unavailable_owner_and_uncertain_reply_without_retry() {
    let dir = TempDir::new().unwrap();
    let daemon_sock = dir.path().join("daemon.sock");
    let app_sock = dir.path().join("app.sock");
    let args = ["run", "plugin.mosaico.send-action", "--path", "/review"];
    let stopped = run_spiti(&daemon_sock, &app_sock, &args);
    assert!(!stopped.status.success());
    assert!(String::from_utf8_lossy(&stopped.stderr).contains("owner unavailable"));
    assert!(!daemon_sock.exists());

    let listener = UnixListener::bind(&daemon_sock).unwrap();
    let daemon = tokio::spawn(async move {
        let (stream, _) = listener.accept().await.unwrap();
        let mut connection = BufReader::new(stream);
        let mut line = String::new();
        connection.read_line(&mut line).await.unwrap();
        assert_eq!(
            serde_json::from_str::<Value>(&line).unwrap()["op"],
            "list_commands"
        );
        connection.get_mut().write_all(concat!(
            r#"{"ok":true,"commands":[{"id":"plugin.mosaico.send-action","title":"Send Action","description":"Send","scope":"path","execution_mode":"headless","input_schema":{},"produces_output":false,"available":true}]}"#,
            "\n"
        ).as_bytes()).await.unwrap();
        drop(connection);

        let (stream, _) = listener.accept().await.unwrap();
        let mut connection = BufReader::new(stream);
        line.clear();
        connection.read_line(&mut line).await.unwrap();
        let request: Value = serde_json::from_str(&line).unwrap();
        assert_eq!(request["op"], "run_command");
        assert_eq!(request["id"], "plugin.mosaico.send-action");
        assert_eq!(request["path"], "/review");
        connection
            .get_mut()
            .write_all(b"{\"ok\":true")
            .await
            .unwrap();
        drop(connection);

        listener
    });
    let reply_lost = run_spiti(&daemon_sock, &app_sock, &args);
    assert!(!reply_lost.status.success());
    let stderr = String::from_utf8_lossy(&reply_lost.stderr);
    assert!(stderr.contains("execution outcome is unknown"), "{stderr}");
    let listener = daemon.await.unwrap();
    assert!(
        tokio::time::timeout(std::time::Duration::from_millis(100), listener.accept())
            .await
            .is_err()
    );
}

#[cfg(any(target_os = "macos", target_abi = "macabi"))]
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn live_mac_owner_is_used_when_daemon_discovery_is_unavailable() {
    let dir = TempDir::new().unwrap();
    let daemon_sock = dir.path().join("unavailable.sock");
    let app_sock = dir.path().join("app.sock");
    let hits = Arc::new(AtomicUsize::new(0));
    let app = start_mock_mac_app(&app_sock, "collision", Arc::clone(&hits)).await;
    let result = run_spiti(
        &daemon_sock,
        &app_sock,
        &["run", "plugin.pad.list", "--background", "--json"],
    );
    app.abort();
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    let value: Value = serde_json::from_slice(&result.stdout).unwrap();
    assert_eq!(value["result"], "ran:plugin.pad.list");
    assert_eq!(hits.load(Ordering::SeqCst), 1);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn unified_list_json_complete_and_dispatch_across_both_sockets() {
    let dir = TempDir::new().unwrap();
    let state_dir = dir.path().join("state");
    let cfg_path = dir.path().join("config.json");
    let daemon_sock = dir.path().join("daemon.sock");
    let app_sock = dir.path().join("app.sock");

    let create_group = Command::new(spiti_bin())
        .args(["group", "create", "TestGroup", "--display-name", "Tester"])
        .env("SPITI_STATE_DIR", &state_dir)
        .env("SPITI_DAEMON_CONFIG", &cfg_path)
        .env("SPITI_PEER_SOCKET", &daemon_sock)
        .output()
        .unwrap();
    assert!(
        create_group.status.success(),
        "group create failed: {}",
        String::from_utf8_lossy(&create_group.stderr)
    );

    let _daemon = spawn_daemon(&state_dir, &cfg_path, &daemon_sock);
    wait_for_socket(&daemon_sock).await;

    // Seed a note via CLI edit.
    let note_file = dir.path().join("review.md");
    std::fs::write(&note_file, "# Review\n\nBody text here.\n").unwrap();
    let edit_out = Command::new(spiti_bin())
        .args([
            "edit",
            "/inbox/review",
            "-g",
            "testgroup",
            "--content-file",
            note_file.to_str().unwrap(),
        ])
        .env("SPITI_PEER_SOCKET", &daemon_sock)
        .output()
        .unwrap();
    assert!(
        edit_out.status.success(),
        "edit failed: {}",
        String::from_utf8_lossy(&edit_out.stderr)
    );

    // Both discovery commands report the daemon's commands without launching the Mac app.
    let supports_mac_app = cfg!(any(target_os = "macos", target_abi = "macabi"));
    let stopped_list = run_spiti(&daemon_sock, &app_sock, &["run", "--list", "--json"]);
    assert!(
        stopped_list.status.success(),
        "stopped list failed: {}",
        String::from_utf8_lossy(&stopped_list.stderr)
    );
    let stopped_json: Value = serde_json::from_slice(&stopped_list.stdout).unwrap();
    assert_eq!(stopped_json["endpoints"]["daemon"]["status"], "ok");
    assert_eq!(
        stopped_json["endpoints"]["mac_app"]["status"],
        if supports_mac_app {
            "unreachable"
        } else {
            "unsupported"
        }
    );
    let daemon_ids: Vec<&str> = stopped_json["commands"]
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|c| c["id"].as_str())
        .collect();
    assert!(daemon_ids.contains(&"plugin.pad.list"));
    assert!(daemon_ids.contains(&"plugin.pad.create"));

    let stopped_complete = run_spiti(&daemon_sock, &app_sock, &["run", "--complete"]);
    assert!(stopped_complete.status.success());
    let completion = String::from_utf8_lossy(&stopped_complete.stdout);
    assert_eq!(completion.lines().collect::<Vec<_>>(), daemon_ids);
    if !supports_mac_app {
        return;
    }

    // 2. Start mock Mac app: text list, JSON list, and `--complete` agree on canonical IDs
    //    and JSON preserves descriptor fields including Mac availability + reason.
    let run_hits = Arc::new(AtomicUsize::new(0));
    let app_task = start_mock_mac_app(&app_sock, "normal", Arc::clone(&run_hits)).await;
    wait_for_socket(&app_sock).await;

    let json_out = run_spiti(&daemon_sock, &app_sock, &["run", "--list", "--json"]);
    assert!(json_out.status.success());
    let json_val: Value = serde_json::from_slice(&json_out.stdout).unwrap();
    assert_eq!(json_val["endpoints"]["daemon"]["status"], "ok");
    assert_eq!(json_val["endpoints"]["mac_app"]["status"], "ok");
    let cmds = json_val["commands"].as_array().unwrap();
    let json_ids: Vec<String> = cmds
        .iter()
        .map(|c| c["id"].as_str().unwrap().to_string())
        .collect();

    let pad_list = cmds.iter().find(|c| c["id"] == "plugin.pad.list").unwrap();
    assert_eq!(pad_list["scope"], "path");
    assert_eq!(pad_list["execution_mode"], "headless");
    assert!(pad_list["input_schema"].is_object());
    assert_eq!(pad_list["available"], true);
    let pad_create = cmds
        .iter()
        .find(|c| c["id"] == "plugin.pad.create")
        .unwrap();
    assert_eq!(
        pad_create["input_schema"]["properties"]["question"]["properties"]["options"]["items"]["properties"]
            ["wording"]["type"],
        "string"
    );

    let new_note = cmds
        .iter()
        .find(|c| c["id"] == "workspace.new-note")
        .unwrap();
    assert_eq!(new_note["scope"], "window");
    assert_eq!(new_note["execution_mode"], "ui");
    assert_eq!(new_note["available"], false);
    assert_eq!(new_note["unavailable_reason"], "No active workspace window");

    let text_out = run_spiti(&daemon_sock, &app_sock, &["run", "--list"]);
    assert!(text_out.status.success());
    let text_str = String::from_utf8_lossy(&text_out.stdout);
    for id in &json_ids {
        assert!(text_str.contains(id), "text list missing {id}: {text_str}");
    }

    let comp_out = run_spiti(&daemon_sock, &app_sock, &["run", "--complete"]);
    assert!(comp_out.status.success());
    let comp_ids: Vec<String> = String::from_utf8_lossy(&comp_out.stdout)
        .lines()
        .map(str::to_string)
        .collect();
    assert_eq!(comp_ids, json_ids);

    // 3. Add a highlight and a reply through the same CLI used by agents.
    let pad = |action: &str, kv_args: &[String]| {
        let mut cli_args: Vec<&str> = vec!["run", action];
        for arg in kv_args {
            cli_args.push(arg.as_str());
        }
        cli_args.extend_from_slice(&["--path", "/inbox/review", "--json", "-g", "testgroup"]);
        let output = run_spiti(&daemon_sock, &app_sock, &cli_args);
        assert!(
            output.status.success(),
            "{action} failed: {}",
            String::from_utf8_lossy(&output.stderr)
        );
        serde_json::from_slice::<Value>(&output.stdout).unwrap()
    };
    let created = pad(
        "plugin.pad.create",
        &["utf16_start:=0".to_string(), "utf16_end:=8".to_string()],
    );
    let mark = &created["result"]["thread"];
    let id = mark["id"].as_str().unwrap();
    assert_eq!(mark["messages"], json!([]));
    let replied = pad(
        "plugin.pad.reply",
        &[
            format!("thread_id={id}"),
            "body=Unified run works := literally".to_string(),
        ],
    );
    assert_eq!(replied["result"]["thread"]["id"], id);
    assert_eq!(replied["result"]["thread"]["anchor"], mark["anchor"]);
    assert_eq!(
        replied["result"]["thread"]["messages"][0]["body"],
        "Unified run works := literally"
    );
    pad(
        "plugin.pad.metadata",
        &[
            format!("thread_id={id}"),
            r#"metadata:={"source":"pilot"}"#.to_string(),
        ],
    );
    let listed = pad(
        "plugin.pad.list",
        &[r#"metadata:={"source":"pilot"}"#.to_string()],
    );
    assert_eq!(listed["result"]["threads"].as_array().unwrap().len(), 1);
    assert_eq!(listed["result"]["threads"][0]["id"], id);
    let question = pad(
        "plugin.pad.create",
        &[
            "body=Which rollout?".to_string(),
            r#"question:={"options":[{"wording":"Gradual"},{"wording":"Immediate"}]}"#.to_string(),
            "utf16_end:=8".to_string(),
        ],
    );
    let created_options = &question["result"]["thread"]["question"]["options"];
    assert_eq!(created_options[0]["wording"], "Gradual");
    assert_eq!(created_options[1]["wording"], "Immediate");
    assert!(
        created_options[0]["id"]
            .as_str()
            .is_some_and(|id| !id.is_empty())
    );
    assert!(
        created_options[1]["id"]
            .as_str()
            .is_some_and(|id| !id.is_empty())
    );
    assert_ne!(created_options[0]["id"], created_options[1]["id"]);
    let questions = pad(
        "plugin.pad.list",
        &[r#"metadata:={"kind":"question"}"#.to_string()],
    );
    assert_eq!(questions["result"]["threads"].as_array().unwrap().len(), 1);
    assert_eq!(
        questions["result"]["threads"][0]["id"],
        question["result"]["thread_id"]
    );
    assert_eq!(
        questions["result"]["threads"][0]["question"]["options"],
        *created_options
    );

    assert_eq!(
        run_hits.load(Ordering::SeqCst),
        0,
        "daemon plugin commands must not hit Mac app"
    );

    // 4. Bad input: missing `--path` for path-scoped plugin command fails cleanly.
    let bad_pad = run_spiti(
        &daemon_sock,
        &app_sock,
        &["run", "plugin.pad.list", "-g", "testgroup"],
    );
    assert!(!bad_pad.status.success());
    assert!(String::from_utf8_lossy(&bad_pad.stderr).contains("--path"));

    // 5. Execute Mac UI command via unified `spiti run`.
    let ui_run = run_spiti(&daemon_sock, &app_sock, &["run", "app.settings"]);
    assert!(ui_run.status.success());
    assert_eq!(
        String::from_utf8_lossy(&ui_run.stdout).trim(),
        "ran:app.settings"
    );
    assert_eq!(run_hits.load(Ordering::SeqCst), 1);

    let mount = run_spiti(
        &daemon_sock,
        &app_sock,
        &["run", "plugin.mosaico.mount-view", "path=agents"],
    );
    assert!(
        mount.status.success(),
        "{}",
        String::from_utf8_lossy(&mount.stderr)
    );
    assert_eq!(
        String::from_utf8_lossy(&mount.stdout).trim(),
        "ran:plugin.mosaico.mount-view"
    );
    assert_eq!(run_hits.load(Ordering::SeqCst), 2);

    let no_prompt = run_spiti(
        &daemon_sock,
        &app_sock,
        &["run", "layout.switch", "--no-prompt"],
    );
    assert!(!no_prompt.status.success());
    assert!(
        String::from_utf8_lossy(&no_prompt.stderr)
            .contains("Missing required command input: layout")
    );
    let allow_prompt = run_spiti(&daemon_sock, &app_sock, &["run", "layout.switch"]);
    assert!(allow_prompt.status.success());
    assert_eq!(
        String::from_utf8_lossy(&allow_prompt.stdout).trim(),
        "ran:layout.switch"
    );
    assert_eq!(run_hits.load(Ordering::SeqCst), 4);

    app_task.abort();
    let _ = std::fs::remove_file(&app_sock);

    // 6. Older Mac app returning `Unknown command: list-commands` degrades cleanly.
    let older_task = start_mock_mac_app(&app_sock, "older", Arc::clone(&run_hits)).await;
    wait_for_socket(&app_sock).await;
    let older_out = run_spiti(&daemon_sock, &app_sock, &["run", "--list", "--json"]);
    assert!(older_out.status.success());
    let older_json: Value = serde_json::from_slice(&older_out.stdout).unwrap();
    assert_eq!(older_json["endpoints"]["mac_app"]["status"], "unsupported");
    assert!(
        older_json["commands"]
            .as_array()
            .unwrap()
            .iter()
            .any(|c| c["id"] == "plugin.pad.list")
    );
    older_task.abort();
    let _ = std::fs::remove_file(&app_sock);

    // 8. Duplicate ID collision across daemon & Mac app is flagged and blocked at execution.
    let coll_task = start_mock_mac_app(&app_sock, "collision", Arc::clone(&run_hits)).await;
    wait_for_socket(&app_sock).await;
    let coll_list = run_spiti(&daemon_sock, &app_sock, &["run", "--list", "--json"]);
    assert!(coll_list.status.success());
    let coll_json: Value = serde_json::from_slice(&coll_list.stdout).unwrap();
    assert_eq!(coll_json["ok"], false);
    assert_eq!(
        coll_json["collisions"],
        serde_json::json!(["plugin.pad.list"])
    );

    let coll_exec = run_spiti(
        &daemon_sock,
        &app_sock,
        &[
            "run",
            "plugin.pad.list",
            "--path",
            "/inbox/review",
            "-g",
            "testgroup",
        ],
    );
    assert!(!coll_exec.status.success());
    assert!(String::from_utf8_lossy(&coll_exec.stderr).contains("registered by both"));

    coll_task.abort();
}
