use std::{
    fs,
    path::PathBuf,
    process::{Child, Command, Stdio},
    time::{Duration, Instant},
};

use serde_json::{Value, json};
use tempfile::TempDir;

const SPITI: &str = env!("CARGO_BIN_EXE_spiti");

struct TestDaemon {
    _dir: TempDir,
    socket: PathBuf,
    group: String,
    child: Child,
}

impl TestDaemon {
    fn start() -> Self {
        let dir = TempDir::new().expect("tempdir");
        let state_dir = dir.path().join("state");
        let socket = dir.path().join("spiti.sock");
        let cfg_path = dir.path().join("config.json");
        fs::write(&cfg_path, "{}").expect("write config");

        let create = Command::new(SPITI)
            .args([
                "group",
                "create",
                "Test",
                "--display-name",
                "Tester",
                "--state-dir",
                state_dir.to_str().unwrap(),
                "--config",
                cfg_path.to_str().unwrap(),
            ])
            .output()
            .expect("group create");
        assert!(
            create.status.success(),
            "group create failed: {}",
            String::from_utf8_lossy(&create.stderr)
        );
        let group = String::from_utf8_lossy(&create.stdout).trim().to_owned();

        let child = Command::new(SPITI)
            .args([
                "daemon",
                "--state-dir",
                state_dir.to_str().unwrap(),
                "--config",
                cfg_path.to_str().unwrap(),
                "--socket",
                socket.to_str().unwrap(),
            ])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .expect("spawn daemon");

        let deadline = Instant::now() + Duration::from_secs(10);
        while !socket.exists() && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(25));
        }
        assert!(socket.exists(), "daemon socket never appeared");

        Self {
            _dir: dir,
            socket,
            group,
            child,
        }
    }

    fn run(&self, args: &[&str], stdin_body: Option<&str>) -> (i32, String, String) {
        let mut cmd = Command::new(SPITI);
        cmd.args(args)
            .args(["-g", &self.group, "--socket", self.socket.to_str().unwrap()])
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        if stdin_body.is_some() {
            cmd.stdin(Stdio::piped());
        }
        let mut child = cmd.spawn().expect("spawn spiti");
        if let Some(body) = stdin_body {
            use std::io::Write;
            child
                .stdin
                .as_mut()
                .unwrap()
                .write_all(body.as_bytes())
                .expect("write stdin");
        }
        let out = child.wait_with_output().expect("wait spiti");
        (
            out.status.code().unwrap_or(-1),
            String::from_utf8_lossy(&out.stdout).into_owned(),
            String::from_utf8_lossy(&out.stderr).into_owned(),
        )
    }
}

