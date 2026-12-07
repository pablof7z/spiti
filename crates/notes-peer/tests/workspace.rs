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
