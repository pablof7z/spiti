use std::{
    fs,
    os::unix::fs::PermissionsExt,
    path::{Path, PathBuf},
    sync::Arc,
};

use anyhow::{Context, Result};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde::{Deserialize, Serialize};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    net::{UnixListener, UnixStream},
};
use uuid::Uuid;

use crate::{
    cli_path::{display_storage_path, missing_note_error, resolve_existing_with_hint},
    daemon::GroupManager,
    force::{ForceFlags, ForceOption},
    guarded_edit::{self, GuardedRequest},
    outline::OrderedPatches,
    search_engine::{SearchEngineRequest, SearchRoster, engine_presence},
    tree_edit,
    workspace_peer::ReadNoteOutcome,
    write_tx::EditSession,
};
use notes_peer::{presence::PresenceActivity, workspace_path::AttachmentKind};

fn default_true() -> bool {
    true
}

const MAX_RPC_LINE_BYTES: usize = 5 * 1024 * 1024;

#[derive(Debug, Deserialize, Serialize)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum ControlRequest {
    Health {
        #[serde(default)]
        group: Option<String>,
    },
    ListGroups,
    ListCommands,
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
        #[serde(default)]
        group: Option<String>,
        #[serde(default)]
        view_path: Option<String>,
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
        #[serde(default = "default_true")]
        structured: bool,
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
    Attach {
        group: Option<String>,
        path: String,
        image_base64: String,
        alt: String,
        session: Option<EditSession>,
    },
    Attachments {
        #[serde(default)]
        group: Option<String>,
        path: String,
        #[serde(default)]
        kind: Option<AttachmentKind>,
        #[serde(default)]
        materialize: bool,
    },
    Move {
        #[serde(default)]
        group: Option<String>,
        from: String,
        to: String,
        #[serde(default)]
        dry_run: bool,
        #[serde(default)]
        force: Vec<ForceOption>,
        #[serde(default)]
        session: Option<EditSession>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        baseline_session_id: Option<String>,
    },
    PluginAction {
        #[serde(default)]
        group: Option<String>,
        plugin_id: String,
        action: String,
        path: String,
        #[serde(default)]
        payload_json: String,
        #[serde(default)]
        author: String,
        #[serde(default)]
        role: String,
    },
    PresenceSet {
        #[serde(default)]
        group: Option<String>,
        path: String,
        system: String,
        id: String,
        name: String,
        activity: PresenceActivity,
        #[serde(default = "default_presence_ttl_secs")]
        ttl_secs: u64,
    },
    PresenceClear {
        #[serde(default)]
        group: Option<String>,
        path: String,
        system: String,
        id: String,
    },
    PresenceList {
        #[serde(default)]
        group: Option<String>,
    },
    Watch {
        #[serde(default)]
        group: Option<String>,
        path: String,
        #[serde(default = "default_true")]
        ignore_agent_edits: bool,
        #[serde(default)]
        timeout_secs: Option<u64>,
    },
    Doctor {
        #[serde(default)]
        group: Option<String>,
        #[serde(default)]
        fix: bool,
        #[serde(default)]
        prune_orphans: bool,
    },
}

fn default_presence_ttl_secs() -> u64 {
    15
}

