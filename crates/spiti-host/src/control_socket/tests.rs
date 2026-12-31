use std::{
    fs,
    path::{Path, PathBuf},
    sync::Arc,
};

use anyhow::Result;
use notes_peer::{LocalNotes, workspace_path::AttachmentKind};
use tempfile::TempDir;
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    net::UnixStream,
};

use crate::{daemon::GroupManager, workspace_peer::FolderWorkspace};

use super::{server::current_euid, *};

async fn send_rpc(socket_path: &Path, request: &ControlRequest) -> Result<serde_json::Value> {
    let mut stream = UnixStream::connect(socket_path).await?;
    let mut line = serde_json::to_vec(request)?;
    line.push(b'\n');
    stream.write_all(&line).await?;
    stream.shutdown().await?;
    let mut reader = BufReader::new(stream);
    let mut out = String::new();
    reader.read_line(&mut out).await?;
    Ok(serde_json::from_str(&out)?)
}

fn setup_test_manager(dir: &TempDir) -> Result<(Arc<GroupManager>, PathBuf)> {
    let state_path = dir.path().join("state.loro");
    let md_dir = dir.path().join("markdown");
    fs::create_dir_all(&md_dir)?;
    let peer = Arc::new(LocalNotes::open(state_path.to_str().unwrap().to_owned())?);
    peer.create_group("Personal".into(), "Pablo".into(), true)?;
    let ws = Arc::new(FolderWorkspace::open(&state_path, &md_dir)?);
    let socket_path = dir.path().join("spiti.sock");
    let manager = Arc::new(GroupManager::from_single(ws, peer, md_dir)?);
    Ok((manager, socket_path))
}

#[tokio::test]
async fn control_socket_enforces_peer_uid_on_allowed_and_denied_requests() -> Result<()> {
    let dir = TempDir::new()?;
    let (manager, socket_path) = setup_test_manager(&dir)?;

    // 1. Allowed UID: ListGroups succeeds
    let server = ControlSocketServer::bind(&socket_path, manager.clone())?;
    let (shutdown_tx, shutdown_rx) = tokio::sync::oneshot::channel();
    let task = tokio::spawn(async move {
        let _ = server
            .run_until_shutdown(shutdown_rx, std::time::Duration::from_secs(2))
            .await;
    });

    let allowed = send_rpc(&socket_path, &ControlRequest::ListGroups).await?;
    assert_eq!(allowed["ok"], true);
    assert_eq!(allowed["groups"].as_array().map(Vec::len), Some(1));

    let _ = shutdown_tx.send(());
    let _ = task.await;

    // 2. Denied UID: socket rejects a mismatched account before dispatching
    let denied_uid = current_euid().wrapping_add(1);
    let denied_server =
        ControlSocketServer::bind(&socket_path, manager.clone())?.with_allowed_uid(denied_uid);
    let (shutdown_tx2, shutdown_rx2) = tokio::sync::oneshot::channel();
    let task2 = tokio::spawn(async move {
        let _ = denied_server
            .run_until_shutdown(shutdown_rx2, std::time::Duration::from_secs(2))
            .await;
    });

    let denied = send_rpc(&socket_path, &ControlRequest::ListGroups).await?;
    assert_eq!(denied["ok"], false);
    assert_eq!(denied["error"], "unauthorized");

    let _ = shutdown_tx2.send(());
    let _ = task2.await;
    Ok(())
}

#[tokio::test]
async fn control_socket_attachments_respects_kind_and_materialize() -> Result<()> {
    let dir = TempDir::new()?;
    let (manager, socket_path) = setup_test_manager(&dir)?;
    let entry = manager.resolve(None).await?;

    let src_audio = dir.path().join("memo.m4a");
    fs::write(&src_audio, b"rpc-audio-bytes")?;
    let src_img = dir.path().join("shot.png");
    fs::write(&src_img, b"rpc-image-bytes")?;

    let body = "# Voice\n\n![Memo](voice/memo.m4a)\n![Shot](voice/shot.png)\n";
    entry.workspace.with_checkpoint(|store, files| {
        let wp = notes_peer::workspace_path::WorkspacePath::parse("inbox/voice.md")?;
        crate::note_edit::write_live_note_to_store(store, files, &wp, body, None)?;
        notes_peer::workspace_ops::import_asset_from_file(
            store,
            Some(files),
            &src_audio,
            &notes_peer::workspace_path::AssetPath::parse("inbox/voice/memo.m4a")?,
        )?;
        notes_peer::workspace_ops::import_asset_from_file(
            store,
            Some(files),
            &src_img,
            &notes_peer::workspace_path::AssetPath::parse("inbox/voice/shot.png")?,
        )?;
        Ok(())
    })?;

    let server = ControlSocketServer::bind(&socket_path, manager)?;
    let (shutdown_tx, shutdown_rx) = tokio::sync::oneshot::channel();
    let task = tokio::spawn(async move {
        let _ = server
            .run_until_shutdown(shutdown_rx, std::time::Duration::from_secs(2))
            .await;
    });

    let without_mat = send_rpc(
        &socket_path,
        &ControlRequest::Attachments {
            group: None,
            path: "/inbox/voice".into(),
            kind: Some(AttachmentKind::Audio),
            materialize: false,
        },
    )
    .await?;
    assert_eq!(without_mat["ok"], true);
    assert_eq!(without_mat["path"], "/inbox/voice");
    let items = without_mat["attachments"].as_array().unwrap();
    assert_eq!(items.len(), 1);
    assert_eq!(items[0]["kind"], "audio");
    assert_eq!(items[0]["asset_path"], "inbox/voice/memo.m4a");
    assert!(items[0]["local_path"].is_null());

    let with_mat = send_rpc(
        &socket_path,
        &ControlRequest::Attachments {
            group: None,
            path: "/inbox/voice".into(),
            kind: Some(AttachmentKind::Audio),
            materialize: true,
        },
    )
    .await?;
    assert_eq!(with_mat["ok"], true);
    let mat_items = with_mat["attachments"].as_array().unwrap();
    assert_eq!(mat_items.len(), 1);
    let local_path = mat_items[0]["local_path"].as_str().unwrap();
    assert_eq!(fs::read(local_path)?, b"rpc-audio-bytes");

    let _ = shutdown_tx.send(());
    let _ = task.await;
    Ok(())
}

