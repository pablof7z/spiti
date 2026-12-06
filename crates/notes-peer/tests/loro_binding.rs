mod support;

use std::time::Duration;

use anyhow::{Result, anyhow};
use iroh::{EndpointAddr, RelayMode, SecretKey};
use loro_protocol::Permission;
use notes_peer::{
    checkpoint::CheckpointStore,
    session::{exchange_room, receive_room},
    transport::ALPN,
};
use tempfile::tempdir;
use tokio::time::timeout;

const ROOM: &str = "note/a79836be-1d3e-454e-9536-fc9e9c9bdf83";

#[test]
fn bounded_decoder_rejects_oversized_doc_update_count() {
    // 4-byte CRDT magic (%LOR) + room_id ("a") + DocUpdate tag (0x03) + huge uleb128 count + 8-byte batch id
    let mut payload = Vec::new();
    payload.extend_from_slice(b"%LOR");
    payload.push(1);
    payload.push(b'a');
    payload.push(0x03);
    // uleb128 encoding of u64::MAX (10 bytes)
    payload.extend_from_slice(&[0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01]);
    payload.extend_from_slice(&[0u8; 8]);
    let error = notes_peer::transport::decode_bounded(&payload).unwrap_err();
    assert!(
        error
            .to_string()
            .contains("DocUpdate count exceeds remaining frame bytes"),
        "unexpected error: {error}"
    );
}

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
    let phone = support::endpoint(phone_key.clone(), relay_mode.clone()).await?;
    let kind2 = support::endpoint(kind2_key.clone(), relay_mode).await?;
    let relay_url = match relay_backend.as_ref() {
        Some((_, url, _)) => {
            tokio::join!(kind2.online(), phone.online());
            url.clone()
        }
        None => "https://relay.example.invalid".parse()?,
    };
    let (workspace, roster) = support::roster(&kind2_key, &phone_key, relay_url.clone())?;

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
        exchange_room(&client, ROOM, &roster, &mut phone_store),
        receive_room(&server, &workspace, 1, &mut kind2_store, |room| (room
            == ROOM)
            .then_some(Permission::Write),),
    )?;
    drop((client, server));
    tokio::join!(kind2.close(), phone.close());

    let confirmed = phone_store.load(ROOM)?;
    assert_eq!(
        confirmed.kind2_coverage,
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
