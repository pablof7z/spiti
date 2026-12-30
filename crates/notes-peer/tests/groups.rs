use anyhow::Result;
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use iroh::SecretKey;
use notes_peer::{
    checkpoint::CheckpointStore,
    group::{self, GroupInvite, PEOPLE_ROOM, People},
};
use tempfile::tempdir;

#[test]
fn any_member_can_add_someone_through_the_shared_people_file() -> Result<()> {
    let fixture = tempdir()?;
    let state = fixture.path().join("group.sqlite");
    let founder = SecretKey::generate().public();
    let mut store = CheckpointStore::open(&state)?;
    let group = group::create(&mut store, "Lunch group", founder, "Alex")?;
    let invitation = group::issue(&mut store, founder, Some("Casey"))?;
    let encoded = invitation.encode()?;
    let decoded = GroupInvite::decode(&encoded)?;
    assert_eq!(decoded.group, group);

    let mut previous_token: serde_json::Value =
        serde_json::from_slice(&URL_SAFE_NO_PAD.decode(encoded)?)?;
    assert!(previous_token["group"].get("environment").is_none());
    previous_token["group"]["environment"] = serde_json::json!("old-label");
    let previous_token = URL_SAFE_NO_PAD.encode(serde_json::to_vec(&previous_token)?);
    let admitted_group = GroupInvite::decode(&previous_token)?.group;
    assert_eq!(admitted_group, group);

    let checkpoint = store.load(PEOPLE_ROOM)?;
    let mut previous_group = serde_json::to_value(&group)?;
    previous_group["environment"] = serde_json::json!("old-label");
    checkpoint
        .document
        .get_map("group")
        .insert("identity", serde_json::to_string(&previous_group)?)?;
    assert_eq!(People::load(&checkpoint.document)?.group, group);
    let next = decoded.secret().public();
    let people = People::load(&store.load(PEOPLE_ROOM)?.document)?.file();
    assert_eq!(people.people.len(), 2);
    assert!(people.peers.iter().any(|peer| peer.endpoint == next));
    assert!(group::issue(&mut store, SecretKey::generate().public(), Some("Outside")).is_err());
    drop(store);

    let mut store = CheckpointStore::open(&state)?;
    let invitation = group::issue(&mut store, next, Some("Jordan"))?;
    let people = People::load(&store.load(PEOPLE_ROOM)?.document)?;
    assert!(people.peers.contains_key(&invitation.secret().public()));
    assert_eq!(people.people.len(), 3);
    Ok(())
}

#[test]
fn a_folder_replica_can_join_by_the_same_invite_path() -> Result<()> {
    let fixture = tempdir()?;
    let mut store = CheckpointStore::open(&fixture.path().join("group.sqlite"))?;
    let first = SecretKey::generate().public();
    group::create(&mut store, "Shared notes", first, "Sam")?;
    let invite = group::issue(&mut store, first, None)?;
    let folder = invite.secret().public();
    let people = People::load(&store.load(PEOPLE_ROOM)?.document)?;
    assert_eq!(people.peers[&folder].person, None);
    assert_eq!(people.people.len(), 1);
    let next = group::issue(&mut store, folder, Some("Kim"))?;
    assert!(
        People::load(&store.load(PEOPLE_ROOM)?.document)?
            .peers
            .contains_key(&next.secret().public())
    );
    Ok(())
}

#[test]
fn group_rename_updates_name_preserving_id_and_enforces_membership() -> Result<()> {
    let fixture = tempdir()?;
    let mut store = CheckpointStore::open(&fixture.path().join("group.sqlite"))?;
    let founder = SecretKey::generate().public();
    let outsider = SecretKey::generate().public();
    let original = group::create(&mut store, "Family", founder, "Alex")?;

    let renamed = group::rename_group(&mut store, founder, "  Beach House  ")?;
    assert_eq!(renamed.id, original.id);
    assert_eq!(renamed.name, "Beach House");
    assert_eq!(
        People::load(&store.load(PEOPLE_ROOM)?.document)?.group,
        renamed
    );

    assert!(group::rename_group(&mut store, outsider, "Hijacked").is_err());
    assert!(group::rename_group(&mut store, founder, "   ").is_err());
    assert!(group::rename_group(&mut store, founder, &"x".repeat(121)).is_err());
    Ok(())
}