#[tokio::test]
async fn doctor_rpc_detects_and_repairs_broken_attachment() -> Result<()> {
    let dir = TempDir::new()?;
    let (manager, socket_path) = setup_test_manager(&dir)?;
    let entry = manager.resolve(None).await?;

    let src_img = dir.path().join("shot.png");
    fs::write(&src_img, b"rpc-png-bytes")?;
    entry.workspace.with_checkpoint(|store, files| {
        let wp = notes_peer::workspace_path::WorkspacePath::parse("projects/nav/foo.md")?;
        crate::note_edit::write_live_note_to_store(
            store,
            files,
            &wp,
            "# Foo\n\n![Shot](foo/shot.png)\n",
            None,
        )?;
        notes_peer::workspace_ops::import_asset_from_file(
            store,
            Some(files),
            &src_img,
            &notes_peer::workspace_path::AssetPath::parse("projects/foo/shot.png")?,
        )?;
        Ok(())
    })?;

    let server = ControlSocketServer::bind(&socket_path, manager)?;
    let (shutdown_tx, shutdown_rx) = tokio::sync::oneshot::channel();
    let task = tokio::spawn(async move {
        let _ = server
            .run_until_shutdown(shutdown_rx, std::time::Duration::from_secs(2))
            .await;
    });

    let check = send_rpc(
        &socket_path,
        &ControlRequest::Doctor {
            group: None,
            fix: false,
            prune_orphans: false,
        },
    )
    .await?;
    assert_eq!(check["ok"], true);
    assert_eq!(check["healthy"], false);
    assert_eq!(check["error_count"], 1);

    let fixed = send_rpc(
        &socket_path,
        &ControlRequest::Doctor {
            group: None,
            fix: true,
            prune_orphans: false,
        },
    )
    .await?;
    assert_eq!(fixed["ok"], true);
    assert_eq!(fixed["healthy"], true);
    assert_eq!(fixed["fixed_count"], 1);
    assert_eq!(fixed["error_count"], 0);
    assert_eq!(fixed["warning_count"], 0);

    let _ = shutdown_tx.send(());
    let _ = task.await;
    Ok(())
}

#[tokio::test]
async fn control_socket_drop_does_not_unlink_rebound_socket() -> Result<()> {
    let dir = TempDir::new()?;
    let (manager, socket_path) = setup_test_manager(&dir)?;

    let first = ControlSocketServer::bind(&socket_path, manager.clone())?;
    let second = ControlSocketServer::bind(&socket_path, manager)?;
    assert!(socket_path.exists());

    // Dropping the superseded server must NOT unlink the replacement server's live socket.
    drop(first);
    assert!(
        socket_path.exists(),
        "dropping a stale ControlSocketServer must not delete a rebound socket"
    );

    drop(second);
    assert!(
        !socket_path.exists(),
        "dropping the owning ControlSocketServer must clean up its socket"
    );
    Ok(())
}

#[test]
fn plugin_action_response_uses_action_ok_without_colliding_with_envelope_ok() -> Result<()> {
    let resp = ControlResponse::Ok {
        ok: true,
        body: serde_json::json!({
            "path": "/hello",
            "action_ok": false,
            "result": { "error": "plugin rejected input" },
        }),
    };
    let wire = serde_json::to_string(&resp)?;
    assert_eq!(
        wire.matches("\"ok\":").count(),
        1,
        "wire JSON must have exactly one top-level \"ok\" key: {wire}"
    );
    let parsed: serde_json::Value = serde_json::from_str(&wire)?;
    assert_eq!(parsed["ok"], true);
    assert_eq!(parsed["action_ok"], false);
    assert_eq!(parsed["result"]["error"], "plugin rejected input");
    Ok(())
}

#[tokio::test]
async fn group_resolution_errors_use_uniform_wire_code_across_all_rpcs() -> Result<()> {
    let dir = TempDir::new()?;
    let (manager, socket_path) = setup_test_manager(&dir)?;
    let server = ControlSocketServer::bind(&socket_path, manager)?;
    let (shutdown_tx, shutdown_rx) = tokio::sync::oneshot::channel();
    let task = tokio::spawn(async move {
        let _ = server
            .run_until_shutdown(shutdown_rx, std::time::Duration::from_secs(2))
            .await;
    });

    let missing = Some("does-not-exist".to_owned());
    for req in [
        ControlRequest::Health {
            group: missing.clone(),
        },
        ControlRequest::SearchEvaluate {
            group: missing.clone(),
            request: notes_peer::view_engine::SearchEvaluateRequest::default(),
        },
        ControlRequest::VerifyPeer {
            endpoint_id: "0000".into(),
            group: missing.clone(),
        },
        ControlRequest::List {
            group: missing,
            prefix: None,
        },
    ] {
        let resp = send_rpc(&socket_path, &req).await?;
        assert_eq!(resp["ok"], false, "unexpected response for {req:?}: {resp}");
        assert_eq!(
            resp["error"], "group_not_found",
            "all RPCs must return group_not_found for unknown selector: {resp}"
        );
    }

    let _ = shutdown_tx.send(());
    let _ = task.await;
    Ok(())
}
