use std::{
    collections::BTreeMap,
    fs,
    path::Path,
    sync::{Arc, Barrier, Mutex},
    time::{Duration, Instant, SystemTime},
};

use anyhow::Result;
use notes_peer::{
    LocalNotes,
    checkpoint::CheckpointStore,
    workspace::{CATALOG_ROOM, Catalog, perf_counters},
};
use tempfile::tempdir;

static COUNTER_LOCK: Mutex<()> = Mutex::new(());

fn lock_counters() -> std::sync::MutexGuard<'static, ()> {
    COUNTER_LOCK.lock().unwrap_or_else(|e| e.into_inner())
}

fn file_stat(path: &Path) -> Result<(u64, SystemTime, Vec<u8>)> {
    let meta = fs::metadata(path)?;
    let bytes = fs::read(path)?;
    Ok((meta.len(), meta.modified()?, bytes))
}

/// Ensures note reconciliation (import, idle, bulk external edit, and bulk CRDT projection)
/// scales sublinearly in `Catalog::load` calls instead of regressing to O(N^2).
#[test]
fn reconcile_notes_catalog_loads_scale_sublinearly() -> Result<()> {
    let _guard = lock_counters();
    let dir = tempdir()?;
    let db = dir.path().join("workspace.sqlite");
    let folder = dir.path().join("notes");
    fs::create_dir_all(&folder)?;

    const N: usize = 200;
    for i in 0..N {
        fs::write(
            folder.join(format!("note-{i:04}.md")),
            format!("# Note {i}\nInitial body {i}\n"),
        )?;
    }

    // 1. Initial bulk import
    let before = perf_counters::snapshot();
    let local = LocalNotes::open_with_folder(
        db.to_string_lossy().into_owned(),
        folder.to_string_lossy().into_owned(),
    )?;
    let import_loads = perf_counters::snapshot().since(before).notes;
    assert!(
        import_loads <= 25,
        "O(N^2) regression: importing {N} notes triggered {import_loads} Catalog::load calls"
    );

    // 2. Idle reconcile
    let before = perf_counters::snapshot();
    let changed = local.reconcile_folder()?;
    let idle_loads = perf_counters::snapshot().since(before).notes;
    assert!(!changed, "idle reconcile should return false");
    assert!(
        idle_loads <= 25,
        "O(N^2) regression: idle reconcile of {N} notes triggered {idle_loads} Catalog::load calls"
    );

    // 3. Bulk external edits on disk
    for i in 0..N {
        fs::write(
            folder.join(format!("note-{i:04}.md")),
            format!("# Note {i}\nEdited body {i}\n"),
        )?;
    }
    let before = perf_counters::snapshot();
    let changed = local.reconcile_folder()?;
    let edit_loads = perf_counters::snapshot().since(before).notes;
    assert!(changed);
    assert!(
        edit_loads <= 25,
        "O(N^2) regression: bulk-editing {N} notes triggered {edit_loads} Catalog::load calls"
    );

    // 4. Bulk remote CRDT updates projected to disk (exercises persist_note_room path)
    drop(local);
    {
        let mut store = CheckpointStore::open(&db)?;
        let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        for entry in catalog.entries() {
            let room = format!("note/{}", entry.document);
            let checkpoint = store.load(&room)?;
            checkpoint
                .document
                .get_text("content")
                .insert(0, "Remote prefix\n")?;
            checkpoint.document.commit();
            store.save(&room, &checkpoint)?;
        }
    }
    let before = perf_counters::snapshot();
    let local = LocalNotes::open_with_folder(
        db.to_string_lossy().into_owned(),
        folder.to_string_lossy().into_owned(),
    )?;
    let project_loads = perf_counters::snapshot().since(before).notes;
    assert!(
        project_loads <= 25,
        "O(N^2) regression: projecting {N} remote note updates triggered {project_loads} Catalog::load calls"
    );
    drop(local);
    Ok(())
}

