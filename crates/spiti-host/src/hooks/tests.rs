use std::{
    collections::{BTreeMap, HashMap},
    fs,
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    thread,
    time::{Duration, Instant},
};

use anyhow::{Context, Result};
use loro::LoroDoc;
use notes_peer::{
    LocalNotes,
    checkpoint::{CheckpointStore, RoomCheckpoint},
    logical_path::LogicalPath,
    spiti_plugin_api::CommandInvocationContext,
    view_definition::ViewDefinition,
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::WorkspacePath,
};
use serde_json::Value;
use tempfile::tempdir;
use tokio::sync::{RwLock, Semaphore, watch};
use uuid::Uuid;

use crate::{
    config::{HookAction, HookAppCommand, HookConfig, HookContextField, HookEvent},
    hook_store::ActiveHookSnapshot,
    mac_ipc::{DUPLICATE_COMMAND_OWNER_REASON, MacUiCommandBridge, new_ui_command_bridge_slot},
    search_engine::SearchRoster,
    workspace_peer::FolderWorkspace,
    write_tx::sha256_hex,
};

use super::{
    context::*, journal::*, matcher::*, plugin_subscribers::*, runner::*, search::*, state_diff::*,
    watcher::*,
};

#[test]
fn glob_matches_single_double_star_and_question_mark() {
    assert!(glob_matches(
        "projects/**/*.md",
        "projects/spiti/ideas/hooks.md"
    ));
    assert!(glob_matches("projects/**/*.md", "projects/hooks.md"));
    assert!(!glob_matches("projects/**/*.md", "inbox/hooks.md"));
    assert!(!glob_matches(
        "projects/**/*.md",
        "projects/spiti/hooks.txt"
    ));

    assert!(glob_matches("inbox/*.md", "inbox/note.md"));
    assert!(!glob_matches("inbox/*.md", "inbox/sub/note.md"));

    assert!(glob_matches("notes/day-?.md", "notes/day-1.md"));
    assert!(!glob_matches("notes/day-?.md", "notes/day-12.md"));

    assert!(glob_matches("**/*.md", "readme.md"));
    assert!(glob_matches("**/*.md", "a/b/c/readme.md"));
    assert!(glob_matches("**.md", "a/b/readme.md"));
}

fn sample_hook(id: &str, command: Vec<String>) -> HookConfig {
    HookConfig {
        id: id.to_owned(),
        enabled: true,
        group: Some("personal".to_owned()),
        events: vec![HookEvent::NoteUpdated],
        paths: vec!["projects/**/*.md".to_owned()],
        attachment_kinds: Vec::new(),
        frontmatter: BTreeMap::new(),
        where_clause: None,
        view_as: None,
        view_path: None,
        time_zone: None,
        as_member: None,
        ignore_local: true,
        ignore_agent_edits: true,
        debounce_secs: 0,
        timeout_secs: 5,
        action: HookAction::Command(command),
        include_body: false,
        include_diff: false,
    }
}

fn sample_ctx(is_local: bool, agent_session_id: Option<&str>) -> NoteEventContext {
    NoteEventContext {
        event: HookEvent::NoteUpdated,
        group_id: Uuid::nil(),
        group_name: Some("Personal".to_owned()),
        group_slug: Some("personal".to_owned()),
        note_id: None,
        path: "projects/spiti/ideas/hooks.md".to_owned(),
        logical_path: None,
        file_path: PathBuf::from("/tmp/projects/spiti/ideas/hooks.md"),
        note_metadata: Default::default(),
        timestamp_ms: 1_797_360_000_000,
        content_sha256: Some("abc123".to_owned()),
        author_id: Some("person-1".to_owned()),
        author_name: Some("Pablo".to_owned()),
        agent_session_id: agent_session_id.map(str::to_owned),
        is_local_device: is_local,
        edit_origin: EditOrigin::Unknown,
        added_lines: 2,
        removed_lines: 0,
        frontmatter: BTreeMap::from([("workflow".to_owned(), Value::String("@tango-agy".into()))]),
        properties: notes_peer::property_schema::resolve_note_properties(
            "---\nworkflow: '@tango-agy'\n---\nSECRET PRIVATE BODY",
            &HashMap::new(),
            HashMap::new(),
            &Default::default(),
            notes_peer::plugins::PluginRegistry::compiled(),
            &HashMap::new(),
        )
        .values,
        unavailable_property_keys: Vec::new(),
        search_roster: Default::default(),
        related_notes: Vec::new(),
        catalog_mappings_at_deletion: None,
        presence: None,
        attachment_kinds: Vec::new(),
        body: Some("---\nworkflow: '@tango-agy'\n---\nSECRET PRIVATE BODY".to_owned()),
        diff: Some("@@ -1,1 +1,1 @@\n-old\n+SECRET PRIVATE DIFF\n".to_owned()),
        archived_at_event: false,
    }
}

#[test]
fn loop_prevention_blocks_local_and_agent_edits_by_default() {
    let hook = sample_hook("mosaico", vec!["/usr/bin/true".into()]);
    assert!(evaluate_hook(&hook, &sample_ctx(false, None)).matched);
    assert!(!evaluate_hook(&hook, &sample_ctx(true, None)).matched);
    assert!(!evaluate_hook(&hook, &sample_ctx(false, Some("sess-1"))).matched);

    let mut allow_all = hook;
    allow_all.ignore_local = false;
    allow_all.ignore_agent_edits = false;
    assert!(evaluate_hook(&allow_all, &sample_ctx(true, Some("sess-1"))).matched);
}

#[test]
fn attachment_kinds_filters_matching_and_non_matching_notes() {
    let mut hook = sample_hook("voice-hook", vec!["/usr/bin/true".into()]);
    hook.attachment_kinds = vec![notes_peer::workspace_path::AttachmentKind::Audio];

    let mut no_attach = sample_ctx(false, None);
    no_attach.attachment_kinds = Vec::new();
    let res = evaluate_hook(&hook, &no_attach);
    assert!(!res.matched);
    assert_eq!(
        res.reason.as_deref(),
        Some("note has no matching attachment kinds")
    );

    let mut image_only = sample_ctx(false, None);
    image_only.attachment_kinds = vec![notes_peer::workspace_path::AttachmentKind::Image];
    let res = evaluate_hook(&hook, &image_only);
    assert!(!res.matched);
    assert_eq!(
        res.reason.as_deref(),
        Some("note has no matching attachment kinds")
    );

    let mut with_audio = sample_ctx(false, None);
    with_audio.attachment_kinds = vec![
        notes_peer::workspace_path::AttachmentKind::Image,
        notes_peer::workspace_path::AttachmentKind::Audio,
    ];
    assert!(evaluate_hook(&hook, &with_audio).matched);
}

#[test]
fn process_ready_note_computes_attachment_kinds_for_live_and_deleted_notes() -> Result<()> {
    let dir = tempdir()?;
    let root = dir.path().join("notes");
    fs::create_dir_all(&root)?;
    let ws = FolderWorkspace::open(&dir.path().join("workspace.sqlite"), &root)?;
    let peer = ws.peer()?;
    let note_path = WorkspacePath::parse("projects/spiti/voice.md")?;
    peer.save_note(
        note_path.as_str().into(),
        "# Voice\n\n![Clip](voice/memo.m4a)\n".into(),
    )?;
    let (uuid, mut known) = ws.with_checkpoint(|store, _| {
        let uuid = store
            .file_catalog()?
            .winning_claim_at(&note_path)
            .unwrap()
            .document;
        Ok((uuid, HashMap::new()))
    })?;
    let endpoint = iroh::SecretKey::from_bytes(&[1; 32]).public();

    let created = ws
        .with_checkpoint(|store, _| {
            let catalog = HookSearchCatalog::load(store)?;
            process_ready_note(
                &peer,
                store,
                &catalog,
                Uuid::nil(),
                None,
                &root,
                endpoint,
                uuid,
                true,
                false,
                true,
                None,
                &mut known,
            )
        })?
        .expect("created note should emit context");
    assert_eq!(
        created.attachment_kinds,
        vec![notes_peer::workspace_path::AttachmentKind::Audio]
    );

    peer.delete_notes_with_assets(vec![note_path.as_str().into()])?;
    let deleted = ws
        .with_checkpoint(|store, _| {
            let catalog = HookSearchCatalog::load(store)?;
            process_ready_note(
                &peer,
                store,
                &catalog,
                Uuid::nil(),
                None,
                &root,
                endpoint,
                uuid,
                true,
                false,
                true,
                None,
                &mut known,
            )
        })?
        .expect("deleted note should emit context");
    assert_eq!(deleted.event, HookEvent::NoteDeleted);
    assert_eq!(
        deleted.attachment_kinds,
        vec![notes_peer::workspace_path::AttachmentKind::Audio]
    );
    Ok(())
}

#[test]
fn note_deleted_reuses_attachment_kinds_snapshot_for_linked_asset_deleted_with_note() -> Result<()>
{
    let dir = tempdir()?;
    let root = dir.path().join("notes");
    fs::create_dir_all(&root)?;
    let ws = FolderWorkspace::open(&dir.path().join("workspace.sqlite"), &root)?;
    let peer = ws.peer()?;
    let note_path = WorkspacePath::parse("projects/spiti/linked.md")?;
    let asset_path =
        notes_peer::workspace_path::AssetPath::parse("projects/spiti/linked/memo.m4a")?;
    let tmp_audio = dir.path().join("memo.m4a");
    fs::write(&tmp_audio, b"fake m4a bytes")?;
    peer.save_note(
        note_path.as_str().into(),
        "# Linked\n\n[Clip](linked/memo.m4a)\n".into(),
    )?;
    ws.with_checkpoint(|store, folder| {
        notes_peer::workspace_ops::import_asset_from_file(
            store,
            Some(folder),
            &tmp_audio,
            &asset_path,
        )?;
        Ok(())
    })?;
    let (uuid, mut known) = ws.with_checkpoint(|store, _| {
        let uuid = store
            .file_catalog()?
            .winning_claim_at(&note_path)
            .unwrap()
            .document;
        let known = snapshot_known_notes(&peer, store, true)?;
        Ok((uuid, known))
    })?;
    assert_eq!(
        known.get(&uuid).and_then(|s| s.attachment_kinds.as_deref()),
        Some([notes_peer::workspace_path::AttachmentKind::Audio].as_slice())
    );

    peer.delete_notes_with_assets(vec![note_path.as_str().into()])?;
    let endpoint = iroh::SecretKey::from_bytes(&[2; 32]).public();
    let deleted = ws
        .with_checkpoint(|store, _| {
            let catalog = HookSearchCatalog::load(store)?;
            process_ready_note(
                &peer,
                store,
                &catalog,
                Uuid::nil(),
                None,
                &root,
                endpoint,
                uuid,
                true,
                false,
                true,
                None,
                &mut known,
            )
        })?
        .expect("deleted note should emit context");
    assert_eq!(deleted.event, HookEvent::NoteDeleted);
    assert_eq!(
        deleted.attachment_kinds,
        vec![notes_peer::workspace_path::AttachmentKind::Audio]
    );
    Ok(())
}

#[tokio::test]
async fn watcher_fires_attachment_kinds_hook_when_linked_asset_arrives_in_assets_room() -> Result<()>
{
    let dir = tempdir()?;
    let md_dir = dir.path().join("notes");
    fs::create_dir_all(&md_dir)?;
    let ws = Arc::new(FolderWorkspace::open(
        &dir.path().join("workspace.sqlite"),
        &md_dir,
    )?);
    let peer = Arc::new(ws.peer()?);
    let note_path = WorkspacePath::parse("projects/spiti/late.md")?;
    peer.save_note(
        note_path.as_str().into(),
        "# Late\n\n[Clip](late/memo.m4a)\n".into(),
    )?;

    let fires_file = dir.path().join("fires.jsonl");
    let hook_script = dir.path().join("on_hook.sh");
    write_executable(
        &hook_script,
        &format!(
            "#!/bin/sh\ncat >> '{}'\nprintf '\\n' >> '{}'\n",
            fires_file.display(),
            fires_file.display()
        ),
    )?;

    let mut hook = sample_hook("late-audio", vec![hook_script.to_string_lossy().into()]);
    hook.paths.clear();
    hook.frontmatter.clear();
    hook.events = vec![HookEvent::NoteUpdated];
    hook.attachment_kinds = vec![notes_peer::workspace_path::AttachmentKind::Audio];
    hook.ignore_local = false;
    hook.debounce_secs = 0;

    let log_file = dir.path().join("hooks.log.jsonl");
    let error_store = Arc::new(HookErrorStore::new(hook_errors_path_for_log(&log_file)));
    let (stop_tx, stop_rx) = watch::channel(false);
    let (_active_tx, active_rx) = watch::channel(Arc::new(ActiveHookSnapshot {
        revision: String::new(),
        hooks_enabled: true,
        hooks: vec![hook],
        sources: HashMap::new(),
    }));
    let handle = spawn_group_hook_watcher_with_engine(
        Uuid::nil(),
        Arc::new(RwLock::new(Some("Personal".into()))),
        md_dir.clone(),
        ws.clone(),
        peer.clone(),
        active_rx,
        log_file,
        error_store,
        Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
        new_ui_command_bridge_slot(),
        stop_rx,
        None,
    );

    tokio::task::yield_now().await;
    assert!(
        !fires_file.exists(),
        "hook must not fire before linked asset arrives"
    );

    let tmp_audio = dir.path().join("memo.m4a");
    fs::write(&tmp_audio, b"late fake m4a")?;
    let asset_path = notes_peer::workspace_path::AssetPath::parse("projects/spiti/late/memo.m4a")?;
    ws.with_checkpoint(|store, folder| {
        notes_peer::workspace_ops::import_asset_from_file(
            store,
            Some(folder),
            &tmp_audio,
            &asset_path,
        )?;
        Ok(())
    })?;

    let raw = wait_for_test_lines(&fires_file, 1).await?;
    let _ = stop_tx.send(true);
    let _ = handle.await;

    let payload: Value = serde_json::from_str(raw.trim())?;
    assert_eq!(payload["hook_id"], "late-audio");
    assert_eq!(payload["event"], "note.updated");
    assert_eq!(payload["path"], "/projects/spiti/late");
    assert_eq!(payload["added_lines"], 0);
    assert_eq!(payload["removed_lines"], 0);
    assert!(payload.get("diff").is_none());
    Ok(())
}

#[tokio::test]
async fn execute_hook_delivers_json_stdin_env_and_omits_body_from_log() -> Result<()> {
    let dir = tempdir()?;
    let out_file = dir.path().join("captured.json");
    let env_file = dir.path().join("captured.env");
    let log_file = dir.path().join("hooks.log.jsonl");
    let script = dir.path().join("capture.sh");
    fs::write(
        &script,
        format!(
            "#!/bin/sh\ncat > '{}'\nprintf '%s|%s' \"$SPITI_HOOK_ID\" \"$SPITI_FM_WORKFLOW\" > '{}'\n",
            out_file.display(),
            env_file.display(),
        ),
    )?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&script, fs::Permissions::from_mode(0o755))?;
    }

    let hook = sample_hook("mosaico-reply", vec![script.to_string_lossy().into_owned()]);
    let ctx = sample_ctx(false, None);
    let payload = HookPayload::from_context(&hook, &ctx);
    assert!(payload.body.is_none());

    let result = execute_hook(hook, payload, Some(log_file.clone()), None, None).await;
    assert_eq!(result.entry.status, "ok");
    assert_eq!(result.entry.exit_code, Some(0));

    let captured: Value = serde_json::from_str(&fs::read_to_string(&out_file)?)?;
    assert_eq!(captured["hook_id"], "mosaico-reply");
    assert_eq!(captured["path"], "/projects/spiti/ideas/hooks");
    assert_eq!(captured["frontmatter"]["workflow"], "@tango-agy");
    assert!(captured.get("body").is_none());

    assert_eq!(fs::read_to_string(&env_file)?, "mosaico-reply|@tango-agy");

    let log_raw = fs::read_to_string(&log_file)?;
    assert!(!log_raw.contains("SECRET PRIVATE BODY"));
    assert!(!log_raw.contains("SECRET PRIVATE DIFF"));
    let entries = read_hook_log(&log_file, 10)?;
    assert_eq!(entries.len(), 1);
    assert_eq!(entries[0].hook_id, "mosaico-reply");
    assert_eq!(entries[0].status, "ok");
    Ok(())
}

#[tokio::test]
async fn execute_hook_kills_child_on_timeout() -> Result<()> {
    let dir = tempdir()?;
    let log_file = dir.path().join("hooks.log.jsonl");
    let mut hook = sample_hook("slow-hook", vec!["/bin/sleep".into(), "10".into()]);
    hook.timeout_secs = 1;
    let payload = HookPayload::from_context(&hook, &sample_ctx(false, None));

    let started = Instant::now();
    let result = execute_hook(hook, payload, Some(log_file.clone()), None, None).await;
    assert_eq!(result.entry.status, "timeout");
    assert!(started.elapsed() < Duration::from_secs(4));
    let entries = read_hook_log(&log_file, 5)?;
    assert_eq!(entries.len(), 1);
    assert_eq!(entries[0].status, "timeout");
    Ok(())
}

