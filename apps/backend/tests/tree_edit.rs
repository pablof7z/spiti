use std::{
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    time::Duration,
};

use iroh::SecretKey;
use notes_peer::{
    checkpoint::CheckpointStore,
    history::extract_note_changes,
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::WorkspacePath,
};
use serde_json::{Value, json};
use tempfile::TempDir;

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
];

struct TestDaemon {
    _tmp: TempDir,
    state_dir: PathBuf,
    socket: PathBuf,
    group_id: String,
    markdown_dir: PathBuf,
    child: Option<Child>,
}

impl TestDaemon {
    fn start() -> Self {
        let tmp = TempDir::new().expect("tempdir");
        let state_dir = tmp.path().join("state");
        let socket = tmp.path().join("spiti.sock");
        let bin = env!("CARGO_BIN_EXE_spiti");
        let out = Command::new(bin)
            .args([
                "--state-dir",
                state_dir.to_str().unwrap(),
                "group",
                "create",
                "Household",
                "--display-name",
                "Tester",
            ])
            .output()
            .expect("group create");
        assert!(
            out.status.success(),
            "group create failed: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        let group_id = String::from_utf8_lossy(&out.stdout).trim().to_owned();
        let markdown_dir = state_dir.join("groups").join(&group_id).join("markdown");
        let mut daemon = Self {
            _tmp: tmp,
            state_dir,
            socket,
            group_id,
            markdown_dir,
            child: None,
        };
        daemon.spawn_daemon();
        daemon
    }

    fn spawn_daemon(&mut self) {
        let bin = env!("CARGO_BIN_EXE_spiti");
        let child = Command::new(bin)
            .args([
                "--state-dir",
                self.state_dir.to_str().unwrap(),
                "--socket",
                self.socket.to_str().unwrap(),
                "daemon",
            ])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .expect("spawn daemon");
        self.child = Some(child);
        for _ in 0..100 {
            if self.socket.exists() {
                break;
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        assert!(self.socket.exists(), "daemon socket did not appear");
    }

    fn restart(&mut self) {
        if let Some(mut c) = self.child.take() {
            let _ = c.kill();
            let _ = c.wait();
        }
        let _ = std::fs::remove_file(&self.socket);
        self.spawn_daemon();
    }

    fn run_spiti(
        &self,
        args: &[&str],
        stdin_body: Option<&str>,
        session_id: Option<&str>,
    ) -> (i32, String, String) {
        let mut envs: Vec<(&str, &str)> = Vec::new();
        if let Some(sid) = session_id {
            envs.push(("SPITI_SESSION_ID", sid));
            envs.push(("SPITI_SESSION_TITLE", "Test Agent"));
        }
        self.run_spiti_with_env(args, stdin_body, &envs)
    }

    fn run_spiti_with_env(
        &self,
        args: &[&str],
        stdin_body: Option<&str>,
        extra_env: &[(&str, &str)],
    ) -> (i32, String, String) {
        let bin = env!("CARGO_BIN_EXE_spiti");
        let mut cmd = Command::new(bin);
        cmd.args([
            "--socket",
            self.socket.to_str().unwrap(),
            "--group",
            &self.group_id,
        ])
        .args(args)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
        for var in ALL_SESSION_ENV_VARS {
            cmd.env_remove(var);
        }
        for (k, v) in extra_env {
            cmd.env(k, v);
        }
        if stdin_body.is_some() {
            cmd.stdin(Stdio::piped());
        }
        let mut child = cmd.spawn().expect("spawn spiti");
        if let Some(body) = stdin_body {
            use std::io::Write;
            child
                .stdin
                .take()
                .unwrap()
                .write_all(body.as_bytes())
                .unwrap();
        }
        let out = child.wait_with_output().expect("wait spiti");
        (
            out.status.code().unwrap_or(-1),
            String::from_utf8_lossy(&out.stdout).into_owned(),
            String::from_utf8_lossy(&out.stderr).into_owned(),
        )
    }

    fn note_change_session_ids(&self, rel: &str) -> Vec<Option<String>> {
        let db_path = self
            .state_dir
            .join("groups")
            .join(&self.group_id)
            .join("workspace.sqlite");
        let store = CheckpointStore::open(&db_path).expect("open workspace.sqlite");
        let catalog = Catalog::load(&store.load(CATALOG_ROOM).expect("catalog").document)
            .expect("decode catalog");
        let wp = WorkspacePath::parse(rel).expect("parse path");
        let doc_id = catalog.claims()[&wp.comparison_key()][0].document;
        let cp = store.load(&format!("note/{doc_id}")).expect("load note");
        let changes = extract_note_changes(
            &cp.document,
            store.author(),
            SecretKey::generate().public(),
            None,
        )
        .expect("extract changes");
        changes.into_iter().map(|c| c.agent_session_id).collect()
    }

    fn read_disk(&self, rel: &str) -> Option<String> {
        let p: PathBuf = self.markdown_dir.join(rel);
        std::fs::read_to_string(p).ok()
    }
}

impl Drop for TestDaemon {
    fn drop(&mut self) {
        if let Some(mut c) = self.child.take() {
            let _ = c.kill();
            let _ = c.wait();
        }
    }
}

#[test]
fn groceries_three_level_create_promote_check_delete_and_zero_hashes() {
    let d = TestDaemon::start();

    // 1. Create 3-level groceries hierarchy in one atomic call.
    let create_payload = json!({
        "groceries": {
            "title": "Groceries",
            "content": [
                {
                    "checkboxes": "Things to buy",
                    "items": [
                        "Buy milk",
                        { "title": "Buy cheese", "assigned-to": "eleni" },
                        {
                            "title": "Buy olive oil",
                            "short-description": "Bulk order from Greece",
                            "content": [
                                "Looking for cold-pressed Kalamata oil, ~20L for the year. #pantry",
                                {
                                    "checkboxes": "Steps",
                                    "items": [
                                        "Research olive oil",
                                        "Identify distributors",
                                        "Contact sellers",
                                        "Place purchase order"
                                    ]
                                }
                            ]
                        }
                    ]
                }
            ]
        }
    });
    let (code, stdout, stderr) = d.run_spiti(
        &["edit", "--json"],
        Some(&create_payload.to_string()),
        Some("sess-1"),
    );
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");
    assert!(
        !stdout.contains("sha256"),
        "output must not contain any sha256: {stdout}"
    );

    // Verify clean Markdown on disk with title-less relative links and single-line YAML frontmatter.
    let groceries_md = d.read_disk("groceries.md").expect("groceries.md");
    assert!(
        groceries_md.contains("- [ ] Buy milk"),
        "got: {groceries_md}"
    );
    assert!(
        groceries_md.contains("- [ ] [groceries/buy-cheese.md]"),
        "got: {groceries_md}"
    );
    assert!(
        groceries_md.contains("- [ ] [groceries/buy-olive-oil.md]"),
        "got: {groceries_md}"
    );

    let cheese_md = d
        .read_disk("groceries/buy-cheese.md")
        .expect("buy-cheese.md");
    assert!(
        cheese_md.starts_with("---\nassigned-to: eleni\n---\n\n# Buy cheese\n"),
        "got: {cheese_md}"
    );

    // 2. Read groceries --json: zero hashes, typed properties, shallow children.
    let (code, read_out, stderr) =
        d.run_spiti(&["read", "groceries", "--json"], None, Some("sess-1"));
    assert_eq!(code, 0, "stderr: {stderr}");
    assert!(
        !read_out.contains("sha256"),
        "read output must not contain sha256: {read_out}"
    );
    let read_json: Value = serde_json::from_str(&read_out).unwrap();
    assert_eq!(read_json["path"], "groceries");
    assert_eq!(read_json["title"], "Groceries");
    let items = read_json["content"][0]["items"].as_array().unwrap();
    assert_eq!(items.len(), 3);
    assert_eq!(items[1]["assigned-to"], "eleni");
    assert_eq!(items[2]["short-description"], "Bulk order from Greece");
    assert!(
        items[2].get("content").is_none(),
        "default read should be shallow"
    );

    // 3. Promote grandchild `identify-distributors` with notes + properties + checked: true.
    let promote_payload = json!({
        "groceries/buy-olive-oil/steps/identify-distributors": {
            "checked": true,
            "short-description": "Shortlist of 3 Kalamata farms",
            "content": "## Candidates\n- Farm A (ships to EU)\n- Farm B (minimum 10L)"
        }
    });
    let (code, stdout, stderr) = d.run_spiti(
        &["edit", "--json"],
        Some(&promote_payload.to_string()),
        Some("sess-1"),
    );
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");

    let dist_md = d
        .read_disk("groceries/buy-olive-oil/identify-distributors.md")
        .expect("promoted grandchild");
    assert!(
        dist_md.contains("short-description: Shortlist of 3 Kalamata farms"),
        "got: {dist_md}"
    );
    assert!(
        dist_md.contains("# Identify distributors"),
        "got: {dist_md}"
    );
    assert!(dist_md.contains("- Farm A (ships to EU)"), "got: {dist_md}");

    let olive_md = d
        .read_disk("groceries/buy-olive-oil.md")
        .expect("buy-olive-oil.md");
    assert!(
        olive_md.contains("- [x] [buy-olive-oil/identify-distributors.md]"),
        "expected title-less checked link, got: {olive_md}"
    );

    // 4. Mark off buy-milk, explicitly delete buy-cheese, add Buy diapers, replace prose in buy-olive-oil.
    let patch_payload = json!({
        "groceries/things-to-buy/buy-milk": { "checked": true },
        "groceries/things-to-buy/buy-cheese": { "delete": true },
        "groceries/things-to-buy": { "add": ["Buy diapers"] },
        "groceries/buy-olive-oil": {
            "replace": { "old": "~20L for the year", "new": "~25L for the year" }
        }
    });
    let (code, stdout, stderr) = d.run_spiti(
        &["edit", "--json"],
        Some(&patch_payload.to_string()),
        Some("sess-1"),
    );
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");

    let groceries_after = d.read_disk("groceries.md").unwrap();
    assert!(
        groceries_after.contains("- [x] Buy milk"),
        "got: {groceries_after}"
    );
    assert!(
        !groceries_after.contains("buy-cheese"),
        "got: {groceries_after}"
    );
    assert!(
        groceries_after.contains("- [ ] Buy diapers"),
        "got: {groceries_after}"
    );
    assert!(
        d.read_disk("groceries/buy-cheese.md").is_none(),
        "unreferenced companion child should be removed on delete"
    );

    let olive_after = d.read_disk("groceries/buy-olive-oil.md").unwrap();
    assert!(
        olive_after.contains("~25L for the year"),
        "got: {olive_after}"
    );
}

#[test]
fn ios_autosort_concurrent_edits_merge_cleanly_and_ambiguous_duplicates_fail_loudly() {
    let d = TestDaemon::start();
    let init = json!({
        "errands": {
            "title": "Errands",
            "content": [
                {
                    "checkboxes": "Today",
                    "items": ["Buy milk", "Buy cheese", "Buy bread"]
                }
            ]
        }
    });
    assert_eq!(
        d.run_spiti(&["edit", "--json"], Some(&init.to_string()), Some("s1"))
            .0,
        0
    );

    // Simulate iOS `toggleAndSortChecklist` moving `Buy milk` to the bottom while checked.
    let ios_reordered = json!({
        "errands": {
            "content": [
                {
                    "checkboxes": "Today",
                    "items": [
                        "Buy cheese",
                        "Buy bread",
                        { "title": "Buy milk", "checked": true }
                    ]
                }
            ]
        }
    });
    assert_eq!(
        d.run_spiti(
            &["edit", "--json", "--force"],
            Some(&ios_reordered.to_string()),
            None
        )
        .0,
        0
    );

    // Agent concurrently checks `buy-cheese` and adds `Buy diapers` — AST op must succeed!
    let agent_ops = json!({
        "errands/today/buy-cheese": { "checked": true },
        "errands/today": { "add": ["Buy diapers"] }
    });
    let (code, stdout, stderr) = d.run_spiti(
        &["edit", "--json"],
        Some(&agent_ops.to_string()),
        Some("s1"),
    );
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");
    let md = d.read_disk("errands.md").unwrap();
    assert!(md.contains("- [x] Buy milk"), "got: {md}");
    assert!(md.contains("- [x] Buy cheese"), "got: {md}");
    assert!(md.contains("- [ ] Buy diapers"), "got: {md}");

    // Duplicate items must fail loudly as `ambiguous` when bare slug is targeted.
    let dup = json!({
        "errands/today": { "add": ["Call back", "Call back"] }
    });
    assert_eq!(
        d.run_spiti(&["edit", "--json"], Some(&dup.to_string()), Some("s1"))
            .0,
        0
    );
    let ambig = json!({ "errands/today/call-back": { "delete": true } });
    let (code, stdout, _) = d.run_spiti(&["edit", "--json"], Some(&ambig.to_string()), Some("s1"));
    assert_eq!(code, 3, "expected exit 3 on ambiguous duplicate: {stdout}");
    assert!(stdout.contains("\"ambiguous\""), "got: {stdout}");
}

#[test]
fn atomic_locked_tree_rollback_and_session_baseline_survives_daemon_restart() {
    let mut d = TestDaemon::start();

    // Create a locked child note first.
    let locked_child = json!({
        "proj/secret": {
            "title": "Secret",
            "lock": true,
            "content": "Do not touch."
        }
    });
    assert_eq!(
        d.run_spiti(
            &["edit", "--json"],
            Some(&locked_child.to_string()),
            Some("s1")
        )
        .0,
        0
    );

    // Attempt a multi-note batch creating `proj/ok` AND modifying locked `proj/secret`:
    // the entire batch must abort atomically so `proj/ok` is NOT created!
    let mixed = json!({
        "proj/ok": { "title": "OK", "content": "Should be rolled back." },
        "proj/secret": { "replace": { "old": "Do not touch.", "new": "Hacked." } }
    });
    let (code, stdout, _) = d.run_spiti(&["edit", "--json"], Some(&mixed.to_string()), Some("s1"));
    assert_eq!(code, 3, "expected exit 3 on locked note: {stdout}");
    assert!(stdout.contains("\"locked\""), "got: {stdout}");
    assert!(
        d.read_disk("proj/ok.md").is_none(),
        "atomic rollback failed: orphan proj/ok.md created"
    );

    // Test SQLite session baseline survival across daemon restart.
    let create_note = json!({ "doc": { "title": "Doc", "content": "Version 1." } });
    assert_eq!(
        d.run_spiti(
            &["edit", "--json"],
            Some(&create_note.to_string()),
            Some("s1")
        )
        .0,
        0
    );
    assert_eq!(
        d.run_spiti(&["read", "doc", "--json"], None, Some("s1")).0,
        0
    );

    // Restart daemon: SQLite baseline for `s1` on `doc` must survive.
    d.restart();

    // Whole-note overwrite by `s1` succeeds because baseline matches.
    let overwrite_ok = json!({ "doc": { "content": "Version 2." } });
    let (code, stdout, stderr) = d.run_spiti(
        &["edit", "--json"],
        Some(&overwrite_ok.to_string()),
        Some("s1"),
    );
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");

    // Another session `s2` modifies `doc` with `--force`.
    let other_edit = json!({ "doc": { "content": "Human edit." } });
    assert_eq!(
        d.run_spiti(
            &["edit", "--json", "--force"],
            Some(&other_edit.to_string()),
            Some("s2")
        )
        .0,
        0
    );

    // `s1` tries to overwrite `doc` without re-reading -> conflict!
    let stale_overwrite = json!({ "doc": { "content": "Stale overwrite." } });
    let (code, stdout, _) = d.run_spiti(
        &["edit", "--json"],
        Some(&stale_overwrite.to_string()),
        Some("s1"),
    );
    assert_eq!(code, 3, "expected conflict on stale overwrite: {stdout}");
    assert!(stdout.contains("\"conflict\""), "got: {stdout}");
    assert!(d.read_disk("doc.md").unwrap().contains("Human edit."));
}

#[test]
fn cli_shorthand_and_global_flag_isolation_and_unreconciled_disk_conflict() {
    let d = TestDaemon::start();
    let init = json!({
        "list": {
            "title": "List",
            "content": [{ "checkboxes": "Items", "items": ["Alpha"] }]
        }
    });
    assert_eq!(
        d.run_spiti(&["edit", "--json"], Some(&init.to_string()), Some("s1"))
            .0,
        0
    );

    // Global flag isolation: `--add "--group"` must NOT be hijacked by global `--group` parser!
    let (code, stdout, stderr) = d.run_spiti(
        &["edit", "list/items", "--add", "--group"],
        None,
        Some("s1"),
    );
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");
    assert!(d.read_disk("list.md").unwrap().contains("- [ ] --group"));

    // Fixed-arity CLI shorthand: `--check` and `--prop` promote cleanly.
    let (code, stdout, stderr) = d.run_spiti(
        &[
            "edit",
            "list/items/alpha",
            "--check",
            "--prop",
            "priority=high",
        ],
        None,
        Some("s1"),
    );
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");
    let alpha = d.read_disk("list/alpha.md").expect("promoted alpha.md");
    assert!(alpha.contains("priority: high"), "got: {alpha}");
    assert!(
        d.read_disk("list.md")
            .unwrap()
            .contains("- [x] [list/alpha.md]")
    );

    // Unreconciled disk edit must be detected as `conflict` (require_projection: true).
    let list_path = Path::new(&d.markdown_dir).join("list.md");
    std::fs::write(&list_path, "# List\n\n## Items\n- [ ] Human on-disk edit\n").unwrap();
    let (code, stdout, _) = d.run_spiti(&["edit", "list/items", "--add", "Beta"], None, Some("s1"));
    assert_eq!(
        code, 3,
        "expected conflict on unreconciled disk edit: {stdout}"
    );
    assert!(stdout.contains("\"conflict\""), "got: {stdout}");
}

#[test]
fn readme_pages_are_hidden_in_cli_outputs_and_addressable_via_folder_and_legacy_paths() {
    let d = TestDaemon::start();

    // 1. Create root page via `/`, folder page via trailing slash `projects/spiti/`,
    //    legacy folder page via `projects/README.md`, and a regular note under a README folder.
    let seed = json!({
        "/": {
            "title": "Home",
            "theme": "warm",
            "content": [
                { "checkboxes": "Today", "items": ["Check mail"] }
            ]
        },
        "projects/README.md": {
            "title": "Projects",
            "content": "Index of active projects."
        },
        "projects/spiti/": {
            "title": "Spiti",
            "status": "active",
            "content": [
                { "checkboxes": "Tasks", "items": ["Hide README in CLI"] }
            ]
        },
        "projects/spiti/plans/cli-hide-readme-pages": {
            "title": "Hide README storage paths",
            "status": "in-progress",
            "content": "Keep README.md as an on-disk convention only."
        }
    });
    let (code, stdout, stderr) = d.run_spiti(
        &["edit", "--json"],
        Some(&seed.to_string()),
        Some("s-readme"),
    );
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");
    assert!(
        !stdout.to_ascii_lowercase().contains("readme.md")
            && !stdout.contains("/README")
            && !stdout.contains("\"README\""),
        "edit output must hide README storage paths: {stdout}"
    );

    // On-disk storage convention stays README.md.
    assert!(d.read_disk("README.md").is_some());
    assert!(d.read_disk("projects/README.md").is_some());
    assert!(d.read_disk("projects/spiti/README.md").is_some());
    assert!(
        d.read_disk("projects/spiti/plans/cli-hide-readme-pages.md")
            .is_some()
    );

    // 2. `spiti list` (plain & --json) hides README.md while supporting folder and legacy prefixes.
    let (code, list_plain, stderr) = d.run_spiti(&["list"], None, None);
    assert_eq!(code, 0, "stderr: {stderr}");
    let lines: Vec<&str> = list_plain.lines().collect();
    assert_eq!(
        lines,
        vec![
            "/",
            "projects",
            "projects/spiti",
            "projects/spiti/plans/cli-hide-readme-pages.md",
        ]
    );

    let (code, list_json_raw, stderr) =
        d.run_spiti(&["list", "projects/spiti/", "--json"], None, None);
    assert_eq!(code, 0, "stderr: {stderr}");
    let list_json: Value = serde_json::from_str(&list_json_raw).unwrap();
    let paths: Vec<&str> = list_json["notes"]
        .as_array()
        .unwrap()
        .iter()
        .map(|n| n["path"].as_str().unwrap())
        .collect();
    assert_eq!(
        paths,
        vec![
            "projects/spiti",
            "projects/spiti/plans/cli-hide-readme-pages.md",
        ]
    );

    let (code, legacy_list, stderr) =
        d.run_spiti(&["list", "projects/spiti/README.md"], None, None);
    assert_eq!(code, 0, "stderr: {stderr}");
    assert_eq!(legacy_list.trim(), "projects/spiti");

    // 3. `spiti read` resolves `/`, folder paths, and legacy README inputs without leaking README.
    for input in ["/", "README", "README.md", "/README.md"] {
        let (code, out, stderr) = d.run_spiti(&["read", input, "--json"], None, Some("s-readme"));
        assert_eq!(code, 0, "input={input}, stderr={stderr}");
        let parsed: Value = serde_json::from_str(&out).unwrap();
        assert_eq!(parsed["path"], "/", "input={input}, out={out}");
        assert_eq!(parsed["title"], "Home");
    }

    for input in [
        "projects/spiti",
        "/projects/spiti",
        "projects/spiti/",
        "projects/spiti/README",
        "projects/spiti/README.md",
    ] {
        let (code, out, stderr) = d.run_spiti(&["read", input, "--json"], None, Some("s-readme"));
        assert_eq!(code, 0, "input={input}, stderr={stderr}");
        let parsed: Value = serde_json::from_str(&out).unwrap();
        assert_eq!(parsed["path"], "projects/spiti", "input={input}, out={out}");
        assert_eq!(parsed["title"], "Spiti");
    }

    // 4. Tree edits work through folder paths, `/`, and legacy README paths, and still allow
    //    creating brand-new notes inside folders that have README.md.
    let (code, edit_out, stderr) = d.run_spiti(
        &["edit", "projects/spiti/tasks/hide-readme-in-cli", "--check"],
        None,
        Some("s-readme"),
    );
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {edit_out}");
    assert!(
        edit_out.contains("\"projects/spiti\"") && !edit_out.contains("README"),
        "got: {edit_out}"
    );
    assert!(
        d.read_disk("projects/spiti/README.md")
            .unwrap()
            .contains("- [x] Hide README in CLI")
    );

    let (code, root_edit_out, stderr) = d.run_spiti(
        &["edit", "/", "--prop", "owner=pablo"],
        None,
        Some("s-readme"),
    );
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {root_edit_out}");
    let root_edit_json: Value = serde_json::from_str(&root_edit_out).unwrap();
    assert_eq!(root_edit_json["results"][0]["path"], "/");
    assert!(d.read_disk("README.md").unwrap().contains("owner: pablo"));

    // Legacy edit input writes to README.md but returns folder display path.
    let (code, legacy_edit_out, stderr) = d.run_spiti(
        &[
            "edit",
            "projects/spiti/README.md",
            "--prop",
            "stage=verified",
        ],
        None,
        Some("s-readme"),
    );
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {legacy_edit_out}");
    let legacy_edit_json: Value = serde_json::from_str(&legacy_edit_out).unwrap();
    assert_eq!(legacy_edit_json["results"][0]["path"], "projects/spiti");
    assert!(
        d.read_disk("projects/spiti/README.md")
            .unwrap()
            .contains("stage: verified")
    );

    // Creating a brand-new note inside a folder that already has README.md works cleanly.
    let new_child = json!({
        "projects/spiti/follow-up": {
            "title": "Follow up",
            "content": "Created inside a README-backed folder."
        }
    });
    let (code, child_out, stderr) = d.run_spiti(
        &["edit", "--json"],
        Some(&new_child.to_string()),
        Some("s-readme"),
    );
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {child_out}");
    assert!(d.read_disk("projects/spiti/follow-up.md").is_some());

    // Creating a folder page for an existing directory that currently lacks README.md
    // (`projects/spiti/plans`) creates `projects/spiti/plans/README.md`.
    let folder_overview = json!({
        "projects/spiti/plans": {
            "title": "Plans",
            "content": "Folder overview page."
        }
    });
    let (code, plans_out, stderr) = d.run_spiti(
        &["edit", "--json"],
        Some(&folder_overview.to_string()),
        Some("s-readme"),
    );
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {plans_out}");
    let plans_json: Value = serde_json::from_str(&plans_out).unwrap();
    assert_eq!(plans_json["results"][0]["path"], "projects/spiti/plans");
    assert!(d.read_disk("projects/spiti/plans/README.md").is_some());
    assert!(d.read_disk("projects/spiti/plans.md").is_none());

    // 5. Session baseline works across folder path read -> legacy path overwrite and vice versa.
    let (code, _, stderr) = d.run_spiti(
        &["read", "projects/spiti", "--json"],
        None,
        Some("s-baseline"),
    );
    assert_eq!(code, 0, "stderr: {stderr}");
    let overwrite = json!({
        "projects/spiti/README.md": {
            "content": "Updated via legacy path after folder-path read."
        }
    });
    let (code, ow_out, stderr) = d.run_spiti(
        &["edit", "--json"],
        Some(&overwrite.to_string()),
        Some("s-baseline"),
    );
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {ow_out}");
    let ow_json: Value = serde_json::from_str(&ow_out).unwrap();
    assert_eq!(ow_json["results"][0]["path"], "projects/spiti");

    // 6. Ambiguity between sibling `foo.md` and `foo/README.md` fails loudly without leaking README.
    let both = json!({
        "dup.md": { "title": "Dup file", "content": "File" },
        "dup/": { "title": "Dup folder", "content": "Folder" }
    });
    assert_eq!(
        d.run_spiti(&["edit", "--json"], Some(&both.to_string()), Some("s-dup"))
            .0,
        0
    );
    let (code, ambig_out, _) = d.run_spiti(&["edit", "dup", "--prop", "a=1"], None, Some("s-dup"));
    assert_eq!(code, 3, "expected exit 3 on ambiguity: {ambig_out}");
    assert!(ambig_out.contains("\"ambiguous\""), "got: {ambig_out}");
    assert!(
        !ambig_out.contains("README"),
        "must not leak README: {ambig_out}"
    );

    let (code, _, read_ambig_err) = d.run_spiti(&["read", "dup"], None, None);
    assert_ne!(code, 0);
    assert!(
        read_ambig_err.contains("ambiguous"),
        "got: {read_ambig_err}"
    );
    assert!(
        !read_ambig_err.contains("README"),
        "must not leak README: {read_ambig_err}"
    );
}

#[test]
fn fallback_session_baseline_preserves_optimistic_concurrency_and_exact_attribution() {
    let mut d = TestDaemon::start();

    // Seed a note using an explicit session.
    let seed = json!({ "plan": { "title": "Plan", "content": "Initial draft." } });
    assert_eq!(
        d.run_spiti(&["edit", "--json"], Some(&seed.to_string()), Some("seed-1"))
            .0,
        0
    );

    // 1. Two sibling `agy` sessions hosted by Mosaico both inherit a stale `PI_SESSION_ID`.
    //    Neither sets `SPITI_SESSION_ID`.
    let agy_a: &[(&str, &str)] = &[
        ("ANTIGRAVITY_CONVERSATION_ID", "conv-a"),
        ("MOSAICO_OBSERVED_HARNESS", "agy"),
        ("MOSAICO_ENDPOINT_ID", "agy-ep-a"),
        ("PI_SESSION_ID", "leaked-parent-pi"),
    ];
    let agy_b: &[(&str, &str)] = &[
        ("ANTIGRAVITY_CONVERSATION_ID", "conv-b"),
        ("MOSAICO_OBSERVED_HARNESS", "agy"),
        ("MOSAICO_ENDPOINT_ID", "agy-ep-b"),
        ("PI_SESSION_ID", "leaked-parent-pi"),
    ];

    // Agent A reads `plan` and overwrites without `--force` -> succeeds!
    assert_eq!(
        d.run_spiti_with_env(&["read", "plan", "--json"], None, agy_a)
            .0,
        0
    );
    let edit_a1 = json!({ "plan": { "content": "Revised by agent A." } });
    let (code, stdout, stderr) =
        d.run_spiti_with_env(&["edit", "--json"], Some(&edit_a1.to_string()), agy_a);
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");

    // Follow-up overwrite by Agent A succeeds without re-reading because baseline advanced.
    let edit_a2 = json!({ "plan": { "content": "Second revision by agent A." } });
    let (code, stdout, stderr) =
        d.run_spiti_with_env(&["edit", "--json"], Some(&edit_a2.to_string()), agy_a);
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");

    // Sibling Agent B has NOT read `plan`: must NOT inherit Agent A's baseline via leaked PI_SESSION_ID!
    let edit_b_unseen = json!({ "plan": { "content": "Unseen overwrite by agent B." } });
    let (code, stdout, _) =
        d.run_spiti_with_env(&["edit", "--json"], Some(&edit_b_unseen.to_string()), agy_b);
    assert_eq!(code, 3, "expected conflict for unread sibling B: {stdout}");
    assert!(stdout.contains("\"conflict\""), "got: {stdout}");

    // Agent B reads `plan`, then Agent A writes concurrently -> Agent B's stale overwrite conflicts!
    assert_eq!(d.run_spiti_with_env(&["read", "plan"], None, agy_b).0, 0);
    let edit_a3 = json!({ "plan": { "content": "Concurrent revision by agent A." } });
    assert_eq!(
        d.run_spiti_with_env(&["edit", "--json"], Some(&edit_a3.to_string()), agy_a)
            .0,
        0
    );
    let edit_b_stale = json!({ "plan": { "content": "Stale revision by agent B." } });
    let (code, stdout, _) =
        d.run_spiti_with_env(&["edit", "--json"], Some(&edit_b_stale.to_string()), agy_b);
    assert_eq!(code, 3, "expected stale conflict for agent B: {stdout}");
    assert!(
        stdout.contains("note changed since last read"),
        "got: {stdout}"
    );

    // Agent B re-reads `plan`, restarts daemon, and overwrites without `--force` -> succeeds!
    assert_eq!(d.run_spiti_with_env(&["read", "plan"], None, agy_b).0, 0);
    d.restart();
    let edit_b_ok = json!({ "plan": { "content": "Fresh revision by agent B." } });
    let (code, stdout, stderr) =
        d.run_spiti_with_env(&["edit", "--json"], Some(&edit_b_ok.to_string()), agy_b);
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");

    // Verify exact Loro attribution: distinct `agy-conv-b` and `agy-conv-a`, never `leaked-parent-pi`.
    let session_ids = d.note_change_session_ids("plan.md");
    assert_eq!(
        session_ids.first().and_then(|s| s.as_deref()),
        Some("agy-conv-b"),
        "changes: {session_ids:?}"
    );
    assert!(
        session_ids
            .iter()
            .any(|s| s.as_deref() == Some("agy-conv-a")),
        "changes: {session_ids:?}"
    );
    assert!(
        !session_ids.iter().any(|s| s
            .as_deref()
            .is_some_and(|id| id.contains("leaked-parent-pi"))),
        "must never attribute to leaked PI_SESSION_ID: {session_ids:?}"
    );

    // 2. Mosaico-hosted Claude Code without native session env var uses MOSAICO_PTY_SESSION
    //    and ignores leaked PI_SESSION_ID.
    let claude_mosaico: &[(&str, &str)] = &[
        ("MOSAICO_OBSERVED_HARNESS", "claude-code"),
        ("MOSAICO_PTY_SESSION", "pty-claude-77"),
        ("PI_SESSION_ID", "leaked-parent-pi"),
    ];
    assert_eq!(
        d.run_spiti_with_env(&["read", "plan"], None, claude_mosaico)
            .0,
        0
    );
    let edit_claude = json!({ "plan": { "content": "Updated by Mosaico Claude." } });
    let (code, stdout, stderr) = d.run_spiti_with_env(
        &["edit", "--json"],
        Some(&edit_claude.to_string()),
        claude_mosaico,
    );
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");
    let session_ids = d.note_change_session_ids("plan.md");
    assert_eq!(
        session_ids.first().and_then(|s| s.as_deref()),
        Some("mosaico-pty-claude-77"),
        "changes: {session_ids:?}"
    );

    // 3. Human interactive terminal (`TERM_SESSION_ID`) gets read-baseline optimistic concurrency
    //    WITHOUT being misattributed as an agent (`agent_session_id == None`).
    let human_note = json!({ "human": { "title": "Human", "content": "V1." } });
    let term_1: &[(&str, &str)] = &[("TERM_SESSION_ID", "w0t0p0:tab-1")];
    let term_2: &[(&str, &str)] = &[("TERM_SESSION_ID", "w0t0p0:tab-2")];
    assert_eq!(
        d.run_spiti_with_env(&["edit", "--json"], Some(&human_note.to_string()), term_1)
            .0,
        0
    );
    // Same terminal tab can read + overwrite without `--force`.
    assert_eq!(d.run_spiti_with_env(&["read", "human"], None, term_1).0, 0);
    let human_v2 = json!({ "human": { "content": "V2 from tab 1." } });
    let (code, stdout, stderr) =
        d.run_spiti_with_env(&["edit", "--json"], Some(&human_v2.to_string()), term_1);
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");
    // Another terminal tab cannot overwrite without reading first.
    let human_tab2 = json!({ "human": { "content": "Unread tab 2." } });
    let (code, stdout, _) =
        d.run_spiti_with_env(&["edit", "--json"], Some(&human_tab2.to_string()), term_2);
    assert_eq!(code, 3, "expected conflict for unread tab 2: {stdout}");
    // Human terminal commits MUST NOT be attributed as `agent-session:...`.
    let human_sessions = d.note_change_session_ids("human.md");
    assert!(
        human_sessions.iter().all(|s| s.is_none()),
        "human terminal edits must have agent_session_id == None: {human_sessions:?}"
    );

    // 4. Two tmux panes in the same iTerm2 tab have isolated baselines.
    let tmux_1: &[(&str, &str)] = &[
        ("ITERM_SESSION_ID", "w0t0p0:shared-iterm"),
        ("TMUX", "/tmp/tmux-501/default,999,0"),
        ("TMUX_PANE", "%1"),
    ];
    let tmux_2: &[(&str, &str)] = &[
        ("ITERM_SESSION_ID", "w0t0p0:shared-iterm"),
        ("TMUX", "/tmp/tmux-501/default,999,0"),
        ("TMUX_PANE", "%2"),
    ];
    assert_eq!(d.run_spiti_with_env(&["read", "human"], None, tmux_1).0, 0);
    let tmux2_overwrite = json!({ "human": { "content": "Pane 2 unread overwrite." } });
    let (code, stdout, _) = d.run_spiti_with_env(
        &["edit", "--json"],
        Some(&tmux2_overwrite.to_string()),
        tmux_2,
    );
    assert_eq!(
        code, 3,
        "sibling tmux pane must not inherit pane 1 baseline: {stdout}"
    );

    // 5. Bare environment (no session/agent/terminal vars) and conflicting unresolvable harness
    //    vars fail closed: whole-note overwrite requires `--force` even after `spiti read`.
    let bare: &[(&str, &str)] = &[("SPITI_HOOK_ID", "cron-hook")];
    assert_eq!(d.run_spiti_with_env(&["read", "human"], None, bare).0, 0);
    let bare_overwrite = json!({ "human": { "content": "Bare overwrite." } });
    let (code, stdout, _) =
        d.run_spiti_with_env(&["edit", "--json"], Some(&bare_overwrite.to_string()), bare);
    assert_eq!(code, 3, "bare env must still require --force: {stdout}");
    assert!(
        stdout.contains("session identity"),
        "expected helpful session identity error: {stdout}"
    );
    // With `--force`, bare env succeeds with `agent_session_id == None`.
    let (code, stdout, stderr) = d.run_spiti_with_env(
        &["edit", "--json", "--force"],
        Some(&bare_overwrite.to_string()),
        bare,
    );
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");

    // Conflicting native harness env vars with no active-harness signal fail closed.
    let conflicting: &[(&str, &str)] = &[("PI_SESSION_ID", "pi-x"), ("CODEX_THREAD_ID", "codex-y")];
    assert_eq!(
        d.run_spiti_with_env(&["read", "human"], None, conflicting)
            .0,
        0
    );
    let (code, stdout, _) = d.run_spiti_with_env(
        &["edit", "--json"],
        Some(&bare_overwrite.to_string()),
        conflicting,
    );
    assert_eq!(
        code, 3,
        "conflicting harness vars must fail closed: {stdout}"
    );

    // 6. Whole-note delete uses the fallback session baseline too.
    let pi_env: &[(&str, &str)] = &[("PI_SESSION_ID", "pi-deleter")];
    let (code, stdout, _) = d.run_spiti_with_env(&["edit", "human", "--delete"], None, pi_env);
    assert_eq!(code, 3, "unread whole-note delete must conflict: {stdout}");
    assert_eq!(d.run_spiti_with_env(&["read", "human"], None, pi_env).0, 0);
    let (code, stdout, stderr) = d.run_spiti_with_env(&["edit", "human", "--delete"], None, pi_env);
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");
    assert!(d.read_disk("human.md").is_none());
}
