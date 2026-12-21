use anyhow::{Context, Result, ensure};
use notes_peer::{
    LocalNotes,
    checkpoint::CheckpointStore,
    markdown::MarkdownRoot,
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::WorkspacePath,
};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::{
    cli_path::{missing_note_error, resolve_existing_with_hint},
    frontmatter::{Frontmatter, Property, decode_yaml_scalar, format_yaml_scalar, normalized_key},
    workspace_peer::FolderWorkspace,
    write_tx::{EditSession, MAX_NOTE_BYTES, ProjectionChanged, save_live_note, sha256_hex},
};

#[derive(Debug, Deserialize, Serialize)]
#[serde(tag = "action", rename_all = "snake_case")]
pub enum PropertyAction {
    List,
    Get {
        key: String,
    },
    Set {
        key: String,
        value: Value,
        base_sha256: String,
    },
    Delete {
        key: String,
        base_sha256: String,
    },
}

#[derive(Debug, Deserialize, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum GuardedRequest {
    Properties {
        path: String,
        operation: PropertyAction,
        session: Option<EditSession>,
    },
}

#[derive(Serialize)]
struct Receipt {
    path: String,
    status: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    sha256: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    change_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    sync: Option<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    message: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    before: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    after: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    properties: Option<Vec<Property>>,
}

impl Receipt {
    fn new(display_path: &str, status: &'static str) -> Self {
        Self {
            path: display_path.to_owned(),
            status,
            sha256: None,
            change_id: None,
            sync: None,
            message: None,
            before: None,
            after: None,
            properties: None,
        }
    }

    fn observed(mut self, note: Option<&Note>) -> Self {
        if let Some(note) = note {
            self.sha256 = Some(note.sha256.clone());
            self.sync = Some(note.sync);
        }
        self
    }

    fn error(display_path: &str, error: anyhow::Error) -> Self {
        let status = if error.is::<ProjectionChanged>() {
            "conflict"
        } else {
            "error"
        };
        let mut result = Self::new(display_path, status);
        result.message = Some(error.to_string());
        result
    }
}

struct Note {
    room: String,
    document: loro::LoroDoc,
    text: String,
    sha256: String,
    sync: &'static str,
}

fn load_note(store: &CheckpointStore, path: &WorkspacePath) -> Result<Option<Note>> {
    if !store.contains(CATALOG_ROOM)? {
        return Ok(None);
    }
    let catalog_checkpoint = store.load(CATALOG_ROOM)?;
    let catalog = Catalog::load(&catalog_checkpoint.document)?;
    let claims = catalog.claims();
    let Some(entries) = claims.get(&path.comparison_key()) else {
        return Ok(None);
    };
    ensure!(
        entries.len() == 1 && entries[0].path == *path,
        "destination has a different or ambiguous path spelling"
    );
    let room = format!("note/{}", entries[0].document);
    let checkpoint = store.load(&room)?;
    let text = checkpoint.document.get_text("content").to_string();
    let covered = [&catalog_checkpoint, &checkpoint]
        .into_iter()
        .all(|checkpoint| {
            checkpoint
                .confirmed_coverage
                .as_ref()
                .is_some_and(|coverage| coverage.includes_vv(&checkpoint.document.oplog_vv()))
        });
    let sha256 = sha256_hex(&text);
    let sync = if covered {
        "coverage_confirmed"
    } else {
        "unconfirmed"
    };
    Ok(Some(Note {
        room,
        document: checkpoint.document,
        text,
        sha256,
        sync,
    }))
}

fn validate_hash(hash: &str) -> Result<()> {
    ensure!(
        hash.len() == 64 && hash.bytes().all(|b| b.is_ascii_hexdigit()),
        "expected a 64-digit SHA-256"
    );
    Ok(())
}

pub(crate) async fn execute(
    workspace: &FolderWorkspace,
    peer: &LocalNotes,
    edit_lock: &tokio::sync::Mutex<()>,
    group: &str,
    request: GuardedRequest,
) -> Result<Value> {
    let _edit_guard = edit_lock.lock().await;
    match request {
        GuardedRequest::Properties {
            path,
            operation,
            session,
        } => {
            let resolver = workspace.load_path_resolver()?;
            let (logical, existing, hint) = resolve_existing_with_hint(&path, &resolver)?;
            let Some(storage_path) = existing else {
                let mut receipt = Receipt::new(logical.as_str(), "not_found");
                if hint.is_some() {
                    receipt.message = Some(missing_note_error(&logical, hint.as_ref()));
                }
                let mut output = serde_json::to_value(receipt)?;
                output["version"] = 1.into();
                output["group"] = group.into();
                return Ok(output);
            };
            let display_path = resolver
                .logical_for_storage(&storage_path)
                .as_str()
                .to_owned();
            let message = commit_message(session.as_ref());
            let result = workspace
                .with_checkpoint(|store, files| {
                    apply_property(
                        peer,
                        store,
                        files,
                        &storage_path,
                        &display_path,
                        operation,
                        message.as_deref(),
                    )
                })
                .unwrap_or_else(|error| Receipt::error(&display_path, error));
            if result.change_id.is_some() {
                peer.notify_local_data_changed();
                peer.nudge_sync();
            }
            let mut output = serde_json::to_value(result)?;
            output["version"] = 1.into();
            output["group"] = group.into();
            Ok(output)
        }
    }
}