#[test]
fn inspect_invite_extracts_group_id_and_name() -> Result<()> {
    let fixture = tempdir()?;
    let mut store = CheckpointStore::open(&fixture.path().join("group.sqlite"))?;
    let founder = SecretKey::generate().public();
    let created = group::create(&mut store, "Cabin", founder, "Alex")?;
    let token = group::issue(&mut store, founder, Some("Casey"))?.encode()?;

    let info = notes_peer::inspect_invite(token).expect("valid invite info");
    assert_eq!(info.group_id, created.id.to_string());
    assert_eq!(info.group_name, "Cabin");
    assert!(notes_peer::inspect_invite("not-a-valid-token".into()).is_none());
    Ok(())
}

#[test]
fn person_avatar_persists_validates_bounds_and_keeps_people_file_clean() -> Result<()> {
    let fixture = tempdir()?;
    let mut store = CheckpointStore::open(&fixture.path().join("group.sqlite"))?;
    let founder = SecretKey::generate().public();
    let outsider = SecretKey::generate().public();
    group::create(&mut store, "Home", founder, "Alex")?;

    let avatar = vec![0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10];
    group::set_person_avatar(&mut store, founder, Some(&avatar))?;
    let people = People::load(&store.load(PEOPLE_ROOM)?.document)?;
    let person_id = people.peers[&founder].person.unwrap();
    assert_eq!(people.avatars.get(&person_id), Some(&avatar));
    // PeopleFile serialized to .household.json does not include raw avatar bytes.
    let json = serde_json::to_string(&people.file())?;
    assert!(!json.contains("avatars"));

    assert!(group::set_person_avatar(&mut store, outsider, Some(&avatar)).is_err());
    assert!(group::set_person_avatar(&mut store, founder, Some(&[])).is_err());
    assert!(
        group::set_person_avatar(
            &mut store,
            founder,
            Some(&vec![7u8; group::MAX_AVATAR_BYTES + 1])
        )
        .is_err()
    );

    group::set_person_avatar(&mut store, founder, None)?;
    let cleared = People::load(&store.load(PEOPLE_ROOM)?.document)?;
    assert!(!cleared.avatars.contains_key(&person_id));
    Ok(())
}

#[test]
fn auto_hide_properties_defaults_updates_dedupes_and_preserves_empty_list() -> Result<()> {
    let fixture = tempdir()?;
    let mut store = CheckpointStore::open(&fixture.path().join("group.sqlite"))?;
    let founder = SecretKey::generate().public();
    let outsider = SecretKey::generate().public();
    group::create(&mut store, "Home", founder, "Alex")?;

    let initial = People::load(&store.load(PEOPLE_ROOM)?.document)?;
    assert_eq!(
        initial.auto_hide_properties,
        vec!["short-description", "description"]
    );
    assert_eq!(
        initial.file().auto_hide_properties,
        vec!["short-description", "description"]
    );

    // Updating trims, deduplicates case-insensitively, and persists.
    let updated = group::set_auto_hide_properties(
        &mut store,
        founder,
        &[
            "  short-description ".into(),
            "SHORT-DESCRIPTION".into(),
            "aliases".into(),
            "Description".into(),
        ],
    )?;
    assert_eq!(updated, vec!["short-description", "aliases", "Description"]);
    let reloaded = People::load(&store.load(PEOPLE_ROOM)?.document)?;
    assert_eq!(
        reloaded.auto_hide_properties,
        vec!["short-description", "aliases", "Description"]
    );

    // Explicitly clearing to empty stays empty instead of reverting to defaults.
    let cleared = group::set_auto_hide_properties(&mut store, founder, &[])?;
    assert!(cleared.is_empty());
    let after_clear = People::load(&store.load(PEOPLE_ROOM)?.document)?;
    assert!(after_clear.auto_hide_properties.is_empty());

    // Outsider or invalid keys are rejected.
    assert!(group::set_auto_hide_properties(&mut store, outsider, &["aliases".into()]).is_err());
    assert!(group::set_auto_hide_properties(&mut store, founder, &["   ".into()]).is_err());
    assert!(group::set_auto_hide_properties(&mut store, founder, &[("x".repeat(121))]).is_err());
    Ok(())
}