#[tokio::test]
async fn watcher_coalesces_burst_skips_startup_and_fires_once() -> Result<()> {
    let dir = tempdir()?;
    let db_path = dir.path().join("workspace.sqlite");
    let md_dir = dir.path().join("markdown");
    fs::create_dir_all(&md_dir)?;

    let ws = Arc::new(FolderWorkspace::open(&db_path, &md_dir)?);
    let peer = Arc::new(ws.peer()?);
    peer.create_group("Personal".into(), "Daemon".into(), false)?;
    let group_id = Uuid::parse_str(&peer.group_id()?.unwrap())?;

    // Seed an existing note BEFORE starting the watcher (must NOT trigger on startup).
    let seed_uuid = Uuid::new_v4();
    let note_uuid = Uuid::new_v4();
    ws.with_checkpoint(|store, _| {
        let cat_cp = store.load(CATALOG_ROOM)?;
        let cat = Catalog::load(&cat_cp.document)?;
        cat.insert(
            &cat_cp.document,
            seed_uuid,
            &WorkspacePath::parse("projects/spiti/seed.md")?,
        )?;
        cat.insert(
            &cat_cp.document,
            note_uuid,
            &WorkspacePath::parse("projects/spiti/hooks.md")?,
        )?;
        store.save(CATALOG_ROOM, &cat_cp)?;

        let seed_doc = LoroDoc::new();
        seed_doc.set_peer_id(42)?;
        seed_doc
            .get_text("content")
            .insert(0, "---\nworkflow: \"@tango-agy\"\n---\nseed\n")?;
        seed_doc.commit();
        store.save(
            &format!("note/{seed_uuid}"),
            &RoomCheckpoint {
                document: seed_doc,
                confirmed_coverage: None,
            },
        )?;

        let note_doc = LoroDoc::new();
        note_doc.set_peer_id(42)?;
        note_doc
            .get_text("content")
            .insert(0, "---\nworkflow: \"@tango-agy\"\n---\ninitial\n")?;
        note_doc.commit();
        store.save(
            &format!("note/{note_uuid}"),
            &RoomCheckpoint {
                document: note_doc,
                confirmed_coverage: None,
            },
        )?;
        Ok(())
    })?;

    let count_file = dir.path().join("fires.txt");
    let script = dir.path().join("on_hook.sh");
    fs::write(
        &script,
        format!("#!/bin/sh\necho fired >> '{}'\n", count_file.display()),
    )?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&script, fs::Permissions::from_mode(0o755))?;
    }

    let mut hook = sample_hook("burst-hook", vec![script.to_string_lossy().into_owned()]);
    hook.debounce_secs = 1;
    let log_file = dir.path().join("hooks.log.jsonl");
    let (stop_tx, stop_rx) = watch::channel(false);
    let handle = spawn_group_hook_watcher(
        group_id,
        Arc::new(RwLock::new(Some("Personal".into()))),
        md_dir.clone(),
        ws.clone(),
        peer.clone(),
        vec![hook],
        log_file.clone(),
        Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
        stop_rx,
    );

    // Give the watcher a brief moment to complete its startup snapshot.
    tokio::time::sleep(Duration::from_millis(150)).await;
    assert!(!count_file.exists(), "startup snapshot must not fire hooks");

    // Simulate 3 rapid remote edits via `save_from_peer`.
    let remote_peer = iroh::SecretKey::generate().public();
    for step in 1..=3 {
        ws.with_checkpoint(|store, _| {
            let cp = store.load(&format!("note/{note_uuid}"))?;
            cp.document.set_peer_id(999)?;
            let len = cp.document.get_text("content").len_unicode();
            cp.document
                .get_text("content")
                .insert(len, &format!("reply {step}\n"))?;
            cp.document.commit();
            store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
            Ok(())
        })?;
        tokio::time::sleep(Duration::from_millis(100)).await;
    }

    wait_for_test_lines(&log_file, 1).await?;
    let _ = stop_tx.send(true);
    let _ = handle.await;

    let fires = fs::read_to_string(&count_file)?;
    assert_eq!(
        fires.lines().count(),
        1,
        "rapid edits within debounce window must coalesce into 1 hook fire"
    );
    Ok(())
}

#[tokio::test]
async fn execute_hook_handles_large_payload_without_stdin_deadlock() -> Result<()> {
    let dir = tempdir()?;
    let log_file = dir.path().join("hooks.log.jsonl");
    let mut hook = sample_hook("no-stdin-read", vec!["/bin/sleep".into(), "10".into()]);
    hook.timeout_secs = 1;
    hook.include_body = true;

    let mut ctx = sample_ctx(false, None);
    ctx.body = Some("x".repeat(512 * 1024));
    let payload = HookPayload::from_context(&hook, &ctx);

    let started = Instant::now();
    let result = execute_hook(hook, payload, Some(log_file), None, None).await;
    assert_eq!(result.entry.status, "timeout");
    assert!(
        started.elapsed() < Duration::from_secs(4),
        "timeout loop must not block on stdin write"
    );
    Ok(())
}

#[tokio::test]
async fn execute_hook_drains_verbose_stderr_without_sigpipe() -> Result<()> {
    let dir = tempdir()?;
    let script = dir.path().join("verbose_stderr.sh");
    // Write > 64 KiB to stderr (exceeding the 8 KiB capture cap) and exit 0.
    fs::write(
        &script,
        "#!/bin/sh\nawk 'BEGIN { for (i = 0; i < 2000; i++) print \"stderr-line-0123456789012345678901234567890123456789\" }' >&2\nexit 0\n",
    )?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&script, fs::Permissions::from_mode(0o755))?;
    }

    let hook = sample_hook(
        "verbose-stderr",
        vec![script.to_string_lossy().into_owned()],
    );
    let payload = HookPayload::from_context(&hook, &sample_ctx(false, None));
    let result = execute_hook(hook, payload, None, None, None).await;
    assert_eq!(result.entry.status, "ok");
    assert_eq!(result.entry.exit_code, Some(0));
    Ok(())
}

#[tokio::test]
async fn execute_hook_timeout_does_not_hang_on_grandchild_holding_stderr() -> Result<()> {
    let dir = tempdir()?;
    let script = dir.path().join("grandchild.sh");
    fs::write(&script, "#!/bin/sh\nsleep 10 &\nsleep 10\n")?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&script, fs::Permissions::from_mode(0o755))?;
    }

    let mut hook = sample_hook(
        "grandchild-hook",
        vec![script.to_string_lossy().into_owned()],
    );
    hook.timeout_secs = 1;
    let payload = HookPayload::from_context(&hook, &sample_ctx(false, None));

    let started = Instant::now();
    let result = execute_hook(hook, payload, None, None, None).await;
    assert_eq!(result.entry.status, "timeout");
    assert!(
        started.elapsed() < Duration::from_secs(4),
        "timeout must not block waiting on grandchild stderr EOF"
    );
    Ok(())
}

#[tokio::test]
async fn watcher_suppresses_local_forked_peer_edit_when_ignore_local() -> Result<()> {
    let dir = tempdir()?;
    let db_path = dir.path().join("workspace.sqlite");
    let md_dir = dir.path().join("markdown");
    fs::create_dir_all(&md_dir)?;

    let ws = Arc::new(FolderWorkspace::open(&db_path, &md_dir)?);
    let peer = Arc::new(ws.peer()?);
    peer.create_group("Personal".into(), "Daemon".into(), false)?;
    let group_id = Uuid::parse_str(&peer.group_id()?.unwrap())?;

    let note_uuid = Uuid::new_v4();
    ws.with_checkpoint(|store, _| {
        let cat_cp = store.load(CATALOG_ROOM)?;
        let cat = Catalog::load(&cat_cp.document)?;
        cat.insert(
            &cat_cp.document,
            note_uuid,
            &WorkspacePath::parse("projects/spiti/local.md")?,
        )?;
        store.save(CATALOG_ROOM, &cat_cp)?;

        let note_doc = LoroDoc::new();
        note_doc.set_peer_id(42)?;
        note_doc
            .get_text("content")
            .insert(0, "---\nworkflow: \"@tango-agy\"\n---\ninitial\n")?;
        note_doc.commit();
        store.save(
            &format!("note/{note_uuid}"),
            &RoomCheckpoint {
                document: note_doc,
                confirmed_coverage: None,
            },
        )?;
        Ok(())
    })?;

    let count_file = dir.path().join("fires.txt");
    let script = dir.path().join("on_hook.sh");
    fs::write(
        &script,
        format!("#!/bin/sh\necho fired >> '{}'\n", count_file.display()),
    )?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&script, fs::Permissions::from_mode(0o755))?;
    }

    let mut hook = sample_hook(
        "ignore-local-hook",
        vec![script.to_string_lossy().into_owned()],
    );
    hook.ignore_local = true;
    hook.debounce_secs = 0;

    let (stop_tx, stop_rx) = watch::channel(false);
    let handle = spawn_group_hook_watcher(
        group_id,
        Arc::new(RwLock::new(Some("Personal".into()))),
        md_dir.clone(),
        ws.clone(),
        peer.clone(),
        vec![hook],
        dir.path().join("hooks.log.jsonl"),
        Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
        stop_rx,
    );

    tokio::time::sleep(Duration::from_millis(150)).await;

    // Simulate a local reconcile commit with a forked peer ID (!= store.author()) saved via local `store.save`.
    ws.with_checkpoint(|store, _| {
        let cp = store.load(&format!("note/{note_uuid}"))?;
        cp.document.set_peer_id(777_777)?;
        let len = cp.document.get_text("content").len_unicode();
        cp.document
            .get_text("content")
            .insert(len, "local edit from forked peer\n")?;
        cp.document.commit();
        store.save(&format!("note/{note_uuid}"), &cp)?;
        Ok(())
    })?;

    tokio::time::sleep(Duration::from_millis(400)).await;
    let _ = stop_tx.send(true);
    let _ = handle.await;

    assert!(
        !count_file.exists(),
        "local edit with forked peer ID must still be suppressed when ignore_local=true"
    );
    Ok(())
}

#[tokio::test]
async fn watcher_honors_per_hook_debounce_secs() -> Result<()> {
    let dir = tempdir()?;
    let db_path = dir.path().join("workspace.sqlite");
    let md_dir = dir.path().join("markdown");
    fs::create_dir_all(&md_dir)?;

    let ws = Arc::new(FolderWorkspace::open(&db_path, &md_dir)?);
    let peer = Arc::new(ws.peer()?);
    peer.create_group("Personal".into(), "Daemon".into(), false)?;
    let group_id = Uuid::parse_str(&peer.group_id()?.unwrap())?;

    let note_uuid = Uuid::new_v4();
    ws.with_checkpoint(|store, _| {
        let cat_cp = store.load(CATALOG_ROOM)?;
        let cat = Catalog::load(&cat_cp.document)?;
        cat.insert(
            &cat_cp.document,
            note_uuid,
            &WorkspacePath::parse("projects/spiti/debounce.md")?,
        )?;
        store.save(CATALOG_ROOM, &cat_cp)?;

        let note_doc = LoroDoc::new();
        note_doc.set_peer_id(42)?;
        note_doc
            .get_text("content")
            .insert(0, "---\nworkflow: \"@tango-agy\"\n---\ninitial\n")?;
        note_doc.commit();
        store.save(
            &format!("note/{note_uuid}"),
            &RoomCheckpoint {
                document: note_doc,
                confirmed_coverage: None,
            },
        )?;
        Ok(())
    })?;

    let fast_file = dir.path().join("fast.txt");
    let slow_file = dir.path().join("slow.txt");
    let fast_script = dir.path().join("fast.sh");
    let slow_script = dir.path().join("slow.sh");
    fs::write(
        &fast_script,
        format!("#!/bin/sh\necho fast >> '{}'\n", fast_file.display()),
    )?;
    fs::write(
        &slow_script,
        format!("#!/bin/sh\necho slow >> '{}'\n", slow_file.display()),
    )?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&fast_script, fs::Permissions::from_mode(0o755))?;
        fs::set_permissions(&slow_script, fs::Permissions::from_mode(0o755))?;
    }

    let mut fast_hook = sample_hook(
        "fast-hook",
        vec![fast_script.to_string_lossy().into_owned()],
    );
    fast_hook.debounce_secs = 0;

    let mut slow_hook = sample_hook(
        "slow-hook",
        vec![slow_script.to_string_lossy().into_owned()],
    );
    slow_hook.debounce_secs = 2;

    let (stop_tx, stop_rx) = watch::channel(false);
    let handle = spawn_group_hook_watcher(
        group_id,
        Arc::new(RwLock::new(Some("Personal".into()))),
        md_dir.clone(),
        ws.clone(),
        peer.clone(),
        vec![fast_hook, slow_hook],
        dir.path().join("hooks.log.jsonl"),
        Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
        stop_rx,
    );

    tokio::time::sleep(Duration::from_millis(150)).await;

    let remote_peer = iroh::SecretKey::generate().public();
    ws.with_checkpoint(|store, _| {
        let cp = store.load(&format!("note/{note_uuid}"))?;
        cp.document.set_peer_id(999)?;
        let len = cp.document.get_text("content").len_unicode();
        cp.document.get_text("content").insert(len, "edit 1\n")?;
        cp.document.commit();
        store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
        Ok(())
    })?;

    wait_for_test_lines(&fast_file, 1).await?;
    assert!(
        !slow_file.exists(),
        "2s debounce hook must not fire prematurely because of a 0s debounce sibling hook"
    );

    // Wait for slow_hook's 2s debounce to elapse and verify it fires.
    let result = wait_for_test_lines(&slow_file, 1).await?;
    let _ = stop_tx.send(true);
    let _ = handle.await;
    assert_eq!(result.lines().count(), 1);
    Ok(())
}

fn write_executable(path: &Path, content: &str) -> Result<()> {
    fs::write(path, content)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(path, fs::Permissions::from_mode(0o755))?;
    }
    Ok(())
}

