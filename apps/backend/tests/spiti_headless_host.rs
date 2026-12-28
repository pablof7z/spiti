use std::{
    collections::BTreeMap,
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    sync::Arc,
    time::Duration,
};

use serde_json::Value;
use spiti_host::{
    config::{HookAction, HookConfig, HookEvent},
    force::ForceFlags,
    hooks::{
        EditOrigin, HOOK_LOOPBACK_SESSION_ID, HookPayload, NoteEventContext, evaluate_hook,
        execute_hook,
    },
    outline::OrderedPatches,
    tree_edit::apply_tree_edit,
    workspace_peer::FolderWorkspace,
};
use tempfile::TempDir;
use uuid::Uuid;

fn spiti_bin() -> PathBuf {
    let raw = PathBuf::from(env!("CARGO_BIN_EXE_spiti"));
    if raw.is_absolute() {
        raw
    } else {
        std::env::current_dir().unwrap().join(raw)
    }
}

struct NodeGuard(Child);

impl Drop for NodeGuard {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn spawn_node(subcmd: &str, state_dir: &Path, cfg_path: &Path, sock_path: &Path) -> NodeGuard {
    let child = Command::new(spiti_bin())
        .args([subcmd])
        .env("SPITI_STATE_DIR", state_dir)
        .env("SPITI_DAEMON_CONFIG", cfg_path)
        .env("SPITI_PEER_SOCKET", sock_path)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .expect("spawn spiti node");
    NodeGuard(child)
}

async fn wait_for_socket(sock_path: &Path) {
    for _ in 0..100 {
        if sock_path.exists() {
            return;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("socket {} never appeared", sock_path.display());
}

fn default_hook(events: Vec<HookEvent>) -> HookConfig {
    HookConfig {
        id: "test-hook".to_owned(),
        enabled: true,
        group: None,
        events,
        paths: vec!["/**".to_owned()],
        attachment_kinds: Vec::new(),
        frontmatter: BTreeMap::new(),
        where_clause: None,
        view_path: None,
        view_as: None,
        as_member: None,
        time_zone: None,
        ignore_local: true,
        ignore_agent_edits: true,
        include_body: false,
        include_diff: false,
        debounce_secs: 0,
        action: HookAction::Command(vec!["/usr/bin/true".to_owned()]),
        timeout_secs: 5,
    }
}

fn make_ctx(
    event: HookEvent,
    is_local: bool,
    edit_origin: EditOrigin,
    agent_session_id: Option<&str>,
) -> NoteEventContext {
    NoteEventContext {
        event,
        group_id: Uuid::nil(),
        group_name: Some("Personal".to_owned()),
        group_slug: Some("personal".to_owned()),
        note_id: None,
        path: "projects/spiti/note.md".to_owned(),
        logical_path: Some("/projects/spiti/note".to_owned()),
        file_path: PathBuf::from("/tmp/projects/spiti/note.md"),
        note_metadata: Default::default(),
        timestamp_ms: 1_797_360_000_000,
        content_sha256: Some("abc123".to_owned()),
        author_id: Some("person-1".to_owned()),
        author_name: Some("Pablo".to_owned()),
        agent_session_id: agent_session_id.map(str::to_owned),
        is_local_device: is_local,
        edit_origin,
        added_lines: 1,
        removed_lines: 0,
        frontmatter: BTreeMap::new(),
        properties: Default::default(),
        unavailable_property_keys: Vec::new(),
        search_roster: Default::default(),
        related_notes: Vec::new(),
        catalog_mappings_at_deletion: None,
        presence: None,
        attachment_kinds: Vec::new(),
        body: Some("# Note\n".to_owned()),
        diff: None,
        archived_at_event: false,
    }
}

#[test]
fn edit_origin_fires_human_ui_created_and_updated_and_suppresses_agent_and_loopback() {
    let hook = default_hook(vec![HookEvent::NoteUpdated, HookEvent::NoteCreated]);

    // Local Mac UI update fires under default ignore_local=true.
    let ui_update = make_ctx(HookEvent::NoteUpdated, true, EditOrigin::HumanUi, None);
    assert!(evaluate_hook(&hook, &ui_update).matched);

    // Distinct same-family case: local Mac UI creation fires under default ignore_local=true.
    let ui_create = make_ctx(HookEvent::NoteCreated, true, EditOrigin::HumanUi, None);
    assert!(evaluate_hook(&hook, &ui_create).matched);

    // Local CLI agent edit is suppressed.
    let cli_agent = make_ctx(
        HookEvent::NoteUpdated,
        true,
        EditOrigin::CliAgent,
        Some("agy:123"),
    );
    assert!(!evaluate_hook(&hook, &cli_agent).matched);

    // Hook loopback edit is suppressed locally AND even if received over remote sync.
    let local_loopback = make_ctx(
        HookEvent::NoteUpdated,
        true,
        EditOrigin::HookLoopback,
        Some(HOOK_LOOPBACK_SESSION_ID),
    );
    assert!(!evaluate_hook(&hook, &local_loopback).matched);

    let remote_loopback = make_ctx(
        HookEvent::NoteUpdated,
        false,
        EditOrigin::Remote,
        Some(HOOK_LOOPBACK_SESSION_ID),
    );
    assert!(!evaluate_hook(&hook, &remote_loopback).matched);

    // Genuine remote human edit fires.
    let remote_human = make_ctx(HookEvent::NoteUpdated, false, EditOrigin::Remote, None);
    assert!(evaluate_hook(&hook, &remote_human).matched);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn shared_local_notes_bumps_data_revision_on_note_and_plugin_writes() {
    let dir = TempDir::new().unwrap();
    let db_path = dir.path().join("workspace.sqlite");
    let md_dir = dir.path().join("markdown");
    std::fs::create_dir_all(&md_dir).unwrap();

    let ws = Arc::new(FolderWorkspace::open(&db_path, &md_dir).unwrap());
    let peer = Arc::new(ws.peer().unwrap());
    peer.create_group("Personal".into(), "Pablo".into(), false)
        .unwrap();

    let snap0 = peer.sync_snapshot();
    assert_eq!(snap0.data_revision, 0);
    assert_eq!(snap0.plugin_data_revision, 0);

    // 1. Local tree_edit note write bumps SyncHub.data_revision (not plugin_data_revision).
    let patches: OrderedPatches = serde_json::from_value(serde_json::json!({
        "/inbox/wakeup": { "content": "# Wakeup\n\nHello world.\n" }
    }))
    .unwrap();
    let edit_lock = tokio::sync::Mutex::new(());
    let resp = apply_tree_edit(
        &ws,
        &peer,
        &edit_lock,
        patches,
        false,
        &ForceFlags::default(),
        None,
        None,
    )
    .await
    .unwrap();
    assert!(!resp.has_blocked());
    let snap1 = peer.sync_snapshot();
    assert!(
        snap1.data_revision > snap0.data_revision,
        "local note write must bump SyncHub.data_revision ({} -> {})",
        snap0.data_revision,
        snap1.data_revision
    );
    assert_eq!(
        snap1.plugin_data_revision, snap0.plugin_data_revision,
        "prose-only note write must not bump plugin_data_revision"
    );

    // 2. Local plugin write (pad create) bumps SyncHub.plugin_data_revision WITHOUT bumping data_revision.
    let pad_res = peer
        .invoke_plugin_note_action(
            "/inbox/wakeup".to_owned(),
            "pad".to_owned(),
            "create".to_owned(),
            r#"{"body":"Local plugin wakeup","utf16_start":0,"utf16_end":6}"#.to_owned(),
            "agent".to_owned(),
            "agent".to_owned(),
            None,
        )
        .unwrap();
    assert!(pad_res.ok && pad_res.did_mutate);
    let snap2 = peer.sync_snapshot();
    assert!(
        snap2.plugin_data_revision > snap1.plugin_data_revision,
        "local plugin write must bump SyncHub.plugin_data_revision ({} -> {})",
        snap1.plugin_data_revision,
        snap2.plugin_data_revision
    );
    assert_eq!(
        snap2.data_revision, snap1.data_revision,
        "local plugin write must not bump SyncHub.data_revision"
    );

    // 3. Plugin-only CLI tree_edit (setting a plugin-owned property with no markdown/catalog changes)
    // bumps plugin_data_revision WITHOUT bumping data_revision.
    let plugin_only_patches: OrderedPatches = serde_json::from_value(serde_json::json!({
        "/inbox/wakeup": { "properties": { "mosaico": true } }
    }))
    .unwrap();
    let plugin_only_resp = apply_tree_edit(
        &ws,
        &peer,
        &edit_lock,
        plugin_only_patches,
        false,
        &ForceFlags::default(),
        None,
        None,
    )
    .await
    .unwrap();
    assert!(!plugin_only_resp.has_blocked());
    let snap3 = peer.sync_snapshot();
    assert!(
        snap3.plugin_data_revision > snap2.plugin_data_revision,
        "plugin-only CLI tree_edit must bump plugin_data_revision ({} -> {})",
        snap2.plugin_data_revision,
        snap3.plugin_data_revision
    );
    assert_eq!(
        snap3.data_revision, snap2.data_revision,
        "plugin-only CLI tree_edit must not bump data_revision"
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn hook_subprocess_receives_loopback_marker_and_enriched_path() {
    let dir = TempDir::new().unwrap();
    let out_file = dir.path().join("env.txt");
    let script = dir.path().join("capture.sh");
    std::fs::write(
        &script,
        format!(
            "#!/bin/sh\nprintf '%s|%s' \"$SPITI_HOOK_LOOPBACK\" \"$PATH\" > '{}'\n",
            out_file.display()
        ),
    )
    .unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o755)).unwrap();
    }

    let mut hook = default_hook(vec![HookEvent::NoteUpdated]);
    hook.action = HookAction::Command(vec![script.to_string_lossy().into_owned()]);
    let ctx = make_ctx(HookEvent::NoteUpdated, true, EditOrigin::HumanUi, None);
    let payload = HookPayload::from_context(&hook, &ctx);
    let res = execute_hook(hook, payload, None, None, None).await;
    assert_eq!(res.entry.status, "ok", "hook failed: {res:?}");

    let captured = std::fs::read_to_string(&out_file).unwrap();
    let (loopback, path_val) = captured.split_once('|').unwrap();
    assert_eq!(loopback, "1");
    #[cfg(any(target_os = "macos", target_abi = "macabi"))]
    assert!(
        path_val.contains("/opt/homebrew/bin"),
        "expected enriched macOS PATH, got: {path_val}"
    );
    let _ = path_val;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn spiti_headless_and_daemon_alias_serve_same_state_and_socket() {
    let dir = TempDir::new().unwrap();
    let state_dir = dir.path().join("state");
    let cfg_path = dir.path().join("config.json");
    let sock_path = dir.path().join("spiti.sock");

    let create = Command::new(spiti_bin())
        .args(["group", "create", "ServerGroup", "--display-name", "Server"])
        .env("SPITI_STATE_DIR", &state_dir)
        .env("SPITI_DAEMON_CONFIG", &cfg_path)
        .env("SPITI_PEER_SOCKET", &sock_path)
        .output()
        .unwrap();
    assert!(create.status.success());

    // 1. Boot via canonical `spiti headless`.
    {
        let _headless = spawn_node("headless", &state_dir, &cfg_path, &sock_path);
        wait_for_socket(&sock_path).await;
        let out = Command::new(spiti_bin())
            .args(["run", "--list", "--json"])
            .env("SPITI_PEER_SOCKET", &sock_path)
            .env("SPITI_APP_SOCKET", dir.path().join("missing-app.sock"))
            .output()
            .unwrap();
        assert!(out.status.success());
        let val: Value = serde_json::from_slice(&out.stdout).unwrap();
        assert_eq!(val["endpoints"]["daemon"]["status"], "ok");
    }
    let _ = std::fs::remove_file(&sock_path);

    // 2. Restart from exact same state via `spiti daemon` alias.
    {
        let _daemon = spawn_node("daemon", &state_dir, &cfg_path, &sock_path);
        wait_for_socket(&sock_path).await;
        let out = Command::new(spiti_bin())
            .args(["ls", "-g", "servergroup"])
            .env("SPITI_PEER_SOCKET", &sock_path)
            .output()
            .unwrap();
        assert!(
            out.status.success(),
            "daemon alias ls failed: {}",
            String::from_utf8_lossy(&out.stderr)
        );
    }
}
