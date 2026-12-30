use std::sync::Arc;

use super::*;
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    net::UnixStream,
};

struct EchoBridge;

#[async_trait::async_trait]
impl MacUiCommandBridge for EchoBridge {
    async fn handle_command_json(&self, request_json: String) -> String {
        if let Ok(val) = serde_json::from_str::<serde_json::Value>(&request_json)
            && val.get("command").and_then(|v| v.as_str()) == Some("ping")
        {
            return r#"{"ok":true}"#.to_owned();
        }
        serde_json::json!({ "ok": true, "result": request_json }).to_string()
    }
}

#[tokio::test]
async fn mac_control_host_serves_ui_commands_over_single_socket_and_cleans_up_on_stop() {
    let dir = tempfile::TempDir::new().unwrap();
    let sock = dir.path().join("spiti.sock");
    let host = MacControlHostServer::new();
    assert!(host.start(sock.to_string_lossy().into_owned(), None));
    assert!(sock.exists());

    // 1. Without a registered UI bridge, `ui_command` returns `ui_unavailable`.
    let mut s0 = UnixStream::connect(&sock).await.unwrap();
    s0.write_all(b"{\"op\":\"ui_command\",\"command\":\"ping\"}\n")
        .await
        .unwrap();
    let mut line0 = String::new();
    BufReader::new(s0).read_line(&mut line0).await.unwrap();
    let val0: serde_json::Value = serde_json::from_str(&line0).unwrap();
    assert_eq!(val0["ok"], false);
    assert_eq!(val0["error"], "ui_unavailable");

    // 2. After registering the UI bridge, `ping` and other UI commands forward over `spiti.sock`.
    host.set_ui_command_bridge(Some(Arc::new(EchoBridge)));

    let mut s1 = UnixStream::connect(&sock).await.unwrap();
    s1.write_all(b"{\"op\":\"ui_command\",\"command\":\"ping\"}\n")
        .await
        .unwrap();
    let mut line = String::new();
    BufReader::new(s1).read_line(&mut line).await.unwrap();
    assert_eq!(line.trim(), r#"{"ok":true}"#);

    let mut s2 = UnixStream::connect(&sock).await.unwrap();
    s2.write_all(b"{\"op\":\"ui_command\",\"command\":\"list-commands\"}\n")
        .await
        .unwrap();
    let mut line2 = String::new();
    BufReader::new(s2).read_line(&mut line2).await.unwrap();
    let val: serde_json::Value = serde_json::from_str(&line2).unwrap();
    assert_eq!(val["ok"], true);
    assert_eq!(val["result"], r#"{"command":"list-commands"}"#);

    // 3. `stop()` cleanly unlinks socket file (no stale socket left behind).
    host.stop();
    assert!(!sock.exists());
}

#[tokio::test]
async fn mac_control_host_stop_cancels_in_flight_ui_command_promptly() {
    use std::time::{Duration, Instant};

    struct BlockingBridge {
        entered: Arc<tokio::sync::Notify>,
    }

    #[async_trait::async_trait]
    impl MacUiCommandBridge for BlockingBridge {
        async fn handle_command_json(&self, _request_json: String) -> String {
            self.entered.notify_one();
            std::future::pending::<()>().await;
            unreachable!()
        }
    }

    let dir = tempfile::TempDir::new().unwrap();
    let sock = dir.path().join("spiti.sock");
    let host = Arc::new(MacControlHostServer::new());
    let entered = Arc::new(tokio::sync::Notify::new());
    host.set_ui_command_bridge(Some(Arc::new(BlockingBridge {
        entered: Arc::clone(&entered),
    })));
    assert!(host.start(sock.to_string_lossy().into_owned(), None));

    let mut client = UnixStream::connect(&sock).await.unwrap();
    client
        .write_all(b"{\"op\":\"ui_command\",\"command\":\"run\"}\n")
        .await
        .unwrap();
    tokio::time::timeout(Duration::from_secs(2), entered.notified())
        .await
        .expect("UI command should enter bridge handler");

    let host_for_stop = Arc::clone(&host);
    let elapsed = tokio::task::spawn_blocking(move || {
        let started = Instant::now();
        host_for_stop.stop();
        started.elapsed()
    })
    .await
    .unwrap();

    assert!(
        elapsed < Duration::from_secs(1),
        "stop() with an in-flight UiCommand should cancel immediately instead of waiting for the 3s drain timeout (took {elapsed:?})"
    );
    assert!(!sock.exists());

    let mut line = String::new();
    let n = BufReader::new(client).read_line(&mut line).await.unwrap();
    assert_eq!(n, 0, "cancelled client should observe EOF, got: {line:?}");
}

#[tokio::test]
async fn mac_control_host_serves_shared_live_local_notes_and_cleans_up_on_stop() {
    let dir = tempfile::TempDir::new().unwrap();
    let state_path = dir.path().join("workspace.sqlite");
    let md_dir = dir.path().join("notes");
    let sock = dir.path().join("control.sock");
    let group_id = uuid::Uuid::new_v4();

    // Simulate Swift's WorkspaceStore opening LocalNotes first.
    let ui_peer = notes_peer::LocalNotes::open(state_path.to_string_lossy().into_owned())
        .expect("open ui LocalNotes");
    ui_peer
        .create_group("Personal".to_owned(), "Test".to_owned(), true)
        .unwrap();
    assert!(
        ui_peer
            .create_note_if_absent("Inbox.md".to_owned(), "# Inbox\nhello from UI\n".to_owned(),)
            .unwrap()
            .saved
    );
    let rev_before = ui_peer.sync_snapshot().data_revision;

    // Start embedded control host and register the live group.
    let host = MacControlHostServer::new();
    assert!(host.start(sock.to_string_lossy().into_owned(), None));
    assert!(host.register_group(
        group_id.to_string(),
        state_path.to_string_lossy().into_owned(),
        md_dir.to_string_lossy().into_owned(),
    ));

    // 1. ListGroups over Unix socket returns the registered group.
    let mut s1 = UnixStream::connect(&sock).await.unwrap();
    s1.write_all(b"{\"op\":\"list_groups\"}\n").await.unwrap();
    let mut resp1 = String::new();
    BufReader::new(s1).read_line(&mut resp1).await.unwrap();
    let val1: serde_json::Value = serde_json::from_str(&resp1).unwrap();
    assert_eq!(val1["ok"], true);
    let groups = val1["groups"].as_array().unwrap();
    assert_eq!(groups.len(), 1);
    assert_eq!(groups[0]["id"], group_id.to_string());
    assert_eq!(groups[0]["name"], "Personal");

    // 2. List notes over Unix socket sees the UI-created note immediately.
    let mut s2 = UnixStream::connect(&sock).await.unwrap();
    s2.write_all(b"{\"op\":\"list\",\"group\":\"personal\"}\n")
        .await
        .unwrap();
    let mut resp2 = String::new();
    BufReader::new(s2).read_line(&mut resp2).await.unwrap();
    let val2: serde_json::Value = serde_json::from_str(&resp2).unwrap();
    assert_eq!(val2["ok"], true);
    let notes = val2["notes"].as_array().unwrap();
    assert!(
        notes.iter().any(|n| n["path"] == "/Inbox"),
        "expected /Inbox in list response: {notes:?}"
    );

    // 3. Write via ControlRequest::Edit is immediately visible in `ui_peer`
    //    and bumps `data_revision` so co-hosted UI observers reload immediately.
    let mut s3 = UnixStream::connect(&sock).await.unwrap();
    s3.write_all(
            b"{\"op\":\"edit\",\"group\":\"personal\",\"patches\":[{\"path\":\"/from-cli\",\"content\":\"# From CLI\\nshared store\\n\"}]}\n",
        )
        .await
        .unwrap();
    let mut resp3 = String::new();
    BufReader::new(s3).read_line(&mut resp3).await.unwrap();
    let val3: serde_json::Value = serde_json::from_str(&resp3).unwrap();
    assert_eq!(val3["ok"], true, "edit response: {resp3}");

    let ui_paths: Vec<String> = ui_peer
        .notes()
        .unwrap()
        .into_iter()
        .map(|n| n.path)
        .collect();
    assert!(
        ui_paths.iter().any(|p| p.contains("from-cli")),
        "UI peer should immediately see CLI edit via shared CheckpointStore: {ui_paths:?}"
    );
    assert!(
        ui_peer.sync_snapshot().data_revision > rev_before,
        "CLI edit must bump shared SyncHub data_revision for co-hosted UI reload"
    );

    // 4. `stop()` unlinks socket and leaves UI peer operational.
    host.stop();
    assert!(!sock.exists());
    assert!(ui_peer.notes().is_ok());
}

#[tokio::test]
async fn mac_control_host_manages_hooks_in_process_without_socket_rpcs() {
    use std::os::unix::fs::PermissionsExt;

    let dir = tempfile::TempDir::new().unwrap();
    let state_path = dir.path().join("workspace.sqlite");
    let md_dir = dir.path().join("notes");
    let sock = dir.path().join("control.sock");
    let cfg_path = dir.path().join("config.json");
    let hooks_path = dir.path().join("hooks.json");
    let group_id = uuid::Uuid::new_v4();

    let ui_peer = notes_peer::LocalNotes::open(state_path.to_string_lossy().into_owned())
        .expect("open ui LocalNotes");
    ui_peer
        .create_group("Personal".to_owned(), "Test".to_owned(), true)
        .unwrap();
    assert!(
        ui_peer
            .create_note_if_absent(
                "notes/sample.md".to_owned(),
                "---\nstatus: in-progress\n---\n\n# Sample\n".to_owned(),
            )
            .unwrap()
            .saved
    );

    let initial_hook = serde_json::json!([{
        "id": "demo-hook",
        "enabled": true,
        "group": "personal",
        "events": ["note.saved"],
        "paths": ["notes/**"],
        "ignore_local": true,
        "ignore_agent_edits": true,
        "debounce_secs": 5,
        "timeout_secs": 30,
        "command": ["/bin/true"]
    }]);
    std::fs::write(
        &hooks_path,
        serde_json::to_vec_pretty(&initial_hook).unwrap(),
    )
    .unwrap();

    let host = MacControlHostServer::new();
    assert!(host.start(
        sock.to_string_lossy().into_owned(),
        Some(cfg_path.to_string_lossy().into_owned()),
    ));
    assert!(host.register_group(
        group_id.to_string(),
        state_path.to_string_lossy().into_owned(),
        md_dir.to_string_lossy().into_owned(),
    ));

    // 1. In-process status returns the configured hook with no socket_path or host_kind fields.
    let status: serde_json::Value =
        serde_json::from_str(&host.hooks_status_json().unwrap()).unwrap();
    assert!(status.get("socket_path").is_none());
    assert!(status.get("host_kind").is_none());
    let rev = status["active_revision"].as_str().unwrap().to_owned();
    assert_eq!(status["hooks"][0]["config"]["id"], "demo-hook");

    // 2. Toggle rule in-process.
    let toggled: serde_json::Value = serde_json::from_str(
        &host
            .hook_set_enabled_json(rev, Some("demo-hook".into()), false)
            .unwrap(),
    )
    .unwrap();
    assert_eq!(toggled["activated"], true);
    assert_eq!(toggled["status"]["hooks"][0]["effective_enabled"], false);

    // 3. Save hook in-process and reload from disk after an external edit.
    let rev2 = toggled["status"]["active_revision"]
        .as_str()
        .unwrap()
        .to_owned();
    let edited_hook = serde_json::json!({
        "id": "demo-hook",
        "enabled": true,
        "group": "personal",
        "events": ["note.saved"],
        "paths": ["notes/**"],
        "ignore_local": true,
        "ignore_agent_edits": true,
        "debounce_secs": 11,
        "timeout_secs": 30,
        "command": ["/bin/echo", "arg with spaces"]
    })
    .to_string();
    let saved: serde_json::Value = serde_json::from_str(
        &host
            .hook_save_json(rev2, Some("demo-hook".into()), edited_hook)
            .unwrap(),
    )
    .unwrap();
    assert_eq!(saved["saved"], true);
    assert_eq!(saved["activated"], true);
    assert_eq!(saved["status"]["hooks"][0]["config"]["debounce_secs"], 11);

    let disk_hook = serde_json::json!([{
        "id": "demo-hook",
        "enabled": true,
        "group": "personal",
        "events": ["note.saved"],
        "paths": ["notes/**"],
        "ignore_local": true,
        "ignore_agent_edits": true,
        "debounce_secs": 22,
        "timeout_secs": 30,
        "command": ["/bin/true"]
    }]);
    std::fs::write(&hooks_path, serde_json::to_vec_pretty(&disk_hook).unwrap()).unwrap();
    let reloaded: serde_json::Value =
        serde_json::from_str(&host.hooks_reload_json().unwrap()).unwrap();
    assert_eq!(reloaded["activated"], true);
    assert_eq!(
        reloaded["status"]["hooks"][0]["config"]["debounce_secs"],
        22
    );

    // 4. Test-match unsaved draft in-process never launches the hook executable.
    let marker = dir.path().join("must-not-exist.marker");
    let script = dir.path().join("touch-marker.sh");
    std::fs::write(&script, format!("#!/bin/sh\ntouch {}\n", marker.display())).unwrap();
    std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o755)).unwrap();

    let draft = serde_json::json!({
        "id": "draft-only",
        "enabled": true,
        "group": "personal",
        "events": ["note.saved"],
        "paths": ["notes/**"],
        "ignore_local": true,
        "ignore_agent_edits": true,
        "debounce_secs": 0,
        "timeout_secs": 30,
        "command": [script.to_string_lossy()]
    })
    .to_string();

    let matched: serde_json::Value = serde_json::from_str(
        &host
            .hook_test_match_json(
                draft.clone(),
                Some("personal".into()),
                "/notes/sample".into(),
                "note.saved".into(),
                Some("human_ui".into()),
            )
            .unwrap(),
    )
    .unwrap();
    assert_eq!(matched["matched"], true, "{matched}");

    let loopback: serde_json::Value = serde_json::from_str(
        &host
            .hook_test_match_json(
                draft.clone(),
                Some("personal".into()),
                "/notes/sample".into(),
                "note.saved".into(),
                Some("hook_loopback".into()),
            )
            .unwrap(),
    )
    .unwrap();
    assert_eq!(loopback["matched"], false, "{loopback}");
    assert!(
        !marker.exists(),
        "hook_test_match_json must never launch the hook executable"
    );

    // 5. Invalid JSON / event errors map to OperationFailed.
    assert!(matches!(
        host.hook_save_json("rev".into(), None, "{not-json".into()),
        Err(MacHooksError::OperationFailed { .. })
    ));
    assert!(matches!(
        host.hook_test_match_json(
            draft,
            Some("personal".into()),
            "/notes/sample".into(),
            "note.bogus".into(),
            None,
        ),
        Err(MacHooksError::OperationFailed { .. })
    ));

    // 6. Stopped host reports HostNotRunning.
    host.stop();
    assert!(matches!(
        host.hooks_status_json(),
        Err(MacHooksError::HostNotRunning { .. })
    ));
}
