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
        group::set_person_avatar(&mut store, founder, Some(&vec![7u8; group::MAX_AVATAR_BYTES + 1]))
            .is_err()
    );

    group::set_person_avatar(&mut store, founder, None)?;
    let cleared = People::load(&store.load(PEOPLE_ROOM)?.document)?;
    assert!(!cleared.avatars.contains_key(&person_id));
    Ok(())
}
