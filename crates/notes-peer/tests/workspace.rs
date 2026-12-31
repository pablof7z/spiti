use anyhow::Result;
use loro::{ExportMode, LoroDoc};
use notes_peer::{
    LocalNotes,
    checkpoint::CheckpointStore,
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::WorkspacePath,
};
use uuid::Uuid;

#[test]
fn offline_siblings_get_distinct_paths_and_preserve_option_a() -> Result<()> {
    let path = WorkspacePath::parse("Trips/project1.md")?;
    let first = path.child("Budget", Uuid::new_v4())?;
    let second = path.child("Budget", Uuid::new_v4())?;
    assert!(first.as_str().starts_with("Trips/project1/budget-"));
    assert_ne!(first, second);
    let sibling = WorkspacePath::parse("Trips.md")?.child("Budget", Uuid::new_v4())?;
    assert!(sibling.as_str().starts_with("Trips/budget-"));
    Ok(())
}

#[test]
fn rejects_unsafe_or_unportable_paths() {
    for unsafe_path in [
        "/home.md",
        "folder/../secret.md",
        "folder\\secret.md",
        ".household.json",
        "folder//note.md",
        "folder/CON.md",
        "folder/ trailing .md ",
        "folder/cafe\u{301}.md",
    ] {
        assert!(WorkspacePath::parse(unsafe_path).is_err(), "{unsafe_path}");
    }
}

#[test]
fn deletion_survives_stale_catalog_import_and_recreation_uses_fresh_identity() -> Result<()> {
    let workspace = LoroDoc::new();
    let path = WorkspacePath::parse("Trips/budget.md")?;
    let original = Uuid::new_v4();
    Catalog::load(&workspace)?.insert(&workspace, original, &path)?;
    let snapshot = workspace.export(ExportMode::Snapshot)?;
    Catalog::load(&workspace)?.delete(&workspace, original)?;
    let replacement = Uuid::new_v4();
    Catalog::load(&workspace)?.insert(&workspace, replacement, &path)?;
    workspace.import(&snapshot)?;
    let live: Vec<_> = Catalog::load(&workspace)?.entries().collect();
    assert_eq!(live.len(), 1);
    assert_eq!(live[0].document, replacement);
    Ok(())
}

#[test]
fn soft_deleted_note_keeps_its_document_after_reopen() -> Result<()> {
    let temp = tempfile::tempdir()?;
    let path = temp.path().join("workspace.sqlite");
    let database = path.to_string_lossy().into_owned();
    {
        let notes = LocalNotes::open(database.clone())?;
        notes.save_note("plan.md".into(), "# Plan\nKeep this text.".into())?;
        notes.save_note("plan/child.md".into(), "# Child".into())?;
        notes.apply_workspace_changes(Vec::new(), vec!["plan.md".into()])?;
    }

    let notes = LocalNotes::open(database)?;
    let visible = notes.notes()?;
    assert_eq!(visible.len(), 1);
    assert_eq!(visible[0].path, "plan/child.md");

    let store = CheckpointStore::open(&path)?;
    let checkpoint = store.load(CATALOG_ROOM)?;
    let catalog = Catalog::load(&checkpoint.document)?;
    let deleted = catalog
        .tombstoned_entries()
        .next()
        .expect("deleted note exists");
    assert_eq!(deleted.path.as_str(), "plan.md");
    let original = store.load(&format!("note/{}", deleted.document))?;
    assert_eq!(
        original.document.get_text("content").to_string(),
        "# Plan\nKeep this text."
    );
    Ok(())
}

