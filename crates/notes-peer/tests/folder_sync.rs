use std::{fs, time::Duration};

use anyhow::Result;
use loro::ExportMode;
use notes_peer::{
    LocalNotes, PeerNoteWrite, WorkspaceError,
    checkpoint::{CheckpointStore, FileProjection},
    folder::FolderProjection,
    markdown::MarkdownRoot,
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::WorkspacePath,
};
use tempfile::tempdir;

fn import_bytes(
    notes: &LocalNotes,
    scratch: &std::path::Path,
    target_path: &str,
    bytes: &[u8],
) -> Result<(), WorkspaceError> {
    let tmp = scratch.join(format!("import-{}.bin", uuid::Uuid::new_v4()));
    fs::write(&tmp, bytes).map_err(|_| WorkspaceError::Save)?;
    let res = notes
        .import_asset_from_file(tmp.to_string_lossy().into_owned(), target_path.to_owned())
        .map(|_| ());
    let _ = fs::remove_file(&tmp);
    res
}

fn read_local_bytes(notes: &LocalNotes, target_path: &str) -> Result<Option<Vec<u8>>> {
    let Some(local) = notes.local_asset_path(target_path.to_owned())? else {
        return Ok(None);
    };
    Ok(Some(fs::read(local)?))
}
use uuid::Uuid;

#[test]
fn open_with_folder_imports_existing_markdown_and_projects_crdt_notes() -> Result<()> {
    let fixture = tempdir()?;
    let state = fixture.path().join("workspace.sqlite");
    let folder = fixture.path().join("notes");
    fs::create_dir_all(folder.join("Trips"))?;
    fs::write(folder.join("README.md"), "# Home\nPre-existing")?;
    fs::write(folder.join("Trips/packing.md"), "- Passport\n")?;

    // Seed one note in SQLite before opening with folder so both directions are exercised.
    let seeded = LocalNotes::open(state.to_string_lossy().into_owned())?;
    assert!(!seeded.reconcile_folder()?);
    seeded.create_group("Household".into(), "Alex".into(), false)?;
    seeded.save_note("groceries.md".into(), "- Oat milk\n".into())?;
    drop(seeded);

    let local = LocalNotes::open_with_folder(
        state.to_string_lossy().into_owned(),
        folder.to_string_lossy().into_owned(),
    )?;

    // Pre-existing .md files were imported into CRDT (and root README.md migrated to home.md).
    let notes = local.notes()?;
    let by_path = |p: &str| notes.iter().find(|n| n.path == p);
    let readme = by_path("home.md").expect("README.md migrated to home.md");
    assert_eq!(readme.markdown, "# Home\nPre-existing");
    assert!(readme.updated_at_ms > 0);
    assert_eq!(
        by_path("Trips/packing.md")
            .expect("Trips/packing.md imported")
            .markdown,
        "- Passport\n"
    );

    // Pre-existing CRDT note was projected to disk.
    assert_eq!(
        fs::read_to_string(folder.join("groceries.md"))?,
        "- Oat milk\n"
    );

    // LocalNotes::reconcile_folder must not pollute user folders with .household.json.
    assert!(!folder.join(".household.json").exists());

    // Steady-state reconcile returns false.
    assert!(!local.reconcile_folder()?);

    // Opening with a non-existent folder creates it automatically.
    let missing_folder = fixture.path().join("brand-new-folder");
    let _created = LocalNotes::open_with_folder(
        fixture
            .path()
            .join("other.sqlite")
            .to_string_lossy()
            .into_owned(),
        missing_folder.to_string_lossy().into_owned(),
    )?;
    assert!(missing_folder.is_dir());

    Ok(())
}

#[test]
fn in_app_writes_and_deletes_immediately_update_disk_and_merge_concurrent_external_edits()
-> Result<()> {
    let fixture = tempdir()?;
    let state = fixture.path().join("workspace.sqlite");
    let folder = fixture.path().join("notes");

    let local = LocalNotes::open_with_folder(
        state.to_string_lossy().into_owned(),
        folder.to_string_lossy().into_owned(),
    )?;

    // In-app save_note writes immediately to disk.
    local.save_note("README.md".into(), "Line 1\nLine 2\n".into())?;
    assert_eq!(
        fs::read_to_string(folder.join("README.md"))?,
        "Line 1\nLine 2\n"
    );

    // Move + delete via apply_workspace_changes immediately updates/deletes on disk.
    local.apply_workspace_changes(
        vec![PeerNoteWrite {
            path: "archive/README.md".into(),
            markdown: "Line 1\nLine 2\n".into(),
        }],
        vec!["README.md".into()],
    )?;
    assert!(!folder.join("README.md").exists());
    assert_eq!(
        fs::read_to_string(folder.join("archive/README.md"))?,
        "Line 1\nLine 2\n"
    );

    // Concurrent external edit on disk right before an in-app save_note merges cleanly.
    fs::write(
        folder.join("archive/README.md"),
        "Line 1\nLine 2\nExternal footer\n",
    )?;
    local.save_note(
        "archive/README.md".into(),
        "App header\nLine 1\nLine 2\n".into(),
    )?;
    let merged_disk = fs::read_to_string(folder.join("archive/README.md"))?;
    assert!(merged_disk.contains("App header"), "{merged_disk}");
    assert!(merged_disk.contains("External footer"), "{merged_disk}");
    let merged_crdt = local
        .notes()?
        .into_iter()
        .find(|n| n.path == "archive/README.md")
        .expect("note exists")
        .markdown;
    assert_eq!(merged_crdt, merged_disk);

    Ok(())
}

