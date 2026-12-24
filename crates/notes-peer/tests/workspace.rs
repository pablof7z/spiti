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
    let sibling = WorkspacePath::parse("Trips/README.md")?.child("Budget", Uuid::new_v4())?;
    assert!(sibling.as_str().starts_with("Trips/budget-"));
    Ok(())
}

#[test]
fn rejects_unsafe_or_unportable_paths() {
    for unsafe_path in [
        "/README.md",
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

    // Existing sibling folder README must not have its logical path altered by an unpublished draft.
    notes.save_note("projects/README.md".into(), "# Projects\n".into())?;

    let draft = notes.create_draft(
        "".into(),
        Some("projects.md".into()),
        "note".into(),
        "# My AI psychosis\n".into(),
    )?;
    assert!(draft.is_draft);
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

    // Publish with a preferred slug: clears draft, renames in place preserving note_id, projects to disk.
    let published = notes.publish_draft("projects.md".into(), Some("my-ai-psychosis".into()))?;
    assert!(!published.note.is_draft);
    assert_eq!(published.note.note_id, draft.note_id);
    assert_eq!(published.note.path, "my-ai-psychosis.md");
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

    let snap = notes.notes_for_search_request(Some("/views/secret"))?;
    assert!(
        snap.view_definitions.is_empty(),
        "UNPUBLISHED DRAFT LEAKED into notes_for_search_request.view_definitions: {:?}",
        snap.view_definitions
            .iter()
            .map(|v| (&v.path, &v.text))
            .collect::<Vec<_>>()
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

    let draft = notes.create_draft(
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

    let published = notes.publish_draft("inbox/meeting.md".into(), Some("my-draft".into()))?;
    let still_draft = {
        let guard = store.lock().unwrap();
        let cat = Catalog::load(&guard.load(CATALOG_ROOM)?.document)?;
        cat.is_draft(Uuid::parse_str(&draft.note_id)?)
    };
    assert_eq!(
        published.note.note_id,
        draft.note_id,
        "publish_draft HIJACKED published note {} (renamed to {:?}, body={:?}) while real draft {} remained is_draft={}",
        published.note.note_id,
        published.note.path,
        published.note.markdown,
        draft.note_id,
        still_draft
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

    notes.save_note("projects/README.md".into(), "# Projects\n".into())?;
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

    notes.delete_notes_with_assets(vec!["inbox/note.md".into()])?;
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

    // Simulate remote peer syncing CATALOG_ROOM with an undownloaded draft at the same path.
    let remote_draft_id = Uuid::new_v4();
    {
        let mut guard = store.lock().unwrap();
        let cat_doc = guard.load(CATALOG_ROOM)?;
        let cat = Catalog::load(&cat_doc.document)?;
        cat.insert_draft(
            &cat_doc.document,
            remote_draft_id,
            &WorkspacePath::parse("inbox/foo.md")?,
            None,
        )?;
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
        .any(|n| n.note_id == draft.note_id && n.is_draft);
    assert!(
        draft_still_visible,
        "move_note_tree moved published note to {:?}, colliding with draft {} and VANISHING it from local_editor_snapshot()! snapshot notes={:?}",
        outcome.primary_new_path,
        draft.note_id,
        snap.notes
            .iter()
            .map(|n| (&n.path, &n.note_id, n.is_draft))
            .collect::<Vec<_>>()
    );
    Ok(())
}
