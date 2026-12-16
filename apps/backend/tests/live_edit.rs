use std::sync::Arc;

use anyhow::Result;
use spiti::{
    control_socket::{ControlRequest, ControlSocketServer},
    daemon::GroupManager,
    live_edit::{
        EditAfter, EditBase, EditItem, EditRequest, EditSession, MergeOutcome, PathLocks,
        apply_edit_request, has_frontmatter_lock, sha256_hex, three_way_merge,
    },
    workspace_peer::FolderWorkspace,
};
use tempfile::tempdir;
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    net::UnixStream,
};

#[test]
fn detects_yaml_frontmatter_lock() {
    assert!(has_frontmatter_lock("---\nlock: true\n---\n# Secret\n"));
    assert!(has_frontmatter_lock(
        "---\ntitle: Foo\nlock: \"true\"\n---\nBody"
    ));
    assert!(!has_frontmatter_lock("---\nlock: false\n---\n# Open\n"));
    assert!(!has_frontmatter_lock("# No frontmatter\nlock: true\n"));
}

#[test]
fn three_way_merge_preserves_non_overlapping_and_flags_conflicts() {
    let base = "# Kitchen\n- Line A\n- Line B\n- Line C\n";
    let human = "# Kitchen\n- Line A (edited by Marina)\n- Line B\n- Line C\n";
    let agent = "# Kitchen\n- Line A\n- Line B\n- Line C\n- Porcelain comparison\n";
    match three_way_merge(base, human, agent) {
        MergeOutcome::Merged(text) => {
            assert!(text.contains("edited by Marina"));
            assert!(text.contains("Porcelain comparison"));
        }
        other => panic!("expected clean merge, got {other:?}"),
    }

    let conflicting_agent = "# Kitchen\n- Line A (agent rewrite)\n- Line B\n- Line C\n";
    assert!(matches!(
        three_way_merge(base, human, conflicting_agent),
        MergeOutcome::Conflict(_)
    ));
}

