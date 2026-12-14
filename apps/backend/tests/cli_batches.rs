use std::{
    fs,
    io::{BufRead, BufReader, Write},
    os::unix::net::UnixStream,
    path::{Path, PathBuf},
    process::{Child, Command, Output, Stdio},
    thread,
    time::{Duration, Instant},
};

use anyhow::{Context, Result};
use serde_json::{Value, json};
use spiti::live_edit::sha256_hex;
use tempfile::{Builder, TempDir};

struct Peer {
    dir: TempDir,
    socket: PathBuf,
    id: String,
    process: Child,
}

impl Peer {
    fn start(name: &str) -> Result<Self> {
        let dir = Builder::new().prefix("spiti-batch-").tempdir_in("/tmp")?;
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
            dir,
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
            .arg("--socket")
            .arg(&self.socket)
            .args(args)
            .output()?)
    }

    fn manifest(&self, edits: Value) -> Result<PathBuf> {
        let path = self.dir.path().join("edits.json");
        fs::write(
            &path,
            serde_json::to_vec(&json!({"version":1,"edits":edits}))?,
        )?;
        Ok(path)
    }

    fn edit(&self, group: &str, path: &Path, dry_run: bool) -> Result<Output> {
        let mut args = vec![
            "--group",
            group,
            "edit",
            "--manifest",
            path.to_str().context("manifest path")?,
        ];
        if dry_run {
            args.push("--dry-run");
        }
        self.cli(&args)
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
fn previews_partial_batches_retries_and_checks_the_group() -> Result<()> {
    let a = Peer::start("Synthetic Audit")?;
    let b = Peer::start("Other")?;
    let result = output(a.cli(&["groups", "--json"])?, 0)?;
    assert_eq!(result["groups"][0]["id"], a.id);
    fs::write(a.dir.path().join("draft.md"), "# Draft\n")?;
    let manifest = a.manifest(json!([{"path":"audit/child.md","file":"draft.md"}]))?;
    assert!(!b.edit(&a.id, &manifest, false)?.status.success());
    assert_eq!(
        output(b.cli(&["read", "audit/child.md", "--json"])?, 0)?["exists"],
        false
    );
    assert_eq!(
        output(a.edit("Synthetic Audit", &manifest, true)?, 0)?["results"][0]["status"],
        "would_create"
    );
    assert_eq!(
        output(a.cli(&["read", "audit/child.md", "--json"])?, 0)?["exists"],
        false
    );
    assert_eq!(
        output(a.edit(&a.id, &manifest, false)?, 0)?["results"][0]["status"],
        "created"
    );

    fs::write(a.dir.path().join("changed.md"), "# Other draft\n")?;
    let manifest = a.manifest(json!([
        {"path":"audit/child.md","file":"changed.md"},
        {"path":"audit/next.md","file":"draft.md"}
    ]))?;
    let partial = output(a.edit(&a.id, &manifest, false)?, 3)?;
    assert_eq!(partial["results"][0]["status"], "conflict");
    assert_eq!(partial["results"][1]["status"], "created");
    let retry = output(a.edit(&a.id, &manifest, false)?, 3)?;
    assert_eq!(retry["results"][1]["status"], "already_current");
    assert_eq!(
        retry["results"][1]["sha256"],
        partial["results"][1]["sha256"]
    );
    let read_child = a.cli(&["read", "audit/child.md"])?;
    assert_eq!(read_child.status.code(), Some(0));
    assert_eq!(String::from_utf8(read_child.stdout)?, "# Draft\n");

    let aliases = a.manifest(json!([
        {"path":"audit/alias.md","file":"draft.md"},
        {"path":"audit/Alias.md","file":"draft.md"}
    ]))?;
    assert!(!a.edit(&a.id, &aliases, false)?.status.success());
    assert_eq!(
        output(a.cli(&["read", "audit/alias.md", "--json"])?, 0)?["exists"],
        false
    );

    fs::write(
        a.dir
            .path()
            .join("state/groups")
            .join(&a.id)
            .join("markdown/blocked"),
        "regular file",
    )?;
    let independent = a.manifest(json!([
        {"path":"audit/first.md","file":"draft.md"},
        {"path":"blocked/fails.md","file":"draft.md"},
        {"path":"audit/last.md","file":"draft.md"}
    ]))?;
    let result = output(a.edit(&a.id, &independent, false)?, 3)?;
    assert_eq!(result["results"][0]["status"], "created");
    assert_eq!(result["results"][1]["status"], "error");
    assert_eq!(result["results"][2]["status"], "created");
    Ok(())
}

#[test]
fn property_crud_preserves_note_content_and_detects_conflicts() -> Result<()> {
    let peer = Peer::start("Synthetic Properties")?;
    let draft = "---\n# Keep this comment\nOther: ok\n---\n\n# Keep the body\n";
    fs::write(peer.dir.path().join("draft.md"), draft)?;
    let manifest = peer.manifest(json!([{"path":"note.md","file":"draft.md"}]))?;
    let created = output(peer.edit(&peer.id, &manifest, false)?, 0)?;
    let base = created["results"][0]["sha256"]
        .as_str()
        .context("note hash")?;
    let property = |args: &[&str]| {
        let mut request = vec!["--group", &peer.id, "properties"];
        request.extend_from_slice(args);
        peer.cli(&request)
    };
    let created = output(
        property(&[
            "create",
            "note.md",
            "Status",
            "--value",
            "Draft",
            "--base-sha256",
            base,
        ])?,
        0,
    )?;
    let hash = created["sha256"].as_str().context("updated note hash")?;
    assert_eq!(
        output(property(&["get", "note.md", "status"])?, 0)?["properties"][0]["key"],
        "Status"
    );
    output(
        property(&[
            "update",
            "note.md",
            "Status",
            "--value",
            "Review",
            "--base-sha256",
            base,
        ])?,
        3,
    )?;
    let updated = output(
        property(&[
            "update",
            "note.md",
            "Status",
            "--value",
            "Review",
            "--base-sha256",
            hash,
        ])?,
        0,
    )?;
    let hash = updated["sha256"].as_str().context("updated note hash")?;
    output(
        property(&["delete", "note.md", "Status", "--base-sha256", hash])?,
        0,
    )?;
    let read_note = peer.cli(&["read", "note.md"])?;
    assert_eq!(read_note.status.code(), Some(0));
    assert_eq!(String::from_utf8(read_note.stdout)?, draft);

    fs::write(
        peer.dir.path().join("locked.md"),
        "---\n\"lock\": true\n---\n# Locked\n",
    )?;
    let locked = peer.manifest(json!([{"path":"locked.md","file":"locked.md"}]))?;
    let applied = output(peer.edit(&peer.id, &locked, false)?, 0)?;
    let hash = applied["results"][0]["sha256"]
        .as_str()
        .context("locked note hash")?;
    assert_eq!(
        output(peer.edit(&peer.id, &locked, false)?, 0)?["results"][0]["status"],
        "already_current"
    );
    assert_eq!(
        output(
            property(&[
                "create",
                "locked.md",
                "Status",
                "--value",
                "Draft",
                "--base-sha256",
                hash
            ])?,
            3
        )?["status"],
        "locked"
    );
    assert_eq!(
        output(peer.cli(&["read", "locked.md", "--json"])?, 0)?["locked"],
        true
    );
    Ok(())
}

#[test]
fn guarded_edit_waits_for_a_paced_edit_of_the_same_note() -> Result<()> {
    let peer = Peer::start("Synthetic Concurrent Edit")?;
    let final_text = (0..120)
        .map(|row| format!("Source line {row}\n"))
        .collect::<String>();
    let mut legacy = UnixStream::connect(&peer.socket)?;
    legacy.set_read_timeout(Some(Duration::from_secs(8)))?;
    writeln!(
        legacy,
        "{}",
        json!({
            "op":"edit",
            "pace_ms":90,
            "request": {
                "version":1,"id":"paced-fixture","edits":[
                    {"id":"draft","path":"race.md","base":null,"after":{"text":final_text}}
                ]
            }
        })
    )?;
    let start = Instant::now();
    let partial = loop {
        if let Ok(text) = fs::read_to_string(
            peer.dir
                .path()
                .join("state/groups")
                .join(&peer.id)
                .join("markdown/race.md"),
        ) {
            assert_ne!(
                text, final_text,
                "fixture did not observe a paced intermediate revision"
            );
            break text;
        }
        anyhow::ensure!(
            start.elapsed() < Duration::from_secs(6),
            "paced file did not appear"
        );
        thread::sleep(Duration::from_millis(5));
    };
    fs::write(
        peer.dir.path().join("replacement.md"),
        "# Safe retry later\n",
    )?;
    let manifest = peer.manifest(json!([
        {"path":"race.md","file":"replacement.md","base_sha256":sha256_hex(&partial)}
    ]))?;
    let result = output(peer.edit(&peer.id, &manifest, false)?, 3)?;
    assert_eq!(result["results"][0]["status"], "conflict");
    let mut legacy_reply = String::new();
    BufReader::new(legacy).read_line(&mut legacy_reply)?;
    assert_eq!(
        serde_json::from_str::<Value>(&legacy_reply)?["results"][0]["status"],
        "applied"
    );
    let read_race = peer.cli(&["read", "race.md"])?;
    assert_eq!(read_race.status.code(), Some(0));
    assert_eq!(String::from_utf8(read_race.stdout)?, final_text);
    Ok(())
}
