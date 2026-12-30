//! Typed command files in the local checkpoint. These rows have no ordinary room projection.

use std::{
    collections::{BTreeMap, HashSet},
    sync::Arc,
};

use rusqlite::{OptionalExtension, TransactionBehavior, params};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use uuid::Uuid;

use super::{CheckpointStore, read_peer_setting};
use crate::{LocalNotes, workspace_path::slugify_label};

const NAMESPACE_KEY: &str = "command-workspace-id";
pub(super) const MOUNT: &str = "/.commands/";

pub fn is_command_file_path(path: &str) -> bool {
    path.trim()
        .trim_start_matches('/')
        .split('/')
        .next()
        .is_some_and(|component| component.eq_ignore_ascii_case(".commands"))
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct CommandClaim {
    workspace: Uuid,
    nonce: Uuid,
    slug: String,
}

impl CommandClaim {
    fn path(&self) -> String {
        format!("{MOUNT}{}-{}", self.slug, self.nonce.simple())
    }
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

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Definition {
    version: u32,
    claim: CommandClaim,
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

impl From<rusqlite::Error> for CommandFileError {
    fn from(_: rusqlite::Error) -> Self {
        Self::Storage
    }
}

fn decode_document<T: serde::de::DeserializeOwned>(document: &str) -> Result<T, CommandFileError> {
    serde_json::from_str(document).map_err(|error| CommandFileError::Invalid {
        detail: error.to_string(),
    })
}

fn encode_document<T: Serialize>(document: &T) -> Result<String, CommandFileError> {
    serde_json::to_string(document).map_err(|_| CommandFileError::Storage)
}

fn file_result(
    claim: CommandClaim,
    revision: String,
    body: CommandBody,
) -> Result<CommandFile, CommandFileError> {
    Ok(CommandFile {
        path: claim.path(),
        revision,
        document: encode_document(&Definition {
            version: 1,
            claim,
            body,
        })?,
    })
}

pub(super) fn check_local_command_mount(db: &rusqlite::Connection) -> Result<(), CommandFileError> {
    // Linked workspaces need typed command policy admission before exposing this mount.
    match read_peer_setting(db, "has-group-roster").map_err(|_| CommandFileError::Storage)? {
        None => Ok(()),
        Some(_) => Err(CommandFileError::Unavailable),
    }
}

fn read_command_namespace(db: &rusqlite::Connection) -> Result<Option<Uuid>, CommandFileError> {
    read_peer_setting(db, NAMESPACE_KEY)
        .map_err(|_| CommandFileError::Storage)?
        .map(|namespace| Uuid::from_slice(&namespace).map_err(|_| CommandFileError::Storage))
        .transpose()
}

pub(super) fn local_command_namespace(db: &rusqlite::Connection) -> Result<Uuid, CommandFileError> {
    db.execute(
        "INSERT OR IGNORE INTO peer_setting VALUES (?1, ?2)",
        params![NAMESPACE_KEY, Uuid::new_v4().as_bytes().as_slice()],
    )?;
    read_command_namespace(db)?.ok_or(CommandFileError::Storage)
}

fn read_local_command(
    db: &rusqlite::Connection,
    path: &str,
) -> Result<(CommandClaim, String, CommandBody), CommandFileError> {
    let (claim, revision, body): (String, String, String) = db
        .query_row(
            "SELECT claim, revision, body FROM command_file WHERE path = ? AND body IS NOT NULL",
            [path],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
        )
        .optional()?
        .ok_or(CommandFileError::Missing)?;
    Ok((decode_document(&claim)?, revision, decode_document(&body)?))
}

fn insert_local_command(
    tx: &rusqlite::Transaction<'_>,
    operation: Uuid,
    body: CommandBody,
    initial: String,
) -> Result<CommandFile, CommandFileError> {
    let claim = CommandClaim {
        workspace: local_command_namespace(tx)?,
        nonce: Uuid::new_v4(),
        slug: slugify_label(&body.title),
    };
    let file = file_result(claim.clone(), Uuid::new_v4().to_string(), body)?;
    tx.execute(
        "INSERT INTO command_file VALUES (?1, ?2, ?3, ?4, ?5, ?3)",
        params![
            file.path,
            operation.to_string(),
            initial,
            encode_document(&claim)?,
            file.revision
        ],
    )?;
    Ok(file)
}

#[derive(Serialize)]
struct CopySource<'a> {
    workspace: Uuid,
    path: &'a str,
    revision: &'a str,
}

fn copy_receipt(
    db: &rusqlite::Connection,
    operation: &str,
    source: &str,
) -> Result<Option<String>, CommandFileError> {
    let prior = db
        .query_row(
            "SELECT source, path FROM command_copy_receipt WHERE operation = ?",
            [operation],
            |row| Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?)),
        )
        .optional()?;
    match prior {
        Some((original, path)) if original == source => Ok(Some(path)),
        Some(_) => Err(CommandFileError::Conflict),
        None => Ok(None),
    }
}