#[tokio::test]
async fn stale_editor_edits_preserve_peer_insertions_and_delete_only_the_observed_text()
-> Result<()> {
    let directory = tempfile::tempdir()?;
    let cli = LocalNotes::open(
        directory
            .path()
            .join("cli.sqlite")
            .to_string_lossy()
            .into_owned(),
    )?;
    let editor = LocalNotes::open(
        directory
            .path()
            .join("editor.sqlite")
            .to_string_lossy()
            .into_owned(),
    )?;
    cli.create_group("Editor concurrency".into(), "CLI".into(), true)?;
    for path in ["disjoint.md", "interior.md", "clear.md"] {
        cli.save_note(
            path.into(),
            "Alpha old-span Omega\n\nSecond paragraph.".into(),
        )?;
    }
    cli.start_sync().await?;
    editor
        .enroll(cli.issue_invite("Editor".into())?, true)
        .await?;
    editor.synchronize().await?;
    let mut cases = Vec::new();
    for (path, draft, expected) in [
        (
            "disjoint.md",
            "Alpha old-span Omega\n\nSecond paragraph. Typed.",
            "Alpha old-span Omega [burst]\n\nSecond paragraph. Typed.",
        ),
        (
            "interior.md",
            "Alpha Omega\n\nSecond paragraph.",
            "Alpha Omega [burst]\n\nSecond paragraph.",
        ),
        ("clear.md", "", " [burst]"),
    ] {
        let baseline = editor.note_edit_snapshot(path.into())?;
        cli.save_note_with_agent_session(
            path.into(),
            "Alpha old-span Omega [burst]\n\nSecond paragraph.".into(),
            "paired-test".into(),
            Some("Disposable CLI peer".into()),
        )?;
        cases.push((path, baseline, draft, expected));
    }
    // Force the CLI writes into the editor's local checkpoint after the UI
    // captured its baseline, but before any local editor save.
    editor.synchronize().await?;
    for (path, baseline, draft, expected) in &cases {
        assert!(
            editor
                .note_edit_snapshot((*path).into())?
                .markdown
                .contains("[burst]")
        );
        let saved = editor
            .apply_note_edit((*path).into(), baseline.clone(), (*draft).into())?
            .snapshot;
        assert_eq!(&saved.markdown, expected, "{path}");
    }
    editor.synchronize().await?;
    let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(8);
    loop {
        if cases.iter().all(|(path, _, _, expected)| {
            cli.note_edit_snapshot((*path).into())
                .is_ok_and(|note| &note.markdown == expected)
        }) {
            break;
        }
        anyhow::ensure!(
            tokio::time::Instant::now() < deadline,
            "CLI peer did not converge"
        );
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    editor.pause().await;
    cli.pause().await;
    Ok(())
}

#[test]
fn loro_draft_stays_hidden_from_discovery_and_disk_until_published_with_slug_rename() -> Result<()>
{
    let dir = tempfile::tempdir()?;
    let folder = dir.path().join("folder");
    std::fs::create_dir_all(&folder)?;
    let notes = LocalNotes::open_with_folder(
        dir.path().join("notes.db").to_string_lossy().into_owned(),
        folder.to_string_lossy().into_owned(),
    )?;

    // Existing nested child note must not be affected by an unpublished sibling draft.
    notes.save_note("projects/index.md".into(), "# Projects\n".into())?;

    let draft = notes.create_draft(
        "".into(),
        Some("projects.md".into()),
        "note".into(),
        "# My AI psychosis\n".into(),
    )?;
    assert!(draft.is_draft);
    assert!(draft.note_id.is_empty());
    assert_eq!(draft.path, "projects.md");
    assert!(
        !folder.join("projects.md").exists(),
        "unpublished draft must not be projected to disk"
    );
    assert!(
        !notes.notes()?.iter().any(|n| n.path == "projects.md"),
        "unpublished draft must be excluded from published notes()"
    );
    let snap = notes.local_editor_snapshot()?;
    assert!(
        snap.notes
            .iter()
            .any(|n| n.path == "projects.md" && n.is_draft),
        "unpublished draft must be present in local_editor_snapshot()"
    );
    assert!(
        !snap
            .visibility
            .active_paths
            .iter()
            .any(|p| p == "projects.md"),
        "unpublished draft must be excluded from visibility.active_paths"
    );

    // Editing via apply_note_edit and save_note keeps the draft off disk.
    let edit_snap = notes.note_edit_snapshot("projects.md".into())?;
    let edited = notes.apply_note_edit(
        "projects.md".into(),
        edit_snap,
        "# My AI psychosis\n\nWe all take\n".into(),
    )?;
    assert_eq!(
        edited.snapshot.markdown,
        "# My AI psychosis\n\nWe all take\n"
    );
    assert!(!folder.join("projects.md").exists());

    // Publish with a preferred slug: creates a real Loro note with a fresh UUID, removes the local draft, projects to disk.
    let published = notes.publish_draft("projects.md".into(), Some("my-ai-psychosis".into()))?;
    assert!(!published.note.is_draft);
    assert!(Uuid::parse_str(&published.note.note_id).is_ok());
    assert_eq!(published.note.path, "my-ai-psychosis.md");
    assert!(
        !notes
            .local_editor_snapshot()?
            .notes
            .iter()
            .any(|n| n.path == "projects.md" && n.is_draft),
        "published draft must be removed from local_drafts"
    );
    assert!(
        published
            .visibility
            .active_paths
            .iter()
            .any(|p| p == "my-ai-psychosis.md")
    );
    assert!(folder.join("my-ai-psychosis.md").exists());
    assert!(!folder.join("projects.md").exists());
    assert!(
        notes
            .notes()?
            .iter()
            .any(|n| n.path == "my-ai-psychosis.md" && !n.is_draft)
    );
    Ok(())
}

#[test]
fn abandoned_loro_draft_is_deleted_cleanly_via_delete_notes_with_assets() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let notes = LocalNotes::open(dir.path().join("notes.db").to_string_lossy().into_owned())?;
    let draft = notes.create_draft("".into(), None, "note".into(), "# Temp\n".into())?;
    assert!(draft.is_draft);
    assert!(
        notes
            .local_editor_snapshot()?
            .notes
            .iter()
            .any(|n| n.path == draft.path && n.is_draft)
    );
    notes.delete_notes_with_assets(vec![draft.path.clone()])?;
    assert!(
        !notes
            .local_editor_snapshot()?
            .notes
            .iter()
            .any(|n| n.path == draft.path)
    );
    Ok(())
}

