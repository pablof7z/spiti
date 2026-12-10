use std::{
    io::{BufRead, BufReader},
    path::Path,
    process::{Child, Command, Output, Stdio},
    time::Duration,
};

use notes_peer::{LocalNotes, WorkspaceError, inspect_invite};

fn command(state: &Path) -> Command {
    let mut command = Command::new(env!("CARGO_BIN_EXE_spiti"));
    command.env("SPITI_STATE_DIR", state);
    command
}

fn run(state: &Path, args: &[&str]) -> Output {
    command(state).args(args).output().unwrap()
}

fn success(output: Output) -> String {
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8(output.stdout).unwrap().trim().to_owned()
}

const CREATE: &[&str] = &["group", "create", "Test Group", "--display-name", "Host"];
const INVITE: &[&str] = &["group", "invite", "Test Group", "--name", "Guest"];

fn token(link: &str) -> &str {
    assert!(link.starts_with("https://notes.f7z.io/invite#peer."));
    link.split_once("#peer.").unwrap().1
}

#[test]
fn commands_create_and_retry_without_duplicate_memberships() {
    let temp = tempfile::tempdir().unwrap();
    let state = temp.path();
    for args in [
        &["--help"][..],
        &["group", "-h"],
        &["group", "invite", "--help"],
    ] {
        assert!(success(run(state, args)).contains("Usage:"));
    }
    for args in [INVITE, &["group", "create", " ", "--display-name", "Host"]] {
        let output = run(state, args);
        assert!(!output.status.success());
        assert!(output.stdout.is_empty());
        assert!(!output.stderr.is_empty());
    }
    assert!(state.read_dir().unwrap().next().is_none());

    let id = success(run(state, CREATE));
    assert_eq!(success(run(state, CREATE)), id);
    let link = success(run(state, INVITE));
    assert_eq!(success(run(state, INVITE)), link);
    let info = inspect_invite(token(&link).to_owned()).unwrap();
    assert_eq!(info.group_id, id);
    assert_eq!(info.group_name, "Test Group");

    let group = state.read_dir().unwrap().next().unwrap().unwrap().path();
    let peer =
        LocalNotes::open(group.join("workspace.sqlite").to_str().unwrap().to_owned()).unwrap();
    let roster = peer.roster().unwrap().unwrap();
    assert_eq!(roster.members.len(), 2);

    let mut people = peer.people_file().unwrap().unwrap();
    let host = peer.endpoint_id();
    people
        .peers
        .retain(|entry| entry.endpoint.to_string() == host);
    peer.replace_people_file(people).unwrap();
    let revoked = run(state, INVITE);
    assert!(!revoked.status.success());
    assert!(revoked.stdout.is_empty());
    assert!(String::from_utf8_lossy(&revoked.stderr).contains("revoked"));
}

struct Host(Child);

impl Drop for Host {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

#[tokio::test]
#[ignore = "requires public Iroh relay and discovery"]
async fn public_peer_redeems_cli_invitation() -> anyhow::Result<()> {
    let temp = tempfile::tempdir()?;
    let state = temp.path().join("cli");
    let id = success(run(&state, CREATE));
    let link = success(run(&state, INVITE));
    let mut host = Host(
        command(&state)
            .args(["group", "serve", "Test Group"])
            .stderr(Stdio::piped())
            .spawn()?,
    );
    let mut stderr = BufReader::new(host.0.stderr.take().unwrap());
    let mut ready = String::new();
    stderr.read_line(&mut ready)?;
    anyhow::ensure!(ready.contains("Relay connected"), "host startup: {ready}");
    let busy = run(&state, INVITE);
    assert!(!busy.status.success());
    assert!(busy.stdout.is_empty());
    assert!(String::from_utf8_lossy(&busy.stderr).contains("in use"));

    let guest = LocalNotes::open(
        temp.path()
            .join("guest.sqlite")
            .to_str()
            .unwrap()
            .to_owned(),
    )?;
    tokio::time::timeout(Duration::from_secs(90), async {
        loop {
            match guest.enroll(token(&link).to_owned(), false).await {
                Err(WorkspaceError::Unavailable | WorkspaceError::ApprovalRequired) => {
                    tokio::time::sleep(Duration::from_secs(2)).await;
                }
                result => break result,
            }
        }
    })
    .await??;

    assert_eq!(guest.group_id()?.as_deref(), Some(id.as_str()));
    let roster = guest.roster()?.unwrap();
    assert_eq!(roster.members.len(), 2);
    assert!(roster.members.iter().any(|member| {
        Some(&member.id) == roster.current_member_id.as_ref() && member.name == "Guest"
    }));
    Ok(())
}