async fn wait_for_test_lines(path: &Path, count: usize) -> Result<String> {
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            match fs::read_to_string(path) {
                Ok(text) if text.ends_with('\n') && text.lines().count() >= count => {
                    return Ok(text);
                }
                Ok(_) => {}
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
                Err(error) => return Err(error.into()),
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .with_context(|| format!("waiting for {count} lines in {}", path.display()))?
}

#[tokio::test]
async fn evaluate_search_query_where_match_and_non_match() -> Result<()> {
    let dir = tempdir()?;
    let captured_path = dir.path().join("engine_input.json");
    let mock_engine = dir.path().join("mock-search-engine.sh");
    write_executable(
        &mock_engine,
        &format!(
            "#!/bin/sh\ncat > '{}'\nprintf '{{\"matchingNotePaths\":[\"PROJECTS/SPITI/IDEAS/HOOKS/README.MD\"]}}'\n",
            captured_path.display()
        ),
    )?;

    let mut hook = sample_hook("where-hook", vec!["/usr/bin/true".into()]);
    hook.where_clause = Some(serde_json::json!({
        "all": [
            ["path", "under", "projects/spiti"],
            ["property:mosaico", "exists"]
        ]
    }));
    hook.view_as = Some("todos".into());
    hook.time_zone = Some("Europe/Athens".into());
    hook.as_member = Some("11111111-2222-3333-4444-555555555555".into());

    let mut ctx = sample_ctx(false, None);
    ctx.path = "projects/spiti/ideas/hooks/README.md".into();
    ctx.logical_path = Some("/projects/spiti/ideas/hooks/README".into());
    let scope = || HookSearchScope {
        catalog_mappings: {
            let paths = [
                WorkspacePath::parse(&ctx.path).unwrap(),
                WorkspacePath::parse("projects/spiti/ideas/hooks.md").unwrap(),
            ];
            let resolver = notes_peer::logical_path::PathResolver::new(&paths);
            paths
                .iter()
                .map(|path| notes_peer::LogicalPathMapping::from_path(&resolver, path))
                .collect()
        },
        view_path: None,
        view_definitions: Vec::new(),
        target_archived: false,
    };
    let matched = evaluate_search_query_with_engine(
        &mock_engine,
        &hook,
        &ctx,
        &SearchRoster::default(),
        scope(),
    )
    .await?;
    assert!(matched, "case-insensitive matchingNotePaths must match");

    let sent: Value = serde_json::from_str(&fs::read_to_string(&captured_path)?)?;
    assert_eq!(sent["group_id"], ctx.group_id.to_string());
    assert_eq!(sent["memberId"], "11111111-2222-3333-4444-555555555555");
    assert_eq!(sent["view"]["viewAs"], "todos");
    assert_eq!(sent["view"]["where"]["all"][0][0], "path");
    assert!(sent["viewPath"].is_null());
    assert!(sent["extraText"].is_null());
    assert_eq!(sent["timeZone"], "Europe/Athens");
    assert_eq!(sent["notes"].as_array().unwrap().len(), 1);
    assert_eq!(sent["notes"][0]["path"], ctx.path);
    assert_eq!(
        sent["catalogMappings"][1]["storagePath"],
        "projects/spiti/ideas/hooks.md"
    );

    // Non-match case.
    let mock_no_match = dir.path().join("mock-no-match.sh");
    write_executable(
        &mock_no_match,
        "#!/bin/sh\ncat >/dev/null\nprintf '{\"matchingNotePaths\":[]}'\n",
    )?;
    let not_matched = evaluate_search_query_with_engine(
        &mock_no_match,
        &hook,
        &ctx,
        &SearchRoster::default(),
        scope(),
    )
    .await?;
    assert!(!not_matched);
    Ok(())
}

#[tokio::test]
async fn evaluate_search_query_keeps_view_definition_out_of_notes() -> Result<()> {
    let dir = tempdir()?;
    let captured_path = dir.path().join("view_input.json");
    let mock_engine = dir.path().join("mock-view-engine.sh");
    write_executable(
        &mock_engine,
        &format!(
            "#!/bin/sh\ncat > '{}'\nprintf '{{\"matchingNotePaths\":[\"projects/spiti/ideas/hooks.md\"]}}'\n",
            captured_path.display()
        ),
    )?;

    let mut hook = sample_hook("view-path-hook", vec!["/usr/bin/true".into()]);
    hook.view_path = Some(" /views/work-board ".into());

    let view_note = ViewDefinition {
        path: "views/work-board.md".into(),
        requested_path: "/views/work-board".into(),
        directory: "/views".into(),
        text: "```spiti-view\n{}\n```\n".into(),
    };
    let ctx = sample_ctx(false, None);
    let scope = HookSearchScope {
        catalog_mappings: vec![],
        view_path: Some(view_note.path.clone()),
        view_definitions: vec![view_note],
        target_archived: false,
    };
    let matched = evaluate_search_query_with_engine(
        &mock_engine,
        &hook,
        &ctx,
        &SearchRoster::default(),
        scope,
    )
    .await?;
    assert!(matched);

    let sent: Value = serde_json::from_str(&fs::read_to_string(&captured_path)?)?;
    assert!(sent["view"].is_null());
    assert_eq!(sent["viewPath"], "views/work-board.md");
    let notes = sent["notes"].as_array().unwrap();
    assert_eq!(notes.len(), 1);
    assert_eq!(notes[0]["path"], "projects/spiti/ideas/hooks.md");
    assert_eq!(sent["viewDefinitions"][0]["path"], "views/work-board.md");
    Ok(())
}

#[test]
fn load_view_notes_normalizes_missing_md_and_loads_extends_base() -> Result<()> {
    let dir = tempdir()?;
    let db_path = dir.path().join("workspace.sqlite");
    let mut store = CheckpointStore::open(&db_path)?;

    let base_uuid = Uuid::new_v4();
    let child_uuid = Uuid::new_v4();
    let cat_doc = LoroDoc::new();
    let cat = Catalog::load(&cat_doc)?;
    cat.insert(&cat_doc, base_uuid, &WorkspacePath::parse("views/base.md")?)?;
    cat.insert(
        &cat_doc,
        child_uuid,
        &WorkspacePath::parse("views/child.md")?,
    )?;
    cat_doc.commit();
    store.save(
        CATALOG_ROOM,
        &RoomCheckpoint {
            document: cat_doc,
            confirmed_coverage: None,
        },
    )?;

    let base_doc = LoroDoc::new();
    base_doc
        .get_text("content")
        .insert(0, "---\ntype: view\n---\n```spiti-view\n{}\n```\n")?;
    base_doc.commit();
    store.save(
        &format!("note/{base_uuid}"),
        &RoomCheckpoint {
            document: base_doc,
            confirmed_coverage: None,
        },
    )?;

    let child_doc = LoroDoc::new();
    child_doc.get_text("content").insert(
            0,
            "---\ntype: view\n---\n\n# Child\n\n```spiti-view\n{\"extends\": \"/views/base\", \"viewAs\": \"notes\"}\n```\n",
        )?;
    child_doc.commit();
    store.save(
        &format!("note/{child_uuid}"),
        &RoomCheckpoint {
            document: child_doc,
            confirmed_coverage: None,
        },
    )?;

    let index_version = notes_peer::search_index::SEARCH_INDEX_VERSION_KEY;
    assert_eq!(store.setting(index_version)?, None);
    let mut cache = None;
    let scope = HookSearchCatalog::cached(&mut cache, &mut store)?.scope(
        &mut store,
        Some(" /views/child/ "),
        "projects/spiti/a.md",
        None,
    )?;
    assert_eq!(scope.view_path.as_deref(), Some("views/child.md"));
    assert_eq!(scope.catalog_mappings.len(), 2);
    assert_eq!(scope.view_definitions.len(), 2);
    assert_eq!(scope.view_definitions[0].path, "views/child.md");
    assert_eq!(scope.view_definitions[1].path, "views/base.md");

    let self_scope = HookSearchCatalog::load(&mut store)?.scope(
        &mut store,
        Some("views/child.MD"),
        "views/child.md",
        None,
    )?;
    assert_eq!(self_scope.view_path.as_deref(), Some("views/child.md"));
    assert_eq!(self_scope.view_definitions.len(), 2);
    assert_eq!(self_scope.view_definitions[0].path, "views/child.md");
    let repeated = HookSearchCatalog::cached(&mut cache, &mut store)?.scope(
        &mut store,
        Some("/views/child"),
        "projects/spiti/a.md",
        None,
    )?;
    assert_eq!(scope.catalog_mappings, repeated.catalog_mappings);

    let replacement = Uuid::new_v4();
    let checkpoint = store.load(CATALOG_ROOM)?;
    let catalog = Catalog::load(&checkpoint.document)?;
    catalog.delete(&checkpoint.document, child_uuid)?;
    catalog.insert(
        &checkpoint.document,
        replacement,
        &WorkspacePath::parse("views/child.md")?,
    )?;
    store.save(CATALOG_ROOM, &checkpoint)?;
    let document = LoroDoc::new();
    let replacement_body = "---\ntype: view\n---\n# Replacement\n\n```spiti-view\n{}\n```\n";
    document.get_text("content").insert(0, replacement_body)?;
    document.commit();
    store.save(
        &format!("note/{replacement}"),
        &RoomCheckpoint {
            document,
            confirmed_coverage: None,
        },
    )?;
    let refreshed = HookSearchCatalog::cached(&mut cache, &mut store)?.scope(
        &mut store,
        Some("/views/child"),
        "projects/spiti/a.md",
        None,
    )?;
    assert_eq!(refreshed.view_definitions.len(), 1);
    assert_eq!(refreshed.view_definitions[0].text, replacement_body);
    assert!(store.setting(index_version)?.is_some());
    Ok(())
}

#[tokio::test]
async fn watcher_where_query_fires_skips_and_logs_search_error_without_body() -> Result<()> {
    let dir = tempdir()?;
    let db_path = dir.path().join("workspace.sqlite");
    let md_dir = dir.path().join("markdown");
    fs::create_dir_all(&md_dir)?;

    let ws = Arc::new(FolderWorkspace::open(&db_path, &md_dir)?);
    let peer = Arc::new(ws.peer()?);
    peer.create_group("Personal".into(), "Daemon".into(), false)?;
    let group_id = Uuid::parse_str(&peer.group_id()?.unwrap())?;

    let note_uuid = Uuid::new_v4();
    ws.with_checkpoint(|store, _| {
        let cat_cp = store.load(CATALOG_ROOM)?;
        let cat = Catalog::load(&cat_cp.document)?;
        cat.insert(
            &cat_cp.document,
            note_uuid,
            &WorkspacePath::parse("projects/spiti/query.md")?,
        )?;
        store.save(CATALOG_ROOM, &cat_cp)?;

        let note_doc = LoroDoc::new();
        note_doc.set_peer_id(42)?;
        note_doc
            .get_text("content")
            .insert(0, "---\nworkflow: \"@tango-agy\"\n---\ninitial\n")?;
        note_doc.commit();
        store.save(
            &format!("note/{note_uuid}"),
            &RoomCheckpoint {
                document: note_doc,
                confirmed_coverage: None,
            },
        )?;
        Ok(())
    })?;

    let mock_engine = dir.path().join("mock-engine.sh");
    let nonmatch_file = dir.path().join("nonmatch.txt");
    write_executable(
        &mock_engine,
        &format!(
            r#"#!/bin/sh
input="$(cat)"
case "$input" in
    *FORCE_FAIL*) echo 'engine boom' >&2; exit 1 ;;
    *NOTE_TRIGGER_TOKEN*) printf '%s' '{{"matchingNotePaths":["projects/spiti/query.md"]}}' ;;
    *) printf '%s' '{{"matchingNotePaths":[]}}'; echo evaluated >> '{}' ;;
esac
"#,
            nonmatch_file.display()
        ),
    )?;

    let fires_file = dir.path().join("fires.txt");
    let hook_script = dir.path().join("on_hook.sh");
    write_executable(
        &hook_script,
        &format!("#!/bin/sh\necho fired >> '{}'\n", fires_file.display()),
    )?;

    let mut hook = sample_hook("where-watcher", vec![hook_script.to_string_lossy().into()]);
    hook.paths.clear();
    hook.frontmatter.clear();
    hook.debounce_secs = 0;
    hook.where_clause = Some(serde_json::json!(["property:mosaico", "exists"]));

    let log_file = dir.path().join("hooks.log.jsonl");
    let error_store = Arc::new(HookErrorStore::new(hook_errors_path_for_log(&log_file)));
    let (stop_tx, stop_rx) = watch::channel(false);
    let (_active_tx, active_rx) = watch::channel(Arc::new(ActiveHookSnapshot {
        revision: String::new(),
        hooks_enabled: true,
        hooks: vec![hook],
        sources: HashMap::new(),
    }));
    let handle = spawn_group_hook_watcher_with_engine(
        group_id,
        Arc::new(RwLock::new(Some("Personal".into()))),
        md_dir.clone(),
        ws.clone(),
        peer.clone(),
        active_rx,
        log_file.clone(),
        error_store,
        Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
        new_ui_command_bridge_slot(),
        stop_rx,
        Some(mock_engine),
    );

    // The watcher establishes its change cursor before its first await.
    tokio::task::yield_now().await;
    let remote_peer = iroh::SecretKey::generate().public();

    // 1. Non-matching edit: must NOT fire.
    ws.with_checkpoint(|store, _| {
        let cp = store.load(&format!("note/{note_uuid}"))?;
        cp.document.set_peer_id(999)?;
        let len = cp.document.get_text("content").len_unicode();
        cp.document
            .get_text("content")
            .insert(len, "boring edit\n")?;
        cp.document.commit();
        store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
        Ok(())
    })?;
    wait_for_test_lines(&nonmatch_file, 1).await?;
    assert!(!fires_file.exists(), "non-matching where must not fire");

    // 2. Failing engine: must log `search_error` without note body and must NOT fire.
    ws.with_checkpoint(|store, _| {
        let cp = store.load(&format!("note/{note_uuid}"))?;
        cp.document.set_peer_id(999)?;
        let len = cp.document.get_text("content").len_unicode();
        cp.document
            .get_text("content")
            .insert(len, "FORCE_FAIL SECRET_BODY_TEXT\n")?;
        cp.document.commit();
        store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
        Ok(())
    })?;
    let log_raw = wait_for_test_lines(&log_file, 1).await?;
    assert!(!fires_file.exists(), "engine error must not fire hook");
    assert!(!log_raw.contains("SECRET_BODY_TEXT"));
    let entries = read_hook_log(&log_file, 10)?;
    assert_eq!(entries.len(), 1);
    assert_eq!(entries[0].status, "search_error");

    // 3. Matching edit (remove FORCE_FAIL, add NOTE_TRIGGER_TOKEN): must fire once.
    ws.with_checkpoint(|store, _| {
        let cp = store.load(&format!("note/{note_uuid}"))?;
        cp.document.set_peer_id(999)?;
        let text = cp.document.get_text("content");
        let len = text.len_unicode();
        text.delete(0, len)?;
        text.insert(
            0,
            "---\nworkflow: \"@tango-agy\"\n---\nNOTE_TRIGGER_TOKEN\n",
        )?;
        cp.document.commit();
        store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
        Ok(())
    })?;
    wait_for_test_lines(&log_file, 2).await?;

    let _ = stop_tx.send(true);
    let _ = handle.await;

    let entries = read_hook_log(&log_file, 10)?;
    assert_eq!(entries.len(), 2);
    assert_eq!(entries[1].status, "ok");
    let fires = fs::read_to_string(&fires_file)?;
    assert_eq!(fires.lines().count(), 1, "matching where must fire once");
    Ok(())
}

#[test]
fn unified_line_diff_handles_edits_additions_removals_unchanged_and_large_fallback() {
    // Unchanged -> None
    assert_eq!(unified_line_diff("a\nb\n", "a\nb\n"), None);

    // Addition at end with 2 lines of context
    let added = unified_line_diff("l1\nl2\nl3\nl4\n", "l1\nl2\nl3\nl4\nl5\n").unwrap();
    assert!(added.contains("@@ -3,2 +3,3 @@"));
    assert!(added.contains(" l3\n l4\n+l5\n"));

    // Removal
    let removed = unified_line_diff("a\nb\nc\n", "a\nc\n").unwrap();
    assert!(removed.contains("@@ -1,3 +1,2 @@"));
    assert!(removed.contains(" a\n-b\n c\n"));

    // Edit in the middle
    let edited = unified_line_diff("1\n2\n3\nold\n5\n6\n7\n", "1\n2\n3\nnew\n5\n6\n7\n").unwrap();
    assert!(edited.contains("@@ -2,5 +2,5 @@"));
    assert!(edited.contains(" 2\n 3\n-old\n+new\n 5\n 6\n"));

    // Pathological large middle region (> 250_000 cells) falls back cleanly without OOM.
    let big_before: String = (0..600).map(|i| format!("before-{i}\n")).collect();
    let big_after: String = (0..600).map(|i| format!("after-{i}\n")).collect();
    let big_diff = unified_line_diff(&big_before, &big_after).unwrap();
    assert!(big_diff.contains("@@ -1,600 +1,600 @@"));
    assert!(big_diff.contains("-before-0\n"));
    assert!(big_diff.contains("+after-599\n"));
}

#[test]
fn hook_payload_respects_include_diff_flag() {
    let mut hook = sample_hook("diff-flag", vec!["/usr/bin/true".into()]);
    let ctx = sample_ctx(false, None);

    hook.include_diff = false;
    let payload_off = HookPayload::from_context(&hook, &ctx);
    assert!(payload_off.diff.is_none());
    let json_off = serde_json::to_value(&payload_off).unwrap();
    assert!(json_off.get("diff").is_none());

    hook.include_diff = true;
    let payload_on = HookPayload::from_context(&hook, &ctx);
    assert_eq!(payload_on.diff, ctx.diff);
    let json_on = serde_json::to_value(&payload_on).unwrap();
    assert_eq!(
        json_on["diff"].as_str(),
        Some("@@ -1,1 +1,1 @@\n-old\n+SECRET PRIVATE DIFF\n")
    );
}

#[tokio::test]
async fn watcher_include_diff_delivers_changed_lines_and_keeps_log_private() -> Result<()> {
    let dir = tempdir()?;
    let db_path = dir.path().join("workspace.sqlite");
    let md_dir = dir.path().join("markdown");
    fs::create_dir_all(&md_dir)?;

    let ws = Arc::new(FolderWorkspace::open(&db_path, &md_dir)?);
    let peer = Arc::new(ws.peer()?);
    peer.create_group("Personal".into(), "Daemon".into(), false)?;
    let group_id = Uuid::parse_str(&peer.group_id()?.unwrap())?;

    let note_uuid = Uuid::new_v4();
    ws.with_checkpoint(|store, _| {
        let cat_cp = store.load(CATALOG_ROOM)?;
        let cat = Catalog::load(&cat_cp.document)?;
        cat.insert(
            &cat_cp.document,
            note_uuid,
            &WorkspacePath::parse("projects/spiti/diff-test.md")?,
        )?;
        store.save(CATALOG_ROOM, &cat_cp)?;

        let note_doc = LoroDoc::new();
        note_doc.set_peer_id(42)?;
        note_doc.get_text("content").insert(
            0,
            "---\nworkflow: \"@tango-agy\"\n---\n# Plan\n\nline one\nold line\n",
        )?;
        note_doc.commit();
        store.save(
            &format!("note/{note_uuid}"),
            &RoomCheckpoint {
                document: note_doc,
                confirmed_coverage: None,
            },
        )?;
        Ok(())
    })?;

    let captured_json = dir.path().join("captured_diff.json");
    let hook_script = dir.path().join("capture_diff.sh");
    write_executable(
        &hook_script,
        &format!("#!/bin/sh\ncat > '{}'\n", captured_json.display()),
    )?;

    let mut hook = sample_hook("diff-watcher", vec![hook_script.to_string_lossy().into()]);
    hook.debounce_secs = 0;
    hook.include_diff = true;
    hook.include_body = false;

    let log_file = dir.path().join("hooks.log.jsonl");
    let (stop_tx, stop_rx) = watch::channel(false);
    let handle = spawn_group_hook_watcher(
        group_id,
        Arc::new(RwLock::new(Some("Personal".into()))),
        md_dir.clone(),
        ws.clone(),
        peer.clone(),
        vec![hook],
        log_file.clone(),
        Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
        stop_rx,
    );

    tokio::time::sleep(Duration::from_millis(150)).await;

    let remote_peer = iroh::SecretKey::generate().public();
    ws.with_checkpoint(|store, _| {
        let cp = store.load(&format!("note/{note_uuid}"))?;
        cp.document.set_peer_id(999)?;
        let text = cp.document.get_text("content");
        let len = text.len_unicode();
        text.delete(0, len)?;
        text.insert(
            0,
            "---\nworkflow: \"@tango-agy\"\n---\n# Plan\n\nline one\nPABLO_REPLY_SECRET\n",
        )?;
        cp.document.commit();
        store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
        Ok(())
    })?;

    let log_raw = wait_for_test_lines(&log_file, 1).await?;
    let _ = stop_tx.send(true);
    let _ = handle.await;

    let payload: Value = serde_json::from_str(&fs::read_to_string(&captured_json)?)?;
    assert!(payload.get("body").is_none());
    let diff = payload["diff"].as_str().expect("diff should be present");
    assert!(diff.contains("-old line\n"));
    assert!(diff.contains("+PABLO_REPLY_SECRET\n"));

    assert!(!log_raw.contains("PABLO_REPLY_SECRET"));
    Ok(())
}

