use std::sync::Arc;

use notes_peer::{
    DevicePairingHost, LocalNotes, WorkspaceError, is_valid_pairing_token,
    linked_devices_at_state_path, pair_with_device, remove_device_at_state_path,
};
use tempfile::tempdir;
use uuid::Uuid;

fn open_notes(dir: &tempfile::TempDir, name: &str) -> (String, Arc<LocalNotes>) {
    let path = dir.path().join(name).to_string_lossy().into_owned();
    let notes = Arc::new(LocalNotes::open(path.clone()).expect("open notes"));
    (path, notes)
}

#[tokio::test]
async fn multi_group_pairing_links_same_person_and_skips_existing_groups() {
    let host_dir = tempdir().unwrap();
    let (_, group1_host) = open_notes(&host_dir, "group1.sqlite");
    let (group2_path, group2_host) = open_notes(&host_dir, "group2.sqlite");

    let host_device_id = Uuid::new_v4().to_string();
    group1_host
        .create_group("Home".into(), "Alice".into(), true)
        .unwrap();
    group1_host
        .set_device_metadata(
            host_device_id.clone(),
            "Alice iPhone".into(),
            Some("iphone".into()),
        )
        .unwrap();

    group2_host
        .create_group("Cabin".into(), "Alice".into(), true)
        .unwrap();
    group2_host
        .set_device_metadata(
            host_device_id.clone(),
            "Alice iPhone".into(),
            Some("iphone".into()),
        )
        .unwrap();
    let group1_id = group1_host.group_id().unwrap().unwrap();
    let group2_id = group2_host.group_id().unwrap().unwrap();
    drop(group2_host); // Group 2 is inactive on disk

    // Start live pairing host covering active Group 1 + inactive Group 2
    let host = DevicePairingHost::start(
        Some(group1_host.clone()),
        vec![group2_path.clone()],
        "Alice".into(),
        Some(vec![1, 2, 3, 4]),
        true,
    )
    .await
    .unwrap();
    let token = host.pairing_token();
    assert!(is_valid_pairing_token(token.clone()));

    let laptop_device_id = Uuid::new_v4().to_string();
    let host_task = tokio::spawn({
        let host = host.clone();
        async move { host.wait_for_pairing().await }
    });

    let transfer = pair_with_device(
        token,
        laptop_device_id.clone(),
        "Alice Mac".into(),
        Some("mac".into()),
        vec![],
        true,
    )
    .await
    .unwrap();

    let paired_name = host_task.await.unwrap().unwrap();
    assert_eq!(paired_name, "Alice Mac");
    assert_eq!(transfer.display_name, "Alice");
    assert_eq!(transfer.avatar, Some(vec![1, 2, 3, 4]));
    assert_eq!(transfer.groups.len(), 2);
    assert!(transfer.skipped_group_ids.is_empty());

    // Enroll both transferred groups on Laptop
    let laptop_dir = tempdir().unwrap();
    for bundle in &transfer.groups {
        let (_, laptop_notes) = open_notes(&laptop_dir, &format!("{}.sqlite", bundle.group_id));
        laptop_notes
            .enroll_paired(
                bundle.secret_key.clone(),
                bundle.people_snapshot.clone(),
                laptop_device_id.clone(),
                "Alice Mac".into(),
                Some("mac".into()),
                true,
            )
            .unwrap();
        let roster = laptop_notes.roster().unwrap().unwrap();
        // Initial sync must remain incomplete after enroll_paired until CATALOG_ROOM arrives
        // so SeenChangeStore does not bootstrap empty and mark every household note unseen.
        assert!(!laptop_notes.sync_snapshot().is_initial_sync_complete);
        // Still exactly 1 person ("Alice") with 2 active endpoints!
        assert_eq!(roster.members.len(), 1);
        assert_eq!(roster.members[0].name, "Alice");
        assert_eq!(roster.members[0].endpoints.len(), 2);

        let devices = laptop_notes.linked_devices().unwrap();
        assert_eq!(devices.len(), 2);
        assert!(
            devices
                .iter()
                .any(|d| d.device_name.as_deref() == Some("Alice iPhone"))
        );
        assert!(
            devices
                .iter()
                .any(|d| d.device_name.as_deref() == Some("Alice Mac") && d.is_current_endpoint)
        );
    }

    // Re-pairing when target already belongs to Group 1 skips Group 1 and only transfers Group 2
    let host2 = DevicePairingHost::start(
        Some(group1_host.clone()),
        vec![group2_path.clone()],
        "Alice".into(),
        None,
        true,
    )
    .await
    .unwrap();
    let token2 = host2.pairing_token();
    let host2_task = tokio::spawn({
        let host2 = host2.clone();
        async move { host2.wait_for_pairing().await }
    });
    let transfer2 = pair_with_device(
        token2,
        Uuid::new_v4().to_string(),
        "Alice iPad".into(),
        Some("ipad".into()),
        vec![group1_id.clone()],
        true,
    )
    .await
    .unwrap();
    let _ = host2_task.await.unwrap().unwrap();
    assert_eq!(transfer2.skipped_group_ids, vec![group1_id]);
    assert_eq!(transfer2.groups.len(), 1);
    assert_eq!(transfer2.groups[0].group_id, group2_id);
}

