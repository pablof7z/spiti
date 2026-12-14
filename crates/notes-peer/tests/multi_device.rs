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

#[tokio::test]
async fn paired_device_synchronizes_active_and_inactive_groups_and_loses_inactive_access_on_revocation()
 {
    let dir = tempdir().unwrap();
    let (_, phone_group1) = open_notes(&dir, "phone_group1.sqlite");
    let (phone_group2_path, phone_group2) = open_notes(&dir, "phone_group2.sqlite");
    let (_, daemon_group2) = open_notes(&dir, "daemon_group2.sqlite");
    let (_, laptop_group1) = open_notes(&dir, "laptop_group1.sqlite");
    let (_, laptop_group2) = open_notes(&dir, "laptop_group2.sqlite");

    let phone_device_id = Uuid::new_v4().to_string();
    let laptop_device_id = Uuid::new_v4().to_string();

    // Group 1 (active on phone): phone is founder and listening on loopback.
    phone_group1
        .create_group("Home".into(), "Alice".into(), true)
        .unwrap();
    phone_group1
        .set_device_metadata(
            phone_device_id.clone(),
            "Alice iPhone".into(),
            Some("iphone".into()),
        )
        .unwrap();
    phone_group1
        .save_note("home.md".into(), "# Home\nWritten on iPhone".into())
        .unwrap();
    phone_group1.start_sync().await.unwrap();

    // Group 2 (inactive on phone): hosted by an always-on peer (`daemon_group2`).
    daemon_group2
        .create_group("Cabin".into(), "Bob".into(), true)
        .unwrap();
    daemon_group2
        .save_note("cabin.md".into(), "# Cabin\nWritten by Bob".into())
        .unwrap();
    daemon_group2.start_sync().await.unwrap();

    let invite = daemon_group2.issue_invite("Alice".into()).unwrap();
    phone_group2.enroll(invite, true).await.unwrap();
    phone_group2
        .set_device_metadata(
            phone_device_id.clone(),
            "Alice iPhone".into(),
            Some("iphone".into()),
        )
        .unwrap();
    phone_group2.synchronize().await.unwrap();
    let group1_id = phone_group1.group_id().unwrap().unwrap();
    let group2_id = phone_group2.group_id().unwrap().unwrap();
    // Switch away from Group 2 so it is inactive on disk.
    phone_group2.pause().await;
    drop(phone_group2);

    // Pair laptop with phone covering active Group 1 + inactive Group 2.
    let host = DevicePairingHost::start(
        Some(phone_group1.clone()),
        vec![phone_group2_path.clone()],
        "Alice".into(),
        None,
        true,
    )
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
    let paired_name = host_task.await.unwrap().unwrap();
    assert_eq!(paired_name, "Alice Mac");
    assert_eq!(transfer.groups.len(), 2);

    // Inactive Group 2's PEOPLE_ROOM update must already be propagated to `daemon_group2`
    // without phone switching back to Group 2.
    let daemon_roster = daemon_group2.roster().unwrap().unwrap();
    let alice_on_daemon = daemon_roster
        .members
        .iter()
        .find(|m| m.name == "Alice")
        .expect("Alice on daemon");
    assert_eq!(
        alice_on_daemon.endpoints.len(),
        2,
        "daemon should immediately learn laptop's endpoint for inactive Group 2"
    );

    // Enroll both groups on laptop and verify post-pairing synchronize() works on both!
    let b1 = transfer
        .groups
        .iter()
        .find(|g| g.group_id == group1_id)
        .unwrap();
    let b2 = transfer
        .groups
        .iter()
        .find(|g| g.group_id == group2_id)
        .unwrap();

    laptop_group1
        .enroll_paired(
            b1.secret_key.clone(),
            b1.people_snapshot.clone(),
            laptop_device_id.clone(),
            "Alice Mac".into(),
            Some("mac".into()),
            true,
        )
        .unwrap();
    laptop_group1.synchronize().await.unwrap();
    assert!(laptop_group1.sync_snapshot().is_initial_sync_complete);
    let laptop_g1_notes = laptop_group1.notes().unwrap();
    assert_eq!(laptop_g1_notes.len(), 1);
    assert_eq!(laptop_g1_notes[0].path, "home.md");
    assert_eq!(laptop_g1_notes[0].markdown, "# Home\nWritten on iPhone");

    laptop_group1
        .save_note("from-mac.md".into(), "Created on Mac".into())
        .unwrap();
    laptop_group1.synchronize().await.unwrap();
    assert!(
        phone_group1
            .notes()
            .unwrap()
            .iter()
            .any(|n| n.path == "from-mac.md" && n.markdown == "Created on Mac")
    );

    laptop_group2
        .enroll_paired(
            b2.secret_key.clone(),
            b2.people_snapshot.clone(),
            laptop_device_id.clone(),
            "Alice Mac".into(),
            Some("mac".into()),
            true,
        )
        .unwrap();
    laptop_group2.synchronize().await.unwrap();
    assert!(laptop_group2.sync_snapshot().is_initial_sync_complete);
    let laptop_g2_notes = laptop_group2.notes().unwrap();
    assert_eq!(laptop_g2_notes.len(), 1);
    assert_eq!(laptop_g2_notes[0].path, "cabin.md");
    assert_eq!(laptop_g2_notes[0].markdown, "# Cabin\nWritten by Bob");

    // Revoke laptop from inactive Group 2 via state-path helper (without opening Group 2).
    assert!(
        remove_device_at_state_path(
            phone_group2_path.clone(),
            Some(laptop_device_id.clone()),
            None,
        )
        .unwrap()
    );

    // Wait for daemon_group2 to receive the propagated revocation.
    tokio::time::timeout(std::time::Duration::from_secs(5), async {
        let mut rev = daemon_group2.sync_snapshot().revision;
        loop {
            let roster = daemon_group2.roster().unwrap().unwrap();
            let alice = roster.members.iter().find(|m| m.name == "Alice").unwrap();
            if alice.endpoints.len() == 1 {
                break;
            }
            rev = daemon_group2.wait_for_sync_change(rev).await;
        }
    })
    .await
    .expect("daemon should receive propagated PEOPLE_ROOM revocation for inactive group");

    // Revoked laptop must immediately lose sync access to inactive Group 2.
    let revoked_sync = laptop_group2.synchronize().await;
    assert!(
        matches!(revoked_sync, Err(WorkspaceError::ApprovalRequired)),
        "expected ApprovalRequired for revoked device, got {revoked_sync:?}"
    );

    phone_group1.pause().await;
    daemon_group2.pause().await;
    laptop_group1.pause().await;
    laptop_group2.pause().await;
}

