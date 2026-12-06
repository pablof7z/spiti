use anyhow::Result;
use iroh::SecretKey;
use notes_peer::{
    checkpoint::CheckpointStore,
    group::{self, Environment, GroupInvite, PEOPLE_ROOM, People},
};
use tempfile::tempdir;

#[test]
fn any_member_can_add_someone_through_the_shared_people_file() -> Result<()> {
    let fixture = tempdir()?;
    let state = fixture.path().join("group.sqlite");
    let founder = SecretKey::generate().public();
    let mut store = CheckpointStore::open(&state)?;
    let group = group::create(
        &mut store,
        "Lunch group",
        Environment::Staging,
        founder,
        "Alex",
    )?;
    let invitation = group::issue(&mut store, founder, Some("Casey"))?;
    let decoded = GroupInvite::decode(&invitation.encode()?)?;
    assert_eq!(decoded.group, group);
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
    group::create(
        &mut store,
        "Shared notes",
        Environment::Staging,
        first,
        "Sam",
    )?;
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