#[test]
fn legacy_people_file_without_auto_hide_defaults_and_reconciles() -> Result<()> {
    let fixture = tempdir()?;
    let mut store = CheckpointStore::open(&fixture.path().join("group.sqlite"))?;
    let founder = SecretKey::generate().public();
    group::create(&mut store, "Home", founder, "Alex")?;

    // Simulate a legacy Loro doc missing the auto_hide_properties key.
    let checkpoint = store.load(PEOPLE_ROOM)?;
    checkpoint
        .document
        .get_map("group")
        .delete("auto_hide_properties")?;
    checkpoint.document.commit();
    store.save(PEOPLE_ROOM, &checkpoint)?;

    let loaded = People::load(&store.load(PEOPLE_ROOM)?.document)?;
    assert_eq!(
        loaded.auto_hide_properties,
        vec!["short-description", "description"]
    );

    // Simulate a legacy .household.json file on disk without auto_hide_properties.
    let mut legacy_value = serde_json::to_value(loaded.file())?;
    legacy_value
        .as_object_mut()
        .unwrap()
        .remove("auto_hide_properties");
    let legacy_json = serde_json::to_string_pretty(&legacy_value)? + "\n";

    let folder_path = fixture.path().join("notes");
    std::fs::create_dir_all(&folder_path)?;
    std::fs::write(folder_path.join(".household.json"), &legacy_json)?;
    let root = std::sync::Arc::new(notes_peer::markdown::MarkdownRoot::open(&folder_path)?);
    notes_peer::folder::FolderProjection::new(&mut store, &root).reconcile_people()?;

    let projected: notes_peer::group::PeopleFile = serde_json::from_str(&std::fs::read_to_string(
        folder_path.join(".household.json"),
    )?)?;
    assert_eq!(
        projected.auto_hide_properties,
        vec!["short-description", "description"]
    );

    // Editing .household.json on disk propagates back into PEOPLE_ROOM.
    let mut edited = projected;
    edited.auto_hide_properties = vec!["short-description".into(), "aliases".into()];
    std::fs::write(
        folder_path.join(".household.json"),
        serde_json::to_string_pretty(&edited)? + "\n",
    )?;
    notes_peer::folder::FolderProjection::new(&mut store, &root).reconcile_people()?;

    let synced = People::load(&store.load(PEOPLE_ROOM)?.document)?;
    assert_eq!(
        synced.auto_hide_properties,
        vec!["short-description", "aliases"]
    );
    Ok(())
}

#[test]
fn remove_member_tombstones_safely_across_concurrent_crdt_edits_and_preserves_history() -> Result<()>
{
    let fixture = tempdir()?;
    let mut founder_store = CheckpointStore::open(&fixture.path().join("founder.sqlite"))?;
    let mut casey_store = CheckpointStore::open(&fixture.path().join("casey.sqlite"))?;
    let founder = SecretKey::generate().public();
    group::create(&mut founder_store, "Home", founder, "Alex")?;
    let invite = group::issue(&mut founder_store, founder, Some("Casey"))?;
    let casey_endpoint = invite.secret().public();

    // Seed Casey's store with the initial PEOPLE_ROOM snapshot and record Casey's peer_id.
    let initial_snapshot = founder_store
        .load(PEOPLE_ROOM)?
        .document
        .export(loro::ExportMode::Snapshot)?;
    let casey_checkpoint = casey_store.load(PEOPLE_ROOM)?;
    casey_checkpoint.document.import(&initial_snapshot)?;
    casey_store.save(PEOPLE_ROOM, &casey_checkpoint)?;
    group::register_peer_author(&mut casey_store, casey_endpoint)?;
    let casey_peer_id = casey_store.author();

    // Sync Casey's registered peer_id back to founder.
    let casey_update = casey_store
        .load(PEOPLE_ROOM)?
        .document
        .export(loro::ExportMode::Snapshot)?;
    let founder_cp = founder_store.load(PEOPLE_ROOM)?;
    founder_cp.document.import(&casey_update)?;
    founder_store.save(PEOPLE_ROOM, &founder_cp)?;

    let people_before = People::load(&founder_store.load(PEOPLE_ROOM)?.document)?;
    let founder_person_id = people_before.peers[&founder].person.unwrap();
    let casey_person_id = people_before.peers[&casey_endpoint].person.unwrap();

    // Self-removal is rejected.
    assert!(group::remove_member(&mut founder_store, founder, founder_person_id).is_err());

    // Founder removes Casey while Casey concurrently renames and registers a fork author offline.
    group::remove_member(&mut founder_store, founder, casey_person_id)?;
    // Idempotent second call succeeds.
    group::remove_member(&mut founder_store, founder, casey_person_id)?;

    group::rename_person(&mut casey_store, casey_endpoint, "Casey Renamed")?;
    group::register_fork_author(&mut casey_store, 9999)?;

    // Merge both directions: must never fail People::load ("unknown person") and must never resurrect Casey.
    let founder_bytes = founder_store
        .load(PEOPLE_ROOM)?
        .document
        .export(loro::ExportMode::Snapshot)?;
    let casey_bytes = casey_store
        .load(PEOPLE_ROOM)?
        .document
        .export(loro::ExportMode::Snapshot)?;

    let merged_cp = founder_store.load(PEOPLE_ROOM)?;
    merged_cp.document.import(&casey_bytes)?;
    founder_store.save(PEOPLE_ROOM, &merged_cp)?;

    let merged_casey_cp = casey_store.load(PEOPLE_ROOM)?;
    merged_casey_cp.document.import(&founder_bytes)?;
    casey_store.save(PEOPLE_ROOM, &merged_casey_cp)?;

    let merged = People::load(&founder_store.load(PEOPLE_ROOM)?.document)?;
    assert!(!merged.is_active_person(&casey_person_id));
    assert!(!merged.is_active_peer(&casey_endpoint));
    assert!(merged.is_active_person(&founder_person_id));
    assert!(merged.is_active_peer(&founder));
    // Historical attribution stays intact.
    assert!(matches!(
        merged.author_for_peer_id(casey_peer_id),
        Some(notes_peer::group::PeerAuthor::Person(p)) if p.id == casey_person_id
    ));
    Ok(())
}