#[tokio::test]
async fn watcher_note_saved_fires_immediately_with_cumulative_diff_and_skips_startup() -> Result<()>
{
    let dir = tempdir()?;
    let db_path = dir.path().join("workspace.sqlite");
    let md_dir = dir.path().join("markdown");
    fs::create_dir_all(&md_dir)?;

    let ws = Arc::new(FolderWorkspace::open(&db_path, &md_dir)?);
    let peer = Arc::new(ws.peer()?);
    peer.create_group("Personal".into(), "Daemon".into(), false)?;
    let group_id = Uuid::parse_str(&peer.group_id()?.unwrap())?;

    // Pre-existing note with a historical last_saved_ms so startup must NOT replay it.
    let note_uuid = Uuid::new_v4();
    ws.with_checkpoint(|store, _| {
        let cat_cp = store.load(CATALOG_ROOM)?;
        let cat = Catalog::load(&cat_cp.document)?;
        cat.insert(
            &cat_cp.document,
            note_uuid,
            &WorkspacePath::parse("projects/spiti/saved-test.md")?,
        )?;
        store.save(CATALOG_ROOM, &cat_cp)?;

        let note_doc = LoroDoc::new();
        note_doc.set_peer_id(42)?;
        note_doc.get_text("content").insert(
            0,
            "---\nworkflow: \"@tango-agy\"\n---\n# Draft\n\nbase line\n",
        )?;
        note_doc
            .get_map("note")
            .insert("last_saved_ms", 1_700_000_000_000i64)?;
        note_doc.commit();
        store.save(
            &format!("note/{note_uuid}"),
            &RoomCheckpoint {
                document: note_doc,
                confirmed_coverage: None,
            },
        )?;
        Ok(())
    })?;

    let payloads_file = dir.path().join("saved_payloads.jsonl");
    let hook_script = dir.path().join("capture_saved.sh");
    write_executable(
        &hook_script,
        &format!(
            "#!/bin/sh\ntr -d '\\n' >> '{p}'\nprintf '\\n' >> '{p}'\n",
            p = payloads_file.display()
        ),
    )?;

    // Hook listens to both note.updated and note.saved with 180s debounce.
    let mut hook = sample_hook("saved-watcher", vec![hook_script.to_string_lossy().into()]);
    hook.events = vec![HookEvent::NoteUpdated, HookEvent::NoteSaved];
    hook.debounce_secs = 180;
    hook.include_diff = true;
    hook.include_body = false;

    let log_file = dir.path().join("hooks.log.jsonl");
    let (stop_tx, stop_rx) = watch::channel(false);
    let handle = spawn_group_hook_watcher(
        group_id,
        Arc::new(RwLock::new(Some("Personal".into()))),
        md_dir.clone(),
        ws.clone(),
        peer.clone(),
        vec![hook],
        log_file.clone(),
        Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
        stop_rx,
    );

    // Startup must not fire for historical last_saved_ms.
    tokio::time::sleep(Duration::from_millis(200)).await;
    assert!(
        !payloads_file.exists(),
        "startup must not replay historical last_saved_ms"
    );

    let remote_peer = iroh::SecretKey::generate().public();

    // Two separate remote edits without explicit save -> debounced for 180s, must not fire yet.
    ws.with_checkpoint(|store, _| {
        let cp = store.load(&format!("note/{note_uuid}"))?;
        cp.document.set_peer_id(999)?;
        let text = cp.document.get_text("content");
        let len = text.len_unicode();
        text.insert(len, "first edit line\n")?;
        cp.document.commit();
        store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
        Ok(())
    })?;
    ws.with_checkpoint(|store, _| {
        let cp = store.load(&format!("note/{note_uuid}"))?;
        cp.document.set_peer_id(999)?;
        let text = cp.document.get_text("content");
        let len = text.len_unicode();
        text.insert(len, "second edit line\n")?;
        cp.document.commit();
        store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
        Ok(())
    })?;

    tokio::time::sleep(Duration::from_millis(200)).await;
    assert!(
        !payloads_file.exists(),
        "edits without explicit save must stay debounced for 180s"
    );

    // Explicit save commit advances last_saved_ms -> must fire note.saved immediately once with cumulative diff.
    ws.with_checkpoint(|store, _| {
        let cp = store.load(&format!("note/{note_uuid}"))?;
        cp.document.set_peer_id(999)?;
        cp.document
            .get_map("note")
            .insert("last_saved_ms", 1_700_000_001_000i64)?;
        cp.document
            .set_next_commit_message(notes_peer::USER_SAVE_COMMIT_MESSAGE);
        cp.document.commit();
        store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
        Ok(())
    })?;

    let raw = wait_for_test_lines(&payloads_file, 1).await?;
    let lines: Vec<&str> = raw.lines().filter(|l| !l.trim().is_empty()).collect();
    assert_eq!(
        lines.len(),
        1,
        "explicit save must fire note.saved once without duplicate note.updated"
    );
    let payload: Value = serde_json::from_str(lines[0])?;
    assert_eq!(payload["event"].as_str(), Some("note.saved"));
    let diff = payload["diff"].as_str().expect("cumulative diff expected");
    assert!(diff.contains("+first edit line\n"));
    assert!(diff.contains("+second edit line\n"));

    // Explicit Cmd+S with unchanged content still fires note.saved when last_saved_ms advances.
    ws.with_checkpoint(|store, _| {
        let cp = store.load(&format!("note/{note_uuid}"))?;
        cp.document.set_peer_id(999)?;
        cp.document
            .get_map("note")
            .insert("last_saved_ms", 1_700_000_002_000i64)?;
        cp.document
            .set_next_commit_message(notes_peer::USER_SAVE_COMMIT_MESSAGE);
        cp.document.commit();
        store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
        Ok(())
    })?;

    let raw_after = wait_for_test_lines(&payloads_file, 2).await?;
    let _ = stop_tx.send(true);
    let _ = handle.await;
    let lines_after: Vec<&str> = raw_after.lines().filter(|l| !l.trim().is_empty()).collect();
    assert_eq!(
        lines_after.len(),
        2,
        "explicit save with unchanged text must still fire note.saved"
    );
    let second_payload: Value = serde_json::from_str(lines_after[1])?;
    assert_eq!(second_payload["event"].as_str(), Some("note.saved"));
    assert!(second_payload.get("diff").is_none());
    Ok(())
}

#[test]
fn ready_hook_uses_the_winning_claim_and_preserves_a_real_deletion() -> Result<()> {
    let dir = tempdir()?;
    let mut store = CheckpointStore::open(&dir.path().join("workspace.sqlite"))?;
    let checkpoint = store.load(CATALOG_ROOM)?;
    let catalog = Catalog::load(&checkpoint.document)?;
    let winner = Uuid::from_u128(1);
    let loser = Uuid::from_u128(2);
    let winning_path = WorkspacePath::parse("views/shared.md")?;
    catalog.insert(
        &checkpoint.document,
        loser,
        &WorkspacePath::parse("views/SHARED.md")?,
    )?;
    store.save(CATALOG_ROOM, &checkpoint)?;
    let winning_body = "---\ntype: view\n---\n# Winner\n\n```spiti-view\n{}\n```\n";
    for (claim, body) in [(winner, winning_body), (loser, "# Losing body")] {
        let document = LoroDoc::new();
        document.get_text("content").insert(0, body)?;
        document.commit();
        store.save(
            &format!("note/{claim}"),
            &RoomCheckpoint {
                document,
                confirmed_coverage: None,
            },
        )?;
    }
    let peer = LocalNotes::open(
        dir.path()
            .join("workspace.sqlite")
            .to_string_lossy()
            .into_owned(),
    )?;
    let mut known = snapshot_known_notes(&peer, &mut store, false)?;
    assert!(known.contains_key(&loser));
    catalog.insert(&checkpoint.document, winner, &winning_path)?;
    store.save(CATALOG_ROOM, &checkpoint)?;
    let known_snapshot = snapshot_known_notes(&peer, &mut store, false)?;
    assert_eq!(known_snapshot.len(), 1);
    assert!(known_snapshot.contains_key(&winner));

    let endpoint = iroh::SecretKey::from_bytes(&[1; 32]).public();
    let mut cache = None;
    let mut process = |store: &mut CheckpointStore, note_uuid| -> Result<_> {
        let catalog = HookSearchCatalog::cached(&mut cache, store)?;
        let Some(ctx) = process_ready_note(
            &peer,
            store,
            catalog,
            Uuid::nil(),
            None,
            dir.path(),
            endpoint,
            note_uuid,
            true,
            false,
            false,
            None,
            &mut known,
        )?
        else {
            return Ok(None);
        };
        let scope = catalog.scope(store, Some("/views/shared"), &ctx.path, None)?;
        Ok(Some((ctx, scope)))
    };
    assert!(process(&mut store, loser)?.is_none());
    let (ctx, scope) = process(&mut store, winner)?.expect("winner should dispatch");
    assert_eq!(ctx.event, HookEvent::NoteCreated);
    assert_eq!(ctx.path, winning_path.as_str());
    assert_eq!(ctx.effective_logical_path(), "/views/shared");
    assert_eq!(ctx.body.as_deref(), Some(winning_body));
    assert_eq!(scope.view_path.as_deref(), Some(winning_path.as_str()));
    assert_eq!(scope.view_definitions.len(), 1);
    assert_eq!(
        scope.catalog_mappings[0].storage_path,
        winning_path.as_str()
    );

    let catalog = Catalog::load(&checkpoint.document)?;
    catalog.delete(&checkpoint.document, loser)?;
    store.save(CATALOG_ROOM, &checkpoint)?;
    assert!(process(&mut store, loser)?.is_none());
    // The configured View must remain resolvable for the deletion path. Here we
    // exercise the event itself because the deleted note was also the View.
    catalog.delete(&checkpoint.document, winner)?;
    store.save(CATALOG_ROOM, &checkpoint)?;
    let catalog = HookSearchCatalog::cached(&mut cache, &mut store)?;
    let deleted = process_ready_note(
        &peer,
        &store,
        catalog,
        Uuid::nil(),
        None,
        dir.path(),
        endpoint,
        winner,
        true,
        false,
        false,
        None,
        &mut known,
    )?
    .expect("genuine deletion should dispatch");
    assert_eq!(deleted.event, HookEvent::NoteDeleted);
    assert_eq!(deleted.effective_logical_path(), "/views/shared");
    assert_eq!(deleted.body.as_deref(), Some(winning_body));
    Ok(())
}

#[test]
fn deleted_descendant_rechecks_surviving_archive_ancestors() -> Result<()> {
    let dir = tempdir()?;
    let root = dir.path().join("notes");
    fs::create_dir_all(&root)?;
    let workspace = FolderWorkspace::open(&dir.path().join("workspace.sqlite"), &root)?;
    let peer = workspace.peer()?;
    let child = WorkspacePath::parse("project/child.md")?;
    peer.save_note("project/README.md".into(), "# Project".into())?;
    peer.save_note(child.as_str().into(), "# Child".into())?;
    let (uuid, mut known) = workspace.with_checkpoint(|store, _| {
        let uuid = store
            .file_catalog()?
            .winning_claim_at(&child)
            .unwrap()
            .document;
        Ok((uuid, snapshot_known_notes(&peer, store, false)?))
    })?;
    assert!(!known[&uuid].archived);

    peer.save_note(
        "project/README.md".into(),
        "---\narchived: true\n---\n# Project".into(),
    )?;
    peer.delete_notes_with_assets(vec![child.as_str().into()])?;
    workspace.with_checkpoint(|store, _| {
        let catalog = HookSearchCatalog::load(store)?;
        let ctx = process_ready_note(
            &peer,
            store,
            &catalog,
            Uuid::nil(),
            None,
            &root,
            iroh::SecretKey::from_bytes(&[1; 32]).public(),
            uuid,
            false,
            false,
            false,
            None,
            &mut known,
        )?
        .expect("deletion should retain the previous observation");
        assert!(ctx.archived_at_event);
        Ok(())
    })
}

#[test]
fn process_ready_note_does_not_swallow_human_edit_followed_by_agent_edit_in_same_window()
-> Result<()> {
    let dir = tempdir()?;
    let store_path = dir.path().join("notes.sqlite");
    let md_dir = dir.path().join("md");
    fs::create_dir_all(&md_dir)?;
    let ws = FolderWorkspace::open(&store_path, &md_dir)?;
    let peer = ws.peer()?;
    peer.create_group("Personal".into(), "Daemon".into(), false)?;
    let group_id = Uuid::parse_str(&peer.group_id()?.unwrap())?;
    let local_endpoint = iroh::SecretKey::from_bytes(&[1u8; 32]).public();
    let remote_peer = iroh::SecretKey::from_bytes(&[2u8; 32]).public();

    let note_uuid = Uuid::new_v4();
    let initial = "---\nmosaico: \"true\"\nmosaico-agent: amber-agy\n---\n\n# Work\n";
    ws.with_checkpoint(|store, _| {
        let cat_cp = store.load(CATALOG_ROOM)?;
        let cat = Catalog::load(&cat_cp.document)?;
        cat.insert(
            &cat_cp.document,
            note_uuid,
            &WorkspacePath::parse("projects/spiti/work/test.md")?,
        )?;
        store.save(CATALOG_ROOM, &cat_cp)?;

        let doc = LoroDoc::new();
        doc.set_peer_id(10)?;
        doc.get_text("content").insert(0, initial)?;
        doc.commit();
        store.save_from_peer(
            &format!("note/{note_uuid}"),
            &RoomCheckpoint {
                document: doc,
                confirmed_coverage: None,
            },
            remote_peer,
            false,
        )?;
        Ok(())
    })?;

    let mut known = ws.with_checkpoint(|store, _| snapshot_known_notes(&peer, store, false))?;
    let process = |known: &mut HashMap<Uuid, KnownNoteState>| {
        ws.with_checkpoint(|store, _| {
            let catalog = HookSearchCatalog::load(store)?;
            process_ready_note(
                &peer,
                store,
                &catalog,
                group_id,
                Some("Personal".into()),
                &md_dir,
                local_endpoint,
                note_uuid,
                true,
                false,
                false,
                None,
                known,
            )
        })
    };

    // 1. Human adds a line, then an agent appends a status update before the debounce window fires.
    ws.with_checkpoint(|store, _| {
        let cp = store.load(&format!("note/{note_uuid}"))?;
        cp.document.set_peer_id(20)?;
        let len = cp.document.get_text("content").len_unicode();
        cp.document
            .get_text("content")
            .insert(len, "\nHuman follow-up\n")?;
        cp.document.commit();

        cp.document.set_peer_id(30)?;
        let len2 = cp.document.get_text("content").len_unicode();
        cp.document
            .get_text("content")
            .insert(len2, "\nAgent note\n")?;
        cp.document
            .set_next_commit_message(&notes_peer::history::format_agent_session_message(
                "amber-agy",
                None,
            ));
        cp.document.commit();

        store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, false)?;
        Ok(())
    })?;

    let ctx = process(&mut known)?.expect("context expected");
    assert!(
        ctx.agent_session_id.is_none(),
        "trailing agent edit must not mask human edit in same debounce window"
    );

    // 2. A subsequent pure-agent edit MUST still set agent_session_id so ignore_agent_edits suppresses it.
    ws.with_checkpoint(|store, _| {
        let cp = store.load(&format!("note/{note_uuid}"))?;
        cp.document.set_peer_id(30)?;
        let len = cp.document.get_text("content").len_unicode();
        cp.document
            .get_text("content")
            .insert(len, "\nPure agent edit\n")?;
        cp.document
            .set_next_commit_message(&notes_peer::history::format_agent_session_message(
                "amber-agy",
                None,
            ));
        cp.document.commit();
        store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, false)?;
        Ok(())
    })?;

    let agent_ctx = process(&mut known)?.expect("context expected");
    assert_eq!(agent_ctx.agent_session_id.as_deref(), Some("amber-agy"));

    // 3. A human edit that reverts back to the same SHA (skipped window) must advance
    //    last_version so a subsequent pure-agent edit is still suppressed.
    ws.with_checkpoint(|store, _| {
        let cp = store.load(&format!("note/{note_uuid}"))?;
        cp.document.set_peer_id(20)?;
        let len = cp.document.get_text("content").len_unicode();
        cp.document.get_text("content").insert(len, "temp")?;
        cp.document.commit();
        cp.document.get_text("content").delete(len, 4)?;
        cp.document.commit();
        store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, false)?;
        Ok(())
    })?;
    assert!(process(&mut known)?.is_none());

    ws.with_checkpoint(|store, _| {
        let cp = store.load(&format!("note/{note_uuid}"))?;
        cp.document.set_peer_id(30)?;
        let len = cp.document.get_text("content").len_unicode();
        cp.document
            .get_text("content")
            .insert(len, "\nSecond pure agent edit\n")?;
        cp.document
            .set_next_commit_message(&notes_peer::history::format_agent_session_message(
                "amber-agy",
                None,
            ));
        cp.document.commit();
        store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, false)?;
        Ok(())
    })?;

    let agent_ctx_2 = process(&mut known)?.expect("context expected");
    assert_eq!(agent_ctx_2.agent_session_id.as_deref(), Some("amber-agy"));
    Ok(())
}

