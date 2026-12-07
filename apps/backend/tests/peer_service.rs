use std::{path::Path, process::Stdio, time::Duration};

use anyhow::{Context, Result, ensure};
use notes_peer::LocalNotes;
use tokio::{
    io::AsyncWriteExt,
    process::Command,
    time::{sleep, timeout},
};

const KIND2: &str = env!("CARGO_BIN_EXE_notes-kind2");

#[tokio::test]
#[ignore = "requires Iroh public discovery and relays"]
async fn folder_peer_serves_notes_and_admits_group_members_across_restart() -> Result<()> {
    timeout(Duration::from_secs(100), exercise_folder_peer()).await?
}

async fn exercise_folder_peer() -> Result<()> {
    let fixture = tempfile::tempdir()?;
    let state = fixture.path().join("folder-peer");
    let markdown = fixture.path().join("markdown");
    std::fs::create_dir(&markdown)?;
    let creator = LocalNotes::open(
        fixture
            .path()
            .join("creator.sqlite")
            .to_string_lossy()
            .into_owned(),
    )?;
    creator.create_group("Household".into(), "Alex".into(), false)?;
    creator.synchronize().await?;
    creator.save_note(
        "README.md".into(),
        "Available while the creator is offline.".into(),
    )?;

    join_folder(&state, &creator.issue_folder_invite()?).await?;
    let mut folder = serve(&state, &markdown)?;
    wait_for_file(
        &markdown.join("README.md"),
        "Available while the creator is offline.",
    )
    .await?;

    let invitation = creator.issue_invite("Casey".into())?;
    wait_for_file(&markdown.join(".household.json"), "Casey").await?;
    creator.pause().await;
    folder.kill().await?;

    let mut folder = serve(&state, &markdown)?;
    let phone = LocalNotes::open(
        fixture
            .path()
            .join("phone.sqlite")
            .to_string_lossy()
            .into_owned(),
    )?;
    loop {
        if phone.enroll(invitation.clone(), false).await.is_ok() {
            break;
        }
        sleep(Duration::from_millis(500)).await;
    }
    phone.synchronize().await?;
    ensure!(
        phone.notes()?[0].markdown == "Available while the creator is offline.",
        "the restarted folder peer should supply the existing notes"
    );
    phone.save_note("README.md".into(), "Written by the new member.".into())?;
    phone.synchronize().await?;
    wait_for_file(&markdown.join("README.md"), "Written by the new member.").await?;
    phone.apply_workspace_changes(Vec::new(), vec!["README.md".into()])?;
    phone.synchronize().await?;
    while markdown.join("README.md").try_exists()? {
        sleep(Duration::from_millis(100)).await;
    }
    creator.synchronize().await?;
    ensure!(
        creator.notes()?.is_empty(),
        "the deleted note should disappear on another peer"
    );
    folder.kill().await?;
    Ok(())
}

async fn join_folder(state: &Path, invite: &str) -> Result<()> {
    loop {
        let mut child = Command::new(KIND2)
            .arg("join")
            .arg(state)
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .kill_on_drop(true)
            .spawn()?;
        let mut input = child.stdin.take().context("missing invite input")?;
        input.write_all(invite.as_bytes()).await?;
        drop(input);
        if child.wait().await?.success() {
            return Ok(());
        }
        sleep(Duration::from_millis(500)).await;
    }
}

fn serve(state: &Path, markdown: &Path) -> Result<tokio::process::Child> {
    Ok(Command::new(KIND2)
        .arg("serve")
        .arg(state)
        .arg(markdown)
        .kill_on_drop(true)
        .spawn()?)
}

async fn wait_for_file(path: &Path, expected: &str) -> Result<()> {
    timeout(Duration::from_secs(30), async {
        while !std::fs::read_to_string(path).is_ok_and(|contents| contents.contains(expected)) {
            sleep(Duration::from_millis(250)).await;
        }
    })
    .await
    .with_context(|| format!("waiting for the peer to project {}", path.display()))
}
