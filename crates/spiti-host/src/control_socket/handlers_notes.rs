use std::sync::Arc;

use anyhow::Result;

use crate::{
    cli_path::{missing_note_error, resolve_existing_with_hint},
    daemon::GroupManager,
    search_engine::{SearchEngineRequest, SearchRoster, engine_presence},
    workspace_peer::ReadNoteOutcome,
};

use super::protocol::{ControlRequest, ControlResponse};

pub(super) async fn handle_notes(
    request: ControlRequest,
    manager: &Arc<GroupManager>,
) -> ControlResponse {
    match request {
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
        _ => unreachable!("routed only note query requests"),
    }
}
