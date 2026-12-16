use std::{
    fs,
    os::unix::fs::PermissionsExt,
    path::{Path, PathBuf},
    sync::Arc,
};

use anyhow::{Context, Result};
use serde::{Deserialize, Serialize};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    net::{UnixListener, UnixStream},
};
use uuid::Uuid;

use crate::{
    cli_path::resolve_existing_with_hint,
    daemon::GroupManager,
    force::{ForceFlags, ForceOption},
    guarded_edit::{self, GuardedRequest},
    live_edit::{self, EditRequest, EditSession, has_frontmatter_lock, sha256_hex},
    outline::{DocumentOutline, OrderedPatches, canonical_tree_path_with_resolver},
    tree_edit,
};

const MAX_RPC_LINE_BYTES: usize = 5 * 1024 * 1024;

#[derive(Debug, Deserialize, Serialize)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum ControlRequest {
    Health {
        #[serde(default)]
        group: Option<String>,
    },
    ListGroups,
    ReloadGroup {
        group_id: String,
    },
    RemoveGroup {
        group_id: String,
    },
    Guarded {
        group_id: Uuid,
        request: GuardedRequest,
    },
    SearchSnapshot {
        group_id: Uuid,
    },
    VerifyPeer {
        endpoint_id: String,
        #[serde(default)]
        group: Option<String>,
    },
    List {
        #[serde(default)]
        group: Option<String>,
        #[serde(default)]
        prefix: Option<String>,
    },
    Read {
        #[serde(default)]
        group: Option<String>,
        path: String,
        #[serde(default)]
        depth: Option<u32>,
        #[serde(default)]
        session_id: Option<String>,
    },
    TreeEdit {
        #[serde(default)]
        group: Option<String>,
        patches: OrderedPatches,
        #[serde(default)]
        dry_run: bool,
        #[serde(default)]
        force: Vec<ForceOption>,
        #[serde(default)]
        session: Option<EditSession>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        baseline_session_id: Option<String>,
    },
    Edit {
        #[serde(default)]
        group: Option<String>,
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
    manager: Arc<GroupManager>,
}

impl ControlSocketServer {
    pub fn bind(socket_path: &Path, manager: Arc<GroupManager>) -> Result<Self> {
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
            manager,
        })
    }

    pub async fn run(self) -> Result<()> {
        loop {
            let (stream, _) = self.listener.accept().await?;
            let manager = self.manager.clone();
            tokio::spawn(async move {
                let _ = handle_connection(stream, manager).await;
            });
        }
    }
}

impl Drop for ControlSocketServer {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.socket_path);
    }
}