fn commit_message(session: Option<&EditSession>) -> Option<String> {
    session.map(|session| {
        notes_peer::history::format_agent_session_message(&session.id, session.title.as_deref())
    })
}

fn check_projection(files: &MarkdownRoot, path: &WorkspacePath, note: Option<&Note>) -> Result<()> {
    let disk = files.read(path)?;
    if disk.as_deref() != note.map(|note| note.text.as_str()) {
        return Err(ProjectionChanged.into());
    }
    Ok(())
}

fn save_page(
    store: &mut CheckpointStore,
    files: &MarkdownRoot,
    path: &WorkspacePath,
    display_path: &str,
    text: &str,
    message: Option<&str>,
    status: &'static str,
) -> Result<Receipt> {
    ensure!(text.len() <= MAX_NOTE_BYTES, "note exceeds size limit");
    let change_id = save_live_note(store, files, path, text, message, true)?;
    let mut result = Receipt::new(display_path, status);
    result.sha256 = Some(sha256_hex(text));
    result.change_id = Some(change_id);
    result.sync = Some("unconfirmed");
    Ok(result)
}

fn apply_property(
    peer: &LocalNotes,
    store: &mut CheckpointStore,
    files: &MarkdownRoot,
    path: &WorkspacePath,
    display_path: &str,
    operation: PropertyAction,
    message: Option<&str>,
) -> Result<Receipt> {
    let current = load_note(store, path)?;
    let Some(note) = current.as_ref() else {
        return Ok(Receipt::new(display_path, "not_found"));
    };
    let (key, value, base, is_delete) = match &operation {
        PropertyAction::List | PropertyAction::Get { .. } => {
            let (projected, unavailable, types) =
                peer.checkpoint_note_properties(store, &note.room, &note.text, &note.document)?;
            let read_value = |key: &str, raw: &str, yaml: &str| {
                use notes_peer::property_schema::{
                    FfiParsedPropertyValue, FfiPropertyType, parse_property_value_str,
                };
                let Some(kind) = types
                    .get(&normalized_key(key))
                    .and_then(|wire| FfiPropertyType::from_wire(wire))
                else {
                    return decode_yaml_scalar(yaml);
                };
                match parse_property_value_str(raw, kind) {
                    FfiParsedPropertyValue::Number { value, .. } => serde_json::json!(value),
                    FfiParsedPropertyValue::Boolean { value } => Value::Bool(value),
                    _ => Value::String(raw.to_owned()),
                }
            };
            let mut projected_values = projected.values;
            let mut properties: Vec<_> = projected
                .authored
                .into_iter()
                .map(|property| {
                    projected_values.remove(&normalized_key(&property.key));
                    let value = read_value(&property.key, &property.value, &property.yaml);
                    Property {
                        key: property.key,
                        value,
                        yaml: property.yaml,
                    }
                })
                .collect();
            let mut computed = projected_values.into_iter().collect::<Vec<_>>();
            computed.sort_by(|(left, _), (right, _)| left.cmp(right));
            for (key, observation) in computed {
                let value = read_value(&key, &observation.raw, &observation.raw);
                properties.push(Property {
                    key,
                    yaml: format_yaml_scalar(&value)?,
                    value,
                });
            }
            if let PropertyAction::Get { key } = &operation {
                ensure!(
                    !unavailable.contains(&normalized_key(key)),
                    "property '{key}' is unavailable in this group"
                );
                properties.retain(|property| normalized_key(&property.key) == normalized_key(key));
            }
            let status = if matches!(operation, PropertyAction::Get { .. }) && properties.is_empty()
            {
                "not_found"
            } else {
                "read"
            };
            let mut result = Receipt::new(display_path, status).observed(current.as_ref());
            result.properties = Some(properties);
            return Ok(result);
        }
        PropertyAction::Set {
            key,
            value,
            base_sha256,
        } => (key, Some(value), base_sha256, false),
        PropertyAction::Delete { key, base_sha256 } => (key, None, base_sha256, true),
    };
    check_projection(files, path, current.as_ref())?;
    validate_hash(base)?;
    let key_id = normalized_key(key);
    ensure!(
        !key_id.is_empty() && !key.chars().any(|c| c.is_control()),
        "invalid property key"
    );
    let frontmatter = Frontmatter::parse(&note.text)?;
    let properties = frontmatter.properties()?;
    if !is_delete {
        ensure!(
            !notes_peer::property_schema::is_observed_metadata_key(&key_id)
                && !notes_peer::property_schema::is_plugin_computed_property_key_str(&key_id)
                && !peer.plugin_owned_property_keys().contains(&key_id),
            "property '{key}' is computed and cannot be set",
        );
    }
    let target = properties
        .iter()
        .find(|property| normalized_key(&property.key) == key_id);
    if !base.eq_ignore_ascii_case(&note.sha256) {
        return Ok(Receipt::new(display_path, "conflict").observed(current.as_ref()));
    }
    if is_delete && target.is_none() {
        return Ok(Receipt::new(display_path, "not_found").observed(current.as_ref()));
    }
    let status = if is_delete {
        "deleted"
    } else if target.is_some() {
        "updated"
    } else {
        "created"
    };

    let text = frontmatter
        .change(key, value, target)
        .context("could not update frontmatter")?;
    if text == note.text {
        return Ok(Receipt::new(display_path, "already_current").observed(current.as_ref()));
    }
    save_page(store, files, path, display_path, &text, message, status)
}
