use std::{
    fs,
    io::Write,
    path::Path,
    process::{Child, Command, Output, Stdio},
    sync::Arc,
    time::Duration,
};

use notes_peer::{DevicePairingHost, LocalNotes, inspect_invite};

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

#[tokio::test]
async fn spiti_pair_enrolls_and_syncs_as_an_existing_member() {
    let temp = tempfile::tempdir().unwrap();
    let state = temp.path().join("state");
    let sock = temp.path().join("spiti.sock");
    assert!(success(run(&state, &sock, &["device", "pair", "--help"])).contains("Add a Device"));
    assert!(
        !run(
            &state,
            &sock,
            &["device", "pair", "https://notes.f7z.io/invite#peer.fake"]
        )
        .status
        .success()
    );
    assert!(!state.exists());

    let _daemon = DaemonGuard(command(&state, &sock).arg("daemon").spawn().unwrap());
    for _ in 0..50 {
        if sock.exists() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    assert!(sock.exists());

    let home_path = temp.path().join("home.sqlite");
    let cabin_path = temp.path().join("cabin.sqlite");
    let home = Arc::new(LocalNotes::open(home_path.to_str().unwrap().into()).unwrap());
    let cabin = LocalNotes::open(cabin_path.to_str().unwrap().into()).unwrap();
    home.create_group("Home".into(), "Alice".into(), true)
        .unwrap();
    cabin
        .create_group("Cabin".into(), "Alice".into(), true)
        .unwrap();
    home.save_note("plan.md".into(), "Written on the source device".into())
        .unwrap();
    home.start_sync().await.unwrap();
    let memberships = [(&*home, "home"), (&cabin, "cabin")].map(|(peer, slug)| {
        (
            peer.group_id().unwrap().unwrap(),
            peer.current_person_id().unwrap(),
            slug,
        )
    });

    for is_retry in [false, true] {
        let host = DevicePairingHost::start(
            Some(home.clone()),
            vec![cabin_path.to_str().unwrap().into()],
            "Alice".into(),
            None,
            true,
        )
        .await
        .unwrap();
        let token = host.pairing_token();
        let wait = tokio::spawn(async move { host.wait_for_pairing().await.unwrap() });
        let mut child = command(&state, &sock)
            .env("SPITI_ALLOW_LOOPBACK", "1")
            .args(["device", "pair", "--name", "Test daemon", "-"])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap();
        writeln!(
            child.stdin.take().unwrap(),
            "https://notes.f7z.io/pair#pair.{token}"
        )
        .unwrap();
        let result =
            tokio::task::spawn_blocking(move || success(child.wait_with_output().unwrap()))
                .await
                .unwrap();
        assert_eq!(wait.await.unwrap(), "Test daemon");
        if is_retry {
            assert!(result.contains("Kept 2 existing group"));
        } else {
            assert_eq!(
                result
                    .lines()
                    .filter(|line| line.starts_with("Paired "))
                    .count(),
                2
            );
        }
    }

    let device_id = fs::read_to_string(state.join("device-id")).unwrap();
    for (group_id, person_id, slug) in memberships {
        let path = state
            .join("groups")
            .join(&group_id)
            .join("workspace.sqlite");
        let peer = LocalNotes::open(path.to_str().unwrap().into()).unwrap();
        assert_eq!(peer.current_person_id().unwrap(), person_id);
        assert_eq!(peer.roster().unwrap().unwrap().members.len(), 1);
        let devices = peer.linked_devices().unwrap();
        assert_eq!(devices.len(), 2);
        let device = devices
            .iter()
            .find(|item| item.is_current_endpoint)
            .unwrap();
        assert_eq!(device.device_id.as_deref(), Some(device_id.trim()));
        assert_eq!(device.device_name.as_deref(), Some("Test daemon"));
        let listed = run(&state, &sock, &["ls", "--group", slug, "--json"]);
        let listed_json: serde_json::Value = serde_json::from_str(&success(listed)).unwrap();
        assert_eq!(listed_json["group"], slug);
        assert!(listed_json.get("group_id").is_none());
    }

    // Exercise `spiti device ls` on the paired groups.
    let dev_list: serde_json::Value = serde_json::from_str(&success(run(
        &state,
        &sock,
        &["device", "ls", "--group", "cabin", "--json"],
    )))
    .unwrap();
    let cabin_devices = dev_list["devices"].as_array().unwrap();
    assert_eq!(cabin_devices.len(), 2);
    let other_endpoint = cabin_devices
        .iter()
        .find(|d| d["is_current_endpoint"] == false)
        .unwrap()["endpoint"]
        .as_str()
        .unwrap()
        .to_owned();

    let mut last_error = String::new();
    for _ in 0..100 {
        let note = run(&state, &sock, &["read", "/plan", "--group", "home"]);
        if note.status.success() {
            assert!(success(note).contains("Written on the source device"));
            // Also verify `spiti device rm` removes a remote linked device cleanly.
            let rm_out = run(
                &state,
                &sock,
                &[
                    "device",
                    "rm",
                    &other_endpoint,
                    "--group",
                    "cabin",
                    "--json",
                ],
            );
            assert!(
                rm_out.status.success(),
                "device rm failed: {}",
                String::from_utf8_lossy(&rm_out.stderr)
            );
            return;
        }
        last_error = String::from_utf8_lossy(&note.stderr).into_owned();
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    panic!("the paired daemon did not sync the source note: {last_error}");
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
    let slug_a = success(
        Command::new(env!("CARGO_BIN_EXE_spiti"))
            .args([
                "group",
                "create",
                "Household",
                "--display-name",
                "Pablo",
                "--config",
                cfg_path.to_str().unwrap(),
            ])
            .output()
            .unwrap(),
    );
    assert_eq!(slug_a, "household");
    let slug_b = success(
        Command::new(env!("CARGO_BIN_EXE_spiti"))
            .args([
                "group",
                "create",
                "Questions Together",
                "--display-name",
                "Pablo",
                "--config",
                cfg_path.to_str().unwrap(),
            ])
            .output()
            .unwrap(),
    );
    assert_eq!(slug_b, "questions-together");

    // Verify canonical directories and lowercased slug symlinks.
    let id_a = fs::read_link(state.join("groups").join("household"))
        .unwrap()
        .to_string_lossy()
        .into_owned();
    let id_b = fs::read_link(state.join("groups").join("questions-together"))
        .unwrap()
        .to_string_lossy()
        .into_owned();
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
            .args(["daemon", "--config", cfg_path.to_str().unwrap()])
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
        .args(["daemon", "--config", cfg_path.to_str().unwrap()])
        .output()
        .unwrap();
    assert!(!second.status.success());
    assert!(String::from_utf8_lossy(&second.stderr).contains("already running"));

    // `spiti group list --json` lists both groups without leaking internal UUIDs or endpoint IDs.
    let groups_text = success(run(&state, &sock, &["group", "list"]));
    assert!(!groups_text.contains(&id_a));
    assert!(!groups_text.contains(&id_b));
    assert!(groups_text.contains("household"));
    assert!(groups_text.contains("questions-together"));

    let groups_json: serde_json::Value =
        serde_json::from_str(&success(run(&state, &sock, &["group", "list", "--json"]))).unwrap();
    let groups_arr = groups_json["groups"].as_array().unwrap();
    assert_eq!(groups_arr.len(), 2);
    for g in groups_arr {
        assert!(
            g.get("id").is_none(),
            "group list --json leaked internal id"
        );
        assert!(
            g.get("endpoint_id").is_none(),
            "group list --json leaked endpoint_id"
        );
        let md = g["markdown_dir"].as_str().unwrap();
        assert!(!md.contains(&id_a) && !md.contains(&id_b));
    }

    // Omitting --group with 2 groups returns a clear error with slugs (no UUIDs); passing --group succeeds.
    let ambiguous = run(&state, &sock, &["ls", "--json"]);
    assert!(!ambiguous.status.success());
    let ambiguous_err = String::from_utf8_lossy(&ambiguous.stderr);
    assert!(ambiguous_err.contains("multiple groups"));
    assert!(!ambiguous_err.contains(&id_a) && !ambiguous_err.contains(&id_b));

    let listed: serde_json::Value = serde_json::from_str(&success(run(
        &state,
        &sock,
        &["ls", "--group", "household", "--json"],
    )))
    .unwrap();
    assert_eq!(listed["group"], "household");
    assert!(listed.get("group_id").is_none());

    // SPITI_GROUP env var also selects the group.
    let env_listed: serde_json::Value = serde_json::from_str(&success(
        command(&state, &sock)
            .env("SPITI_GROUP", "questions-together")
            .args(["ls", "--json"])
            .output()
            .unwrap(),
    ))
    .unwrap();
    assert_eq!(env_listed["group"], "questions-together");
    assert!(env_listed.get("group_id").is_none());

    // `spiti device ls --json` returns linked devices for a group without leaking group_id.
    let devices_json: serde_json::Value = serde_json::from_str(&success(run(
        &state,
        &sock,
        &["device", "ls", "--group", "household", "--json"],
    )))
    .unwrap();
    assert_eq!(devices_json["ok"], true);
    let devices_arr = devices_json["devices"].as_array().unwrap();
    for dev in devices_arr {
        assert_eq!(dev["group"], "household");
        assert!(dev.get("group_id").is_none());
    }

    // Leave one group via slug: daemon unloads it, directory and symlink disappear.
    let left_out = success(run(
        &state,
        &sock,
        &["group", "leave", "questions-together"],
    ));
    assert!(left_out.contains("questions-together"));
    assert!(!left_out.contains(&id_b));
    assert!(!state.join("groups").join(&id_b).exists());
    assert!(!state.join("groups").join("questions-together").exists());

    // With 1 group remaining, bare `spiti ls --json` works without --group.
    let single_listed: serde_json::Value =
        serde_json::from_str(&success(run(&state, &sock, &["ls", "--json"]))).unwrap();
    assert_eq!(single_listed["group"], "household");
    assert!(single_listed.get("group_id").is_none());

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
                "group",
                "create",
                "Household",
                "--display-name",
                "Pablo",
                "--config",
                cfg_path.to_str().unwrap(),
            ])
            .output()
            .unwrap(),
    );

    // Seed a folder README note directly in SQLite.
    let db_path = state.join("groups").join(&id).join("workspace.sqlite");
    let peer = LocalNotes::open(db_path.to_string_lossy().into_owned()).unwrap();
    peer.save_note("projects/spiti/README.md".into(), "# Spiti\n".into())
        .unwrap();

    // `hook test` accepts folder path `projects/spiti`, matches `paths: ["projects/*"]`,
    // and emits `"path": "/projects/spiti"` (never README.md).
    let out = success(
        Command::new(env!("CARGO_BIN_EXE_spiti"))
            .args([
                "hook",
                "test",
                "projects-hook",
                "--config",
                cfg_path.to_str().unwrap(),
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

    // Even if an older log entry recorded `projects/spiti/README.md`, `hook log` hides README.md.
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
                "hook",
                "log",
                "--config",
                cfg_path.to_str().unwrap(),
                "--json",
            ])
            .output()
            .unwrap(),
    );
    let log_json: serde_json::Value = serde_json::from_str(&log_out).unwrap();
    assert_eq!(log_json["entries"][0]["path"], "/projects/spiti");
    assert!(!log_out.contains("README.md"), "got: {log_out}");

    // Bare `--force` is rejected with scoped possible values inline.
    let bare_force = Command::new(env!("CARGO_BIN_EXE_spiti"))
        .args([
            "hook",
            "test",
            "projects-hook",
            "--config",
            cfg_path.to_str().unwrap(),
            "--group",
            "household",
            "--path",
            "/projects/spiti",
            "--force",
        ])
        .output()
        .unwrap();
    assert_eq!(bare_force.status.code(), Some(2));
    let bare_err = String::from_utf8_lossy(&bare_force.stderr);
    assert!(bare_err.contains("ignore-hook-filter"), "got: {bare_err}");
    assert!(
        !bare_err.contains("skip-read-check"),
        "hook test should not advertise edit force options: {bare_err}"
    );
}
