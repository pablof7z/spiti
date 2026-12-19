use std::fs;

use anyhow::Result;
use notes_peer::markdown::{MarkdownRoot, ProjectionOutcome};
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
    use notes_peer::{
        checkpoint::RoomStore,
        workspace::{CATALOG_ROOM, Catalog},
    };
    use spiti_host::workspace_peer::FolderWorkspace;

    let directory = tempdir()?;
    let markdown = directory.path().join("notes");
    fs::create_dir(&markdown)?;
    let checkpoint = directory.path().join("checkpoint.sqlite");
    let mut store = FolderWorkspace::open(&checkpoint, &markdown)?;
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
    let mut store = FolderWorkspace::open(&checkpoint, &markdown)?;
    let note = store.load_room(&room)?;
    assert_eq!(note.document.get_text("content").to_string(), "Oat milk");
    fs::write(markdown.join("README.md"), "External editor")?;
    note.document.get_text("content").insert(8, " + Apples")?;
    assert!(store.persist_room(&room, &note).is_err());
    drop(store);

    let mut store = FolderWorkspace::open(&checkpoint, &markdown)?;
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
    use notes_peer::{
        checkpoint::RoomStore,
        workspace::{CATALOG_ROOM, Catalog},
    };
    use spiti_host::workspace_peer::FolderWorkspace;

    let directory = tempdir()?;
    let state = directory.path().join("checkpoint.sqlite");
    let markdown = directory.path().join("notes");
    fs::create_dir(&markdown)?;
    let file = markdown.join("notes.md");
    let path = WorkspacePath::parse("notes.md")?;
    let mut store = FolderWorkspace::open(&state, &markdown)?;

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

#[test]
fn recovers_an_external_save_displaced_by_projection() -> Result<()> {
    use notes_peer::{
        checkpoint::{CheckpointStore, RoomStore},
        workspace::{CATALOG_ROOM, Catalog},
    };
    use spiti_host::workspace_peer::FolderWorkspace;

    let directory = tempdir()?;
    let markdown = directory.path().join("notes");
    fs::create_dir(&markdown)?;
    let checkpoint_path = directory.path().join("checkpoint.sqlite");
    let file = markdown.join("README.md");
    let path = WorkspacePath::parse("README.md")?;

    fs::write(&file, "Before\nSecond line\n")?;
    let mut store = FolderWorkspace::open(&checkpoint_path, &markdown)?;
    store.reconcile_external(&path)?;
    let catalog = store.load_room(CATALOG_ROOM)?;
    let id = Catalog::load(&catalog.document)?
        .entries()
        .next()
        .unwrap()
        .document;
    let room = format!("note/{id}");
    let note = store.load_room(&room)?;
    note.document
        .get_text("content")
        .insert(0, "Phone edit\n")?;
    fs::write(&file, "Before\nFilesystem edit\n")?;
    assert!(store.persist_room(&room, &note).is_err());
    let saved = CheckpointStore::open(&checkpoint_path)?
        .projection(&room)?
        .unwrap();

    // Reconstruct the durable state after an atomic exchange displaced an editor's save.
    let sibling = markdown.join(format!(".household-write-{}", saved.job));
    fs::rename(&file, &sibling)?;
    fs::write(&file, note.document.get_text("content").to_string())?;
    drop(store);

    let mut store = FolderWorkspace::open(&checkpoint_path, &markdown)?;
    store.reconcile_files()?;
    let text = fs::read_to_string(&file)?;
    assert!(text.contains("Phone edit"));
    assert!(text.contains("Filesystem edit"));
    assert!(!sibling.exists());
    assert_eq!(
        store
            .load_room(&room)?
            .document
            .get_text("content")
            .to_string(),
        text
    );
    Ok(())
}

#[test]
fn projects_the_shared_people_file_and_merges_external_changes() -> Result<()> {
    use notes_peer::group::PeopleFile;
    use spiti_host::workspace_peer::FolderWorkspace;

    let fixture = tempdir()?;
    let folder_path = fixture.path().join("notes");
    fs::create_dir(&folder_path)?;
    let folder = FolderWorkspace::open(&fixture.path().join("peer.sqlite"), &folder_path)?;
    let peer = folder.peer()?;
    peer.create_group("Household".into(), "Sam".into(), false)?;
    folder.reconcile_files()?;

    let metadata = folder_path.join(".household.json");
    let mut file: PeopleFile = serde_json::from_slice(&fs::read(&metadata)?)?;
    assert_eq!(file.people.len(), 1);
    file.people[0].name = "Samantha".into();
    fs::write(&metadata, serde_json::to_vec(&file)?)?;

    peer.issue_invite("Jordan".into())?;
    peer.save_note("README.md".into(), "Shared notes".into())?;
    folder.reconcile_files()?;

    let file: PeopleFile = serde_json::from_slice(&fs::read(metadata)?)?;
    assert!(file.people.iter().any(|person| person.name == "Samantha"));
    assert!(file.people.iter().any(|person| person.name == "Jordan"));
    assert_eq!(file.peers.len(), 2);
    assert_eq!(
        fs::read_to_string(folder_path.join("README.md"))?,
        "Shared notes"
    );
    Ok(())
}

