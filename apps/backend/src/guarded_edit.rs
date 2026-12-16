use std::collections::HashSet;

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
    cli_path::{
        load_path_resolver, missing_note_error, resolve_existing_with_hint,
        resolve_for_write_checked,
    },
    force::{ForceFlags, ForceOption},
    frontmatter::{Frontmatter, Property, normalized_key},
    live_edit::{
        EditSession, MAX_NOTE_BYTES, PathLocks, ProjectionChanged, has_frontmatter_lock,
        save_live_note, sha256_hex,
    },
    workspace_peer::FolderWorkspace,
};

#[derive(Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct BatchEntry {
    pub path: String,
    pub text: String,
    pub base_sha256: Option<String>,
}

#[derive(Debug, Deserialize, Serialize)]
#[serde(tag = "action", rename_all = "snake_case")]
pub enum PropertyAction {
    List,
    Get {
        key: String,
    },
    Create {
        key: String,
        value: Value,
        base_sha256: String,
    },
    Update {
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
    Batch {
        version: u32,
        entries: Vec<BatchEntry>,
        dry_run: bool,
        #[serde(default)]
        force: Vec<ForceOption>,
        session: Option<EditSession>,
    },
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
    let checkpoint = store.load(&format!("note/{}", entries[0].document))?;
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
    Ok(Some(Note { text, sha256, sync }))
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
    path_locks: &PathLocks,
    group_id: &str,
    request: GuardedRequest,
) -> Result<Value> {
    match request {
        GuardedRequest::Batch {
            version,
            entries,
            dry_run,
            force,
            session,
        } => {
            ensure!(version == 1, "unsupported manifest version {version}");
            ensure!(!entries.is_empty(), "manifest has no edits");
            let resolver = workspace.with_checkpoint(|store, _| load_path_resolver(store))?;
            let force_flags = ForceFlags::from_slice(&force);
            let mut keys = HashSet::new();
            let resolved_entries = entries
                .iter()
                .map(|entry| {
                    let (logical, resolved) =
                        resolve_for_write_checked(&entry.path, &resolver, &force_flags)?;
                    let storage = resolved.storage_path().clone();
                    ensure!(
                        keys.insert(storage.comparison_key()),
                        "duplicate destination {:?}",
                        logical.as_str()
                    );
                    ensure!(
                        entry.text.len() <= MAX_NOTE_BYTES,
                        "note exceeds size limit"
                    );
                    if let Some(hash) = &entry.base_sha256 {
                        validate_hash(hash)?;
                    }
                    Ok((storage, logical.as_str().to_owned()))
                })
                .collect::<Result<Vec<_>>>()?;
            let message = commit_message(session.as_ref());
            let mut results = Vec::with_capacity(entries.len());
            for ((path, display_path), entry) in resolved_entries.iter().zip(entries) {
                let lock = path_locks.for_path(&path.comparison_key());
                let _guard = lock.lock().await;
                let result = workspace
                    .with_checkpoint(|store, files| {
                        apply_page(
                            store,
                            files,
                            path,
                            display_path,
                            entry,
                            dry_run,
                            message.as_deref(),
                        )
                    })
                    .unwrap_or_else(|error| Receipt::error(display_path, error));
                if result.change_id.is_some() {
                    peer.nudge_sync();
                }
                results.push(result);
            }
            Ok(serde_json::json!({"version":1,"group_id":group_id,"results":results}))
        }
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
                output["group_id"] = group_id.into();
                return Ok(output);
            };
            let display_path = resolver
                .logical_for_storage(&storage_path)
                .as_str()
                .to_owned();
            let lock = path_locks.for_path(&storage_path.comparison_key());
            let _guard = lock.lock().await;
            let message = commit_message(session.as_ref());
            let result = workspace
                .with_checkpoint(|store, files| {
                    apply_property(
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
                peer.nudge_sync();
            }
            let mut output = serde_json::to_value(result)?;
            output["version"] = 1.into();
            output["group_id"] = group_id.into();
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

fn apply_page(
    store: &mut CheckpointStore,
    files: &MarkdownRoot,
    path: &WorkspacePath,
    display_path: &str,
    entry: BatchEntry,
    dry_run: bool,
    message: Option<&str>,
) -> Result<Receipt> {
    let current = load_note(store, path)?;
    let observed = current.as_ref();
    check_projection(files, path, observed)?;
    if let Some(note) = observed {
        if note.text == entry.text {
            return Ok(Receipt::new(display_path, "already_current").observed(observed));
        }
        if has_frontmatter_lock(&note.text) {
            return Ok(Receipt::new(display_path, "locked").observed(observed));
        }
        if !entry
            .base_sha256
            .is_some_and(|hash| hash.eq_ignore_ascii_case(&note.sha256))
        {
            return Ok(Receipt::new(display_path, "conflict").observed(observed));
        }
    } else if entry.base_sha256.is_some() {
        return Ok(Receipt::new(display_path, "not_found"));
    }

    if dry_run {
        let status = if observed.is_some() {
            "would_replace"
        } else {
            "would_create"
        };
        let mut receipt = Receipt::new(display_path, status).observed(observed);
        receipt.before = current.map(|note| note.text);
        receipt.after = Some(entry.text);
        return Ok(receipt);
    }
    let status = if observed.is_some() {
        "replaced"
    } else {
        "created"
    };
    save_page(
        store,
        files,
        path,
        display_path,
        &entry.text,
        message,
        status,
    )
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
    let read = matches!(operation, PropertyAction::List | PropertyAction::Get { .. });
    if !read && has_frontmatter_lock(&note.text) {
        return Ok(Receipt::new(display_path, "locked").observed(current.as_ref()));
    }
    let frontmatter = Frontmatter::parse(&note.text)?;
    let mut properties = frontmatter.properties()?;
    let (key, value, base, create, status) = match &operation {
        PropertyAction::List | PropertyAction::Get { .. } => {
            if let PropertyAction::Get { key } = &operation {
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
        PropertyAction::Create {
            key,
            value,
            base_sha256,
        } => (key, Some(value), base_sha256, true, "created"),
        PropertyAction::Update {
            key,
            value,
            base_sha256,
        } => (key, Some(value), base_sha256, false, "updated"),
        PropertyAction::Delete { key, base_sha256 } => (key, None, base_sha256, false, "deleted"),
    };
    check_projection(files, path, current.as_ref())?;
    validate_hash(base)?;
    let key_id = normalized_key(key);
    ensure!(
        !key_id.is_empty() && !key.chars().any(|c| c.is_control()),
        "invalid property key"
    );
    ensure!(
        !matches!(key_id.as_str(), "lock" | "locked_by" | "locked by"),
        "use the note lock workflow for {key}"
    );
    let target = properties
        .iter()
        .find(|property| normalized_key(&property.key) == key_id);
    if !base.eq_ignore_ascii_case(&note.sha256) || (create && target.is_some()) {
        return Ok(Receipt::new(display_path, "conflict").observed(current.as_ref()));
    }
    if !create && target.is_none() {
        return Ok(Receipt::new(display_path, "not_found").observed(current.as_ref()));
    }

    let text = frontmatter
        .change(key, value, target)
        .context("could not update frontmatter")?;
    if text == note.text {
        return Ok(Receipt::new(display_path, "already_current").observed(current.as_ref()));
    }
    save_page(store, files, path, display_path, &text, message, status)
}
