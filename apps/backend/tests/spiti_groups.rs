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

#[test]
fn spiti_hooks_test_and_log_resolve_folder_paths_and_hide_readme() {
    let temp = tempfile::tempdir().unwrap();
    let state = temp.path().join("state");
    let sock = temp.path().join("daemon/spiti.sock");
    let cfg_path = temp.path().join("daemon/config.json");
    let hooks_path = temp.path().join("daemon/hooks.json");
    let log_path = temp.path().join("daemon/hooks.log.jsonl");
    fs::create_dir_all(cfg_path.parent().unwrap()).unwrap();
    fs::write(
        &cfg_path,
        serde_json::to_string_pretty(&serde_json::json!({
            "state_dir": state.to_string_lossy(),
            "socket_path": sock.to_string_lossy(),
            "hooks_path": hooks_path.to_string_lossy(),
            "hooks_log_path": log_path.to_string_lossy()
        }))
        .unwrap(),
    )
    .unwrap();
    fs::write(
        &hooks_path,
        serde_json::to_string_pretty(&serde_json::json!([
            {
                "id": "projects-hook",
                "enabled": true,
                "group": "household",
                "events": ["note.updated"],
                "paths": ["projects/*"],
                "ignore_local": false,
                "command": ["/usr/bin/true"]
            }
        ]))
        .unwrap(),
    )
    .unwrap();

    let id = success(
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

    // Seed a folder README note directly in SQLite.
    let db_path = state.join("groups").join(&id).join("workspace.sqlite");
    let peer = LocalNotes::open(db_path.to_string_lossy().into_owned()).unwrap();
    peer.save_note("projects/spiti/README.md".into(), "# Spiti\n".into())
        .unwrap();

    // `hooks test` accepts folder path `projects/spiti`, matches `paths: ["projects/*"]`,
    // and emits `"path": "projects/spiti"` (never README.md).
    let out = success(
        Command::new(env!("CARGO_BIN_EXE_spiti"))
            .args([
                "--config",
                cfg_path.to_str().unwrap(),
                "hooks",
                "test",
                "projects-hook",
                "--group",
                "household",
                "--path",
                "projects/spiti",
                "--json",
            ])
            .output()
            .unwrap(),
    );
    let parsed: serde_json::Value = serde_json::from_str(&out).unwrap();
    assert_eq!(parsed["matched"], true, "got: {out}");
    assert_eq!(parsed["payload"]["path"], "/projects/spiti");
    assert_eq!(parsed["execution"]["path"], "/projects/spiti");

    // Even if an older log entry recorded `projects/spiti/README.md`, `hooks log` hides README.md.
    fs::write(
        &log_path,
        format!(
            "{}\n",
            serde_json::json!({
                "timestamp_ms": 1,
                "hook_id": "projects-hook",
                "event": "note.updated",
                "group": "household",
                "path": "projects/spiti/README.md",
                "status": "ok",
                "exit_code": 0,
                "duration_ms": 1
            })
        ),
    )
    .unwrap();
    let log_out = success(
        Command::new(env!("CARGO_BIN_EXE_spiti"))
            .args([
                "--config",
                cfg_path.to_str().unwrap(),
                "hooks",
                "log",
                "--json",
            ])
            .output()
            .unwrap(),
    );
    let log_json: serde_json::Value = serde_json::from_str(&log_out).unwrap();
    assert_eq!(log_json["entries"][0]["path"], "/projects/spiti");
    assert!(!log_out.contains("README.md"), "got: {log_out}");

    // `--force-help` works globally and on subcommands, and bare `--force` is rejected.
    let force_help = success(
        Command::new(env!("CARGO_BIN_EXE_spiti"))
            .args(["--force-help"])
            .output()
            .unwrap(),
    );
    assert!(
        force_help.contains("accept-md-extension"),
        "got: {force_help}"
    );
    assert!(force_help.contains("skip-read-check"), "got: {force_help}");
    assert!(
        force_help.contains("ignore-hook-filter"),
        "got: {force_help}"
    );

    let bare_force = Command::new(env!("CARGO_BIN_EXE_spiti"))
        .args([
            "--config",
            cfg_path.to_str().unwrap(),
            "hooks",
            "test",
            "projects-hook",
            "--group",
            "household",
            "--path",
            "/projects/spiti",
            "--force",
        ])
        .output()
        .unwrap();
    assert!(!bare_force.status.success());
    let bare_err = String::from_utf8_lossy(&bare_force.stderr);
    assert!(bare_err.contains("--force-help"), "got: {bare_err}");
}
