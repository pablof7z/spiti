use std::time::Duration;

use crate::{
    checkpoint::CheckpointStore,
    session::{
        RoomAccess, RoomDeclined, accept_join, exchange as exchange_room, receive_document,
    },
    transport::ALPN,
};
use anyhow::{Result, anyhow};
use iroh::{Endpoint, EndpointAddr, RelayMode, SecretKey, endpoint::presets};
use loro_protocol::Permission;
use tempfile::tempdir;
use tokio::time::timeout;

const ROOM: &str = "note/a79836be-1d3e-454e-9536-fc9e9c9bdf83";

#[tokio::test]
async fn exchanges_a_document_over_a_direct_iroh_connection() -> Result<()> {
    timeout(Duration::from_secs(30), exchange(false, false)).await?
}

#[tokio::test]
async fn exchanges_the_same_document_over_an_iroh_relay() -> Result<()> {
    timeout(Duration::from_secs(30), exchange(true, false)).await?
}

#[tokio::test]
async fn reassembles_a_large_loro_update_over_the_same_connection() -> Result<()> {
    timeout(Duration::from_secs(30), exchange(false, true)).await?
}

async fn exchange(relay: bool, large: bool) -> Result<()> {
    let relay_backend = if relay {
        Some(iroh::test_utils::run_relay_server().await?)
    } else {
        None
    };
    let phone_key = SecretKey::generate();
    let kind2_key = SecretKey::generate();
    let relay_mode = relay_backend
        .as_ref()
        .map_or(RelayMode::Disabled, |(map, _, _)| {
            RelayMode::Custom(map.clone())
        });
    let phone = endpoint(phone_key.clone(), relay_mode.clone()).await?;
    let kind2 = endpoint(kind2_key.clone(), relay_mode).await?;
    let relay_url = match relay_backend.as_ref() {
        Some((_, url, _)) => {
            tokio::join!(kind2.online(), phone.online());
            url.clone()
        }
        None => "https://relay.example.invalid".parse()?,
    };
    let directory = tempdir()?;
    let phone_path = directory.path().join("phone.sqlite");
    let kind2_path = directory.path().join("kind2.sqlite");
    let mut phone_store = CheckpointStore::open(&phone_path)?;
    let phone_note = phone_store.load(ROOM)?;
    let mut phone_markdown = "Oat milk\n".to_owned();
    if large {
        for _ in 0..24_000 {
            phone_markdown.push_str(&uuid::Uuid::new_v4().simple().to_string());
            phone_markdown.push('\n');
        }
    }
    phone_note
        .document
        .get_text("content")
        .insert(0, &phone_markdown)?;
    if large {
        let bytes = phone_note
            .document
            .export(loro::ExportMode::all_updates())?;
        assert!(bytes.len() > loro_protocol::MAX_MESSAGE_SIZE);
    }
    phone_store.save(ROOM, &phone_note)?;
    let mut kind2_store = CheckpointStore::open(&kind2_path)?;
    let kind2_note = kind2_store.load(ROOM)?;
    kind2_note
        .document
        .get_text("content")
        .insert(0, "Apples\n")?;
    kind2_store.save(ROOM, &kind2_note)?;

    let destination = if relay {
        EndpointAddr::new(kind2.id()).with_relay_url(relay_url)
    } else {
        kind2.addr()
    };
    let accepted = async {
        Ok::<_, anyhow::Error>(
            kind2
                .accept()
                .await
                .ok_or_else(|| anyhow!("endpoint closed"))?
                .await?,
        )
    };
    let (client, server) = tokio::try_join!(
        async { Ok::<_, anyhow::Error>(phone.connect(destination, ALPN).await?) },
        accepted,
    )?;
    tokio::try_join!(
        exchange_room(&client, ROOM, b"test group", true, &mut phone_store),
        async {
            let incoming = accept_join(&server).await?;
            receive_document(incoming, &mut kind2_store, |_, room, auth| {
                if room == ROOM && auth == b"test group" {
                    Ok(RoomAccess::Allowed(Permission::Write))
                } else {
                    Ok(RoomAccess::Denied)
                }
            })
            .await
        },
    )?;
    drop((client, server));
    tokio::join!(kind2.close(), phone.close());

    let confirmed = phone_store.load(ROOM)?;
    assert_eq!(
        confirmed.confirmed_coverage,
        Some(confirmed.document.oplog_vv())
    );
    let phone_text = phone_store
        .load(ROOM)?
        .document
        .get_text("content")
        .to_string();
    drop(kind2_store);
    let kind2_text = CheckpointStore::open(&kind2_path)?
        .load(ROOM)?
        .document
        .get_text("content")
        .to_string();
    assert_eq!(phone_text, kind2_text);
    assert!(kind2_text.contains("Apples\n"));
    assert!(kind2_text.contains("Oat milk\n"));
    Ok(())
}

#[tokio::test]
async fn room_access_variants_decode_to_typed_room_declined() -> Result<()> {
    let client_ep = endpoint(SecretKey::generate(), RelayMode::Disabled).await?;
    let server_ep = endpoint(SecretKey::generate(), RelayMode::Disabled).await?;
    let dir = tempdir()?;
    let mut client_store = CheckpointStore::open(&dir.path().join("client.sqlite"))?;
    let mut server_store = CheckpointStore::open(&dir.path().join("server.sqlite"))?;

    let accepted = async {
        Ok::<_, anyhow::Error>(
            server_ep
                .accept()
                .await
                .ok_or_else(|| anyhow!("endpoint closed"))?
                .await?,
        )
    };
    let (client, server) = tokio::try_join!(
        async { Ok::<_, anyhow::Error>(client_ep.connect(server_ep.addr(), ALPN).await?) },
        accepted,
    )?;

    for (access, check) in [
        (
            RoomAccess::OutOfScope,
            (|d: &RoomDeclined| matches!(d, RoomDeclined::OutOfScope)) as fn(&RoomDeclined) -> bool,
        ),
        (
            RoomAccess::NotFound,
            (|d: &RoomDeclined| matches!(d, RoomDeclined::NotFound)) as fn(&RoomDeclined) -> bool,
        ),
        (
            RoomAccess::Denied,
            (|d: &RoomDeclined| matches!(d, RoomDeclined::AuthFailed)) as fn(&RoomDeclined) -> bool,
        ),
    ] {
        let (client_res, server_res) = tokio::join!(
            exchange_room(&client, ROOM, b"test group", false, &mut client_store),
            async {
                let incoming = accept_join(&server).await?;
                receive_document(incoming, &mut server_store, |_, _, _| Ok(access)).await
            },
        );
        server_res?;
        let err = client_res.unwrap_err();
        let declined = err
            .downcast_ref::<RoomDeclined>()
            .expect("error must downcast to RoomDeclined");
        assert!(check(declined), "unexpected RoomDeclined: {declined:?}");
    }

    drop((client, server));
    tokio::join!(server_ep.close(), client_ep.close());
    Ok(())
}

async fn endpoint(key: SecretKey, relay: RelayMode) -> Result<Endpoint> {
    let mut builder = Endpoint::builder(presets::Minimal)
        .clear_ip_transports()
        .alpns(vec![ALPN.to_vec()])
        .secret_key(key);
    if matches!(relay, RelayMode::Disabled) {
        builder = builder.bind_addr((std::net::Ipv4Addr::LOCALHOST, 0))?;
    } else {
        // The upstream fixture uses a temporary self-signed loopback relay.
        builder = builder.ca_tls_config(iroh_relay::tls::CaTlsConfig::insecure_skip_verify());
    }
    Ok(builder.relay_mode(relay).bind().await?)
}
