use std::{
    path::PathBuf,
    process::{Child, Command, Output, Stdio},
    thread,
    time::{Duration, Instant},
};

use serde_json::Value;
use tempfile::TempDir;

const SPITI: &str = env!("CARGO_BIN_EXE_spiti");

const ALL_SESSION_ENV_VARS: &[&str] = &[
    "SPITI_SESSION_ID",
    "SPITI_SESSION_TITLE",
    "ANTIGRAVITY_CONVERSATION_ID",
    "ANTIGRAVITY_ROOT_CONVERSATION_ID",
    "CODEX_THREAD_ID",
    "CLAUDE_CODE_SESSION_ID",
    "CLAUDE_SESSION_ID",
    "PI_SESSION_ID",
    "GROK_SESSION_ID",
    "OPENCODE_SESSION_ID",
    "GOOSE_SESSION_ID",
    "HERMES_SESSION_ID",
    "KIMI_SESSION_ID",
    "MOSAICO_OBSERVED_HARNESS",
    "MOSAICO_PTY_SESSION",
    "MOSAICO_ENDPOINT_ID",
    "MOSAICO_PUBKEY",
    "MOSAICO_HANDLE",
    "SPITI_ACTOR_HANDLE",
    "AGENT_NSEC",
    "TMUX",
    "TMUX_PANE",
    "ZELLIJ_PANE_ID",
    "ZELLIJ_SESSION_NAME",
    "STY",
    "WINDOW",
    "WEZTERM_PANE",
    "KITTY_WINDOW_ID",
    "ITERM_SESSION_ID",
    "TERM_SESSION_ID",
    "WT_SESSION",
    "SPITI_GROUP",
    "SPITI_PEER_SOCKET",
    "SPITI_STATE_DIR",
    "SPITI_DAEMON_CONFIG",
];

struct TestDaemon {
    _tmp: TempDir,
    state_dir: PathBuf,
    socket: PathBuf,
    child: Option<Child>,
}