#[test]
fn hook_payload_stdin_json_contract() {
    let mut hook = sample_hook("mosaico-dispatch", vec!["/bin/true".into()]);
    let mut ctx = sample_ctx(false, None);
    ctx.event = HookEvent::NoteSaved;
    ctx.path = "projects/spiti/work/just-directories.md".into();
    ctx.logical_path = Some("/projects/spiti/work/just-directories".into());
    ctx.file_path = PathBuf::from("/tmp/spiti/projects/spiti/work/just-directories.md");
    ctx.timestamp_ms = 1_797_507_453_970;
    ctx.content_sha256 = Some("abc123".into());
    ctx.author_name = Some("Pablo".into());
    ctx.agent_session_id = None;
    ctx.is_local_device = false;
    ctx.added_lines = 3;
    ctx.removed_lines = 1;
    ctx.frontmatter.clear();
    ctx.frontmatter
        .insert("mosaico".into(), Value::String("true".into()));
    ctx.body = Some("# Title\n\nBody\n".into());
    ctx.diff = Some("@@ -1 +1 @@\n-old\n+new".into());

    hook.include_body = false;
    hook.include_diff = false;
    let minimal = serde_json::to_value(HookPayload::from_context(&hook, &ctx)).unwrap();
    assert_eq!(
        minimal,
        serde_json::json!({
            "hook_id": "mosaico-dispatch",
            "event": "note.saved",
            "group": "personal",
            "group_name": "Personal",
            "path": "/projects/spiti/work/just-directories",
            "file_path": "/tmp/spiti/projects/spiti/work/just-directories.md",
            "timestamp_ms": 1_797_507_453_970_i64,
            "content_sha256": "abc123",
            "author_name": "Pablo",
            "agent_session_id": null,
            "is_local_device": false,
            "added_lines": 3,
            "removed_lines": 1,
            "frontmatter": {
                "mosaico": "true"
            }
        })
    );

    hook.include_body = true;
    hook.include_diff = true;
    let full = serde_json::to_value(HookPayload::from_context(&hook, &ctx)).unwrap();
    assert_eq!(
        full,
        serde_json::json!({
            "hook_id": "mosaico-dispatch",
            "event": "note.saved",
            "group": "personal",
            "group_name": "Personal",
            "path": "/projects/spiti/work/just-directories",
            "file_path": "/tmp/spiti/projects/spiti/work/just-directories.md",
            "timestamp_ms": 1_797_507_453_970_i64,
            "content_sha256": "abc123",
            "author_name": "Pablo",
            "agent_session_id": null,
            "is_local_device": false,
            "added_lines": 3,
            "removed_lines": 1,
            "frontmatter": {
                "mosaico": "true"
            },
            "body": "# Title\n\nBody\n",
            "diff": "@@ -1 +1 @@\n-old\n+new"
        })
    );
}

#[test]
fn hook_error_store_records_orders_recovers_and_persists_across_restart() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let errors_path = dir.path().join(HOOK_ERRORS_FILENAME);
    let store = Arc::new(HookErrorStore::new(errors_path.clone()));

    let make_entry = |hook_id: &str,
                      path: &str,
                      status: &str,
                      exit_code: Option<i32>,
                      error: Option<&str>,
                      ts: i64| HookLogEntry {
        timestamp_ms: ts,
        hook_id: hook_id.into(),
        event: HookEvent::NoteSaved,
        group: "personal".into(),
        path: path.into(),
        status: status.into(),
        exit_code,
        duration_ms: 42,
        error: error.map(str::to_owned),
    };

    // Concurrent failures for two distinct hooks both survive.
    let s1 = Arc::clone(&store);
    let s2 = Arc::clone(&store);
    let e1 = make_entry(
        "mosaico-dispatch",
        "/projects/spiti/work/just-directories",
        "failed",
        Some(1),
        Some("KeyError: 'group_id'\nsecond line"),
        2000,
    );
    let e2 = make_entry(
        "backup-hook",
        "/notes/a",
        "timeout",
        None,
        Some("hook timed out after 30s"),
        2000,
    );
    let t1 = thread::spawn(move || s1.record_outcome(&e1));
    let t2 = thread::spawn(move || s2.record_outcome(&e2));
    t1.join().unwrap()?;
    t2.join().unwrap()?;

    // Stale older success and stale older failure must not clobber a newer failure.
    store.record_outcome(&make_entry(
        "mosaico-dispatch",
        "/projects/spiti/work/older",
        "ok",
        Some(0),
        None,
        1500,
    ))?;
    store.record_outcome(&make_entry(
        "mosaico-dispatch",
        "/projects/spiti/work/older",
        "failed",
        Some(2),
        Some("older error"),
        1800,
    ))?;

    // Restarting (new HookErrorStore on same path) preserves unresolved entries.
    let restarted = HookErrorStore::new(errors_path.clone());
    let active = restarted.read_all()?;
    assert_eq!(active.len(), 2);
    assert_eq!(
        active["mosaico-dispatch"],
        HookErrorEntry {
            hook: "mosaico-dispatch".into(),
            path: "/projects/spiti/work/just-directories".into(),
            exit_code: Some(1),
            error: "KeyError: 'group_id'".into(),
            timestamp_ms: 2000,
        }
    );
    assert_eq!(active["backup-hook"].exit_code, None);
    assert_eq!(active["backup-hook"].error, "hook timed out after 30s");

    // Newer success clears only its own hook.
    restarted.record_outcome(&make_entry(
        "mosaico-dispatch",
        "/projects/spiti/work/just-directories",
        "ok",
        Some(0),
        None,
        2500,
    ))?;
    let remaining = restarted.read_all()?;
    assert_eq!(remaining.len(), 1);
    assert!(remaining.contains_key("backup-hook"));

    // Clearing the final failing hook removes the file cleanly.
    restarted.record_outcome(&make_entry(
        "backup-hook",
        "/notes/a",
        "ok",
        Some(0),
        None,
        2600,
    ))?;
    assert!(!errors_path.exists());
    assert!(restarted.read_all()?.is_empty());
    Ok(())
}

#[tokio::test]
async fn direct_execute_hook_does_not_mutate_hook_errors_file() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let log_file = dir.path().join("hooks.log.jsonl");
    let errors_file = hook_errors_path_for_log(&log_file);

    let hook = sample_hook(
        "cli-test-hook",
        vec!["/nonexistent/spiti-missing-bin".into()],
    );
    let mut ctx = sample_ctx(false, None);
    ctx.event = HookEvent::NoteSaved;
    ctx.path = "notes/test.md".into();
    let payload = HookPayload::from_context(&hook, &ctx);

    let result = execute_hook(hook, payload, Some(log_file), None, None).await;
    assert_ne!(result.entry.status, "ok");
    assert!(!errors_file.exists());
    Ok(())
}

#[test]
fn plugin_hook_subscriber_panic_does_not_block_healthy_subscribers() {
    use notes_peer::spiti_plugin_api::{PluginError, PluginHookContext, PluginHookSubscriber};
    use std::sync::atomic::{AtomicUsize, Ordering};

    struct PanickingSubscriber;
    impl PluginHookSubscriber for PanickingSubscriber {
        fn subscriber_id(&self) -> &'static str {
            "panicker"
        }
        fn on_note_event(&self, _ctx: &PluginHookContext) -> Result<(), PluginError> {
            panic!("subscriber exploded")
        }
    }

    struct FailingSubscriber;
    impl PluginHookSubscriber for FailingSubscriber {
        fn subscriber_id(&self) -> &'static str {
            "failer"
        }
        fn on_note_event(&self, _ctx: &PluginHookContext) -> Result<(), PluginError> {
            Err(PluginError::ProviderFailure("transient failure".into()))
        }
    }

    struct HealthySubscriber {
        seen: Arc<AtomicUsize>,
    }
    impl PluginHookSubscriber for HealthySubscriber {
        fn subscriber_id(&self) -> &'static str {
            "healthy"
        }
        fn on_note_event(&self, _ctx: &PluginHookContext) -> Result<(), PluginError> {
            self.seen.fetch_add(1, Ordering::SeqCst);
            Ok(())
        }
    }

    let healthy_seen = Arc::new(AtomicUsize::new(0));
    let subscribers: Vec<(String, Arc<dyn PluginHookSubscriber>)> = vec![
        ("panicker".to_string(), Arc::new(PanickingSubscriber)),
        ("failer".to_string(), Arc::new(FailingSubscriber)),
        (
            "healthy".to_string(),
            Arc::new(HealthySubscriber {
                seen: Arc::clone(&healthy_seen),
            }),
        ),
    ];
    let ctx = PluginHookContext {
        group_id: "g1".to_string(),
        event: "note.updated".to_string(),
        logical_path: "/notes/test".to_string(),
        properties_json: "{}".to_string(),
        is_local_edit: true,
        is_agent_edit: false,
    };

    let failures = deliver_plugin_hook_event(&subscribers, &ctx);
    assert_eq!(healthy_seen.load(Ordering::SeqCst), 1);
    assert_eq!(failures.len(), 2);
    assert_eq!(failures[0].0, "panicker");
    assert!(failures[0].1.to_string().contains("panicked"));
    assert_eq!(failures[1].0, "failer");
    assert!(failures[1].1.to_string().contains("transient failure"));
}

#[tokio::test]
async fn pause_prevents_queued_execution_waiting_for_permit_from_starting() -> Result<()> {
    let dir = tempfile::TempDir::new()?;
    let state_path = dir.path().join("state.loro");
    let md_dir = dir.path().join("markdown");
    fs::create_dir_all(&md_dir)?;
    let ws = Arc::new(FolderWorkspace::open(&state_path, &md_dir)?);
    let peer = Arc::new(ws.peer()?);
    let group_id = peer
        .group_id()?
        .as_deref()
        .and_then(|s| Uuid::parse_str(s).ok())
        .unwrap_or_else(Uuid::new_v4);

    let note_uuid = Uuid::new_v4();
    let room = format!("note/{note_uuid}");
    ws.with_checkpoint(|store, _| {
        let cat = store.load(CATALOG_ROOM)?;
        cat.document
            .get_map("paths")
            .insert("notes/queued.md", note_uuid.to_string())?;
        cat.document.commit();
        store.save(CATALOG_ROOM, &cat)?;
        let cp = store.load(&room)?;
        cp.document.get_text("content").insert(0, "# Queued\n")?;
        cp.document.commit();
        store.save(&room, &cp)?;
        Ok(())
    })?;

    let marker = dir.path().join("fired.marker");
    let script = dir.path().join("touch-marker.sh");
    fs::write(&script, format!("#!/bin/sh\ntouch {}\n", marker.display()))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&script, fs::Permissions::from_mode(0o755))?;
    }

    let mut hook = sample_hook("pause-queued", vec![script.to_string_lossy().into_owned()]);
    hook.paths.clear();
    hook.frontmatter.clear();
    hook.debounce_secs = 0;

    let sem = Arc::new(Semaphore::new(1));
    // Hold the sole permit so the triggered hook queues waiting for an execution permit.
    let held_permit = sem.clone().acquire_owned().await?;

    let (active_tx, active_rx) = watch::channel(Arc::new(ActiveHookSnapshot {
        revision: "rev-1".to_owned(),
        hooks_enabled: true,
        hooks: vec![hook.clone()],
        sources: HashMap::new(),
    }));
    let log_file = dir.path().join("hooks.log.jsonl");
    let error_store = Arc::new(HookErrorStore::new(hook_errors_path_for_log(&log_file)));
    let (stop_tx, stop_rx) = watch::channel(false);
    let handle = spawn_group_hook_watcher_live(
        group_id,
        Arc::new(RwLock::new(Some("Personal".into()))),
        md_dir.clone(),
        ws.clone(),
        peer.clone(),
        active_rx,
        log_file.clone(),
        error_store,
        sem.clone(),
        new_ui_command_bridge_slot(),
        stop_rx,
    );

    tokio::task::yield_now().await;
    let remote_peer = iroh::SecretKey::generate().public();
    ws.with_checkpoint(|store, _| {
        let cp = store.load(&room)?;
        cp.document.set_peer_id(999)?;
        let len = cp.document.get_text("content").len_unicode();
        cp.document.get_text("content").insert(len, "change\n")?;
        cp.document.commit();
        store.save_from_peer(&room, &cp, remote_peer, true)?;
        Ok(())
    })?;

    // Give the watcher time to debounce (0s) and spawn the task waiting on `sem.acquire_owned()`.
    tokio::time::sleep(Duration::from_millis(150)).await;

    // Pause the rule BEFORE releasing the permit.
    let mut paused_hook = hook.clone();
    paused_hook.enabled = false;
    active_tx.send_replace(Arc::new(ActiveHookSnapshot {
        revision: "rev-2".to_owned(),
        hooks_enabled: true,
        hooks: vec![paused_hook],
        sources: HashMap::new(),
    }));

    // Now release the permit; the queued task MUST NOT start the command.
    drop(held_permit);
    tokio::time::sleep(Duration::from_millis(250)).await;

    let _ = stop_tx.send(true);
    let _ = handle.await;
    assert!(
        !marker.exists(),
        "queued execution waiting for a permit must not start after Pause is acknowledged"
    );
    Ok(())
}

