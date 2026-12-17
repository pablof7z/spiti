use std::{path::Path, time::Duration};

use anyhow::{Context, Result, ensure};
use notes_peer::LocalNotes;
use tokio::{
    process::Command,
    time::{sleep, timeout},
};

const SPITI: &str = env!("CARGO_BIN_EXE_spiti");

#[tokio::test]
#[ignore = "requires Iroh public discovery and relays"]
async fn daemon_serves_notes_and_auto_hides_on_join() -> Result<()> {
    timeout(Duration::from_secs(100), exercise_daemon()).await?
}

async fn exercise_daemon() -> Result<()> {
    let fixture = tempfile::tempdir()?;
    let state = fixture.path().join("spiti-state");
    let sock = fixture.path().join("spiti.sock");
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

    let group_id = creator.group_id()?.context("missing group id")?;
    let invite = creator.issue_invite("Kind2".into())?;

    let mut daemon = Command::new(SPITI)
        .args([
            "daemon",
            "--state-dir",
            state.to_str().unwrap(),
            "--socket",
            sock.to_str().unwrap(),
        ])
        .kill_on_drop(true)
        .spawn()?;

    wait_for_path(&sock).await?;

    let status = Command::new(SPITI)
        .args([
            "group",
            "join",
            &invite,
            "--state-dir",
            state.to_str().unwrap(),
            "--socket",
            sock.to_str().unwrap(),
        ])
        .status()
        .await?;
    ensure!(status.success(), "spiti group join failed");

    let markdown = state.join("groups").join("household").join("markdown");
    wait_for_file(
        &markdown.join("README.md"),
        "Available while the creator is offline.",
    )
    .await?;

    // Verify Kind2 auto-marked itself hidden in the CRDT.
    let joined_db = state
        .join("groups")
        .join(&group_id)
        .join("workspace.sqlite");
    let joined_peer = LocalNotes::open(joined_db.to_string_lossy().into_owned())?;
    let roster = joined_peer.roster()?.context("missing roster")?;
    let kind2 = roster
        .members
        .iter()
        .find(|m| m.name == "Kind2")
        .context("missing Kind2 member")?;
    assert!(
        kind2.hidden,
        "daemon should auto-mark itself hidden on join"
    );

    creator.pause().await;
    daemon.kill().await?;
    Ok(())
}

async fn wait_for_path(path: &Path) -> Result<()> {
    loop {
        if path.exists() {
            return Ok(());
        }
        sleep(Duration::from_millis(100)).await;
    }
}

async fn wait_for_file(path: &Path, expected: &str) -> Result<()> {
    loop {
        if let Ok(contents) = std::fs::read_to_string(path)
            && contents.contains(expected)
        {
            return Ok(());
        }
        sleep(Duration::from_millis(200)).await;
    }
}