#[tokio::test]
async fn external_edit_updates_timestamp_and_pushes_to_second_peer_folder() -> Result<()> {
    let fixture = tempdir()?;
    let alex_state = fixture.path().join("alex.sqlite");
    let alex_folder = fixture.path().join("alex-notes");
    let casey_state = fixture.path().join("casey.sqlite");
    let casey_folder = fixture.path().join("casey-notes");

    let alex = LocalNotes::open_with_folder(
        alex_state.to_string_lossy().into_owned(),
        alex_folder.to_string_lossy().into_owned(),
    )?;
    alex.create_group("Household".into(), "Alex".into(), true)?;
    alex.save_note("README.md".into(), "Initial note\n".into())?;
    alex.start_sync().await?;

    let invite = alex.issue_invite("Casey".into())?;
    let casey = LocalNotes::open_with_folder(
        casey_state.to_string_lossy().into_owned(),
        casey_folder.to_string_lossy().into_owned(),
    )?;
    casey.enroll(invite, true).await?;
    casey.start_sync().await?;

    // Wait for initial note to arrive at Casey over persistent sync and project it to Casey's disk.
    let deadline = tokio::time::Instant::now() + Duration::from_secs(10);
    loop {
        if casey.notes()?.iter().any(|n| n.path == "README.md") {
            break;
        }
        assert!(
            tokio::time::Instant::now() < deadline,
            "timed out waiting for initial note on Casey"
        );
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert!(casey.reconcile_folder()?);
    assert_eq!(
        fs::read_to_string(casey_folder.join("README.md"))?,
        "Initial note\n"
    );

    let initial_ts = casey
        .notes()?
        .into_iter()
        .find(|n| n.path == "README.md")
        .unwrap()
        .updated_at_ms;

    // Ensure wall-clock ms advances before external edit.
    tokio::time::sleep(Duration::from_millis(5)).await;

    // External editor modifies Casey's README.md on disk.
    fs::write(
        casey_folder.join("README.md"),
        "Initial note\nEdited externally\n",
    )?;
    assert!(casey.reconcile_folder()?);

    let casey_note = casey
        .notes()?
        .into_iter()
        .find(|n| n.path == "README.md")
        .unwrap();
    assert_eq!(casey_note.markdown, "Initial note\nEdited externally\n");
    assert!(
        casey_note.updated_at_ms > initial_ts,
        "expected updated_at_ms ({}) > initial ({})",
        casey_note.updated_at_ms,
        initial_ts
    );

    // Persistent sync pushes Casey's external edit to Alex automatically via RoomChangeLog.
    let deadline = tokio::time::Instant::now() + Duration::from_secs(10);
    loop {
        let current = alex
            .notes()?
            .into_iter()
            .find(|n| n.path == "README.md")
            .map(|n| n.markdown);
        if current.as_deref() == Some("Initial note\nEdited externally\n") {
            break;
        }
        assert!(
            tokio::time::Instant::now() < deadline,
            "timed out waiting for external edit to sync to Alex; got {current:?}"
        );
        tokio::time::sleep(Duration::from_millis(50)).await;
    }

    // Reconciling Alex's folder updates Alex's .md file on disk.
    assert!(alex.reconcile_folder()?);
    assert_eq!(
        fs::read_to_string(alex_folder.join("README.md"))?,
        "Initial note\nEdited externally\n"
    );
    assert!(!alex.reconcile_folder()?);

    alex.pause().await;
    casey.pause().await;
    Ok(())
}

#[tokio::test]
async fn concurrent_external_disk_edit_and_remote_edit_merge_via_crdt() -> Result<()> {
    let fixture = tempdir()?;
    let alex = LocalNotes::open_with_folder(
        fixture
            .path()
            .join("alex.sqlite")
            .to_string_lossy()
            .into_owned(),
        fixture
            .path()
            .join("alex-notes")
            .to_string_lossy()
            .into_owned(),
    )?;
    let alex_folder = fixture.path().join("alex-notes");

    alex.create_group("Household".into(), "Alex".into(), true)?;
    alex.synchronize().await?;
    alex.save_note("README.md".into(), "Title\nBody line\n".into())?;

    let invite = alex.issue_invite("Casey".into())?;
    let casey_folder = fixture.path().join("casey-notes");
    let casey = LocalNotes::open_with_folder(
        fixture
            .path()
            .join("casey.sqlite")
            .to_string_lossy()
            .into_owned(),
        casey_folder.to_string_lossy().into_owned(),
    )?;
    casey.enroll(invite, true).await?;
    casey.synchronize().await?;
    alex.synchronize().await?;
    casey.reconcile_folder()?;

    assert_eq!(
        fs::read_to_string(casey_folder.join("README.md"))?,
        "Title\nBody line\n"
    );

    // Offline / concurrent edits:
    // 1. External editor edits Alex's file on disk (appends at end).
    fs::write(
        alex_folder.join("README.md"),
        "Title\nBody line\nAlex external edit\n",
    )?;
    // 2. Casey edits the same note in-app (prepends at top).
    casey.save_note(
        "README.md".into(),
        "Casey remote edit\nTitle\nBody line\n".into(),
    )?;

    // Sync Casey's remote edit to Alex BEFORE Alex reconciles the disk edit,
    // so CRDT receives remote edit while disk holds Alex's un-ingested external edit.
    casey.synchronize().await?;
    alex.synchronize().await?;

    // Alex reconciles folder -> must merge disk edit + remote edit without losing either!
    assert!(alex.reconcile_folder()?);
    let alex_merged = fs::read_to_string(alex_folder.join("README.md"))?;
    assert!(
        alex_merged.contains("Alex external edit"),
        "missing Alex external edit: {alex_merged}"
    );
    assert!(
        alex_merged.contains("Casey remote edit"),
        "missing Casey remote edit: {alex_merged}"
    );

    // Sync back to Casey and reconcile Casey's folder -> both converge identically.
    alex.synchronize().await?;
    casey.synchronize().await?;
    assert!(casey.reconcile_folder()?);
    let casey_merged = fs::read_to_string(casey_folder.join("README.md"))?;
    assert_eq!(casey_merged, alex_merged);

    alex.pause().await;
    casey.pause().await;
    Ok(())
}

// Finding #1: Switching folders must project existing CRDT notes/assets into the new folder
// instead of tombstoning the catalog because of stale file_projection rows.
#[tokio::test]
async fn switching_folders_projects_crdt_instead_of_tombstoning_catalog() -> Result<()> {
    let fixture = tempdir()?;
    let alex_state = fixture.path().join("alex.sqlite");
    let folder_a = fixture.path().join("folder-a");
    let folder_b = fixture.path().join("folder-b");
    let casey_state = fixture.path().join("casey.sqlite");
    let casey_folder = fixture.path().join("casey-notes");

    let alex = LocalNotes::open_with_folder(
        alex_state.to_string_lossy().into_owned(),
        folder_a.to_string_lossy().into_owned(),
    )?;
    alex.create_group("Household".into(), "Alex".into(), true)?;
    alex.synchronize().await?;
    alex.save_note("README.md".into(), "# Home\n".into())?;
    alex.save_note("groceries.md".into(), "- Milk\n".into())?;
    import_bytes(&alex, fixture.path(), "photo.bin", &[1, 2, 3, 4])?;

    let invite = alex.issue_invite("Casey".into())?;
    let casey = LocalNotes::open_with_folder(
        casey_state.to_string_lossy().into_owned(),
        casey_folder.to_string_lossy().into_owned(),
    )?;
    casey.enroll(invite, true).await?;
    casey.synchronize().await?;
    alex.synchronize().await?;
    casey.reconcile_folder()?;
    assert_eq!(casey.notes()?.len(), 2);
    assert_eq!(fs::read(casey_folder.join("photo.bin"))?, vec![1, 2, 3, 4]);

    // Switch Casey's workspace.sqlite to a brand-new folder_b with one pre-existing local file.
    casey.pause().await;
    drop(casey);
    fs::create_dir_all(&folder_b)?;
    fs::write(folder_b.join("local-only.md"), "From folder B\n")?;

    let casey = LocalNotes::open_with_folder(
        casey_state.to_string_lossy().into_owned(),
        folder_b.to_string_lossy().into_owned(),
    )?;

    // Existing CRDT notes and assets must be projected into folder_b (with README.md migrated to home.md).
    assert_eq!(fs::read_to_string(folder_b.join("home.md"))?, "# Home\n");
    assert_eq!(
        fs::read_to_string(folder_b.join("groceries.md"))?,
        "- Milk\n"
    );
    assert_eq!(fs::read(folder_b.join("photo.bin"))?, vec![1, 2, 3, 4]);
    assert!(
        casey
            .notes()?
            .iter()
            .any(|n| n.path == "local-only.md" && n.markdown == "From folder B\n")
    );

    // Syncing back to Alex preserves all original notes and delivers local-only.md.
    casey.synchronize().await?;
    assert_eq!(alex.notes()?.len(), 3);
    assert_eq!(
        read_local_bytes(&alex, "photo.bin")?,
        Some(vec![1, 2, 3, 4])
    );

    // Reopening the SAME folder_b after deleting a file still tombstones it as expected.
    casey.pause().await;
    drop(casey);
    fs::remove_file(folder_b.join("groceries.md"))?;
    let casey = LocalNotes::open_with_folder(
        casey_state.to_string_lossy().into_owned(),
        folder_b.to_string_lossy().into_owned(),
    )?;
    assert!(!casey.notes()?.iter().any(|n| n.path == "groceries.md"));

    alex.pause().await;
    casey.pause().await;
    Ok(())
}

// Finding #3: Delete + recreate note or asset at the same path must not resurrect stale deleted content.
#[tokio::test]
async fn delete_and_recreate_same_path_note_and_asset_does_not_resurrect_stale_content()
-> Result<()> {
    let fixture = tempdir()?;
    let alex_folder = fixture.path().join("alex-notes");
    let casey_folder = fixture.path().join("casey-notes");

    let alex = LocalNotes::open_with_folder(
        fixture
            .path()
            .join("alex.sqlite")
            .to_string_lossy()
            .into_owned(),
        alex_folder.to_string_lossy().into_owned(),
    )?;
    alex.create_group("Household".into(), "Alex".into(), true)?;
    alex.synchronize().await?;
    alex.save_note("README.md".into(), "Old stale note\n".into())?;
    import_bytes(&alex, fixture.path(), "logo.bin", b"old-bytes")?;

    let invite = alex.issue_invite("Casey".into())?;
    let casey = LocalNotes::open_with_folder(
        fixture
            .path()
            .join("casey.sqlite")
            .to_string_lossy()
            .into_owned(),
        casey_folder.to_string_lossy().into_owned(),
    )?;
    casey.enroll(invite, true).await?;
    casey.synchronize().await?;
    alex.synchronize().await?;
    casey.reconcile_folder()?;

    assert_eq!(
        fs::read_to_string(casey_folder.join("README.md"))?,
        "Old stale note\n"
    );
    assert_eq!(fs::read(casey_folder.join("logo.bin"))?, b"old-bytes");

    // Alex deletes both and recreates them at the exact same paths with new UUIDs.
    fs::remove_file(alex_folder.join("README.md"))?;
    fs::remove_file(alex_folder.join("logo.bin"))?;
    assert!(alex.reconcile_folder()?);
    alex.save_note("README.md".into(), "Fresh recreated note\n".into())?;
    import_bytes(&alex, fixture.path(), "logo.bin", b"fresh-bytes")?;

    // Sync to Casey and reconcile Casey's folder.
    alex.synchronize().await?;
    casey.synchronize().await?;
    assert!(casey.reconcile_folder()?);

    assert_eq!(
        fs::read_to_string(casey_folder.join("README.md"))?,
        "Fresh recreated note\n"
    );
    assert_eq!(
        casey
            .notes()?
            .into_iter()
            .find(|n| n.path == "README.md")
            .unwrap()
            .markdown,
        "Fresh recreated note\n"
    );
    assert_eq!(fs::read(casey_folder.join("logo.bin"))?, b"fresh-bytes");
    assert_eq!(
        read_local_bytes(&casey, "logo.bin")?,
        Some(b"fresh-bytes".to_vec())
    );

    alex.pause().await;
    casey.pause().await;
    Ok(())
}

// Finding #4: In-app save_note after external disk delete must recreate the file instead of tombstoning it.
#[test]
fn in_app_save_note_after_external_disk_delete_restores_file_instead_of_tombstoning() -> Result<()>
{
    let fixture = tempdir()?;
    let folder = fixture.path().join("notes");
    let local = LocalNotes::open_with_folder(
        fixture
            .path()
            .join("workspace.sqlite")
            .to_string_lossy()
            .into_owned(),
        folder.to_string_lossy().into_owned(),
    )?;

    local.save_note("README.md".into(), "Version 1\n".into())?;
    assert_eq!(fs::read_to_string(folder.join("README.md"))?, "Version 1\n");

    // External process deletes the file on disk.
    fs::remove_file(folder.join("README.md"))?;

    // Explicit in-app save_note must recreate the file and keep the note alive in CRDT.
    local.save_note("README.md".into(), "Version 2\n".into())?;
    assert_eq!(fs::read_to_string(folder.join("README.md"))?, "Version 2\n");
    let note = local
        .notes()?
        .into_iter()
        .find(|n| n.path == "README.md")
        .expect("note must not be tombstoned");
    assert_eq!(note.markdown, "Version 2\n");
    assert!(!local.reconcile_folder()?);
    Ok(())
}

// Finding #5: save_note / save_asset returning Err(Save) on projection failure must not commit to SQLite or sync to peers.
#[tokio::test]
async fn save_note_projection_failure_does_not_commit_to_sqlite_or_sync_to_peers() -> Result<()> {
    let fixture = tempdir()?;
    let alex_folder = fixture.path().join("alex-notes");
    let casey_folder = fixture.path().join("casey-notes");
    let outside = tempdir()?;

    let alex = LocalNotes::open_with_folder(
        fixture
            .path()
            .join("alex.sqlite")
            .to_string_lossy()
            .into_owned(),
        alex_folder.to_string_lossy().into_owned(),
    )?;
    alex.create_group("Household".into(), "Alex".into(), true)?;
    alex.synchronize().await?;
    alex.save_note("README.md".into(), "Safe\n".into())?;

    let invite = alex.issue_invite("Casey".into())?;
    let casey = LocalNotes::open_with_folder(
        fixture
            .path()
            .join("casey.sqlite")
            .to_string_lossy()
            .into_owned(),
        casey_folder.to_string_lossy().into_owned(),
    )?;
    casey.enroll(invite, true).await?;

    std::os::unix::fs::symlink(outside.path(), alex_folder.join("escape"))?;

    let note_err = alex.save_note("escape/leak.md".into(), "secret".into());
    assert!(matches!(note_err, Err(WorkspaceError::Save)));
    assert!(!outside.path().join("leak.md").exists());
    assert!(!alex.notes()?.iter().any(|n| n.path == "escape/leak.md"));

    let asset_err = import_bytes(&alex, fixture.path(), "escape/leak.bin", b"secret");
    assert!(matches!(asset_err, Err(WorkspaceError::Save)));
    assert!(!outside.path().join("leak.bin").exists());
    assert_eq!(read_local_bytes(&alex, "escape/leak.bin")?, None);

    alex.synchronize().await?;
    casey.synchronize().await?;
    assert!(!casey.notes()?.iter().any(|n| n.path == "escape/leak.md"));
    assert_eq!(read_local_bytes(&casey, "escape/leak.bin")?, None);

    alex.pause().await;
    casey.pause().await;
    Ok(())
}

// Finding #6: save_asset immediately projects to disk and 0-byte disk assets converge cleanly.
#[test]
fn save_asset_projects_to_disk_and_zero_byte_disk_asset_converges() -> Result<()> {
    let fixture = tempdir()?;
    let folder = fixture.path().join("notes");
    let local = LocalNotes::open_with_folder(
        fixture
            .path()
            .join("workspace.sqlite")
            .to_string_lossy()
            .into_owned(),
        folder.to_string_lossy().into_owned(),
    )?;

    import_bytes(&local, fixture.path(), "images/icon.bin", &[1, 2, 3, 4])?;
    assert_eq!(fs::read(folder.join("images/icon.bin"))?, vec![1, 2, 3, 4]);
    assert!(!local.reconcile_folder()?);

    // Truncating the asset on disk to 0 bytes must converge cleanly.
    fs::write(folder.join("images/icon.bin"), b"")?;
    assert!(local.reconcile_folder()?);
    assert_eq!(
        read_local_bytes(&local, "images/icon.bin")?,
        Some(Vec::new())
    );
    assert_eq!(fs::read(folder.join("images/icon.bin"))?, Vec::<u8>::new());
    assert!(!local.reconcile_folder()?);
    Ok(())
}

// Finding #7: Non-UTF-8 file or directory at a tombstoned note path must not brick open_with_folder.
#[tokio::test]
async fn non_utf8_or_directory_at_tombstoned_path_does_not_brick_open_with_folder() -> Result<()> {
    let fixture = tempdir()?;
    let alex_folder = fixture.path().join("alex-notes");
    let casey_state = fixture.path().join("casey.sqlite");
    let casey_folder = fixture.path().join("casey-notes");

    let alex = LocalNotes::open_with_folder(
        fixture
            .path()
            .join("alex.sqlite")
            .to_string_lossy()
            .into_owned(),
        alex_folder.to_string_lossy().into_owned(),
    )?;
    alex.create_group("Household".into(), "Alex".into(), true)?;
    alex.synchronize().await?;
    alex.save_note("README.md".into(), "Healthy\n".into())?;
    alex.save_note("bad-dir.md".into(), "Will become dir\n".into())?;
    alex.save_note("bad-utf8.md".into(), "Will become binary\n".into())?;

    let invite = alex.issue_invite("Casey".into())?;
    let casey = LocalNotes::open_with_folder(
        casey_state.to_string_lossy().into_owned(),
        casey_folder.to_string_lossy().into_owned(),
    )?;
    casey.enroll(invite, true).await?;
    casey.synchronize().await?;
    alex.synchronize().await?;
    casey.reconcile_folder()?;

    // Alex deletes both notes and syncs tombstones to Casey.
    alex.apply_workspace_changes(vec![], vec!["bad-dir.md".into(), "bad-utf8.md".into()])?;
    alex.synchronize().await?;
    casey.synchronize().await?;
    casey.pause().await;
    drop(casey);

    // Replace both tombstoned paths on Casey's disk with a directory and non-UTF-8 bytes.
    fs::remove_file(casey_folder.join("bad-dir.md"))?;
    fs::create_dir(casey_folder.join("bad-dir.md"))?;
    fs::write(casey_folder.join("bad-utf8.md"), [0xff, 0xfe, 0x00])?;

    // Reopening Casey with folder must succeed and keep healthy notes accessible.
    let casey = LocalNotes::open_with_folder(
        casey_state.to_string_lossy().into_owned(),
        casey_folder.to_string_lossy().into_owned(),
    )?;
    let readme = casey
        .notes()?
        .into_iter()
        .find(|n| n.path == "home.md")
        .expect("README.md migrated to home.md must remain accessible");
    assert_eq!(readme.markdown, "Healthy\n");
    assert!(casey_folder.join("bad-dir.md").is_dir());
    assert_eq!(
        fs::read(casey_folder.join("bad-utf8.md"))?,
        vec![0xff, 0xfe, 0x00]
    );

    alex.pause().await;
    casey.pause().await;
    Ok(())
}

// Finding #8: macOS NFD filenames on disk must be normalized to NFC and imported cleanly.
#[cfg(target_os = "macos")]
#[test]
fn nfd_filename_on_disk_is_imported_and_reconciled_as_nfc() -> Result<()> {
    let fixture = tempdir()?;
    let folder = fixture.path().join("notes");
    let local = LocalNotes::open_with_folder(
        fixture
            .path()
            .join("workspace.sqlite")
            .to_string_lossy()
            .into_owned(),
        folder.to_string_lossy().into_owned(),
    )?;

    // Write NFD-decomposed note and asset filenames directly to disk.
    fs::write(folder.join("Cafe\u{0301}.md"), "# Espresso\n")?;
    fs::write(folder.join("Re\u{0301}sume\u{0301}.bin"), b"pdf-bytes")?;

    assert!(local.reconcile_folder()?);
    let note = local
        .notes()?
        .into_iter()
        .find(|n| n.path == "Caf\u{00e9}.md")
        .expect("NFD markdown file must be imported as NFC");
    assert_eq!(note.markdown, "# Espresso\n");
    assert_eq!(
        read_local_bytes(&local, "R\u{00e9}sum\u{00e9}.bin")?,
        Some(b"pdf-bytes".to_vec())
    );
    assert!(!local.reconcile_folder()?);
    Ok(())
}

// Finding #9: APFS case-only renames and concurrent case-variant creation must recover cleanly.
#[tokio::test]
async fn apfs_case_only_rename_and_concurrent_case_variants_recover_cleanly() -> Result<()> {
    let fixture = tempdir()?;
    let alex_folder = fixture.path().join("alex-notes");
    let casey_folder = fixture.path().join("casey-notes");

    let alex = LocalNotes::open_with_folder(
        fixture
            .path()
            .join("alex.sqlite")
            .to_string_lossy()
            .into_owned(),
        alex_folder.to_string_lossy().into_owned(),
    )?;
    alex.create_group("Household".into(), "Alex".into(), true)?;
    alex.synchronize().await?;
    alex.save_note("Notes.md".into(), "Hello\n".into())?;

    // Part A: Case-only rename on disk (Notes.md -> notes.md).
    fs::rename(alex_folder.join("Notes.md"), alex_folder.join("notes.md"))?;
    assert!(alex.reconcile_folder()?);
    let renamed = alex
        .notes()?
        .into_iter()
        .find(|n| n.path == "notes.md")
        .expect("case-only rename must update catalog to notes.md");
    assert_eq!(renamed.markdown, "Hello\n");
    alex.save_note("notes.md".into(), "Updated after rename\n".into())?;
    assert_eq!(
        fs::read_to_string(alex_folder.join("notes.md"))?,
        "Updated after rename\n"
    );

    // Part B: Concurrent case-variant creation across peers (Plan.md vs plan.md).
    let invite = alex.issue_invite("Casey".into())?;
    let casey = LocalNotes::open_with_folder(
        fixture
            .path()
            .join("casey.sqlite")
            .to_string_lossy()
            .into_owned(),
        casey_folder.to_string_lossy().into_owned(),
    )?;
    casey.enroll(invite, true).await?;
    casey.synchronize().await?;
    alex.synchronize().await?;

    // Both peers create conflicting case variants while offline.
    alex.save_note("Plan.md".into(), "Alex plan\n".into())?;
    casey.save_note("plan.md".into(), "Casey plan\n".into())?;

    alex.synchronize().await?;
    casey.synchronize().await?;

    alex.reconcile_folder()?;
    casey.reconcile_folder()?;

    let alex_notes = alex.notes()?;
    let summary: Vec<_> = alex_notes
        .iter()
        .map(|n| (n.path.as_str(), n.markdown.as_str()))
        .collect();
    assert!(
        alex_notes.iter().any(|n| n.markdown == "Alex plan\n"),
        "Alex plan must be preserved: {summary:?}",
    );
    assert!(
        alex_notes.iter().any(|n| n.markdown == "Casey plan\n"),
        "Casey plan must be preserved: {summary:?}",
    );
    let winner_path = alex_notes
        .iter()
        .find(|n| n.path.eq_ignore_ascii_case("plan.md"))
        .expect("winning plan path exists")
        .path
        .clone();
    // save_note must not be permanently bricked by the prior conflict.
    alex.save_note(winner_path, "Edited winner\n".into())?;

    alex.pause().await;
    casey.pause().await;
    Ok(())
}

// Finding #10: Concurrent asset creation across peers must not resurrect a zombie asset on delete.
#[tokio::test]
async fn concurrent_asset_creation_and_delete_does_not_resurrect_zombie_asset() -> Result<()> {
    let fixture = tempdir()?;
    let alex_folder = fixture.path().join("alex-notes");
    let casey_folder = fixture.path().join("casey-notes");

    let alex = LocalNotes::open_with_folder(
        fixture
            .path()
            .join("alex.sqlite")
            .to_string_lossy()
            .into_owned(),
        alex_folder.to_string_lossy().into_owned(),
    )?;
    alex.create_group("Household".into(), "Alex".into(), true)?;
    alex.synchronize().await?;

    let invite = alex.issue_invite("Casey".into())?;
    let casey = LocalNotes::open_with_folder(
        fixture
            .path()
            .join("casey.sqlite")
            .to_string_lossy()
            .into_owned(),
        casey_folder.to_string_lossy().into_owned(),
    )?;
    casey.enroll(invite, true).await?;
    casey.synchronize().await?;
    alex.synchronize().await?;

    // Concurrent asset creation at the same path on both peers.
    import_bytes(&alex, fixture.path(), "photo.bin", b"alex-photo")?;
    import_bytes(&casey, fixture.path(), "photo.bin", b"casey-photo")?;

    alex.synchronize().await?;
    casey.synchronize().await?;
    alex.reconcile_folder()?;

    // Delete on disk -> must stay deleted and never resurrect from duplicate UUID.
    fs::remove_file(alex_folder.join("photo.bin"))?;
    assert!(alex.reconcile_folder()?);
    assert!(!alex_folder.join("photo.bin").exists());
    assert_eq!(read_local_bytes(&alex, "photo.bin")?, None);
    assert!(!alex.reconcile_folder()?);
    assert!(!alex_folder.join("photo.bin").exists());

    alex.pause().await;
    casey.pause().await;
    Ok(())
}

// Finding #11: Displaced external edit in .household-write-{job} must be recovered even if a
// remote CRDT update changes the checkpoint before recovery runs.
#[test]
fn displaced_external_edit_survives_remote_update_before_recovery() -> Result<()> {
    let fixture = tempdir()?;
    let state_path = fixture.path().join("workspace.sqlite");
    let folder = fixture.path().join("notes");
    fs::create_dir_all(&folder)?;

    let mut store = CheckpointStore::open(&state_path)?;
    let root = MarkdownRoot::open(&folder)?;
    let path = WorkspacePath::parse("README.md")?;

    // Seed catalog + base note ("Base\n").
    let id = Uuid::new_v4();
    let catalog_doc = store.load(CATALOG_ROOM)?;
    Catalog::load(&catalog_doc.document)?.insert(&catalog_doc.document, id, &path)?;
    let room = format!("note/{id}");
    let checkpoint = store.load(&room)?;
    checkpoint
        .document
        .get_map("note")
        .insert("created", true)?;
    checkpoint
        .document
        .get_text("content")
        .insert(0, "Base\n")?;
    checkpoint.document.commit();
    let base_vv = checkpoint.document.oplog_vv();
    store.save_all(&[(CATALOG_ROOM, &catalog_doc), (&room, &checkpoint)])?;

    // Simulate a remote peer branching from base_vv and appending "Remote edit\n".
    let remote_doc = checkpoint
        .document
        .fork_at(&checkpoint.document.vv_to_frontiers(&base_vv))?;
    remote_doc.set_peer_id(store.author().wrapping_add(1))?;
    remote_doc
        .get_text("content")
        .update("Base\nRemote edit\n", Default::default())?;
    remote_doc.commit();
    let remote_updates = remote_doc.export(ExportMode::updates(&base_vv))?;

    // Local app edit prepends "App edit\n" and writes to disk, displacing an external edit
    // ("Base\nExternal edit\n") into `.household-write-{job}`.
    checkpoint
        .document
        .get_text("content")
        .update("App edit\nBase\n", Default::default())?;
    checkpoint.document.commit();
    let job_id = Uuid::new_v4();
    fs::write(folder.join("README.md"), "App edit\nBase\n")?;
    fs::write(
        folder.join(format!(".household-write-{job_id}")),
        "Base\nExternal edit\n",
    )?;

    // Remote update arrives BEFORE recovery runs, so checkpoint != disk text!
    checkpoint.document.import(&remote_updates)?;
    let pending_job = FileProjection {
        room: room.clone(),
        path: path.as_str().to_owned(),
        job: job_id,
        expected: Some(blake3::hash(b"Base\n").to_hex().to_string()),
        expected_version: base_vv.encode(),
        pending: true,
    };
    store.save_with_projection(&[(&room, &checkpoint)], Some(&pending_job))?;

    // Recovery must merge the displaced external edit without duplicating the app edit,
    // preserve the remote edit, and unlink the staging file.
    assert!(FolderProjection::new(&mut store, &root).reconcile_external(&path)?);

    let merged_disk = fs::read_to_string(folder.join("README.md"))?;
    let merged_crdt = store.load(&room)?.document.get_text("content").to_string();
    assert_eq!(merged_disk, merged_crdt);
    assert!(merged_disk.contains("App edit"), "{merged_disk}");
    assert!(merged_disk.contains("Remote edit"), "{merged_disk}");
    assert!(merged_disk.contains("External edit"), "{merged_disk}");
    assert_eq!(
        merged_disk.matches("App edit").count(),
        1,
        "app edit must not be duplicated: {merged_disk}"
    );
    assert!(
        !folder.join(format!(".household-write-{job_id}")).exists(),
        "staging file must be unlinked after recovery"
    );
    Ok(())
}

// Finding #12: Asset size limit must align with MAX_BATCH_SIZE so accepted assets always sync.
#[tokio::test]
async fn asset_size_limit_aligned_with_sync_batch_limit() -> Result<()> {
    let fixture = tempdir()?;
    let alex_folder = fixture.path().join("alex-notes");
    let casey_folder = fixture.path().join("casey-notes");

    let alex = LocalNotes::open_with_folder(
        fixture
            .path()
            .join("alex.sqlite")
            .to_string_lossy()
            .into_owned(),
        alex_folder.to_string_lossy().into_owned(),
    )?;
    alex.create_group("Household".into(), "Alex".into(), true)?;
    alex.synchronize().await?;

    // Disk-backed streaming blobs have no 6 MiB cap: a 10 MiB binary transfers cleanly.
    let large_blob = vec![0xABu8; 10 * 1024 * 1024];
    import_bytes(&alex, fixture.path(), "large-video.bin", &large_blob)?;

    let invite = alex.issue_invite("Casey".into())?;
    let casey = LocalNotes::open_with_folder(
        fixture
            .path()
            .join("casey.sqlite")
            .to_string_lossy()
            .into_owned(),
        casey_folder.to_string_lossy().into_owned(),
    )?;
    casey.enroll(invite, true).await?;
    casey.synchronize().await?;
    alex.synchronize().await?;

    assert_eq!(
        read_local_bytes(&casey, "large-video.bin")?,
        Some(large_blob)
    );

    alex.pause().await;
    casey.pause().await;
    Ok(())
}

#[test]
fn reconcile_folder_yields_store_mutex_across_chunks() -> Result<()> {
    use std::sync::{Arc, Barrier};
    use std::time::{Duration, Instant};

    let fixture = tempdir()?;
    let folder = fixture.path().join("notes");
    std::fs::create_dir_all(&folder)?;
    for i in 0..320 {
        std::fs::write(
            folder.join(format!("note-{i:04}.md")),
            format!("# Note {i}\nBody content for note {i}.\n"),
        )?;
    }

    let local = Arc::new(LocalNotes::open_with_folder(
        fixture
            .path()
            .join("workspace.sqlite")
            .to_string_lossy()
            .into_owned(),
        folder.to_string_lossy().into_owned(),
    )?);

    let barrier = Arc::new(Barrier::new(2));
    let bg_local = Arc::clone(&local);
    let bg_barrier = Arc::clone(&barrier);
    let bg = std::thread::spawn(move || {
        bg_barrier.wait();
        let start = Instant::now();
        let changed = bg_local.reconcile_folder().expect("reconcile_folder");
        (changed, start.elapsed())
    });

    barrier.wait();
    std::thread::sleep(Duration::from_millis(2));
    let probe_start = Instant::now();
    let _ = local.group_id()?;
    let probe_wait = probe_start.elapsed();

    let (changed, reconcile_elapsed) = bg.join().expect("bg thread");
    assert!(!changed, "idle reconcile should report changed=false");
    assert!(
        probe_wait < Duration::from_millis(500),
        "concurrent group_id() waited {probe_wait:?} during {reconcile_elapsed:?} reconcile"
    );
    Ok(())
}

#[tokio::test]
async fn folder_disk_rename_and_delete_preserve_or_prune_plugin_sidecar_data() -> Result<()> {
    use notes_peer::{
        checkpoint::CheckpointStore,
        plugins::note_data::{PLUGIN_DATA_ROOM, PluginDataCatalog, plugin_data_room},
        workspace::{CATALOG_ROOM, Catalog},
    };
    use rusqlite::Connection;

    let fixture = tempdir()?;
    let alex_db = fixture.path().join("alex.sqlite");
    let alex_folder = fixture.path().join("alex-notes");
    let casey_db = fixture.path().join("casey.sqlite");
    fs::create_dir_all(alex_folder.join("projects/spiti"))?;

    let alex = LocalNotes::open_with_folder(
        alex_db.to_string_lossy().into_owned(),
        alex_folder.to_string_lossy().into_owned(),
    )?;
    alex.create_group("Home".into(), "Alex".into(), true)?;
    alex.synchronize().await?;
    let note_id_at = |db_path: &std::path::Path, storage_path: &str| -> Result<uuid::Uuid> {
        let store = CheckpointStore::open(db_path)?;
        let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        Ok(catalog
            .entries()
            .find(|e| e.path.as_str() == storage_path)
            .map(|e| e.document)
            .unwrap())
    };
    let read_entries = |db_path: &std::path::Path,
                        storage_path: &str,
                        logical_path: &str,
                        plugin_id: &str|
     -> Result<Vec<notes_peer::spiti_plugin_api::PluginNoteEntry>> {
        use notes_peer::plugins::note_data::LoroPluginNoteStore;
        use notes_peer::spiti_plugin_api::PluginNoteStore;
        let id = note_id_at(db_path, storage_path)?;
        let store = std::sync::Mutex::new(CheckpointStore::open(db_path)?);
        Ok(
            LoroPluginNoteStore::new(&store, id, logical_path.to_owned())
                .read_entries(plugin_id)?,
        )
    };

    alex.save_note(
        "projects/spiti/browser-session-2026-12-27.md".into(),
        "---\ntype: browser-session\n---\n# Browser session 2026-12-27\n".into(),
    )?;
    let original_id = note_id_at(&alex_db, "projects/spiti/browser-session-2026-12-27.md")?;
    {
        use notes_peer::plugins::note_data::LoroPluginNoteStore;
        use notes_peer::spiti_plugin_api::PluginNoteStore;
        let store = std::sync::Mutex::new(CheckpointStore::open(&alex_db)?);
        LoroPluginNoteStore::new(
            &store,
            original_id,
            "/projects/spiti/browser-session-2026-12-27".to_owned(),
        )
        .upsert_entry("browser", "tab:t1", r#"{"url":"https://example.com"}"#)?;
    }

    // Enroll a second peer so we also verify rename + delete cleanup replicate cleanly.
    let invite = alex.issue_invite("Casey".into())?;
    let casey = LocalNotes::open(casey_db.to_string_lossy().into_owned())?;
    casey.enroll(invite, true).await?;
    casey.synchronize().await?;
    alex.synchronize().await?;
    assert_eq!(
        read_entries(
            &casey_db,
            "projects/spiti/browser-session-2026-12-27.md",
            "/projects/spiti/browser-session-2026-12-27",
            "browser",
        )?
        .len(),
        1
    );

    // 1. User renames the .md file on disk (Finder / shell mv) and reconciles.
    fs::rename(
        alex_folder.join("projects/spiti/browser-session-2026-12-27.md"),
        alex_folder.join("projects/spiti/researching-competitors.md"),
    )?;
    let changed = alex.reconcile_folder()?;
    assert!(changed, "disk rename should report changed=true");
    assert!(
        !alex.reconcile_folder()?,
        "second reconcile_folder after disk rename must be idempotent"
    );

    let moved_id = note_id_at(&alex_db, "projects/spiti/researching-competitors.md")?;
    assert_eq!(
        moved_id, original_id,
        "disk rename + reconcile_folder must preserve note UUID"
    );
    let after_rename = read_entries(
        &alex_db,
        "projects/spiti/researching-competitors.md",
        "/projects/spiti/researching-competitors",
        "browser",
    )?;
    assert_eq!(after_rename.len(), 1);
    assert_eq!(after_rename[0].key, "tab:t1");

    // 2. Rename the entire parent folder on disk and reconcile.
    fs::rename(
        alex_folder.join("projects/spiti"),
        alex_folder.join("projects/spiti-renamed"),
    )?;
    assert!(alex.reconcile_folder()?);
    assert!(!alex.reconcile_folder()?);
    assert_eq!(
        read_entries(
            &alex_db,
            "projects/spiti-renamed/researching-competitors.md",
            "/projects/spiti-renamed/researching-competitors",
            "browser",
        )?
        .len(),
        1
    );

    // Sync rename to Casey and confirm Casey sees plugin data at the new path.
    casey.synchronize().await?;
    alex.synchronize().await?;
    assert_eq!(
        read_entries(
            &casey_db,
            "projects/spiti-renamed/researching-competitors.md",
            "/projects/spiti-renamed/researching-competitors",
            "browser",
        )?
        .len(),
        1
    );

    // 3. Delete the .md file on disk, reconcile, and sync to Casey.
    fs::remove_file(alex_folder.join("projects/spiti-renamed/researching-competitors.md"))?;
    assert!(alex.reconcile_folder()?);

    for (label, db_path) in [("alex", &alex_db)] {
        let store = CheckpointStore::open(db_path)?;
        assert!(
            !store.contains(&plugin_data_room(original_id))?,
            "{label} must remove orphaned plugin/<uuid> checkpoint on disk delete"
        );
        let active = PluginDataCatalog::active_note_ids(&store.load(PLUGIN_DATA_ROOM)?.document);
        assert!(
            active.is_empty(),
            "{label} PLUGIN_DATA_ROOM must be empty after delete, found {active:?}"
        );
    }

    // Sync delete to Casey -> Casey drops plugin/<uuid> and dead UUID from PLUGIN_DATA_ROOM too.
    casey.synchronize().await?;
    alex.synchronize().await?;
    casey.synchronize().await?;
    {
        let store = CheckpointStore::open(&casey_db)?;
        assert!(
            !store.contains(&plugin_data_room(original_id))?,
            "remote peer must prune orphaned plugin/<uuid> checkpoint when tombstone syncs"
        );
        let active = PluginDataCatalog::active_note_ids(&store.load(PLUGIN_DATA_ROOM)?.document);
        assert!(
            active.is_empty(),
            "remote peer PLUGIN_DATA_ROOM must remove dead UUID, found {active:?}"
        );
        let conn = Connection::open(&casey_db)?;
        let rows: i64 = conn.query_row(
            "SELECT COUNT(*) FROM room_checkpoint WHERE room LIKE 'plugin/%'",
            [],
            |r| r.get(0),
        )?;
        assert_eq!(rows, 0);
    }

    alex.pause().await;
    casey.pause().await;
    Ok(())
}
