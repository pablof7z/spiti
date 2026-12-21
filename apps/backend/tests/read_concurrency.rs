use std::{
    fs,
    os::unix::fs::symlink,
    sync::{Arc, Barrier},
    time::{Duration, Instant},
};

use anyhow::Result;
use loro::LoroDoc;
use notes_peer::{
    PeerNoteWrite,
    checkpoint::{CheckpointStore, RoomCheckpoint},
    markdown::MarkdownRoot,
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::WorkspacePath,
};
use spiti_host::{
    control_socket::{ControlRequest, ControlSocketServer},
    daemon::GroupManager,
    outline::OrderedPatches,
    tree_edit,
    workspace_peer::{FolderWorkspace, ReadNoteOutcome},
};
use tempfile::tempdir;
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    net::UnixStream,
    time::timeout,
};
use uuid::Uuid;

#[test]
fn repro_catalog_conflict_read_returns_missing_or_loser_instead_of_deterministic_winner()
-> Result<()> {
    let fixture = tempdir()?;
    let db_path = fixture.path().join("workspace.sqlite");
    let notes_dir = fixture.path().join("notes");
    fs::create_dir_all(&notes_dir)?;

    // Open workspace first (as the daemon does on startup, setting search-index-version = 1).
    let workspace = FolderWorkspace::open(&db_path, &notes_dir)?;

    let low_uuid = Uuid::parse_str("00000000-0000-0000-0000-000000000001")?;
    let high_uuid = Uuid::parse_str("ffffffff-ffff-ffff-ffff-ffffffffffff")?;
    let path = WorkspacePath::parse("conflict.md")?;

    // Write conflicting catalog entries via CheckpointStore (simulating P2P sync where the
    // deterministic winner low_uuid is already local, and a conflicting remote catalog claim
    // high_uuid arrives before note/<high_uuid> downloads).
    {
        let mut store = CheckpointStore::open(&db_path)?;
        let cat_cp = store.load(CATALOG_ROOM)?;
        let cat = Catalog::load(&cat_cp.document)?;
        cat.insert(&cat_cp.document, low_uuid, &path)?;
        let note_cp = store.load(&format!("note/{low_uuid}"))?;
        note_cp
            .document
            .get_text("content")
            .insert(0, "# Winner Content\nFrom lowest UUID.\n")?;
        note_cp
            .document
            .get_map("note")
            .insert("updated_at_ms", 1_700_000_000_001_i64)?;
        note_cp.document.commit();
        store.save_all(&[
            (CATALOG_ROOM, &cat_cp),
            (&format!("note/{low_uuid}"), &note_cp),
        ])?;

        let cat_cp2 = store.load(CATALOG_ROOM)?;
        let cat2 = Catalog::load(&cat_cp2.document)?;
        cat2.insert(&cat_cp2.document, high_uuid, &path)?;
        store.save(CATALOG_ROOM, &cat_cp2)?;
    }

    // Even after reconcile_files(), resolve_catalog_conflicts keeps high_uuid waiting
    // because note/<high_uuid> is not downloaded yet (folder.rs:1561).
    let _ = workspace.reconcile_files();

    // Note is live in `list_live_notes`:
    let (_, listed) = workspace.list_live_notes(None)?;
    assert_eq!(listed.len(), 1, "listed: {listed:?}");
    assert_eq!(listed[0].path, "/conflict");

    // Intent: reading `/conflict` must resolve to the deterministic winner `low_uuid`,
    // just like `Catalog::claims()` / pre-067c622 `read_live_note` did.
    let outcome =
        workspace.read_note_by_logical_path("/conflict", None, None, false, &workspace.peer()?)?;
    match outcome {
        ReadNoteOutcome::Found { text, .. } => {
            assert!(
                text.contains("Winner Content"),
                "expected winner content, got: {text:?}"
            );
        }
        ReadNoteOutcome::Missing { logical, .. } => {
            panic!(
                "BUG: read_note_by_logical_path returned Missing for {logical} even though `/conflict` is live in list_live_notes and note/{low_uuid} exists locally!"
            );
        }
        ReadNoteOutcome::InvalidPath(err) => panic!("unexpected invalid path: {err}"),
    }
    Ok(())
}

