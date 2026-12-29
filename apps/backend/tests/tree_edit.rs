use std::{
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    time::Duration,
};

use base64::{Engine as _, engine::general_purpose::STANDARD};
use iroh::SecretKey;
use notes_peer::{
    checkpoint::CheckpointStore,
    history::extract_note_changes,
    markdown::{EditorFrontmatter, editor_frontmatter},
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
        Self::start_with_plugins(&[])
    }

    fn start_with_plugins(plugins: &[&str]) -> Self {
        let tmp = TempDir::new().expect("tempdir");
        let state_dir = tmp.path().join("state");
        let socket = tmp.path().join("spiti.sock");
        let bin = env!("CARGO_BIN_EXE_spiti");
        let out = Command::new(bin)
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
        let group_id = String::from_utf8_lossy(&out.stdout).trim().to_owned();
        let _ = plugins;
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
                "daemon",
                "--state-dir",
                self.state_dir.to_str().unwrap(),
                "--socket",
                self.socket.to_str().unwrap(),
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
        cmd.args(args)
            .args([
                "--socket",
                self.socket.to_str().unwrap(),
                "--group",
                &self.group_id,
            ])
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
fn cli_batch_replacements_use_the_original_text_and_leave_failed_batches_unapplied() {
    let d = TestDaemon::start();
    let setup = json!({"test": {"content": "🍋 red boat\n\nblue sea"}});
    assert_eq!(d.run_spiti(&["apply"], Some(&setup.to_string()), None).0, 0);
    let edit = |args: &[&str]| {
        let mut command = vec!["edit", "/test"];
        command.extend_from_slice(args);
        d.run_spiti(&command, None, Some("captain"))
    };
    let (code, out, err) = edit(&["--replace", "blue", "red", "--replace", "red", "green"]);
    assert_eq!(code, 0, "{out} {err}");
    let expected = d.read_disk("test.md").unwrap();
    assert!(expected.contains("🍋 green boat\n\nred sea"));
    for (old, conflict) in [("missing", "not found"), ("green boat", "overlaps")] {
        let (code, out, err) = edit(&["--replace", "green", "white", "--replace", old, "x"]);
        assert_eq!(code, 3, "{out} {err}");
        assert!(
            out.contains("Replacement 2") && out.contains(conflict),
            "{out}"
        );
        assert_eq!(d.read_disk("test.md").unwrap(), expected);
    }
}

#[test]
fn cli_read_accepts_workspace_urls_and_preserves_logical_path_behavior() {
    let d = TestDaemon::start();
    let setup = json!({"test/my note": {"content": ["# Linked note"]}});
    let (code, stdout, stderr) = d.run_spiti(&["apply"], Some(&setup.to_string()), None);
    assert_eq!(code, 0, "{stdout}\n{stderr}");

    // Canonical opaque workspace address from `spiti open --print-url`
    let (code, printed_url, stderr) =
        d.run_spiti(&["open", "/test/my note", "--print-url"], None, None);
    assert_eq!(code, 0, "{printed_url}\n{stderr}");
    let base_url = printed_url.trim();
    assert!(
        base_url.starts_with("spiti://g-") && base_url.ends_with("/test/my%20note"),
        "expected canonical opaque group URL, got: {base_url}"
    );
    let url = format!("{base_url}?disposition=new-tab#heading");
    let out = Command::new(env!("CARGO_BIN_EXE_spiti"))
        .args(["read", &url, "--socket"])
        .arg(&d.socket)
        .env("SPITI_WORKSPACE", "unrelated")
        .output()
        .unwrap();
    assert!(
        out.status.success(),
        "{}",
        String::from_utf8_lossy(&out.stderr)
    );
    let (code, markdown, stderr) = d.run_spiti(&["read", "/test/my note"], None, None);
    assert_eq!(code, 0, "{stderr}");
    assert_eq!(out.stdout, markdown.as_bytes());

    let (code, outline, stderr) = d.run_spiti(&["read", &url, "--json"], None, None);
    assert_eq!(code, 0, "{stderr}");
    assert!(outline.contains("Linked note"));

    let unknown_addr = notes_peer::workspace_url::workspace_address_for_group_id(
        "00000000-0000-0000-0000-000000000000".to_owned(),
    )
    .unwrap();
    let conflict = format!("spiti://{unknown_addr}/test/my%20note");
    let (code, _, stderr) = d.run_spiti(&["read", &conflict], None, None);
    assert_ne!(code, 0, "{stderr}");
    for invalid in [
        "spiti:///test/my%20note",
        "spiti://household/test/my%20note",
        "spiti://household",
        "spiti://household/%FF",
    ] {
        let (code, _, _) = d.run_spiti(&["read", invalid], None, None);
        assert_ne!(code, 0, "{invalid}");
    }
}

#[test]
fn cli_move_projects_companion_assets_at_the_destination() {
    let d = TestDaemon::start();
    let setup = json!({ "original": { "content": "# Original" } });
    let (code, stdout, stderr) = d.run_spiti(&["apply"], Some(&setup.to_string()), None);
    assert_eq!(code, 0, "{stdout}\n{stderr}");

    let image = STANDARD
        .decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRioAAAAASUVORK5CYII=")
        .unwrap();
    let input_file = d._tmp.path().join("photo.png");
    std::fs::write(&input_file, &image).unwrap();
    let (code, stdout, stderr) = d.run_spiti(
        &[
            "attach",
            "/original",
            input_file.to_str().unwrap(),
            "--alt",
            "Label",
        ],
        None,
        None,
    );
    assert_eq!(code, 0, "{stdout}\n{stderr}");

    let original = d.markdown_dir.join("original/label.png");
    let moved = d.markdown_dir.join("renamed/label.png");
    assert_eq!(std::fs::read(&original).unwrap(), image);
    let (code, stdout, stderr) =
        d.run_spiti(&["mv", "/original", "/renamed", "--dry-run"], None, None);
    assert_eq!(code, 0, "{stdout}\n{stderr}");
    assert!(original.is_file());
    assert!(!moved.exists());

    let (code, stdout, stderr) = d.run_spiti(&["mv", "/original", "/renamed"], None, None);
    assert_eq!(code, 0, "{stdout}\n{stderr}");
    assert!(!original.exists());
    assert_eq!(std::fs::read(&moved).unwrap(), image);
    let note = d.read_disk("renamed.md").unwrap();
    assert!(note.contains("![Label](renamed/label.png)"), "{note}");
}

#[test]
fn cli_attach_promotes_checkbox_and_keeps_photo_in_its_linked_note() {
    let d = TestDaemon::start();
    let setup = json!({
        "home/groceries": {
            "content": ["# Groceries", {"checkboxes": "Shopping", "items": ["Evaporated milk"]}]
        }
    });
    let (code, stdout, stderr) = d.run_spiti(&["apply"], Some(&setup.to_string()), None);
    assert_eq!(code, 0, "{stdout}\n{stderr}");

    let image = STANDARD
        .decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRioAAAAASUVORK5CYII=")
        .unwrap();
    let input_file = d._tmp.path().join("photo.png");
    std::fs::write(&input_file, &image).unwrap();
    let incomplete = d._tmp.path().join("incomplete.png");
    std::fs::write(&incomplete, &image[..8]).unwrap();
    let (code, stdout, stderr) = d.run_spiti(
        &[
            "attach",
            "/home/groceries/shopping/evaporated-milk",
            incomplete.to_str().unwrap(),
            "--alt",
            "Product label",
        ],
        None,
        None,
    );
    assert_ne!(code, 0, "{stdout}\n{stderr}");
    assert!(d.read_disk("home/groceries/evaporated-milk.md").is_none());

    let args = [
        "attach",
        "/home/groceries/shopping/evaporated-milk",
        input_file.to_str().unwrap(),
        "--alt",
        "Product label [front]",
    ];
    let (code, stdout, stderr) = d.run_spiti(&args, None, Some("telegram-photo"));
    assert_eq!(code, 0, "{stdout}\n{stderr}");

    let list = d.read_disk("home/groceries.md").unwrap();
    assert!(
        list.contains("- [ ] [groceries/evaporated-milk.md]"),
        "{list}"
    );
    assert!(!list.contains("!["), "{list}");
    let target = "home/groceries/evaporated-milk.md";
    let child = d.read_disk(target).unwrap();
    let asset = "home/groceries/evaporated-milk/product-label-front.png";
    let image_ref = "![Product label (front)](evaporated-milk/product-label-front.png)";
    assert!(child.contains(image_ref), "{child}");
    assert_eq!(std::fs::read(d.markdown_dir.join(asset)).unwrap(), image);
    assert!(
        d.note_change_session_ids(target)
            .contains(&Some("telegram-photo".into()))
    );

    let (code, stdout, stderr) = d.run_spiti(&args, None, None);
    assert_eq!(code, 0, "{stdout}\n{stderr}");
    assert_eq!(d.read_disk(target).unwrap().matches(image_ref).count(), 1);
    let mut missing = args;
    missing[1] = "/home/groceries/typo";
    let (code, stdout, stderr) = d.run_spiti(&missing, None, None);
    assert_ne!(code, 0, "{stdout}\n{stderr}");
    assert!(d.read_disk("home/groceries/typo.md").is_none());
}

#[test]
fn groceries_three_level_create_promote_check_delete_and_zero_hashes() {
    let d = TestDaemon::start();

    // 1. Create 3-level groceries hierarchy in one atomic call.
    let create_payload = json!({
        "groceries": {
            "content": [
                "# Groceries",
                {
                    "checkboxes": "Things to buy",
                    "items": [
                        "Buy milk",
                        { "title": "Buy cheese", "properties": { "assigned-to": "eleni" } },
                        {
                            "title": "Buy olive oil",
                            "properties": { "short-description": "Bulk order from Greece" },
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
        &["apply"],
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
        cheese_md.starts_with("---\nassigned-to: eleni\nchecked: false\n---\n\n# Buy cheese\n"),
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
    assert_eq!(read_json["path"], "/groceries");
    assert_eq!(read_json["title"], "Groceries");
    let items = read_json["content"][0]["items"].as_array().unwrap();
    assert_eq!(items.len(), 3);
    assert_eq!(items[1]["properties"]["assigned-to"], "eleni");
    assert_eq!(
        items[2]["properties"]["short-description"],
        "Bulk order from Greece"
    );
    assert!(
        items[2].get("content").is_none(),
        "default read should be shallow"
    );

    // 3. Promote grandchild `identify-distributors` with notes + properties + checked: true.
    let promote_payload = json!({
        "groceries/buy-olive-oil/steps/identify-distributors": {
            "checked": true,
            "properties": { "short-description": "Shortlist of 3 Kalamata farms" },
            "content": "# Identify distributors\n\n## Candidates\n- Farm A (ships to EU)\n- Farm B (minimum 10L)"
        }
    });
    let (code, stdout, stderr) = d.run_spiti(
        &["apply"],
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
    let (code, stdout, stderr) =
        d.run_spiti(&["apply"], Some(&patch_payload.to_string()), Some("sess-1"));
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
            "content": [
                "# Errands",
                {
                    "checkboxes": "Today",
                    "items": ["Buy milk", "Buy cheese", "Buy bread"]
                }
            ]
        }
    });
    assert_eq!(
        d.run_spiti(&["apply"], Some(&init.to_string()), Some("s1"))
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
            &["apply", "--force", "skip-read-check"],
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
    let (code, stdout, stderr) = d.run_spiti(&["apply"], Some(&agent_ops.to_string()), Some("s1"));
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
        d.run_spiti(&["apply"], Some(&dup.to_string()), Some("s1"))
            .0,
        0
    );
    let ambig = json!({ "errands/today/call-back": { "delete": true } });
    let (code, stdout, _) = d.run_spiti(&["apply"], Some(&ambig.to_string()), Some("s1"));
    assert_eq!(code, 3, "expected exit 3 on ambiguous duplicate: {stdout}");
    assert!(stdout.contains("\"ambiguous\""), "got: {stdout}");
}

#[test]
fn atomic_tree_rollback_and_session_baseline_survives_daemon_restart() {
    let mut d = TestDaemon::start();

    // Create a note first.
    let existing_child = json!({
        "proj/secret": {
            "content": "# Secret\n\nDo not touch."
        }
    });
    assert_eq!(
        d.run_spiti(&["apply"], Some(&existing_child.to_string()), Some("s1"))
            .0,
        0
    );

    // Attempt a multi-note batch creating `proj/ok` AND a conflicting replace on `proj/secret`:
    // the entire batch must abort atomically so `proj/ok` is NOT created!
    let mixed = json!({
        "proj/ok": { "content": "# OK\n\nShould be rolled back." },
        "proj/secret": { "replace": { "old": "Text that does not exist.", "new": "Hacked." } }
    });
    let (code, stdout, _) = d.run_spiti(&["apply"], Some(&mixed.to_string()), Some("s1"));
    assert_eq!(code, 3, "expected exit 3 on replace conflict: {stdout}");
    assert!(stdout.contains("\"conflict\""), "got: {stdout}");
    assert!(
        d.read_disk("proj/ok.md").is_none(),
        "atomic rollback failed: orphan proj/ok.md created"
    );

    // Test SQLite session baseline survival across daemon restart.
    let create_note = json!({ "doc": { "content": "# Doc\n\nVersion 1." } });
    assert_eq!(
        d.run_spiti(&["apply"], Some(&create_note.to_string()), Some("s1"))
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
    let (code, stdout, stderr) =
        d.run_spiti(&["apply"], Some(&overwrite_ok.to_string()), Some("s1"));
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");

    // Another session `s2` modifies `doc` with `--force`.
    let other_edit = json!({ "doc": { "content": "Human edit." } });
    assert_eq!(
        d.run_spiti(
            &["apply", "--force", "skip-read-check"],
            Some(&other_edit.to_string()),
            Some("s2")
        )
        .0,
        0
    );

    // `s1` tries to overwrite `doc` without re-reading -> conflict!
    let stale_overwrite = json!({ "doc": { "content": "Stale overwrite." } });
    let (code, stdout, _) = d.run_spiti(&["apply"], Some(&stale_overwrite.to_string()), Some("s1"));
    assert_eq!(code, 3, "expected conflict on stale overwrite: {stdout}");
    assert!(stdout.contains("\"conflict\""), "got: {stdout}");
    assert!(d.read_disk("doc.md").unwrap().contains("Human edit."));
}

#[test]
fn cli_shorthand_and_global_flag_isolation_and_unreconciled_disk_conflict() {
    let d = TestDaemon::start();
    let init = json!({
        "list": {
            "content": ["# List", { "checkboxes": "Items", "items": ["Alpha"] }]
        }
    });
    assert_eq!(
        d.run_spiti(&["apply"], Some(&init.to_string()), Some("s1"))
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

    // 1. Seed solo README files via storage (external/pre-existing workspace) + logical creations.
    let peer = notes_peer::LocalNotes::open(
        d.state_dir
            .join("groups")
            .join(&d.group_id)
            .join("workspace.sqlite")
            .to_string_lossy()
            .into_owned(),
    )
    .unwrap();
    peer.save_note("home.md".into(), "# Home\n".into()).unwrap();
    peer.save_note(
        "projects/spiti/README.md".into(),
        "---\nstatus: active\n---\n# Spiti\n\n## Tasks\n- [ ] Hide README in CLI\n".into(),
    )
    .unwrap();

    // Creating a new note under `/projects/spiti/plans/unified` stores `.md` directly.
    let seed = json!({
        "/projects/spiti/plans/unified": {
            "properties": { "status": "in-progress" },
            "content": "# Unified logical paths\n\nOne logical path model."
        }
    });
    let (code, stdout, stderr) = d.run_spiti(&["apply"], Some(&seed.to_string()), Some("s-readme"));
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");
    assert!(d.read_disk("projects/spiti/plans/unified.md").is_some());

    // 2. `spiti list` emits canonical /-prefixed logical paths with zero .md or hidden README.md.
    let (code, list_plain, stderr) = d.run_spiti(&["ls"], None, None);
    assert_eq!(code, 0, "stderr: {stderr}");
    let lines: Vec<&str> = list_plain.lines().collect();
    assert_eq!(
        lines,
        vec!["/home", "/projects/spiti", "/projects/spiti/plans/unified",]
    );

    // 3. Solo `projects/spiti/README.md` resolves as `/projects/spiti`; `.md` & `README.md` fail with hints.
    let (code, out, stderr) = d.run_spiti(
        &["read", "/projects/spiti", "--json"],
        None,
        Some("s-readme"),
    );
    assert_eq!(code, 0, "stderr={stderr}");
    let parsed: Value = serde_json::from_str(&out).unwrap();
    assert_eq!(parsed["path"], "/projects/spiti");
    assert_eq!(parsed["title"], "Spiti");

    let (code, _, err_md) = d.run_spiti(&["read", "/projects/spiti/README.md"], None, None);
    assert_ne!(code, 0);
    assert!(
        err_md.contains("/projects/spiti"),
        "expected hint: {err_md}"
    );

    let (code, _, err_plan_md) =
        d.run_spiti(&["read", "/projects/spiti/plans/unified.md"], None, None);
    assert_ne!(code, 0);
    assert!(
        err_plan_md.contains("/projects/spiti/plans/unified"),
        "expected hint: {err_plan_md}"
    );

    // 4. Creating `/projects/spiti/plans` (even though `plans/` already has children) creates `plans.md` (NOT `plans/README.md`).
    let plans_patch = json!({
        "/projects/spiti/plans": {
            "content": "# Plans\n\nDirect .md creation."
        }
    });
    let (code, plans_out, stderr) =
        d.run_spiti(&["apply"], Some(&plans_patch.to_string()), Some("s-readme"));
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {plans_out}");
    assert!(d.read_disk("projects/spiti/plans.md").is_some());
    assert!(d.read_disk("projects/spiti/plans/README.md").is_none());

    // 5. Creating a literal `.md` note requires `--force accept-md-extension` (CLI or JSON `force` array).
    let (code, blocked_md, _) = d.run_spiti(
        &["edit", "/projects/workout.md", "--content-file", "-"],
        Some("# Workout\n"),
        Some("s-readme"),
    );
    assert_eq!(code, 3, "expected blocked create for .md: {blocked_md}");
    assert!(
        blocked_md.contains("accept-md-extension"),
        "got: {blocked_md}"
    );

    let (code, forced_md, stderr) = d.run_spiti(
        &[
            "edit",
            "/projects/workout.md",
            "--content-file",
            "-",
            "--force",
            "accept-md-extension",
        ],
        Some("# Workout\n"),
        Some("s-readme"),
    );
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {forced_md}");
    assert!(d.read_disk("projects/workout.md.md").is_some());
    let (code, read_workout, _) =
        d.run_spiti(&["read", "/projects/workout.md", "--json"], None, None);
    assert_eq!(code, 0);
    let read_workout_json: Value = serde_json::from_str(&read_workout).unwrap();
    assert_eq!(read_workout_json["path"], "/projects/workout.md");

    // JSON per-patch `"force": ["accept-md-extension"]` works and does NOT leak into frontmatter.
    let json_forced = json!({
        "/projects/notes.md": {
            "content": "# Notes.md",
            "force": ["accept-md-extension"]
        }
    });
    let (code, jf_out, stderr) =
        d.run_spiti(&["apply"], Some(&json_forced.to_string()), Some("s-readme"));
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {jf_out}");
    let notes_md_disk = d.read_disk("projects/notes.md.md").unwrap();
    assert!(
        !notes_md_disk.contains("force:"),
        "force leaked into frontmatter: {notes_md_disk}"
    );

    // 6. Coexisting `dup.md` and `dup/README.md` resolve cleanly as `/dup` and `/dup/README` (never ambiguous).
    peer.save_note("dup.md".into(), "# Dup File\n".into())
        .unwrap();
    peer.save_note("dup/README.md".into(), "# Dup Readme\n".into())
        .unwrap();
    let (code, read_dup, stderr) = d.run_spiti(&["read", "/dup", "--json"], None, None);
    assert_eq!(code, 0, "stderr: {stderr}");
    assert_eq!(
        serde_json::from_str::<Value>(&read_dup).unwrap()["title"],
        "Dup File"
    );
    let (code, read_dup_readme, stderr) =
        d.run_spiti(&["read", "/dup/README", "--json"], None, None);
    assert_eq!(code, 0, "stderr: {stderr}");
    let dup_readme_json: Value = serde_json::from_str(&read_dup_readme).unwrap();
    assert_eq!(dup_readme_json["path"], "/dup/README");
    assert_eq!(dup_readme_json["title"], "Dup Readme");

    // 7. Bare `--force` is rejected with scoped edit/apply force options.
    let (code, _, bare_err) = d.run_spiti(&["apply", "--force"], None, Some("s-readme"));
    assert_eq!(code, 2);
    assert!(bare_err.contains("skip-read-check"), "got: {bare_err}");
    assert!(
        !bare_err.contains("ignore-hook-filter"),
        "apply should not advertise hook force options: {bare_err}"
    );
}

#[test]
fn fallback_session_baseline_preserves_optimistic_concurrency_and_exact_attribution() {
    let mut d = TestDaemon::start();

    // Seed a note using an explicit session.
    let seed = json!({ "plan": { "content": "# Plan\n\nInitial draft." } });
    assert_eq!(
        d.run_spiti(&["apply"], Some(&seed.to_string()), Some("seed-1"))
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
        d.run_spiti_with_env(&["apply"], Some(&edit_a1.to_string()), agy_a);
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");

    // Follow-up overwrite by Agent A succeeds without re-reading because baseline advanced.
    let edit_a2 = json!({ "plan": { "content": "Second revision by agent A." } });
    let (code, stdout, stderr) =
        d.run_spiti_with_env(&["apply"], Some(&edit_a2.to_string()), agy_a);
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");

    // Sibling Agent B has NOT read `plan`: must NOT inherit Agent A's baseline via leaked PI_SESSION_ID!
    let edit_b_unseen = json!({ "plan": { "content": "Unseen overwrite by agent B." } });
    let (code, stdout, _) =
        d.run_spiti_with_env(&["apply"], Some(&edit_b_unseen.to_string()), agy_b);
    assert_eq!(code, 3, "expected conflict for unread sibling B: {stdout}");
    assert!(stdout.contains("\"conflict\""), "got: {stdout}");

    // Agent B reads `plan`, then Agent A writes concurrently -> Agent B's stale overwrite conflicts!
    assert_eq!(d.run_spiti_with_env(&["read", "plan"], None, agy_b).0, 0);
    let edit_a3 = json!({ "plan": { "content": "Concurrent revision by agent A." } });
    assert_eq!(
        d.run_spiti_with_env(&["apply"], Some(&edit_a3.to_string()), agy_a)
            .0,
        0
    );
    let edit_b_stale = json!({ "plan": { "content": "Stale revision by agent B." } });
    let (code, stdout, _) =
        d.run_spiti_with_env(&["apply"], Some(&edit_b_stale.to_string()), agy_b);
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
        d.run_spiti_with_env(&["apply"], Some(&edit_b_ok.to_string()), agy_b);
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
    let (code, stdout, stderr) =
        d.run_spiti_with_env(&["apply"], Some(&edit_claude.to_string()), claude_mosaico);
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");
    let session_ids = d.note_change_session_ids("plan.md");
    assert_eq!(
        session_ids.first().and_then(|s| s.as_deref()),
        Some("mosaico-pty-claude-77"),
        "changes: {session_ids:?}"
    );

    // 3. Human interactive terminal (`TERM_SESSION_ID`) gets read-baseline optimistic concurrency
    //    WITHOUT being misattributed as an agent (`agent_session_id == None`).
    let human_note = json!({ "human": { "content": "# Human\n\nV1." } });
    let term_1: &[(&str, &str)] = &[("TERM_SESSION_ID", "w0t0p0:tab-1")];
    let term_2: &[(&str, &str)] = &[("TERM_SESSION_ID", "w0t0p0:tab-2")];
    assert_eq!(
        d.run_spiti_with_env(&["apply"], Some(&human_note.to_string()), term_1)
            .0,
        0
    );
    // Same terminal tab can read + overwrite without `--force`.
    assert_eq!(d.run_spiti_with_env(&["read", "human"], None, term_1).0, 0);
    let human_v2 = json!({ "human": { "content": "V2 from tab 1." } });
    let (code, stdout, stderr) =
        d.run_spiti_with_env(&["apply"], Some(&human_v2.to_string()), term_1);
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");
    // Another terminal tab cannot overwrite without reading first.
    let human_tab2 = json!({ "human": { "content": "Unread tab 2." } });
    let (code, stdout, _) = d.run_spiti_with_env(&["apply"], Some(&human_tab2.to_string()), term_2);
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
    let (code, stdout, _) =
        d.run_spiti_with_env(&["apply"], Some(&tmux2_overwrite.to_string()), tmux_2);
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
        d.run_spiti_with_env(&["apply"], Some(&bare_overwrite.to_string()), bare);
    assert_eq!(code, 3, "bare env must still require --force: {stdout}");
    assert!(
        stdout.contains("session identity"),
        "expected helpful session identity error: {stdout}"
    );
    // With `--force`, bare env succeeds with `agent_session_id == None`.
    let (code, stdout, stderr) = d.run_spiti_with_env(
        &["apply", "--force", "skip-read-check"],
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
    let (code, stdout, _) =
        d.run_spiti_with_env(&["apply"], Some(&bare_overwrite.to_string()), conflicting);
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

#[test]
fn item_patch_add_baseline_and_disk_delete_projection_regressions() {
    let d = TestDaemon::start();

    // 1. Seed a note with an inline item.
    let seed = json!({
        "tasks": {
            "content": [
                "# Tasks",
                { "checkboxes": "Todo", "items": ["Pack bags", "Book flights"] }
            ]
        }
    });
    let (code, stdout, stderr) = d.run_spiti(&["apply"], Some(&seed.to_string()), Some("s1"));
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");

    // 2. Inline item promotion with `replace` must fail cleanly (no body yet) and report the item path.
    let (code, stdout, _) = d.run_spiti(
        &["edit", "tasks/todo/book-flights", "--replace", "old", "new"],
        None,
        Some("s1"),
    );
    assert_eq!(
        code, 3,
        "replace on inline item must fail cleanly: {stdout}"
    );
    let parsed: serde_json::Value = serde_json::from_str(&stdout).unwrap();
    assert_eq!(parsed["results"][0]["status"], "conflict");
    assert_eq!(parsed["results"][0]["path"], "/tasks/todo/book-flights");

    // 3. Inline item promotion with `--add` promotes to a child note and appends the item.
    let (code, stdout, stderr) = d.run_spiti(
        &["edit", "tasks/todo/pack-bags", "--add", "Passport"],
        None,
        Some("s1"),
    );
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");
    let child_text = d
        .read_disk("tasks/pack-bags.md")
        .expect("inline item should promote to tasks/pack-bags.md");
    assert!(
        child_text.contains("- [ ] Passport"),
        "promoted child should contain added item: {child_text}"
    );

    // 4. Linked child item `--add` appends to the existing linked child note.
    let (code, stdout, stderr) = d.run_spiti(
        &["edit", "tasks/todo/pack-bags", "--add", "Charger"],
        None,
        Some("s1"),
    );
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");
    let child_text = d.read_disk("tasks/pack-bags.md").unwrap();
    assert!(
        child_text.contains("- [ ] Passport") && child_text.contains("- [ ] Charger"),
        "linked child should contain both items: {child_text}"
    );

    // 5. Linked child `content` overwrite must enforce session read baseline for a new session.
    let overwrite_child = json!({
        "tasks/todo/pack-bags": { "content": "Overwritten without reading." }
    });
    let (code, stdout, _) = d.run_spiti(
        &["apply"],
        Some(&overwrite_child.to_string()),
        Some("s-unread"),
    );
    assert_eq!(
        code, 3,
        "unread linked-child content overwrite must conflict: {stdout}"
    );
    assert!(stdout.contains("\"conflict\""), "got: {stdout}");

    // 6. Deleting a managed file on disk before reconciliation must block edit with conflict.
    let disk_path = d.markdown_dir.join("tasks/pack-bags.md");
    std::fs::remove_file(&disk_path).expect("remove projected markdown file");
    let (code, stdout, _) = d.run_spiti(
        &["edit", "tasks/pack-bags", "--prop", "status=done"],
        None,
        Some("s1"),
    );
    assert_eq!(
        code, 3,
        "edit against disk-deleted managed file must conflict: {stdout}"
    );
    assert!(stdout.contains("\"conflict\""), "got: {stdout}");

    // 7. Combining `content` + `add` on ExistingNote, linked-child Item, and CreateNote must keep `add`.
    let create_both = json!({
        "standalone": {
            "content": "# Standalone\n\nInitial intro.",
            "add": ["First step"]
        }
    });
    let (code, stdout, stderr) =
        d.run_spiti(&["apply"], Some(&create_both.to_string()), Some("s1"));
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");
    let standalone = d.read_disk("standalone.md").unwrap();
    assert!(
        standalone.contains("Initial intro.") && standalone.contains("- [ ] First step"),
        "CreateNote with content+add lost add: {standalone}"
    );

    assert_eq!(
        d.run_spiti(&["read", "standalone", "--json"], None, Some("s1"))
            .0,
        0
    );
    let overwrite_both = json!({
        "standalone": {
            "content": "Updated intro.",
            "add": ["Second step"]
        }
    });
    let (code, stdout, stderr) =
        d.run_spiti(&["apply"], Some(&overwrite_both.to_string()), Some("s1"));
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");
    let standalone = d.read_disk("standalone.md").unwrap();
    assert!(
        standalone.contains("Updated intro.") && standalone.contains("- [ ] Second step"),
        "ExistingNote with content+add lost add: {standalone}"
    );

    // 8. Linked child with missing companion file must allow `content` creation without impossible read baseline.
    let broken_parent = json!({
        "links": {
            "content": "# Links\n\n- [ ] [links/ghost.md]"
        }
    });
    let (code, stdout, stderr) =
        d.run_spiti(&["apply"], Some(&broken_parent.to_string()), Some("s1"));
    assert_eq!(code, 0, "stderr: {stderr}, stdout: {stdout}");
    let populate_ghost = json!({
        "links/ghost": {
            "content": "Materialized companion.",
            "add": ["Ghost step"]
        }
    });
    let (code, stdout, stderr) =
        d.run_spiti(&["apply"], Some(&populate_ghost.to_string()), Some("s1"));
    assert_eq!(
        code, 0,
        "populating missing companion file must succeed: stderr={stderr}, stdout={stdout}"
    );
    let ghost = d.read_disk("links/ghost.md").unwrap();
    assert!(
        ghost.contains("Materialized companion.") && ghost.contains("- [ ] Ghost step"),
        "populated companion missing content or add: {ghost}"
    );

    // 9. Creating a note over an unreconciled disk file must conflict before committing to SQLite.
    std::fs::write(d.markdown_dir.join("unreconciled.md"), "# External draft\n").unwrap();
    let create_conflict = json!({
        "unreconciled": {
            "content": "# CLI Draft\n\nShould not overwrite unreconciled disk file."
        }
    });
    let (code, stdout, _) = d.run_spiti(&["apply"], Some(&create_conflict.to_string()), Some("s1"));
    assert_eq!(
        code, 3,
        "create over unreconciled disk file must conflict: {stdout}"
    );
    assert!(stdout.contains("\"conflict\""), "got: {stdout}");
    assert_eq!(
        d.read_disk("unreconciled.md").as_deref(),
        Some("# External draft\n")
    );
}

#[test]
fn cli_mv_preserves_content_rewrites_links_and_moves_children() {
    let d = TestDaemon::start();

    let setup = json!({
        "projects/spiti/work": {
            "content": "# Work\n\n## Active\n\n- [ ] [Templates](work/item-2.md)\n- [ ] Keep me\n"
        },
        "projects/spiti/work/item-2": {
            "properties": { "planned_at": "2026-12-16T12:16:08Z" },
            "content": "# Templates\n\nIdea body with ![shot](img.png) and [child](item-2/detail.md).\n\n```md\n[code](item-2.md)\n```"
        },
        "projects/spiti/work/item-2/detail": {
            "content": "# Detail\n\nBack to [parent](../item-2.md)."
        },
        "projects/spiti/ideas": {
            "content": "# Ideas\n\n- [Existing](ideas/existing.md)\n"
        },
        "projects/spiti/ideas/existing": {
            "content": "# Existing\n"
        },
        "projects/spiti/overview": {
            "content": "# Overview\n\nSee [Templates](work/item-2.md), [[work/item-2|T]], and `/projects/spiti/work/item-2` inline vs [root](/projects/spiti/work/item-2)."
        }
    });
    let (code, stdout, stderr) = d.run_spiti(&["apply"], Some(&setup.to_string()), Some("s1"));
    assert_eq!(code, 0, "setup failed: stderr={stderr}, stdout={stdout}");

    // 1. Dry-run previews move + rewritten links without mutating disk.
    let (code, stdout, stderr) = d.run_spiti(
        &[
            "mv",
            "/projects/spiti/work/item-2",
            "/projects/spiti/ideas/templates",
            "--dry-run",
        ],
        None,
        Some("s2"),
    );
    assert_eq!(
        code, 0,
        "dry-run mv failed: stderr={stderr}, stdout={stdout}"
    );
    let dry: Value = serde_json::from_str(&stdout).unwrap();
    assert_eq!(dry["dry_run"], true);
    assert_eq!(dry["moved"].as_array().unwrap().len(), 2);
    assert!(d.read_disk("projects/spiti/work/item-2.md").is_some());
    assert!(d.read_disk("projects/spiti/ideas/templates.md").is_none());

    // 2. Real move (note: session "s2" never called `spiti read` on item-2 — pure mv needs no baseline!).
    let (code, stdout, stderr) = d.run_spiti(
        &[
            "mv",
            "/projects/spiti/work/item-2",
            "/projects/spiti/ideas/templates",
        ],
        None,
        Some("s2"),
    );
    assert_eq!(code, 0, "mv failed: stderr={stderr}, stdout={stdout}");
    let res: Value = serde_json::from_str(&stdout).unwrap();
    assert_eq!(res["ok"], true);
    assert_eq!(res["dry_run"], false);
    assert_eq!(res["moved"][0]["from"], "/projects/spiti/work/item-2");
    assert_eq!(res["moved"][0]["to"], "/projects/spiti/ideas/templates");
    assert_eq!(
        res["moved"][1]["from"],
        "/projects/spiti/work/item-2/detail"
    );
    assert_eq!(
        res["moved"][1]["to"],
        "/projects/spiti/ideas/templates/detail"
    );

    // Old files deleted, new files created with exact frontmatter and rewritten relative links.
    assert!(d.read_disk("projects/spiti/work/item-2.md").is_none());
    assert!(
        d.read_disk("projects/spiti/work/item-2/detail.md")
            .is_none()
    );
    let moved_md = d.read_disk("projects/spiti/ideas/templates.md").unwrap();
    assert!(
        moved_md.contains("planned_at: 2026-12-16T12:16:08Z"),
        "frontmatter lost: {moved_md}"
    );
    assert!(
        moved_md.contains("![shot](../work/img.png)"),
        "asset link not re-relativized: {moved_md}"
    );
    assert!(
        moved_md.contains("[child](templates/detail.md)"),
        "child link not rewritten: {moved_md}"
    );
    assert!(
        moved_md.contains("```md\n[code](item-2.md)\n```"),
        "fenced code altered: {moved_md}"
    );

    let moved_child = d
        .read_disk("projects/spiti/ideas/templates/detail.md")
        .unwrap();
    assert!(
        moved_child.contains("[parent](../templates.md)"),
        "child back-link not rewritten: {moved_child}"
    );

    // Parent list links are rewritten in place rather than mutated (list edits stay in `spiti edit`).
    let work_md = d.read_disk("projects/spiti/work.md").unwrap();
    assert!(
        work_md.contains("- [ ] [Templates](ideas/templates.md)"),
        "work link not rewritten: {work_md}"
    );
    assert!(
        work_md.contains("- [ ] Keep me"),
        "sibling item lost: {work_md}"
    );
    let ideas_md = d.read_disk("projects/spiti/ideas.md").unwrap();
    assert!(
        !ideas_md.contains("templates.md"),
        "mv should not mutate unrelated parent lists: {ideas_md}"
    );

    // Unrelated note backlinks rewritten (markdown, wikilink, root-relative) while inline code untouched.
    let overview_md = d.read_disk("projects/spiti/overview.md").unwrap();
    assert!(
        overview_md.contains("[Templates](ideas/templates.md)"),
        "md link: {overview_md}"
    );
    assert!(
        overview_md.contains("[[ideas/templates|T]]"),
        "wikilink: {overview_md}"
    );
    assert!(
        overview_md.contains("`/projects/spiti/work/item-2`"),
        "inline code altered: {overview_md}"
    );
    assert!(
        overview_md.contains("[root](/projects/spiti/ideas/templates)"),
        "root link: {overview_md}"
    );

    // 3. Case-only rename works safely on case-insensitive APFS without deleting the file.
    let (code, stdout, stderr) = d.run_spiti(
        &[
            "mv",
            "/projects/spiti/ideas/templates",
            "/projects/spiti/ideas/Templates",
        ],
        None,
        Some("s2"),
    );
    assert_eq!(
        code, 0,
        "case-only mv failed: stderr={stderr}, stdout={stdout}"
    );
    let case_md = d.read_disk("projects/spiti/ideas/Templates.md").unwrap();
    assert!(
        case_md.contains("planned_at: 2026-12-16T12:16:08Z"),
        "case-only rename lost content: {case_md}"
    );

    // 4. Guardrails: moving root, moving into own subtree, moving onto existing destination, .md destination.
    let (code, stdout, _) = d.run_spiti(&["mv", "/", "/elsewhere"], None, Some("s2"));
    assert_eq!(code, 3, "moving root must block: {stdout}");
    let (code, stdout, _) = d.run_spiti(
        &[
            "mv",
            "/projects/spiti/ideas/Templates",
            "/projects/spiti/ideas/Templates/sub",
        ],
        None,
        Some("s2"),
    );
    assert_eq!(code, 3, "moving into own subtree must block: {stdout}");
    let (code, stdout, _) = d.run_spiti(
        &[
            "mv",
            "/projects/spiti/ideas/Templates",
            "/projects/spiti/overview",
        ],
        None,
        Some("s2"),
    );
    assert_eq!(code, 3, "moving onto existing note must block: {stdout}");
    let (code, stdout, _) = d.run_spiti(
        &[
            "mv",
            "/projects/spiti/ideas/Templates",
            "/projects/spiti/ideas/final.md",
        ],
        None,
        Some("s2"),
    );
    assert_eq!(
        code, 3,
        ".md destination must block without --force: {stdout}"
    );
}

#[test]
fn edit_json_move_to_combines_edits_and_move_atomically() {
    let d = TestDaemon::start();
    let setup = json!({
        "work/cm": {
            "content": "Allow hiding paths like /Views."
        },
        "work/index": {
            "content": "# Work\n\n- [Cm](cm.md)\n"
        }
    });
    let (code, stdout, stderr) = d.run_spiti(&["apply"], Some(&setup.to_string()), Some("s1"));
    assert_eq!(code, 0, "setup failed: stderr={stderr}, stdout={stdout}");

    // Combine content + frontmatter property + move_to in a single atomic transaction.
    let batch = json!({
        "work/cm": {
            "content": "# Hidden Paths\n\nAllow hiding paths like /Views.",
            "properties": { "short-description": "Hide paths from Quick Open and sidebar" },
            "move_to": "/ideas/hidden-paths"
        }
    });
    let (code, stdout, stderr) = d.run_spiti(
        &["apply", "--force", "skip-read-check"],
        Some(&batch.to_string()),
        Some("s2"),
    );
    assert_eq!(
        code, 0,
        "edit --json move_to failed: stderr={stderr}, stdout={stdout}"
    );
    assert!(d.read_disk("work/cm.md").is_none());
    let dst = d.read_disk("ideas/hidden-paths.md").unwrap();
    assert!(
        dst.contains("short-description: Hide paths from Quick Open and sidebar"),
        "dst: {dst}"
    );
    assert!(dst.contains("# Hidden Paths"), "dst: {dst}");
    assert!(
        dst.contains("Allow hiding paths like /Views."),
        "dst: {dst}"
    );
    let idx = d.read_disk("work/index.md").unwrap();
    assert!(
        idx.contains("- [Cm](../ideas/hidden-paths.md)"),
        "backlink not rewritten: {idx}"
    );

    // move_to + delete: true must be blocked.
    let bad = json!({
        "ideas/hidden-paths": {
            "delete": true,
            "move_to": "/ideas/other"
        }
    });
    let (code, stdout, _) = d.run_spiti(&["apply"], Some(&bad.to_string()), Some("s2"));
    assert_eq!(code, 3, "move_to + delete must block: {stdout}");
}

#[test]
fn content_rejects_inline_yaml_frontmatter_and_accepts_cli_props() {
    let d = TestDaemon::start();

    // 1. `spiti edit --content-file -` must reject YAML frontmatter inside body content.
    let raw_with_fm = "---\nstatus: done\n---\n\nBody text.\n";
    let (code, _stdout, stderr) = d.run_spiti(
        &["edit", "/work/arch", "--content-file", "-"],
        Some(raw_with_fm),
        Some("s1"),
    );
    assert_ne!(code, 0, "expected frontmatter in --content-file to fail");
    assert!(
        stderr.contains("--prop"),
        "error should direct caller to --prop / --prop-json: {stderr}"
    );
    assert!(
        d.read_disk("work/arch.md").is_none(),
        "rejected edit must not create the note"
    );

    // 2. `spiti apply` must also reject YAML frontmatter inside `"content"`.
    let bad_apply = json!({
        "/work/arch": {
            "content": "---\nstatus: done\n---\n\n# Architecture\n\nBody text."
        }
    });
    let (code, _stdout, stderr) = d.run_spiti(&["apply"], Some(&bad_apply.to_string()), Some("s1"));
    assert_ne!(code, 0, "expected frontmatter in apply content to fail");
    assert!(
        stderr.contains("\"properties\""),
        "error should direct caller to properties object: {stderr}"
    );

    // 3. Passing properties via --prop and body Markdown (including `# Title`) via --content-file
    //    succeeds, places YAML frontmatter on line 1, and never duplicates `# Title` on update.
    let (code, stdout, stderr) = d.run_spiti(
        &[
            "edit",
            "/work/arch",
            "--prop",
            "status=done",
            "--prop",
            "owner=pablo",
            "--content-file",
            "-",
        ],
        Some("# Architecture & review\n\n- **What:** Clean body.\n"),
        Some("s1"),
    );
    assert_eq!(
        code, 0,
        "valid --prop + body --content-file failed: stderr={stderr}, stdout={stdout}"
    );
    let saved = d.read_disk("work/arch.md").expect("note should exist");
    assert!(
        saved.starts_with("---\nowner: pablo\nstatus: done\n---\n\n# Architecture & review\n\n- **What:** Clean body.\n"),
        "unexpected rendered note:\n{saved}"
    );

    // Updating the same note via --content-file must NOT duplicate the `# Architecture & review` H1.
    let (code, stdout, stderr) = d.run_spiti(
        &["edit", "/work/arch", "--content-file", "-"],
        Some("# Architecture & review\n\nUpdated body.\n"),
        Some("s1"),
    );
    assert_eq!(code, 0, "stderr={stderr}, stdout={stdout}");
    let updated = d.read_disk("work/arch.md").unwrap();
    assert_eq!(
        updated.matches("# Architecture & review").count(),
        1,
        "must not duplicate H1 on update:\n{updated}"
    );
}

#[test]
fn cli_writes_free_text_template_variable_lists() {
    let read_template_variables = |source| match editor_frontmatter(source) {
        EditorFrontmatter::Parsed {
            template: Some(template),
            ..
        } => template.variables,
        _ => panic!("expected persisted template metadata"),
    };
    let d = TestDaemon::start();
    let (code, _, stderr) = d.run_spiti(
        &[
            "edit",
            "/template",
            "--prop",
            "type=template",
            "--prop-json",
            r#"vars=["topic"]"#,
        ],
        None,
        Some("s1"),
    );
    assert_eq!(code, 0, "{stderr}");
    let variables = read_template_variables(d.read_disk("template.md").unwrap());
    assert_eq!(variables.len(), 1);
    assert_eq!(variables[0].name, "topic");

    let changes = json!({
        "/template": {
            "properties": {
                "vars": [{"name": "topic", "label": "Meeting topic", "default": "Planning"}]
            }
        }
    });
    let (code, _, stderr) = d.run_spiti(&["apply"], Some(&changes.to_string()), Some("s1"));
    assert_eq!(code, 0, "{stderr}");
    let variables = read_template_variables(d.read_disk("template.md").unwrap());
    assert_eq!(variables[0].label.as_deref(), Some("Meeting topic"));
    assert_eq!(variables[0].default_value.as_deref(), Some("Planning"));

    let (code, _, stderr) = d.run_spiti(&["read", "/template"], None, Some("s1"));
    assert_eq!(code, 0, "{stderr}");
    let (code, _, stderr) = d.run_spiti(
        &["edit", "/template", "--content-file", "-"],
        Some("# {{topic}}\n\nPlanning notes."),
        Some("s1"),
    );
    assert_eq!(code, 0, "{stderr}");
    let saved = d.read_disk("template.md").unwrap();
    assert!(saved.ends_with("Planning notes.\n"));
    assert_eq!(read_template_variables(saved), variables);
}

#[test]
fn cli_interrogate_hardening_regression_suite() {
    let d = TestDaemon::start();

    // F1: Nested `NodePatch.properties` ensures `--prop-json delete=true` and `--prop move_to=/x`
    //     set ordinary frontmatter properties and NEVER hijack destructive patch verbs.
    let (code, _, stderr) = d.run_spiti(
        &["edit", "/f1", "--content-file", "-"],
        Some("# Keep\n\nOriginal body.\n"),
        Some("s1"),
    );
    assert_eq!(code, 0, "{stderr}");
    let (code, _, stderr) = d.run_spiti(
        &[
            "edit",
            "/f1",
            "--prop-json",
            "delete=true",
            "--prop",
            "move_to=/other",
        ],
        None,
        Some("s1"),
    );
    assert_eq!(code, 0, "{stderr}");
    let f1 = d
        .read_disk("f1.md")
        .expect("/f1 must still exist (not deleted or moved)");
    assert!(f1.contains("delete: true"), "{f1}");
    assert!(f1.contains("move_to: /other"), "{f1}");
    assert!(f1.contains("Original body."), "{f1}");
    assert!(d.read_disk("other.md").is_none());

    // `spiti apply` rejects unknown top-level keys (`title`, flattened `status`).
    let bad_top_level = json!({ "/bad": { "title": "Nope", "status": "done" } });
    let (code, _, stderr) = d.run_spiti(&["apply"], Some(&bad_top_level.to_string()), Some("s1"));
    assert_ne!(
        code, 0,
        "flattened property or removed title must be rejected"
    );
    assert!(stderr.contains("unknown field"), "{stderr}");

    // F3: case-insensitive property update & unset with --content-file must not duplicate keys.
    let (code, _, stderr) = d.run_spiti(
        &[
            "edit",
            "/f3",
            "--prop",
            "Status=draft",
            "--content-file",
            "-",
        ],
        Some("# Case\n\nBody 1.\n"),
        Some("s1"),
    );
    assert_eq!(code, 0, "{stderr}");
    let (code, _, stderr) = d.run_spiti(
        &[
            "edit",
            "/f3",
            "--prop",
            "status=done",
            "--content-file",
            "-",
        ],
        Some("# Case\n\nBody 2.\n"),
        Some("s1"),
    );
    assert_eq!(code, 0, "{stderr}");
    let saved = d.read_disk("f3.md").unwrap();
    assert!(
        saved.contains("Status: done") && !saved.contains("\nstatus: "),
        "must update Status in place without duplicate key:\n{saved}"
    );
    let (code, _, stderr) = d.run_spiti(
        &[
            "edit",
            "/f3",
            "--unset-prop",
            "status",
            "--content-file",
            "-",
        ],
        Some("# Case\n\nBody 3.\n"),
        Some("s1"),
    );
    assert_eq!(code, 0, "{stderr}");
    let saved = d.read_disk("f3.md").unwrap();
    assert!(
        !saved.contains("Status:") && !saved.contains("---"),
        "case-insensitive --unset-prop must remove Status:\n{saved}"
    );

    // Duplicate case-colliding keys on creation must fail rather than bricking the note.
    let (code, _, stderr) = d.run_spiti(
        &["edit", "/f3dup", "--prop", "Status=a", "--prop", "status=b"],
        None,
        Some("s1"),
    );
    assert_ne!(code, 0, "duplicate case-colliding props must fail");
    assert!(
        stderr.contains("duplicate frontmatter property key"),
        "{stderr}"
    );

    // F4: ContentInput::Blocks with empty leading block must not bypass frontmatter guard.
    let bad_blocks = json!({
        "/f4": { "content": ["", "---\nstatus: hacked\n---\n\nBody."] }
    });
    let (code, _, stderr) = d.run_spiti(&["apply"], Some(&bad_blocks.to_string()), Some("s1"));
    assert_ne!(
        code, 0,
        "empty leading block must not bypass frontmatter guard"
    );
    assert!(stderr.contains("YAML frontmatter"), "{stderr}");

    // F5: --replace must operate on body only and reject injecting YAML frontmatter.
    let (code, _, stderr) = d.run_spiti(
        &["edit", "/f5", "--prop", "status=ok", "--content-file", "-"],
        Some("# Rep\n\nBody.\n"),
        Some("s1"),
    );
    assert_eq!(code, 0, "{stderr}");
    let (code, stdout, _) = d.run_spiti(
        &["edit", "/f5", "--replace", "status: ok", "status: hacked"],
        None,
        Some("s1"),
    );
    assert_eq!(
        code, 3,
        "--replace must not match frontmatter lines: {stdout}"
    );
    let (code, _, stderr) = d.run_spiti(
        &[
            "edit",
            "/f5",
            "--replace",
            "# Rep",
            "---\nstatus: [broken\n---\n\n# Rep",
        ],
        None,
        Some("s1"),
    );
    assert_ne!(code, 0, "--replace must reject injected frontmatter");
    assert!(stderr.contains("YAML frontmatter"), "{stderr}");

    // F6: legitimate horizontal rule under a `# Heading` or frontmatter must be allowed.
    let (code, _, stderr) = d.run_spiti(
        &["edit", "/f6", "--content-file", "-"],
        Some("# Divider\n\n---\n\nSection after divider.\n"),
        Some("s1"),
    );
    assert_eq!(code, 0, "HR under # Heading must succeed: {stderr}");
    let saved = d.read_disk("f6.md").unwrap();
    assert!(
        saved.contains("# Divider\n\n---\n\nSection after divider."),
        "{saved}"
    );

    // F7: invalid YAML key |pipe must fail; tab + comment value must round-trip cleanly.
    let (code, _, _) = d.run_spiti(&["edit", "/f7", "--prop", "|pipe=val"], None, Some("s1"));
    assert_ne!(code, 0, "invalid YAML key |pipe must fail");
    let (code, _, stderr) = d.run_spiti(
        &["edit", "/f7b", "--prop", "v=alpha\t#secret"],
        None,
        Some("s1"),
    );
    assert_eq!(code, 0, "{stderr}");
    let (code, stdout, stderr) = d.run_spiti(&["read", "/f7b", "--json"], None, Some("s1"));
    assert_eq!(code, 0, "{stderr}");
    let parsed: serde_json::Value = serde_json::from_str(&stdout).unwrap();
    assert_eq!(parsed["properties"]["v"], "alpha\t#secret");

    // F8: section target rejects unsupported --prop with structured conflict (never shadows section).
    let (code, _, stderr) = d.run_spiti(
        &["edit", "/f8s", "--content-file", "-"],
        Some("# Notes\n\n## Tasks\n- [ ] One\n"),
        Some("s1"),
    );
    assert_eq!(code, 0, "{stderr}");
    let (code, stdout, stderr) = d.run_spiti(
        &[
            "edit",
            "/f8s/tasks",
            "--add",
            "Two",
            "--prop",
            "status=done",
        ],
        None,
        Some("s1"),
    );
    assert_ne!(code, 0, "section target must reject --prop");
    assert!(
        stdout.contains("only supports --add or --delete")
            || stderr.contains("only supports --add or --delete"),
        "stdout={stdout} stderr={stderr}"
    );
    let (code, stdout, _) = d.run_spiti(
        &["edit", "/f8s/tasks", "--prop", "status=done"],
        None,
        Some("s1"),
    );
    assert_ne!(code, 0, "note-only patch must not shadow existing section");
    assert!(
        stdout.contains("\"status\": \"conflict\""),
        "expected structured conflict receipt, got stdout={stdout}"
    );
    assert!(
        d.read_disk("f8s/tasks.md").is_none(),
        "must not silently create shadowing note f8s/tasks.md"
    );
}

#[test]
fn edit_add_to_and_apply_add_to_auto_link_parent_and_section_idempotently() {
    let d = TestDaemon::start();

    // Create a parent note with a root bullet list and a named `## Docs` section.
    let (code, stdout, stderr) = d.run_spiti(
        &["edit", "/projects/spiti/work/feat", "--content-file", "-"],
        Some("# Feature\n\n- Overview\n\n## Docs\n\n- Intro\n"),
        Some("s1"),
    );
    assert_eq!(
        code, 0,
        "create parent failed: stdout={stdout} stderr={stderr}"
    );

    // 1. `spiti edit --add-to` targeting the parent note creates the child AND links it canonically.
    let (code, stdout, stderr) = d.run_spiti(
        &[
            "edit",
            "/projects/spiti/work/feat/spec",
            "--content-file",
            "-",
            "--add-to",
            "/projects/spiti/work/feat",
        ],
        Some("# Feature Spec\n\nDetails here.\n"),
        Some("s1"),
    );
    assert_eq!(
        code, 0,
        "edit --add-to parent failed: stdout={stdout} stderr={stderr}"
    );
    let parent_md = d.read_disk("projects/spiti/work/feat.md").unwrap();
    assert_eq!(
        parent_md.matches("- [Feature Spec](feat/spec.md)").count(),
        1,
        "parent should contain canonical relative link:\n{parent_md}"
    );

    // 2. Repeating `--add-to` on the same parent is idempotent (no duplicate link).
    let (code, stdout, stderr) = d.run_spiti(
        &[
            "edit",
            "/projects/spiti/work/feat/spec",
            "--add-to",
            "/projects/spiti/work/feat",
        ],
        None,
        Some("s1"),
    );
    assert_eq!(
        code, 0,
        "repeat --add-to failed: stdout={stdout} stderr={stderr}"
    );
    let parent_md = d.read_disk("projects/spiti/work/feat.md").unwrap();
    assert_eq!(
        parent_md.matches("- [Feature Spec](feat/spec.md)").count(),
        1,
        "repeat --add-to must be idempotent:\n{parent_md}"
    );

    // 3. `spiti edit --add-to` targeting a specific section inserts into that section idempotently.
    let (code, stdout, stderr) = d.run_spiti(
        &[
            "edit",
            "/projects/spiti/work/feat/arch",
            "--content-file",
            "-",
            "--add-to",
            "/projects/spiti/work/feat/docs",
        ],
        Some("# Architecture\n\nSystem design.\n"),
        Some("s1"),
    );
    assert_eq!(
        code, 0,
        "edit --add-to section failed: stdout={stdout} stderr={stderr}"
    );
    let (code, stdout, stderr) = d.run_spiti(
        &[
            "edit",
            "/projects/spiti/work/feat/arch",
            "--add-to",
            "/projects/spiti/work/feat/docs",
        ],
        None,
        Some("s1"),
    );
    assert_eq!(
        code, 0,
        "repeat --add-to section failed: stdout={stdout} stderr={stderr}"
    );
    let parent_md = d.read_disk("projects/spiti/work/feat.md").unwrap();
    assert_eq!(
        parent_md.matches("- [Architecture](feat/arch.md)").count(),
        1,
        "section link must appear once:\n{parent_md}"
    );
    let docs_pos = parent_md.find("## Docs").unwrap();
    let arch_pos = parent_md.find("- [Architecture](feat/arch.md)").unwrap();
    assert!(
        arch_pos > docs_pos,
        "Architecture link must be inserted under ## Docs:\n{parent_md}"
    );

    // 4. `spiti apply` with `add_to` creating child BEFORE parent in the same JSON batch works atomically.
    let batch = json!({
        "/projects/spiti/work/batch/child": {
            "content": "# Batch Child\n",
            "add_to": ["/projects/spiti/work/batch"]
        },
        "/projects/spiti/work/batch": {
            "content": "# Batch Parent\n"
        }
    });
    let (code, stdout, stderr) = d.run_spiti(&["apply"], Some(&batch.to_string()), Some("s1"));
    assert_eq!(
        code, 0,
        "apply add_to batch failed: stdout={stdout} stderr={stderr}"
    );
    let batch_parent = d.read_disk("projects/spiti/work/batch.md").unwrap();
    assert!(
        batch_parent.contains("- [Batch Child](batch/child.md)"),
        "batch parent should link child:\n{batch_parent}"
    );
}

#[test]
fn broken_link_guard_blocks_bad_links_suggests_fix_and_allows_valid_or_forced() {
    let d = TestDaemon::start();

    // Seed parent and child notes.
    let setup = json!({
        "/projects/spiti/work/foo": {
            "content": "# Foo\n"
        },
        "/projects/spiti/work/foo/bar": {
            "content": "# Bar\n"
        }
    });
    let (code, stdout, stderr) = d.run_spiti(&["apply"], Some(&setup.to_string()), Some("s1"));
    assert_eq!(code, 0, "setup failed: stdout={stdout} stderr={stderr}");

    // Read foo first so session baseline passes when overwriting.
    let (code, _, stderr) = d.run_spiti(&["read", "/projects/spiti/work/foo"], None, Some("s1"));
    assert_eq!(code, 0, "read failed: {stderr}");

    // 1. Broken wikilink missing leading `/` is blocked with exit 3, `status: "broken_link"`,
    //    and suggests the exact valid relative Markdown link.
    let (code, stdout, _stderr) = d.run_spiti(
        &["edit", "/projects/spiti/work/foo", "--content-file", "-"],
        Some("# Foo\n\nSee [[projects/spiti/work/foo/bar|Bar]].\n"),
        Some("s1"),
    );
    assert_eq!(code, 3, "broken wikilink must block with exit 3: {stdout}");
    let resp: Value = serde_json::from_str(&stdout).unwrap();
    assert_eq!(resp["results"][0]["status"], "broken_link");
    let msg = resp["results"][0]["message"].as_str().unwrap();
    assert!(
        msg.contains("projects/spiti/work/foo/bar"),
        "message must name broken target: {msg}"
    );
    assert!(
        msg.contains("did you mean '[Bar](foo/bar.md)'?"),
        "message must suggest valid relative link: {msg}"
    );
    assert!(
        msg.contains("--add-to") && msg.contains("--force allow-broken-links"),
        "message must guide caller to --add-to or --force allow-broken-links: {msg}"
    );

    // 2. Broken Markdown link to a nonexistent note is also blocked.
    let (code, stdout, _stderr) = d.run_spiti(
        &["edit", "/projects/spiti/work/foo", "--content-file", "-"],
        Some("# Foo\n\nSee [Missing](foo/does-not-exist.md).\n"),
        Some("s1"),
    );
    assert_eq!(code, 3, "broken md link must block with exit 3: {stdout}");
    let resp: Value = serde_json::from_str(&stdout).unwrap();
    assert_eq!(resp["results"][0]["status"], "broken_link");

    // 3. Valid relative link, root-relative wikilink, external URLs, fragment links,
    //    image embeds, fenced code blocks, and inline code spans all succeed.
    let valid_body = "\
# Foo

- [Bar](foo/bar.md)
- [[/projects/spiti/work/foo/bar|Bar Root]]
- [Web](https://example.com/docs)
- [Mail](mailto:test@example.com)
- [App](spiti://open/projects/spiti)
- [Local Section](#details)
- ![Diagram](foo/not-uploaded-yet.png)
- Inline code `[Fake](missing.md)` and `[[missing/wiki]]`

```md
[[projects/spiti/work/foo/bar|In Fence]]
[Broken In Fence](nope.md)
```

~~~text
[Also In Tilde Fence](still-nope.md)
~~~
";
    let (code, stdout, stderr) = d.run_spiti(
        &["edit", "/projects/spiti/work/foo", "--content-file", "-"],
        Some(valid_body),
        Some("s1"),
    );
    assert_eq!(
        code, 0,
        "valid links, externals, and code blocks must succeed: stdout={stdout} stderr={stderr}"
    );

    // 4. `--force allow-broken-links` permits writing a broken link explicitly.
    let (code, stdout, stderr) = d.run_spiti(
        &[
            "edit",
            "/projects/spiti/work/foo",
            "--content-file",
            "-",
            "--force",
            "allow-broken-links",
            "--force",
            "skip-read-check",
        ],
        Some("# Foo\n\nIntentional [Placeholder](foo/planned.md).\n"),
        Some("s1"),
    );
    assert_eq!(
        code, 0,
        "--force allow-broken-links must succeed: stdout={stdout} stderr={stderr}"
    );

    // 5. Updating frontmatter on a note with a pre-existing broken link still succeeds
    //    without requiring `--force allow-broken-links`.
    let (code, stdout, stderr) = d.run_spiti(
        &[
            "edit",
            "/projects/spiti/work/foo",
            "--prop",
            "status=in-progress",
        ],
        None,
        Some("s1"),
    );
    assert_eq!(
        code, 0,
        "frontmatter edit on note with pre-existing broken link should succeed: stdout={stdout} stderr={stderr}"
    );
}

#[test]
fn plugin_owned_properties_cli_roundtrip_and_move_lifecycle() {
    let d = TestDaemon::start_with_plugins(&["mosaico"]);

    // Create a note with both ordinary frontmatter (`status`) and Mosaico plugin-owned properties.
    let (code, stdout, stderr) = d.run_spiti(
        &[
            "edit",
            "/work/alpha",
            "--prop",
            "status=in-progress",
            "--prop",
            "mosaico=true",
            "--prop",
            "mosaico-agent=@Vale-700-Agy",
            "--content-file",
            "-",
        ],
        Some("# Alpha\n\nBody.\n"),
        Some("s1"),
    );
    assert_eq!(
        code, 0,
        "create with plugin-owned props failed: stdout={stdout} stderr={stderr}"
    );

    // Markdown on disk MUST NOT contain `mosaico` or `mosaico-agent`.
    let disk_md = d.read_disk("work/alpha.md").expect("note on disk");
    assert!(
        !disk_md.contains("mosaico"),
        "plugin-owned properties must never serialize to Markdown:\n{disk_md}"
    );
    assert!(
        disk_md.contains("status: in-progress"),
        "ordinary frontmatter property must remain in Markdown:\n{disk_md}"
    );

    // `spiti read --json` returns unified properties (frontmatter + plugin-owned) AND `note_id`.
    let (code, stdout, stderr) = d.run_spiti(&["read", "/work/alpha", "--json"], None, Some("s1"));
    assert_eq!(code, 0, "read failed: stdout={stdout} stderr={stderr}");
    let read_json: serde_json::Value = serde_json::from_str(&stdout).unwrap();
    let original_note_id = read_json["note_id"]
        .as_str()
        .expect("note_id must be present")
        .to_string();
    assert_eq!(read_json["properties"]["status"], "in-progress");
    assert_eq!(read_json["properties"]["mosaico"], true);
    assert_eq!(read_json["properties"]["mosaico-agent"], "vale-700-agy");

    // Mutating ONLY a plugin-owned property leaves Markdown byte-for-byte identical.
    let (code, stdout, stderr) = d.run_spiti(
        &[
            "edit",
            "/work/alpha",
            "--prop",
            "mosaico-agent=flint-138-agy",
        ],
        None,
        Some("s1"),
    );
    assert_eq!(code, 0, "rebind failed: stdout={stdout} stderr={stderr}");
    assert_eq!(d.read_disk("work/alpha.md").unwrap(), disk_md);

    // Move the note: plugin-owned properties follow the note ID to the new path.
    let (code, stdout, stderr) =
        d.run_spiti(&["mv", "/work/alpha", "/work/beta"], None, Some("s1"));
    assert_eq!(code, 0, "mv failed: stdout={stdout} stderr={stderr}");
    let (code, stdout, _) = d.run_spiti(&["read", "/work/beta", "--json"], None, Some("s1"));
    assert_eq!(code, 0);
    let moved_json: serde_json::Value = serde_json::from_str(&stdout).unwrap();
    assert_eq!(moved_json["properties"]["mosaico"], true);
    assert_eq!(moved_json["properties"]["mosaico-agent"], "flint-138-agy");

    // A fresh note created at the old path inherits nothing.
    let (code, _, _) = d.run_spiti(
        &["edit", "/work/alpha", "--content-file", "-"],
        Some("# Fresh Alpha\n"),
        Some("s1"),
    );
    assert_eq!(code, 0);
    let (code, stdout, _) = d.run_spiti(&["read", "/work/alpha", "--json"], None, Some("s1"));
    assert_eq!(code, 0);
    let fresh_json: serde_json::Value = serde_json::from_str(&stdout).unwrap();
    assert_ne!(fresh_json["note_id"], original_note_id);
    assert!(fresh_json["properties"].get("mosaico").is_none());
    assert!(fresh_json["properties"].get("mosaico-agent").is_none());
}

#[test]
fn exact_replacement_with_properties_preserves_unicode_markdown_prefix() {
    let daemon = TestDaemon::start();
    let (code, receipt, error) = daemon.run_spiti(
        &["edit", "/unicode", "--content-file", "-"],
        Some("\u{feff}🌱 café [cli anchor] tail\n"),
        Some("unicode-replacement"),
    );
    assert_eq!(code, 0, "{receipt} {error}");
    let (code, receipt, error) = daemon.run_spiti(
        &[
            "edit",
            "/unicode",
            "--replace",
            "[cli anchor]",
            "[burst] [cli anchor]",
            "--prop",
            "status=after",
        ],
        None,
        Some("unicode-replacement"),
    );
    assert_eq!(code, 0, "{receipt} {error}");
    let (code, markdown, error) =
        daemon.run_spiti(&["read", "/unicode"], None, Some("unicode-replacement"));
    assert_eq!(code, 0, "{error}");
    assert!(markdown.starts_with("\u{feff}---\n"), "{markdown:?}");
    assert!(markdown.contains("status: after"), "{markdown:?}");
    assert!(
        markdown.contains("🌱 café [burst] [cli anchor] tail"),
        "{markdown:?}"
    );
}

#[test]
fn exact_replacement_can_target_a_note_created_earlier_in_the_batch() {
    let daemon = TestDaemon::start();
    let batch = r#"{
        "/new": {"content": "🌱 [cli anchor] tail"},
        "/new": {"replace": {"old": "[cli anchor]", "new": "[burst] [cli anchor]"}}
    }"#;
    let (code, receipt, error) =
        daemon.run_spiti(&["apply", "-"], Some(batch), Some("create-replace"));
    assert_eq!(code, 0, "{receipt} {error}");
    let (code, markdown, error) = daemon.run_spiti(&["read", "/new"], None, Some("create-replace"));
    assert_eq!(code, 0, "{error}");
    assert_eq!(markdown.trim_end(), "🌱 [burst] [cli anchor] tail");
}

#[test]
fn property_get_uses_the_registered_type_with_bom_frontmatter() -> anyhow::Result<()> {
    let daemon = TestDaemon::start();
    let database = daemon
        .state_dir
        .join("groups")
        .join(&daemon.group_id)
        .join("workspace.sqlite");
    let peer = notes_peer::LocalNotes::open(database.to_string_lossy().into_owned())?;
    peer.set_property_type("serial".into(), Some("string".into()))?;
    peer.save_note(
        "specimen.md".into(),
        "\u{feff}---\nserial: 42\n---\n# Specimen\n".into(),
    )?;

    let (code, output, error) = daemon.run_spiti(&["read", "/specimen", "--json"], None, None);
    assert_eq!(code, 0, "{error}");
    let result: Value = serde_json::from_str(&output)?;
    assert_eq!(result["properties"]["serial"], "42");
    Ok(())
}

#[test]
fn read_json_preserves_properties_named_like_envelope_fields() -> anyhow::Result<()> {
    let d = TestDaemon::start();
    let (code, stdout, stderr) = d.run_spiti(
        &[
            "edit",
            "/envelope-keys",
            "--prop",
            "title=Custom Title Prop",
            "--prop",
            "content=Custom Content Prop",
            "--content-file",
            "-",
        ],
        Some("# Heading Title\n\nBody paragraph.\n"),
        Some("s1"),
    );
    assert_eq!(code, 0, "stdout={stdout} stderr={stderr}");

    let (code, stdout, stderr) =
        d.run_spiti(&["read", "/envelope-keys", "--json"], None, Some("s1"));
    assert_eq!(code, 0, "stderr={stderr}");
    let parsed: Value = serde_json::from_str(&stdout)?;
    assert_eq!(parsed["title"], "Heading Title");
    assert_eq!(parsed["properties"]["title"], "Custom Title Prop");
    assert_eq!(parsed["properties"]["content"], "Custom Content Prop");
    Ok(())
}

#[test]
fn cli_apply_delete_and_create_creates_fresh_uuid_and_cleans_old_sidecar() -> anyhow::Result<()> {
    let d = TestDaemon::start();
    let db = d
        .state_dir
        .join("groups")
        .join(&d.group_id)
        .join("workspace.sqlite");

    // Create note with plugin-owned properties.
    let (code, stdout, stderr) = d.run_spiti(
        &[
            "edit",
            "/work/alpha",
            "--prop",
            "mosaico=true",
            "--prop",
            "mosaico-agent=flint-agy",
            "--content-file",
            "-",
        ],
        Some("# Alpha\n\nBody.\n"),
        Some("s1"),
    );
    assert_eq!(code, 0, "create failed: {stdout} {stderr}");
    let (code, stdout, _) = d.run_spiti(&["read", "/work/alpha", "--json"], None, Some("s1"));
    assert_eq!(code, 0);
    let before: Value = serde_json::from_str(&stdout)?;
    let original_id = before["note_id"].as_str().unwrap().to_string();

    // Delete + create in `spiti apply` is a literal delete + fresh create (not an implicit move).
    let batch = r##"{
        "/work/alpha": {"delete": true},
        "/work/renamed": {"content": "# Renamed Alpha\n\nBody.\n"}
    }"##;
    let (code, stdout, stderr) = d.run_spiti(&["apply", "-"], Some(batch), Some("s1"));
    assert_eq!(code, 0, "apply failed: {stdout} {stderr}");

    let (code, stdout, _) = d.run_spiti(&["read", "/work/renamed", "--json"], None, Some("s1"));
    assert_eq!(code, 0);
    let after: Value = serde_json::from_str(&stdout)?;
    assert_ne!(
        after["note_id"], original_id,
        "spiti apply delete+create must create a fresh note UUID (use explicit move_to to preserve UUID)"
    );
    assert!(after["properties"].get("mosaico").is_none());
    assert!(after["properties"].get("mosaico-agent").is_none());

    // Verify the deleted note's plugin sidecar was cleaned up with zero orphans.
    let original_uuid = uuid::Uuid::parse_str(&original_id)?;
    let store = notes_peer::checkpoint::CheckpointStore::open(&db)?;
    let active = notes_peer::plugins::note_data::PluginDataCatalog::active_note_ids(
        &store
            .load(notes_peer::plugins::note_data::PLUGIN_DATA_ROOM)?
            .document,
    );
    assert!(
        active.is_empty(),
        "PLUGIN_DATA_ROOM must be empty after delete, found {active:?}"
    );
    assert!(
        !store.contains(&notes_peer::plugins::note_data::plugin_data_room(
            original_uuid
        ))?,
        "plugin/<uuid> checkpoint must be deleted after delete"
    );
    Ok(())
}

#[test]
fn batch_readme_and_linked_checklist_convergence_regressions() -> anyhow::Result<()> {
    let d = TestDaemon::start();

    // 1. Creating `/rev/README` then `/rev` in one batch must create both files without clobbering.
    let batch = r##"{
        "/rev/README": {"content": "# Rev README\n"},
        "/rev": {"content": "# Rev\n"}
    }"##;
    let (code, stdout, stderr) = d.run_spiti(&["apply", "-"], Some(batch), Some("s1"));
    assert_eq!(code, 0, "stdout={stdout} stderr={stderr}");
    assert_eq!(
        d.read_disk("rev/README.md").as_deref(),
        Some("# Rev README\n")
    );
    assert_eq!(d.read_disk("rev.md").as_deref(), Some("# Rev\n"));

    // 2. Deleting `/rev` then deleting `/rev/README` in the same batch succeeds in either key order.
    let delete_both = r##"{
        "/rev": {"delete": true},
        "/rev/README": {"delete": true}
    }"##;
    let (code, stdout, stderr) = d.run_spiti(&["apply", "-"], Some(delete_both), Some("s1"));
    assert_eq!(code, 0, "stdout={stdout} stderr={stderr}");
    assert!(d.read_disk("rev.md").is_none());
    assert!(d.read_disk("rev/README.md").is_none());

    // 3. Linking a checked note into a checkbox list writes `[x]`, and toggling a divergent host
    // checkbox always updates the host line even when the child frontmatter already matches.
    let (code, _, stderr) = d.run_spiti(
        &[
            "edit",
            "/task",
            "--prop-json",
            "checked=true",
            "--content-file",
            "-",
        ],
        Some("# Task\n"),
        Some("s1"),
    );
    assert_eq!(code, 0, "{stderr}");
    let (code, _, stderr) = d.run_spiti(
        &["edit", "/list", "--content-file", "-"],
        Some("# List\n\n- [ ] Placeholder\n"),
        Some("s1"),
    );
    assert_eq!(code, 0, "{stderr}");
    let (code, _, stderr) = d.run_spiti(&["edit", "/task", "--add-to", "/list"], None, Some("s1"));
    assert_eq!(code, 0, "{stderr}");
    assert!(
        d.read_disk("list.md")
            .unwrap()
            .contains("- [x] [Task](task.md)"),
        "add-to must reflect target checked: true"
    );

    // Divergent parent checkbox: host has `[x]` while child has `checked: false`.
    let (code, _, stderr) = d.run_spiti(
        &[
            "edit",
            "/child",
            "--prop-json",
            "checked=false",
            "--content-file",
            "-",
        ],
        Some("# Child\n"),
        Some("s1"),
    );
    assert_eq!(code, 0, "{stderr}");
    let (code, _, stderr) = d.run_spiti(
        &["edit", "/host", "--content-file", "-"],
        Some("# Host\n\n- [x] [Child](child.md)\n"),
        Some("s1"),
    );
    assert_eq!(code, 0, "{stderr}");
    let (code, stdout, stderr) =
        d.run_spiti(&["edit", "/host/root/child", "--uncheck"], None, Some("s1"));
    assert_eq!(code, 0, "stdout={stdout} stderr={stderr}");
    assert!(
        d.read_disk("host.md").unwrap().contains("- [ ] [child.md]"),
        "uncheck must converge divergent host checkbox: {}",
        d.read_disk("host.md").unwrap()
    );
    Ok(())
}