#[derive(Debug, Serialize)]
pub struct NoteListItem {
    pub path: String,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub created_by: Option<String>,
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

#[cfg(unix)]
fn current_euid() -> u32 {
    unsafe extern "C" {
        fn geteuid() -> u32;
    }
    // SAFETY: POSIX `geteuid` has no preconditions and returns the process effective UID.
    unsafe { geteuid() }
}

pub struct ControlSocketServer {
    socket_path: PathBuf,
    listener: UnixListener,
    manager: Arc<GroupManager>,
    #[cfg(unix)]
    allowed_uid: u32,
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
            #[cfg(unix)]
            allowed_uid: current_euid(),
        })
    }

    pub fn from_listener(
        socket_path: PathBuf,
        listener: UnixListener,
        manager: Arc<GroupManager>,
    ) -> Self {
        Self {
            socket_path,
            listener,
            manager,
            #[cfg(unix)]
            allowed_uid: current_euid(),
        }
    }

    #[cfg(all(unix, test))]
    pub fn with_allowed_uid(mut self, uid: u32) -> Self {
        self.allowed_uid = uid;
        self
    }

    pub async fn run(self) -> Result<()> {
        let (_cancel_tx, cancel_rx) = tokio::sync::watch::channel(false);
        loop {
            let (stream, _) = self.listener.accept().await?;
            let manager = self.manager.clone();
            let cancel_rx = cancel_rx.clone();
            #[cfg(unix)]
            let allowed_uid = self.allowed_uid;
            tokio::spawn(async move {
                let _ = handle_connection(
                    stream,
                    manager,
                    cancel_rx,
                    #[cfg(unix)]
                    allowed_uid,
                )
                .await;
            });
        }
    }

    /// Runs the accept loop until `shutdown_rx` fires, then cancels long-lived watch
    /// connections, stops accepting new connections, and drains in-flight RPCs for up
    /// to `drain_timeout` before returning.
    pub async fn run_until_shutdown(
        self,
        mut shutdown_rx: tokio::sync::oneshot::Receiver<()>,
        drain_timeout: std::time::Duration,
    ) -> Result<()> {
        use std::sync::atomic::{AtomicUsize, Ordering};
        let active = Arc::new(AtomicUsize::new(0));
        let drained = Arc::new(tokio::sync::Notify::new());
        let (server_cancel_tx, server_cancel_rx) = tokio::sync::watch::channel(false);

        loop {
            tokio::select! {
                _ = &mut shutdown_rx => {
                    let _ = server_cancel_tx.send(true);
                    break;
                }
                accepted = self.listener.accept() => {
                    let Ok((stream, _)) = accepted else {
                        let _ = server_cancel_tx.send(true);
                        break;
                    };
                    let manager = self.manager.clone();
                    let active_bg = active.clone();
                    let drained_bg = drained.clone();
                    let cancel_rx = server_cancel_rx.clone();
                    #[cfg(unix)]
                    let allowed_uid = self.allowed_uid;
                    active_bg.fetch_add(1, Ordering::AcqRel);
                    tokio::spawn(async move {
                        let _ = handle_connection(
                            stream,
                            manager,
                            cancel_rx,
                            #[cfg(unix)]
                            allowed_uid,
                        )
                        .await;
                        if active_bg.fetch_sub(1, Ordering::AcqRel) == 1 {
                            drained_bg.notify_waiters();
                        }
                    });
                }
            }
        }

        let _ = tokio::time::timeout(drain_timeout, async {
            loop {
                // Register interest BEFORE checking `active` to avoid missed-notify races.
                let notified = drained.notified();
                if active.load(Ordering::Acquire) == 0 {
                    break;
                }
                notified.await;
            }
        })
        .await;
        Ok(())
    }
}

impl Drop for ControlSocketServer {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.socket_path);
    }
}