impl CheckpointStore {
    fn create_local_command(
        &mut self,
        operation: Uuid,
        body: CommandBody,
    ) -> Result<CommandFile, CommandFileError> {
        body.validate()?;
        let initial = encode_document(&body)?;
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        check_local_command_mount(&tx)?;
        let prior = tx
            .query_row(
                "SELECT initial_body, claim, revision, body FROM command_file WHERE operation = ?",
                [operation.to_string()],
                |row| {
                    Ok((
                        row.get::<_, String>(0)?,
                        row.get::<_, String>(1)?,
                        row.get::<_, String>(2)?,
                        row.get::<_, Option<String>>(3)?,
                    ))
                },
            )
            .optional()?;
        if let Some((original, claim, revision, current)) = prior {
            if original != initial {
                return Err(CommandFileError::Conflict);
            }
            let current = current.ok_or(CommandFileError::Missing)?;
            return file_result(
                decode_document(&claim)?,
                revision,
                decode_document(&current)?,
            );
        }

        let file = insert_local_command(&tx, operation, body, initial)?;
        tx.commit()?;
        Ok(file)
    }

    fn update_local_command(
        &mut self,
        path: &str,
        expected: &str,
        replacement: Option<Definition>,
    ) -> Result<Option<CommandFile>, CommandFileError> {
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        check_local_command_mount(&tx)?;
        let (claim, current_revision, current_body) = read_local_command(&tx, path)?;
        if current_revision != expected {
            return Err(CommandFileError::Conflict);
        }
        let revision = Uuid::new_v4().to_string();
        let (body, result) = if let Some(definition) = replacement {
            if definition.version != 1 || definition.claim != claim {
                return Err(CommandFileError::Invalid {
                    detail: "The command claim and format version are immutable".into(),
                });
            }
            definition.body.validate()?;
            let old_commands: BTreeMap<_, _> = current_body
                .steps
                .iter()
                .map(|step| (step.number, step.command.as_str()))
                .collect();
            if definition.body.next_input_number < current_body.next_input_number
                || definition.body.steps.iter().any(|step| {
                    step.number < current_body.next_input_number
                        && old_commands.get(&step.number).copied() != Some(step.command.as_str())
                })
            {
                return Err(CommandFileError::Invalid {
                    detail: "Retired occurrence numbers cannot be reused".into(),
                });
            }
            let body = encode_document(&definition.body)?;
            let result = file_result(definition.claim, revision.clone(), definition.body)?;
            (Some(body), Some(result))
        } else {
            (None, None)
        };
        tx.execute(
            "UPDATE command_file SET revision = ?1, body = ?2 WHERE path = ?3",
            params![revision, body, path],
        )?;
        tx.commit()?;
        Ok(result)
    }
}

#[uniffi::export]
impl LocalNotes {
    pub fn list_command_files(&self) -> Result<Vec<String>, CommandFileError> {
        let store = self.store_lock().map_err(|_| CommandFileError::Storage)?;
        let tx = store.db.unchecked_transaction()?;
        check_local_command_mount(&tx)?;
        let mut query =
            tx.prepare("SELECT path FROM command_file WHERE body IS NOT NULL ORDER BY path")?;
        Ok(query
            .query_map([], |row| row.get(0))?
            .collect::<Result<Vec<_>, _>>()?)
    }

    pub fn read_command_file(&self, path: String) -> Result<CommandFile, CommandFileError> {
        let store = self.store_lock().map_err(|_| CommandFileError::Storage)?;
        let tx = store.db.unchecked_transaction()?;
        check_local_command_mount(&tx)?;
        let (claim, revision, body) = read_local_command(&tx, &path)?;
        file_result(claim, revision, body)
    }

    pub fn create_command_file(
        &self,
        operation: String,
        body: String,
    ) -> Result<CommandFile, CommandFileError> {
        let operation = Uuid::parse_str(&operation).map_err(|_| CommandFileError::Invalid {
            detail: "Creation requires a UUID operation ID".into(),
        })?;
        let mut store = self.store_lock().map_err(|_| CommandFileError::Storage)?;
        store.create_local_command(operation, decode_document(&body)?)
    }