#[test]
fn adv_repro_1a_draft_leaks_into_search_view_definition() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let notes = LocalNotes::open(dir.path().join("notes.db").to_string_lossy().into_owned())?;
    let draft = notes.create_draft(
        "views".into(),
        Some("views/secret.md".into()),
        "secret".into(),
        "---\ntype: view\n---\n# Unpublished draft view\n".into(),
    )?;
    assert!(draft.is_draft);

    let err = match notes.notes_for_search_request(Some("/views/secret")) {
        Ok(_) => {
            panic!("unpublished draft view must not be resolvable by notes_for_search_request")
        }
        Err(err) => err,
    };
    assert!(
        err.to_string().contains("/views/secret"),
        "unexpected error: {err}"
    );
    Ok(())
}

#[test]
fn adv_repro_2a_publish_draft_on_published_note_renames_and_duplicates_on_disk() -> Result<()> {
    use notes_peer::{folder::FolderProjection, markdown::MarkdownRoot};
    use std::sync::{Arc, Mutex};

    let dir = tempfile::tempdir()?;
    let folder_dir = dir.path().join("folder");
    std::fs::create_dir_all(&folder_dir)?;
    let store = Arc::new(Mutex::new(CheckpointStore::open(
        &dir.path().join("notes.db"),
    )?));
    let root = Arc::new(MarkdownRoot::open(&folder_dir)?);
    let notes = LocalNotes::from_store_with_folder(Arc::clone(&store), Some(Arc::clone(&root)))?;

    notes.save_note("inbox/alpha.md".into(), "# Alpha\n".into())?;
    assert!(folder_dir.join("inbox/alpha.md").exists());

    let res = notes.publish_draft("inbox/alpha.md".into(), Some("renamed".into()));
    if let Ok(published) = &res {
        let old_exists_before_reconcile = folder_dir.join("inbox/alpha.md").exists();
        let new_exists_before_reconcile = folder_dir.join("inbox/renamed.md").exists();
        {
            let mut guard = store.lock().unwrap();
            FolderProjection::new(&mut guard, &root).reconcile_notes()?;
        }
        let all_paths: Vec<String> = notes.notes()?.into_iter().map(|n| n.path).collect();
        panic!(
            "publish_draft ACCEPTED an already-published note: renamed to {:?}, old_on_disk={}, new_on_disk={}, notes_after_reconcile={:?}",
            published.note.path,
            old_exists_before_reconcile,
            new_exists_before_reconcile,
            all_paths
        );
    }
    Ok(())
}

