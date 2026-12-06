use std::{
    collections::BTreeMap,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use anyhow::{Result, anyhow};
use iroh::{Endpoint, RelayMode, SecretKey, endpoint::presets};
use loro_protocol::Permission;
use notes_kind2::workspace_peer::Kind2Workspace;
use notes_peer::{
    checkpoint::CheckpointStore,
    membership::{DeviceGrant, Environment, Person, Roster, VerifiedRoster, WorkspaceIdentity},
    session::{exchange_room, receive_room},
    transport::ALPN,
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::WorkspacePath,
};
use tempfile::tempdir;
use uuid::Uuid;

async fn endpoint(secret: SecretKey) -> Result<Endpoint> {
    Ok(Endpoint::builder(presets::Minimal)
        .clear_ip_transports()
        .bind_addr((std::net::Ipv4Addr::LOCALHOST, 0))?
        .relay_mode(RelayMode::Disabled)
        .alpns(vec![ALPN.to_vec()])
        .secret_key(secret)
        .bind()
        .await?)
}

async fn sync_room(
    phone: &Endpoint,
    kind2: &Endpoint,
    phone_store: &mut CheckpointStore,
    kind2_store: &mut Kind2Workspace,
    workspace: &WorkspaceIdentity,
    roster: &VerifiedRoster,
    room: &str,
) -> Result<()> {
    let (client, server) = tokio::try_join!(
        async { Ok::<_, anyhow::Error>(phone.connect(kind2.addr(), ALPN).await?) },
        async {
            Ok::<_, anyhow::Error>(
                kind2
                    .accept()
                    .await
                    .ok_or_else(|| anyhow!("endpoint closed"))?
                    .await?,
            )
        },
    )?;
    tokio::try_join!(
        exchange_room(&client, room, roster, phone_store),
        receive_room(&server, workspace, 1, kind2_store, |candidate| {
            (candidate == room).then_some(Permission::Write)
        }),
    )?;
    Ok(())
}

#[tokio::test]
async fn nonoverlapping_approved_phones_exchange_markdown_through_restarted_kind2() -> Result<()> {
    tokio::time::timeout(Duration::from_secs(30), handoff()).await?
}

async fn handoff() -> Result<()> {
    let fixture = tempdir()?;
    let markdown = fixture.path().join("notes");
    std::fs::create_dir(&markdown)?;
    let server_state = fixture.path().join("kind2.sqlite");
    let authority = SecretKey::generate();
    let first = SecretKey::generate();
    let second = SecretKey::generate();
    let household = WorkspaceIdentity {
        id: Uuid::new_v4(),
        environment: Environment::Staging,
        authority: authority.public(),
        kind2: authority.public(),
        relay: "https://relay.example.invalid".parse()?,
    };
    let member = Uuid::new_v4();
    let issued_at = SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs();
    let signed = Roster {
        workspace: household.id,
        environment: household.environment,
        sequence: 1,
        issued_at,
        expires_at: issued_at + 60,
        people: BTreeMap::from([(
            member,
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
                endpoint: first.public(),
                person: Some(member),
                can_invite: true,
            },
            DeviceGrant {
                endpoint: second.public(),
                person: Some(member),
                can_invite: true,
            },
        ],
    }
    .sign(&authority)?;
    let roster = VerifiedRoster::verify(&signed, &household, issued_at, 1)?;
    let doc_id = Uuid::new_v4();
    let room = format!("note/{doc_id}");

    {
        let kind2 = endpoint(authority.clone()).await?;
        let phone = endpoint(first).await?;
        let mut phone_store = CheckpointStore::open(&fixture.path().join("first.sqlite"))?;
        let mut kind2_store = Kind2Workspace::open(&server_state, &markdown)?;
        let catalog = phone_store.load(CATALOG_ROOM)?;
        Catalog::load(&catalog.document)?.insert(
            &catalog.document,
            doc_id,
            &WorkspacePath::parse("README.md")?,
        )?;
        let note = phone_store.load(&room)?;
        note.document
            .get_text("content")
            .insert(0, "- [x] Oat milk")?;
        phone_store.save_all(&[(CATALOG_ROOM, &catalog), (&room, &note)])?;
        sync_room(
            &phone,
            &kind2,
            &mut phone_store,
            &mut kind2_store,
            &household,
            &roster,
            CATALOG_ROOM,
        )
        .await?;
        sync_room(
            &phone,
            &kind2,
            &mut phone_store,
            &mut kind2_store,
            &household,
            &roster,
            &room,
        )
        .await?;
        assert_eq!(
            std::fs::read_to_string(markdown.join("README.md"))?,
            "- [x] Oat milk"
        );
        assert_eq!(
            phone_store.load(&room)?.kind2_coverage,
            Some(note.document.oplog_vv())
        );
        tokio::join!(kind2.close(), phone.close());
    }

    let kind2 = endpoint(authority).await?;
    let phone = endpoint(second).await?;
    let mut phone_store = CheckpointStore::open(&fixture.path().join("second.sqlite"))?;
    let mut kind2_store = Kind2Workspace::open(&server_state, &markdown)?;
    sync_room(
        &phone,
        &kind2,
        &mut phone_store,
        &mut kind2_store,
        &household,
        &roster,
        CATALOG_ROOM,
    )
    .await?;
    let catalog = phone_store.load(CATALOG_ROOM)?;
    assert_eq!(
        Catalog::load(&catalog.document)?
            .entries()
            .next()
            .unwrap()
            .document,
        doc_id
    );
    sync_room(
        &phone,
        &kind2,
        &mut phone_store,
        &mut kind2_store,
        &household,
        &roster,
        &room,
    )
    .await?;
    assert_eq!(
        phone_store
            .load(&room)?
            .document
            .get_text("content")
            .to_string(),
        "- [x] Oat milk"
    );
    tokio::join!(kind2.close(), phone.close());
    Ok(())
}
