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

#[tokio::test]
async fn desktop_folder_peer_round_trips_markdown_edits_with_kind2_and_phone() -> Result<()> {
    tokio::time::timeout(Duration::from_secs(30), folder_peer_round_trip()).await?
}

async fn folder_peer_round_trip() -> Result<()> {
    let fixture = tempdir()?;
    let kind2_state = fixture.path().join("kind2-state");
    let kind2_files = fixture.path().join("kind2-md");
    let mac_state = fixture.path().join("mac-state");
    let mac_files = fixture.path().join("mac-md");
    fs::create_dir_all(&kind2_files)?;
    fs::create_dir_all(&mac_files)?;

    ensure!(
        Command::new(KIND2)
            .arg("bootstrap")
            .arg(&kind2_state)
            .status()?
            .success(),
        "bootstrap failed"
    );

    let mac_id_output = Command::new(KIND2)
        .arg("peer-id")
        .arg(&mac_state)
        .output()?;
    ensure!(mac_id_output.status.success(), "peer-id failed");
    let mac_id = String::from_utf8(mac_id_output.stdout)?.trim().to_owned();

    let phone_db = fixture
        .path()
        .join("phone.sqlite")
        .to_string_lossy()
        .to_string();
    let phone = LocalNotes::open(phone_db)?;

    let mut service = tokio::process::Command::new(KIND2)
        .arg("serve-local")
        .arg(&kind2_state)
        .arg(&kind2_files)
        .arg("0")
        .arg(phone.endpoint_id())
        .arg(&mac_id)
        .stdout(Stdio::piped())
        .kill_on_drop(true)
        .spawn()?;
    let mut ready = String::new();
    let output = service.stdout.take().context("missing service output")?;
    BufReader::new(output).read_line(&mut ready).await?;
    let address: SocketAddr = ready.trim().parse()?;

    let phone_invite = issue(&kind2_state, &fixture.path().join("phone.invite"), address.port())?;
    let mac_invite_path = fixture.path().join("mac.invite");
    let _ = issue(&kind2_state, &mac_invite_path, address.port())?;

    phone.enroll(phone_invite, true, true).await?;
    let join_status = tokio::process::Command::new(KIND2)
        .arg("join")
        .arg(&mac_state)
        .arg(&mac_invite_path)
        .status()
        .await?;
    ensure!(join_status.success(), "folder peer join failed");

    // 1. Edit in Obsidian on Mac -> sync -> appears on Kind2 AND on iPhone
    fs::write(mac_files.join("README.md"), "# Home\n- [ ] Shampoo\n")?;
    let sync1 = tokio::process::Command::new(KIND2)
        .arg("sync-once")
        .arg(&mac_state)
        .arg(&mac_files)
        .status()
        .await?;
    ensure!(sync1.success(), "folder peer sync1 failed");
    assert_eq!(
        fs::read_to_string(kind2_files.join("README.md"))?,
        "# Home\n- [ ] Shampoo\n"
    );

    phone.synchronize().await?;
    let phone_readme = phone
        .notes()?
        .into_iter()
        .find(|note| note.path == "README.md")
        .context("README missing on phone")?;
    assert_eq!(phone_readme.markdown, "# Home\n- [ ] Shampoo\n");

    // 2. Check off Shampoo on iPhone -> sync -> appears in Mac ~/Sync/household folder!
    phone.save_note("README.md".into(), "# Home\n- [x] Shampoo\n- [ ] Milk\n".into())?;
    phone.synchronize().await?;
    let sync2 = tokio::process::Command::new(KIND2)
        .arg("sync-once")
        .arg(&mac_state)
        .arg(&mac_files)
        .status()
        .await?;
    ensure!(sync2.success(), "folder peer sync2 failed");
    assert_eq!(
        fs::read_to_string(mac_files.join("README.md"))?,
        "# Home\n- [x] Shampoo\n- [ ] Milk\n"
    );
    Ok(())
}