#[test]
fn adv_repro_2b_publish_draft_hijacks_colliding_published_note() -> Result<()> {
    use std::sync::{Arc, Mutex};

    let dir = tempfile::tempdir()?;
    let store = Arc::new(Mutex::new(CheckpointStore::open(
        &dir.path().join("notes.db"),
    )?));
    let notes = LocalNotes::from_store(Arc::clone(&store))?;

    let _draft = notes.create_draft(
        "inbox".into(),
        Some("inbox/meeting.md".into()),
        "meeting".into(),
        "# My Draft\n".into(),
    )?;

    // Simulate concurrent sync or CLI write inserting a published note at the same path.
    let pub_id = Uuid::new_v4();
    {
        let mut guard = store.lock().unwrap();
        let cat_doc = guard.load(CATALOG_ROOM)?;
        let cat = Catalog::load(&cat_doc.document)?;
        cat.insert(
            &cat_doc.document,
            pub_id,
            &WorkspacePath::parse("inbox/meeting.md")?,
        )?;
        let pub_room = format!("note/{pub_id}");
        let pub_cp = guard.load(&pub_room)?;
        notes_peer::workspace::write_note_content(&pub_cp.document, "# Published Meeting\n")?;
        guard.save_all(&[(CATALOG_ROOM, &cat_doc), (pub_room.as_str(), &pub_cp)])?;
    }

    // Atomic catalog eviction moves the colliding local draft off `inbox/meeting.md`
    // inside the same transaction so it never shadows or collides with the published note.
    let evicted_draft = notes
        .local_editor_snapshot()?
        .notes
        .into_iter()
        .find(|n| n.is_draft)
        .expect("colliding draft must survive atomic eviction");
    assert_ne!(evicted_draft.path, "inbox/meeting.md");
    assert_eq!(evicted_draft.markdown, "# My Draft\n");

    let published = notes.publish_draft(evicted_draft.path, Some("my-draft".into()))?;
    assert_ne!(
        published.note.note_id,
        pub_id.to_string(),
        "publish_draft must not hijack the colliding published note"
    );
    assert_eq!(published.note.path, "inbox/my-draft.md");
    assert_eq!(published.note.markdown, "# My Draft\n");
    let published_meeting = notes
        .notes()?
        .into_iter()
        .find(|n| n.note_id == pub_id.to_string())
        .expect("colliding published note must remain intact");
    assert_eq!(published_meeting.path, "inbox/meeting.md");
    assert_eq!(published_meeting.markdown, "# Published Meeting\n");
    assert!(
        !notes
            .local_editor_snapshot()?
            .notes
            .iter()
            .any(|n| n.is_draft),
        "published draft must be removed from local_drafts"
    );
    Ok(())
}

#[test]
fn adv_repro_3a_deleting_sibling_draft_destroys_published_folder_assets() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let folder_dir = dir.path().join("folder");
    std::fs::create_dir_all(&folder_dir)?;
    let notes = LocalNotes::open_with_folder(
        dir.path().join("notes.db").to_string_lossy().into_owned(),
        folder_dir.to_string_lossy().into_owned(),
    )?;

    notes.save_note("projects/index.md".into(), "# Projects\n".into())?;
    let src_icon = dir.path().join("icon.png");
    std::fs::write(&src_icon, b"\x89PNG-fake-folder-icon")?;
    notes.import_asset_from_file(
        src_icon.to_string_lossy().into_owned(),
        "projects/icon.png".into(),
    )?;
    notes.import_asset_from_file(
        src_icon.to_string_lossy().into_owned(),
        "projects/sub/icon.png".into(),
    )?;
    assert_eq!(notes.list_assets()?.len(), 2);
    assert!(folder_dir.join("projects/icon.png").exists());

    // Create sibling draft at projects.md (the exact scenario from workspace.rs) and abandon it.
    let draft = notes.create_draft(
        "".into(),
        Some("projects.md".into()),
        "note".into(),
        "# Scratch\n".into(),
    )?;
    assert!(draft.is_draft);
    notes.delete_notes_with_assets(vec!["projects.md".into()])?;

    let remaining_assets: Vec<String> = notes.list_assets()?.into_iter().map(|a| a.path).collect();
    assert_eq!(
        remaining_assets.len(),
        2,
        "abandoning draft projects.md DESTROYED published folder assets! remaining_assets={:?}, icon_on_disk={}",
        remaining_assets,
        folder_dir.join("projects/icon.png").exists()
    );
    Ok(())
}

#[test]
fn adv_repro_3b_deleting_colliding_draft_destroys_published_note() -> Result<()> {
    use std::sync::{Arc, Mutex};

    let dir = tempfile::tempdir()?;
    let store = Arc::new(Mutex::new(CheckpointStore::open(
        &dir.path().join("notes.db"),
    )?));
    let notes = LocalNotes::from_store(Arc::clone(&store))?;

    let _draft = notes.create_draft(
        "inbox".into(),
        Some("inbox/note.md".into()),
        "note".into(),
        "# Draft\n".into(),
    )?;

    let pub_id = Uuid::new_v4();
    {
        let mut guard = store.lock().unwrap();
        let cat_doc = guard.load(CATALOG_ROOM)?;
        let cat = Catalog::load(&cat_doc.document)?;
        cat.insert(
            &cat_doc.document,
            pub_id,
            &WorkspacePath::parse("inbox/note.md")?,
        )?;
        let pub_room = format!("note/{pub_id}");
        let pub_cp = guard.load(&pub_room)?;
        notes_peer::workspace::write_note_content(&pub_cp.document, "# Published\n")?;
        guard.save_all(&[(CATALOG_ROOM, &cat_doc), (pub_room.as_str(), &pub_cp)])?;
    }

    notes.discard_draft("inbox/note.md".into())?;
    let published_notes = notes.notes()?;
    assert!(
        published_notes
            .iter()
            .any(|n| n.note_id == pub_id.to_string()),
        "deleting colliding draft DESTROYED published note {pub_id}! remaining published notes={:?}",
        published_notes
            .iter()
            .map(|n| (&n.path, &n.note_id))
            .collect::<Vec<_>>()
    );
    Ok(())
}