async fn handle_connection(
    stream: UnixStream,
    manager: Arc<GroupManager>,
    server_cancel_rx: tokio::sync::watch::Receiver<bool>,
    #[cfg(unix)] allowed_uid: u32,
) -> Result<()> {
    #[cfg(unix)]
    {
        let authorized = stream
            .peer_cred()
            .ok()
            .is_some_and(|cred| cred.uid() == allowed_uid);
        if !authorized {
            let mut stream = stream;
            let resp = ControlResponse::Error {
                ok: false,
                error: "unauthorized".into(),
                message: "peer account is not authorized to access this Spiti host".into(),
            };
            let mut encoded = serde_json::to_vec(&resp)?;
            encoded.push(b'\n');
            let _ = stream.write_all(&encoded).await;
            let _ = stream.shutdown().await;
            return Ok(());
        }
    }

    let (read_half, mut write_half) = stream.into_split();
    let mut reader = BufReader::new(read_half);
    let mut line = Vec::new();
    let read = read_bounded_line(&mut reader, &mut line, MAX_RPC_LINE_BYTES).await?;
    if read == 0 {
        return Ok(());
    }
    let response = match serde_json::from_slice::<ControlRequest>(&line) {
        Ok(ControlRequest::Watch {
            group,
            path,
            ignore_agent_edits,
            timeout_secs,
        }) => {
            let (cancel_tx, cancel_rx) = tokio::sync::watch::channel(false);
            let mut watch_shutdown_rx = server_cancel_rx.clone();
            let disconnect_task = tokio::spawn(async move {
                let mut buf = [0u8; 1];
                tokio::select! {
                    _ = tokio::io::AsyncReadExt::read(&mut reader, &mut buf) => {}
                    _ = watch_shutdown_rx.wait_for(|v| *v) => {}
                }
                let _ = cancel_tx.send(true);
            });
            let resp = dispatch_watch(
                group,
                path,
                ignore_agent_edits,
                timeout_secs,
                &manager,
                cancel_rx,
            )
            .await;
            disconnect_task.abort();
            if *server_cancel_rx.borrow() {
                return Ok(());
            }
            resp
        }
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
                let qos = crate::daemon::macos_thread_qos_class();
                ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({
                        "group_count": groups.len(),
                        "group_id": single.map(|g| g.id.clone()),
                        "endpoint_id": single.map(|g| g.endpoint_id.clone()),
                        "groups": groups,
                        "qos_class": qos,
                        "throttled": qos.is_some_and(crate::daemon::is_throttled_macos_qos),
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
        ControlRequest::ListCommands => {
            match notes_peer::plugins::PluginRegistry::from_compiled().command_descriptors() {
                Ok(commands) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({ "commands": commands }),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "command_registry_invalid".into(),
                    message: err.to_string(),
                },
            }
        }
        ControlRequest::ReloadGroup { group_id } => {
            if manager.is_embedded() {
                return ControlResponse::Error {
                    ok: false,
                    error: "unsupported".into(),
                    message: "group membership is managed by Spiti+.app on macOS".into(),
                };
            }
            match Uuid::parse_str(group_id.trim()) {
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
            }
        }
        ControlRequest::RemoveGroup { group_id } => {
            if manager.is_embedded() {
                return ControlResponse::Error {
                    ok: false,
                    error: "unsupported".into(),
                    message: "group membership is managed by Spiti+.app on macOS".into(),
                };
            }
            match Uuid::parse_str(group_id.trim()) {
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
            }
        }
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
            let group_label = manager.group_label(&entry).await;
            match guarded_edit::execute(
                &entry.workspace,
                &entry.peer,
                &entry.edit_lock,
                &group_label,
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
        ControlRequest::SearchSnapshot { group, view_path } => {
            let entry = match manager.resolve(group.as_deref()).await {
                Ok(entry) => entry,
                Err(err) => {
                    return ControlResponse::Error {
                        ok: false,
                        error: "group_mismatch".into(),
                        message: err.to_string(),
                    };
                }
            };
            let group_id_str = entry.group_id.to_string();
            let group_label = manager.group_label(&entry).await;
            let peer = entry.peer.clone();
            let result = tokio::task::spawn_blocking(move || {
                peer.notes_for_search_request(view_path.as_deref())
            })
            .await;
            match result {
                Ok(Ok(search_notes)) => {
                    let roster =
                        SearchRoster::from_parts(search_notes.roster, search_notes.property_types);
                    let presence_json: Vec<serde_json::Value> = search_notes
                        .presence
                        .into_iter()
                        .map(engine_presence)
                        .collect();
                    let mut body = serde_json::json!(SearchEngineRequest {
                        group_id: group_id_str,
                        member_id: roster.current_member_id,
                        members: roster.members,
                        presence: Some(presence_json),
                        property_types: roster.property_types,
                        unavailable_property_keys: search_notes.unavailable_property_keys,
                        match_only: None,
                        match_path: None,
                        notes: search_notes.notes.into_iter().map(Into::into).collect(),
                        catalog_mappings: &search_notes.catalog_mappings,
                        view_definitions: &search_notes.view_definitions,
                        view: None,
                        view_path: search_notes
                            .view_definitions
                            .first()
                            .map(|view| view.path.clone()),
                        time_zone: None,
                        now_ms: crate::change_attribution::now_epoch_ms(),
                    });
                    body["group"] = serde_json::Value::String(group_label);
                    ControlResponse::Ok { ok: true, body }
                }
                Ok(Err(error)) => ControlResponse::Error {
                    ok: false,
                    error: "read_failed".into(),
                    message: format!("{error:#}"),
                },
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
            let workspace = entry.workspace.clone();
            let group_label = manager.group_label(&entry).await;
            match tokio::task::spawn_blocking(move || workspace.list_live_notes(prefix.as_deref()))
                .await
            {
                Ok(Ok((_group_id, notes))) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({
                        "version": 1,
                        "group": group_label,
                        "notes": notes,
                    }),
                },
                Ok(Err(err)) => ControlResponse::Error {
                    ok: false,
                    error: "list_failed".into(),
                    message: err.to_string(),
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
            structured,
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
            let workspace = entry.workspace.clone();
            let peer = entry.peer.clone();
            let outcome = tokio::task::spawn_blocking(move || {
                workspace.read_note_by_logical_path(
                    &path,
                    session_id.as_deref(),
                    depth,
                    structured,
                    &peer,
                )
            })
            .await;
            match outcome {
                Ok(Ok(ReadNoteOutcome::InvalidPath(message))) => ControlResponse::Error {
                    ok: false,
                    error: "invalid_path".into(),
                    message,
                },
                Ok(Ok(ReadNoteOutcome::Missing { logical, hint })) => {
                    let mut body = serde_json::json!({
                        "path": logical.as_str(),
                        "exists": false,
                    });
                    if let Some(suggested) = hint
                        && let Some(obj) = body.as_object_mut()
                    {
                        obj.insert(
                            "hint".into(),
                            serde_json::Value::String(suggested.as_str().to_owned()),
                        );
                    }
                    ControlResponse::Ok { ok: true, body }
                }
                Ok(Ok(ReadNoteOutcome::Found {
                    note_id,
                    display_path,
                    text,
                    created_at_ms,
                    updated_at_ms,
                    structured,
                })) => {
                    let mut body = structured.unwrap_or_default();
                    body.insert("note_id".into(), serde_json::Value::String(note_id));
                    body.insert("path".into(), serde_json::Value::String(display_path));
                    body.insert("exists".into(), serde_json::Value::Bool(true));
                    body.insert("text".into(), serde_json::Value::String(text));
                    body.insert(
                        "created_at_ms".into(),
                        serde_json::Value::Number(created_at_ms.into()),
                    );
                    body.insert(
                        "updated_at_ms".into(),
                        serde_json::Value::Number(updated_at_ms.into()),
                    );
                    ControlResponse::Ok {
                        ok: true,
                        body: serde_json::Value::Object(body),
                    }
                }
                Ok(Err(err)) => ControlResponse::Error {
                    ok: false,
                    error: "read_failed".into(),
                    message: err.to_string(),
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
                &entry.edit_lock,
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
        ControlRequest::Attach {
            group,
            path,
            image_base64,
            alt,
            session,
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
            let bytes = match STANDARD.decode(image_base64) {
                Ok(bytes) => bytes,
                Err(_) => {
                    return ControlResponse::Error {
                        ok: false,
                        error: "invalid_request".into(),
                        message: "invalid photo encoding".into(),
                    };
                }
            };
            match tree_edit::attach_photo(
                &entry.workspace,
                &entry.peer,
                &entry.edit_lock,
                path,
                bytes,
                &alt,
                session.as_ref(),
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
        ControlRequest::Attachments {
            group,
            path,
            kind,
            materialize,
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
            let workspace = entry.workspace.clone();
            match tokio::task::spawn_blocking(move || -> Result<serde_json::Value> {
                workspace.with_checkpoint(|store, _| {
                    let (storage, display_path, markdown) = {
                        let catalog = store.file_catalog()?;
                        let resolver = catalog.resolver();
                        let (logical, existing, hint) =
                            resolve_existing_with_hint(&path, resolver)?;
                        let Some(storage) = existing else {
                            anyhow::bail!("{}", missing_note_error(&logical, hint.as_ref()));
                        };
                        let Some(entry) = catalog.exact(&storage) else {
                            anyhow::bail!("{}", missing_note_error(&logical, hint.as_ref()));
                        };
                        let cp = store.load(&entry.room)?;
                        let markdown = cp.document.get_text("content").to_string();
                        let display_path =
                            resolver.logical_for_storage(&storage).as_str().to_owned();
                        (storage, display_path, markdown)
                    };
                    let attachments = notes_peer::workspace_ops::resolve_note_attachments(
                        store,
                        &storage,
                        &markdown,
                        kind,
                        materialize,
                    )?;
                    Ok(serde_json::json!({
                        "path": display_path,
                        "attachments": attachments,
                    }))
                })
            })
            .await
            {
                Ok(Ok(body)) => ControlResponse::Ok { ok: true, body },
                Ok(Err(err)) => ControlResponse::Error {
                    ok: false,
                    error: "attachments_failed".into(),
                    message: err.to_string(),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "internal_error".into(),
                    message: err.to_string(),
                },
            }
        }
        ControlRequest::Doctor {
            group,
            fix,
            prune_orphans,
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
            match crate::doctor::run_doctor(
                entry.workspace.clone(),
                &entry.peer,
                &entry.edit_lock,
                crate::doctor::DoctorOptions { fix, prune_orphans },
            )
            .await
            {
                Ok(report) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::to_value(report).unwrap_or_default(),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "doctor_failed".into(),
                    message: err.to_string(),
                },
            }
        }
        ControlRequest::Move {
            group,
            from,
            to,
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
            match tree_edit::apply_move(
                &entry.workspace,
                &entry.peer,
                &entry.edit_lock,
                &from,
                &to,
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
        ControlRequest::PluginAction {
            group,
            plugin_id,
            action,
            path,
            payload_json,
            author,
            role,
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
            let workspace = entry.workspace.clone();
            let peer = entry.peer.clone();
            match tokio::task::spawn_blocking(move || -> Result<serde_json::Value> {
                let resolver = workspace.load_path_resolver()?;
                let (logical, existing, hint) = resolve_existing_with_hint(&path, &resolver)?;
                let Some(storage) = existing else {
                    anyhow::bail!("{}", missing_note_error(&logical, hint.as_ref()));
                };
                let canonical_logical = resolver.logical_for_storage(&storage).as_str().to_owned();
                let res = peer
                    .invoke_plugin_note_action(
                        canonical_logical.clone(),
                        plugin_id,
                        action,
                        payload_json,
                        author,
                        role,
                        None,
                    )
                    .map_err(|err| anyhow::anyhow!("{err}"))?;
                let payload: serde_json::Value = serde_json::from_str(&res.payload_json)
                    .unwrap_or_else(|_| serde_json::Value::String(res.payload_json));
                Ok(serde_json::json!({
                    "path": canonical_logical,
                    "ok": res.ok,
                    "result": payload,
                }))
            })
            .await
            {
                Ok(Ok(body)) => ControlResponse::Ok { ok: true, body },
                Ok(Err(err)) => ControlResponse::Error {
                    ok: false,
                    error: "plugin_action_failed".into(),
                    message: err.to_string(),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "internal_error".into(),
                    message: err.to_string(),
                },
            }
        }
        ControlRequest::PresenceSet {
            group,
            path,
            system,
            id,
            name,
            activity,
            ttl_secs,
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
            let workspace = entry.workspace.clone();
            let peer = entry.peer.clone();
            match tokio::task::spawn_blocking(move || -> Result<(String, String)> {
                let resolver = workspace.load_path_resolver()?;
                let (logical, existing, hint) = resolve_existing_with_hint(&path, &resolver)?;
                let Some(storage) = existing else {
                    anyhow::bail!("{}", missing_note_error(&logical, hint.as_ref()));
                };
                let canonical_logical = resolver.logical_for_storage(&storage).as_str().to_owned();
                peer.publish_external_presence(
                    storage.as_str().to_owned(),
                    system,
                    id,
                    name,
                    activity,
                    ttl_secs.clamp(1, 300),
                )
                .map_err(|err| anyhow::anyhow!("publish presence failed: {err}"))?;
                Ok((canonical_logical, storage.as_str().to_owned()))
            })
            .await
            {
                Ok(Ok((logical, _))) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({
                        "path": logical,
                        "ttl_secs": ttl_secs.clamp(1, 300),
                    }),
                },
                Ok(Err(err)) => ControlResponse::Error {
                    ok: false,
                    error: "presence_failed".into(),
                    message: err.to_string(),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "presence_failed".into(),
                    message: err.to_string(),
                },
            }
        }
        ControlRequest::PresenceClear {
            group,
            path,
            system,
            id,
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
            let workspace = entry.workspace.clone();
            let peer = entry.peer.clone();
            match tokio::task::spawn_blocking(move || -> Result<(String, bool)> {
                let resolver = workspace.load_path_resolver()?;
                let (logical, existing, _hint) = resolve_existing_with_hint(&path, &resolver)?;
                let Some(storage) = existing else {
                    return Ok((logical.as_str().to_owned(), false));
                };
                let canonical_logical = resolver.logical_for_storage(&storage).as_str().to_owned();
                let cleared = peer
                    .clear_external_presence(storage.as_str().to_owned(), system, id)
                    .map_err(|err| anyhow::anyhow!("clear presence failed: {err}"))?;
                Ok((canonical_logical, cleared))
            })
            .await
            {
                Ok(Ok((logical, cleared))) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({
                        "path": logical,
                        "cleared": cleared,
                    }),
                },
                Ok(Err(err)) => ControlResponse::Error {
                    ok: false,
                    error: "presence_failed".into(),
                    message: err.to_string(),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "presence_failed".into(),
                    message: err.to_string(),
                },
            }
        }
        ControlRequest::PresenceList { group } => {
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
            let workspace = entry.workspace.clone();
            let peer = entry.peer.clone();
            let group_label = manager.group_label(&entry).await;
            match tokio::task::spawn_blocking(move || -> Result<Vec<serde_json::Value>> {
                let resolver = workspace.load_path_resolver()?;
                let items = peer
                    .group_presence()
                    .map_err(|err| anyhow::anyhow!("read presence failed: {err}"))?;
                Ok(items
                    .into_iter()
                    .map(|item| {
                        let logical = display_storage_path(&item.path, &resolver);
                        serde_json::json!({
                            "path": logical,
                            "active": item.active.into_iter().map(|p| serde_json::json!({
                                "endpoint": p.endpoint,
                                "presentity": p.presentity,
                                "name": p.name,
                                "editing": p.editing,
                                "activity": p.activity,
                            })).collect::<Vec<_>>(),
                            "last_seen_ms": item.last_seen_ms,
                            "last_endpoint": item.last_endpoint,
                            "last_presentity": item.last_presentity,
                            "last_name": item.last_name,
                        })
                    })
                    .collect())
            })
            .await
            {
                Ok(Ok(entries)) => ControlResponse::Ok {
                    ok: true,
                    body: serde_json::json!({
                        "group": group_label,
                        "presence": entries,
                    }),
                },
                Ok(Err(err)) => ControlResponse::Error {
                    ok: false,
                    error: "presence_failed".into(),
                    message: err.to_string(),
                },
                Err(err) => ControlResponse::Error {
                    ok: false,
                    error: "presence_failed".into(),
                    message: err.to_string(),
                },
            }
        }
        ControlRequest::Watch { .. } => unreachable!("Watch is handled in handle_connection"),
    }
}

async fn dispatch_watch(
    group: Option<String>,
    path: String,
    ignore_agent_edits: bool,
    timeout_secs: Option<u64>,
    manager: &Arc<GroupManager>,
    cancel_rx: tokio::sync::watch::Receiver<bool>,
) -> ControlResponse {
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
    let group_name = entry.name.read().await.clone();
    let timeout = timeout_secs.map(std::time::Duration::from_secs);
    match crate::watch::watch_path(
        &entry,
        group_name,
        &path,
        ignore_agent_edits,
        timeout,
        cancel_rx,
    )
    .await
    {
        Ok(outcome) => ControlResponse::Ok {
            ok: true,
            body: serde_json::to_value(outcome).unwrap_or_default(),
        },
        Err(err) => ControlResponse::Error {
            ok: false,
            error: "watch_failed".into(),
            message: err.to_string(),
        },
    }
}

#[cfg(all(unix, test))]
mod tests {
    use super::*;
    use crate::workspace_peer::FolderWorkspace;
    use notes_peer::LocalNotes;
    use tempfile::TempDir;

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
            crate::write_tx::write_live_note_to_store(store, files, &wp, body, None)?;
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
            crate::write_tx::write_live_note_to_store(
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
}
