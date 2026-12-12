use std::fs;

use notes_peer::{LocalNotes, group::GroupPeer};
use tempfile::tempdir;

#[tokio::test]
async fn remote_version_and_initial_sync_complete_track_collaborator_edits() {
    let dir_a = tempdir().unwrap();
    let dir_b = tempdir().unwrap();
    let db_a = dir_a.path().join("a.sqlite").to_string_lossy().into_owned();
    let db_b = dir_b.path().join("b.sqlite").to_string_lossy().into_owned();

    let peer_a = LocalNotes::open(db_a).unwrap();
    assert!(!peer_a.sync_snapshot().is_initial_sync_complete);

    peer_a
        .create_group("Home".into(), "Alex".into(), true)
        .unwrap();
    assert!(peer_a.sync_snapshot().is_initial_sync_complete);
    peer_a.synchronize().await.unwrap();

    peer_a
        .save_note("path1/path2/path3.md".into(), "# Nested\nInitial".into())
        .unwrap();
    let notes_a = peer_a.notes().unwrap();
    assert_eq!(notes_a.len(), 1);
    assert!(notes_a[0].remote_version.is_empty());
    assert!(!notes_a[0].note_id.is_empty());
    assert_eq!(
        notes_a[0].content_hash,
        blake3::hash(b"# Nested\nInitial").to_hex().to_string()
    );

    let invite = peer_a.issue_invite("Casey".into()).unwrap();
    let peer_b = LocalNotes::open(db_b).unwrap();
    peer_b.enroll(invite, true).await.unwrap();
    // Before initial sync downloads catalog and notes, is_initial_sync_complete MUST be false.
    assert!(!peer_b.sync_snapshot().is_initial_sync_complete);

    peer_b.synchronize().await.unwrap();
    assert!(peer_b.sync_snapshot().is_initial_sync_complete);

    let notes_b = peer_b.notes().unwrap();
    assert_eq!(notes_b.len(), 1);
    assert!(!notes_b[0].remote_version.is_empty());

    // Casey edits the nested file and syncs back to Alex.
    peer_b
        .save_note(
            "path1/path2/path3.md".into(),
            "# Nested\nEdited by Casey".into(),
        )
        .unwrap();
    peer_b.synchronize().await.unwrap();
    peer_a.synchronize().await.unwrap();

    let after_remote = peer_a.notes().unwrap();
    assert_eq!(after_remote.len(), 1);
    let rev1 = after_remote[0].remote_version.clone();
    assert!(!rev1.is_empty());

    // Alex editing locally must not change remote_version on Alex's device.
    peer_a
        .save_note(
            "path1/path2/path3.md".into(),
            "# Nested\nEdited by Casey and Alex".into(),
        )
        .unwrap();
    let after_local = peer_a.notes().unwrap();
    assert_eq!(after_local[0].remote_version, rev1);

    // A second edit by Casey advances remote_version.
    peer_b.synchronize().await.unwrap();
    peer_b
        .save_note(
            "path1/path2/path3.md".into(),
            "# Nested\nSecond edit by Casey".into(),
        )
        .unwrap();
    peer_b.synchronize().await.unwrap();
    peer_a.synchronize().await.unwrap();
    let after_remote_2 = peer_a.notes().unwrap();
    assert_ne!(after_remote_2[0].remote_version, rev1);

    peer_a.pause().await;
    peer_b.pause().await;
}

#[tokio::test]
async fn mac_ephemeral_folder_reconcile_forks_are_attributed_to_same_member() {
    let dir_mac = tempdir().unwrap();
    let folder_mac = dir_mac.path().join("notes");
    fs::create_dir_all(&folder_mac).unwrap();
    let db_mac = dir_mac
        .path()
        .join("mac.sqlite")
        .to_string_lossy()
        .into_owned();
    let folder_str = folder_mac.to_string_lossy().into_owned();

    let mac = LocalNotes::open_with_folder(db_mac.clone(), folder_str.clone()).unwrap();
    mac.create_group("Home".into(), "Alex".into(), true)
        .unwrap();
    mac.synchronize().await.unwrap();
    mac.save_note("path1/path2/path3.md".into(), "# Nested\nv1".into())
        .unwrap();

    // Simulate a concurrent external disk edit on the same Mac before save_note runs,
    // which forces FolderProjection::reconcile_external to fork under an ephemeral Loro peer ID.
    let file_path = folder_mac.join("path1/path2/path3.md");
    fs::write(&file_path, "# Nested\nv1-from-obsidian").unwrap();
    mac.save_note("path1/path2/path3.md".into(), "# Nested\nv2-in-app".into())
        .unwrap();

    let notes_mac = mac.notes().unwrap();
    assert_eq!(notes_mac.len(), 1);
    assert_eq!(
        notes_mac[0].remote_version, "",
        "Same-Mac ephemeral fork must not appear as remote_version on the Mac"
    );

    // Also attach a second device belonging to the SAME member (Alex's iPhone) and sync.
    let invite = mac.issue_invite("Alex iPhone".into()).unwrap();
    // Reassign the invited peer to Alex's existing GroupPerson so both devices share current_member_id.
    let mut people_file = mac.people_file().unwrap().unwrap();
    let alex_id = people_file
        .people
        .iter()
        .find(|p| p.name == "Alex")
        .unwrap()
        .id;
    let extra_person_id = people_file
        .people
        .iter()
        .find(|p| p.name == "Alex iPhone")
        .unwrap()
        .id;
    for peer in &mut people_file.peers {
        if peer.person == Some(extra_person_id) {
            peer.person = Some(alex_id);
        }
    }
    people_file.people.retain(|p| p.id != extra_person_id);
    mac.replace_people_file(people_file).unwrap();

    let dir_iphone = tempdir().unwrap();
    let db_iphone = dir_iphone
        .path()
        .join("iphone.sqlite")
        .to_string_lossy()
        .into_owned();
    let iphone = LocalNotes::open(db_iphone).unwrap();
    iphone.enroll(invite, true).await.unwrap();
    iphone.synchronize().await.unwrap();

    let notes_iphone = iphone.notes().unwrap();
    assert_eq!(notes_iphone.len(), 1);
    assert_eq!(
        notes_iphone[0].remote_version, "",
        "Same-member Mac ephemeral fork must not appear as remote_version on Alex's iPhone"
    );

    // Verify GroupPeer round-trip backward compatibility without extra_loro_peer_ids.
    let legacy_json = format!(
        r#"{{"endpoint":"{}","person":null,"loro_peer_id":"42"}}"#,
        mac.endpoint_id()
    );
    let parsed: GroupPeer = serde_json::from_str(&legacy_json).unwrap();
    assert!(parsed.extra_loro_peer_ids.is_empty());

    mac.pause().await;
    iphone.pause().await;
}