async fn handle_connection(stream: UnixStream, manager: Arc<GroupManager>) -> Result<()> {
    let (read_half, mut write_half) = stream.into_split();
    let mut reader = BufReader::new(read_half);
    let mut line = Vec::new();
    let read = read_bounded_line(&mut reader, &mut line, MAX_RPC_LINE_BYTES).await?;
    if read == 0 {
        return Ok(());
    }
    let response = match serde_json::from_slice::<ControlRequest>(&line) {
        Ok(req) => dispatch(req, &manager).await,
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

async fn dispatch(request: ControlRequest, manager: &Arc<GroupManager>) -> ControlResponse {
    match request {
        ControlRequest::Health { group } => {
            if let Some(selector) = group.as_deref() {
                match manager.resolve(Some(selector)).await {
                    Ok(entry) => ControlResponse::Ok {
                        ok: true,
                        body: serde_json::json!({
                            "group_id": entry.group_id.to_string(),
                            "endpoint_id": entry.peer.endpoint_id(),
                        }),
                    },
                    Err(err) => ControlResponse::Error {
                        ok: false,
                        error: "peer_unavailable".into(),
                        message: err.to_string(),
                    },
                }
            } else {
                let groups = manager.list_groups().await;
                let single = (groups.len() == 1).then(|| &groups[0]);
                ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({
                        "group_count": groups.len(),
                        "group_id": single.map(|g| g.id.clone()),
                        "endpoint_id": single.map(|g| g.endpoint_id.clone()),
                        "groups": groups,
                    }),
                }
            }
        }
        ControlRequest::ListGroups => {
            let groups = manager.list_groups().await;
            ControlResponse::Ok {
                ok: true,
                body: serde_json::json!({ "groups": groups }),
            }
        }
        ControlRequest::ReloadGroup { group_id } => match Uuid::parse_str(group_id.trim()) {
            Ok(id) => match manager.load_group(id).await {
                Ok(summary) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({ "group": summary }),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "reload_failed".into(),
                    message: err.to_string(),
                },
            },
            Err(err) => ControlResponse::Error {
                ok: false,
                error: "invalid_request".into(),
                message: format!("invalid group_id: {err}"),
            },
        },
        ControlRequest::RemoveGroup { group_id } => match Uuid::parse_str(group_id.trim()) {
            Ok(id) => match manager.unload_group(id).await {
                Ok(removed) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({ "removed": removed }),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "remove_failed".into(),
                    message: err.to_string(),
                },
            },
            Err(err) => ControlResponse::Error {
                ok: false,
                error: "invalid_request".into(),
                message: format!("invalid group_id: {err}"),
            },
        },
        ControlRequest::Guarded { group_id, request } => {
            let group_id_str = group_id.to_string();
            let entry = match manager.resolve(Some(&group_id_str)).await {
                Ok(entry) => entry,
                Err(err) => {
                    return ControlResponse::Error {
                        ok: false,
                        error: "group_mismatch".into(),
                        message: err.to_string(),
                    };
                }
            };
            match guarded_edit::execute(
                &entry.workspace,
                &entry.peer,
                &entry.path_locks,
                &group_id_str,
                request,
            )
            .await
            {
                Ok(body) => ControlResponse::Ok { ok: true, body },
                Err(error) => ControlResponse::Error {
                    ok: false,
                    error: "invalid_request".into(),
                    message: error.to_string(),
                },
            }
        }
        ControlRequest::SearchSnapshot { group_id } => {
            let group_id_str = group_id.to_string();
            let entry = match manager.resolve(Some(&group_id_str)).await {
                Ok(entry) => entry,
                Err(err) => {
                    return ControlResponse::Error {
                        ok: false,
                        error: "group_mismatch".into(),
                        message: err.to_string(),
                    };
                }
            };
            match (entry.peer.notes(), entry.peer.roster()) {
                (Ok(notes), Ok(roster)) => {
                    let current_member_id =
                        roster.as_ref().and_then(|r| r.current_member_id.clone());
                    let members: Vec<serde_json::Value> = roster
                        .map(|r| {
                            r.members
                                .into_iter()
                                .map(|member| {
                                    serde_json::json!({
                                        "id": member.id,
                                        "name": member.name,
                                        "detail": member.detail,
                                        "active": member.active,
                                        "hidden": member.hidden,
                                    })
                                })
                                .collect()
                        })
                        .unwrap_or_default();
                    ControlResponse::Ok {
                        ok: true,
                        body: serde_json::json!({
                            "group_id": group_id_str,
                            "memberId": current_member_id,
                            "members": members,
                            "notes": notes.into_iter().map(|note| serde_json::json!({
                                "path": note.path,
                                "text": note.markdown,
                                "updatedAtMs": note.updated_at_ms,
                            })).collect::<Vec<_>>(),
                        }),
                    }
                }
                _ => ControlResponse::Error {
                    ok: false,
                    error: "read_failed".into(),
                    message: "could not load the group's search snapshot".into(),
                },
            }
        }
        ControlRequest::VerifyPeer { endpoint_id, group } => {
            match manager.verify_peer(&endpoint_id, group.as_deref()).await {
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
        ControlRequest::List { group, prefix } => {
            let entry = match manager.resolve(group.as_deref()).await {
                Ok(entry) => entry,
                Err(err) => {
                    return ControlResponse::Error {
                        ok: false,
                        error: "group_not_found".into(),
                        message: err.to_string(),
                    };
                }
            };
            match entry.workspace.list_live_notes(prefix.as_deref()) {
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
            }
        }
        ControlRequest::Read {
            group,
            path,
            depth,
            session_id,
        } => {
            let entry = match manager.resolve(group.as_deref()).await {
                Ok(entry) => entry,
                Err(err) => {
                    return ControlResponse::Error {
                        ok: false,
                        error: "group_not_found".into(),
                        message: err.to_string(),
                    };
                }
            };
            // Acquire both the tree-edit lock and per-path lock so reads never observe a partial paced-typing burst.
            let tree_lock = entry.path_locks.for_path("__tree_edit__");
            let _tree_guard = tree_lock.lock().await;
            let resolver = match entry.workspace.load_path_resolver() {
                Ok(r) => r,
                Err(err) => {
                    return ControlResponse::Error {
                        ok: false,
                        error: "read_failed".into(),
                        message: err.to_string(),
                    };
                }
            };
            let (logical, existing, hint) = match resolve_existing_with_hint(&path, &resolver) {
                Ok(v) => v,
                Err(err) => {
                    return ControlResponse::Error {
                        ok: false,
                        error: "invalid_path".into(),
                        message: err.to_string(),
                    };
                }
            };
            let Some(parsed) = existing else {
                let mut body = serde_json::json!({
                    "path": logical.as_str(),
                    "exists": false,
                    "locked": false,
                });
                if let Some(suggested) = hint
                    && let Some(obj) = body.as_object_mut()
                {
                    obj.insert(
                        "hint".into(),
                        serde_json::Value::String(suggested.as_str().to_owned()),
                    );
                }
                return ControlResponse::Ok { ok: true, body };
            };
            let path_lock = entry.path_locks.for_path(&parsed.comparison_key());
            let _path_guard = path_lock.lock().await;

            match entry.workspace.read_live_note(&parsed) {
                Ok(Some((updated_at_ms, text))) => {
                    if let Some(sid) = session_id
                        .as_deref()
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                    {
                        let hash = sha256_hex(&text);
                        let _ = entry.workspace.with_checkpoint(|store, _| {
                            store.record_session_baseline(
                                sid,
                                &parsed.comparison_key(),
                                &hash,
                                updated_at_ms,
                            )
                        });
                    }
                    let locked = has_frontmatter_lock(&text);
                    let display_path = canonical_tree_path_with_resolver(&parsed, &resolver);
                    let structured =
                        DocumentOutline::parse_with_resolver(&parsed, &text, Some(&resolver))
                            .and_then(|outline| {
                                outline.to_read_json(locked, depth.unwrap_or(0), &|child_path| {
                                    Ok(entry.workspace.read_live_note(child_path)?.map(|(_, t)| t))
                                })
                            });
                    let mut body = match structured {
                        Ok(serde_json::Value::Object(map)) => map,
                        _ => {
                            let mut fallback = serde_json::Map::new();
                            fallback.insert("locked".into(), serde_json::Value::Bool(locked));
                            fallback
                        }
                    };
                    body.insert("path".into(), serde_json::Value::String(display_path));
                    body.insert("exists".into(), serde_json::Value::Bool(true));
                    body.insert("text".into(), serde_json::Value::String(text));
                    body.insert(
                        "updated_at_ms".into(),
                        serde_json::Value::Number(updated_at_ms.into()),
                    );
                    ControlResponse::Ok {
                        ok: true,
                        body: serde_json::Value::Object(body),
                    }
                }
                Ok(None) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({
                        "path": logical.as_str(),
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
        ControlRequest::TreeEdit {
            group,
            patches,
            dry_run,
            force,
            session,
            baseline_session_id,
        } => {
            let entry = match manager.resolve(group.as_deref()).await {
                Ok(entry) => entry,
                Err(err) => {
                    return ControlResponse::Error {
                        ok: false,
                        error: "group_not_found".into(),
                        message: err.to_string(),
                    };
                }
            };
            let force_flags = ForceFlags::from_slice(&force);
            match tree_edit::apply_tree_edit(
                &entry.workspace,
                &entry.peer,
                &entry.path_locks,
                patches,
                dry_run,
                &force_flags,
                session.as_ref(),
                baseline_session_id.as_deref(),
            )
            .await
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
        ControlRequest::Edit {
            group,
            request,
            pace_ms,
        } => {
            let entry = match manager.resolve(group.as_deref()).await {
                Ok(entry) => entry,
                Err(err) => {
                    return ControlResponse::Error {
                        ok: false,
                        error: "group_not_found".into(),
                        message: err.to_string(),
                    };
                }
            };
            match live_edit::apply_edit_request(
                &entry.workspace,
                &entry.peer,
                &entry.path_locks,
                request,
                pace_ms,
            )
            .await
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