#[test]
fn adv_repro_5_undownloaded_remote_draft_collision_breaks_published_note_writes() -> Result<()> {
    use notes_peer::markdown::MarkdownRoot;
    use std::sync::{Arc, Mutex};

    let dir = tempfile::tempdir()?;
    let folder_dir = dir.path().join("folder");
    std::fs::create_dir_all(&folder_dir)?;
    let store = Arc::new(Mutex::new(CheckpointStore::open(
        &dir.path().join("notes.db"),
    )?));
    let root = Arc::new(MarkdownRoot::open(&folder_dir)?);
    let notes = LocalNotes::from_store_with_folder(Arc::clone(&store), Some(root))?;

    notes.save_note("inbox/foo.md".into(), "# Initial\n".into())?;
    assert_eq!(
        std::fs::read_to_string(folder_dir.join("inbox/foo.md"))?,
        "# Initial\n"
    );

    // Simulate an on-disk CATALOG_ROOM snapshot containing an abandoned draft
    // entry in the `drafts` map at the same path; Catalog::load must skip it cleanly.
    let abandoned_draft_id = Uuid::new_v4();
    {
        let mut guard = store.lock().unwrap();
        let cat_doc = guard.load(CATALOG_ROOM)?;
        let key = abandoned_draft_id.to_string();
        cat_doc
            .document
            .get_map("paths")
            .insert(&key, "inbox/foo.md")?;
        cat_doc.document.get_map("drafts").insert(&key, true)?;
        cat_doc.document.commit();
        guard.save(CATALOG_ROOM, &cat_doc)?;
    }

    let cond = notes.save_note_if_unchanged(
        "inbox/foo.md".into(),
        "# Initial\n".into(),
        "# Conditional\n".into(),
    )?;
    let save_res = notes.save_note("inbox/foo.md".into(), "# Updated\n".into());
    let disk_after = std::fs::read_to_string(folder_dir.join("inbox/foo.md"))?;
    let sqlite_after = notes
        .notes()?
        .into_iter()
        .find(|n| n.path == "inbox/foo.md")
        .map(|n| n.markdown);
    assert!(
        cond.saved && save_res.is_ok() && disk_after == "# Updated\n",
        "undownloaded remote draft collision broke published note writes: save_note_if_unchanged.saved={}, save_note={:?}, sqlite_after={:?}, disk_after={:?}",
        cond.saved,
        save_res,
        sqlite_after,
        disk_after
    );
    Ok(())
}

#[test]
fn adv_repro_7a_move_note_tree_collides_with_draft_and_hides_it_from_editor_snapshot() -> Result<()>
{
    let dir = tempfile::tempdir()?;
    let notes = LocalNotes::open(dir.path().join("notes.db").to_string_lossy().into_owned())?;
    notes.save_note("other/plan.md".into(), "# Published plan\n".into())?;
    let draft = notes.create_draft(
        "inbox".into(),
        Some("inbox/plan.md".into()),
        "plan".into(),
        "# My draft\n".into(),
    )?;

    let outcome = notes.move_note_tree("other/plan.md".into(), None, false, "inbox".into())?;
    let snap = notes.local_editor_snapshot()?;
    let draft_still_visible = snap
        .notes
        .iter()
        .any(|n| n.is_draft && n.markdown == draft.markdown && n.path != outcome.primary_new_path);
    assert!(
        draft_still_visible,
        "move_note_tree moved published note to {:?}, colliding with draft and VANISHING it from local_editor_snapshot()! snapshot notes={:?}",
        outcome.primary_new_path,
        snap.notes
            .iter()
            .map(|n| (&n.path, &n.note_id, n.is_draft))
            .collect::<Vec<_>>()
    );
    Ok(())
}