#[tokio::test]
async fn pairing_host_surfaces_inactive_group_errors_instead_of_skipping() {
    let dir = tempdir().unwrap();
    let (_, phone) = open_notes(&dir, "phone.sqlite");
    phone
        .create_group("Home".into(), "Alice".into(), true)
        .unwrap();

    // Missing inactive state path must surface an error rather than being silently skipped.
    let missing_path = dir
        .path()
        .join("does-not-exist.sqlite")
        .to_string_lossy()
        .into_owned();
    let host = DevicePairingHost::start(
        Some(phone.clone()),
        vec![missing_path],
        "Alice".into(),
        None,
        true,
    )
    .await
    .unwrap();
    let token = host.pairing_token();
    let host_task = tokio::spawn({
        let host = host.clone();
        async move { host.wait_for_pairing().await }
    });

    let client_result = pair_with_device(
        token,
        Uuid::new_v4().to_string(),
        "Alice Mac".into(),
        Some("mac".into()),
        vec![],
        true,
    )
    .await;
    assert!(client_result.is_err());

    let host_result = host_task.await.unwrap();
    assert!(
        matches!(host_result, Err(WorkspaceError::Open)),
        "expected WorkspaceError::Open for missing inactive group, got {host_result:?}"
    );
    // Active group must not have been mutated with a ghost peer.
    assert_eq!(phone.linked_devices().unwrap().len(), 1);
}

#[tokio::test]
async fn pairing_host_leaves_no_ghost_peers_when_transfer_fails() {
    use bytes::Bytes;
    use futures_util::SinkExt;
    use tokio_util::codec::{FramedWrite, LengthDelimitedCodec};

    let dir = tempdir().unwrap();
    let (_, phone) = open_notes(&dir, "phone.sqlite");
    phone
        .create_group("Home".into(), "Alice".into(), true)
        .unwrap();

    let host = DevicePairingHost::start(Some(phone.clone()), vec![], "Alice".into(), None, true)
        .await
        .unwrap();
    let token = host.pairing_token();
    let invite = notes_peer::pairing::PairingInvite::decode(&token).unwrap();

    let host_task = tokio::spawn({
        let host = host.clone();
        async move { host.wait_for_pairing().await }
    });

    // Connect with a valid token, send a valid PairRequest, and immediately close the
    // connection so the host's writer.send / finish fails.
    let client_ep = notes_peer::transport::PeerNetwork::Loopback
        .bind_with_alpn(
            iroh::SecretKey::generate(),
            0,
            notes_peer::transport::PAIRING_ALPN,
        )
        .await
        .unwrap();
    let conn = client_ep
        .connect(invite.addr(), notes_peer::transport::PAIRING_ALPN)
        .await
        .unwrap();
    let (send, mut recv) = conn.open_bi().await.unwrap();
    // Stop receiving immediately so the host's send stream is reset.
    let _ = recv.stop(0u32.into());
    let mut writer = FramedWrite::new(send, LengthDelimitedCodec::new());
    let request = serde_json::json!({
        "version": 1,
        "token": invite.token,
        "device_id": Uuid::new_v4(),
        "device_name": "Ghost Mac",
        "device_class": "mac",
        "existing_group_ids": []
    });
    writer
        .send(Bytes::from(serde_json::to_vec(&request).unwrap()))
        .await
        .unwrap();
    conn.close(1u32.into(), b"client dropped before response");
    client_ep.close().await;

    // Give host a moment to process the dropped connection, then cancel.
    tokio::time::sleep(std::time::Duration::from_millis(100)).await;
    host.cancel();
    let host_result = host_task.await.unwrap();
    assert!(matches!(host_result, Err(WorkspaceError::Unavailable)));

    // Zero ghost peers should have been persisted in phone's PEOPLE_ROOM.
    assert_eq!(phone.linked_devices().unwrap().len(), 1);
    let roster = phone.roster().unwrap().unwrap();
    assert_eq!(roster.members[0].endpoints.len(), 1);
}
