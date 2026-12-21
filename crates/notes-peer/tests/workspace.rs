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
