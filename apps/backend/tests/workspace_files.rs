use std::fs;

use anyhow::Result;
use notes_kind2::markdown::{MarkdownRoot, ProjectionOutcome};
use notes_peer::workspace_path::WorkspacePath;
use tempfile::tempdir;
use uuid::Uuid;

#[test]
fn projects_real_markdown_and_retries_without_duplicating_files() -> Result<()> {
    let directory = tempdir()?;
    let root = MarkdownRoot::open(directory.path())?;
    let path = WorkspacePath::parse("Trips/README.md")?;
    let first = Uuid::new_v4();
    assert!(matches!(
        root.project(first, &path, None, "Oat milk")?,
        ProjectionOutcome::Complete
    ));
    assert!(matches!(
        root.project(first, &path, None, "Oat milk")?,
        ProjectionOutcome::Complete
    ));
    assert_eq!(
        fs::read_to_string(directory.path().join(path.as_str()))?,
        "Oat milk"
    );
    let second = Uuid::new_v4();
    assert!(matches!(
        root.project(second, &path, Some(blake3::hash(b"Oat milk")), "Apples")?,
        ProjectionOutcome::Complete
    ));
    assert_eq!(root.read(&path)?.as_deref(), Some("Apples"));
    assert_eq!(fs::read_dir(directory.path().join("Trips"))?.count(), 1);
    Ok(())
}

#[test]
fn preserves_external_work_when_projection_is_stale() -> Result<()> {
    let directory = tempdir()?;
    fs::write(directory.path().join("README.md"), "External editor")?;
    let root = MarkdownRoot::open(directory.path())?;
    let path = WorkspacePath::parse("README.md")?;
    assert!(matches!(
        root.project(
            Uuid::new_v4(),
            &path,
            Some(blake3::hash(b"Old text")),
            "Phone edit"
        )?,
        ProjectionOutcome::ExternalEdit
    ));
    assert_eq!(root.read(&path)?.as_deref(), Some("External editor"));
    Ok(())
}

#[test]
fn never_follows_a_symlink_in_the_markdown_tree() -> Result<()> {
    let directory = tempdir()?;
    let outside = tempdir()?;
    fs::write(outside.path().join("README.md"), "Outside")?;
    std::os::unix::fs::symlink(outside.path(), directory.path().join("Trips"))?;
    std::os::unix::fs::symlink(
        outside.path().join("README.md"),
        directory.path().join("README.md"),
    )?;
    let root = MarkdownRoot::open(directory.path())?;
    for name in ["Trips/README.md", "README.md"] {
        let path = WorkspacePath::parse(name)?;
        assert!(root.read(&path).is_err());
        assert!(root.project(Uuid::new_v4(), &path, None, "Inside").is_err());
    }
    assert_eq!(
        fs::read_to_string(outside.path().join("README.md"))?,
        "Outside"
    );
    Ok(())
}

#[test]
fn kind2_handoff_is_on_disk_and_survives_reopen() -> Result<()> {
    use notes_kind2::workspace_peer::Kind2Workspace;
    use notes_peer::{
        checkpoint::RoomStore,
        workspace::{CATALOG_ROOM, Catalog},
    };

    let directory = tempdir()?;
    let markdown = directory.path().join("notes");
    fs::create_dir(&markdown)?;
    let checkpoint = directory.path().join("checkpoint.sqlite");
    let mut store = Kind2Workspace::open(&checkpoint, &markdown)?;
    let id = Uuid::new_v4();
    let catalog = store.load_room(CATALOG_ROOM)?;
    Catalog::load(&catalog.document)?.insert(
        &catalog.document,
        id,
        &WorkspacePath::parse("README.md")?,
    )?;
    store.persist_room(CATALOG_ROOM, &catalog)?;
    let room = format!("note/{id}");
    let note = store.load_room(&room)?;
    note.document.get_text("content").insert(0, "Oat milk")?;
    store.persist_room(&room, &note)?;
    assert_eq!(fs::read_to_string(markdown.join("README.md"))?, "Oat milk");

    drop(store);
    let mut store = Kind2Workspace::open(&checkpoint, &markdown)?;
    let note = store.load_room(&room)?;
    assert_eq!(note.document.get_text("content").to_string(), "Oat milk");
    fs::write(markdown.join("README.md"), "External editor")?;
    note.document.get_text("content").insert(8, " + Apples")?;
    assert!(store.persist_room(&room, &note).is_err());
    drop(store);

    let mut store = Kind2Workspace::open(&checkpoint, &markdown)?;
    assert!(store.load_room(&room).is_err());
    assert_eq!(
        fs::read_to_string(markdown.join("README.md"))?,
        "External editor"
    );
    store.reconcile_external(&WorkspacePath::parse("README.md")?)?;
    let merged = fs::read_to_string(markdown.join("README.md"))?;
    assert!(merged.contains("External editor"), "{merged}");
    assert!(merged.contains("Apples"), "{merged}");
    let recovered = store.load_room(&room)?;
    assert_eq!(recovered.document.get_text("content").to_string(), merged);
    Ok(())
}

#[test]
fn external_delete_and_recreation_never_reuse_the_old_note() -> Result<()> {
    use notes_kind2::workspace_peer::Kind2Workspace;
    use notes_peer::{
        checkpoint::RoomStore,
        workspace::{CATALOG_ROOM, Catalog},
    };

    let directory = tempdir()?;
    let state = directory.path().join("checkpoint.sqlite");
    let markdown = directory.path().join("notes");
    fs::create_dir(&markdown)?;
    let file = markdown.join("notes.md");
    let path = WorkspacePath::parse("notes.md")?;
    let mut store = Kind2Workspace::open(&state, &markdown)?;

    fs::write(&file, "First external note")?;
    store.reconcile_external(&path)?;
    let catalog = store.load_room(CATALOG_ROOM)?;
    let old = Catalog::load(&catalog.document)?.entries().next().unwrap();
    let old_room = format!("note/{}", old.document);

    fs::remove_file(&file)?;
    store.reconcile_external(&path)?;
    let catalog = store.load_room(CATALOG_ROOM)?;
    assert!(Catalog::load(&catalog.document)?.entries().next().is_none());

    fs::write(&file, "Second external note")?;
    store.reconcile_external(&path)?;
    let catalog = store.load_room(CATALOG_ROOM)?;
    let new = Catalog::load(&catalog.document)?.entries().next().unwrap();
    assert_ne!(old.document, new.document);
    assert_eq!(fs::read_to_string(&file)?, "Second external note");
    assert_eq!(
        store
            .load_room(&old_room)?
            .document
            .get_text("content")
            .to_string(),
        "First external note"
    );
    Ok(())
}
