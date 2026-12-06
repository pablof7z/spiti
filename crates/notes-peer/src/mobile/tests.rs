use std::{collections::BTreeMap, sync::Arc, time::Duration};

use iroh::{RelayMode, endpoint::presets};
use tempfile::tempdir;
use uuid::Uuid;

use crate::{
    membership::{DeviceGrant, Person, WorkspaceIdentity, set_roster_proof},
    transport::PeerNetwork,
    workspace_path::WorkspacePath,
};

use super::*;

#[tokio::test]
async fn approved_phones_exchange_notes_and_presence_while_kind2_is_offline() -> Result<()> {
    timeout(Duration::from_secs(30), async {
        exchange_without_kind2(false).await?;
        exchange_without_kind2(true).await
    })
    .await?
}

async fn exchange_without_kind2(relayed: bool) -> Result<()> {
    let dir = tempdir()?;
    let first = Arc::new(Mutex::new(CheckpointStore::open(
        &dir.path().join("first.sqlite"),
    )?));
    let second = Arc::new(Mutex::new(CheckpointStore::open(
        &dir.path().join("second.sqlite"),
    )?));
    let first_key = SecretKey::generate();
    let second_key = SecretKey::generate();
    let authority = SecretKey::generate();
    let server = if relayed {
        Some(iroh::test_utils::run_relay_server().await?)
    } else {
        None
    };
    let relay = match &server {
        Some((_, url, _)) => url.clone(),
        None => "https://relay.example.invalid".parse()?,
    };
    let destination = Provisioning {
        workspace: WorkspaceIdentity {
            id: Uuid::new_v4(),
            environment: Environment::Staging,
            kind2: authority.public(),
            authority: authority.public(),
            relay: Some(relay.clone()),
        },
        loopback_port: None,
    };
    let person = Uuid::new_v4();
    let timestamp = now()?;
    let signed = Roster {
        workspace: destination.workspace.id,
        environment: destination.workspace.environment,
        sequence: 1,
        issued_at: timestamp,
        expires_at: timestamp + 60,
        people: BTreeMap::from([(
            person,
            Person {
                display_name: "Synthetic household member".into(),
                detail: None,
            },
        )]),
        devices: vec![
            DeviceGrant {
                endpoint: authority.public(),
                person: None,
                can_invite: true,
            },
            DeviceGrant {
                endpoint: first_key.public(),
                person: Some(person),
                can_invite: true,
            },
            DeviceGrant {
                endpoint: second_key.public(),
                person: Some(person),
                can_invite: true,
            },
        ],
    }
    .sign(&authority)?;
    for store in [&first, &second] {
        let mut rooms = MobileRooms(store);
        let checkpoint = rooms.load_room(MEMBERSHIP_ROOM)?;
        set_roster_proof(&checkpoint.document, &signed)?;
        rooms.persist_room(MEMBERSHIP_ROOM, &checkpoint)?;
    }
    let endpoint = |key| async {
        match &server {
            Some((map, _, _)) => Ok(Endpoint::builder(presets::Minimal)
                .clear_ip_transports()
                .alpns(vec![ALPN.to_vec()])
                .relay_mode(RelayMode::Custom(map.clone()))
                .ca_tls_config(iroh_relay::tls::CaTlsConfig::insecure_skip_verify())
                .secret_key(key)
                .bind()
                .await?),
            None => PeerNetwork::Loopback.bind(key, 0).await,
        }
    };
    let a = endpoint(first_key).await?;
    let b = endpoint(second_key).await?;
    let addr = if relayed {
        tokio::join!(a.online(), b.online());
        EndpointAddr::new(b.id()).with_relay_url(relay)
    } else {
        b.addr()
    };
    let mut rooms = MobileRooms(&first);
    let roster = rooms.approval(&destination)?;
    let doc = Uuid::new_v4();
    let room = format!("note/{doc}");
    let catalog = rooms.load_room(CATALOG_ROOM)?;
    Catalog::load(&catalog.document)?.insert(
        &catalog.document,
        doc,
        &WorkspacePath::parse("README.md")?,
    )?;
    rooms.persist_room(CATALOG_ROOM, &catalog)?;
    let note = rooms.load_room(&room)?;
    note.document
        .get_text("content")
        .insert(0, "One offline phone.\n")?;
    rooms.persist_room(&room, &note)?;

    let first_presence = Presence::default();
    let second_presence = Arc::new(Presence::default());
    first_presence.edit(Some(room.clone()), "Synthetic A", true);
    second_presence.edit(Some(room.clone()), "Synthetic B", false);
    let listener = tokio::spawn(accept_peers(
        b.clone(),
        destination.clone(),
        second.clone(),
        second_presence.clone(),
    ));
    sync_peer(&a, addr.clone(), &roster, &mut rooms, &first_presence).await?;
    let mut receiving = MobileRooms(&second);
    assert_eq!(
        receiving
            .load_room(&room)?
            .document
            .get_text("content")
            .to_string(),
        "One offline phone.\n"
    );
    assert!(rooms.load_room(&room)?.kind2_coverage.is_none());
    assert!(receiving.load_room(&room)?.kind2_coverage.is_none());
    assert_eq!(first_presence.visible()[0].name, "Synthetic B");
    assert!(second_presence.visible()[0].editing);

    second_presence.edit(None, "", false);
    sync_peer(&a, addr, &roster, &mut rooms, &first_presence).await?;
    assert!(first_presence.visible().is_empty());
    if !relayed {
        let kind2_store = Arc::new(Mutex::new(CheckpointStore::open(
            &dir.path().join("kind2.sqlite"),
        )?));
        let checkpoint = MobileRooms(&kind2_store).load_room(MEMBERSHIP_ROOM)?;
        set_roster_proof(&checkpoint.document, &signed)?;
        MobileRooms(&kind2_store).persist_room(MEMBERSHIP_ROOM, &checkpoint)?;
        let kind2 = PeerNetwork::Loopback.bind(authority, 0).await?;
        let kind2_listener = tokio::spawn(accept_peers(
            kind2.clone(),
            destination,
            kind2_store,
            Arc::new(Presence::default()),
        ));
        sync_peer(&a, kind2.addr(), &roster, &mut rooms, &first_presence).await?;
        assert!(rooms.load_room(&room)?.kind2_coverage.is_some());
        kind2.close().await;
        kind2_listener.await?;
    }
    tokio::join!(a.close(), b.close());
    listener.await?;
    Ok(())
}