#[test]
fn plugin_sidecar_preserved_across_apply_workspace_changes_and_case_only_renames() -> Result<()> {
    use notes_peer::{
        PeerNoteWrite,
        checkpoint::CheckpointStore,
        plugins::note_data::{PLUGIN_DATA_ROOM, PluginDataCatalog, plugin_data_room},
        workspace::{CATALOG_ROOM, Catalog},
    };
    use rusqlite::Connection;
    use uuid::Uuid;

    let note_id = |db: &std::path::Path, storage_path: &str| -> Result<Uuid> {
        let store = CheckpointStore::open(db)?;
        let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        catalog
            .entries()
            .find(|e| e.path.as_str() == storage_path)
            .map(|e| e.document)
            .ok_or_else(|| anyhow::anyhow!("missing catalog entry {storage_path}"))
    };
    let plugin_room_count = |db: &std::path::Path| -> Result<i64> {
        let conn = Connection::open(db)?;
        Ok(conn.query_row(
            "SELECT COUNT(*) FROM room_checkpoint WHERE room LIKE 'plugin/%'",
            [],
            |r| r.get(0),
        )?)
    };

    let upsert_entry = |db_path: &std::path::Path,
                        storage_path: &str,
                        logical_path: &str,
                        plugin_id: &str,
                        key: &str,
                        value_json: &str|
     -> Result<()> {
        use notes_peer::plugins::note_data::LoroNoteSidecarStore;
        use notes_peer::spiti_extension_core::NoteSidecarStore;
        let id = note_id(db_path, storage_path)?;
        let store = std::sync::Mutex::new(CheckpointStore::open(db_path)?);
        LoroNoteSidecarStore::new(&store, id, logical_path.to_owned())
            .upsert_entry(plugin_id, key, value_json)?;
        Ok(())
    };
    let read_entries = |db_path: &std::path::Path,
                        storage_path: &str,
                        logical_path: &str,
                        plugin_id: &str|
     -> Result<Vec<notes_peer::spiti_extension_core::SidecarEntry>> {
        use notes_peer::plugins::note_data::LoroNoteSidecarStore;
        use notes_peer::spiti_extension_core::NoteSidecarStore;
        let id = note_id(db_path, storage_path)?;
        let store = std::sync::Mutex::new(CheckpointStore::open(db_path)?);
        Ok(
            LoroNoteSidecarStore::new(&store, id, logical_path.to_owned())
                .read_entries(plugin_id)?,
        )
    };

    let dir = tempfile::tempdir()?;
    let db = dir.path().join("rename.sqlite");
    let local = LocalNotes::open(db.to_string_lossy().into_owned())?;

    local.save_note(
        "projects/spiti/browser-session-2026-12-27.md".into(),
        "---\ntype: browser-session\n---\n# Browser session 2026-12-27\n".into(),
    )?;
    let original_id = note_id(&db, "projects/spiti/browser-session-2026-12-27.md")?;
    upsert_entry(
        &db,
        "projects/spiti/browser-session-2026-12-27.md",
        "/projects/spiti/browser-session-2026-12-27",
        "browser",
        "tab:t1",
        r#"{"url":"https://example.com","title":"Example"}"#,
    )?;
    upsert_entry(
        &db,
        "projects/spiti/browser-session-2026-12-27.md",
        "/projects/spiti/browser-session-2026-12-27",
        "browser",
        "visit:v1",
        r#"{"url":"https://example.com","ts":1700000000}"#,
    )?;

    // 1. Rename + title edit via apply_workspace_changes (delete old + write new)
    local.apply_workspace_changes(
        vec![PeerNoteWrite {
            path: "projects/spiti/researching-competitors.md".into(),
            markdown: "---\ntype: browser-session\n---\n# Researching competitors\n".into(),
        }],
        vec!["projects/spiti/browser-session-2026-12-27.md".into()],
    )?;
    let moved_id = note_id(&db, "projects/spiti/researching-competitors.md")?;
    assert_eq!(
        moved_id, original_id,
        "rename via apply_workspace_changes must preserve note UUID in place"
    );
    let after_move = read_entries(
        &db,
        "projects/spiti/researching-competitors.md",
        "/projects/spiti/researching-competitors",
        "browser",
    )?;
    assert_eq!(after_move.len(), 2);
    assert_eq!(plugin_room_count(&db)?, 1);

    // 2. Case-only rename without explicit delete
    local.apply_workspace_changes(
        vec![PeerNoteWrite {
            path: "projects/spiti/Researching-Competitors.md".into(),
            markdown: "---\ntype: browser-session\n---\n# Researching competitors\n".into(),
        }],
        vec![],
    )?;
    let case_id = note_id(&db, "projects/spiti/Researching-Competitors.md")?;
    assert_eq!(
        case_id, original_id,
        "case-only rename without delete must preserve note UUID in place"
    );
    let after_case = read_entries(
        &db,
        "projects/spiti/Researching-Competitors.md",
        "/projects/spiti/Researching-Competitors",
        "browser",
    )?;
    assert_eq!(after_case.len(), 2);
    assert_eq!(plugin_room_count(&db)?, 1);

    // 3. Case-only rename WITH explicit delete + write
    local.apply_workspace_changes(
        vec![PeerNoteWrite {
            path: "projects/spiti/researching-competitors.md".into(),
            markdown: "---\ntype: browser-session\n---\n# Researching competitors updated\n".into(),
        }],
        vec!["projects/spiti/Researching-Competitors.md".into()],
    )?;
    assert_eq!(
        note_id(&db, "projects/spiti/researching-competitors.md")?,
        original_id
    );
    assert_eq!(
        read_entries(
            &db,
            "projects/spiti/researching-competitors.md",
            "/projects/spiti/researching-competitors",
            "browser",
        )?
        .len(),
        2
    );

    // 4. move_note_tree preserves UUID and plugin data with zero orphans
    let move_outcome = local.move_note_tree(
        "projects/spiti/researching-competitors.md".into(),
        None,
        false,
        "archive".into(),
    )?;
    assert_eq!(
        move_outcome.primary_new_path,
        "archive/researching-competitors.md"
    );
    assert_eq!(
        note_id(&db, "archive/researching-competitors.md")?,
        original_id
    );
    assert_eq!(
        read_entries(
            &db,
            "archive/researching-competitors.md",
            "/archive/researching-competitors",
            "browser",
        )?
        .len(),
        2
    );
    let store = CheckpointStore::open(&db)?;
    let active_ids = PluginDataCatalog::active_note_ids(&store.load(PLUGIN_DATA_ROOM)?.document);
    assert_eq!(active_ids, vec![original_id]);
    assert!(store.contains(&plugin_data_room(original_id))?);
    assert_eq!(plugin_room_count(&db)?, 1);
    Ok(())
}

