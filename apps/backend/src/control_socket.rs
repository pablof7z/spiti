use std::{
    fs,
    os::unix::fs::PermissionsExt,
    path::{Path, PathBuf},
    sync::Arc,
};

use anyhow::{Context, Result};
use notes_peer::{LocalNotes, workspace_path::WorkspacePath};
use serde::{Deserialize, Serialize};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    net::{UnixListener, UnixStream},
};

use crate::{
    guarded_edit::{self, GuardedRequest},
    live_edit::{self, EditRequest, PathLocks, has_frontmatter_lock, sha256_hex},
    workspace_peer::FolderWorkspace,
};

const MAX_RPC_LINE_BYTES: usize = 5 * 1024 * 1024;

#[derive(Debug, Deserialize, Serialize)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum ControlRequest {
    Health,
    ListGroups,
    Guarded {
        group_id: uuid::Uuid,
        request: GuardedRequest,
    },
    SearchSnapshot {
        group_id: uuid::Uuid,
    },
    VerifyPeer {
        endpoint_id: String,
    },
    List {
        #[serde(default)]
        prefix: Option<String>,
    },
    Read {
        path: String,
    },
    Edit {
        request: EditRequest,
        #[serde(default)]
        pace_ms: Option<u64>,
    },
}

#[derive(Debug, Serialize)]
pub struct NoteListItem {
    pub path: String,
    pub locked: bool,
    pub updated_at_ms: i64,
}

#[derive(Debug, Serialize)]
#[serde(untagged)]
pub enum ControlResponse {
    Ok {
        ok: bool,
        #[serde(flatten)]
        body: serde_json::Value,
    },
    Error {
        ok: bool,
        error: String,
        message: String,
    },
}

pub struct ControlSocketServer {
    socket_path: PathBuf,
    listener: UnixListener,
    workspace: Arc<FolderWorkspace>,
    peer: Arc<LocalNotes>,
    path_locks: Arc<PathLocks>,
}

impl ControlSocketServer {
    pub fn bind(
        socket_path: &Path,
        workspace: Arc<FolderWorkspace>,
        peer: Arc<LocalNotes>,
    ) -> Result<Self> {
        if let Some(parent) = socket_path.parent() {
            fs::create_dir_all(parent)
                .with_context(|| format!("create control socket directory {:?}", parent))?;
        }
        if socket_path.exists() {
            let _ = fs::remove_file(socket_path);
        }
        let listener = UnixListener::bind(socket_path)
            .with_context(|| format!("bind control socket {:?}", socket_path))?;
        fs::set_permissions(socket_path, fs::Permissions::from_mode(0o660))
            .with_context(|| format!("chmod control socket {:?}", socket_path))?;
        Ok(Self {
            socket_path: socket_path.to_owned(),
            listener,
            workspace,
            peer,
            path_locks: Arc::new(PathLocks::default()),
        })
    }

    pub async fn run(self) -> Result<()> {
        loop {
            let (stream, _) = self.listener.accept().await?;
            let workspace = self.workspace.clone();
            let peer = self.peer.clone();
            let path_locks = self.path_locks.clone();
            tokio::spawn(async move {
                let _ = handle_connection(stream, workspace, peer, path_locks).await;
            });
        }
    }
}

impl Drop for ControlSocketServer {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.socket_path);
    }
}

async fn handle_connection(
    stream: UnixStream,
    workspace: Arc<FolderWorkspace>,
    peer: Arc<LocalNotes>,
    path_locks: Arc<PathLocks>,
) -> Result<()> {
    let (read_half, mut write_half) = stream.into_split();
    let mut reader = BufReader::new(read_half);
    let mut line = Vec::new();
    let read = read_bounded_line(&mut reader, &mut line, MAX_RPC_LINE_BYTES).await?;
    if read == 0 {
        return Ok(());
    }
    let response = match serde_json::from_slice::<ControlRequest>(&line) {
        Ok(req) => dispatch(req, &workspace, &peer, &path_locks).await,
        Err(err) => ControlResponse::Error {
            ok: false,
            error: "invalid_request".into(),
            message: err.to_string(),
        },
    };
    let mut payload = serde_json::to_vec(&response)?;
    payload.push(b'\n');
    write_half.write_all(&payload).await?;
    write_half.flush().await?;
    Ok(())
}

async fn read_bounded_line(
    reader: &mut BufReader<tokio::net::unix::OwnedReadHalf>,
    buf: &mut Vec<u8>,
    max_bytes: usize,
) -> Result<usize> {
    let mut total = 0usize;
    loop {
        let available = reader.fill_buf().await?;
        if available.is_empty() {
            return Ok(total);
        }
        if let Some(pos) = available.iter().position(|&b| b == b'\n') {
            let chunk = &available[..pos];
            if total + chunk.len() > max_bytes {
                anyhow::bail!("control RPC line exceeds limit");
            }
            buf.extend_from_slice(chunk);
            total += chunk.len() + 1;
            reader.consume(pos + 1);
            return Ok(total);
        }
        let len = available.len();
        if total + len > max_bytes {
            anyhow::bail!("control RPC line exceeds limit");
        }
        buf.extend_from_slice(available);
        total += len;
        reader.consume(len);
    }
}