#[tokio::test]
async fn remove_device_revokes_peer_preserves_history_and_rejects_self_removal() {
    let dir = tempdir().unwrap();
    let (host_path, phone) = open_notes(&dir, "phone.sqlite");
    let (_, laptop) = open_notes(&dir, "laptop.sqlite");

    let phone_device_id = Uuid::new_v4().to_string();
    let laptop_device_id = Uuid::new_v4().to_string();

    phone
        .create_group("Home".into(), "Alice".into(), true)
        .unwrap();
    phone
        .set_device_metadata(
            phone_device_id.clone(),
            "Alice iPhone".into(),
            Some("iphone".into()),
        )
        .unwrap();
    phone
        .save_note("plan.md".into(), "# Plan\nWritten on iPhone".into())
        .unwrap();

    // Pair laptop to phone
    let host = DevicePairingHost::start(Some(phone.clone()), vec![], "Alice".into(), None, true)
        .await
        .unwrap();
    let token = host.pairing_token();
    let host_task = tokio::spawn({
        let host = host.clone();
        async move { host.wait_for_pairing().await }
    });
    let transfer = pair_with_device(
        token,
        laptop_device_id.clone(),
        "Alice Mac".into(),
        Some("mac".into()),
        vec![],
        true,
    )
    .await
    .unwrap();
    let _ = host_task.await.unwrap().unwrap();

    let bundle = &transfer.groups[0];
    laptop
        .enroll_paired(
            bundle.secret_key.clone(),
            bundle.people_snapshot.clone(),
            laptop_device_id.clone(),
            "Alice Mac".into(),
            Some("mac".into()),
            true,
        )
        .unwrap();

    // Verify self-device removal is rejected
    let self_err = phone.remove_device(Some(phone_device_id.clone()), None);
    assert!(self_err.is_err());

    // Remove laptop from phone
    assert!(
        phone
            .remove_device(Some(laptop_device_id.clone()), None)
            .unwrap()
    );
    // Idempotent second removal returns Ok(false)
    assert!(
        !phone
            .remove_device(Some(laptop_device_id.clone()), None)
            .unwrap()
    );

    // Phone's linked_devices now lists only phone; roster still has 1 active Alice with 1 endpoint
    let devices = phone.linked_devices().unwrap();
    assert_eq!(devices.len(), 1);
    assert_eq!(
        devices[0].device_id.as_deref(),
        Some(phone_device_id.as_str())
    );
    let roster = phone.roster().unwrap().unwrap();
    assert_eq!(roster.members.len(), 1);
    assert!(roster.members[0].active);
    assert_eq!(roster.members[0].endpoints.len(), 1);

    // Historical note_changes authored on phone still attribute to Alice
    let changes = phone.note_changes("plan.md".into()).unwrap();
    assert_eq!(changes.len(), 1);
    assert_eq!(changes[0].author_name.as_deref(), Some("Alice"));

    // State-path helper works on inactive store too
    let devices_from_path = linked_devices_at_state_path(host_path.clone()).unwrap();
    assert_eq!(devices_from_path.len(), 1);
    assert!(!remove_device_at_state_path(host_path, Some(laptop_device_id), None).unwrap());
}

#[tokio::test]
async fn pairing_cancel_closes_listener_cleanly() {
    let dir = tempdir().unwrap();
    let (_, phone) = open_notes(&dir, "phone.sqlite");
    phone
        .create_group("Home".into(), "Alice".into(), true)
        .unwrap();

    let host = DevicePairingHost::start(Some(phone), vec![], "Alice".into(), None, true)
        .await
        .unwrap();
    host.cancel();
    let result = host.wait_for_pairing().await;
    assert!(matches!(result, Err(WorkspaceError::Unavailable)));
}