#[test]
fn set_member_hidden_merges_cleanly_with_concurrent_renames_and_household_json() -> Result<()> {
    let fixture = tempdir()?;
    let mut founder_store = CheckpointStore::open(&fixture.path().join("founder.sqlite"))?;
    let mut daemon_store = CheckpointStore::open(&fixture.path().join("daemon.sqlite"))?;
    let founder = SecretKey::generate().public();
    group::create(&mut founder_store, "Home", founder, "Alex")?;
    let invite = group::issue(&mut founder_store, founder, Some("Kind2"))?;
    let daemon_endpoint = invite.secret().public();

    // Seed daemon store from founder's PEOPLE_ROOM snapshot.
    let initial = founder_store
        .load(PEOPLE_ROOM)?
        .document
        .export(loro::ExportMode::Snapshot)?;
    let daemon_cp = daemon_store.load(PEOPLE_ROOM)?;
    daemon_cp.document.import(&initial)?;
    daemon_store.save(PEOPLE_ROOM, &daemon_cp)?;

    let people_before = People::load(&founder_store.load(PEOPLE_ROOM)?.document)?;
    let daemon_person_id = people_before.peers[&daemon_endpoint].person.unwrap();

    // Daemon auto-hides itself while founder concurrently renames daemon's peer or edits people.
    group::set_member_hidden(&mut daemon_store, daemon_endpoint, daemon_person_id, true)?;
    group::rename_person(&mut founder_store, founder, "Alex Updated")?;

    // Merge both directions.
    let daemon_snap = daemon_store
        .load(PEOPLE_ROOM)?
        .document
        .export(loro::ExportMode::Snapshot)?;
    let founder_cp = founder_store.load(PEOPLE_ROOM)?;
    founder_cp.document.import(&daemon_snap)?;
    founder_store.save(PEOPLE_ROOM, &founder_cp)?;

    let merged = People::load(&founder_store.load(PEOPLE_ROOM)?.document)?;
    assert!(merged.is_active_person(&daemon_person_id));
    assert!(merged.is_active_peer(&daemon_endpoint));
    assert!(merged.hidden_people.contains(&daemon_person_id));
    assert_eq!(
        merged.people[&merged.peers[&founder].person.unwrap()].name,
        "Alex Updated"
    );

    // Unrelated .household.json edit must NOT clobber hidden_people.
    let base_file = people_before.file();
    let mut edited_file = base_file.clone();
    edited_file.auto_hide_properties = vec!["description".into()];
    let cp = founder_store.load(PEOPLE_ROOM)?;
    merged.apply_file_changes(&cp.document, base_file, edited_file)?;
    founder_store.save(PEOPLE_ROOM, &cp)?;
    let after_unrelated = People::load(&founder_store.load(PEOPLE_ROOM)?.document)?;
    assert!(after_unrelated.hidden_people.contains(&daemon_person_id));

    // Founder unhides daemon; revoked member cannot be hidden.
    group::set_member_hidden(&mut founder_store, founder, daemon_person_id, false)?;
    let unhidden = People::load(&founder_store.load(PEOPLE_ROOM)?.document)?;
    assert!(!unhidden.hidden_people.contains(&daemon_person_id));

    group::remove_member(&mut founder_store, founder, daemon_person_id)?;
    assert!(group::set_member_hidden(&mut founder_store, founder, daemon_person_id, true).is_err());
    Ok(())
}