#[test]
fn tombstoned_notes_are_removed_from_disk_when_unmodified() -> Result<()> {
    use notes_peer::PeerNoteWrite;
    use spiti_host::workspace_peer::FolderWorkspace;

    let fixture = tempdir()?;
    let folder_path = fixture.path().join("notes");
    fs::create_dir(&folder_path)?;
    let folder = FolderWorkspace::open(&fixture.path().join("peer.sqlite"), &folder_path)?;
    let peer = folder.peer()?;

    peer.save_note("manual-test.md".into(), "# Manual test\nBody".into())?;
    folder.reconcile_files()?;
    assert!(folder_path.join("manual-test.md").exists());

    // Move manual-test.md into family/manual-test.md via atomic write + delete tombstone.
    peer.apply_workspace_changes(
        vec![PeerNoteWrite {
            path: "family/manual-test.md".into(),
            markdown: "# Manual test\nBody".into(),
        }],
        vec!["manual-test.md".into()],
    )?;
    folder.reconcile_files()?;

    assert!(!folder_path.join("manual-test.md").exists());
    assert_eq!(
        fs::read_to_string(folder_path.join("family/manual-test.md"))?,
        "# Manual test\nBody"
    );
    Ok(())
}

#[test]
fn folder_workspace_reconcile_files_yields_store_mutex_across_chunks() -> Result<()> {
    use spiti_host::workspace_peer::FolderWorkspace;
    use std::{
        sync::{Arc, Barrier},
        time::{Duration, Instant},
    };

    let fixture = tempdir()?;
    let folder_path = fixture.path().join("notes");
    fs::create_dir(&folder_path)?;

    for i in 0..200 {
        fs::write(
            folder_path.join(format!("note-{i:04}.md")),
            format!("# Note {i}\nBody {i}\n"),
        )?;
    }
    for i in 0..128 {
        fs::write(folder_path.join(format!("asset-{i:04}.bin")), [i as u8; 16])?;
    }

    let workspace = Arc::new(FolderWorkspace::open(
        &fixture.path().join("peer.sqlite"),
        &folder_path,
    )?);
    workspace.reconcile_files()?;

    let target = WorkspacePath::parse("note-0000.md")?;
    let barrier = Arc::new(Barrier::new(2));
    let bg_workspace = Arc::clone(&workspace);
    let bg_barrier = Arc::clone(&barrier);
    let bg = std::thread::spawn(move || {
        bg_barrier.wait();
        bg_workspace.reconcile_files().expect("reconcile_files");
    });

    barrier.wait();
    std::thread::sleep(Duration::from_millis(2));
    let probe_start = Instant::now();
    let read = workspace.read_live_note(&target)?;
    let probe_wait = probe_start.elapsed();

    bg.join().expect("bg reconcile thread");
    assert!(
        read.is_some_and(|(_, text)| text.contains("# Note 0")),
        "expected live note content"
    );
    assert!(
        probe_wait < Duration::from_millis(500),
        "concurrent read_live_note() waited {probe_wait:?} during FolderWorkspace::reconcile_files()"
    );
    Ok(())
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn control_socket_reads_stay_responsive_during_reconcile_files() -> Result<()> {
    use spiti_host::{
        control_socket::{ControlRequest, ControlSocketServer},
        daemon::GroupManager,
        workspace_peer::FolderWorkspace,
    };
    use std::{
        sync::Arc,
        time::{Duration, Instant},
    };
    use tokio::{
        io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
        net::UnixStream,
        time::timeout,
    };

    let fixture = tempdir()?;
    let folder_path = fixture.path().join("notes");
    fs::create_dir(&folder_path)?;

    for i in 0..200 {
        fs::write(
            folder_path.join(format!("note-{i:04}.md")),
            format!("# Note {i}\nBody {i}\n"),
        )?;
    }

    let workspace = Arc::new(FolderWorkspace::open(
        &fixture.path().join("peer.sqlite"),
        &folder_path,
    )?);
    let peer = Arc::new(workspace.peer()?);
    peer.create_group("Personal".into(), "Alex".into(), false)?;
    workspace.reconcile_files()?;

    let manager = Arc::new(GroupManager::from_single(
        Arc::clone(&workspace),
        Arc::clone(&peer),
        folder_path.clone(),
    )?);
    let sock_path = fixture.path().join("spiti.sock");
    let server = ControlSocketServer::bind(&sock_path, Arc::clone(&manager))?;
    let server_task = tokio::spawn(async move {
        let _ = server.run().await;
    });

    // Run a blocking reconcile pass in the background while issuing a socket read.
    let reconcile_ws = Arc::clone(&workspace);
    let reconcile_task = tokio::task::spawn_blocking(move || reconcile_ws.reconcile_files());
    tokio::time::sleep(Duration::from_millis(2)).await;

    let read_start = Instant::now();
    let mut stream = timeout(Duration::from_secs(2), UnixStream::connect(&sock_path)).await??;
    let req = serde_json::to_string(&ControlRequest::Read {
        group: None,
        path: "/note-0000".into(),
        depth: None,
        session_id: None,
        structured: false,
    })?;
    stream.write_all(req.as_bytes()).await?;
    stream.write_all(b"\n").await?;
    stream.flush().await?;

    let mut line = String::new();
    let mut reader = BufReader::new(stream);
    timeout(Duration::from_secs(2), reader.read_line(&mut line)).await??;
    let read_elapsed = read_start.elapsed();

    reconcile_task.await??;
    server_task.abort();

    let resp: serde_json::Value = serde_json::from_str(&line)?;
    assert_eq!(
        resp["ok"],
        serde_json::Value::Bool(true),
        "response: {resp}"
    );
    assert!(
        resp["text"]
            .as_str()
            .is_some_and(|c| c.contains("# Note 0")),
        "unexpected read response: {resp}"
    );
    assert!(
        read_elapsed < Duration::from_secs(1),
        "socket read waited {read_elapsed:?} during background reconcile_files()"
    );
    Ok(())
}
