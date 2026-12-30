//! Ordered command ID lists stored independently of ordinary settings documents.

use std::collections::HashSet;

use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use uuid::Uuid;

use super::command_files::{
    CommandFileError, MOUNT, check_local_command_mount, local_command_namespace,
};
use crate::{
    LocalNotes,
    logical_path::{LogicalPath, path_comparison_key},
    workspace_path::SettingsPath,
};

/// Identifies a root or a direct child cell in a specific physical settings file.
#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct CommandPinCell {
    pub settings_path: String,
    pub child: Option<String>,
}

#[derive(Debug, uniffi::Record)]
pub struct CommandPinValue {
    pub revision: Option<String>,
    /// None reveals a shadowed cell. An explicit empty list shadows it.
    pub ids: Option<Vec<String>>,
}

#[derive(Debug, uniffi::Record)]
pub struct EffectiveCommandPin {
    pub command_id: String,
    pub source: CommandPinCell,
}

impl CommandPinCell {
    fn keys(&self) -> Result<(String, String), CommandFileError> {
        SettingsPath::parse(&self.settings_path).map_err(|error| CommandFileError::Invalid {
            detail: error.to_string(),
        })?;
        let child = self.child.as_deref().unwrap_or_default();
        if self.child.is_some()
            && (child.is_empty()
                || child.contains('/')
                || LogicalPath::parse_identity(&format!("/{child}")).is_err())
        {
            return Err(CommandFileError::Invalid {
                detail: "A command pin child must name one logical path component".into(),
            });
        }
        Ok((
            path_comparison_key(&self.settings_path),
            path_comparison_key(child),
        ))
    }

    fn at(scope: &LogicalPath) -> Option<Self> {
        let path = SettingsPath::from_exact_scope_path(scope.as_str()).ok()?;
        Some(Self {
            settings_path: path.as_str().to_owned(),
            child: None,
        })
    }

    fn in_parent(scope: &LogicalPath) -> Option<Self> {
        let mut cell = Self::at(&scope.parent()?)?;
        cell.child = scope.leaf().map(str::to_owned);
        Some(cell)
    }
}

fn read_cell(
    db: &Connection,
    keys: &(String, String),
) -> Result<CommandPinValue, CommandFileError> {
    let stored: Option<(String, Option<String>)> = db
        .query_row(
            "SELECT revision, ids FROM command_pin_cell WHERE settings_key = ?1 AND child_key = ?2",
            params![keys.0, keys.1],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .optional()?;
    let Some((revision, ids)) = stored else {
        return Ok(CommandPinValue {
            revision: None,
            ids: None,
        });
    };
    let ids = ids
        .map(|ids| serde_json::from_str(&ids))
        .transpose()
        .map_err(|_| CommandFileError::Storage)?;
    Ok(CommandPinValue {
        revision: Some(revision),
        ids,
    })
}

#[uniffi::export]
impl LocalNotes {
    pub fn read_command_pin_cell(
        &self,
        cell: CommandPinCell,
    ) -> Result<CommandPinValue, CommandFileError> {
        let store = self.store_lock().map_err(|_| CommandFileError::Storage)?;
        let tx = store.db.unchecked_transaction()?;
        check_local_command_mount(&tx)?;
        read_cell(&tx, &cell.keys()?)
    }

    pub fn write_command_pin_cell(
        &self,
        cell: CommandPinCell,
        expected_revision: Option<String>,
        ids: Option<Vec<String>>,
    ) -> Result<CommandPinValue, CommandFileError> {
        let keys = cell.keys()?;
        let mut store = self.store_lock().map_err(|_| CommandFileError::Storage)?;
        let tx = store
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        check_local_command_mount(&tx)?;
        let current = read_cell(&tx, &keys)?;
        if current.revision != expected_revision {
            return Err(CommandFileError::Conflict);
        }
        if let Some(ids) = &ids {
            let mut seen = HashSet::new();
            for id in ids {
                if id.trim().is_empty() || id.trim() != id || !seen.insert(id) {
                    return Err(CommandFileError::Invalid {
                        detail: "Pins require unique command IDs".into(),
                    });
                }
                if id.starts_with(MOUNT)
                    && !current.ids.as_ref().is_some_and(|ids| ids.contains(id))
                    && !tx.query_row(
                        "SELECT EXISTS(SELECT 1 FROM command_file WHERE path = ?1 AND body IS NOT NULL)",
                        [id],
                        |row| row.get::<_, bool>(0),
                    )?
                {
                    return Err(CommandFileError::Missing);
                }
            }
        }
        local_command_namespace(&tx)?;
        let revision = Uuid::new_v4().to_string();
        let body = ids
            .as_ref()
            .map(serde_json::to_string)
            .transpose()
            .map_err(|_| CommandFileError::Storage)?;
        tx.execute(
            "INSERT INTO command_pin_cell VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT(settings_key, child_key) DO UPDATE SET revision = excluded.revision, ids = excluded.ids",
            params![keys.0, keys.1, revision, body],
        )?;
        tx.commit()?;
        Ok(CommandPinValue {
            revision: Some(revision),
            ids,
        })
    }

    pub fn effective_command_pins(
        &self,
        path: String,
    ) -> Result<Vec<EffectiveCommandPin>, CommandFileError> {
        let mut scope = Some(LogicalPath::parse_identity(&path).map_err(|error| {
            CommandFileError::Invalid {
                detail: error.to_string(),
            }
        })?);
        let store = self.store_lock().map_err(|_| CommandFileError::Storage)?;
        let tx = store.db.unchecked_transaction()?;
        check_local_command_mount(&tx)?;
        let mut result = Vec::new();
        let mut seen = HashSet::new();
        while let Some(coordinate) = scope {
            for source in [
                CommandPinCell::at(&coordinate),
                CommandPinCell::in_parent(&coordinate),
            ]
            .into_iter()
            .flatten()
            {
                let Some(ids) = read_cell(&tx, &source.keys()?)?.ids else {
                    continue;
                };
                for command_id in ids {
                    if seen.insert(command_id.clone()) {
                        result.push(EffectiveCommandPin {
                            command_id,
                            source: source.clone(),
                        });
                    }
                }
                break;
            }
            scope = coordinate.parent();
        }
        Ok(result)
    }
}