/// Ensures asset reconciliation (bulk import, idle, bulk delete) scales sublinearly
/// in `AssetsCatalog::load` calls instead of reloading per asset.
#[test]
fn reconcile_assets_catalog_loads_scale_sublinearly() -> Result<()> {
    let _guard = lock_counters();
    let dir = tempdir()?;
    let db = dir.path().join("workspace.sqlite");
    let folder = dir.path().join("notes");
    fs::create_dir_all(&folder)?;

    const N: usize = 160;
    for i in 0..N {
        fs::write(
            folder.join(format!("asset-{i:04}.bin")),
            format!("payload-{i}"),
        )?;
    }

    let before = perf_counters::snapshot();
    let local = LocalNotes::open_with_folder(
        db.to_string_lossy().into_owned(),
        folder.to_string_lossy().into_owned(),
    )?;
    let import_loads = perf_counters::snapshot().since(before).assets;
    assert!(
        import_loads <= 20,
        "O(N^2) regression: importing {N} assets triggered {import_loads} AssetsCatalog::load calls"
    );

    let before = perf_counters::snapshot();
    let changed = local.reconcile_folder()?;
    let idle_loads = perf_counters::snapshot().since(before).assets;
    assert!(!changed);
    assert!(
        idle_loads <= 20,
        "O(N^2) regression: idle reconcile of {N} assets triggered {idle_loads} AssetsCatalog::load calls"
    );

    for i in 0..N {
        fs::remove_file(folder.join(format!("asset-{i:04}.bin")))?;
    }
    let before = perf_counters::snapshot();
    let changed = local.reconcile_folder()?;
    let delete_loads = perf_counters::snapshot().since(before).assets;
    assert!(changed);
    assert!(
        delete_loads <= 20,
        "O(N^2) regression: deleting {N} assets triggered {delete_loads} AssetsCatalog::load calls"
    );
    Ok(())
}