#[test]
fn repro_out_of_order_note_then_catalog_save_loses_updated_at_ms_in_list_live_notes() -> Result<()>
{
    let fixture = tempdir()?;
    let db_path = fixture.path().join("workspace.sqlite");
    let notes_dir = fixture.path().join("notes");
    fs::create_dir_all(&notes_dir)?;

    let workspace = FolderWorkspace::open(&db_path, &notes_dir)?;
    drop(workspace);

    let note_uuid = Uuid::new_v4();
    let path = WorkspacePath::parse("out-of-order.md")?;
    let expected_ts = 1_734_567_890_123_i64;

    {
        let mut store = CheckpointStore::open(&db_path)?;
        // Save the note room BEFORE CATALOG_ROOM in a separate transaction.
        let note_cp = RoomCheckpoint {
            document: LoroDoc::new(),
            confirmed_coverage: None,
        };
        note_cp
            .document
            .get_text("content")
            .insert(0, "# Out of Order\n#urgent\n")?;
        note_cp
            .document
            .get_map("note")
            .insert("updated_at_ms", expected_ts)?;
        note_cp.document.commit();
        store.save(&format!("note/{note_uuid}"), &note_cp)?;

        // Then save CATALOG_ROOM in a separate transaction.
        let cat_cp = store.load(CATALOG_ROOM)?;
        let cat = Catalog::load(&cat_cp.document)?;
        cat.insert(&cat_cp.document, note_uuid, &path)?;
        store.save(CATALOG_ROOM, &cat_cp)?;
    }

    // Reopening FolderWorkspace still sees search-index-version == 1 and won't rebuild.
    let reopened = FolderWorkspace::open(&db_path, &notes_dir)?;

    let (_, items) = reopened.list_live_notes(None)?;
    assert_eq!(items.len(), 1, "expected 1 note in list, got: {items:?}");
    assert_eq!(
        items[0].updated_at_ms, expected_ts,
        "BUG: list_live_notes returned updated_at_ms={} instead of {expected_ts} because search_note was never populated when note/{note_uuid} was saved before catalog!",
        items[0].updated_at_ms
    );

    let store = CheckpointStore::open(&db_path)?;
    let mut store = store;
    let candidates = store.query_search_candidate_rooms(
        &serde_json::json!({
            "viewAs": "notes",
            "where": ["tags", "contains", "urgent"]
        }),
        None,
    )?;
    assert_eq!(
        candidates,
        Some(vec![format!("note/{note_uuid}")]),
        "BUG: search_note omitted note/{note_uuid} completely!"
    );
    Ok(())
}

