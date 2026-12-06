use std::{
    fs,
    net::Ipv4Addr,
    path::Path,
    process::{Command, Stdio},
    time::Duration,
};

use anyhow::{Context, Result, ensure};
use iroh::{Endpoint, EndpointAddr, RelayMode, SecretKey, endpoint::presets};
use notes_peer::{
    checkpoint::CheckpointStore,
    membership::WorkspaceIdentity,
    session::{exchange_room, request_membership},
    transport::ALPN,
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::WorkspacePath,
};
use tempfile::tempdir;
use tokio::{
    io::{AsyncBufReadExt, BufReader},
    process::Child,
};
use uuid::Uuid;

const KIND2: &str = env!("CARGO_BIN_EXE_notes-kind2");

async fn start(
    state: &Path,
    files: &Path,
    identity: &WorkspaceIdentity,
    phones: &[&SecretKey],
) -> Result<(Child, EndpointAddr)> {
    let mut service = tokio::process::Command::new(KIND2)
        .arg("serve-local")
        .arg(state)
        .arg(files)
        .arg("0")
        .args(phones.iter().map(|phone| phone.public().to_string()))
        .stdout(Stdio::piped())
        .kill_on_drop(true)
        .spawn()?;
    let mut ready = String::new();
    let output = service.stdout.take().context("missing service output")?;
    BufReader::new(output).read_line(&mut ready).await?;
    Ok((
        service,
        EndpointAddr::new(identity.kind2).with_ip_addr(ready.trim().parse()?),
    ))
}

fn issue(state: &Path, file: &Path) -> Result<Vec<u8>> {
    ensure!(
        Command::new(KIND2)
            .arg("invite")
            .arg(state)
            .arg("Synthetic member")
            .arg(file)
            .status()?
            .success(),
        "invite issuance failed"
    );
    Ok(fs::read(file)?)
}

async fn phone(key: SecretKey) -> Result<Endpoint> {
    Ok(Endpoint::builder(presets::Minimal)
        .clear_ip_transports()
        .bind_addr((Ipv4Addr::LOCALHOST, 0))?
        .relay_mode(RelayMode::Disabled)
        .secret_key(key)
        .bind()
        .await?)
}

#[tokio::test]
async fn service_enrolls_and_hands_off_between_offline_phones() -> Result<()> {
    tokio::time::timeout(Duration::from_secs(30), service_handoff()).await?
}

async fn service_handoff() -> Result<()> {
    let fixture = tempdir()?;
    let state = fixture.path().join("kind2");
    let files = fixture.path().join("markdown");
    fs::create_dir(&files)?;
    ensure!(
        Command::new(KIND2)
            .arg("bootstrap")
            .arg(&state)
            .status()?
            .success(),
        "bootstrap failed"
    );
    let identity: WorkspaceIdentity =
        serde_json::from_slice(&fs::read(state.join("workspace.json"))?)?;
    let first = SecretKey::generate();
    let second = SecretKey::generate();
    let untrusted = phone(SecretKey::generate()).await?;
    let trusted = [&first, &second];
    let (mut service, addr) = start(&state, &files, &identity, &trusted).await?;
    if let Ok(connection) = untrusted.connect(addr.clone(), ALPN).await {
        connection.closed().await;
    }
    untrusted.close().await;

    let first_invite = issue(&state, &fixture.path().join("first.invite"))?;
    let first_phone = phone(first.clone()).await?;
    let first_connection = first_phone.connect(addr, ALPN).await?;
    let mut first_store = CheckpointStore::open(&fixture.path().join("first.sqlite"))?;
    let roster = request_membership(
        &first_connection,
        &identity,
        first_phone.id(),
        &first_invite,
        &mut first_store,
    )
    .await?;
    let note_id = Uuid::new_v4();
    let room = format!("note/{note_id}");
    let catalog = first_store.load(CATALOG_ROOM)?;
    Catalog::load(&catalog.document)?.insert(
        &catalog.document,
        note_id,
        &WorkspacePath::parse("README.md")?,
    )?;
    let note = first_store.load(&room)?;
    note.document
        .get_text("content")
        .insert(0, "One offline phone.")?;
    first_store.save_all(&[(CATALOG_ROOM, &catalog), (&room, &note)])?;
    exchange_room(&first_connection, CATALOG_ROOM, &roster, &mut first_store).await?;
    exchange_room(&first_connection, &room, &roster, &mut first_store).await?;
    assert_eq!(
        fs::read_to_string(files.join("README.md"))?,
        "One offline phone."
    );
    assert_eq!(
        first_store.load(&room)?.kind2_coverage,
        Some(note.document.oplog_vv())
    );
    first_phone.close().await;
    service.kill().await?;

    let (_service, addr) = start(&state, &files, &identity, &trusted).await?;
    let second_phone = phone(second.clone()).await?;
    let second_connection = second_phone.connect(addr, ALPN).await?;
    let mut second_store = CheckpointStore::open(&fixture.path().join("second.sqlite"))?;
    assert!(
        request_membership(
            &second_connection,
            &identity,
            second_phone.id(),
            &first_invite,
            &mut second_store
        )
        .await
        .is_err()
    );
    let second_invite = issue(&state, &fixture.path().join("second.invite"))?;
    let roster = request_membership(
        &second_connection,
        &identity,
        second_phone.id(),
        &second_invite,
        &mut second_store,
    )
    .await?;
    let refreshed = request_membership(
        &second_connection,
        &identity,
        second_phone.id(),
        &[],
        &mut second_store,
    )
    .await?;
    assert_eq!(refreshed.sequence(), roster.sequence());
    exchange_room(&second_connection, CATALOG_ROOM, &roster, &mut second_store).await?;
    exchange_room(&second_connection, &room, &roster, &mut second_store).await?;
    assert_eq!(
        second_store
            .load(&room)?
            .document
            .get_text("content")
            .to_string(),
        "One offline phone."
    );
    ensure!(
        Command::new(KIND2)
            .arg("revoke")
            .arg(&state)
            .arg(second.public().to_string())
            .status()?
            .success(),
        "revocation failed"
    );
    assert!(
        exchange_room(&second_connection, &room, &roster, &mut second_store)
            .await
            .is_err()
    );
    second_phone.close().await;
    Ok(())
}