/// Ensures settings reconciliation (bulk import, idle, bulk delete) scales sublinearly
/// in `SettingsCatalog::load` calls instead of reloading per `.settings.json`.
#[test]
fn reconcile_settings_catalog_loads_scale_sublinearly() -> Result<()> {
    let _guard = lock_counters();
    let dir = tempdir()?;
    let db = dir.path().join("workspace.sqlite");
    let folder = dir.path().join("notes");
    fs::create_dir_all(&folder)?;

    const N: usize = 100;
    for i in 0..N {
        let sub = folder.join(format!("dir-{i:03}"));
        fs::create_dir_all(&sub)?;
        fs::write(
            sub.join(".settings.json"),
            format!(r#"{{"appearanceFont":"serif","index":{i}}}"#),
        )?;
    }

    let before = perf_counters::snapshot();
    let local = LocalNotes::open_with_folder(
        db.to_string_lossy().into_owned(),
        folder.to_string_lossy().into_owned(),
    )?;
    let import_loads = perf_counters::snapshot().since(before).settings;
    assert!(
        import_loads <= 20,
        "O(N^2) regression: importing {N} settings files triggered {import_loads} SettingsCatalog::load calls"
    );

    let before = perf_counters::snapshot();
    let changed = local.reconcile_folder()?;
    let idle_loads = perf_counters::snapshot().since(before).settings;
    assert!(!changed);
    assert!(
        idle_loads <= 20,
        "O(N^2) regression: idle reconcile of {N} settings files triggered {idle_loads} SettingsCatalog::load calls"
    );

    for i in 0..N {
        fs::remove_file(folder.join(format!("dir-{i:03}/.settings.json")))?;
    }
    let before = perf_counters::snapshot();
    let changed = local.reconcile_folder()?;
    let delete_loads = perf_counters::snapshot().since(before).settings;
    assert!(changed);
    assert!(
        delete_loads <= 20,
        "O(N^2) regression: deleting {N} settings files triggered {delete_loads} SettingsCatalog::load calls"
    );
    Ok(())
}

/// Ensures interactive read APIs decode each catalog at most once regardless of workspace size.
#[test]
fn read_apis_decode_catalog_at_most_once() -> Result<()> {
    let _guard = lock_counters();
    let dir = tempdir()?;
    let db = dir.path().join("workspace.sqlite");
    let folder = dir.path().join("notes");
    fs::create_dir_all(&folder)?;

    for i in 0..100 {
        fs::write(folder.join(format!("n-{i:03}.md")), format!("# Note {i}\n"))?;
    }
    for i in 0..30 {
        fs::write(folder.join(format!("a-{i:03}.bin")), [i as u8; 8])?;
    }
    fs::write(
        folder.join(".settings.json"),
        r#"{"appearanceFont":"serif"}"#,
    )?;

    let local = LocalNotes::open_with_folder(
        db.to_string_lossy().into_owned(),
        folder.to_string_lossy().into_owned(),
    )?;

    let before = perf_counters::snapshot();
    let notes = local.notes()?;
    let delta = perf_counters::snapshot().since(before);
    assert_eq!(notes.len(), 100);
    assert!(
        delta.notes <= 1,
        "notes() decoded catalog {} times",
        delta.notes
    );

    let before = perf_counters::snapshot();
    let assets = local.list_assets()?;
    let delta = perf_counters::snapshot().since(before);
    assert_eq!(assets.len(), 30);
    assert!(
        delta.assets <= 1,
        "assets() decoded assets catalog {} times",
        delta.assets
    );

    let before = perf_counters::snapshot();
    let settings = local.path_settings()?;
    let delta = perf_counters::snapshot().since(before);
    assert_eq!(settings.len(), 1);
    assert!(
        delta.settings <= 1,
        "path_settings() decoded settings catalog {} times",
        delta.settings
    );

    let before = perf_counters::snapshot();
    let _ = local.sync_snapshot();
    let delta = perf_counters::snapshot().since(before);
    assert!(
        delta.notes == 0 && delta.assets == 0 && delta.settings == 0,
        "sync_snapshot() should not decode catalogs synchronously: {delta:?}"
    );
    Ok(())
}

/// Ensures `save_note` and batched `apply_workspace_changes` decode the catalog at most once.
#[test]
fn save_note_decodes_catalog_at_most_once() -> Result<()> {
    let _guard = lock_counters();
    let dir = tempdir()?;
    let db = dir.path().join("workspace.sqlite");
    let folder = dir.path().join("notes");
    fs::create_dir_all(&folder)?;

    for i in 0..50 {
        fs::write(folder.join(format!("n-{i:03}.md")), format!("# Note {i}\n"))?;
    }

    let local = LocalNotes::open_with_folder(
        db.to_string_lossy().into_owned(),
        folder.to_string_lossy().into_owned(),
    )?;

    // Single edit on existing note
    let before = perf_counters::snapshot();
    local.save_note("n-000.md".to_owned(), "# Note 0\nUpdated body\n".to_owned())?;
    let delta = perf_counters::snapshot().since(before);
    assert!(
        delta.notes <= 1,
        "save_note() on existing note decoded catalog {} times",
        delta.notes
    );

    // Single create of new note
    let before = perf_counters::snapshot();
    local.save_note("fresh.md".to_owned(), "# Fresh\nNew body\n".to_owned())?;
    let delta = perf_counters::snapshot().since(before);
    assert!(
        delta.notes <= 1,
        "save_note() on new note decoded catalog {} times",
        delta.notes
    );

    // Batch writes + deletes via apply_workspace_changes
    let writes = (0..10)
        .map(|i| notes_peer::PeerNoteWrite {
            path: format!("batch-{i:02}.md"),
            markdown: format!("# Batch {i}\n"),
        })
        .collect();
    let deletes = (1..=5).map(|i| format!("n-{i:03}.md")).collect();
    let before = perf_counters::snapshot();
    local.apply_workspace_changes(writes, deletes)?;
    let delta = perf_counters::snapshot().since(before);
    assert!(
        delta.notes <= 1,
        "apply_workspace_changes() decoded catalog {} times",
        delta.notes
    );
    Ok(())
}

/// Ensures a second `reconcile_folder()` pass is strictly idempotent across notes, assets,
/// and pretty/compact `.settings.json` files (never rewrites or touches disk, preventing watcher loops).
#[test]
fn reconcile_is_strictly_idempotent_across_all_file_types() -> Result<()> {
    let _guard = lock_counters();
    let dir = tempdir()?;
    let db = dir.path().join("workspace.sqlite");
    let folder = dir.path().join("notes");
    fs::create_dir_all(folder.join("sub"))?;

    let tracked_files = [
        folder.join("home.md"),
        folder.join("sub/note.md"),
        folder.join("photo.bin"),
        folder.join("empty.bin"),
        folder.join(".settings.json"),
        folder.join("sub/.settings.json"),
    ];

    fs::write(&tracked_files[0], "# Home\nWelcome.\n")?;
    fs::write(&tracked_files[1], "# Nested\nDetails.\n")?;
    fs::write(&tracked_files[2], b"\x89PNG\r\n\x1a\nbinary-payload")?;
    fs::write(&tracked_files[3], b"")?;
    fs::write(&tracked_files[4], r#"{"appearanceFont":"serif"}"#)?; // compact JSON
    fs::write(
        &tracked_files[5],
        "{\n  \"appearanceFont\": \"mono\"\n}\n", // pretty JSON
    )?;

    let local = LocalNotes::open_with_folder(
        db.to_string_lossy().into_owned(),
        folder.to_string_lossy().into_owned(),
    )?;

    let before_stats: BTreeMap<_, _> = tracked_files
        .iter()
        .map(|p| Ok((p.clone(), file_stat(p)?)))
        .collect::<Result<_>>()?;

    let second_changed = local.reconcile_folder()?;
    assert!(
        !second_changed,
        "second reconcile_folder() must report changed=false across all file types"
    );

    for path in &tracked_files {
        let after = file_stat(path)?;
        assert_eq!(
            after,
            before_stats[path],
            "second reconcile_folder() mutated or rewrote {}",
            path.display()
        );
    }
    Ok(())
}

/// Ensures multi-phase `reconcile_folder()` (notes + assets + settings) yields `LocalNotes.store`
/// across chunks so interactive calls are not blocked for the full pass.
#[test]
fn reconcile_folder_yields_store_mutex_across_all_phases() -> Result<()> {
    let _guard = lock_counters();
    let dir = tempdir()?;
    let db = dir.path().join("workspace.sqlite");
    let folder = dir.path().join("notes");
    fs::create_dir_all(&folder)?;

    for i in 0..200 {
        fs::write(
            folder.join(format!("note-{i:04}.md")),
            format!("# Note {i}\n"),
        )?;
    }
    for i in 0..128 {
        fs::write(folder.join(format!("asset-{i:04}.bin")), [i as u8; 16])?;
    }
    for i in 0..80 {
        let sub = folder.join(format!("s-{i:03}"));
        fs::create_dir_all(&sub)?;
        fs::write(sub.join(".settings.json"), format!(r#"{{"index":{i}}}"#))?;
    }

    let local = Arc::new(LocalNotes::open_with_folder(
        db.to_string_lossy().into_owned(),
        folder.to_string_lossy().into_owned(),
    )?);

    let barrier = Arc::new(Barrier::new(2));
    let bg_local = Arc::clone(&local);
    let bg_barrier = Arc::clone(&barrier);
    let bg = std::thread::spawn(move || {
        bg_barrier.wait();
        bg_local.reconcile_folder().expect("reconcile_folder")
    });

    barrier.wait();
    std::thread::sleep(Duration::from_millis(2));
    let probe_start = Instant::now();
    let _ = local.group_id()?;
    let probe_wait = probe_start.elapsed();

    let changed = bg.join().expect("bg thread");
    assert!(!changed);
    assert!(
        probe_wait < Duration::from_millis(500),
        "concurrent group_id() waited {probe_wait:?} during multi-phase reconcile_folder()"
    );
    Ok(())
}

/// Ensures `mark_note_saved` updates `file_projection.expected_version` so a subsequent
/// `reconcile_folder()` does not falsely report a change.
#[test]
fn mark_note_saved_is_reconcile_clean() -> Result<()> {
    let _guard = lock_counters();
    let dir = tempdir()?;
    let db = dir.path().join("workspace.sqlite");
    let folder = dir.path().join("notes");
    fs::create_dir_all(&folder)?;

    let local = LocalNotes::open_with_folder(
        db.to_string_lossy().into_owned(),
        folder.to_string_lossy().into_owned(),
    )?;
    local.save_note("alpha.md".into(), "# Alpha\nBody\n".into())?;
    local.save_note("beta.md".into(), "# Beta\nBody\n".into())?;

    // Baseline idle reconcile after save_note is clean.
    assert!(!local.reconcile_folder()?);

    // Explicit mark_note_saved (Cmd+S) must keep reconcile_folder() clean.
    local.mark_note_saved("alpha.md".into())?;
    assert!(
        !local.reconcile_folder()?,
        "mark_note_saved() should not dirty reconcile_folder()"
    );
    Ok(())
}

/// Ensures sync progress / note download queries never fall back to O(N) per-note
/// `has_document()` SQLite queries on a 100-note workspace.
#[test]
fn note_download_progress_avoids_per_note_has_document_queries() -> Result<()> {
    let _guard = COUNTER_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let dir = tempdir()?;
    let db = dir.path().join("workspace.sqlite");
    let folder = dir.path().join("notes");
    fs::create_dir_all(&folder)?;

    let local = LocalNotes::open_with_folder(
        db.to_string_lossy().into_owned(),
        folder.to_string_lossy().into_owned(),
    )?;
    for i in 0..100 {
        local.save_note(
            format!("notes/doc-{i:03}.md"),
            format!("# Doc {i}\nBody {i}\n"),
        )?;
    }

    perf_counters::reset_has_document_queries();

    let download = local
        .note_download()?
        .expect("catalog note download counts");
    assert_eq!(download.total, 100);
    assert_eq!(download.received, 100);

    let has_doc_queries = perf_counters::has_document_queries();
    assert_eq!(
        has_doc_queries, 0,
        "note_download() should use batched SQL instead of per-note has_document() queries (got {has_doc_queries})"
    );
    Ok(())
}

/// Ensures plugin mount/path resolution and note action resolution use SQLite `file_catalog()`
/// without decoding `CATALOG_ROOM` Loro snapshots.
#[test]
fn plugin_resolution_and_actions_avoid_catalog_room_loro_decodes() -> Result<()> {
    let _guard = COUNTER_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let dir = tempdir()?;
    let db = dir.path().join("workspace.sqlite");
    let local = LocalNotes::open(db.to_string_lossy().into_owned())?;
    local.save_note("Projects/Alpha.md".into(), "# Alpha\n".into())?;

    let before = perf_counters::snapshot();

    let _mounts = local.workspace_mount_points()?;
    let resolved = local.resolve_path("/projects/alpha".into())?;
    assert!(matches!(
        resolved,
        notes_peer::plugins::typed_ffi::FfiResolvedPath::Loro {
            ref storage_path,
            ..
        } if storage_path == "Projects/Alpha.md"
    ));

    let first = local.invoke_plugin_note_action_internal(
        "/projects/alpha",
        "mosaico",
        "set_enabled",
        serde_json::from_str(r#"{"enabled":true}"#).unwrap(),
        "pablo".into(),
        "human".into(),
        None,
    )?;
    assert!(first.did_mutate);
    assert_eq!(first.updated_properties.len(), 1);
    assert_eq!(
        first.updated_properties[0].storage_path,
        "Projects/Alpha.md"
    );
    assert_eq!(first.updated_properties[0].key, "mosaico");
    assert_eq!(first.updated_properties[0].value, "true");
    assert_eq!(
        first.updated_properties[0].property_type,
        notes_peer::FfiPropertyType::Boolean
    );

    // Repeating identical write suppresses mutation and leaves updated_properties empty.
    let second = local.invoke_plugin_note_action_internal(
        "/projects/alpha",
        "mosaico",
        "set_enabled",
        serde_json::from_str(r#"{"enabled":true}"#).unwrap(),
        "pablo".into(),
        "human".into(),
        None,
    )?;
    assert!(!second.did_mutate);
    assert!(second.updated_properties.is_empty());

    let all_props = local.read_all_plugin_note_properties()?;
    assert_eq!(all_props.len(), 1);
    assert_eq!(all_props[0].storage_path, "Projects/Alpha.md");
    assert_eq!(all_props[0].value, "true");

    let delta = perf_counters::snapshot().since(before);
    assert_eq!(
        delta.notes, 0,
        "plugin resolution, note actions, and property reads must not decode CATALOG_ROOM (got {} loads)",
        delta.notes
    );
    Ok(())
}

/// Ensures read-only note markdown paths read from `search_note.markdown` with zero LoroDoc decodes,
/// including after rebuilding a stale search index on open.
#[test]
fn read_note_markdown_paths_avoid_loro_decodes() -> Result<()> {
    let _guard = lock_counters();
    let dir = tempdir()?;
    let db = dir.path().join("workspace.sqlite");
    let local = LocalNotes::open(db.to_string_lossy().into_owned())?;
    local.save_note(
        "Projects/Alpha.md".into(),
        "# Alpha\n\nSee [Beta](Beta.md).\n".into(),
    )?;
    local.save_note("Projects/Beta.md".into(), "# Beta\n\nBody text.\n".into())?;
    local.save_note(
        "views/board.md".into(),
        "---\nviews:\n  - name: Board\n---\n# Board\n".into(),
    )?;

    // 1. Read paths on a warm index must perform zero note LoroDoc decodes.
    {
        let mut store = CheckpointStore::open(&db)?;
        let catalog = store.file_catalog()?;
        let rooms: Vec<String> = catalog.active().map(|n| n.room.clone()).collect();
        let room_refs: Vec<&str> = rooms.iter().map(String::as_str).collect();
        assert_eq!(rooms.len(), 3);

        perf_counters::reset_note_room_loads();

        // Single-room markdown read.
        for note in catalog.active() {
            let md = store
                .read_note_markdown(&note.room)?
                .expect("indexed note markdown");
            assert!(!md.is_empty());
        }

        // Batch markdown read.
        let batch = store.read_notes_markdown_for_rooms(&room_refs)?;
        assert_eq!(batch.len(), 3);
        let alpha = batch
            .values()
            .find(|c| c.path == "Projects/Alpha.md")
            .expect("alpha in batch");
        assert_eq!(alpha.markdown, "# Alpha\n\nSee [Beta](Beta.md).\n");

        // View definition read.
        let view = store
            .read_view_definition(&catalog, "/views/board")?
            .expect("view definition");
        assert!(view.text.contains("name: Board"));

        // Reader transaction read.
        let mut reader = notes_peer::checkpoint::CheckpointReader::open(&db)?;
        reader.with_read_transaction(|tx| {
            let indexed = tx
                .read_indexed_note_content(&alpha.room)?
                .expect("alpha indexed in tx");
            assert_eq!(indexed.markdown, "# Alpha\n\nSee [Beta](Beta.md).\n");
            Ok(())
        })?;

        assert_eq!(
            perf_counters::note_room_loads(),
            0,
            "CheckpointStore/CheckpointReadTx markdown reads must not decode LoroDoc"
        );
    }

    // 2. LocalNotes::solely_linked_notes reads markdown via search_note with zero LoroDoc decodes.
    perf_counters::reset_note_room_loads();
    let solely = local.solely_linked_notes("Projects/Alpha.md".into())?;
    assert_eq!(solely, vec!["Projects/Beta.md".to_owned()]);
    assert_eq!(
        perf_counters::note_room_loads(),
        0,
        "LocalNotes::solely_linked_notes must not decode note LoroDocs"
    );

    // 3. Simulate a pre-v13 DB by downgrading search-index-version, then reopen and verify rebuild + zero-decode reads.
    drop(local);
    {
        let conn = rusqlite::Connection::open(&db)?;
        conn.execute(
            "UPDATE peer_setting SET value = ?1 WHERE name = ?2",
            rusqlite::params![b"12".as_slice(), "search-index-version"],
        )?;
    }
    let mut reopened = CheckpointStore::open(&db)?;
    reopened.ensure_search_index_populated()?;
    let catalog = reopened.file_catalog()?;
    perf_counters::reset_note_room_loads();
    for note in catalog.active() {
        let md = reopened
            .read_note_markdown(&note.room)?
            .expect("rebuilt note markdown");
        assert!(!md.is_empty());
    }
    assert_eq!(
        perf_counters::note_room_loads(),
        0,
        "reads after search_note v13 rebuild must not decode LoroDoc"
    );
    Ok(())
}

/// Ensures `LocalNotes::local_editor_snapshot()`, `LocalNotes::notes()`, and
/// `LocalNotes::notes_for_search_request()` perform zero `LoroDoc` snapshot decodes for indexed
/// notes, even when `room_checkpoint.snapshot` blobs are corrupted after indexing.
#[test]
fn workspace_snapshots_avoid_loro_decodes_and_match_direct_loro_metadata() -> Result<()> {
    let _guard = lock_counters();
    let dir = tempdir()?;
    let db = dir.path().join("workspace.sqlite");
    let local = LocalNotes::open(db.to_string_lossy().into_owned())?;

    local.save_note(
        "Projects/Alpha.md".into(),
        "---\nstatus: in-progress\n---\n# Alpha\n\nBody text.\n".into(),
    )?;
    local.save_note_with_agent_session(
        "Projects/Beta.md".into(),
        "---\nstatus: planning\n---\n# Beta\n\nAgent edit.\n".into(),
        "sess-1".into(),
        Some("Wave A.2".into()),
    )?;

    // Capture expected values directly from LoroDoc checkpoints BEFORE corrupting snapshots.
    let expected_by_path: BTreeMap<String, _> = {
        let mut store = CheckpointStore::open(&db)?;
        let catalog = store.file_catalog()?;
        let mut out = BTreeMap::new();
        for entry in catalog.active() {
            let cp = store.load(&entry.room)?;
            let doc = &cp.document;
            let markdown = doc.get_text("content").to_string();
            let meta = notes_peer::history::extract_note_metadata_with_local_npub(
                doc,
                store.author(),
                None,
                None,
                None,
            );
            let vv = notes_peer::history::content_oplog_vv(doc);
            out.insert(entry.path.as_str().to_owned(), (markdown, meta, vv));
        }
        out
    };
    assert_eq!(expected_by_path.len(), 2);

    // Baseline snapshot before corruption (to capture exact remote_version, edit_base, properties).
    let baseline_snapshot = local.local_editor_snapshot()?;
    let baseline_by_path: BTreeMap<String, _> = baseline_snapshot
        .notes
        .into_iter()
        .map(|n| (n.path.clone(), n))
        .collect();
    for (path, (expected_md, expected_meta, _)) in &expected_by_path {
        let note = &baseline_by_path[path];
        assert_eq!(&note.markdown, expected_md);
        assert_eq!(note.created_at_ms, expected_meta.created_at_ms);
        assert_eq!(note.updated_at_ms, expected_meta.updated_at_ms);
        assert_eq!(note.created_by_id, expected_meta.created_by_id);
        assert_eq!(note.created_by_name, expected_meta.created_by_name);
        assert_eq!(note.updated_by_id, expected_meta.updated_by_id);
        assert_eq!(note.updated_by_name, expected_meta.updated_by_name);
    }
    assert_eq!(
        baseline_by_path["Projects/Beta.md"]
            .updated_by_name
            .as_deref(),
        Some("Agent · Wave A.2")
    );
    assert_eq!(
        baseline_by_path["Projects/Alpha.md"].resolved_properties["status"].raw,
        "in-progress"
    );

    // Corrupt every note room's LoroDoc snapshot in SQLite so any `store.load("note/...")` fails.
    {
        let conn = rusqlite::Connection::open(&db)?;
        let updated = conn.execute(
            "UPDATE room_checkpoint SET snapshot = X'DEADBEEF' WHERE room LIKE 'note/%'",
            [],
        )?;
        assert_eq!(updated, 2);
    }

    // 1. local_editor_snapshot() must succeed with zero LoroDoc note loads and exact field parity.
    perf_counters::reset_note_room_loads();
    let after_corrupt_snapshot = local.local_editor_snapshot()?;
    assert_eq!(
        perf_counters::note_room_loads(),
        0,
        "local_editor_snapshot() must perform zero note LoroDoc decodes"
    );
    assert_eq!(after_corrupt_snapshot.notes.len(), 2);
    for note in &after_corrupt_snapshot.notes {
        let expected = &baseline_by_path[&note.path];
        assert_eq!(note.markdown, expected.markdown);
        assert_eq!(note.created_at_ms, expected.created_at_ms);
        assert_eq!(note.updated_at_ms, expected.updated_at_ms);
        assert_eq!(note.created_by_id, expected.created_by_id);
        assert_eq!(note.created_by_name, expected.created_by_name);
        assert_eq!(note.updated_by_id, expected.updated_by_id);
        assert_eq!(note.updated_by_name, expected.updated_by_name);
        assert_eq!(note.remote_version, expected.remote_version);
        assert_eq!(note.content_hash, expected.content_hash);
        assert_eq!(note.edit_base, expected.edit_base);
        assert_eq!(note.resolved_properties, expected.resolved_properties);
    }

    // 2. notes() must succeed with zero LoroDoc note loads and exact field parity.
    perf_counters::reset_note_room_loads();
    let after_corrupt_notes = local.notes()?;
    assert_eq!(
        perf_counters::note_room_loads(),
        0,
        "notes() must perform zero note LoroDoc decodes"
    );
    assert_eq!(after_corrupt_notes.len(), 2);
    for note in &after_corrupt_notes {
        let expected = &baseline_by_path[&note.path];
        assert_eq!(note.markdown, expected.markdown);
        assert_eq!(note.created_at_ms, expected.created_at_ms);
        assert_eq!(note.updated_at_ms, expected.updated_at_ms);
        assert_eq!(note.created_by_id, expected.created_by_id);
        assert_eq!(note.created_by_name, expected.created_by_name);
        assert_eq!(note.updated_by_id, expected.updated_by_id);
        assert_eq!(note.updated_by_name, expected.updated_by_name);
        assert_eq!(note.remote_version, expected.remote_version);
        assert_eq!(note.edit_base, expected.edit_base);
        assert_eq!(note.resolved_properties, expected.resolved_properties);
    }

    // 3. notes_for_search_request(None) must succeed with zero LoroDoc note loads.
    perf_counters::reset_note_room_loads();
    let search_snapshot = local.notes_for_search_request(None)?;
    assert_eq!(
        perf_counters::note_room_loads(),
        0,
        "notes_for_search_request() must perform zero note LoroDoc decodes"
    );
    assert_eq!(search_snapshot.notes.len(), 2);
    for note in &search_snapshot.notes {
        let expected = &baseline_by_path[&note.path];
        assert_eq!(note.markdown, expected.markdown);
        assert_eq!(note.created_at_ms, expected.created_at_ms);
        assert_eq!(note.updated_at_ms, expected.updated_at_ms);
        assert_eq!(note.properties, expected.resolved_properties);
    }

    // 4. Canonical Rust ViewEngine (evaluate_view & evaluate_search_request) must perform zero LoroDoc decodes.
    perf_counters::reset_note_room_loads();
    let eval_result =
        local.evaluate_search_request(notes_peer::view_engine::SearchEvaluateRequest {
            view_json: Some(serde_json::json!({"viewAs": "notes"})),
            ..Default::default()
        })?;
    assert_eq!(
        perf_counters::note_room_loads(),
        0,
        "evaluate_search_request() must perform zero note LoroDoc decodes"
    );
    assert_eq!(eval_result.evaluation.entries.len(), 2);

    perf_counters::reset_note_room_loads();
    let ffi_view =
        notes_peer::view_engine::parse_inline_view_block(r#"{"viewAs":"notes"}"#.to_owned(), true)?;
    let ffi_eval = local.evaluate_view(
        ffi_view,
        notes_peer::view_engine::FfiViewEvalOptions {
            uses_sort: true,
            ..Default::default()
        },
    )?;
    assert_eq!(
        perf_counters::note_room_loads(),
        0,
        "evaluate_view() must perform zero note LoroDoc decodes"
    );
    assert_eq!(ffi_eval.entries.len(), 2);

    // 5. evaluate_view_at_path() with candidate_path = "__resolve_only__" resolves the view
    //    without loading any vault notes (0 LoroDoc decodes, empty results).
    local.save_note(
        "views/all.md".to_owned(),
        "---\ntype: view\n---\n# All Notes\n\n```spiti-view\n{\"viewAs\":\"notes\"}\n```\n"
            .to_owned(),
    )?;
    perf_counters::reset_note_room_loads();
    let resolve_only = local.evaluate_view_at_path(
        "views/all.md".to_owned(),
        notes_peer::view_engine::FfiViewEvalOptions {
            candidate_path: Some("__resolve_only__".to_owned()),
            uses_sort: true,
            ..Default::default()
        },
    )?;
    assert_eq!(
        perf_counters::note_room_loads(),
        0,
        "evaluate_view_at_path(__resolve_only__) must perform zero note LoroDoc decodes"
    );
    assert_eq!(resolve_only.resolved_view.id, "views/all.md");
    assert!(resolve_only.result.entries.is_empty());
    assert!(resolve_only.result.execution_error.is_none());
    Ok(())
}