#[tokio::test]
async fn plugin_property_update_fires_note_updated_and_respects_noop_and_agent_attribution()
-> Result<()> {
    let dir = tempfile::TempDir::new()?;
    let state_path = dir.path().join("state.loro");
    let md_dir = dir.path().join("markdown");
    fs::create_dir_all(&md_dir)?;
    let ws = Arc::new(FolderWorkspace::open(&state_path, &md_dir)?);
    let peer = Arc::new(ws.peer()?);
    let group_id = peer
        .group_id()?
        .as_deref()
        .and_then(|s| Uuid::parse_str(s).ok())
        .unwrap_or_else(Uuid::new_v4);

    let initial_body = "# Trigger\n\nBody text\n";
    let expected_sha = sha256_hex(initial_body);
    peer.save_note("notes/trigger.md".into(), initial_body.into())?;

    let capture_file = dir.path().join("captured.jsonl");
    let script = dir.path().join("capture.sh");
    fs::write(
        &script,
        format!(
            "#!/bin/sh\ncat >> {}\necho >> {}\n",
            capture_file.display(),
            capture_file.display()
        ),
    )?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&script, fs::Permissions::from_mode(0o755))?;
    }

    let mut hook = sample_hook(
        "unified-prop-hook",
        vec![script.to_string_lossy().into_owned()],
    );
    hook.paths.clear();
    hook.frontmatter.clear();
    hook.events = vec![HookEvent::NoteUpdated, HookEvent::NoteSaved];
    hook.ignore_local = false;
    hook.ignore_agent_edits = true;
    hook.debounce_secs = 0;

    let log_file = dir.path().join("hooks.log.jsonl");
    let (stop_tx, stop_rx) = watch::channel(false);
    let handle = spawn_group_hook_watcher(
        group_id,
        Arc::new(RwLock::new(Some("Personal".into()))),
        md_dir.clone(),
        ws.clone(),
        peer.clone(),
        vec![hook],
        log_file.clone(),
        Arc::new(Semaphore::new(2)),
        stop_rx,
    );

    tokio::task::yield_now().await;
    tokio::time::sleep(Duration::from_millis(50)).await;

    // 1. Human sets plugin-owned property (`mosaico = true`) with body unchanged.
    let action_res = peer.invoke_plugin_note_action(
        "/notes/trigger".into(),
        "mosaico".into(),
        "set_enabled".into(),
        r#"{"enabled":true}"#.into(),
        "Pablo".into(),
        "human".into(),
        None,
    )?;
    assert!(action_res.ok && action_res.did_mutate);
    let mut payloads = Vec::new();
    for _ in 0..30 {
        let captured = fs::read_to_string(&capture_file).unwrap_or_default();
        payloads = captured
            .lines()
            .filter(|l| !l.trim().is_empty())
            .map(|l| serde_json::from_str::<Value>(l).unwrap())
            .collect();
        if !payloads.is_empty() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert_eq!(payloads.len(), 1, "expected 1 note.updated payload");
    assert_eq!(payloads[0]["event"], "note.updated");
    assert_eq!(payloads[0]["frontmatter"]["mosaico"], "true");
    assert_eq!(payloads[0]["content_sha256"], expected_sha);
    assert!(payloads[0]["agent_session_id"].is_null());

    // 2. Internal sidecar write leaving resolved properties unchanged must not fire.
    {
        use notes_peer::spiti_plugin_api::PluginNoteStore;
        let note_id = ws.with_checkpoint(|store, _| {
            let catalog = store.file_catalog()?;
            let wp = catalog
                .resolver()
                .resolve_existing(&LogicalPath::parse("/notes/trigger")?)
                .expect("trigger note must exist");
            Ok(catalog.winning_claim_at(&wp).unwrap().document)
        })?;
        notes_peer::plugins::note_data::LoroPluginNoteStore::new(
            ws.store_mutex(),
            note_id,
            "/notes/trigger".to_owned(),
        )
        .upsert_entry("mosaico", "internal_cache", r#"{"k":1}"#)?;
    }
    tokio::time::sleep(Duration::from_millis(200)).await;
    let count_after_noop = fs::read_to_string(&capture_file)
        .unwrap_or_default()
        .lines()
        .filter(|l| !l.trim().is_empty())
        .count();
    assert_eq!(
        count_after_noop, 1,
        "internal sidecar no-op must not fire note.updated"
    );

    // 3. Agent-attributed plugin property write must be suppressed by ignore_agent_edits.
    peer.invoke_plugin_note_action(
        "/notes/trigger".into(),
        "mosaico".into(),
        "set_agent".into(),
        r#"{"agent":"lumen-815-agy"}"#.into(),
        "mosaico-hook".into(),
        "agent".into(),
        None,
    )?;
    tokio::time::sleep(Duration::from_millis(200)).await;
    let count_after_agent = fs::read_to_string(&capture_file)
        .unwrap_or_default()
        .lines()
        .filter(|l| !l.trim().is_empty())
        .count();
    assert_eq!(
        count_after_agent, 1,
        "agent-attributed plugin property write must be ignored when ignore_agent_edits=true"
    );

    // 4. Human clears `mosaico = false`; hook fires note.updated with key absent.
    peer.invoke_plugin_note_action(
        "/notes/trigger".into(),
        "mosaico".into(),
        "set_enabled".into(),
        r#"{"enabled":false}"#.into(),
        "Pablo".into(),
        "human".into(),
        None,
    )?;
    let mut payloads_after_clear = Vec::new();
    for _ in 0..30 {
        payloads_after_clear = fs::read_to_string(&capture_file)
            .unwrap_or_default()
            .lines()
            .filter(|l| !l.trim().is_empty())
            .map(|l| serde_json::from_str::<Value>(l).unwrap())
            .collect();
        if payloads_after_clear.len() >= 2 {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert_eq!(
        payloads_after_clear.len(),
        2,
        "clearing plugin-owned property must fire note.updated"
    );
    assert_eq!(payloads_after_clear[1]["event"], "note.updated");
    assert!(payloads_after_clear[1]["frontmatter"]["mosaico"].is_null());

    let _ = stop_tx.send(true);
    let _ = handle.await;
    Ok(())
}

#[test]
fn render_hook_arguments_is_single_pass_and_resolves_frontmatter() {
    let mut fm = BTreeMap::new();
    fm.insert(
        "mosaico-agent".into(),
        Value::String("@architect-pi".into()),
    );
    fm.insert(
        "tricky".into(),
        Value::String("literal {event.path} stay literal".into()),
    );
    let payload = HookPayload {
        workspace_group_id: None,
        hook_id: "h1".into(),
        event: HookEvent::NoteUpdated,
        group: "personal".into(),
        group_name: Some("Personal".into()),
        note_id: None,
        path: "/projects/spiti/spec".into(),
        file_path: "/tmp/spec.md".into(),
        timestamp_ms: 1,
        content_sha256: None,
        author_name: Some("Pablo".into()),
        agent_session_id: None,
        is_local_device: true,
        added_lines: 1,
        removed_lines: 0,
        frontmatter: fm,
        body: Some("Body with {event.author}".into()),
        diff: Some("+line".into()),
    };
    let args = BTreeMap::from([
        ("agent".into(), "{event.frontmatter.mosaico-agent}".into()),
        (
            "ask_0".into(),
            "Check {event.path} ({event.event}) by {event.author}: {event.frontmatter.tricky}"
                .into(),
        ),
        ("diff_copy".into(), "{event.diff}".into()),
        ("body_copy".into(), "{event.body}".into()),
    ]);
    let rendered = render_hook_arguments(&args, &payload);
    assert_eq!(rendered["agent"], "@architect-pi");
    assert_eq!(
        rendered["ask_0"],
        "Check /projects/spiti/spec (note.updated) by Pablo: literal {event.path} stay literal"
    );
    assert_eq!(rendered["diff_copy"], "+line");
    assert_eq!(rendered["body_copy"], "Body with {event.author}");
}

#[test]
fn build_hook_invocation_context_respects_selected_fields_and_omits_diff_on_created() {
    let mut app_cmd = HookAppCommand {
        command_id: "plugin.mosaico.send-action".into(),
        arguments: BTreeMap::new(),
        context: vec![
            HookContextField::Path,
            HookContextField::Event,
            HookContextField::Diff,
        ],
        activate: false,
    };
    let hook = HookConfig {
        id: "ctx-test".into(),
        enabled: true,
        group: None,
        events: vec![HookEvent::NoteCreated, HookEvent::NoteUpdated],
        paths: vec![],
        attachment_kinds: Vec::new(),
        frontmatter: BTreeMap::new(),
        where_clause: None,
        view_as: None,
        view_path: None,
        time_zone: None,
        as_member: None,
        ignore_local: true,
        ignore_agent_edits: true,
        debounce_secs: 0,
        timeout_secs: 10,
        action: HookAction::AppCommand(app_cmd.clone()),
        include_body: false,
        include_diff: false,
    };
    let created_payload = HookPayload {
        workspace_group_id: None,
        hook_id: "ctx-test".into(),
        event: HookEvent::NoteCreated,
        group: "personal".into(),
        group_name: None,
        note_id: None,
        path: "/notes/new".into(),
        file_path: "/tmp/new.md".into(),
        timestamp_ms: 1,
        content_sha256: None,
        author_name: Some("Pablo".into()),
        agent_session_id: None,
        is_local_device: true,
        added_lines: 3,
        removed_lines: 0,
        frontmatter: BTreeMap::new(),
        body: Some("hello".into()),
        diff: Some("+hello".into()),
    };
    let created_ctx = build_hook_invocation_context(&hook, &app_cmd, &created_payload);
    match created_ctx {
        CommandInvocationContext::HookEvent {
            event,
            path,
            diff,
            body,
            author,
            ..
        } => {
            assert_eq!(event.as_deref(), Some("note.created"));
            assert_eq!(path.as_deref(), Some("/notes/new"));
            assert_eq!(diff, None, "note.created must omit diff");
            assert_eq!(body, None, "body was not selected");
            assert_eq!(author, None, "author was not selected");
        }
        _ => panic!("expected HookEvent"),
    }

    let mut updated_payload = created_payload;
    updated_payload.event = HookEvent::NoteUpdated;
    let updated_ctx = build_hook_invocation_context(&hook, &app_cmd, &updated_payload);
    match updated_ctx {
        CommandInvocationContext::HookEvent {
            event,
            path,
            diff,
            added_lines,
            ..
        } => {
            assert_eq!(event.as_deref(), Some("note.updated"));
            assert_eq!(path.as_deref(), Some("/notes/new"));
            assert_eq!(diff.as_deref(), Some("+hello"));
            assert_eq!(added_lines, Some(3));
        }
        _ => panic!("expected HookEvent"),
    }

    app_cmd.context.clear();
    let default_ctx = build_hook_invocation_context(&hook, &app_cmd, &updated_payload);
    match default_ctx {
        CommandInvocationContext::HookEvent {
            event,
            path,
            diff,
            body,
            ..
        } => {
            assert_eq!(event.as_deref(), Some("note.updated"));
            assert_eq!(path.as_deref(), Some("/notes/new"));
            assert_eq!(diff, None);
            assert_eq!(body, None);
        }
        _ => panic!("expected HookEvent"),
    }
}

#[tokio::test]
async fn execute_hook_dispatches_ui_command_via_bridge_and_handles_unavailable() -> Result<()> {
    struct MockUiBridge {
        response_json: String,
        captured: Mutex<Option<String>>,
    }
    #[async_trait::async_trait]
    impl MacUiCommandBridge for MockUiBridge {
        async fn handle_command_json(&self, request_json: String) -> String {
            *self.captured.lock().unwrap() = Some(request_json);
            self.response_json.clone()
        }
    }

    let hook = HookConfig {
        id: "ui-cmd".into(),
        enabled: true,
        group: None,
        events: vec![HookEvent::NoteUpdated],
        paths: vec![],
        attachment_kinds: Vec::new(),
        frontmatter: BTreeMap::new(),
        where_clause: None,
        view_as: None,
        view_path: None,
        time_zone: None,
        as_member: None,
        ignore_local: true,
        ignore_agent_edits: true,
        debounce_secs: 0,
        timeout_secs: 5,
        action: HookAction::AppCommand(HookAppCommand {
            command_id: "workspace.new-note".into(),
            arguments: BTreeMap::from([("note".into(), "{event.path}".into())]),
            context: vec![HookContextField::Path, HookContextField::Event],
            activate: false,
        }),
        include_body: false,
        include_diff: false,
    };
    let workspace_group_id = Uuid::new_v4();
    let payload = HookPayload {
        hook_id: "ui-cmd".into(),
        event: HookEvent::NoteUpdated,
        group: "personal".into(),
        workspace_group_id: Some(workspace_group_id),
        group_name: None,
        note_id: None,
        path: "/notes/trigger".into(),
        file_path: "/tmp/trigger.md".into(),
        timestamp_ms: 1,
        content_sha256: None,
        author_name: None,
        agent_session_id: None,
        is_local_device: true,
        added_lines: 1,
        removed_lines: 0,
        frontmatter: BTreeMap::new(),
        body: None,
        diff: None,
    };

    // 1. Without a UI bridge, fails fast with `unavailable`.
    let no_bridge = execute_hook(hook.clone(), payload.clone(), None, None, None).await;
    assert_eq!(no_bridge.entry.status, "unavailable");

    // 2. With a UI bridge returning `unavailable: true`, records `unavailable`.
    let unavail_bridge = Arc::new(MockUiBridge {
        response_json: r#"{"ok":false,"error":"No active workspace window","unavailable":true}"#
            .into(),
        captured: Mutex::new(None),
    });
    let res_unavail = execute_hook(
        hook.clone(),
        payload.clone(),
        None,
        None,
        Some(unavail_bridge),
    )
    .await;
    assert_eq!(res_unavail.entry.status, "unavailable");

    // 3. With a UI bridge returning `ok: true`, sends typed `run` payload with `activate: false`.
    let ok_bridge = Arc::new(MockUiBridge {
        response_json: r#"{"ok":true}"#.into(),
        captured: Mutex::new(None),
    });
    let res_ok = execute_hook(
        hook.clone(),
        payload.clone(),
        None,
        None,
        Some(ok_bridge.clone()),
    )
    .await;
    assert_eq!(res_ok.entry.status, "ok");
    let captured_json: Value =
        serde_json::from_str(ok_bridge.captured.lock().unwrap().as_ref().unwrap())?;
    assert_eq!(captured_json["command"], "run");
    assert_eq!(captured_json["params"]["id"], "workspace.new-note");
    assert_eq!(captured_json["params"]["activate"], false);
    assert_eq!(captured_json["params"]["path"], "/notes/trigger");
    assert_eq!(
        captured_json["params"]["workspace_address"],
        notes_peer::workspace_url::workspace_address_for_group_id(
            workspace_group_id.hyphenated().to_string()
        )
        .unwrap()
    );
    assert_eq!(
        captured_json["params"]["arguments"]["note"],
        "/notes/trigger"
    );

    let unresolved_bridge = Arc::new(MockUiBridge {
        response_json: r#"{"ok":true}"#.into(),
        captured: Mutex::new(None),
    });
    let unresolved = execute_hook(
        hook.clone(),
        HookPayload {
            workspace_group_id: None,
            ..payload.clone()
        },
        None,
        None,
        Some(unresolved_bridge.clone()),
    )
    .await;
    assert_eq!(unresolved.entry.status, "unavailable");
    assert!(unresolved_bridge.captured.lock().unwrap().is_none());

    let mut duplicate_descriptor = notes_peer::plugins::PluginRegistry::from_compiled()
        .command_descriptors()?
        .into_iter()
        .find(|cmd| cmd.id == "plugin.pad.list")
        .expect("compiled Pad command");
    let mut duplicate_hook = hook.clone();
    duplicate_hook.action = HookAction::AppCommand(HookAppCommand {
        command_id: duplicate_descriptor.id.clone(),
        arguments: BTreeMap::new(),
        context: vec![HookContextField::Path],
        activate: false,
    });
    duplicate_descriptor.source = Some("mac_app".to_owned());
    let duplicate_bridge = Arc::new(MockUiBridge {
        response_json: serde_json::json!({
            "ok": true,
            "commands": [duplicate_descriptor]
        })
        .to_string(),
        captured: Mutex::new(None),
    });
    let duplicate = execute_hook(
        duplicate_hook,
        payload.clone(),
        None,
        None,
        Some(duplicate_bridge.clone()),
    )
    .await;
    assert_eq!(duplicate.entry.status, "unavailable");
    assert_eq!(
        duplicate.entry.error.as_deref(),
        Some(DUPLICATE_COMMAND_OWNER_REASON)
    );
    let request: Value =
        serde_json::from_str(duplicate_bridge.captured.lock().unwrap().as_ref().unwrap())?;
    assert_eq!(request["command"], "list-commands");

    // 4. UI-only plugin command (not in compiled headless Rust registry) routes through UI bridge.
    let mut ui_plugin_hook = hook;
    ui_plugin_hook.action = HookAction::AppCommand(HookAppCommand {
        command_id: "plugin.ui_only.open".into(),
        arguments: BTreeMap::new(),
        context: vec![HookContextField::Path],
        activate: false,
    });
    let plugin_bridge = Arc::new(MockUiBridge {
        response_json: r#"{"ok":true}"#.into(),
        captured: Mutex::new(None),
    });
    let res_ui_plugin = execute_hook(
        ui_plugin_hook,
        payload,
        None,
        None,
        Some(plugin_bridge.clone()),
    )
    .await;
    assert_eq!(res_ui_plugin.entry.status, "ok");
    let plugin_captured: Value =
        serde_json::from_str(plugin_bridge.captured.lock().unwrap().as_ref().unwrap())?;
    assert_eq!(plugin_captured["params"]["id"], "plugin.ui_only.open");
    Ok(())
}

#[test]
fn adv_repro_1b_capture_linked_query_notes_leaks_unpublished_draft() -> Result<()> {
    let dir = tempfile::TempDir::new()?;
    let state_path = dir.path().join("state.loro");
    let md_dir = dir.path().join("markdown");
    fs::create_dir_all(&md_dir)?;
    let ws = Arc::new(FolderWorkspace::open(&state_path, &md_dir)?);
    let peer = Arc::new(ws.peer()?);

    peer.save_note(
        "index.md".into(),
        "# Index\n\nSee [Secret](secret-draft.md)\n".into(),
    )?;
    let draft = peer.create_draft(
        "".into(),
        Some("secret-draft.md".into()),
        "secret-draft".into(),
        "---\nstatus: private\n---\n# Secret Draft Body\n".into(),
    )?;
    assert!(draft.is_draft);

    let leaked = ws.with_checkpoint(|store, _| {
        let files = store.file_catalog()?;
        let projection = peer.property_read_context(store)?;
        capture_linked_query_notes(
            &peer,
            store,
            &files,
            &projection,
            "index.md",
            "# Index\n\nSee [Secret](secret-draft.md)\n",
        )
    })?;
    assert!(
        leaked.is_empty(),
        "UNPUBLISHED DRAFT LEAKED into hook related_notes via capture_linked_query_notes: {:?}",
        leaked
            .iter()
            .map(|n| (&n.path, &n.markdown))
            .collect::<Vec<_>>()
    );
    Ok(())
}

#[test]
fn adv_repro_1c_read_note_by_logical_path_returns_draft_when_published_checkpoint_missing()
-> Result<()> {
    let dir = tempfile::TempDir::new()?;
    let state_path = dir.path().join("state.loro");
    let md_dir = dir.path().join("markdown");
    fs::create_dir_all(&md_dir)?;
    let ws = Arc::new(FolderWorkspace::open(&state_path, &md_dir)?);
    let peer = Arc::new(ws.peer()?);

    let draft = peer.create_draft(
        "inbox".into(),
        Some("inbox/todo.md".into()),
        "todo".into(),
        "# SECRET UNPUBLISHED DRAFT\n".into(),
    )?;

    // Simulate mid-sync state: published entry in CATALOG_ROOM before its note/* checkpoint arrives.
    let pub_id = Uuid::new_v4();
    ws.with_checkpoint(|store, _| {
        let cat_doc = store.load(CATALOG_ROOM)?;
        let cat = Catalog::load(&cat_doc.document)?;
        cat.insert(
            &cat_doc.document,
            pub_id,
            &WorkspacePath::parse("inbox/todo.md")?,
        )?;
        store.save(CATALOG_ROOM, &cat_doc)?;
        Ok(())
    })?;

    let outcome = ws.read_note_by_logical_path("/inbox/todo", None, None, false, &peer)?;
    if let crate::workspace_peer::ReadNoteOutcome::Found {
        note_id,
        display_path,
        text,
        ..
    } = outcome
    {
        panic!(
            "read_note_by_logical_path LEAKED unpublished draft: note_id={note_id} (draft_id={}, pub_id={pub_id}), display_path={display_path:?}, text={text:?}",
            draft.note_id
        );
    }
    Ok(())
}

#[tokio::test]
async fn adv_repro_4_plugin_subscribers_receive_duplicate_events_on_new_note_and_folder_publish_draft()
-> Result<()> {
    use notes_peer::spiti_plugin_api::{PluginError, PluginHookContext, PluginHookSubscriber};
    use std::sync::Mutex as StdMutex;

    struct RecordingSub {
        events: Arc<StdMutex<Vec<(String, String)>>>,
    }
    impl PluginHookSubscriber for RecordingSub {
        fn subscriber_id(&self) -> &'static str {
            "recorder"
        }
        fn on_note_event(&self, ctx: &PluginHookContext) -> Result<(), PluginError> {
            self.events
                .lock()
                .unwrap()
                .push((ctx.event.clone(), ctx.logical_path.clone()));
            Ok(())
        }
    }

    let dir = tempfile::TempDir::new()?;
    let state_path = dir.path().join("state.loro");
    let md_dir = dir.path().join("markdown");
    fs::create_dir_all(&md_dir)?;
    let store = Arc::new(std::sync::Mutex::new(
        notes_peer::checkpoint::CheckpointStore::open(&state_path)?,
    ));
    let root = Arc::new(notes_peer::markdown::MarkdownRoot::open(&md_dir)?);
    let ws = Arc::new(FolderWorkspace::from_shared_store(
        Arc::clone(&store),
        &state_path,
        &md_dir,
    )?);
    let peer = Arc::new(LocalNotes::from_store_with_folder(store, Some(root))?);
    let group_id = Uuid::new_v4();

    let events = Arc::new(StdMutex::new(Vec::<(String, String)>::new()));
    let subscribers: Vec<(String, Arc<dyn PluginHookSubscriber>)> = vec![(
        "recorder".to_string(),
        Arc::new(RecordingSub {
            events: Arc::clone(&events),
        }),
    )];

    let (_active_tx, active_rx) = watch::channel(Arc::new(ActiveHookSnapshot {
        revision: String::new(),
        hooks_enabled: true,
        hooks: Vec::new(),
        sources: HashMap::new(),
    }));
    let log_file = dir.path().join("hooks.log.jsonl");
    let error_store = Arc::new(HookErrorStore::new(hook_errors_path_for_log(&log_file)));
    let (stop_tx, stop_rx) = watch::channel(false);
    let handle = spawn_group_hook_watcher_inner(
        group_id,
        Arc::new(RwLock::new(Some("Personal".into()))),
        md_dir.clone(),
        ws.clone(),
        peer.clone(),
        active_rx,
        log_file,
        error_store,
        Arc::new(Semaphore::new(4)),
        new_ui_command_bridge_slot(),
        stop_rx,
        None,
        Some(subscribers),
    );
    tokio::task::yield_now().await;
    tokio::time::sleep(Duration::from_millis(50)).await;

    // Case A: normal new published note via save_note
    peer.save_note("projects/new-note.md".into(), "# Brand New\n".into())?;
    for _ in 0..30 {
        if !events.lock().unwrap().is_empty() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    tokio::time::sleep(Duration::from_millis(150)).await;
    let after_new_note = events.lock().unwrap().clone();

    // Case B: create_draft + folder-backed publish_draft
    events.lock().unwrap().clear();
    let draft = peer.create_draft(
        "projects".into(),
        Some("projects/temp.md".into()),
        "temp".into(),
        "# Draft\n".into(),
    )?;
    tokio::time::sleep(Duration::from_millis(400)).await;
    let during_draft = events.lock().unwrap().clone();

    peer.publish_draft(draft.path, Some("published-draft".into()))?;
    for _ in 0..30 {
        if !events.lock().unwrap().is_empty() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    tokio::time::sleep(Duration::from_millis(150)).await;
    let after_publish = events.lock().unwrap().clone();

    let _ = stop_tx.send(true);
    let _ = handle.await;

    assert!(
        after_new_note.len() == 1 && during_draft.is_empty() && after_publish.len() == 1,
        "DUPLICATE PLUGIN SUBSCRIBER DELIVERY: after_new_note={after_new_note:?} (expected 1), during_draft={during_draft:?} (expected 0), after_publish={after_publish:?} (expected 1)"
    );
    Ok(())
}

#[tokio::test]
async fn non_property_plugin_writes_skip_hooks_and_subscribers_and_preserve_agent_suppression()
-> Result<()> {
    use notes_peer::spiti_plugin_api::{
        PluginError, PluginHookContext, PluginHookSubscriber, PluginNoteStore,
    };
    use std::sync::Mutex as StdMutex;

    struct RecordingSub {
        events: Arc<StdMutex<Vec<(String, String)>>>,
    }
    impl PluginHookSubscriber for RecordingSub {
        fn subscriber_id(&self) -> &'static str {
            "recorder"
        }
        fn on_note_event(&self, ctx: &PluginHookContext) -> Result<(), PluginError> {
            self.events
                .lock()
                .unwrap()
                .push((ctx.logical_path.clone(), ctx.properties_json.clone()));
            Ok(())
        }
    }

    let dir = tempfile::TempDir::new()?;
    let state_path = dir.path().join("state.loro");
    let md_dir = dir.path().join("markdown");
    fs::create_dir_all(&md_dir)?;
    let ws = Arc::new(FolderWorkspace::open(&state_path, &md_dir)?);
    let peer = Arc::new(ws.peer()?);
    let group_id = peer
        .group_id()?
        .as_deref()
        .and_then(|s| Uuid::parse_str(s).ok())
        .unwrap_or_else(Uuid::new_v4);

    peer.save_note("notes/trigger.md".into(), "# Trigger\n\nBody\n".into())?;
    let note_id = ws.with_checkpoint(|store, _| {
        let catalog = store.file_catalog()?;
        let wp = catalog
            .resolver()
            .resolve_existing(&LogicalPath::parse("/notes/trigger")?)
            .expect("trigger note must exist");
        Ok(catalog.winning_claim_at(&wp).unwrap().document)
    })?;

    let capture_file = dir.path().join("captured.jsonl");
    let script = dir.path().join("capture.sh");
    write_executable(
        &script,
        &format!(
            "#!/bin/sh\ncat >> '{}'\necho >> '{}'\n",
            capture_file.display(),
            capture_file.display()
        ),
    )?;

    let mut hook = sample_hook("prop-hook", vec![script.to_string_lossy().into_owned()]);
    hook.paths.clear();
    hook.frontmatter.clear();
    hook.events = vec![HookEvent::NoteUpdated];
    hook.ignore_local = false;
    hook.ignore_agent_edits = true;
    hook.debounce_secs = 0;

    let sub_events = Arc::new(StdMutex::new(Vec::<(String, String)>::new()));
    let subscribers: Vec<(String, Arc<dyn PluginHookSubscriber>)> = vec![(
        "recorder".to_string(),
        Arc::new(RecordingSub {
            events: Arc::clone(&sub_events),
        }),
    )];

    let (_active_tx, active_rx) = watch::channel(Arc::new(ActiveHookSnapshot {
        revision: String::new(),
        hooks_enabled: true,
        hooks: vec![hook],
        sources: HashMap::new(),
    }));
    let log_file = dir.path().join("hooks.log.jsonl");
    let error_store = Arc::new(HookErrorStore::new(hook_errors_path_for_log(&log_file)));
    let (stop_tx, stop_rx) = watch::channel(false);
    let handle = spawn_group_hook_watcher_inner(
        group_id,
        Arc::new(RwLock::new(Some("Personal".into()))),
        md_dir.clone(),
        ws.clone(),
        peer.clone(),
        active_rx,
        log_file,
        error_store,
        Arc::new(Semaphore::new(4)),
        new_ui_command_bridge_slot(),
        stop_rx,
        None,
        Some(subscribers),
    );
    tokio::task::yield_now().await;
    tokio::time::sleep(Duration::from_millis(50)).await;

    // 1. Human non-property `pad` write must NOT fire user hooks or PluginHookSubscribers.
    notes_peer::plugins::note_data::LoroPluginNoteStore::new(
        ws.store_mutex(),
        note_id,
        "/notes/trigger".to_owned(),
    )
    .upsert_entry("pad", "thread-1", r#"{"status":"open"}"#)?;
    tokio::time::sleep(Duration::from_millis(400)).await;
    assert!(
        !capture_file.exists(),
        "non-property pad write must not fire user note.updated hook"
    );
    assert!(
        sub_events.lock().unwrap().is_empty(),
        "non-property pad write must not fire PluginHookSubscriber: {:?}",
        *sub_events.lock().unwrap()
    );

    // 2. Subsequent agent-attributed property write must STILL be suppressed by
    // ignore_agent_edits because step 1 advanced `last_plugin_version` past the human pad write.
    peer.invoke_plugin_note_action(
        "/notes/trigger".into(),
        "mosaico".into(),
        "set_agent".into(),
        r#"{"agent":"lumen-815-agy"}"#.into(),
        "mosaico-hook".into(),
        "agent".into(),
        None,
    )?;
    for _ in 0..30 {
        if !sub_events.lock().unwrap().is_empty() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    tokio::time::sleep(Duration::from_millis(150)).await;
    assert!(
        !capture_file.exists(),
        "agent-attributed plugin property write after human pad write must remain suppressed"
    );
    assert_eq!(
        sub_events.lock().unwrap().len(),
        1,
        "property-changing plugin write should notify PluginHookSubscriber"
    );

    // 3. Human property write fires user hook normally.
    peer.invoke_plugin_note_action(
        "/notes/trigger".into(),
        "mosaico".into(),
        "set_enabled".into(),
        r#"{"enabled":true}"#.into(),
        "Pablo".into(),
        "human".into(),
        None,
    )?;
    let raw = wait_for_test_lines(&capture_file, 1).await?;
    let first_line = raw
        .lines()
        .find(|l| !l.trim().is_empty())
        .expect("captured payload line");
    let payload: Value = serde_json::from_str(first_line)?;
    assert_eq!(payload["event"], "note.updated");
    assert_eq!(payload["frontmatter"]["mosaico"], "true");

    let _ = stop_tx.send(true);
    let _ = handle.await;
    Ok(())
}

#[tokio::test]
async fn plugin_property_writes_coalesce_and_fire_with_same_batch_catalog_change() -> Result<()> {
    use notes_peer::spiti_plugin_api::{PluginError, PluginHookContext, PluginHookSubscriber};
    use std::sync::Mutex as StdMutex;

    struct RecordingSub {
        events: Arc<StdMutex<Vec<(String, String)>>>,
    }
    impl PluginHookSubscriber for RecordingSub {
        fn subscriber_id(&self) -> &'static str {
            "recorder"
        }
        fn on_note_event(&self, ctx: &PluginHookContext) -> Result<(), PluginError> {
            self.events
                .lock()
                .unwrap()
                .push((ctx.logical_path.clone(), ctx.properties_json.clone()));
            Ok(())
        }
    }

    let dir = tempfile::TempDir::new()?;
    let state_path = dir.path().join("state.loro");
    let md_dir = dir.path().join("markdown");
    fs::create_dir_all(&md_dir)?;
    let ws = Arc::new(FolderWorkspace::open(&state_path, &md_dir)?);
    let peer = Arc::new(ws.peer()?);
    let group_id = peer
        .group_id()?
        .as_deref()
        .and_then(|s| Uuid::parse_str(s).ok())
        .unwrap_or_else(Uuid::new_v4);

    peer.save_note("notes/burst.md".into(), "# Burst\n".into())?;
    peer.save_note("notes/existing.md".into(), "# Existing\n".into())?;

    let capture_file = dir.path().join("captured.jsonl");
    let script = dir.path().join("capture.sh");
    write_executable(
        &script,
        &format!(
            "#!/bin/sh\ncat >> '{}'\necho >> '{}'\n",
            capture_file.display(),
            capture_file.display()
        ),
    )?;

    let mut hook = sample_hook("batch-hook", vec![script.to_string_lossy().into_owned()]);
    hook.paths = vec!["notes/existing.md".to_owned()];
    hook.frontmatter.clear();
    hook.events = vec![HookEvent::NoteUpdated];
    hook.ignore_local = false;
    hook.ignore_agent_edits = false;
    hook.debounce_secs = 0;

    let sub_events = Arc::new(StdMutex::new(Vec::<(String, String)>::new()));
    let subscribers: Vec<(String, Arc<dyn PluginHookSubscriber>)> = vec![(
        "recorder".to_string(),
        Arc::new(RecordingSub {
            events: Arc::clone(&sub_events),
        }),
    )];

    let (_active_tx, active_rx) = watch::channel(Arc::new(ActiveHookSnapshot {
        revision: String::new(),
        hooks_enabled: true,
        hooks: vec![hook],
        sources: HashMap::new(),
    }));
    let log_file = dir.path().join("hooks.log.jsonl");
    let error_store = Arc::new(HookErrorStore::new(hook_errors_path_for_log(&log_file)));
    let (stop_tx, stop_rx) = watch::channel(false);
    let handle = spawn_group_hook_watcher_inner(
        group_id,
        Arc::new(RwLock::new(Some("Personal".into()))),
        md_dir.clone(),
        ws.clone(),
        peer.clone(),
        active_rx,
        log_file,
        error_store,
        Arc::new(Semaphore::new(4)),
        new_ui_command_bridge_slot(),
        stop_rx,
        None,
        Some(subscribers),
    );
    tokio::task::yield_now().await;
    tokio::time::sleep(Duration::from_millis(50)).await;

    // 1. Burst of rapid plugin property writes on /notes/burst coalesces to a single delivery.
    for agent in ["agent-1", "agent-2", "agent-3", "agent-final"] {
        peer.invoke_plugin_note_action(
            "/notes/burst".into(),
            "mosaico".into(),
            "set_agent".into(),
            format!(r#"{{"agent":"{agent}"}}"#),
            "Pablo".into(),
            "human".into(),
            None,
        )?;
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    for _ in 0..30 {
        if !sub_events.lock().unwrap().is_empty() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    tokio::time::sleep(Duration::from_millis(200)).await;
    let burst_events = sub_events.lock().unwrap().clone();
    assert_eq!(
        burst_events.len(),
        1,
        "rapid burst of plugin property writes must coalesce into 1 subscriber delivery: {burst_events:?}"
    );
    assert_eq!(burst_events[0].0, "/notes/burst");
    let burst_props: Value = serde_json::from_str(&burst_events[0].1)?;
    assert_eq!(burst_props["mosaico-agent"], "agent-final");

    // 2. CATALOG_ROOM + plugin/<existing> arriving in the same RoomDelta::Rooms batch
    // must NOT overwrite known_plugin_props for already-published /notes/existing before diffing.
    sub_events.lock().unwrap().clear();
    peer.save_note("notes/unrelated-new.md".into(), "# Unrelated\n".into())?;
    peer.invoke_plugin_note_action(
        "/notes/existing".into(),
        "mosaico".into(),
        "set_enabled".into(),
        r#"{"enabled":true}"#.into(),
        "Pablo".into(),
        "human".into(),
        None,
    )?;

    let raw = wait_for_test_lines(&capture_file, 1).await?;
    let first_line = raw
        .lines()
        .find(|l| !l.trim().is_empty())
        .expect("captured payload line");
    let hook_payload: Value = serde_json::from_str(first_line)?;
    assert_eq!(hook_payload["event"], "note.updated");
    assert_eq!(hook_payload["frontmatter"]["mosaico"], "true");

    for _ in 0..30 {
        let guard = sub_events.lock().unwrap();
        if guard.iter().any(|(path, _)| path == "/notes/existing") {
            break;
        }
        drop(guard);
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    let batch_sub_events = sub_events.lock().unwrap().clone();
    let existing_sub = batch_sub_events
            .iter()
            .find(|(path, _)| path == "/notes/existing")
            .expect("PluginHookSubscriber must fire for /notes/existing when CATALOG_ROOM + plugin/<uuid> arrive in same batch");
    let existing_props: Value = serde_json::from_str(&existing_sub.1)?;
    assert_eq!(existing_props["mosaico"], "true");

    let _ = stop_tx.send(true);
    let _ = handle.await;
    Ok(())
}

#[tokio::test]
async fn full_sync_and_active_reload_preserve_plugin_subscribers_and_surviving_hooks() -> Result<()>
{
    use notes_peer::spiti_plugin_api::{PluginError, PluginHookContext, PluginHookSubscriber};
    use std::sync::Mutex as StdMutex;

    struct RecordingSub {
        events: Arc<StdMutex<Vec<(String, String)>>>,
    }
    impl PluginHookSubscriber for RecordingSub {
        fn subscriber_id(&self) -> &'static str {
            "recorder"
        }
        fn on_note_event(&self, ctx: &PluginHookContext) -> Result<(), PluginError> {
            self.events
                .lock()
                .unwrap()
                .push((ctx.logical_path.clone(), ctx.properties_json.clone()));
            Ok(())
        }
    }

    let dir = tempfile::TempDir::new()?;
    let state_path = dir.path().join("state.loro");
    let md_dir = dir.path().join("markdown");
    fs::create_dir_all(&md_dir)?;
    let ws = Arc::new(FolderWorkspace::open(&state_path, &md_dir)?);
    let peer = Arc::new(ws.peer()?);
    let group_id = peer
        .group_id()?
        .as_deref()
        .and_then(|s| Uuid::parse_str(s).ok())
        .unwrap_or_else(Uuid::new_v4);

    peer.save_note("notes/target.md".into(), "# Target\n".into())?;
    peer.save_note("notes/noise.md".into(), "# Noise\n".into())?;

    let keep_file = dir.path().join("keep.jsonl");
    let drop_file = dir.path().join("drop.jsonl");
    let keep_script = dir.path().join("keep.sh");
    let drop_script = dir.path().join("drop.sh");
    write_executable(
        &keep_script,
        &format!(
            "#!/bin/sh\ncat >> '{}'\necho >> '{}'\n",
            keep_file.display(),
            keep_file.display()
        ),
    )?;
    write_executable(
        &drop_script,
        &format!(
            "#!/bin/sh\ncat >> '{}'\necho >> '{}'\n",
            drop_file.display(),
            drop_file.display()
        ),
    )?;

    let mut keep_hook = sample_hook("keep", vec![keep_script.to_string_lossy().into_owned()]);
    keep_hook.paths = vec!["notes/target.md".to_owned()];
    keep_hook.frontmatter.clear();
    keep_hook.events = vec![HookEvent::NoteUpdated];
    keep_hook.ignore_local = false;
    keep_hook.ignore_agent_edits = false;
    keep_hook.debounce_secs = 1;

    let mut drop_hook = sample_hook("drop", vec![drop_script.to_string_lossy().into_owned()]);
    drop_hook.paths = vec!["notes/target.md".to_owned()];
    drop_hook.frontmatter.clear();
    drop_hook.events = vec![HookEvent::NoteUpdated];
    drop_hook.ignore_local = false;
    drop_hook.ignore_agent_edits = false;
    drop_hook.debounce_secs = 1;

    let sub_events = Arc::new(StdMutex::new(Vec::<(String, String)>::new()));
    let subscribers: Vec<(String, Arc<dyn PluginHookSubscriber>)> = vec![(
        "recorder".to_string(),
        Arc::new(RecordingSub {
            events: Arc::clone(&sub_events),
        }),
    )];

    let (active_tx, active_rx) = watch::channel(Arc::new(ActiveHookSnapshot {
        revision: "v1".into(),
        hooks_enabled: true,
        hooks: vec![keep_hook.clone(), drop_hook],
        sources: HashMap::new(),
    }));
    let log_file = dir.path().join("hooks.log.jsonl");
    let error_store = Arc::new(HookErrorStore::new(hook_errors_path_for_log(&log_file)));
    let (stop_tx, stop_rx) = watch::channel(false);
    let handle = spawn_group_hook_watcher_inner(
        group_id,
        Arc::new(RwLock::new(Some("Personal".into()))),
        md_dir.clone(),
        ws.clone(),
        peer.clone(),
        active_rx,
        log_file,
        error_store,
        Arc::new(Semaphore::new(4)),
        new_ui_command_bridge_slot(),
        stop_rx,
        None,
        Some(subscribers),
    );
    tokio::task::yield_now().await;
    tokio::time::sleep(Duration::from_millis(50)).await;

    // 1. Trigger an edit and reload active_rx while both pending queues are armed:
    //    insert a new hook at index 0, shift "keep" to index 1, and drop "drop".
    peer.save_note("notes/target.md".into(), "# Target v2\n".into())?;
    tokio::time::sleep(Duration::from_millis(80)).await;

    let mut dummy_first = sample_hook("new-first", vec!["/usr/bin/true".into()]);
    dummy_first.paths = vec!["notes/never-match.md".to_owned()];
    dummy_first.frontmatter.clear();
    active_tx.send(Arc::new(ActiveHookSnapshot {
        revision: "v2".into(),
        hooks_enabled: true,
        hooks: vec![dummy_first, keep_hook],
        sources: HashMap::new(),
    }))?;

    // PluginHookSubscriber must remain untouched by active_rx reload and fire.
    for _ in 0..30 {
        if !sub_events.lock().unwrap().is_empty() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert!(
        sub_events
            .lock()
            .unwrap()
            .iter()
            .any(|(p, _)| p == "/notes/target"),
        "pending_plugin_subscribers must survive active_rx reload"
    );

    // Surviving hook "keep" (remapped from index 0 to index 1) must still fire; "drop" must not.
    let keep_raw = wait_for_test_lines(&keep_file, 1).await?;
    let keep_count = keep_raw.lines().filter(|l| !l.trim().is_empty()).count();
    assert_eq!(keep_count, 1);
    assert!(
        !drop_file.exists(),
        "removed hook must not fire after active_rx reload"
    );

    // 2. Overflow RoomChangeLog (>256 saves) together with a plugin property update on
    //    existing note /notes/target so RoomDelta::FullSync detects and enqueues it.
    sub_events.lock().unwrap().clear();
    peer.invoke_plugin_note_action(
        "/notes/target".into(),
        "mosaico".into(),
        "set_enabled".into(),
        r#"{"enabled":true}"#.into(),
        "Pablo".into(),
        "human".into(),
        None,
    )?;
    let noise_id = ws.with_checkpoint(|store, _| {
        let catalog = store.file_catalog()?;
        let wp = catalog
            .resolver()
            .resolve_existing(&LogicalPath::parse("/notes/noise")?)
            .expect("noise note must exist");
        Ok(catalog.winning_claim_at(&wp).unwrap().document)
    })?;
    ws.with_checkpoint(|store, _| {
        let noise_room = format!("note/{noise_id}");
        for i in 0..270 {
            let cp = store.load(&noise_room)?;
            cp.document
                .get_text("content")
                .update(&format!("# Noise {i}\n"), Default::default())?;
            cp.document.commit();
            store.save(&noise_room, &cp)?;
        }
        Ok(())
    })?;

    for _ in 0..40 {
        let guard = sub_events.lock().unwrap();
        if guard.iter().any(|(p, _)| p == "/notes/target") {
            break;
        }
        drop(guard);
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    let full_sync_events = sub_events.lock().unwrap().clone();
    let target_event = full_sync_events
        .iter()
        .find(|(p, _)| p == "/notes/target")
        .expect("RoomDelta::FullSync must enqueue existing note with changed plugin properties");
    let props: Value = serde_json::from_str(&target_event.1)?;
    assert_eq!(props["mosaico"], "true");

    let _ = stop_tx.send(true);
    let _ = handle.await;
    Ok(())
}

#[test]
fn enqueue_plugin_subscriber_caps_deadline_at_max_wait() {
    let mut pending = HashMap::new();
    let uuid = Uuid::new_v4();
    let t0 = tokio::time::Instant::now();

    enqueue_plugin_subscriber(&mut pending, uuid, t0, false);
    assert_eq!(pending[&uuid].first_seen, t0);
    assert_eq!(pending[&uuid].deadline, t0 + PLUGIN_SUBSCRIBER_DEBOUNCE);
    assert!(!pending[&uuid].saw_remote);

    let t1 = t0 + Duration::from_millis(200);
    enqueue_plugin_subscriber(&mut pending, uuid, t1, true);
    assert_eq!(pending[&uuid].first_seen, t0);
    assert_eq!(pending[&uuid].deadline, t1 + PLUGIN_SUBSCRIBER_DEBOUNCE);
    assert!(pending[&uuid].saw_remote);

    let t2 = t0 + Duration::from_millis(900);
    enqueue_plugin_subscriber(&mut pending, uuid, t2, false);
    assert_eq!(pending[&uuid].first_seen, t0);
    assert_eq!(
        pending[&uuid].deadline,
        t0 + PLUGIN_SUBSCRIBER_MAX_WAIT,
        "deadline must be capped at first_seen + 1000ms"
    );
    assert!(
        pending[&uuid].saw_remote,
        "saw_remote must stay sticky across coalesced enqueues"
    );
}

#[tokio::test]
async fn human_pad_write_inside_debounce_window_does_not_defeat_ignore_agent_edits() -> Result<()> {
    use notes_peer::spiti_plugin_api::PluginNoteStore;

    let dir = tempfile::TempDir::new()?;
    let state_path = dir.path().join("state.loro");
    let md_dir = dir.path().join("markdown");
    fs::create_dir_all(&md_dir)?;
    let ws = Arc::new(FolderWorkspace::open(&state_path, &md_dir)?);
    let peer = Arc::new(ws.peer()?);
    let group_id = peer
        .group_id()?
        .as_deref()
        .and_then(|s| Uuid::parse_str(s).ok())
        .unwrap_or_else(Uuid::new_v4);

    peer.save_note(
        "notes/task.md".into(),
        "---\nstatus: planning\n---\n# Task\n\nInitial body.\n".into(),
    )?;
    let note_id = ws.with_checkpoint(|store, _| {
        let catalog = store.file_catalog()?;
        let wp = catalog
            .resolver()
            .resolve_existing(&LogicalPath::parse("/notes/task")?)
            .expect("task note must exist");
        Ok(catalog.winning_claim_at(&wp).unwrap().document)
    })?;

    let capture_file = dir.path().join("captured.jsonl");
    let script = dir.path().join("capture.sh");
    write_executable(
        &script,
        &format!(
            "#!/bin/sh\ncat >> '{}'\necho >> '{}'\n",
            capture_file.display(),
            capture_file.display()
        ),
    )?;

    let mut hook = sample_hook(
        "debounce-agent-guard",
        vec![script.to_string_lossy().into()],
    );
    hook.paths = vec!["notes/task.md".to_owned()];
    hook.frontmatter.clear();
    hook.events = vec![HookEvent::NoteUpdated];
    hook.ignore_local = false;
    hook.ignore_agent_edits = true;
    hook.debounce_secs = 1;

    let log_file = dir.path().join("hooks.log.jsonl");
    let (stop_tx, stop_rx) = watch::channel(false);
    let handle = spawn_group_hook_watcher(
        group_id,
        Arc::new(RwLock::new(Some("Personal".into()))),
        md_dir.clone(),
        ws.clone(),
        peer.clone(),
        vec![hook],
        log_file,
        Arc::new(Semaphore::new(4)),
        stop_rx,
    );
    tokio::task::yield_now().await;
    tokio::time::sleep(Duration::from_millis(50)).await;

    // Repro 1: Agent edits frontmatter in note/<uuid>, then 150ms later (inside the 1s
    // debounce window) a human writes a non-property `pad` annotation.
    ws.with_checkpoint(|store, _| {
        let note_room = format!("note/{note_id}");
        let cp = store.load(&note_room)?;
        cp.document.get_text("content").update(
            "---\nstatus: in-progress\n---\n# Task\n\nInitial body.\n",
            Default::default(),
        )?;
        cp.document
            .set_next_commit_message("agent-session: agent-bot-1");
        cp.document.commit();
        store.save(&note_room, &cp)?;
        Ok(())
    })?;
    tokio::time::sleep(Duration::from_millis(150)).await;
    notes_peer::plugins::note_data::LoroPluginNoteStore::new(
        ws.store_mutex(),
        note_id,
        "/notes/task".to_owned(),
    )
    .upsert_entry("pad", "thread-1", r#"{"body":"Looks good"}"#)?;

    tokio::time::sleep(Duration::from_millis(1400)).await;
    assert!(
        !capture_file.exists(),
        "human non-property pad write inside debounce window must not cause agent frontmatter edit to fire"
    );

    // Repro 2: Agent writes a plugin property (`mosaico.set_agent`), then 150ms later
    // (inside the 1s debounce window) a human writes another non-property `pad` annotation.
    peer.invoke_plugin_note_action(
        "/notes/task".into(),
        "mosaico".into(),
        "set_agent".into(),
        r#"{"agent":"lumen-815-agy"}"#.into(),
        "mosaico-hook".into(),
        "agent".into(),
        None,
    )?;
    tokio::time::sleep(Duration::from_millis(150)).await;
    notes_peer::plugins::note_data::LoroPluginNoteStore::new(
        ws.store_mutex(),
        note_id,
        "/notes/task".to_owned(),
    )
    .upsert_entry("pad", "thread-2", r#"{"body":"Second review note"}"#)?;

    tokio::time::sleep(Duration::from_millis(1400)).await;
    assert!(
        !capture_file.exists(),
        "human non-property pad write inside debounce window must not cause agent plugin property write to fire"
    );

    // Control: Human sets a plugin property, then 150ms later an agent updates another
    // plugin property inside the same debounce window -> hook MUST still fire!
    peer.invoke_plugin_note_action(
        "/notes/task".into(),
        "mosaico".into(),
        "set_enabled".into(),
        r#"{"enabled":true}"#.into(),
        "Pablo".into(),
        "human".into(),
        None,
    )?;
    tokio::time::sleep(Duration::from_millis(150)).await;
    peer.invoke_plugin_note_action(
        "/notes/task".into(),
        "mosaico".into(),
        "set_agent".into(),
        r#"{"agent":"agent-followup"}"#.into(),
        "mosaico-hook".into(),
        "agent".into(),
        None,
    )?;

    let raw = wait_for_test_lines(&capture_file, 1).await?;
    let first_line = raw
        .lines()
        .find(|l| !l.trim().is_empty())
        .expect("captured payload line");
    let payload: Value = serde_json::from_str(first_line)?;
    assert_eq!(payload["event"], "note.updated");
    assert_eq!(payload["frontmatter"]["mosaico"], "true");
    assert!(payload["agent_session_id"].is_null());

    let _ = stop_tx.send(true);
    let _ = handle.await;
    Ok(())
}

#[tokio::test]
async fn adv_repro_6_mark_note_saved_on_draft_causes_publish_draft_to_emit_note_saved_instead_of_note_created()
-> Result<()> {
    let dir = tempfile::TempDir::new()?;
    let state_path = dir.path().join("state.loro");
    let md_dir = dir.path().join("markdown");
    fs::create_dir_all(&md_dir)?;
    let store = Arc::new(std::sync::Mutex::new(
        notes_peer::checkpoint::CheckpointStore::open(&state_path)?,
    ));
    let root = Arc::new(notes_peer::markdown::MarkdownRoot::open(&md_dir)?);
    let ws = Arc::new(FolderWorkspace::from_shared_store(
        Arc::clone(&store),
        &state_path,
        &md_dir,
    )?);
    let peer = Arc::new(LocalNotes::from_store_with_folder(store, Some(root))?);
    peer.create_group("Draft Save Hook".into(), "Alex".into(), true)?;
    let group_id = Uuid::parse_str(&peer.group_id()?.unwrap())?;

    let payloads_file = dir.path().join("draft_publish_payloads.jsonl");
    let hook_script = dir.path().join("capture.sh");
    write_executable(
        &hook_script,
        &format!(
            "#!/bin/sh\ntr -d '\\n' >> '{p}'\nprintf '\\n' >> '{p}'\n",
            p = payloads_file.display()
        ),
    )?;

    let mut hook = sample_hook(
        "create-and-save",
        vec![hook_script.to_string_lossy().into()],
    );
    hook.events = vec![HookEvent::NoteCreated, HookEvent::NoteSaved];
    hook.paths = vec!["projects/**/*.md".to_owned()];
    hook.frontmatter.clear();
    hook.ignore_local = false;
    hook.debounce_secs = 0;

    let log_file = dir.path().join("hooks.log.jsonl");
    let (stop_tx, stop_rx) = watch::channel(false);
    let handle = spawn_group_hook_watcher(
        group_id,
        Arc::new(RwLock::new(Some("Personal".into()))),
        md_dir.clone(),
        ws.clone(),
        peer.clone(),
        vec![hook],
        log_file.clone(),
        Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
        stop_rx,
    );

    let draft = peer.create_draft(
        "projects".into(),
        Some("projects/draft.md".into()),
        "draft".into(),
        "# My Draft\n".into(),
    )?;
    // User hits Cmd+S while note is still an unpublished draft.
    peer.mark_note_saved(draft.path.clone())?;
    tokio::time::sleep(Duration::from_millis(200)).await;
    assert!(
        !payloads_file.exists(),
        "hook must not fire while draft is unpublished"
    );

    // Now publish the draft on the folder-backed workspace without bumping last_saved_ms.
    peer.publish_draft(draft.path, Some("published-note".into()))?;
    let raw = wait_for_test_lines(&payloads_file, 1).await?;
    tokio::time::sleep(Duration::from_millis(200)).await;
    let _ = stop_tx.send(true);
    let _ = handle.await;

    let all_events: Vec<String> = fs::read_to_string(&payloads_file)?
        .lines()
        .filter(|l| !l.trim().is_empty())
        .map(|l| {
            let v: Value = serde_json::from_str(l).unwrap();
            v["event"].as_str().unwrap_or("").to_owned()
        })
        .collect();
    let _ = raw;
    assert_eq!(
        all_events,
        vec!["note.created".to_string()],
        "publish_draft emitted wrong hook event(s) after mark_note_saved on draft: {all_events:?}"
    );
    Ok(())
}

#[test]
fn adv_repro_7b_write_live_note_collides_with_draft_and_hides_it_from_editor_snapshot() -> Result<()>
{
    let dir = tempfile::TempDir::new()?;
    let state_path = dir.path().join("state.loro");
    let md_dir = dir.path().join("markdown");
    fs::create_dir_all(&md_dir)?;
    let ws = Arc::new(FolderWorkspace::open(&state_path, &md_dir)?);
    let peer = Arc::new(ws.peer()?);

    let draft = peer.create_draft(
        "inbox".into(),
        Some("inbox/plan.md".into()),
        "plan".into(),
        "# My Draft\n".into(),
    )?;

    ws.write_live_note(
        &WorkspacePath::parse("inbox/plan.md")?,
        "# CLI Note\n",
        None,
    )?;

    let snap = peer.local_editor_snapshot()?;
    let draft_still_visible = snap
        .notes
        .iter()
        .any(|n| n.note_id == draft.note_id && n.is_draft);
    assert!(
        draft_still_visible,
        "write_live_note collided with draft {} and VANISHED it from local_editor_snapshot()! snapshot notes={:?}",
        draft.note_id,
        snap.notes
            .iter()
            .map(|n| (&n.path, &n.note_id, n.is_draft))
            .collect::<Vec<_>>()
    );
    Ok(())
}
