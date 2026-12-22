use std::{
    fs,
    io::Write,
    path::PathBuf,
    process::{Child, Command, Output, Stdio},
    thread,
    time::{Duration, Instant},
};

use anyhow::{Context, Result};
use serde_json::{Value, json};
use tempfile::{Builder, TempDir};

struct Peer {
    _dir: TempDir,
    socket: PathBuf,
    id: String,
    process: Child,
}

impl Peer {
    fn start(name: &str) -> Result<Self> {
        let dir = Builder::new().prefix("spiti-prop-").tempdir_in("/tmp")?;
        let root = dir.path();
        let state = root.join("state");
        let markdown = root.join("notes");
        let socket = root.join("peer.sock");
        fs::create_dir(&markdown)?;
        let created = Command::new(env!("CARGO_BIN_EXE_spiti"))
            .env("SPITI_STATE_DIR", &state)
            .args(["group", "create", name, "--display-name", "Synthetic Agent"])
            .output()?;
        anyhow::ensure!(created.status.success(), "{created:?}");
        let id = String::from_utf8(created.stdout)?.trim().to_owned();
        let process = Command::new(env!("CARGO_BIN_EXE_spiti"))
            .env("SPITI_STATE_DIR", &state)
            .env("SPITI_PEER_SOCKET", &socket)
            .arg("daemon")
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()?;
        let peer = Self {
            _dir: dir,
            socket,
            id,
            process,
        };
        let start = Instant::now();
        while !peer.socket.exists() {
            anyhow::ensure!(
                start.elapsed() < Duration::from_secs(12),
                "socket did not start"
            );
            thread::sleep(Duration::from_millis(20));
        }
        Ok(peer)
    }

    fn cli(&self, args: &[&str]) -> Result<Output> {
        Ok(Command::new(env!("CARGO_BIN_EXE_spiti"))
            .env("SPITI_PEER_SOCKET", &self.socket)
            .args(args)
            .output()?)
    }

    fn apply(&self, patches: Value) -> Result<Output> {
        let mut child = Command::new(env!("CARGO_BIN_EXE_spiti"))
            .env("SPITI_PEER_SOCKET", &self.socket)
            .args(["apply", "--group", &self.id])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()?;
        child
            .stdin
            .take()
            .unwrap()
            .write_all(patches.to_string().as_bytes())?;
        Ok(child.wait_with_output()?)
    }
}

impl Drop for Peer {
    fn drop(&mut self) {
        let _ = self.process.kill();
        let _ = self.process.wait();
    }
}

fn output(output: Output, status: i32) -> Result<Value> {
    assert_eq!(output.status.code(), Some(status), "{output:?}");
    Ok(serde_json::from_slice(&output.stdout)?)
}

#[test]
fn property_crud_upsert_preserves_note_content_and_detects_conflicts() -> Result<()> {
    let peer = Peer::start("Synthetic Properties")?;
    let expected = "---\nOther: ok\n---\n\n# Keep the body\n";
    output(
        peer.apply(json!({
            "/note": {
                "properties": { "Other": "ok" },
                "content": "# Keep the body\n"
            }
        }))?,
        0,
    )?;

    let property = |args: &[&str]| {
        let mut request = vec!["prop"];
        request.extend_from_slice(args);
        request.extend_from_slice(&["--group", &peer.id]);
        peer.cli(&request)
    };

    let listed = output(property(&["list", "/note"])?, 0)?;
    let base = listed["sha256"].as_str().context("note hash")?;

    // `prop set` creates when key is missing.
    let created = output(
        property(&[
            "set",
            "/note",
            "Status",
            "--value",
            "Draft",
            "--base-sha256",
            base,
        ])?,
        0,
    )?;
    assert_eq!(created["status"], "created");
    let hash = created["sha256"].as_str().context("updated note hash")?;

    assert_eq!(
        output(property(&["get", "/note", "status"])?, 0)?["properties"][0]["key"],
        "Status"
    );

    // Stale base SHA-256 fails with conflict (exit 3).
    output(
        property(&[
            "set",
            "/note",
            "Status",
            "--value",
            "Review",
            "--base-sha256",
            base,
        ])?,
        3,
    )?;

    // `prop set` updates when key already exists.
    let updated = output(
        property(&[
            "set",
            "/note",
            "Status",
            "--value",
            "Review",
            "--base-sha256",
            hash,
        ])?,
        0,
    )?;
    assert_eq!(updated["status"], "updated");
    let hash = updated["sha256"].as_str().context("updated note hash")?;

    // `prop set --value-json` writes typed scalars.
    let typed = output(
        property(&[
            "set",
            "/note",
            "Priority",
            "--value-json",
            "2",
            "--base-sha256",
            hash,
        ])?,
        0,
    )?;
    assert_eq!(typed["status"], "created");
    let hash = typed["sha256"].as_str().context("typed note hash")?;

    let removed_prio = output(
        property(&["rm", "/note", "Priority", "--base-sha256", hash])?,
        0,
    )?;
    let hash = removed_prio["sha256"].as_str().context("after prio rm")?;

    output(
        property(&["rm", "/note", "Status", "--base-sha256", hash])?,
        0,
    )?;
    let read_note = peer.cli(&["read", "/note"])?;
    assert_eq!(read_note.status.code(), Some(0));
    assert_eq!(String::from_utf8(read_note.stdout)?, expected);
    Ok(())
}

#[test]
fn properties_hide_readme_and_auto_select_single_group() -> Result<()> {
    let peer = Peer::start("Synthetic Readme Guarded")?;
    output(
        peer.apply(json!({
            "/home": { "content": "# Workspace Home\n" },
            "/projects/spiti": { "content": "# Spiti Project v2\n" }
        }))?,
        0,
    )?;

    // Single-group auto-selection works on `prop` without `--group`.
    let listed = output(peer.cli(&["prop", "list", "/projects/spiti"])?, 0)?;
    let updated_sha = listed["sha256"].as_str().context("updated sha")?.to_owned();

    let prop_set = output(
        peer.cli(&[
            "prop",
            "set",
            "/projects/spiti",
            "status",
            "--value",
            "active",
            "--base-sha256",
            &updated_sha,
        ])?,
        0,
    )?;
    assert_eq!(prop_set["path"], "/projects/spiti");
    assert_eq!(prop_set["status"], "created");

    let prop_get_md = output(
        peer.cli(&["prop", "get", "/projects/spiti.md", "status"])?,
        3,
    )?;
    assert_eq!(prop_get_md["status"], "not_found");
    assert!(
        prop_get_md["message"]
            .as_str()
            .unwrap_or("")
            .contains("/projects/spiti"),
        "expected hint: {prop_get_md}"
    );

    let home_props = output(peer.cli(&["prop", "list", "/home"])?, 0)?;
    assert_eq!(home_props["path"], "/home");
    assert_eq!(home_props["status"], "read");
    Ok(())
}