    /// Copy an approved revision between local command mounts. The destination owner
    /// supplies the leaf IDs it supports. Bindings that need destination review are
    /// rejected until the owner can prove their destination semantics.
    pub fn copy_local_command_file(
        &self,
        path: String,
        source_revision: String,
        destination: Arc<LocalNotes>,
        operation: String,
        supported_leaves: Vec<String>,
    ) -> Result<String, CommandFileError> {
        if std::ptr::eq(self.store_mutex(), destination.store_mutex()) {
            return Err(CommandFileError::Invalid {
                detail: "Choose a different destination workspace".into(),
            });
        }
        let operation = Uuid::parse_str(&operation)
            .map_err(|_| CommandFileError::Invalid {
                detail: "Copy requires a UUID operation ID".into(),
            })?
            .to_string();
        {
            let store = destination
                .store_lock()
                .map_err(|_| CommandFileError::Storage)?;
            check_local_command_mount(&store.db)?;
        }
        let source = {
            let store = self.store_lock().map_err(|_| CommandFileError::Storage)?;
            let tx = store.db.unchecked_transaction()?;
            check_local_command_mount(&tx)?;
            encode_document(&CopySource {
                workspace: read_command_namespace(&tx)?.ok_or(CommandFileError::Missing)?,
                path: &path,
                revision: &source_revision,
            })?
        };
        {
            let store = destination
                .store_lock()
                .map_err(|_| CommandFileError::Storage)?;
            let tx = store.db.unchecked_transaction()?;
            check_local_command_mount(&tx)?;
            if let Some(path) = copy_receipt(&tx, &operation, &source)? {
                return Ok(path);
            }
        }

        // Release each writer before acquiring the other. The source read is a
        // snapshot of the exact approved revision. The destination transaction
        // repeats the receipt lookup to serialize concurrent retries.
        let approved = self.local_command_copy_body(&path, &source_revision, &supported_leaves);
        let mut store = destination
            .store_lock()
            .map_err(|_| CommandFileError::Storage)?;
        let tx = store
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        check_local_command_mount(&tx)?;
        if let Some(path) = copy_receipt(&tx, &operation, &source)? {
            return Ok(path);
        }
        let body = approved?;
        let initial = encode_document(&body)?;
        let file = insert_local_command(&tx, Uuid::new_v4(), body, initial)?;
        tx.execute(
            "INSERT INTO command_copy_receipt(operation, source, path) VALUES (?1, ?2, ?3)",
            params![operation, source, file.path],
        )?;
        tx.commit()?;
        Ok(file.path)
    }

    pub fn replace_command_file(
        &self,
        path: String,
        revision: String,
        document: String,
    ) -> Result<CommandFile, CommandFileError> {
        let mut store = self.store_lock().map_err(|_| CommandFileError::Storage)?;
        store
            .update_local_command(&path, &revision, Some(decode_document(&document)?))?
            .ok_or(CommandFileError::Storage)
    }

    pub fn delete_command_file(
        &self,
        path: String,
        revision: String,
    ) -> Result<(), CommandFileError> {
        self.store_lock()
            .map_err(|_| CommandFileError::Storage)?
            .update_local_command(&path, &revision, None)?;
        Ok(())
    }
}

impl LocalNotes {
    fn local_command_copy_body(
        &self,
        path: &str,
        expected: &str,
        supported_leaves: &[String],
    ) -> Result<CommandBody, CommandFileError> {
        let store = self.store_lock().map_err(|_| CommandFileError::Storage)?;
        let tx = store.db.unchecked_transaction()?;
        check_local_command_mount(&tx)?;
        let (_, revision, body) = read_local_command(&tx, path)?;
        if revision != expected {
            return Err(CommandFileError::Conflict);
        }
        drop(tx);
        drop(store);
        for step in &body.steps {
            if !supported_leaves.contains(&step.command) {
                return Err(CommandFileError::Invalid {
                    detail: format!("The destination does not support {}", step.command),
                });
            }
            if let Some((key, _)) = step
                .bindings
                .iter()
                .find(|(_, value)| !matches!(value, CommandBinding::Output { .. }))
            {
                return Err(CommandFileError::Invalid {
                    detail: format!(
                        "{}.{} requires destination binding review",
                        step.number, key
                    ),
                });
            }
        }
        Ok(body)
    }
}
