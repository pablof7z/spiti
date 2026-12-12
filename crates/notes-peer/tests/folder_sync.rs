use std::{fs, time::Duration};

use anyhow::Result;
use notes_peer::{LocalNotes, PeerNoteWrite};
use tempfile::tempdir;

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

    // Pre-existing .md files were imported into CRDT.
    let notes = local.notes()?;
    let by_path = |p: &str| notes.iter().find(|n| n.path == p);
    let readme = by_path("README.md").expect("README.md imported");
    assert_eq!(readme.markdown, "# Home\nPre-existing");
    assert!(readme.updated_at_ms > 0);
    assert_eq!(
        by_path("Trips/packing.md")
            .expect("Trips/packing.md imported")
            .markdown,
        "- Passport\n"
    );

    // Pre-existing CRDT note was projected to disk.
    assert_eq!(fs::read_to_string(folder.join("groceries.md"))?, "- Oat milk\n");

    // LocalNotes::reconcile_folder must not pollute user folders with .household.json.
    assert!(!folder.join(".household.json").exists());

    // Steady-state reconcile returns false.
    assert!(!local.reconcile_folder()?);

    // Opening with a non-existent folder creates it automatically.
    let missing_folder = fixture.path().join("brand-new-folder");
    let _created = LocalNotes::open_with_folder(
        fixture.path().join("other.sqlite").to_string_lossy().into_owned(),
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
        fixture.path().join("alex.sqlite").to_string_lossy().into_owned(),
        fixture.path().join("alex-notes").to_string_lossy().into_owned(),
    )?;
    let alex_folder = fixture.path().join("alex-notes");

    alex.create_group("Household".into(), "Alex".into(), true)?;
    alex.synchronize().await?;
    alex.save_note("README.md".into(), "Title\nBody line\n".into())?;

    let invite = alex.issue_invite("Casey".into())?;
    let casey_folder = fixture.path().join("casey-notes");
    let casey = LocalNotes::open_with_folder(
        fixture.path().join("casey.sqlite").to_string_lossy().into_owned(),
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