#[test]
fn plugin_sidecar_orphans_cleaned_on_delete_copy_and_search_rebuild() -> Result<()> {
    use notes_peer::{
        checkpoint::CheckpointStore,
        plugins::note_data::{
            LoroNoteSidecarStore, PLUGIN_DATA_ROOM, PluginDataCatalog, copy_plugin_data_on_move,
            plugin_data_room,
        },
        spiti_extension_core::NoteSidecarStore,
        workspace::{CATALOG_ROOM, Catalog},
    };
    use rusqlite::Connection;
    use std::sync::Mutex;
    use uuid::Uuid;

    let dir = tempfile::tempdir()?;
    let db = dir.path().join("cleanup.sqlite");
    let local = LocalNotes::open(db.to_string_lossy().into_owned())?;

    let mut created_ids = Vec::new();
    for i in 0..5 {
        let sp = format!("projects/spiti/session-{i}.md");
        let lp = format!("/projects/spiti/session-{i}");
        local.save_note(sp.clone(), format!("# Session {i}\n"))?;
        let store = CheckpointStore::open(&db)?;
        let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        let id = catalog
            .entries()
            .find(|e| e.path.as_str() == sp)
            .map(|e| e.document)
            .unwrap();
        created_ids.push(id);
        let store_mutex = Mutex::new(store);
        let note_store = LoroNoteSidecarStore::new(&store_mutex, id, lp.clone());
        note_store.upsert_entry(
            "browser",
            &format!("visit:{i}"),
            &format!(r#"{{"url":"https://site-{i}.example.com"}}"#),
        )?;
        local.invoke_plugin_note_action_internal(
            &(lp),
            "mosaico",
            "set_enabled",
            serde_json::from_str(r#"{"enabled":true}"#).unwrap(),
            "tester".into(),
            "human".into(),
            None,
        )?;
    }

    // Delete 3 via delete_notes_with_assets, 2 via apply_workspace_changes.
    local.delete_notes_with_assets(
        (0..3)
            .map(|i| format!("projects/spiti/session-{i}.md"))
            .collect(),
    )?;
    local.apply_workspace_changes(
        vec![],
        (3..5)
            .map(|i| format!("projects/spiti/session-{i}.md"))
            .collect(),
    )?;

    assert!(local.notes()?.is_empty());
    let conn = Connection::open(&db)?;
    let plugin_rows: i64 = conn.query_row(
        "SELECT COUNT(*) FROM room_checkpoint WHERE room LIKE 'plugin/%'",
        [],
        |r| r.get(0),
    )?;
    assert_eq!(
        plugin_rows, 0,
        "deleted notes must not leave orphaned plugin/<uuid> rows in SQLite"
    );
    let prop_rows: i64 = conn.query_row(
        "SELECT COUNT(*) FROM search_property WHERE source != 'frontmatter'",
        [],
        |r| r.get(0),
    )?;
    assert_eq!(prop_rows, 0);

    let mut store = CheckpointStore::open(&db)?;
    let active_ids = PluginDataCatalog::active_note_ids(&store.load(PLUGIN_DATA_ROOM)?.document);
    assert!(
        active_ids.is_empty(),
        "PLUGIN_DATA_ROOM must remove all dead UUIDs on delete, found {active_ids:?}"
    );

    // Force a full search index rebuild and verify zero orphan properties resurface.
    conn.execute(
        "DELETE FROM peer_setting WHERE name = 'search_index_version'",
        [],
    )?;
    store.ensure_search_index_populated()?;
    let prop_rows_after_rebuild: i64 = conn.query_row(
        "SELECT COUNT(*) FROM search_property WHERE source != 'frontmatter'",
        [],
        |r| r.get(0),
    )?;
    assert_eq!(prop_rows_after_rebuild, 0);

    // Verify copy_plugin_data_on_move atomically moves data AND removes old_id from catalog & SQLite.
    local.save_note("projects/spiti/live.md".into(), "# Live\n".into())?;
    let old_id = Catalog::load(&store.load(CATALOG_ROOM)?.document)?
        .entries()
        .find(|e| e.path.as_str() == "projects/spiti/live.md")
        .map(|e| e.document)
        .unwrap();
    {
        let store_mutex = Mutex::new(CheckpointStore::open(&db)?);
        LoroNoteSidecarStore::new(&store_mutex, old_id, "/projects/spiti/live".to_owned())
            .upsert_entry("browser", "tab:1", r#"{"url":"https://docs.rs"}"#)?;
    }
    let new_id = Uuid::new_v4();
    let moved = copy_plugin_data_on_move(&mut store, old_id, new_id)?;
    assert!(moved);
    let active_after_copy =
        PluginDataCatalog::active_note_ids(&store.load(PLUGIN_DATA_ROOM)?.document);
    assert!(
        !active_after_copy.contains(&old_id),
        "copy_plugin_data_on_move must remove old_id from PLUGIN_DATA_ROOM"
    );
    assert!(active_after_copy.contains(&new_id));
    assert!(
        !store.contains(&plugin_data_room(old_id))?,
        "copy_plugin_data_on_move must delete orphaned plugin/<old_id> room"
    );
    assert!(store.contains(&plugin_data_room(new_id))?);
    Ok(())
}

#[test]
fn list_assets_materializes_extension_preserving_view_under_state_dir() -> Result<()> {
    let state_dir = tempfile::tempdir()?;
    let source_dir = tempfile::tempdir()?;
    let pdf_src = source_dir.path().join("manual.pdf");
    std::fs::write(&pdf_src, b"%PDF-1.4 sample")?;

    let db = state_dir.path().join("workspace.sqlite");
    let local = LocalNotes::open(db.to_string_lossy().into_owned())?;
    local.import_asset_from_file(
        pdf_src.to_string_lossy().into_owned(),
        "docs/manual.pdf".into(),
    )?;

    let assets = local.list_assets()?;
    assert_eq!(assets.len(), 1);
    let local_path = std::path::PathBuf::from(assets[0].local_path.as_deref().unwrap());
    assert_eq!(
        local_path.extension().and_then(|s| s.to_str()),
        Some("pdf"),
        "expected .pdf extension in {local_path:?}"
    );
    assert!(
        local_path.starts_with(state_dir.path().join(".views")),
        "expected view path under workspace state .views/, got {local_path:?}"
    );
    assert!(
        !local_path.starts_with(std::env::temp_dir().join("spiti-blob-views")),
        "view path must not use global temp dir: {local_path:?}"
    );
    assert_eq!(std::fs::read(&local_path)?, b"%PDF-1.4 sample");
    Ok(())
}
