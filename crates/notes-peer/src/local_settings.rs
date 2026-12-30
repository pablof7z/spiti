//! Per-workspace authoritative cache of root plugin settings (`plugins.settings.*`).
//!
//! Shared via `LIVE_PEERS` across co-hosted `LocalNotes` handles so settings reads
//! avoid repeated `CheckpointStore` / `SETTINGS_ROOM` scans and notify compiled
//! plugins with monotonic revisions whenever root plugin settings change.

use std::collections::{BTreeMap, BTreeSet};
use std::sync::Mutex;

use spiti_plugin_api::JsonObject;
use tokio::sync::watch;

#[derive(Default)]
struct LocalSettingsState {
    hydrated: bool,
    revision: u64,
    by_plugin: BTreeMap<String, JsonObject>,
}

pub struct LocalSettingsIndex {
    inner: Mutex<LocalSettingsState>,
    rev_tx: watch::Sender<u64>,
}

impl Default for LocalSettingsIndex {
    fn default() -> Self {
        Self::new()
    }
}

impl LocalSettingsIndex {
    pub fn new() -> Self {
        let (rev_tx, _rx) = watch::channel(0u64);
        Self {
            inner: Mutex::new(LocalSettingsState::default()),
            rev_tx,
        }
    }

    pub fn snapshot_if_hydrated(&self) -> Option<(u64, BTreeMap<String, JsonObject>)> {
        let guard = self.inner.lock().ok()?;
        guard
            .hydrated
            .then(|| (guard.revision, guard.by_plugin.clone()))
    }

    pub fn snapshot_for_plugin(&self, plugin_id: &str) -> Option<(u64, Option<JsonObject>)> {
        let guard = self.inner.lock().ok()?;
        guard
            .hydrated
            .then(|| (guard.revision, guard.by_plugin.get(plugin_id).cloned()))
    }

    /// Replaces the cached root plugin settings map and returns `(revision, changed_plugin_ids)`.
    /// Bumps the monotonic revision only on initial hydration or when at least one plugin entry changed.
    pub fn replace_all(&self, next: BTreeMap<String, JsonObject>) -> (u64, BTreeSet<String>) {
        let Ok(mut guard) = self.inner.lock() else {
            return (*self.rev_tx.borrow(), BTreeSet::new());
        };
        let mut changed = BTreeSet::new();
        for (plugin_id, val) in &next {
            if !guard.hydrated || guard.by_plugin.get(plugin_id) != Some(val) {
                changed.insert(plugin_id.clone());
            }
        }
        for plugin_id in guard.by_plugin.keys() {
            if !next.contains_key(plugin_id) {
                changed.insert(plugin_id.clone());
            }
        }
        let first_hydration = !guard.hydrated;
        guard.hydrated = true;
        if first_hydration || !changed.is_empty() {
            guard.by_plugin = next;
            guard.revision = guard.revision.saturating_add(1).max(1);
            let rev = guard.revision;
            let _ = self.rev_tx.send(rev);
            (rev, changed)
        } else {
            (guard.revision, changed)
        }
    }

    /// Marks the cache stale so the next read re-hydrates from `CheckpointStore`.
    pub fn invalidate(&self) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.hydrated = false;
        }
    }

    pub fn subscribe(&self) -> watch::Receiver<u64> {
        self.rev_tx.subscribe()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn obj(json: &str) -> JsonObject {
        JsonObject::from_json_str(json).expect("valid json object")
    }

    #[test]
    fn monotonic_revisions_suppress_noops_and_track_changed_plugins() {
        let idx = LocalSettingsIndex::new();
        assert!(idx.snapshot_if_hydrated().is_none());

        let mut initial = BTreeMap::new();
        initial.insert("mosaico".to_string(), obj(r#"{"actions":[]}"#));
        let (rev1, changed1) = idx.replace_all(initial.clone());
        assert_eq!(rev1, 1);
        assert!(changed1.contains("mosaico"));

        // Identical map must not bump revision.
        let (rev2, changed2) = idx.replace_all(initial);
        assert_eq!(rev2, 1);
        assert!(changed2.is_empty());

        // Changing one plugin bumps revision and reports only that plugin.
        let mut updated = BTreeMap::new();
        updated.insert("mosaico".to_string(), obj(r#"{"actions":[{"id":"a"}]}"#));
        let (rev3, changed3) = idx.replace_all(updated);
        assert_eq!(rev3, 2);
        assert_eq!(changed3.into_iter().collect::<Vec<_>>(), vec!["mosaico"]);

        // Invalidating forces re-hydration on next check.
        idx.invalidate();
        assert!(idx.snapshot_if_hydrated().is_none());
    }
}