#[test]
fn apply_file_changes_revokes_via_tombstones_preserving_history_and_rejects_resurrection()
-> Result<()> {
    let fixture = tempdir()?;
    let mut store = CheckpointStore::open(&fixture.path().join("group.sqlite"))?;
    let founder = SecretKey::generate().public();
    group::create(&mut store, "Home", founder, "Alex")?;
    let invite = group::issue(&mut store, founder, Some("Casey"))?;
    let casey_endpoint = invite.secret().public();

    // Record Casey's Loro peer_id so we can verify historical attribution survives revocation.
    let casey_loro_peer_id = 424242u64;
    let cp = store.load(PEOPLE_ROOM)?;
    let before = People::load(&cp.document)?;
    let casey_person_id = before.peers[&casey_endpoint].person.unwrap();
    let mut casey_peer = before.peers[&casey_endpoint].clone();
    casey_peer.loro_peer_id = Some(casey_loro_peer_id);
    People::put_peer(&cp.document, &casey_peer)?;
    store.save(PEOPLE_ROOM, &cp)?;

    // Remove Casey and Casey's peer via PeopleFile / apply_file_changes.
    let cp = store.load(PEOPLE_ROOM)?;
    let current = People::load(&cp.document)?;
    let base_file = current.file();
    let mut edited_file = base_file.clone();
    edited_file.peers.retain(|p| p.endpoint != casey_endpoint);
    edited_file.people.retain(|p| p.id != casey_person_id);
    current.apply_file_changes(&cp.document, base_file.clone(), edited_file.clone())?;
    store.save(PEOPLE_ROOM, &cp)?;

    let after = People::load(&store.load(PEOPLE_ROOM)?.document)?;
    // Tombstoned, NOT hard-deleted:
    assert!(after.people.contains_key(&casey_person_id));
    assert!(after.peers.contains_key(&casey_endpoint));
    assert!(after.revoked_people.contains(&casey_person_id));
    assert!(after.revoked_peers.contains(&casey_endpoint));
    assert!(!after.is_active_person(&casey_person_id));
    assert!(!after.is_active_peer(&casey_endpoint));
    // Historical attribution stays intact:
    assert!(matches!(
        after.author_for_peer_id(casey_loro_peer_id),
        Some(notes_peer::group::PeerAuthor::Person(p)) if p.id == casey_person_id
    ));
    // Projected PeopleFile omits revoked people and peers:
    let projected = after.file();
    assert!(!projected.people.iter().any(|p| p.id == casey_person_id));
    assert!(!projected.peers.iter().any(|p| p.endpoint == casey_endpoint));

    // Attempting to resurrect Casey via apply_file_changes must fail:
    let cp = store.load(PEOPLE_ROOM)?;
    assert!(
        after
            .apply_file_changes(&cp.document, projected, base_file)
            .is_err()
    );
    Ok(())
}

