use std::{
    collections::BTreeMap,
    fs::{self, OpenOptions},
    io::Write,
    path::{Path, PathBuf},
    sync::Mutex,
};

use anyhow::{Context, Result};
use serde::{Deserialize, Serialize};

use crate::config::HookEvent;

pub const HOOK_ERRORS_FILENAME: &str = "hook-errors.json";
pub(crate) const MAX_ERROR_SNIPPET_BYTES: usize = 512;

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct HookLogEntry {
    pub timestamp_ms: i64,
    pub hook_id: String,
    pub event: HookEvent,
    pub group: String,
    pub path: String,
    pub status: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub exit_code: Option<i32>,
    pub duration_ms: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct HookErrorEntry {
    pub hook: String,
    pub path: String,
    pub exit_code: Option<i32>,
    pub error: String,
    pub timestamp_ms: i64,
}

pub fn hook_errors_path_for_log(log_path: &Path) -> PathBuf {
    log_path.with_file_name(HOOK_ERRORS_FILENAME)
}

fn summarize_hook_error(entry: &HookLogEntry) -> String {
    if let Some(raw) = entry.error.as_deref() {
        for line in raw.lines() {
            let trimmed = line.trim();
            if !trimmed.is_empty() {
                return truncate_utf8(trimmed, MAX_ERROR_SNIPPET_BYTES);
            }
        }
    }
    if let Some(code) = entry.exit_code {
        format!("exited with status {code}")
    } else {
        entry.status.clone()
    }
}

/// Serialized, atomic owner for `~/.spiti/daemon/hook-errors.json`.
/// Only stores currently failing hooks; a newer successful run clears its entry.
pub struct HookErrorStore {
    path: PathBuf,
    lock: Mutex<()>,
}

impl HookErrorStore {
    pub fn new(path: PathBuf) -> Self {
        Self {
            path,
            lock: Mutex::new(()),
        }
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn read_all(&self) -> Result<BTreeMap<String, HookErrorEntry>> {
        let _guard = self.lock.lock().unwrap_or_else(|e| e.into_inner());
        Self::read_unlocked(&self.path)
    }

    fn read_unlocked(path: &Path) -> Result<BTreeMap<String, HookErrorEntry>> {
        if !path.exists() {
            return Ok(BTreeMap::new());
        }
        let text = fs::read_to_string(path).with_context(|| format!("read {}", path.display()))?;
        let trimmed = text.trim();
        if trimmed.is_empty() {
            return Ok(BTreeMap::new());
        }
        Ok(serde_json::from_str(trimmed).unwrap_or_default())
    }

    pub fn record_outcome(&self, entry: &HookLogEntry) -> Result<()> {
        if entry.hook_id.is_empty() {
            return Ok(());
        }
        let _guard = self.lock.lock().unwrap_or_else(|e| e.into_inner());
        let mut map = Self::read_unlocked(&self.path)?;

        if let Some(existing) = map.get(&entry.hook_id)
            && entry.timestamp_ms < existing.timestamp_ms
        {
            return Ok(());
        }

        let changed = if entry.status == "ok" {
            map.remove(&entry.hook_id).is_some()
        } else {
            let next = HookErrorEntry {
                hook: entry.hook_id.clone(),
                path: entry.path.clone(),
                exit_code: entry.exit_code,
                error: summarize_hook_error(entry),
                timestamp_ms: entry.timestamp_ms,
            };
            let prev = map.insert(entry.hook_id.clone(), next.clone());
            prev.as_ref() != Some(&next)
        };

        if !changed {
            return Ok(());
        }

        if map.is_empty() {
            if self.path.exists() {
                fs::remove_file(&self.path)
                    .with_context(|| format!("remove {}", self.path.display()))?;
            }
            return Ok(());
        }

        if let Some(parent) = self.path.parent() {
            fs::create_dir_all(parent)
                .with_context(|| format!("create directory {}", parent.display()))?;
        }
        let tmp_name = format!(
            ".{}.tmp.{}",
            self.path
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or(HOOK_ERRORS_FILENAME),
            std::process::id()
        );
        let tmp_path = self.path.with_file_name(tmp_name);
        let bytes = serde_json::to_vec_pretty(&map)?;
        let mut open_opts = OpenOptions::new();
        open_opts.create(true).write(true).truncate(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            open_opts.mode(0o600);
        }
        let mut file = open_opts
            .open(&tmp_path)
            .with_context(|| format!("open {}", tmp_path.display()))?;
        file.write_all(&bytes)?;
        file.sync_all()?;
        drop(file);
        fs::rename(&tmp_path, &self.path)
            .with_context(|| format!("rename {} to {}", tmp_path.display(), self.path.display()))?;
        Ok(())
    }
}

pub(crate) fn record_hook_error_outcome(store: &HookErrorStore, entry: &HookLogEntry) {
    if let Err(err) = store.record_outcome(entry) {
        eprintln!(
            "Failed to update hook errors {}: {err:#}",
            store.path().display()
        );
    }
}

pub(crate) fn truncate_utf8(input: &str, max_bytes: usize) -> String {
    if input.len() <= max_bytes {
        return input.to_owned();
    }
    let mut end = max_bytes;
    while end > 0 && !input.is_char_boundary(end) {
        end -= 1;
    }
    format!("{}...", &input[..end])
}

/// Appends a privacy-safe JSONL log record (never includes note bodies).
pub fn append_hook_log(log_path: &Path, entry: &HookLogEntry) -> Result<()> {
    if let Some(parent) = log_path.parent() {
        fs::create_dir_all(parent)
            .with_context(|| format!("create hook log directory {}", parent.display()))?;
    }
    let mut open_opts = OpenOptions::new();
    open_opts.create(true).append(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        open_opts.mode(0o600);
    }
    let mut file = open_opts
        .open(log_path)
        .with_context(|| format!("open hook log {}", log_path.display()))?;
    let line = serde_json::to_string(entry)?;
    writeln!(file, "{line}")?;
    Ok(())
}

/// Reads the most recent `limit` entries from `hooks.log.jsonl` (oldest to newest).
pub fn read_hook_log(log_path: &Path, limit: usize) -> Result<Vec<HookLogEntry>> {
    if !log_path.exists() || limit == 0 {
        return Ok(Vec::new());
    }
    let text = fs::read_to_string(log_path)
        .with_context(|| format!("read hook log {}", log_path.display()))?;
    let mut entries = Vec::new();
    for line in text.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        if let Ok(entry) = serde_json::from_str::<HookLogEntry>(trimmed) {
            entries.push(entry);
        }
    }
    if entries.len() > limit {
        entries.drain(0..entries.len() - limit);
    }
    Ok(entries)
}
