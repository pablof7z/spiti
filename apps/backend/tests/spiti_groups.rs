use std::{
    fs,
    path::Path,
    process::{Child, Command, Output},
    time::Duration,
};

use notes_peer::{LocalNotes, inspect_invite};

fn command(state: &Path, sock: &Path) -> Command {
    let mut command = Command::new(env!("CARGO_BIN_EXE_spiti"));
    command
        .env("SPITI_STATE_DIR", state)
        .env("SPITI_PEER_SOCKET", sock);
    command
}

fn run(state: &Path, sock: &Path, args: &[&str]) -> Output {
    command(state, sock).args(args).output().unwrap()
}

fn success(output: Output) -> String {
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8(output.stdout).unwrap().trim().to_owned()
}

struct DaemonGuard(Child);

impl Drop for DaemonGuard {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

#[test]
fn spiti_daemon_manages_multiple_groups_symlinks_config_and_lock() {
    let temp = tempfile::tempdir().unwrap();
    let state = temp.path().join("state");
    let sock = temp.path().join("daemon/spiti.sock");
    let cfg_path = temp.path().join("daemon/config.json");
    fs::create_dir_all(cfg_path.parent().unwrap()).unwrap();
    fs::write(
        &cfg_path,
        serde_json::to_string_pretty(&serde_json::json!({
            "state_dir": state.to_string_lossy(),
            "socket_path": sock.to_string_lossy(),
            "reconcile_interval_secs": 1
        }))
        .unwrap(),
    )
    .unwrap();

    // Help works.
    assert!(success(run(&state, &sock, &["--help"])).contains("spiti"));

    // Create two groups using config.json.
    let id_a = success(
        Command::new(env!("CARGO_BIN_EXE_spiti"))
            .args([
                "--config",
                cfg_path.to_str().unwrap(),
                "group",
                "create",
                "Household",
                "--display-name",
                "Pablo",
            ])
            .output()
            .unwrap(),
    );
    let id_b = success(
        Command::new(env!("CARGO_BIN_EXE_spiti"))
            .args([
                "--config",
                cfg_path.to_str().unwrap(),
                "group",
                "create",
                "Questions Together",
                "--display-name",
                "Pablo",
            ])
            .output()
            .unwrap(),
    );

    // Verify canonical directories and lowercased slug symlinks.
    assert!(
        state
            .join("groups")
            .join(&id_a)
            .join("workspace.sqlite")
            .exists()
    );
    assert!(
        state
            .join("groups")
            .join(&id_b)
            .join("workspace.sqlite")
            .exists()
    );
    assert_eq!(
        fs::read_link(state.join("groups").join("household")).unwrap(),
        Path::new(&id_a)
    );
    assert_eq!(
        fs::read_link(state.join("groups").join("questions-together")).unwrap(),
        Path::new(&id_b)
    );

    // Issue invite by slug and verify group metadata.
    let token = success(run(
        &state,
        &sock,
        &["group", "invite", "household", "--name", "Kind2"],
    ));
    let info = inspect_invite(token).unwrap();
    assert_eq!(info.group_id, id_a);
    assert_eq!(info.group_name, "Household");

    // Start daemon via config.json.
    let _daemon = DaemonGuard(
        Command::new(env!("CARGO_BIN_EXE_spiti"))
            .args(["--config", cfg_path.to_str().unwrap(), "daemon"])
            .spawn()
            .unwrap(),
    );
    for _ in 0..50 {
        if sock.exists() {
            break;
        }
        std::thread::sleep(Duration::from_millis(100));
    }
    assert!(sock.exists(), "daemon did not bind socket");

    // Second daemon must fail to acquire singleton lock instead of stealing socket.
    let second = Command::new(env!("CARGO_BIN_EXE_spiti"))
        .args(["--config", cfg_path.to_str().unwrap(), "daemon"])
        .output()
        .unwrap();
    assert!(!second.status.success());
    assert!(String::from_utf8_lossy(&second.stderr).contains("already running"));

    // `spiti groups --json` lists both groups.
    let groups_json: serde_json::Value =
        serde_json::from_str(&success(run(&state, &sock, &["groups", "--json"]))).unwrap();
    assert_eq!(groups_json["groups"].as_array().map(Vec::len), Some(2));

    // Omitting --group with 2 groups returns a clear error; passing --group succeeds.
    let ambiguous = run(&state, &sock, &["list", "--json"]);
    assert!(!ambiguous.status.success());
    assert!(String::from_utf8_lossy(&ambiguous.stderr).contains("multiple groups"));

    let listed: serde_json::Value = serde_json::from_str(&success(run(
        &state,
        &sock,
        &["--group", "household", "list", "--json"],
    )))
    .unwrap();
    assert_eq!(listed["group_id"], id_a);

    // SPITI_GROUP env var also selects the group.
    let env_listed: serde_json::Value = serde_json::from_str(&success(
        command(&state, &sock)
            .env("SPITI_GROUP", "questions-together")
            .args(["list", "--json"])
            .output()
            .unwrap(),
    ))
    .unwrap();
    assert_eq!(env_listed["group_id"], id_b);

    // Leave one group via slug: daemon unloads it, directory and symlink disappear.
    success(run(&state, &sock, &["leave", "questions-together"]));
    assert!(!state.join("groups").join(&id_b).exists());
    assert!(!state.join("groups").join("questions-together").exists());

    // With 1 group remaining, bare `spiti list --json` works without --group.
    let single_listed: serde_json::Value =
        serde_json::from_str(&success(run(&state, &sock, &["list", "--json"]))).unwrap();
    assert_eq!(single_listed["group_id"], id_a);

    // Confirm workspace DB is valid and readable.
    let peer = LocalNotes::open(
        state
            .join("groups")
            .join(&id_a)
            .join("workspace.sqlite")
            .to_string_lossy()
            .into_owned(),
    )
    .unwrap();
    assert_eq!(peer.group_name().unwrap().as_deref(), Some("Household"));
}