#[tokio::test]
async fn live_edit_enforces_lock_paths_conflicts_and_session_attribution() -> Result<()> {
    let dir = tempdir()?;
    let state = dir.path().join("state.sqlite");
    let markdown = dir.path().join("markdown");
    std::fs::create_dir_all(&markdown)?;

    let workspace = Arc::new(FolderWorkspace::open(&state, &markdown)?);
    let peer = Arc::new(workspace.peer()?);
    peer.create_group("Home".into(), "Agent".into(), true)?;
    let locks = PathLocks::default();

    // 1. Create an unlocked note and a locked note.
    let create_req = EditRequest {
        version: 1,
        id: "req-1".into(),
        session: Some(EditSession {
            id: "sess-a".into(),
            title: Some("Kitchen research".into()),
        }),
        force: vec![],
        edits: vec![
            EditItem {
                id: "e1".into(),
                path: "/projects/kitchen".into(),
                base: None,
                after: Some(EditAfter {
                    text: "# Kitchen\n- Measure counter\n- Pick sink\n".into(),
                }),
            },
            EditItem {
                id: "e2".into(),
                path: "/private/locked".into(),
                base: None,
                after: Some(EditAfter {
                    text: "---\nlock: true\n---\n# Locked\nDo not touch.\n".into(),
                }),
            },
            EditItem {
                id: "e3".into(),
                path: ".household.json".into(),
                base: None,
                after: Some(EditAfter { text: "{}".into() }),
            },
            EditItem {
                id: "e4".into(),
                path: "../escape".into(),
                base: None,
                after: Some(EditAfter {
                    text: "nope".into(),
                }),
            },
        ],
    };
    let resp = apply_edit_request(&workspace, &peer, &locks, create_req, Some(0)).await?;
    assert_eq!(resp.results[0].status, "applied");
    assert_eq!(resp.results[1].status, "applied");
    assert_eq!(resp.results[2].status, "forbidden_path");
    assert_eq!(resp.results[3].status, "forbidden_path");

    // On-disk projection updated cleanly.
    let on_disk = std::fs::read_to_string(markdown.join("projects/kitchen.md"))?;
    assert!(on_disk.contains("Pick sink"));

    // 2. Attempt to edit locked note -> refused.
    let locked_text = "---\nlock: true\n---\n# Locked\nDo not touch.\n";
    let lock_req = EditRequest {
        version: 1,
        id: "req-2".into(),
        session: Some(EditSession {
            id: "sess-b".into(),
            title: Some("Second session".into()),
        }),
        force: vec![],
        edits: vec![EditItem {
            id: "e1".into(),
            path: "/private/locked".into(),
            base: Some(EditBase {
                sha256: sha256_hex(locked_text),
                text: locked_text.into(),
            }),
            after: Some(EditAfter {
                text: "---\nlock: true\n---\n# Hacked\n".into(),
            }),
        }],
    };
    let lock_resp = apply_edit_request(&workspace, &peer, &locks, lock_req, Some(0)).await?;
    assert_eq!(lock_resp.results[0].status, "locked");
    assert_eq!(
        std::fs::read_to_string(markdown.join("private/locked.md"))?,
        locked_text
    );

    // 3. Concurrent non-overlapping human edit merges cleanly; overlapping conflict preserves human edit.
    let base_text = "# Kitchen\n- Measure counter\n- Pick sink\n";
    peer.save_note(
        "projects/kitchen.md".into(),
        "# Kitchen\n- Measure counter (done by Marina)\n- Pick sink\n".into(),
    )?;
    let merge_req = EditRequest {
        version: 1,
        id: "req-3".into(),
        session: Some(EditSession {
            id: "sess-b".into(),
            title: Some("Tile options".into()),
        }),
        force: vec![],
        edits: vec![EditItem {
            id: "e1".into(),
            path: "/projects/kitchen".into(),
            base: Some(EditBase {
                sha256: sha256_hex(base_text),
                text: base_text.into(),
            }),
            after: Some(EditAfter {
                text: "# Kitchen\n- Measure counter\n- Pick sink\n- Compare porcelain tiles\n"
                    .into(),
            }),
        }],
    };
    let merge_resp = apply_edit_request(&workspace, &peer, &locks, merge_req, Some(0)).await?;
    assert_eq!(merge_resp.results[0].status, "merged");
    let merged = merge_resp.results[0].text.as_deref().unwrap_or("");
    assert!(merged.contains("done by Marina"));
    assert!(merged.contains("Compare porcelain tiles"));

    // Overlapping edit against stale base returns conflict and preserves current note.
    let conflict_req = EditRequest {
        version: 1,
        id: "req-4".into(),
        session: Some(EditSession {
            id: "sess-c".into(),
            title: Some("Conflicting session".into()),
        }),
        force: vec![],
        edits: vec![EditItem {
            id: "e1".into(),
            path: "/projects/kitchen".into(),
            base: Some(EditBase {
                sha256: sha256_hex(base_text),
                text: base_text.into(),
            }),
            after: Some(EditAfter {
                text: "# Kitchen\n- Measure counter (agent overwrite)\n- Pick sink\n".into(),
            }),
        }],
    };
    let conflict_resp =
        apply_edit_request(&workspace, &peer, &locks, conflict_req, Some(0)).await?;
    assert_eq!(conflict_resp.results[0].status, "conflict");
    assert!(
        conflict_resp.results[0]
            .current_text
            .as_deref()
            .unwrap_or("")
            .contains("done by Marina")
    );

    // Verify Changes history records distinct agent sessions cleanly.
    let changes = peer.note_changes("projects/kitchen.md".into())?;
    assert!(
        changes
            .iter()
            .any(|c| c.agent_session_id.as_deref() == Some("sess-a")
                && c.agent_session_title.as_deref() == Some("Kitchen research"))
    );
    assert!(
        changes
            .iter()
            .any(|c| c.agent_session_id.as_deref() == Some("sess-b")
                && c.agent_session_title.as_deref() == Some("Tile options"))
    );

    // 4. Verify control Unix socket RPC end-to-end (`health`, `verify_peer`, `list`, `read`).
    let sock = dir.path().join("peer.sock");
    let manager = Arc::new(GroupManager::from_single(
        workspace.clone(),
        peer.clone(),
        dir.path().join("markdown"),
    )?);
    let server = ControlSocketServer::bind(&sock, manager)?;
    let task = tokio::spawn(async move {
        let _ = server.run().await;
    });

    let rpc = |req: ControlRequest| {
        let sock = sock.clone();
        async move {
            let mut stream = UnixStream::connect(&sock).await?;
            let mut bytes = serde_json::to_vec(&req)?;
            bytes.push(b'\n');
            stream.write_all(&bytes).await?;
            let mut reader = BufReader::new(stream);
            let mut line = String::new();
            reader.read_line(&mut line).await?;
            Ok::<serde_json::Value, anyhow::Error>(serde_json::from_str(&line)?)
        }
    };

    let health = rpc(ControlRequest::Health { group: None }).await?;
    assert_eq!(health["ok"], true);
    let verify_ok = rpc(ControlRequest::VerifyPeer {
        endpoint_id: peer.endpoint_id(),
        group: None,
    })
    .await?;
    assert_eq!(verify_ok["authorized"], true);
    assert_eq!(verify_ok["member_name"], "Agent");
    let verify_bad = rpc(ControlRequest::VerifyPeer {
        endpoint_id: "0000000000000000000000000000000000000000000000000000000000000000".into(),
        group: None,
    })
    .await?;
    assert_eq!(verify_bad["authorized"], false);

    let listed = rpc(ControlRequest::List {
        group: None,
        prefix: None,
    })
    .await?;
    assert_eq!(listed["notes"].as_array().map(Vec::len), Some(2));
    let read_locked = rpc(ControlRequest::Read {
        group: None,
        path: "/private/locked".into(),
        depth: None,
        session_id: None,
    })
    .await?;
    assert_eq!(read_locked["locked"], true);

    // 5. Verify root & solo README pages resolve as logical paths in live_edit, list, and read RPCs.
    peer.save_note("projects/spiti/README.md".into(), "# Spiti\n".into())?;
    let readme_req = EditRequest {
        version: 1,
        id: "req-readme".into(),
        session: None,
        force: vec![],
        edits: vec![
            EditItem {
                id: "r1".into(),
                path: "/".into(),
                base: None,
                after: Some(EditAfter {
                    text: "# Home\n".into(),
                }),
            },
            EditItem {
                id: "r2".into(),
                path: "/projects/spiti".into(),
                base: Some(EditBase {
                    sha256: sha256_hex("# Spiti\n"),
                    text: "# Spiti\n".into(),
                }),
                after: Some(EditAfter {
                    text: "# Spiti Updated\n".into(),
                }),
            },
        ],
    };
    let readme_resp = apply_edit_request(&workspace, &peer, &locks, readme_req, Some(0)).await?;
    assert_eq!(readme_resp.results[0].status, "applied");
    assert_eq!(readme_resp.results[0].path, "/");
    assert_eq!(readme_resp.results[1].status, "applied");
    assert_eq!(readme_resp.results[1].path, "/projects/spiti");

    let listed_with_readme = rpc(ControlRequest::List {
        group: None,
        prefix: None,
    })
    .await?;
    let listed_paths: Vec<&str> = listed_with_readme["notes"]
        .as_array()
        .unwrap()
        .iter()
        .map(|n| n["path"].as_str().unwrap())
        .collect();
    assert!(listed_paths.contains(&"/"), "got: {listed_paths:?}");
    assert!(
        listed_paths.contains(&"/projects/spiti"),
        "got: {listed_paths:?}"
    );
    assert!(
        listed_paths
            .iter()
            .all(|p| !p.to_ascii_lowercase().contains("readme")),
        "README leaked in list: {listed_paths:?}"
    );

    let read_folder = rpc(ControlRequest::Read {
        group: None,
        path: "/projects/spiti".into(),
        depth: None,
        session_id: None,
    })
    .await?;
    assert_eq!(read_folder["exists"], true);
    assert_eq!(read_folder["path"], "/projects/spiti");

    task.abort();
    Ok(())
}