impl Drop for TestDaemon {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn minimal_png() -> Vec<u8> {
    let mut bytes = Vec::new();
    bytes.extend_from_slice(b"\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR");
    bytes.extend_from_slice(&[0u8; 32]);
    bytes.extend_from_slice(b"\x00\x00\x00\x00IEND\xae\x42\x60\x82");
    bytes
}

#[test]
fn edit_read_if_match_replace_props_delete_and_literal_md() {
    let d = TestDaemon::start();

    let (code, stdout, stderr) = d.run(
        &[
            "edit",
            "/notes/alpha",
            "--content",
            "# Alpha\n\nhello world\n",
            "--prop",
            "status=in-progress",
            "--prop-json",
            "priority=2",
        ],
        None,
    );
    assert_eq!(code, 0, "edit failed: {stdout} {stderr}");

    let (code, raw_json, stderr) = d.run(&["read", "/notes/alpha", "--json"], None);
    assert_eq!(code, 0, "read --json failed: {stderr}");
    let read_val: Value = serde_json::from_str(&raw_json).expect("json");
    assert_eq!(read_val["path"], "/notes/alpha");
    assert_eq!(read_val["properties"]["status"], "in-progress");
    assert_eq!(read_val["properties"]["priority"], 2);
    assert!(read_val.get("sections").is_none());
    let sha = read_val["sha256"].as_str().expect("sha256").to_owned();

    // Mismatched --if-match fails cleanly.
    let (code, _, _) = d.run(
        &[
            "edit",
            "/notes/alpha",
            "--replace",
            "hello",
            "goodbye",
            "--if-match",
            "deadbeef",
        ],
        None,
    );
    assert_ne!(code, 0);

    // Matching --if-match succeeds and preserves frontmatter.
    let (code, _, stderr) = d.run(
        &[
            "edit",
            "/notes/alpha",
            "--replace",
            "hello world",
            "goodbye world",
            "--unset-prop",
            "priority",
            "--if-match",
            &sha,
        ],
        None,
    );
    assert_eq!(code, 0, "replace failed: {stderr}");

    let (code, md, stderr) = d.run(&["read", "/notes/alpha"], None);
    assert_eq!(code, 0, "read raw failed: {stderr}");
    assert!(md.contains("goodbye world"), "{md}");
    assert!(md.contains("status: in-progress"), "{md}");
    assert!(!md.contains("priority:"), "{md}");

    // Literal `.md` path is accepted without refusal flags.
    let (code, _, stderr) = d.run(
        &["edit", "/projects/workout.md", "--content", "# Workout\n"],
        None,
    );
    assert_eq!(code, 0, "literal .md edit failed: {stderr}");
    let (code, md, _) = d.run(&["read", "/projects/workout.md"], None);
    assert_eq!(code, 0);
    assert_eq!(md, "# Workout\n");

    // Delete works directly without read-check nanny.
    let (code, _, stderr) = d.run(&["edit", "/notes/alpha", "--delete"], None);
    assert_eq!(code, 0, "delete failed: {stderr}");
    let (code, _, _) = d.run(&["read", "/notes/alpha"], None);
    assert_ne!(code, 0);
}

#[test]
fn apply_batch_mv_and_attach_work_end_to_end() {
    let d = TestDaemon::start();

    let array_batch = json!([
        {
            "path": "/docs/target",
            "content": "# Target\n\nBody.\n",
            "properties": { "status": "planning" }
        },
        {
            "path": "/docs/linker",
            "content": "# Linker\n\nSee [Target](target.md).\n"
        }
    ]);
    let (code, stdout, stderr) = d.run(&["apply", "-"], Some(&array_batch.to_string()));
    assert_eq!(code, 0, "array apply failed: {stdout} {stderr}");

    let png_path = d._dir.path().join("pic.png");
    fs::write(&png_path, minimal_png()).expect("write png");
    let (code, stdout, stderr) = d.run(
        &[
            "attach",
            "/docs/target",
            png_path.to_str().unwrap(),
            "--alt",
            "Sample Diagram",
        ],
        None,
    );
    assert_eq!(code, 0, "attach failed: {stdout} {stderr}");

    let (code, md, _) = d.run(&["read", "/docs/target"], None);
    assert_eq!(code, 0);
    assert!(md.contains("![Sample Diagram]("), "{md}");

    let (code, stdout, stderr) = d.run(&["mv", "/docs/target", "/archive/renamed"], None);
    assert_eq!(code, 0, "mv failed: {stdout} {stderr}");

    let (code, moved_md, _) = d.run(&["read", "/archive/renamed"], None);
    assert_eq!(code, 0);
    assert!(moved_md.contains("![Sample Diagram]("), "{moved_md}");

    let (code, linker_md, _) = d.run(&["read", "/docs/linker"], None);
    assert_eq!(code, 0);
    assert!(
        linker_md.contains("../archive/renamed.md") || linker_md.contains("archive/renamed"),
        "expected rewritten link: {linker_md}"
    );

    // Path-keyed map batch format is also accepted.
    let map_batch = json!({
        "/archive/renamed": {
            "unset_properties": ["status"],
            "properties": { "done": true }
        }
    });
    let (code, stdout, stderr) = d.run(&["apply", "-"], Some(&map_batch.to_string()));
    assert_eq!(code, 0, "map apply failed: {stdout} {stderr}");
    let (code, read_val_str, _) = d.run(&["read", "/archive/renamed", "--json"], None);
    assert_eq!(code, 0);
    let read_val: Value = serde_json::from_str(&read_val_str).expect("json");
    assert!(read_val["properties"].get("status").is_none());
    assert_eq!(read_val["properties"]["done"], true);
}

#[test]
fn note_edit_regressions_cover_empty_unset_deny_unknown_replace_hr_attach_delete_and_scalars() {
    let d = TestDaemon::start();

    // 1. --unset-prop on nonexistent note fails cleanly without creating a phantom note.
    let (code, _, stderr) = d.run(&["edit", "/notes/ghost", "--unset-prop", "status"], None);
    assert_ne!(code, 0, "unset-prop on missing note must fail");
    assert!(stderr.contains("note not found"), "{stderr}");
    let (code, _, _) = d.run(&["read", "/notes/ghost"], None);
    assert_ne!(code, 0);

    // 2. Creating an empty note sets created_at_ms and updated_at_ms.
    let (code, stdout, stderr) = d.run(&["edit", "/notes/empty", "--content", ""], None);
    assert_eq!(code, 0, "empty create failed: {stdout} {stderr}");
    let (code, raw_json, stderr) = d.run(&["read", "/notes/empty", "--json"], None);
    assert_eq!(code, 0, "read empty failed: {stderr}");
    let empty_val: Value = serde_json::from_str(&raw_json).expect("json");
    assert!(empty_val["created_at_ms"].as_i64().unwrap_or(0) > 0);
    assert!(empty_val["updated_at_ms"].as_i64().unwrap_or(0) > 0);

    // 3. Unknown fields in `spiti apply` fail loudly for both array and map formats.
    let bad_array = json!([{"path": "/notes/bad1", "content": "# Bad\n", "bogus": 1}]);
    let (code, _, _) = d.run(&["apply", "-"], Some(&bad_array.to_string()));
    assert_ne!(code, 0, "unknown field in apply array must fail");
    let bad_map = json!({"/notes/bad2": {"content": "# Bad\n", "bogus": true}});
    let (code, _, _) = d.run(&["apply", "-"], Some(&bad_map.to_string()));
    assert_ne!(code, 0, "unknown field in apply map must fail");
    assert_ne!(d.run(&["read", "/notes/bad1"], None).0, 0);
    assert_ne!(d.run(&["read", "/notes/bad2"], None).0, 0);

    // 4. Failing mixed plugin --prop leaves markdown untouched.
    let (code, _, stderr) = d.run(
        &[
            "edit",
            "/notes/mixed",
            "--content",
            "# Mixed\n\nBody.\n",
            "--prop",
            "status=planning",
        ],
        None,
    );
    assert_eq!(code, 0, "{stderr}");
    for (k, v) in [
        ("mosaico:unanswered-questions", "true"),
        ("mosaico", "maybe"),
        ("mosaico-agent", "bad handle!"),
    ] {
        let (code, _, _) = d.run(
            &[
                "edit",
                "/notes/mixed",
                "--prop",
                "status=done",
                "--prop",
                &format!("{k}={v}"),
            ],
            None,
        );
        assert_ne!(code, 0, "invalid plugin prop {k}={v} must fail");
    }
    let (_, mixed_json, _) = d.run(&["read", "/notes/mixed", "--json"], None);
    let mixed_val: Value = serde_json::from_str(&mixed_json).expect("json");
    assert_eq!(mixed_val["properties"]["status"], "planning");

    // 5. --replace scopes strictly to body markdown (leaves frontmatter untouched).
    let (code, _, _) = d.run(
        &[
            "edit",
            "/notes/mixed",
            "--replace",
            "status: planning",
            "status: broken",
        ],
        None,
    );
    assert_ne!(code, 0, "--replace must not match frontmatter");
    let (code, _, stderr) = d.run(
        &[
            "edit",
            "/notes/mixed",
            "--content",
            "# Mixed\n\nstatus: planning\n",
        ],
        None,
    );
    assert_eq!(code, 0, "{stderr}");
    let (code, _, stderr) = d.run(
        &[
            "edit",
            "/notes/mixed",
            "--replace",
            "status: planning",
            "updated body",
        ],
        None,
    );
    assert_eq!(code, 0, "body replace should succeed: {stderr}");
    let (_, md, _) = d.run(&["read", "/notes/mixed"], None);
    assert!(md.contains("status: planning\n---"), "{md}");
    assert!(md.contains("updated body"), "{md}");

    // 6. --content / --content-file starting with a horizontal rule succeeds; real frontmatter fails.
    let (code, _, stderr) = d.run(
        &[
            "edit",
            "/notes/hr",
            "--content",
            "---\n\nAfter rule\n",
            "--prop",
            "status=open",
        ],
        None,
    );
    assert_eq!(code, 0, "horizontal rule content failed: {stderr}");
    let hr_file = d._dir.path().join("hr.md");
    fs::write(&hr_file, "---\n\nFrom file\n").expect("write hr file");
    let (code, _, stderr) = d.run(
        &[
            "edit",
            "/notes/hr",
            "--content-file",
            hr_file.to_str().unwrap(),
        ],
        None,
    );
    assert_eq!(code, 0, "horizontal rule content-file failed: {stderr}");
    let (code, _, _) = d.run(
        &[
            "edit",
            "/notes/hr",
            "--content",
            "---\ntitle: Nope\n---\nBody\n",
        ],
        None,
    );
    assert_ne!(code, 0, "real leading frontmatter must still be rejected");

    // 7. Re-attaching identical bytes reuses existing asset path without creating -2.
    let png_path = d._dir.path().join("dup.png");
    fs::write(&png_path, minimal_png()).expect("write png");
    let (code, out1, err1) = d.run(
        &[
            "attach",
            "/notes/hr",
            png_path.to_str().unwrap(),
            "--alt",
            "Same Asset",
        ],
        None,
    );
    assert_eq!(code, 0, "{out1} {err1}");
    let (code, out2, err2) = d.run(
        &[
            "attach",
            "/notes/hr",
            png_path.to_str().unwrap(),
            "--alt",
            "Same Asset",
        ],
        None,
    );
    assert_eq!(code, 0, "{out2} {err2}");
    let r1: Value = serde_json::from_str(&out1).expect("json");
    let r2: Value = serde_json::from_str(&out2).expect("json");
    assert_eq!(r1["asset_path"], r2["asset_path"]);

    // 8. Deleting a note via `spiti edit --delete` cleans up companion assets.
    let (code, _, stderr) = d.run(&["edit", "/notes/hr", "--delete"], None);
    assert_eq!(code, 0, "{stderr}");
    let (code, doctor_out, doctor_err) = d.run(&["doctor", "--json"], None);
    assert_eq!(code, 0, "doctor failed: {doctor_out} {doctor_err}");
    let doctor_val: Value = serde_json::from_str(&doctor_out).expect("json");
    assert_eq!(doctor_val["issues"].as_array().map(Vec::len), Some(0));

    // 9. Linked-checklist propagation receipt reports canonical logical path without `.md`.
    let (code, _, stderr) = d.run(
        &[
            "edit",
            "/tasks/item",
            "--content",
            "# Item\n",
            "--prop-json",
            "checked=false",
        ],
        None,
    );
    assert_eq!(code, 0, "{stderr}");
    let (code, _, stderr) = d.run(
        &[
            "edit",
            "/tasks/list",
            "--content",
            "# List\n\n- [ ] [Item](item.md)\n",
        ],
        None,
    );
    assert_eq!(code, 0, "{stderr}");
    let (code, prop_out, stderr) = d.run(
        &["edit", "/tasks/item", "--prop-json", "checked=true"],
        None,
    );
    assert_eq!(code, 0, "{stderr}");
    let prop_val: Value = serde_json::from_str(&prop_out).expect("json");
    let paths: Vec<&str> = prop_val["results"]
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|r| r["path"].as_str())
        .collect();
    assert!(
        paths.contains(&"/tasks/list"),
        "expected canonical /tasks/list in receipt, got {paths:?}"
    );

