use std::{
    fs,
    net::{Ipv4Addr, SocketAddr},
    path::Path,
    process::{Command, Stdio},
    time::Duration,
};

use anyhow::{Context, Result, ensure};
use iroh::{Endpoint, EndpointAddr, RelayMode, endpoint::presets};
use notes_peer::{LocalNotes, WorkspaceError, membership::WorkspaceIdentity, transport::ALPN};
use tempfile::tempdir;
use tokio::{
    io::{AsyncBufReadExt, BufReader},
    process::Child,
};

const KIND2: &str = env!("CARGO_BIN_EXE_notes-kind2");

async fn start(
    state: &Path,
    files: &Path,
    port: u16,
    phones: &[&LocalNotes],
) -> Result<(Child, SocketAddr)> {
    let mut service = tokio::process::Command::new(KIND2)
        .arg("serve-local")
        .arg(state)
        .arg(files)
        .arg(port.to_string())
        .args(phones.iter().map(|phone| phone.endpoint_id()))
        .stdout(Stdio::piped())
        .kill_on_drop(true)
        .spawn()?;
    let mut ready = String::new();
    let output = service.stdout.take().context("missing service output")?;
    BufReader::new(output).read_line(&mut ready).await?;
    Ok((service, ready.trim().parse()?))
}

fn issue(state: &Path, file: &Path, port: u16) -> Result<String> {
    ensure!(
        Command::new(KIND2)
            .arg("invite")
            .arg(state)
            .arg("Synthetic member")
            .arg(file)
            .arg(port.to_string())
            .status()?
            .success(),
        "invite issuance failed"
    );
    Ok(fs::read_to_string(file)?)
}

#[tokio::test]
async fn app_engine_enrolls_and_syncs_through_a_restarted_kind2() -> Result<()> {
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

    let first_db = fixture
        .path()
        .join("first.sqlite")
        .to_string_lossy()
        .to_string();
    let second_db = fixture
        .path()
        .join("second.sqlite")
        .to_string_lossy()
        .to_string();
    let first = LocalNotes::open(first_db.clone())?;
    let second = LocalNotes::open(second_db.clone())?;
    let (mut service, address) = start(&state, &files, 0, &[&first, &second]).await?;

    let identity: WorkspaceIdentity =
        serde_json::from_slice(&fs::read(state.join("workspace.json"))?)?;
    let untrusted = Endpoint::builder(presets::Minimal)
        .clear_ip_transports()
        .bind_addr((Ipv4Addr::LOCALHOST, 0))?
        .relay_mode(RelayMode::Disabled)
        .bind()
        .await?;
    if let Ok(connection) = untrusted
        .connect(
            EndpointAddr::new(identity.kind2).with_ip_addr(address),
            ALPN,
        )
        .await
    {
        connection.closed().await;
    }
    untrusted.close().await;

    let first_invite = issue(&state, &fixture.path().join("first.invite"), address.port())?;
    assert!(matches!(
        first.enroll(first_invite.clone(), false, true).await,
        Err(WorkspaceError::InvalidInvite)
    ));
    assert!(matches!(
        first.enroll(first_invite.clone(), true, false).await,
        Err(WorkspaceError::InvalidInvite)
    ));
    first.enroll(first_invite.clone(), true, true).await?;
    let second_invite = first.issue_invite("Second fixture member".into())?;

    first.save_note("README.md".into(), "One offline phone.\n".into())?;
    first.save_note("Empty.md".into(), String::new())?;
    assert!(first.notes()?.iter().all(|note| note.pending));
    first.synchronize().await?;
    assert!(first.notes()?.iter().all(|note| !note.pending));
    assert_eq!(
        fs::read_to_string(files.join("README.md"))?,
        "One offline phone.\n"
    );
    assert_eq!(fs::read_to_string(files.join("Empty.md"))?, "");
    drop(first);
    service.kill().await?;

    let (_service, _) = start(
        &state,
        &files,
        address.port(),
        &[&LocalNotes::open(first_db.clone())?, &second],
    )
    .await?;
    assert!(matches!(
        second.enroll(first_invite, true, true).await,
        Err(WorkspaceError::ApprovalRequired)
    ));
    second.enroll(second_invite, true, true).await?;
    second.synchronize().await?;
    assert_eq!(second.notes()?.len(), 2);
    assert_eq!(
        second
            .notes()?
            .iter()
            .find(|note| note.path == "README.md")
            .unwrap()
            .markdown,
        "One offline phone.\n"
    );
    assert_eq!(second.roster()?.unwrap().members.len(), 2);
    fs::create_dir(files.join("Outside"))?;
    fs::write(files.join("Outside").join("New.md"), "Created on Kind2.")?;
    let person = uuid::Uuid::new_v4();
    fs::write(
        files.join(".household.json"),
        serde_json::to_string(&serde_json::json!({
            "people": [{ "id": person, "name": "Read from Kind2", "detail": "Synthetic" }]
        }))?,
    )?;
    second.synchronize().await?;
    assert!(
        second
            .notes()?
            .iter()
            .any(|note| note.path == "Outside/New.md")
    );
    assert!(
        !second
            .notes()?
            .iter()
            .any(|note| note.path == ".household.json")
    );
    assert!(
        second
            .roster()?
            .unwrap()
            .members
            .iter()
            .any(|member| member.id == person.to_string())
    );
    fs::write(files.join(".household.json"), r#"{"people": "invalid"}"#)?;
    drop(second);

    let second = LocalNotes::open(second_db)?;
    assert_eq!(second.roster()?.unwrap().members.len(), 3);
    second.save_note(
        "README.md".into(),
        "One offline phone.\nSecond phone replied.\n".into(),
    )?;
    second.synchronize().await?;
    let first = LocalNotes::open(first_db)?;
    first.save_note("README.md".into(), "First phone edited offline.\n".into())?;
    first.synchronize().await?;
    let merged = first
        .notes()?
        .into_iter()
        .find(|note| note.path == "README.md")
        .unwrap();
    assert!(merged.markdown.contains("First phone edited offline."));
    assert!(merged.markdown.contains("Second phone replied."));
    assert!(!merged.pending);

    ensure!(
        Command::new(KIND2)
            .arg("revoke")
            .arg(&state)
            .arg(second.endpoint_id())
            .status()?
            .success(),
        "revocation failed"
    );
    assert!(matches!(
        second.synchronize().await,
        Err(WorkspaceError::ApprovalRequired)
    ));
    assert!(
        second
            .notes()?
            .iter()
            .any(|note| note.markdown.contains("Second phone replied."))
    );
    Ok(())
}
