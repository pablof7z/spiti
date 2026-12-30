//! Synced workspace command files stored in `SETTINGS_ROOM` under `/.commands/<slug>.json`.

use std::{
    collections::{BTreeMap, HashSet},
    sync::Arc,
};

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use uuid::Uuid;

use super::{CheckpointStore, FileCatalog};
use crate::{
    LocalNotes,
    group_mobile::GroupMobile,
    logical_path::LogicalPath,
    path_scope::PathScope,
    workspace::{SETTINGS_ROOM, SettingsCatalog, parse_note_room_uuid},
    workspace_ops::{read_settings_claims, write_settings_for_path},
    workspace_path::{COMMANDS_DIR_NAME, SettingsPath, slugify_label},
    workspace_url::{FfiSpitiNoteDeepLink, FfiSpitiUrl, FfiWorkspaceAddress, format_spiti_url},
};

const MOUNT: &str = "/.commands/";

pub fn is_command_file_path(path: &str) -> bool {
    path.trim()
        .trim_start_matches('/')
        .split('/')
        .next()
        .is_some_and(|component| component.eq_ignore_ascii_case(COMMANDS_DIR_NAME))
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct CommandBody {
    title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    icon: Option<String>,
    steps: Vec<CommandStep>,
    next_input_number: u32,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct CommandStep {
    number: u32,
    command: String,
    #[serde(default)]
    bindings: BTreeMap<String, CommandBinding>,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
enum CommandBinding {
    Literal {
        value: Value,
    },
    NotePath {
        note: Uuid,
    },
    WorkspaceUri {
        note: Uuid,
        fragment: Option<String>,
    },
    Output {
        step: u32,
        field: String,
    },
}

impl CommandBody {
    fn validate(&self) -> Result<(), CommandFileError> {
        if self.title.trim().is_empty() || self.steps.is_empty() {
            return Err(CommandFileError::Invalid {
                detail: "A command needs a title and at least one step".into(),
            });
        }
        let mut earlier = HashSet::new();
        for step in &self.steps {
            if step.command.trim().is_empty()
                || step.number >= self.next_input_number
                || earlier.contains(&step.number)
            {
                return Err(CommandFileError::Invalid {
                    detail: format!("Invalid command occurrence {}", step.number),
                });
            }
            for (key, binding) in &step.bindings {
                if key.trim().is_empty() {
                    return Err(CommandFileError::Invalid {
                        detail: "An input binding needs a key".into(),
                    });
                }
                if let CommandBinding::Output {
                    step: source,
                    field,
                } = binding
                    && (!earlier.contains(source) || field.trim().is_empty())
                {
                    return Err(CommandFileError::Invalid {
                        detail: format!("{}.{} must reference an earlier output", step.number, key),
                    });
                }
            }
            earlier.insert(step.number);
        }
        Ok(())
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Definition {
    version: u32,
    body: CommandBody,
}

#[derive(Debug, uniffi::Record)]
pub struct CommandFile {
    pub path: String,
    pub revision: String,
    pub document: String,
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum CommandFileError {
    #[error("Command files are unavailable for this workspace")]
    Unavailable,
    #[error("Command file is unavailable")]
    Missing,
    #[error("Command file revision conflict")]
    Conflict,
    #[error("Invalid command file: {detail}")]
    Invalid { detail: String },
    #[error("Command checkpoint operation failed")]
    Storage,
}

fn decode_body(raw: &str) -> Result<CommandBody, CommandFileError> {
    let body: CommandBody =
        serde_json::from_str(raw).map_err(|error| CommandFileError::Invalid {
            detail: error.to_string(),
        })?;
    body.validate()?;
    Ok(body)
}

fn decode_definition(raw: &str) -> Result<Definition, CommandFileError> {
    let def: Definition = serde_json::from_str(raw).map_err(|error| CommandFileError::Invalid {
        detail: error.to_string(),
    })?;
    if def.version != 1 {
        return Err(CommandFileError::Invalid {
            detail: format!("Unsupported command file version {}", def.version),
        });
    }
    def.body.validate()?;
    Ok(def)
}

fn encode_definition(
    def: &Definition,
) -> Result<(String, String, Map<String, Value>), CommandFileError> {
    let document = serde_json::to_string(def).map_err(|_| CommandFileError::Storage)?;
    let revision = blake3::hash(document.as_bytes()).to_hex().to_string();
    let Value::Object(map) = serde_json::to_value(def).map_err(|_| CommandFileError::Storage)?
    else {
        return Err(CommandFileError::Storage);
    };
    Ok((document, revision, map))
}

fn file_result(path: String, def: &Definition) -> Result<CommandFile, CommandFileError> {
    let (document, revision, _) = encode_definition(def)?;
    Ok(CommandFile {
        path,
        revision,
        document,
    })
}

fn command_path_for_operation(title: &str, operation: Uuid) -> String {
    let slug = slugify_label(title);
    let slug = if slug.is_empty() {
        "command"
    } else {
        slug.as_str()
    };
    format!("{MOUNT}{slug}-{}", operation.simple())
}

fn read_synced_command(
    store: &CheckpointStore,
    logical_path: &str,
) -> Result<(SettingsPath, String, Definition), CommandFileError> {
    let settings_path = SettingsPath::command_file_path(logical_path).map_err(|error| {
        CommandFileError::Invalid {
            detail: error.to_string(),
        }
    })?;
    let canonical_id = settings_path
        .command_id()
        .ok_or(CommandFileError::Missing)?;
    if !store
        .contains(SETTINGS_ROOM)
        .map_err(|_| CommandFileError::Storage)?
    {
        return Err(CommandFileError::Missing);
    }
    let catalog_doc = store
        .load(SETTINGS_ROOM)
        .map_err(|_| CommandFileError::Storage)?;
    let catalog =
        SettingsCatalog::load(&catalog_doc.document).map_err(|_| CommandFileError::Storage)?;
    let key = settings_path.comparison_key();
    let matching: Vec<_> = catalog
        .entries()
        .filter(|entry| entry.path.comparison_key() == key)
        .collect();
    if matching.is_empty() {
        return Err(CommandFileError::Missing);
    }
    let map =
        read_settings_claims(store, &matching, false).map_err(|_| CommandFileError::Storage)?;
    if map.is_empty() {
        return Err(CommandFileError::Missing);
    }
    let def: Definition =
        serde_json::from_value(Value::Object(map)).map_err(|_| CommandFileError::Missing)?;
    Ok((settings_path, canonical_id, def))
}

fn list_synced_command_ids(store: &CheckpointStore) -> Result<Vec<String>, CommandFileError> {
    if !store
        .contains(SETTINGS_ROOM)
        .map_err(|_| CommandFileError::Storage)?
    {
        return Ok(Vec::new());
    }
    let catalog_doc = store
        .load(SETTINGS_ROOM)
        .map_err(|_| CommandFileError::Storage)?;
    let catalog =
        SettingsCatalog::load(&catalog_doc.document).map_err(|_| CommandFileError::Storage)?;
    let mut ids: Vec<String> = catalog
        .claims()
        .into_values()
        .filter_map(|group| {
            let winner = group.iter().min_by_key(|entry| entry.document)?;
            winner.path.command_id()
        })
        .collect();
    ids.sort();
    Ok(ids)
}

#[uniffi::export]
impl LocalNotes {
    pub fn list_command_files(&self) -> Result<Vec<String>, CommandFileError> {
        let store = self.store_lock().map_err(|_| CommandFileError::Storage)?;
        list_synced_command_ids(&store)
    }

    pub fn read_command_file(&self, path: String) -> Result<CommandFile, CommandFileError> {
        let store = self.store_lock().map_err(|_| CommandFileError::Storage)?;
        let (_, canonical_id, def) = read_synced_command(&store, &path)?;
        file_result(canonical_id, &def)
    }

    pub fn command_note_anchor(&self, path: String) -> Result<Option<String>, CommandFileError> {
        let mut store = self.store_lock().map_err(|_| CommandFileError::Storage)?;
        let catalog = store
            .file_catalog()
            .map_err(|_| CommandFileError::Storage)?;
        let scope = self
            .own_scope_locked(&store)
            .map_err(|_| CommandFileError::Storage)?;
        Ok(note_anchor(&catalog, &scope, &path).map(|id| id.to_string()))
    }

    /// The invocation view resolves anchored values from one committed catalog.
    /// The file interface continues to return the stored, identity-based definition.
    pub fn read_resolved_command_file(
        &self,
        path: String,
    ) -> Result<CommandFile, CommandFileError> {
        let mut store = self.store_lock().map_err(|_| CommandFileError::Storage)?;
        store
            .ensure_search_index_populated()
            .map_err(|_| CommandFileError::Storage)?;
        let scope = self
            .own_scope_locked(&store)
            .map_err(|_| CommandFileError::Storage)?;
        let (_, canonical_id, mut def) = read_synced_command(&store, &path)?;
        let (_, stored_revision, _) = encode_definition(&def)?;
        if def.body.steps.iter().any(|step| {
            step.bindings.values().any(|binding| {
                matches!(
                    binding,
                    CommandBinding::NotePath { .. } | CommandBinding::WorkspaceUri { .. }
                )
            })
        }) {
            let catalog = store
                .file_catalog()
                .map_err(|_| CommandFileError::Storage)?;
            resolve_note_bindings(&mut def.body, &catalog, &scope)?;
        }
        let (document, _, _) = encode_definition(&def)?;
        Ok(CommandFile {
            path: canonical_id,
            revision: stored_revision,
            document,
        })
    }

    pub fn create_command_file(
        &self,
        operation: String,
        body: String,
    ) -> Result<CommandFile, CommandFileError> {
        let operation = Uuid::parse_str(&operation).map_err(|_| CommandFileError::Invalid {
            detail: "Creation requires a UUID operation ID".into(),
        })?;
        let body = decode_body(&body)?;
        let def = Definition { version: 1, body };
        let path = command_path_for_operation(&def.body.title, operation);
        let settings_path =
            SettingsPath::command_file_path(&path).map_err(|error| CommandFileError::Invalid {
                detail: error.to_string(),
            })?;
        let (document, revision, map) = encode_definition(&def)?;

        let mut store = self.store_lock().map_err(|_| CommandFileError::Storage)?;
        let op_suffix = format!("-{}", operation.simple());
        for existing_path in list_synced_command_ids(&store)? {
            if existing_path.ends_with(&op_suffix) {
                let (_, existing_id, existing_def) = read_synced_command(&store, &existing_path)?;
                if existing_def == def {
                    return file_result(existing_id, &existing_def);
                }
                return Err(CommandFileError::Conflict);
            }
        }
        let has_group_people = GroupMobile::people(&store).ok().flatten().is_some();
        write_settings_for_path(
            &mut store,
            self.folder.as_deref(),
            has_group_people,
            settings_path,
            Some(map),
        )
        .map_err(|_| CommandFileError::Storage)?;
        drop(store);
        self.peer.nudge_sync();
        Ok(CommandFile {
            path,
            revision,
            document,
        })
    }

    /// Copy an approved revision between any two workspaces (local or synced).
    pub fn copy_command_file(
        &self,
        path: String,
        source_revision: String,
        destination: Arc<LocalNotes>,
        operation: String,
        supported_leaves: Vec<String>,
        reviewed_note_paths: std::collections::HashMap<String, String>,
    ) -> Result<String, CommandFileError> {
        let reviewed_note_paths: BTreeMap<_, _> = reviewed_note_paths.into_iter().collect();
        if std::ptr::eq(self.store_mutex(), destination.store_mutex()) {
            return Err(CommandFileError::Invalid {
                detail: "Choose a different destination workspace".into(),
            });
        }
        let operation = Uuid::parse_str(&operation).map_err(|_| CommandFileError::Invalid {
            detail: "Copy requires a UUID operation ID".into(),
        })?;
        let op_suffix = format!("-{}", operation.simple());
        {
            let store = destination
                .store_lock()
                .map_err(|_| CommandFileError::Storage)?;
            for existing_path in list_synced_command_ids(&store)? {
                if existing_path.ends_with(&op_suffix) {
                    return Ok(existing_path);
                }
            }
        }

        let mut body = {
            let store = self.store_lock().map_err(|_| CommandFileError::Storage)?;
            let (_, _, def) = read_synced_command(&store, &path)?;
            let (_, current_rev, _) = encode_definition(&def)?;
            if current_rev != source_revision {
                return Err(CommandFileError::Conflict);
            }
            def.body
        };

        let mut store = destination
            .store_lock()
            .map_err(|_| CommandFileError::Storage)?;
        if !reviewed_note_paths.is_empty() {
            store
                .ensure_search_index_populated()
                .map_err(|_| CommandFileError::Storage)?;
        }
        let scope = destination
            .own_scope_locked(&store)
            .map_err(|_| CommandFileError::Storage)?;
        let catalog = if reviewed_note_paths.is_empty() {
            None
        } else {
            Some(
                store
                    .file_catalog()
                    .map_err(|_| CommandFileError::Storage)?,
            )
        };
        adapt_copy_bindings(
            &mut body,
            &supported_leaves,
            catalog.as_ref(),
            &scope,
            reviewed_note_paths,
        )?;
        let def = Definition { version: 1, body };
        let dest_path = command_path_for_operation(&def.body.title, operation);
        let settings_path = SettingsPath::command_file_path(&dest_path).map_err(|error| {
            CommandFileError::Invalid {
                detail: error.to_string(),
            }
        })?;
        match read_synced_command(&store, &dest_path) {
            Ok((_, existing_id, existing_def)) => {
                if existing_def == def {
                    return Ok(existing_id);
                }
                return Err(CommandFileError::Conflict);
            }
            Err(CommandFileError::Missing) => {}
            Err(error) => return Err(error),
        }
        let (_, _, map) = encode_definition(&def)?;
        let has_group_people = GroupMobile::people(&store).ok().flatten().is_some();
        write_settings_for_path(
            &mut store,
            destination.folder.as_deref(),
            has_group_people,
            settings_path,
            Some(map),
        )
        .map_err(|_| CommandFileError::Storage)?;
        drop(store);
        destination.peer.nudge_sync();
        Ok(dest_path)
    }

    pub fn replace_command_file(
        &self,
        path: String,
        revision: String,
        document: String,
    ) -> Result<CommandFile, CommandFileError> {
        let next = decode_definition(&document)?;
        let (encoded, next_rev, map) = encode_definition(&next)?;
        let mut store = self.store_lock().map_err(|_| CommandFileError::Storage)?;
        let (settings_path, canonical_id, current) = read_synced_command(&store, &path)?;
        let (_, current_rev, _) = encode_definition(&current)?;
        if current_rev != revision {
            return Err(CommandFileError::Conflict);
        }
        let prior_commands: BTreeMap<u32, &str> = current
            .body
            .steps
            .iter()
            .map(|step| (step.number, step.command.as_str()))
            .collect();
        for step in &next.body.steps {
            if let Some(previous) = prior_commands.get(&step.number)
                && *previous != step.command.as_str()
            {
                return Err(CommandFileError::Invalid {
                    detail: format!(
                        "Cannot reuse step occurrence {} for a different command",
                        step.number
                    ),
                });
            }
        }
        let has_group_people = GroupMobile::people(&store).ok().flatten().is_some();
        write_settings_for_path(
            &mut store,
            self.folder.as_deref(),
            has_group_people,
            settings_path,
            Some(map),
        )
        .map_err(|_| CommandFileError::Storage)?;
        drop(store);
        self.peer.nudge_sync();
        Ok(CommandFile {
            path: canonical_id,
            revision: next_rev,
            document: encoded,
        })
    }

    pub fn delete_command_file(
        &self,
        path: String,
        revision: String,
    ) -> Result<(), CommandFileError> {
        let mut store = self.store_lock().map_err(|_| CommandFileError::Storage)?;
        let (settings_path, _, current) = read_synced_command(&store, &path)?;
        let (_, current_rev, _) = encode_definition(&current)?;
        if current_rev != revision {
            return Err(CommandFileError::Conflict);
        }
        let has_group_people = GroupMobile::people(&store).ok().flatten().is_some();
        write_settings_for_path(
            &mut store,
            self.folder.as_deref(),
            has_group_people,
            settings_path,
            None,
        )
        .map_err(|_| CommandFileError::Storage)?;
        drop(store);
        self.peer.nudge_sync();
        Ok(())
    }
}

fn note_anchor(catalog: &FileCatalog, scope: &PathScope, path: &str) -> Option<Uuid> {
    let path = LogicalPath::parse_identity(path).ok()?;
    let storage = catalog.resolver().resolve_existing(&path)?;
    let note = catalog.exact(&storage)?;
    if note.is_draft || !scope.matches_workspace_path(&storage, catalog.resolver()) {
        return None;
    }
    let id = parse_note_room_uuid(&note.room)?;
    (catalog.winning_claim_at(&storage)?.document == id).then_some(id)
}

fn resolve_note_bindings(
    body: &mut CommandBody,
    catalog: &FileCatalog,
    scope: &PathScope,
) -> Result<(), CommandFileError> {
    for step in &mut body.steps {
        for (key, binding) in &mut step.bindings {
            let (id, uri) = match binding {
                CommandBinding::NotePath { note } => (*note, None),
                CommandBinding::WorkspaceUri { note, fragment } => (*note, Some(fragment.clone())),
                _ => continue,
            };
            let needs_repair = || CommandFileError::Invalid {
                detail: format!("{}.{} needs note binding repair", step.number, key),
            };
            let entry = catalog
                .winning_claim_for(id)
                .filter(|entry| {
                    entry.document == id
                        && scope.matches_workspace_path(&entry.path, catalog.resolver())
                })
                .filter(|entry| {
                    catalog.exact(&entry.path).is_some_and(|note| {
                        !note.is_draft && parse_note_room_uuid(&note.room) == Some(id)
                    })
                })
                .ok_or_else(needs_repair)?;
            let path = catalog
                .resolver()
                .logical_for_storage(&entry.path)
                .as_str()
                .to_owned();
            let value = match uri {
                None => path,
                Some(fragment) => format_spiti_url(FfiSpitiUrl::Note {
                    link: FfiSpitiNoteDeepLink {
                        workspace_address: FfiWorkspaceAddress::DefaultLocal,
                        path,
                        item_id: fragment,
                        disposition: None,
                    },
                })
                .ok_or_else(needs_repair)?,
            };
            *binding = CommandBinding::Literal {
                value: Value::String(value),
            };
        }
    }
    Ok(())
}

fn adapt_copy_bindings(
    body: &mut CommandBody,
    supported_leaves: &[String],
    catalog: Option<&FileCatalog>,
    scope: &PathScope,
    mut reviewed: BTreeMap<String, String>,
) -> Result<(), CommandFileError> {
    for step in &mut body.steps {
        if !supported_leaves.contains(&step.command) {
            return Err(CommandFileError::Invalid {
                detail: format!("The destination does not support {}", step.command),
            });
        }
        for (key, binding) in &mut step.bindings {
            let note = match binding {
                CommandBinding::Output { .. } => continue,
                CommandBinding::NotePath { note } | CommandBinding::WorkspaceUri { note, .. } => {
                    note
                }
                CommandBinding::Literal { .. } => {
                    return Err(CommandFileError::Invalid {
                        detail: format!(
                            "{}.{} requires destination binding review",
                            step.number, key
                        ),
                    });
                }
            };
            let public_key = format!("{}.{}", step.number, key);
            let path = reviewed
                .remove(&public_key)
                .ok_or_else(|| CommandFileError::Invalid {
                    detail: format!("{public_key} requires destination binding review"),
                })?;
            *note = catalog
                .and_then(|catalog| note_anchor(catalog, scope, &path))
                .ok_or_else(|| CommandFileError::Invalid {
                    detail: format!(
                        "The reviewed destination note for {public_key} is unavailable"
                    ),
                })?;
        }
    }
    if let Some((key, _)) = reviewed.first_key_value() {
        return Err(CommandFileError::Invalid {
            detail: format!("Unknown destination review input '{key}'"),
        });
    }
    Ok(())
}