#[tokio::test]
async fn people_validate_successor_rejects_erased_revocation_tombstones_on_remote_import()
-> Result<()> {
    let fixture = tempdir()?;
    let founder_path = fixture.path().join("founder.sqlite");
    let peer_path = fixture.path().join("peer.sqlite");
    let founder = notes_peer::LocalNotes::open(founder_path.to_string_lossy().into_owned())?;
    let peer = notes_peer::LocalNotes::open(peer_path.to_string_lossy().into_owned())?;

    founder.create_group("Home".into(), "Alex".into(), true)?;
    founder.start_sync().await?;

    let peer_invite = founder.issue_invite("Bob".into())?;
    peer.enroll(peer_invite, true).await?;
    peer.synchronize().await?;

    // Add Casey and a second device for Alex, then revoke both.
    let casey_invite = founder.issue_invite("Casey".into())?;
    let casey_ep = GroupInvite::decode(&casey_invite)?.secret().public();
    let roster_before = founder.roster()?.unwrap();
    let casey_id = roster_before
        .members
        .iter()
        .find(|m| m.name == "Casey")
        .unwrap()
        .id
        .clone();
    founder.remove_member(casey_id.clone())?;

    // Sync revocation to Bob.
    peer.synchronize().await?;
    let founder_store = CheckpointStore::open(&founder_path)?;
    let before_people = People::load(&founder_store.load(PEOPLE_ROOM)?.document)?;
    let casey_uuid = uuid::Uuid::parse_str(&casey_id)?;
    assert!(before_people.revoked_people.contains(&casey_uuid));
    assert!(!before_people.is_active_peer(&casey_ep));

    // Direct unit check on People::validate_successor:
    let tampered_doc = founder_store.load(PEOPLE_ROOM)?.document;
    tampered_doc.get_map("revoked_people").delete(&casey_id)?;
    tampered_doc.commit();
    let tampered_people = People::load(&tampered_doc)?;
    assert!(before_people.validate_successor(&tampered_people).is_err());

    // Malicious remote peer deletes the REVOKED_PEOPLE tombstone in its local store and tries to sync.
    {
        let mut peer_store = CheckpointStore::open(&peer_path)?;
        let cp = peer_store.load(PEOPLE_ROOM)?;
        cp.document.get_map("revoked_people").delete(&casey_id)?;
        cp.document.commit();
        peer_store.save(PEOPLE_ROOM, &cp)?;
    }

    // Founder must reject Bob's non-monotonic PEOPLE_ROOM update during sync!
    assert!(peer.synchronize().await.is_err());

    // Founder's tombstone must still be intact.
    let after_people = People::load(&founder_store.load(PEOPLE_ROOM)?.document)?;
    assert!(after_people.revoked_people.contains(&casey_uuid));
    assert!(!after_people.is_active_person(&casey_uuid));

    founder.pause().await;
    peer.pause().await;
    Ok(())
}

#[tokio::test]
async fn local_commands_and_pins_stay_out_of_ordinary_peer_sync_on_linking() -> Result<()> {
    use notes_peer::{CommandFileError, CommandPinCell, LocalNotes};

    let fixture = tempdir()?;
    let founder_path = fixture
        .path()
        .join("founder.sqlite")
        .to_string_lossy()
        .into_owned();
    let peer_path = fixture
        .path()
        .join("peer.sqlite")
        .to_string_lossy()
        .into_owned();
    let founder = LocalNotes::open(founder_path.clone())?;
    let peer = LocalNotes::open(peer_path.clone())?;
    let file = founder.create_command_file(
        uuid::Uuid::new_v4().to_string(),
        r#"{"title":"Local Focus","steps":[{"number":0,"command":"layout.switch"}],"next_input_number":1}"#.into(),
    )?;
    founder.write_command_pin_cell(
        CommandPinCell {
            settings_path: ".settings.json".into(),
            child: None,
        },
        None,
        Some(vec![file.path.clone()]),
    )?;
    founder.save_note("shared.md".into(), "# Ordinary note".into())?;

    founder.create_group("Home".into(), "Alex".into(), true)?;
    founder.start_sync().await?;
    peer.enroll(founder.issue_invite("Bob".into())?, true)
        .await?;
    peer.synchronize().await?;
    assert_eq!(peer.notes()?[0].path, "shared.md");

    peer.save_note("from-peer.md".into(), "# Peer note".into())?;
    peer.synchronize().await?;
    assert!(
        founder
            .notes()?
            .iter()
            .any(|note| note.path == "from-peer.md")
    );
    assert!(matches!(
        founder.read_command_file(file.path),
        Err(CommandFileError::Unavailable)
    ));
    drop(peer);
    let reopened = LocalNotes::open(peer_path.clone())?;
    assert!(
        reopened
            .notes()?
            .iter()
            .any(|note| note.path == "shared.md")
    );
    let db = rusqlite::Connection::open(peer_path)?;
    for table in ["command_file", "command_pin_cell"] {
        let count: i64 = db.query_row(&format!("SELECT count(*) FROM {table}"), [], |row| {
            row.get(0)
        })?;
        assert_eq!(count, 0, "peer received rows in {table}");
    }
    Ok(())
}
