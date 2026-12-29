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
    struct RevocationSyncObserver {
        tx: tokio::sync::watch::Sender<u64>,
    }
    impl notes_peer::RevisionObserver for RevocationSyncObserver {
        fn on_revision(&self, revision: u64) {
            self.tx.send_replace(revision);
        }
        fn on_closed(&self, _reason: notes_peer::StreamCloseReason) {}
    }
    tokio::time::timeout(std::time::Duration::from_secs(5), async {
        let (tx, mut rx) = tokio::sync::watch::channel(0u64);
        let _sub = daemon_group2
            .subscribe_sync_changes(std::sync::Arc::new(RevocationSyncObserver { tx }))
            .await;
        loop {
            let roster = daemon_group2.roster().unwrap().unwrap();
            let alice = roster.members.iter().find(|m| m.name == "Alice").unwrap();
            if alice.endpoints.len() == 1 {
                break;
            }
            let _ = rx.changed().await;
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
        "version": 2,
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

#[tokio::test]
async fn selective_pairing_commits_only_selected_group_with_path_scope_and_syncs_in_scope() {
    use notes_peer::{GroupPairingSelection, start_selective_pairing};

    let dir = tempdir().unwrap();
    let (_, personal_host) = open_notes(&dir, "personal.sqlite");
    let (family_path, family_host) = open_notes(&dir, "family.sqlite");

    let host_device_id = Uuid::new_v4().to_string();
    personal_host
        .create_group("Personal".into(), "Alice".into(), true)
        .unwrap();
    personal_host
        .set_device_metadata(
            host_device_id.clone(),
            "Alice iPhone".into(),
            Some("iphone".into()),
        )
        .unwrap();
    personal_host
        .save_note("home.md".into(), "# Home".into())
        .unwrap();
    personal_host
        .save_note(
            "journal/2026-12-21.md".into(),
            "# Dec 21\nMorning walk".into(),
        )
        .unwrap();
    personal_host
        .save_note("secret/taxes.md".into(), "# Secret".into())
        .unwrap();
    personal_host.start_sync().await.unwrap();

    family_host
        .create_group("Family".into(), "Alice".into(), true)
        .unwrap();
    family_host
        .set_device_metadata(host_device_id, "Alice iPhone".into(), Some("iphone".into()))
        .unwrap();
    family_host
        .save_note("recipes.md".into(), "# Pasta".into())
        .unwrap();
    let personal_id = personal_host.group_id().unwrap().unwrap();
    let family_id = family_host.group_id().unwrap().unwrap();
    drop(family_host);

    let host = DevicePairingHost::start(
        Some(personal_host.clone()),
        vec![family_path.clone()],
        "Alice".into(),
        Some(vec![9, 8, 7]),
        true,
    )
    .await
    .unwrap();
    let token = host.pairing_token();
    let host_task = tokio::spawn({
        let host = host.clone();
        async move { host.wait_for_pairing().await }
    });

    let scoped_device_id = Uuid::new_v4().to_string();
    let session = start_selective_pairing(
        token,
        scoped_device_id.clone(),
        "Rocking Life".into(),
        Some("iphone".into()),
        vec![],
        true,
    )
    .await
    .unwrap();

    assert_eq!(session.display_name(), "Alice");
    assert_eq!(session.avatar(), Some(vec![9, 8, 7]));
    assert!(session.skipped_group_ids().is_empty());
    let offered = session.offered_groups();
    assert_eq!(offered.len(), 2);
    assert!(
        offered
            .iter()
            .any(|g| g.group_id == personal_id && g.group_name == "Personal" && g.is_active)
    );
    assert!(
        offered
            .iter()
            .any(|g| g.group_id == family_id && g.group_name == "Family" && !g.is_active)
    );

    // Before commit, neither host group has been mutated.
    assert_eq!(personal_host.linked_devices().unwrap().len(), 1);
    assert_eq!(
        linked_devices_at_state_path(family_path.clone())
            .unwrap()
            .len(),
        1
    );

    // Commit ONLY Personal with path_scope = ["/journal"].
    let transfer = session
        .commit(vec![GroupPairingSelection {
            group_id: personal_id.clone(),
            path_scope: vec!["/journal".into()],
        }])
        .await
        .unwrap();

    let paired_name = host_task.await.unwrap().unwrap();
    assert_eq!(paired_name, "Rocking Life");
    assert_eq!(transfer.groups.len(), 1);
    assert_eq!(transfer.groups[0].group_id, personal_id);
    assert!(transfer.groups[0].is_active);
    assert!(transfer.skipped_group_ids.is_empty());

    // Family MUST have zero ghost peers; Personal MUST have exactly 2 linked devices.
    assert_eq!(
        linked_devices_at_state_path(family_path).unwrap().len(),
        1,
        "unselected group must have zero ghost peers"
    );
    assert_eq!(personal_host.linked_devices().unwrap().len(), 2);

    // Enroll scoped client and verify path scope is active from initial snapshot before sync.
    let (scoped_path, scoped_client) = open_notes(&dir, "scoped.sqlite");
    let bundle = &transfer.groups[0];
    scoped_client
        .enroll_paired(
            bundle.secret_key.clone(),
            bundle.people_snapshot.clone(),
            scoped_device_id,
            "Rocking Life".into(),
            Some("iphone".into()),
            true,
        )
        .unwrap();
    assert_eq!(
        scoped_client.path_scope().unwrap(),
        vec!["/journal".to_owned()]
    );

    scoped_client.synchronize().await.unwrap();
    assert!(scoped_client.sync_snapshot().is_initial_sync_complete);

    let scoped_notes: Vec<String> = scoped_client
        .notes()
        .unwrap()
        .into_iter()
        .map(|n| n.path)
        .collect();
    assert_eq!(scoped_notes, vec!["journal/2026-12-21.md".to_owned()]);

    // Out-of-scope notes never replicated to disk and out-of-scope writes are blocked.
    let host_catalog = notes_peer::workspace::Catalog::load(
        &notes_peer::checkpoint::CheckpointStore::open(&dir.path().join("personal.sqlite"))
            .unwrap()
            .load(notes_peer::workspace::CATALOG_ROOM)
            .unwrap()
            .document,
    )
    .unwrap();
    let secret_id = host_catalog
        .entries()
        .find(|e| e.path.as_str() == "secret/taxes.md")
        .unwrap()
        .document;
    assert!(
        !notes_peer::checkpoint::CheckpointStore::open(std::path::Path::new(&scoped_path))
            .unwrap()
            .contains(&format!("note/{secret_id}"))
            .unwrap()
    );
    assert!(matches!(
        scoped_client.save_note("secret/leak.md".into(), "blocked".into()),
        Err(WorkspaceError::Save)
    ));

    // In-scope write syncs cleanly back to Personal host.
    scoped_client
        .save_note("journal/2026-12-22.md".into(), "# Dec 22\nRun".into())
        .unwrap();
    scoped_client.synchronize().await.unwrap();
    assert!(
        personal_host
            .notes()
            .unwrap()
            .iter()
            .any(|n| n.path == "journal/2026-12-22.md" && n.markdown == "# Dec 22\nRun")
    );

    scoped_client.pause().await;
    personal_host.pause().await;
}

#[tokio::test]
async fn selective_pairing_cancel_drop_and_stalled_session_allow_clean_retries() {
    use bytes::Bytes;
    use futures_util::SinkExt;
    use notes_peer::{GroupPairingSelection, start_selective_pairing};
    use tokio_util::codec::{FramedWrite, LengthDelimitedCodec};

    let dir = tempdir().unwrap();
    let (_, personal_host) = open_notes(&dir, "personal.sqlite");
    let (family_path, family_host) = open_notes(&dir, "family.sqlite");

    personal_host
        .create_group("Personal".into(), "Alice".into(), true)
        .unwrap();
    family_host
        .create_group("Family".into(), "Alice".into(), true)
        .unwrap();
    let personal_id = personal_host.group_id().unwrap().unwrap();
    drop(family_host);

    let host = DevicePairingHost::start(
        Some(personal_host.clone()),
        vec![family_path.clone()],
        "Alice".into(),
        None,
        true,
    )
    .await
    .unwrap();
    let token = host.pairing_token();
    let invite = notes_peer::pairing::PairingInvite::decode(&token).unwrap();

    let host_task = tokio::spawn({
        let host = host.clone();
        async move { host.wait_for_pairing().await }
    });

    // 1. Outdated v1 request is rejected without mutating any group.
    {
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
        let (send, _recv) = conn.open_bi().await.unwrap();
        let mut writer = FramedWrite::new(send, LengthDelimitedCodec::new());
        let v1_req = serde_json::json!({
            "version": 1,
            "token": invite.token,
            "device_id": Uuid::new_v4(),
            "device_name": "Old Client",
            "device_class": "mac",
            "existing_group_ids": []
        });
        writer
            .send(Bytes::from(serde_json::to_vec(&v1_req).unwrap()))
            .await
            .unwrap();
        drop(writer);
        client_ep.close().await;
    }

    // 2. Explicit cancel after receiving PairOffer leaves zero ghost peers.
    let cancelled = start_selective_pairing(
        token.clone(),
        Uuid::new_v4().to_string(),
        "Cancelled Device".into(),
        Some("iphone".into()),
        vec![],
        true,
    )
    .await
    .unwrap();
    assert_eq!(cancelled.offered_groups().len(), 2);
    cancelled.cancel();
    assert!(matches!(
        cancelled.commit(vec![]).await,
        Err(WorkspaceError::Unavailable)
    ));

    // 3. Dropping PendingPairingSession before commit leaves zero ghost peers.
    {
        let dropped = start_selective_pairing(
            token.clone(),
            Uuid::new_v4().to_string(),
            "Dropped Device".into(),
            Some("iphone".into()),
            vec![],
            true,
        )
        .await
        .unwrap();
        assert_eq!(dropped.offered_groups().len(), 2);
    }

    // 4. A stalled/backgrounded session stays open while a retry connects and commits!
    let stalled = start_selective_pairing(
        token.clone(),
        Uuid::new_v4().to_string(),
        "Stalled Device".into(),
        Some("iphone".into()),
        vec![],
        true,
    )
    .await
    .unwrap();
    assert_eq!(stalled.offered_groups().len(), 2);

    // Still zero ghost peers in all host groups before any commit.
    assert_eq!(personal_host.linked_devices().unwrap().len(), 1);
    assert_eq!(
        linked_devices_at_state_path(family_path.clone())
            .unwrap()
            .len(),
        1
    );

    // Retry succeeds concurrently even while `stalled` is still open!
    let retry = start_selective_pairing(
        token,
        Uuid::new_v4().to_string(),
        "Winner Mac".into(),
        Some("mac".into()),
        vec![],
        true,
    )
    .await
    .unwrap();
    let transfer = retry
        .commit(vec![GroupPairingSelection {
            group_id: personal_id.clone(),
            path_scope: vec![],
        }])
        .await
        .unwrap();
    assert_eq!(transfer.groups.len(), 1);
    assert_eq!(transfer.groups[0].group_id, personal_id);

    let paired_name = host_task.await.unwrap().unwrap();
    assert_eq!(paired_name, "Winner Mac");

    // Stalled session can no longer commit after winner claimed the host.
    let late_commit = stalled
        .commit(vec![GroupPairingSelection {
            group_id: personal_id,
            path_scope: vec![],
        }])
        .await;
    assert!(matches!(late_commit, Err(WorkspaceError::Unavailable)));

    // Exactly 1 new peer in Personal (Winner Mac) and 0 in Family.
    let personal_devices = personal_host.linked_devices().unwrap();
    assert_eq!(personal_devices.len(), 2);
    assert!(
        personal_devices
            .iter()
            .any(|d| d.device_name.as_deref() == Some("Winner Mac"))
    );
    assert_eq!(linked_devices_at_state_path(family_path).unwrap().len(), 1);
}

#[tokio::test]
async fn selective_pairing_allows_concurrent_host_people_room_edits_during_selection_window() {
    use notes_peer::{GroupPairingSelection, start_selective_pairing};

    let dir = tempdir().unwrap();
    let (_, phone) = open_notes(&dir, "phone.sqlite");
    let (_, laptop) = open_notes(&dir, "laptop.sqlite");

    phone
        .create_group("Home".into(), "Alice".into(), true)
        .unwrap();
    phone.start_sync().await.unwrap();
    let group_id = phone.group_id().unwrap().unwrap();

    let host = DevicePairingHost::start(Some(phone.clone()), vec![], "Alice".into(), None, true)
        .await
        .unwrap();
    let token = host.pairing_token();
    let host_task = tokio::spawn({
        let host = host.clone();
        async move { host.wait_for_pairing().await }
    });

    let laptop_device_id = Uuid::new_v4().to_string();
    let session = start_selective_pairing(
        token,
        laptop_device_id.clone(),
        "Alice Mac".into(),
        Some("mac".into()),
        vec![],
        true,
    )
    .await
    .unwrap();
    assert_eq!(session.offered_groups()[0].group_name, "Home");

    // Mutate PEOPLE_ROOM locally on the host during the offer-to-commit window.
    phone.rename_group("Home Renamed".into()).unwrap();
    phone.set_display_name("Alice Updated".into()).unwrap();
    let _bob_invite = phone.issue_invite("Bob".into()).unwrap();

    // Committing must succeed cleanly without LoroError::UsedOpID and carry all live edits.
    let transfer = session
        .commit(vec![GroupPairingSelection {
            group_id,
            path_scope: vec![],
        }])
        .await
        .unwrap();
    assert_eq!(host_task.await.unwrap().unwrap(), "Alice Mac");

    let bundle = &transfer.groups[0];
    assert_eq!(bundle.group_name, "Home Renamed");
    laptop
        .enroll_paired(
            bundle.secret_key.clone(),
            bundle.people_snapshot.clone(),
            laptop_device_id,
            "Alice Mac".into(),
            Some("mac".into()),
            true,
        )
        .unwrap();
    assert_eq!(
        laptop.group_name().unwrap().as_deref(),
        Some("Home Renamed")
    );
    let roster = laptop.roster().unwrap().unwrap();
    assert!(roster.members.iter().any(|m| m.name == "Alice Updated"));
    assert!(roster.members.iter().any(|m| m.name == "Bob"));
    laptop.synchronize().await.unwrap();

    laptop.pause().await;
    phone.pause().await;
}

#[tokio::test]
async fn selective_pairing_retry_with_same_device_id_revokes_prior_peer_without_revoking_issuer() {
    use notes_peer::{GroupPairingSelection, start_selective_pairing};

    let dir = tempdir().unwrap();
    let (_, phone) = open_notes(&dir, "phone.sqlite");
    let (_, first_client) = open_notes(&dir, "client1.sqlite");
    let (_, second_client) = open_notes(&dir, "client2.sqlite");

    let shared_device_id = Uuid::new_v4().to_string();
    phone
        .create_group("Personal".into(), "Alice".into(), true)
        .unwrap();
    // Deliberately give the host the SAME device_id as the client to prove issuer is never self-revoked.
    phone
        .set_device_metadata(
            shared_device_id.clone(),
            "Alice Host".into(),
            Some("iphone".into()),
        )
        .unwrap();
    phone
        .save_note("journal/day1.md".into(), "# Journal".into())
        .unwrap();
    phone
        .save_note("work/task1.md".into(), "# Work".into())
        .unwrap();
    phone.start_sync().await.unwrap();
    let group_id = phone.group_id().unwrap().unwrap();

    // First pairing with shared_device_id and scope ["/journal"].
    let host1 = DevicePairingHost::start(Some(phone.clone()), vec![], "Alice".into(), None, true)
        .await
        .unwrap();
    let token1 = host1.pairing_token();
    let host1_task = tokio::spawn({
        let host1 = host1.clone();
        async move { host1.wait_for_pairing().await }
    });
    let s1 = start_selective_pairing(
        token1,
        shared_device_id.clone(),
        "Rocking Life".into(),
        Some("iphone".into()),
        vec![],
        true,
    )
    .await
    .unwrap();
    let t1 = s1
        .commit(vec![GroupPairingSelection {
            group_id: group_id.clone(),
            path_scope: vec!["/journal".into()],
        }])
        .await
        .unwrap();
    assert_eq!(host1_task.await.unwrap().unwrap(), "Rocking Life");
    first_client
        .enroll_paired(
            t1.groups[0].secret_key.clone(),
            t1.groups[0].people_snapshot.clone(),
            shared_device_id.clone(),
            "Rocking Life".into(),
            Some("iphone".into()),
            true,
        )
        .unwrap();
    first_client.synchronize().await.unwrap();
    assert_eq!(phone.linked_devices().unwrap().len(), 2);

    // Retry pairing with the SAME device_id and new scope ["/work"].
    let host2 = DevicePairingHost::start(Some(phone.clone()), vec![], "Alice".into(), None, true)
        .await
        .unwrap();
    let token2 = host2.pairing_token();
    let host2_task = tokio::spawn({
        let host2 = host2.clone();
        async move { host2.wait_for_pairing().await }
    });
    let s2 = start_selective_pairing(
        token2,
        shared_device_id.clone(),
        "Rocking Life".into(),
        Some("iphone".into()),
        vec![],
        true,
    )
    .await
    .unwrap();
    let t2 = s2
        .commit(vec![GroupPairingSelection {
            group_id,
            path_scope: vec!["/work".into()],
        }])
        .await
        .unwrap();
    assert_eq!(host2_task.await.unwrap().unwrap(), "Rocking Life");

    // Host issuer stays active; first_client's endpoint is revoked; only 2 active linked devices remain.
    let active_devices = phone.linked_devices().unwrap();
    assert_eq!(active_devices.len(), 2);
    assert!(active_devices.iter().any(|d| d.is_current_endpoint));

    // Revoked prior peer loses sync access immediately.
    let revoked_sync = first_client.synchronize().await;
    assert!(
        matches!(revoked_sync, Err(WorkspaceError::ApprovalRequired)),
        "prior peer for same device_id must be revoked, got {revoked_sync:?}"
    );

    // New peer syncs cleanly under the new ["/work"] scope.
    second_client
        .enroll_paired(
            t2.groups[0].secret_key.clone(),
            t2.groups[0].people_snapshot.clone(),
            shared_device_id,
            "Rocking Life".into(),
            Some("iphone".into()),
            true,
        )
        .unwrap();
    assert_eq!(
        second_client.path_scope().unwrap(),
        vec!["/work".to_owned()]
    );
    second_client.synchronize().await.unwrap();
    let paths: Vec<String> = second_client
        .notes()
        .unwrap()
        .into_iter()
        .map(|n| n.path)
        .collect();
    assert_eq!(paths, vec!["work/task1.md".to_owned()]);

    first_client.pause().await;
    second_client.pause().await;
    phone.pause().await;
}

#[tokio::test]
async fn selective_pairing_explicit_empty_selections_and_validation() {
    use notes_peer::{GroupPairingSelection, start_selective_pairing};

    let dir = tempdir().unwrap();
    let (_, phone) = open_notes(&dir, "phone.sqlite");
    phone
        .create_group("Personal".into(), "Alice".into(), true)
        .unwrap();
    let group_id = phone.group_id().unwrap().unwrap();

    // Case 1: All host groups are already in existing_group_ids -> explicit empty commit succeeds.
    let host1 = DevicePairingHost::start(Some(phone.clone()), vec![], "Alice".into(), None, true)
        .await
        .unwrap();
    let token1 = host1.pairing_token();
    let host1_task = tokio::spawn({
        let host1 = host1.clone();
        async move { host1.wait_for_pairing().await }
    });

    let session1 = start_selective_pairing(
        token1,
        Uuid::new_v4().to_string(),
        "Existing Mac".into(),
        Some("mac".into()),
        vec![group_id.clone()],
        true,
    )
    .await
    .unwrap();
    assert!(session1.offered_groups().is_empty());
    assert_eq!(session1.skipped_group_ids(), vec![group_id.clone()]);
    let transfer1 = session1.commit(vec![]).await.unwrap();
    assert!(transfer1.groups.is_empty());
    assert_eq!(transfer1.skipped_group_ids, vec![group_id.clone()]);
    assert_eq!(host1_task.await.unwrap().unwrap(), "Existing Mac");
    assert_eq!(phone.linked_devices().unwrap().len(), 1);

    // Case 2: Invalid selections fail with WorkspaceError::Save before consuming transport,
    // and an explicit empty commit afterwards still succeeds cleanly without mutating the host.
    let host2 = DevicePairingHost::start(Some(phone.clone()), vec![], "Alice".into(), None, true)
        .await
        .unwrap();
    let token2 = host2.pairing_token();
    let host2_task = tokio::spawn({
        let host2 = host2.clone();
        async move { host2.wait_for_pairing().await }
    });

    let session2 = start_selective_pairing(
        token2,
        Uuid::new_v4().to_string(),
        "Selective Mac".into(),
        Some("mac".into()),
        vec![],
        true,
    )
    .await
    .unwrap();
    assert_eq!(session2.offered_groups().len(), 1);

    // Unoffered group ID rejected.
    assert!(matches!(
        session2
            .commit(vec![GroupPairingSelection {
                group_id: Uuid::new_v4().to_string(),
                path_scope: vec![],
            }])
            .await,
        Err(WorkspaceError::Save)
    ));
    // Duplicate group ID rejected.
    assert!(matches!(
        session2
            .commit(vec![
                GroupPairingSelection {
                    group_id: group_id.clone(),
                    path_scope: vec![],
                },
                GroupPairingSelection {
                    group_id: group_id.clone(),
                    path_scope: vec![],
                },
            ])
            .await,
        Err(WorkspaceError::Save)
    ));
    // Invalid path scope rejected.
    assert!(matches!(
        session2
            .commit(vec![GroupPairingSelection {
                group_id,
                path_scope: vec!["".into()],
            }])
            .await,
        Err(WorkspaceError::Save)
    ));

    // Explicit empty selection commits nothing and completes cleanly.
    let transfer2 = session2.commit(vec![]).await.unwrap();
    assert!(transfer2.groups.is_empty());
    assert_eq!(host2_task.await.unwrap().unwrap(), "Selective Mac");
    assert_eq!(phone.linked_devices().unwrap().len(), 1);
}

#[tokio::test]
async fn selective_pairing_phase2_ack_failure_revokes_minted_peers_and_consumes_host() {
    use bytes::Bytes;
    use futures_util::{SinkExt, StreamExt};
    use notes_peer::pairing::PairingInvite;
    use tokio_util::codec::{FramedRead, FramedWrite, LengthDelimitedCodec};

    let dir = tempdir().unwrap();
    let (_, personal_host) = open_notes(&dir, "personal.sqlite");
    let (family_path, family_host) = open_notes(&dir, "family.sqlite");
    let (_, family_daemon) = open_notes(&dir, "family_daemon.sqlite");

    personal_host
        .create_group("Personal".into(), "Alice".into(), true)
        .unwrap();
    let personal_id = personal_host.group_id().unwrap().unwrap();

    family_daemon
        .create_group("Family".into(), "Bob".into(), true)
        .unwrap();
    family_daemon.start_sync().await.unwrap();
    let invite_alice = family_daemon.issue_invite("Alice".into()).unwrap();
    family_host.enroll(invite_alice, true).await.unwrap();
    family_host.synchronize().await.unwrap();
    let family_id = family_host.group_id().unwrap().unwrap();
    family_host.pause().await;
    drop(family_host);

    let host = DevicePairingHost::start(
        Some(personal_host.clone()),
        vec![family_path.clone()],
        "Alice".into(),
        None,
        true,
    )
    .await
    .unwrap();
    let token = host.pairing_token();
    let invite = PairingInvite::decode(&token).unwrap();
    let host_task = tokio::spawn({
        let host = host.clone();
        async move { host.wait_for_pairing().await }
    });

    // A second distinct device already connected in Phase 1 before Ghost Phone A fails Phase 2.
    let device_b = notes_peer::start_selective_pairing(
        token,
        Uuid::new_v4().to_string(),
        "Second Device B".into(),
        Some("mac".into()),
        vec![],
        true,
    )
    .await
    .unwrap();
    assert_eq!(device_b.offered_groups().len(), 2);

    // Client A completes Phase 1, stops its receive stream so Phase 2 PairCommitAck cannot be
    // delivered, and sends a valid multi-group PairCommitRequest.
    {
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
        let (send, recv) = conn.open_bi().await.unwrap();
        let codec = LengthDelimitedCodec::new();
        let mut reader = FramedRead::new(recv, codec.clone());
        let mut writer = FramedWrite::new(send, codec);

        let req = serde_json::json!({
            "version": 2,
            "token": invite.token,
            "device_id": Uuid::new_v4(),
            "device_name": "Ghost Phone A",
            "device_class": "iphone",
            "existing_group_ids": []
        });
        writer
            .send(Bytes::from(serde_json::to_vec(&req).unwrap()))
            .await
            .unwrap();
        let _offer = reader.next().await.expect("offer").unwrap();

        reader.get_mut().stop(0u32.into()).unwrap();
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;

        let commit = serde_json::json!({
            "selections": [
                { "group_id": personal_id.clone(), "path_scope": ["/journal"] },
                { "group_id": family_id, "path_scope": [] }
            ]
        });
        writer
            .send(Bytes::from(serde_json::to_vec(&commit).unwrap()))
            .await
            .unwrap();
        tokio::time::sleep(std::time::Duration::from_millis(300)).await;
        drop((reader, writer));
        conn.close(0u32.into(), b"dropped before ack");
        client_ep.close().await;
    }

    // Single-use host must terminate with Unavailable rather than resetting commit_claimed.
    let host_result = tokio::time::timeout(std::time::Duration::from_secs(5), host_task)
        .await
        .expect("host must finish after phase-2 ack failure")
        .unwrap();
    assert!(
        matches!(host_result, Err(WorkspaceError::Unavailable)),
        "expected Unavailable after phase-2 ack failure, got {host_result:?}"
    );

    // Zero ghost peers remain on active group, inactive group, or inactive group's remote peer.
    assert_eq!(personal_host.linked_devices().unwrap().len(), 1);
    assert_eq!(linked_devices_at_state_path(family_path).unwrap().len(), 1);
    let daemon_roster = family_daemon.roster().unwrap().unwrap();
    let alice_on_daemon = daemon_roster
        .members
        .iter()
        .find(|m| m.name == "Alice")
        .expect("Alice on daemon");
    assert_eq!(
        alice_on_daemon.endpoints.len(),
        1,
        "revocation must propagate so remote peers hold zero ghost endpoints"
    );

    // The second distinct device cannot commit against the consumed single-use host.
    let second_attempt = device_b
        .commit(vec![notes_peer::GroupPairingSelection {
            group_id: personal_id,
            path_scope: vec![],
        }])
        .await;
    assert!(matches!(second_attempt, Err(WorkspaceError::Unavailable)));
    assert_eq!(personal_host.linked_devices().unwrap().len(), 1);

    family_daemon.pause().await;
}

#[tokio::test]
async fn selective_pairing_prevalidates_inactive_stores_before_committing_any_group() {
    use notes_peer::{GroupPairingSelection, start_selective_pairing};

    let dir = tempdir().unwrap();
    let (_, personal) = open_notes(&dir, "personal.sqlite");
    let (family_path, family) = open_notes(&dir, "family.sqlite");
    let (work_path, work) = open_notes(&dir, "work.sqlite");

    personal
        .create_group("Personal".into(), "Alice".into(), true)
        .unwrap();
    family
        .create_group("Family".into(), "Alice".into(), true)
        .unwrap();
    work.create_group("Work".into(), "Alice".into(), true)
        .unwrap();

    let personal_id = personal.group_id().unwrap().unwrap();
    let family_id = family.group_id().unwrap().unwrap();
    let work_id = work.group_id().unwrap().unwrap();
    drop(family);
    drop(work);

    let host = DevicePairingHost::start(
        Some(personal.clone()),
        vec![work_path.clone(), family_path.clone()],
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

    let session = start_selective_pairing(
        token,
        Uuid::new_v4().to_string(),
        "Partial Ghost".into(),
        Some("iphone".into()),
        vec![],
        true,
    )
    .await
    .unwrap();
    assert_eq!(session.offered_groups().len(), 3);

    // Corrupt the second inactive store during the selection window.
    std::fs::remove_file(&family_path).unwrap();
    std::fs::write(&family_path, b"not-a-sqlite-db").unwrap();

    let commit_res = session
        .commit(vec![
            GroupPairingSelection {
                group_id: personal_id,
                path_scope: vec!["/journal".into()],
            },
            GroupPairingSelection {
                group_id: work_id,
                path_scope: vec![],
            },
            GroupPairingSelection {
                group_id: family_id,
                path_scope: vec![],
            },
        ])
        .await;
    assert!(matches!(commit_res, Err(WorkspaceError::Unavailable)));

    let host_res = host_task.await.unwrap();
    assert!(
        matches!(host_res, Err(WorkspaceError::Open)),
        "expected WorkspaceError::Open for corrupted inactive store, got {host_res:?}"
    );

    // Zero ghost peers on active `Personal` AND sibling inactive `Work`.
    assert_eq!(personal.linked_devices().unwrap().len(), 1);
    assert_eq!(linked_devices_at_state_path(work_path).unwrap().len(), 1);
}

#[tokio::test]
async fn selective_pairing_invalid_device_class_is_rejected_without_killing_host() {
    use bytes::Bytes;
    use futures_util::SinkExt;
    use notes_peer::{pairing::PairingInvite, start_selective_pairing};
    use tokio_util::codec::{FramedWrite, LengthDelimitedCodec};

    let dir = tempdir().unwrap();
    let (_, personal) = open_notes(&dir, "personal.sqlite");
    personal
        .create_group("Personal".into(), "Alice".into(), true)
        .unwrap();

    let host = DevicePairingHost::start(Some(personal.clone()), vec![], "Alice".into(), None, true)
        .await
        .unwrap();
    let token = host.pairing_token();
    let invite = PairingInvite::decode(&token).unwrap();
    let host_task = tokio::spawn({
        let host = host.clone();
        async move { host.wait_for_pairing().await }
    });

    // Client helper rejects invalid device_class up front before dialing.
    let local_err = start_selective_pairing(
        token.clone(),
        Uuid::new_v4().to_string(),
        "Bad Class Phone".into(),
        Some("bad\nclass".into()),
        vec![],
        true,
    )
    .await;
    assert!(matches!(local_err, Err(WorkspaceError::Save)));

    // Malformed wire PairRequest with invalid device_class is ignored as a client error
    // without terminating the host.
    {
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
        let (send, _recv) = conn.open_bi().await.unwrap();
        let mut writer = FramedWrite::new(send, LengthDelimitedCodec::new());
        let bad_req = serde_json::json!({
            "version": 2,
            "token": invite.token,
            "device_id": Uuid::new_v4(),
            "device_name": "Bad Wire Phone",
            "device_class": "bad\nclass",
            "existing_group_ids": []
        });
        writer
            .send(Bytes::from(serde_json::to_vec(&bad_req).unwrap()))
            .await
            .unwrap();
        drop(writer);
        client_ep.close().await;
    }

    // Valid client still pairs cleanly on the same host.
    let transfer = pair_with_device(
        token,
        Uuid::new_v4().to_string(),
        "Valid Mac".into(),
        Some("mac".into()),
        vec![],
        true,
    )
    .await
    .unwrap();
    assert_eq!(transfer.groups.len(), 1);
    assert_eq!(host_task.await.unwrap().unwrap(), "Valid Mac");
    assert_eq!(personal.linked_devices().unwrap().len(), 2);
}