async fn dispatch(
    request: ControlRequest,
    workspace: &FolderWorkspace,
    peer: &LocalNotes,
    path_locks: &PathLocks,
) -> ControlResponse {
    match request {
        ControlRequest::ListGroups => match (peer.group_id(), peer.group_name()) {
            (Ok(Some(id)), Ok(Some(name))) => ControlResponse::Ok {
                ok: true,
                body: serde_json::json!({"groups":[{"id":id,"name":name}]}),
            },
            _ => ControlResponse::Error {
                ok: false,
                error: "peer_unavailable".into(),
                message: "no readable group is available on this socket".into(),
            },
        },
        ControlRequest::Guarded { group_id, request } => {
            let group_id = group_id.to_string();
            if let Some(error) = group_mismatch(peer, &group_id) {
                return error;
            }
            match guarded_edit::execute(workspace, peer, path_locks, &group_id, request).await {
                Ok(body) => ControlResponse::Ok { ok: true, body },
                Err(error) => ControlResponse::Error {
                    ok: false,
                    error: "invalid_request".into(),
                    message: error.to_string(),
                },
            }
        }
        ControlRequest::SearchSnapshot { group_id } => {
            let group_id = group_id.to_string();
            if let Some(error) = group_mismatch(peer, &group_id) {
                return error;
            }
            match (peer.notes(), peer.roster()) {
                (Ok(notes), Ok(roster)) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({
                        "group_id": group_id,
                        "memberId": roster.and_then(|roster| roster.current_member_id),
                        "notes": notes.into_iter().map(|note| serde_json::json!({
                            "path": note.path,
                            "text": note.markdown,
                            "updatedAtMs": note.updated_at_ms,
                        })).collect::<Vec<_>>(),
                    }),
                },
                _ => ControlResponse::Error {
                    ok: false,
                    error: "read_failed".into(),
                    message: "could not load the group's search snapshot".into(),
                },
            }
        }
        ControlRequest::Health => match peer.group_id() {
            Ok(group_id) => ControlResponse::Ok {
                ok: true,
                body: serde_json::json!({
                    "group_id": group_id,
                    "endpoint_id": peer.endpoint_id(),
                }),
            },
            Err(err) => ControlResponse::Error {
                ok: false,
                error: "peer_unavailable".into(),
                message: err.to_string(),
            },
        },
        ControlRequest::VerifyPeer { endpoint_id } => {
            match workspace.verify_enrolled_peer(&endpoint_id) {
                Ok(Some((group_id, member_id, member_name))) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({
                        "authorized": true,
                        "group_id": group_id,
                        "member_id": member_id,
                        "member_name": member_name,
                    }),
                },
                Ok(None) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({ "authorized": false }),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "verify_failed".into(),
                    message: err.to_string(),
                },
            }
        }
        ControlRequest::List { prefix } => match workspace.list_live_notes(prefix.as_deref()) {
            Ok((group_id, notes)) => ControlResponse::Ok {
                ok: true,
                body: serde_json::json!({
                    "version": 1,
                    "group_id": group_id,
                    "notes": notes,
                }),
            },
            Err(err) => ControlResponse::Error {
                ok: false,
                error: "list_failed".into(),
                message: err.to_string(),
            },
        },
        ControlRequest::Read { path } => {
            let trimmed = path.trim_start_matches('/');
            if trimmed.eq_ignore_ascii_case(".household.json") {
                return ControlResponse::Error {
                    ok: false,
                    error: "invalid_path".into(),
                    message: "cannot read .household.json via note read".into(),
                };
            }
            let Ok(parsed) = WorkspacePath::parse(trimmed) else {
                return ControlResponse::Error {
                    ok: false,
                    error: "invalid_path".into(),
                    message: format!("invalid note path: {path}"),
                };
            };
            match workspace.read_live_note(&parsed) {
                Ok(Some((updated_at_ms, text))) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({
                        "version": 1,
                        "path": parsed.as_str(),
                        "exists": true,
                        "locked": has_frontmatter_lock(&text),
                        "sha256": sha256_hex(&text),
                        "text": text,
                        "updated_at_ms": updated_at_ms,
                    }),
                },
                Ok(None) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({
                        "version": 1,
                        "path": parsed.as_str(),
                        "exists": false,
                        "locked": false,
                    }),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "read_failed".into(),
                    message: err.to_string(),
                },
            }
        }
        ControlRequest::Edit { request, pace_ms } => {
            match live_edit::apply_edit_request(workspace, peer, path_locks, request, pace_ms).await
            {
                Ok(response) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::to_value(response).unwrap_or_default(),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "invalid_request".into(),
                    message: err.to_string(),
                },
            }
        }
    }
}

fn group_mismatch(peer: &LocalNotes, group_id: &str) -> Option<ControlResponse> {
    if matches!(peer.group_id(), Ok(Some(ref id)) if id == group_id) {
        return None;
    }
    Some(ControlResponse::Error {
        ok: false,
        error: "group_mismatch".into(),
        message: format!("this socket does not serve group {group_id}"),
    })
}