#[test]
fn repro_list_live_notes_diverges_from_read_when_sibling_note_lacks_checkpoint() -> Result<()> {
    let fixture = tempdir()?;
    let db_path = fixture.path().join("workspace.sqlite");
    let notes_dir = fixture.path().join("notes");
    fs::create_dir_all(&notes_dir)?;

    let folder_md_uuid = Uuid::new_v4();
    let folder_readme_uuid = Uuid::new_v4();
    let folder_md = WorkspacePath::parse("projects.md")?;
    let folder_readme = WorkspacePath::parse("projects/README.md")?;

    {
        let mut store = CheckpointStore::open(&db_path)?;
        let cat_cp = store.load(CATALOG_ROOM)?;
        let cat = Catalog::load(&cat_cp.document)?;
        cat.insert(&cat_cp.document, folder_md_uuid, &folder_md)?;
        cat.insert(&cat_cp.document, folder_readme_uuid, &folder_readme)?;

        let readme_cp = RoomCheckpoint {
            document: LoroDoc::new(),
            confirmed_coverage: None,
        };
        readme_cp
            .document
            .get_text("content")
            .insert(0, "# Projects README\n")?;
        readme_cp
            .document
            .get_map("note")
            .insert("updated_at_ms", 1_700_000_000_000_i64)?;
        readme_cp.document.commit();

        store.save_all(&[
            (CATALOG_ROOM, &cat_cp),
            (&format!("note/{folder_readme_uuid}"), &readme_cp),
        ])?;
    }

    let workspace = FolderWorkspace::open(&db_path, &notes_dir)?;
    let (_, listed) = workspace.list_live_notes(None)?;
    assert_eq!(listed.len(), 1);
    let listed_path = listed[0].path.clone();

    // `spiti read` on whatever path `spiti list` advertised MUST find that note!
    let outcome =
        workspace.read_note_by_logical_path(&listed_path, None, None, false, &workspace.peer()?)?;
    match outcome {
        ReadNoteOutcome::Found { text, .. } => {
            assert!(text.contains("Projects README"));
        }
        ReadNoteOutcome::Missing { logical, .. } => {
            panic!(
                "BUG: list_live_notes advertised logical path {listed_path:?} for `projects/README.md`, but read_note_by_logical_path({logical}) returned Missing because list_live_notes built PathResolver without `projects.md` (no checkpoint yet) while read_note_by_logical_path included `projects.md`!"
            );
        }
        ReadNoteOutcome::InvalidPath(e) => panic!("invalid path: {e}"),
    }
    Ok(())
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn repro_concurrent_read_overwrites_newer_session_baseline_from_edit() -> Result<()> {
    let fixture = tempdir()?;
    let db_path = fixture.path().join("workspace.sqlite");
    let notes_dir = fixture.path().join("notes");
    fs::create_dir_all(&notes_dir)?;

    // Create 64 bulk notes so `reconcile_files` does real chunked Loro work inside `store.lock()`
    // naturally (without any synthetic locking).
    for i in 0..64 {
        fs::write(
            notes_dir.join(format!("bulk-{i:04}.md")),
            format!("# Bulk {i}\nBody {i}\n"),
        )?;
    }

    let workspace = Arc::new(FolderWorkspace::open(&db_path, &notes_dir)?);
    let peer = Arc::new(workspace.peer()?);
    peer.create_group("Personal".into(), "Alex".into(), false)?;
    peer.save_note("race.md".into(), "# Race\nInitial content V1\n".into())?;

    let manager = Arc::new(GroupManager::from_single(
        Arc::clone(&workspace),
        Arc::clone(&peer),
        notes_dir.clone(),
    )?);
    let sock_path = fixture.path().join("spiti.sock");
    let server = ControlSocketServer::bind(&sock_path, Arc::clone(&manager))?;
    let server_task = tokio::spawn(async move {
        let _ = server.run().await;
    });

    let mut regressed_round = None;
    for round in 0..60 {
        let prep_patches: OrderedPatches = serde_json::from_value(serde_json::json!({
            "/race": {
                "content": format!("Round {round} V1"),
                "force": ["skip-read-check"]
            }
        }))?;
        let prep_resp = tree_edit::apply_tree_edit(
            &workspace,
            &peer,
            &tokio::sync::Mutex::new(()),
            prep_patches,
            false,
            &Default::default(),
            None,
            Some("other-session"),
        )
        .await?;
        assert!(!prep_resp.has_blocked(), "prep blocked: {prep_resp:?}");

        // Modify bulk files on disk so a real background `reconcile_files()` holds `store.lock()`
        // during its chunk while Read and Edit race on the socket.
        for i in 0..64 {
            fs::write(
                notes_dir.join(format!("bulk-{i:04}.md")),
                format!("# Bulk {i}\nRound {round} body {i}\n"),
            )?;
        }

        let ws_bg = Arc::clone(&workspace);
        let barrier = Arc::new(Barrier::new(2));
        let b2 = Arc::clone(&barrier);
        let reconcile_handle = std::thread::spawn(move || {
            b2.wait();
            let _ = ws_bg.reconcile_files();
        });
        barrier.wait();

        let sock_read = sock_path.clone();
        let sock_edit = sock_path.clone();
        let read_fut = tokio::spawn(async move {
            let mut stream = UnixStream::connect(&sock_read).await.unwrap();
            let req = serde_json::to_string(&ControlRequest::Read {
                group: None,
                path: "/race".into(),
                depth: None,
                session_id: Some("session-S".into()),
                structured: false,
            })
            .unwrap();
            stream.write_all(req.as_bytes()).await.unwrap();
            stream.write_all(b"\n").await.unwrap();
            stream.flush().await.unwrap();
            let mut line = String::new();
            let mut r = BufReader::new(stream);
            r.read_line(&mut line).await.unwrap();
            serde_json::from_str::<serde_json::Value>(&line).unwrap()
        });

        tokio::time::sleep(Duration::from_millis(2)).await;

        let edit_fut = tokio::spawn(async move {
            let mut stream = UnixStream::connect(&sock_edit).await.unwrap();
            let patches: OrderedPatches = serde_json::from_value(serde_json::json!({
                "/race": {
                    "replace": {
                        "old": format!("Round {round} V1"),
                        "new": format!("Round {round} V2")
                    }
                }
            }))
            .unwrap();
            let req = serde_json::to_string(&ControlRequest::TreeEdit {
                group: None,
                patches,
                dry_run: false,
                force: vec![],
                session: None,
                baseline_session_id: Some("session-S".into()),
            })
            .unwrap();
            stream.write_all(req.as_bytes()).await.unwrap();
            stream.write_all(b"\n").await.unwrap();
            stream.flush().await.unwrap();
            let mut line = String::new();
            let mut r = BufReader::new(stream);
            r.read_line(&mut line).await.unwrap();
            serde_json::from_str::<serde_json::Value>(&line).unwrap()
        });

        reconcile_handle.join().unwrap();
        let (read_resp, edit_resp) = tokio::join!(read_fut, edit_fut);
        let read_resp = read_resp?;
        let edit_resp = edit_resp?;
        assert_eq!(read_resp["ok"], true);
        assert_eq!(edit_resp["ok"], true);

        let mut stream = UnixStream::connect(&sock_path).await?;
        let overwrite_patches: OrderedPatches = serde_json::from_value(serde_json::json!({
            "/race": {
                "content": format!("Round {round} V3")
            }
        }))?;
        let req = serde_json::to_string(&ControlRequest::TreeEdit {
            group: None,
            patches: overwrite_patches,
            dry_run: false,
            force: vec![],
            session: None,
            baseline_session_id: Some("session-S".into()),
        })?;
        stream.write_all(req.as_bytes()).await?;
        stream.write_all(b"\n").await?;
        stream.flush().await?;
        let mut line = String::new();
        let mut r = BufReader::new(stream);
        timeout(Duration::from_secs(2), r.read_line(&mut line)).await??;
        let overwrite_resp: serde_json::Value = serde_json::from_str(&line)?;
        if overwrite_resp["results"][0]["status"] == "conflict" {
            regressed_round = Some((round, read_resp, edit_resp, overwrite_resp));
            break;
        }
    }

    server_task.abort();
    if let Some((round, read_resp, edit_resp, overwrite_resp)) = regressed_round {
        panic!(
            "BUG on round {round}: concurrent Read + Edit in session-S regressed session_read_baseline backwards! read_resp={read_resp}, edit_resp={edit_resp}, subsequent overwrite_resp={overwrite_resp}"
        );
    }
    Ok(())
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn repro_read_with_session_id_still_blocks_on_store_lock_during_reconcile() -> Result<()> {
    let fixture = tempdir()?;
    let db_path = fixture.path().join("workspace.sqlite");
    let notes_dir = fixture.path().join("notes");
    fs::create_dir_all(&notes_dir)?;

    // 64 dirty notes fit in a single reconcile chunk; reconciling them takes measurable time
    // inside `store.lock()` (real daemon scenario when a folder sync/import modifies 64 notes).
    for i in 0..64 {
        fs::write(
            notes_dir.join(format!("note-{i:04}.md")),
            format!("# Note {i}\nBody {i}\n"),
        )?;
    }

    let workspace = Arc::new(FolderWorkspace::open(&db_path, &notes_dir)?);
    let peer = Arc::new(workspace.peer()?);
    peer.create_group("Personal".into(), "Alex".into(), false)?;
    workspace.reconcile_files()?;

    // Mutate all 64 notes externally on disk so the next `reconcile_files()` chunk actually holds `store.lock()`.
    for i in 0..64 {
        fs::write(
            notes_dir.join(format!("note-{i:04}.md")),
            format!("# Note {i}\nUpdated Body {i}\n{}\n", "x".repeat(4096)),
        )?;
    }

    let manager = Arc::new(GroupManager::from_single(
        Arc::clone(&workspace),
        Arc::clone(&peer),
        notes_dir.clone(),
    )?);
    let sock_path = fixture.path().join("spiti.sock");
    let server = ControlSocketServer::bind(&sock_path, Arc::clone(&manager))?;
    let server_task = tokio::spawn(async move {
        let _ = server.run().await;
    });

    let ws_bg = Arc::clone(&workspace);
    let reconcile_task = tokio::task::spawn_blocking(move || ws_bg.reconcile_files());
    tokio::time::sleep(Duration::from_millis(5)).await;

    // First read without session_id (fast, lock-free on store):
    let t_no_sid = Instant::now();
    let mut s1 = UnixStream::connect(&sock_path).await?;
    let r1 = serde_json::to_string(&ControlRequest::Read {
        group: None,
        path: "/note-0000".into(),
        depth: None,
        session_id: None,
        structured: false,
    })?;
    s1.write_all(r1.as_bytes()).await?;
    s1.write_all(b"\n").await?;
    s1.flush().await?;
    let mut line1 = String::new();
    BufReader::new(s1).read_line(&mut line1).await?;
    let elapsed_no_sid = t_no_sid.elapsed();

    // Second read WITH session_id (what real `spiti read` CLI always passes in sessions!):
    let t_with_sid = Instant::now();
    let mut s2 = UnixStream::connect(&sock_path).await?;
    let r2 = serde_json::to_string(&ControlRequest::Read {
        group: None,
        path: "/note-0001".into(),
        depth: None,
        session_id: Some("cli-session-1".into()),
        structured: false,
    })?;
    s2.write_all(r2.as_bytes()).await?;
    s2.write_all(b"\n").await?;
    s2.flush().await?;
    let mut line2 = String::new();
    BufReader::new(s2).read_line(&mut line2).await?;
    let elapsed_with_sid = t_with_sid.elapsed();

    reconcile_task.await??;
    server_task.abort();

    eprintln!(
        "reconcile concurrency timings: no_session_id={elapsed_no_sid:?}, with_session_id={elapsed_with_sid:?}"
    );
    assert!(
        elapsed_with_sid < Duration::from_millis(50),
        "BUG: ControlRequest::Read with session_id contended on store.lock() during reconcile_files() and took {elapsed_with_sid:?} (vs {elapsed_no_sid:?} without session_id)"
    );
    Ok(())
}

#[test]
fn repro_torn_read_structured_json_misses_atomically_created_child() -> Result<()> {
    let fixture = tempdir()?;
    let db_path = fixture.path().join("workspace.sqlite");
    let notes_dir = fixture.path().join("notes");
    fs::create_dir_all(&notes_dir)?;

    let workspace = Arc::new(FolderWorkspace::open(&db_path, &notes_dir)?);
    let peer = Arc::new(workspace.peer()?);
    peer.create_group("Personal".into(), "Alex".into(), false)?;
    peer.save_note("parent/README.md".into(), "# Parent\n".into())?;

    let stop = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let stop_w = Arc::clone(&stop);
    let peer_w = Arc::clone(&peer);
    let writer = std::thread::spawn(move || {
        let mut i = 0usize;
        while !stop_w.load(std::sync::atomic::Ordering::Relaxed) {
            i += 1;
            let child_path = format!("parent/child-{i}.md");
            let child_md = format!("---\nstatus: open\n---\n\n# Child {i}\nBody {i}\n");
            let parent_md = format!("# Parent\n\n## Tasks\n\n- [child-{i}.md]\n");
            let _ = peer_w.apply_workspace_changes(
                vec![
                    PeerNoteWrite {
                        path: "parent/README.md".into(),
                        markdown: parent_md,
                    },
                    PeerNoteWrite {
                        path: child_path,
                        markdown: child_md,
                    },
                ],
                vec![],
            );
            if i >= 400 {
                break;
            }
        }
    });

    let mut torn = None;
    for _ in 0..2000 {
        if let ReadNoteOutcome::Found {
            text,
            structured: Some(map),
            ..
        } = workspace.read_note_by_logical_path(
            "/parent",
            None,
            Some(1),
            true,
            &workspace.peer()?,
        )? {
            if text.contains("child-") {
                let items = map["content"]
                    .as_array()
                    .and_then(|arr| arr.iter().find_map(|b| b.get("items")))
                    .and_then(|v| v.as_array());
                if let Some(items) = items
                    && let Some(first) = items.first()
                {
                    if first.get("status").is_none() {
                        torn = Some((text, serde_json::Value::Object(map)));
                        break;
                    }
                }
            }
        }
    }
    stop.store(true, std::sync::atomic::Ordering::Relaxed);
    writer.join().unwrap();

    if let Some((text, json)) = torn {
        panic!(
            "BUG: torn snapshot in read_note_by_logical_path: parent text references atomically committed child ({text:?}), but structured JSON missed child's frontmatter/content because search_catalog_entries() and reader.load() were not in one SQLite read transaction: {json}"
        );
    }
    Ok(())
}

#[test]
fn probe_list_all_symlinks_and_d_type_and_reconcile_edge_cases() -> Result<()> {
    let fixture = tempdir()?;
    let db_path = fixture.path().join("workspace.sqlite");
    let notes_dir = fixture.path().join("notes");
    let outside_dir = fixture.path().join("outside");
    fs::create_dir_all(notes_dir.join("sub"))?;
    fs::create_dir_all(&outside_dir)?;

    fs::write(notes_dir.join("valid.md"), "# Valid\n")?;
    fs::write(notes_dir.join("pic.png"), [1u8, 2, 3, 4])?;
    fs::write(
        notes_dir.join("sub/.settings.json"),
        "{\"sort\":\"title\"}\n",
    )?;
    fs::write(outside_dir.join("secret.md"), "# Secret\n")?;

    symlink(
        outside_dir.join("secret.md"),
        notes_dir.join("symlinked.md"),
    )?;
    symlink(&outside_dir, notes_dir.join("symlinked_dir"))?;
    symlink(
        outside_dir.join("secret.md"),
        notes_dir.join(".settings.json"),
    )?;
    symlink(
        notes_dir.join("does-not-exist.md"),
        notes_dir.join("broken.md"),
    )?;

    fs::create_dir_all(notes_dir.join("dir.md"))?;
    fs::write(notes_dir.join("dir.md/inner.md"), "# Inner\n")?;
    fs::create_dir_all(notes_dir.join("weird/.settings.json"))?;
    fs::write(notes_dir.join("weird/.settings.json/fake.md"), "# Fake\n")?;

    let root = MarkdownRoot::open(&notes_dir)?;
    let all = root.list_all()?;
    assert_eq!(all.notes, root.list()?, "notes mismatch");
    assert_eq!(all.assets, root.list_assets()?, "assets mismatch");
    assert_eq!(all.settings, root.list_settings()?, "settings mismatch");

    let workspace = FolderWorkspace::open(&db_path, &notes_dir)?;
    workspace.reconcile_files()?;
    let (_, listed) = workspace.list_live_notes(None)?;
    let paths: Vec<_> = listed.iter().map(|i| i.path.as_str()).collect();
    assert_eq!(paths, vec!["/dir.md/inner", "/valid"]);
    Ok(())
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn repro_case_only_move_between_list_all_and_store_lock_gets_reverted_on_apfs() -> Result<()>
{
    let fixture = tempdir()?;
    let db_path = fixture.path().join("workspace.sqlite");
    let notes_dir = fixture.path().join("notes");
    fs::create_dir_all(&notes_dir)?;

    // Check if the test filesystem is case-insensitive (macOS APFS default).
    fs::write(notes_dir.join("CaseProbe.tmp"), "x")?;
    let case_insensitive = notes_dir.join("caseprobe.tmp").exists();
    fs::remove_file(notes_dir.join("CaseProbe.tmp"))?;
    if !case_insensitive {
        return Ok(());
    }

    // Populate empty subdirectories (< 64 notes total -> single chunk!) so `list_all()`
    // spends ~1-2ms walking outside `store.lock()`, exposing the pre-lock window.
    for i in 0..300 {
        fs::create_dir_all(notes_dir.join(format!("dir-{i:04}")))?;
    }
    fs::write(notes_dir.join("AlphaNote.md"), "# Alpha\nBody\n")?;

    let workspace = Arc::new(FolderWorkspace::open(&db_path, &notes_dir)?);
    let peer = Arc::new(workspace.peer()?);
    peer.create_group("Personal".into(), "Alex".into(), false)?;
    workspace.reconcile_files()?;

    // Verify initial path is `/AlphaNote`.
    let (_, initial) = workspace.list_live_notes(Some("/alphanote"))?;
    assert_eq!(initial[0].path, "/AlphaNote");

    // Race `reconcile_files()` (which walks disk via `list_all()` OUTSIDE `store.lock()`)
    // against `spiti mv /AlphaNote /alphanote` (or rename back and forth).
    let mut reverted = None;
    let edit_lock = Arc::new(tokio::sync::Mutex::new(()));
    for round in 0..30 {
        let (from, to, expected_after) = if round % 2 == 0 {
            ("/AlphaNote", "/alphanote", "/alphanote")
        } else {
            ("/alphanote", "/AlphaNote", "/AlphaNote")
        };

        let ws_rec = Arc::clone(&workspace);
        let rec_handle = std::thread::spawn(move || ws_rec.reconcile_files());

        // Small jitter to land between `list_all()` and `store.lock()`.
        tokio::time::sleep(Duration::from_micros(100 * ((round % 10) as u64 + 1))).await;
        let mv_resp = tree_edit::apply_move(
            &workspace,
            &peer,
            &edit_lock,
            from,
            to,
            false,
            &Default::default(),
            None,
            None,
        )
        .await?;
        assert!(!mv_resp.has_blocked(), "move blocked: {mv_resp:?}");

        rec_handle.join().unwrap()?;

        let (_, after) = workspace.list_live_notes(Some("/alphanote"))?;
        if after.len() != 1 || after[0].path != expected_after {
            reverted = Some((round, from, to, expected_after, after));
            break;
        }
    }

    if let Some((round, from, to, expected_after, after)) = reverted {
        panic!(
            "BUG on round {round}: `spiti mv {from} {to}` ran between `list_all()` (outside store.lock()) and `reconcile_note_batch()`, causing APFS case-insensitive read of stale listing path to revert catalog to {after:?} instead of {expected_after}!"
        );
    }
    Ok(())
}

#[test]
fn probe_empty_notes_and_read_json_depth() -> Result<()> {
    let fixture = tempdir()?;
    let db_path = fixture.path().join("workspace.sqlite");
    let notes_dir = fixture.path().join("notes");
    fs::create_dir_all(&notes_dir)?;
    fs::write(notes_dir.join("empty.md"), "")?;

    let workspace = FolderWorkspace::open(&db_path, &notes_dir)?;
    workspace.reconcile_files()?;

    let (_, listed) = workspace.list_live_notes(None)?;
    assert_eq!(listed.len(), 1);
    assert_eq!(listed[0].path, "/empty");
    assert_ne!(listed[0].updated_at_ms, 0);

    let outcome = workspace.read_note_by_logical_path(
        "/empty",
        Some("s1"),
        Some(1),
        true,
        &workspace.peer()?,
    )?;
    match outcome {
        ReadNoteOutcome::Found {
            display_path,
            text,
            structured,
            ..
        } => {
            assert_eq!(display_path, "/empty");
            assert_eq!(text, "");
            assert!(structured.is_some());
        }
        _ => panic!("expected empty note to be found"),
    }
    Ok(())
}

#[test]
fn discovery_hides_archived_subtrees_but_exact_reads_still_open_them() -> Result<()> {
    let fixture = tempdir()?;
    let notes = fixture.path().join("notes");
    fs::create_dir_all(notes.join("archive"))?;
    fs::write(
        notes.join("archive.md"),
        "---\narchived: true\n...\n# Archive\n",
    )?;
    fs::write(
        notes.join("archive/child.md"),
        "# Archived child\n\nPrivate fixture body.\n",
    )?;
    fs::write(
        notes.join("live.md"),
        "# Live\n\n- [Linked fixture](archive/child.md)\n",
    )?;
    let database = fixture.path().join("workspace.sqlite");
    let workspace = FolderWorkspace::open(&database, &notes)?;
    workspace.reconcile_files()?;

    let (_, listed) = workspace.list_live_notes(None)?;
    assert_eq!(
        listed
            .iter()
            .map(|note| note.path.as_str())
            .collect::<Vec<_>>(),
        ["/live"]
    );
    assert!(workspace.list_live_notes(Some("/archive"))?.1.is_empty());

    let exact = workspace.read_note_by_logical_path(
        "/archive/child",
        None,
        None,
        false,
        &workspace.peer()?,
    )?;
    assert!(matches!(exact, ReadNoteOutcome::Found { text, .. }
        if text.contains("Private fixture body")));

    let expanded =
        workspace.read_note_by_logical_path("/live", None, Some(2), true, &workspace.peer()?)?;
    assert!(
        matches!(expanded, ReadNoteOutcome::Found { structured: Some(body), .. }
        if !serde_json::Value::Object(body.clone()).to_string().contains("Private fixture body")
            && !serde_json::Value::Object(body.clone()).to_string().contains("Linked fixture"))
    );

    fs::write(notes.join("archive.md"), "# Restored\n")?;
    workspace.reconcile_files()?;
    assert_eq!(workspace.list_live_notes(Some("/archive"))?.1.len(), 2);
    fs::write(
        notes.join("archive.md"),
        "---\narchived: true\n...\n# Archive\n",
    )?;
    workspace.reconcile_files()?;
    {
        let mut store = CheckpointStore::open(&database)?;
        let checkpoint = store.load(CATALOG_ROOM)?;
        let catalog = Catalog::load(&checkpoint.document)?;
        let archived_parent = catalog
            .entries()
            .find(|entry| entry.path.as_str() == "archive.md")
            .expect("catalog contains the archived parent");
        catalog.delete(&checkpoint.document, archived_parent.document)?;
        store.save(CATALOG_ROOM, &checkpoint)?;
    }
    let (_, after_parent_removal) = workspace.list_live_notes(None)?;
    assert_eq!(
        after_parent_removal
            .iter()
            .map(|note| note.path.as_str())
            .collect::<Vec<_>>(),
        ["/archive/child", "/live"],
    );
    Ok(())
}