impl TestDaemon {
    fn start() -> Self {
        let tmp = TempDir::new().expect("tempdir");
        let state_dir = tmp.path().join("state");
        let socket = tmp.path().join("spiti.sock");
        let out = clean_cmd()
            .args([
                "group",
                "create",
                "Household",
                "--display-name",
                "Tester",
                "--state-dir",
                state_dir.to_str().unwrap(),
            ])
            .output()
            .expect("group create");
        assert!(
            out.status.success(),
            "group create failed: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        let child = clean_cmd()
            .args([
                "daemon",
                "--state-dir",
                state_dir.to_str().unwrap(),
                "--socket",
                socket.to_str().unwrap(),
            ])
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .spawn()
            .expect("spawn daemon");

        let mut daemon = Self {
            _tmp: tmp,
            state_dir,
            socket,
            child: Some(child),
        };
        daemon.wait_ready();
        daemon
    }

    fn wait_ready(&mut self) {
        let deadline = Instant::now() + Duration::from_secs(15);
        while Instant::now() < deadline {
            if self.socket.exists() {
                let out = self.run(&["ls"], &[]);
                if out.status.success() {
                    return;
                }
            }
            thread::sleep(Duration::from_millis(50));
        }
        panic!(
            "spiti daemon did not become ready at {}",
            self.socket.display()
        );
    }

    fn run(&self, args: &[&str], envs: &[(&str, &str)]) -> Output {
        let mut cmd = clean_cmd();
        cmd.args(args)
            .args(["--socket", self.socket.to_str().unwrap()]);
        for (k, v) in envs {
            cmd.env(k, v);
        }
        cmd.output().expect("run spiti")
    }

    fn spawn_watch(&self, args: &[&str]) -> Child {
        clean_cmd()
            .arg("watch")
            .args(args)
            .args(["--socket", self.socket.to_str().unwrap()])
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .expect("spawn spiti watch")
    }

    fn write_note_human(&self, path: &str, content: &str) {
        let file = self.state_dir.join("tmp-note.md");
        std::fs::write(&file, content).expect("write tmp note");
        let out = self.run(
            &["edit", path, "--content-file", file.to_str().unwrap()],
            &[],
        );
        assert!(
            out.status.success(),
            "human edit {path} failed: {}",
            String::from_utf8_lossy(&out.stderr)
        );
    }

    fn edit_add(&self, path: &str, item: &str, agent_session_id: Option<&str>) {
        let envs: Vec<(&str, &str)> = match agent_session_id {
            Some(id) => vec![("SPITI_SESSION_ID", id)],
            None => Vec::new(),
        };
        let out = self.run(&["edit", path, "--content", item], &envs);
        assert!(
            out.status.success(),
            "edit {path} failed: {}",
            String::from_utf8_lossy(&out.stderr)
        );
    }
}

impl Drop for TestDaemon {
    fn drop(&mut self) {
        if let Some(mut child) = self.child.take() {
            let _ = child.kill();
            let _ = child.wait();
        }
    }
}

fn clean_cmd() -> Command {
    let mut cmd = Command::new(SPITI);
    for key in ALL_SESSION_ENV_VARS {
        cmd.env_remove(key);
    }
    cmd
}

fn wait_for_watch_output(mut child: Child, max_wait: Duration) -> Output {
    let deadline = Instant::now() + max_wait;
    loop {
        if child.try_wait().expect("try_wait").is_some() {
            return child.wait_with_output().expect("wait_with_output");
        }
        if Instant::now() >= deadline {
            let _ = child.kill();
            let out = child.wait_with_output().expect("wait_with_output");
            panic!(
                "spiti watch did not finish within {max_wait:?}\nstdout: {}\nstderr: {}",
                String::from_utf8_lossy(&out.stdout),
                String::from_utf8_lossy(&out.stderr)
            );
        }
        thread::sleep(Duration::from_millis(25));
    }
}

#[test]
fn watch_wakes_immediately_on_exact_path_change_json_and_text() {
    let daemon = TestDaemon::start();
    daemon.write_note_human("/projects/plan", "# Plan\n\n- [ ] Initial\n");

    // JSON mode
    let watcher = daemon.spawn_watch(&["/projects/plan", "--json", "--timeout", "10"]);
    thread::sleep(Duration::from_millis(200));
    daemon.edit_add("/projects/plan", "Human step", None);

    let out = wait_for_watch_output(watcher, Duration::from_secs(5));
    assert_eq!(
        out.status.code(),
        Some(0),
        "stderr: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    let json: Value = serde_json::from_slice(&out.stdout).expect("valid watch json");
    assert_eq!(json["ok"], true);
    assert_eq!(json["status"], "changed");
    assert_eq!(json["event"], "updated");
    assert_eq!(json["watch_path"], "/projects/plan");
    assert_eq!(json["path"], "/projects/plan");
    assert!(json["content_sha256"].as_str().is_some());
    assert!(json.get("agent_session_id").is_none());

    // Text mode
    let watcher = daemon.spawn_watch(&["/projects/plan", "--timeout", "10"]);
    thread::sleep(Duration::from_millis(200));
    daemon.edit_add("/projects/plan", "Second step", None);

    let out = wait_for_watch_output(watcher, Duration::from_secs(5));
    assert_eq!(out.status.code(), Some(0));
    assert_eq!(
        String::from_utf8_lossy(&out.stdout).trim(),
        "updated /projects/plan"
    );
}

#[test]
fn watch_wakes_on_descendant_and_grandchild_changes() {
    let daemon = TestDaemon::start();
    daemon.write_note_human("/projects/plan", "# Plan\n");

    let watcher = daemon.spawn_watch(&["/projects/plan", "--json", "--timeout", "10"]);
    thread::sleep(Duration::from_millis(200));
    daemon.write_note_human("/projects/plan/tasks/grandchild", "# Grandchild\n");

    let out = wait_for_watch_output(watcher, Duration::from_secs(5));
    assert_eq!(out.status.code(), Some(0));
    let json: Value = serde_json::from_slice(&out.stdout).expect("valid watch json");
    assert_eq!(json["status"], "changed");
    assert_eq!(json["event"], "created");
    assert_eq!(json["watch_path"], "/projects/plan");
    assert_eq!(json["path"], "/projects/plan/tasks/grandchild");
}

#[test]
fn watch_ignores_unrelated_and_similarly_prefixed_siblings() {
    let daemon = TestDaemon::start();
    daemon.write_note_human("/projects/plan", "# Plan\n");
    daemon.write_note_human("/projects/plan-other", "# Other Plan\n");
    daemon.write_note_human("/other/note", "# Other\n");

    let mut watcher = daemon.spawn_watch(&["/projects/plan", "--json", "--timeout", "10"]);
    thread::sleep(Duration::from_millis(200));

    // Edits outside `/projects/plan` (including similarly prefixed `/projects/plan-other`) must NOT wake.
    daemon.edit_add("/projects/plan-other", "Sibling edit", None);
    daemon.edit_add("/other/note", "Unrelated edit", None);
    thread::sleep(Duration::from_millis(300));
    assert!(
        watcher.try_wait().expect("try_wait").is_none(),
        "watcher woke prematurely on sibling/unrelated edit"
    );

    // Edit inside watched subtree wakes immediately.
    daemon.write_note_human("/projects/plan/child", "# Child\n");
    let out = wait_for_watch_output(watcher, Duration::from_secs(5));
    assert_eq!(out.status.code(), Some(0));
    let json: Value = serde_json::from_slice(&out.stdout).expect("valid watch json");
    assert_eq!(json["path"], "/projects/plan/child");
    assert_eq!(json["event"], "created");
}

#[test]
fn watch_ignores_agent_edits_by_default_and_wakes_when_opted_in() {
    let daemon = TestDaemon::start();
    daemon.write_note_human("/projects/plan", "# Plan\n");

    // Default (`--ignore-agent-edits` is true): agent edit is ignored, human edit wakes.
    let mut watcher = daemon.spawn_watch(&["/projects/plan", "--json", "--timeout", "10"]);
    thread::sleep(Duration::from_millis(200));

    daemon.edit_add("/projects/plan", "Agent self-write", Some("agent-self-1"));
    thread::sleep(Duration::from_millis(300));
    assert!(
        watcher.try_wait().expect("try_wait").is_none(),
        "default watcher must ignore agent-attributed self-writes"
    );

    daemon.edit_add("/projects/plan", "Human follow-up", None);
    let out = wait_for_watch_output(watcher, Duration::from_secs(5));
    assert_eq!(out.status.code(), Some(0));
    let json: Value = serde_json::from_slice(&out.stdout).expect("valid watch json");
    assert_eq!(json["event"], "updated");
    assert_eq!(json["path"], "/projects/plan");
    assert!(json.get("agent_session_id").is_none());

    // Opt-in (`--ignore-agent-edits=false`): agent edit wakes immediately and reports session id.
    let watcher = daemon.spawn_watch(&[
        "/projects/plan",
        "--ignore-agent-edits=false",
        "--json",
        "--timeout",
        "10",
    ]);
    thread::sleep(Duration::from_millis(200));

    daemon.edit_add("/projects/plan", "Peer agent edit", Some("agent-peer-2"));
    let out = wait_for_watch_output(watcher, Duration::from_secs(5));
    assert_eq!(out.status.code(), Some(0));
    let json: Value = serde_json::from_slice(&out.stdout).expect("valid watch json");
    assert_eq!(json["event"], "updated");
    assert_eq!(json["path"], "/projects/plan");
    assert_eq!(json["agent_session_id"], "agent-peer-2");
}

#[test]
fn watch_detects_move_out_of_subtree_as_deleted() {
    let daemon = TestDaemon::start();
    daemon.write_note_human("/projects/plan/child", "# Child\n");

    let watcher = daemon.spawn_watch(&["/projects/plan", "--json", "--timeout", "10"]);
    thread::sleep(Duration::from_millis(200));

    let mv = daemon.run(&["mv", "/projects/plan/child", "/archive/child"], &[]);
    assert!(
        mv.status.success(),
        "mv failed: {}",
        String::from_utf8_lossy(&mv.stderr)
    );

    let out = wait_for_watch_output(watcher, Duration::from_secs(5));
    assert_eq!(out.status.code(), Some(0));
    let json: Value = serde_json::from_slice(&out.stdout).expect("valid watch json");
    assert_eq!(json["event"], "deleted");
    assert_eq!(json["path"], "/projects/plan/child");
}

#[test]
fn watch_ignores_agent_move_and_delete_by_default() {
    let daemon = TestDaemon::start();
    daemon.write_note_human("/projects/plan/child", "# Child\n");
    daemon.write_note_human("/projects/plan/to-delete", "# To Delete\n");
    daemon.write_note_human("/projects/plan/opt-in-child", "# Opt In\n");

    // Default (`--ignore-agent-edits=true`): agent `spiti mv` and `spiti edit --delete` must be
    // ignored and time out cleanly instead of waking.
    let watcher = daemon.spawn_watch(&["/projects/plan", "--json", "--timeout", "2"]);
    thread::sleep(Duration::from_millis(200));

    let mv = daemon.run(
        &["mv", "/projects/plan/child", "/archive/child"],
        &[("SPITI_SESSION_ID", "agent-mover-1")],
    );
    assert!(
        mv.status.success(),
        "agent mv failed: {}",
        String::from_utf8_lossy(&mv.stderr)
    );

    let del = daemon.run(
        &["edit", "/projects/plan/to-delete", "--delete"],
        &[("SPITI_SESSION_ID", "agent-deleter-1")],
    );
    assert!(
        del.status.success(),
        "agent delete failed: {}",
        String::from_utf8_lossy(&del.stderr)
    );

    let out = wait_for_watch_output(watcher, Duration::from_secs(6));
    assert_eq!(
        out.status.code(),
        Some(124),
        "default watcher must ignore agent mv/delete; stdout: {}, stderr: {}",
        String::from_utf8_lossy(&out.stdout),
        String::from_utf8_lossy(&out.stderr)
    );
    let json: Value = serde_json::from_slice(&out.stdout).expect("valid timeout json");
    assert_eq!(json["status"], "timed_out");

    // Opt-in (`--ignore-agent-edits=false`): agent `spiti mv` out of subtree wakes with session id.
    let watcher = daemon.spawn_watch(&[
        "/projects/plan",
        "--ignore-agent-edits=false",
        "--json",
        "--timeout",
        "10",
    ]);
    thread::sleep(Duration::from_millis(200));

    let mv = daemon.run(
        &["mv", "/projects/plan/opt-in-child", "/archive/opt-in-child"],
        &[("SPITI_SESSION_ID", "agent-mover-2")],
    );
    assert!(
        mv.status.success(),
        "agent mv failed: {}",
        String::from_utf8_lossy(&mv.stderr)
    );

    let out = wait_for_watch_output(watcher, Duration::from_secs(5));
    assert_eq!(out.status.code(), Some(0));
    let json: Value = serde_json::from_slice(&out.stdout).expect("valid watch json");
    assert_eq!(json["event"], "deleted");
    assert_eq!(json["path"], "/projects/plan/opt-in-child");
    assert_eq!(json["agent_session_id"], "agent-mover-2");
}

#[test]
fn watch_timeout_exits_with_124_without_hanging() {
    let daemon = TestDaemon::start();

    let out_json = daemon.run(
        &[
            "watch",
            "/projects/never-changes",
            "--timeout",
            "1",
            "--json",
        ],
        &[],
    );
    assert_eq!(out_json.status.code(), Some(124));
    let json: Value = serde_json::from_slice(&out_json.stdout).expect("valid timeout json");
    assert_eq!(json["ok"], true);
    assert_eq!(json["status"], "timed_out");
    assert_eq!(json["watch_path"], "/projects/never-changes");

    let out_text = daemon.run(&["watch", "/projects/never-changes", "--timeout", "1"], &[]);
    assert_eq!(out_text.status.code(), Some(124));
    assert!(out_text.stdout.is_empty());
    assert!(
        String::from_utf8_lossy(&out_text.stderr).contains("timed out"),
        "stderr: {}",
        String::from_utf8_lossy(&out_text.stderr)
    );
}

#[test]
fn watch_ignores_actor_handle_edit_without_session_id() {
    let daemon = TestDaemon::start();
    daemon.write_note_human("/projects/handle", "# Handle\n");

    let watcher = daemon.spawn_watch(&["/projects/handle", "--json", "--timeout", "2"]);
    thread::sleep(Duration::from_millis(200));

    let out = daemon.run(
        &[
            "edit",
            "/projects/handle",
            "--content",
            "# Handle\nBot edit\n",
        ],
        &[("SPITI_ACTOR_HANDLE", "helper-bot")],
    );
    assert!(
        out.status.success(),
        "actor handle edit failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );

    let out = wait_for_watch_output(watcher, Duration::from_secs(6));
    assert_eq!(
        out.status.code(),
        Some(124),
        "default watcher must ignore SPITI_ACTOR_HANDLE edits; stdout: {}, stderr: {}",
        String::from_utf8_lossy(&out.stdout),
        String::from_utf8_lossy(&out.stderr)
    );
}
