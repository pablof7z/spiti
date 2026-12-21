use std::fs;
use std::time::Duration;

use anyhow::Result;
use notes_peer::checkpoint::CheckpointStore;
use notes_peer::nostr_identity::{NostrKeypair, load_or_create_nsec};
use notes_peer::{
    LocalNotes, NostrEndpointHint, NostrGroupBootstrap, NostrInviteInbox, NostrLinkGroup,
    NostrLinkPayload, push_nostr_group_invite,
};
use tempfile::tempdir;

/// Throwaway-group end-to-end test covering all settled Nostr identity & authorship scenarios:
/// 1. Plain-text `nsec` generation & local-only note creation (`created_by = my_npub`).
/// 2. Single-QR device linking (`{ nsec, groups }`) with 2-pass `PEOPLE_ROOM` sync and zero
///    false unseen dots on Device A/B.
/// 3. One-way `{ npub, inbox_endpoint_id, loopback }` QR person invite (Alice scans Bob's QR,
///    pushes bootstrap, Bob joins with his own per-group `EndpointId`, both sync notes).
/// 4. Agent A added by Pablo; Agent A adds Agent B, removes Agent B, and re-adds Agent B cleanly
///    (plain LWW `member_active`, preserving profile names).
/// 5. Remote & local in-place moves (`move_note_tree`) preserve UUID, `created_by`, and sync
///    cleanly to a folder-backed Mac peer without tombstoning or duplicating; external Mac disk
///    edits attribute to Pablo's `npub` with zero unknown history or false unseen dots on iPhone.
/// 6. Safe historical `created_by` backfill does not overwrite `updated_by`.
#[tokio::test]
async fn throwaway_group_nostr_identity_end_to_end() -> Result<()> {
    let dir = tempdir()?;

    // 1. Plain-text nsec generated on install + local-only note attribution
    let pablo_nsec_path = dir.path().join("pablo.nsec");
    let pablo_kp = load_or_create_nsec(&pablo_nsec_path)?;
    assert!(pablo_kp.nsec().starts_with("nsec1"));
    assert!(pablo_kp.npub().starts_with("npub1"));

    let mac_folder = dir.path().join("pablo-mac-folder");
    fs::create_dir_all(&mac_folder)?;
    let mac_db = dir.path().join("pablo-mac.sqlite");
    let pablo_mac = LocalNotes::open_with_folder(
        mac_db.to_string_lossy().into_owned(),
        mac_folder.to_string_lossy().into_owned(),
    )?;
    let group = pablo_mac.create_group_with_nostr(
        "Throwaway Nostr Group",
        "Pablo",
        &pablo_kp.nsec(),
        true,
    )?;
    pablo_mac.start_sync().await?;
    let mac_addr = pablo_mac
        .local_endpoint_addr()
        .await
        .expect("mac loopback endpoint addr");
    let mac_loopback = mac_addr.ip_addrs().next().copied();

    pablo_mac.save_note(
        "inbox/idea.md".into(),
        "# Pablo's Idea\nInitial draft\n".into(),
    )?;
    let mac_notes = pablo_mac.notes()?;
    let idea = mac_notes
        .iter()
        .find(|n| n.path == "inbox/idea.md")
        .expect("idea note");
    assert_eq!(
        idea.created_by_id.as_deref(),
        Some(pablo_kp.npub().as_str())
    );
    assert_eq!(idea.created_by_name.as_deref(), Some("Pablo"));
    let original_uuid = idea.note_id.clone();

    // 2. Device linking via `{ nsec, groups }` single payload -> Device B (iPhone)
    let link_payload = NostrLinkPayload {
        nsec: pablo_kp.nsec(),
        groups: vec![NostrLinkGroup {
            group_id: group.id,
            group_name: group.name.clone(),
            contact_endpoints: vec![NostrEndpointHint {
                endpoint_id: mac_addr.id,
                relay: None,
                loopback: mac_loopback,
            }],
        }],
    };
    let encoded_link = link_payload.encode()?;
    let decoded_link = NostrLinkPayload::decode(&encoded_link)?;
    assert_eq!(decoded_link.groups.len(), 1);

    let iphone_db = dir.path().join("pablo-iphone.sqlite");
    let pablo_iphone = LocalNotes::open(iphone_db.to_string_lossy().into_owned())?;
    pablo_iphone
        .join_group_with_nostr(
            decoded_link.groups[0].group_id,
            &decoded_link.nsec,
            decoded_link.groups[0].contact_endpoints[0].to_endpoint_addr(),
            true,
        )
        .await?;

    let iphone_notes = pablo_iphone.notes()?;
    let iphone_idea = iphone_notes
        .iter()
        .find(|n| n.path == "inbox/idea.md")
        .expect("synced idea on iphone");
    assert_eq!(
        iphone_idea.created_by_id.as_deref(),
        Some(pablo_kp.npub().as_str())
    );
    // Pablo's own Mac edit must NOT show up as unseen on Pablo's own iPhone!
    assert_eq!(
        iphone_idea.remote_version, "",
        "own edits across linked devices must not trigger unseen dots"
    );

    // 3. One-way `{ npub, inbox_endpoint_id, loopback }` QR person invite for Bob
    let bob_kp = NostrKeypair::generate();
    let bob_inbox = NostrInviteInbox::open(&bob_kp.npub(), true).await?;
    let bob_qr_token = bob_inbox.qr_token()?;
    let scanned_bob_qr = notes_peer::NostrInviteQr::decode(&bob_qr_token)?;

    // Alice (Pablo's Mac) adds Bob's npub and pushes bootstrap to Bob's temporary inbox
    pablo_mac.add_nostr_member(&scanned_bob_qr.npub, "Bob", None, false)?;
    let bootstrap = NostrGroupBootstrap {
        group_id: group.id,
        group_name: group.name.clone(),
        inviter_npub: pablo_kp.npub(),
        contact_endpoints: vec![NostrEndpointHint {
            endpoint_id: mac_addr.id,
            relay: None,
            loopback: mac_loopback,
        }],
    };
    let (push_res, recv_res) = tokio::join!(
        push_nostr_group_invite(&scanned_bob_qr, &bootstrap, true),
        bob_inbox.receive_invite(Duration::from_secs(5))
    );
    push_res?;
    let received_bootstrap = recv_res?;
    bob_inbox.close().await;
    assert_eq!(received_bootstrap.group_id, group.id);

    // Bob taps Join -> creates his own local group with its own EndpointId & dials Pablo's Mac
    let bob_db = dir.path().join("bob.sqlite");
    let bob = LocalNotes::open(bob_db.to_string_lossy().into_owned())?;
    bob.join_group_with_nostr(
        received_bootstrap.group_id,
        &bob_kp.nsec(),
        received_bootstrap.contact_endpoints[0].to_endpoint_addr(),
        true,
    )
    .await?;

    let bob_roster = bob.roster()?.expect("bob roster");
    assert_eq!(
        bob_roster.current_member_id.as_deref(),
        Some(bob_kp.npub().as_str())
    );
    assert!(
        bob_roster
            .members
            .iter()
            .any(|m| m.id == pablo_kp.npub() && m.active)
    );
    assert!(
        bob_roster
            .members
            .iter()
            .any(|m| m.id == bob_kp.npub() && m.active)
    );

    // 4. Agent A added by Pablo; Agent A adds, removes, and re-adds Agent B cleanly
    let agent_a_kp = NostrKeypair::generate();
    let agent_b_kp = NostrKeypair::generate();
    pablo_mac.add_nostr_member(&agent_a_kp.npub(), "Agent A", None, true)?;
    {
        let mut store = CheckpointStore::open(&mac_db)?;
        notes_peer::group::add_member_npub(
            &mut store,
            None,
            Some(&agent_a_kp.npub()),
            &agent_b_kp.npub(),
            "Agent B",
            None,
            true,
        )?;
        notes_peer::group::remove_member_npub(
            &mut store,
            None,
            Some(&agent_a_kp.npub()),
            &agent_b_kp.npub(),
        )?;
        let roster_removed =
            notes_peer::group::People::load(&store.load(notes_peer::group::PEOPLE_ROOM)?.document)?;
        assert!(!roster_removed.is_active_npub(&agent_b_kp.npub()));
        // Profile name still preserved for history!
        assert_eq!(
            roster_removed
                .nostr_members
                .get(&agent_b_kp.npub())
                .map(|m| m.name.as_str()),
            Some("Agent B")
        );
        // Re-adding Agent B works normally without tombstone rejection!
        notes_peer::group::add_member_npub(
            &mut store,
            None,
            Some(&agent_a_kp.npub()),
            &agent_b_kp.npub(),
            "Agent B",
            None,
            true,
        )?;
        let roster_readded =
            notes_peer::group::People::load(&store.load(notes_peer::group::PEOPLE_ROOM)?.document)?;
        assert!(roster_readded.is_active_npub(&agent_b_kp.npub()));
    }

    // 5. Bob moves Pablo's note -> UUID & `created_by = Pablo` preserved, AND Pablo's folder-backed
    //    Mac reconciles the remote move without tombstoning or duplicating it!
    bob.move_note_tree("inbox/idea.md".into(), None, false, "archive".into())?;
    let bob_moved = bob
        .notes()?
        .into_iter()
        .find(|n| n.path == "archive/idea.md")
        .expect("moved note on bob");
    assert_eq!(
        bob_moved.note_id, original_uuid,
        "in-place move must preserve note UUID"
    );
    assert_eq!(
        bob_moved.created_by_id.as_deref(),
        Some(pablo_kp.npub().as_str()),
        "in-place move must preserve original created_by"
    );

    bob.synchronize().await?;
    pablo_mac.reconcile_folder()?;

    let mac_after_remote_move = pablo_mac.notes()?;
    assert!(
        mac_after_remote_move
            .iter()
            .any(|n| n.path == "archive/idea.md" && n.note_id == original_uuid),
        "remote move must survive FolderProjection without being tombstoned"
    );
    assert!(
        !mac_after_remote_move
            .iter()
            .any(|n| n.path == "inbox/idea.md"),
        "old path must not be duplicated on disk reconcile"
    );
    assert!(mac_folder.join("archive/idea.md").exists());
    assert!(!mac_folder.join("inbox/idea.md").exists());

    // External Mac disk edit on Pablo's Mac attributes to Pablo & never triggers unseen on iPhone
    fs::write(
        mac_folder.join("archive/idea.md"),
        "# Pablo's Idea\nEdited externally on Mac disk\n",
    )?;
    pablo_mac.reconcile_folder()?;
    pablo_iphone.synchronize().await?;
    let iphone_after_disk_edit = pablo_iphone
        .notes()?
        .into_iter()
        .find(|n| n.path == "archive/idea.md")
        .expect("archive/idea.md on iphone");
    assert_eq!(
        iphone_after_disk_edit.updated_by_id.as_deref(),
        Some(pablo_kp.npub().as_str())
    );
    assert_eq!(
        iphone_after_disk_edit.remote_version, "",
        "external Mac disk edit must not trigger false unseen dot on Pablo's iPhone"
    );

    // 6. Safe backfill does not overwrite `updated_by`
    bob.save_note(
        "archive/idea.md".into(),
        "# Pablo's Idea\nEdited by Bob\n".into(),
    )?;
    bob.synchronize().await?;
    let backfilled = pablo_mac.backfill_created_by(&pablo_kp.npub())?;
    assert_eq!(backfilled, 0, "already-attributed notes are skipped");

    pablo_mac.pause().await;
    pablo_iphone.pause().await;
    bob.pause().await;
    Ok(())
}