    // 10. `spiti read --json` keeps quoted string scalars as strings.
    let (code, _, stderr) = d.run(
        &[
            "edit",
            "/notes/scalars",
            "--content",
            "# Scalars\n",
            "--prop",
            "code=123",
            "--prop",
            "flag=true",
            "--prop",
            "empty=null",
            "--prop-json",
            "count=2",
            "--prop-json",
            "enabled=true",
        ],
        None,
    );
    assert_eq!(code, 0, "{stderr}");
    let (code, scalars_out, stderr) = d.run(&["read", "/notes/scalars", "--json"], None);
    assert_eq!(code, 0, "{stderr}");
    let scalars: Value = serde_json::from_str(&scalars_out).expect("json");
    assert_eq!(scalars["properties"]["code"], json!("123"));
    assert_eq!(scalars["properties"]["flag"], json!("true"));
    assert_eq!(scalars["properties"]["empty"], json!("null"));
    assert_eq!(scalars["properties"]["count"], json!(2));
    assert_eq!(scalars["properties"]["enabled"], json!(true));

    // 11. `spiti attach --help` omits stale checklist-item wording.
    let help = Command::new(SPITI)
        .args(["attach", "--help"])
        .output()
        .expect("attach help");
    let help_text = String::from_utf8_lossy(&help.stdout);
    assert!(!help_text.contains("checklist item"), "{help_text}");
}
