//! Per-workspace authoritative cache of root plugin settings (`plugins.settings.*`).
//!
//! Shared via `LIVE_PEERS` across co-hosted `LocalNotes` handles and version-stamped
//! against `SETTINGS_ROOM` and `PEOPLE_ROOM` `applied_version` so remote syncs,
//! disk reconciles, CLI writes, and scope changes invalidate automatically without
//! repeated `LoroDoc` decodes on steady-state reads.

use std::collections::{BTreeMap, BTreeSet};
use std::sync::Mutex;

use spiti_extension_core::JsonObject;
use tokio::sync::watch;

#[derive(Default)]
struct LocalSettingsState {
    hydrated: bool,
    settings_room_version: Option<Vec<u8>>,
    people_room_version: Option<Vec<u8>>,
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

    pub fn snapshot_if_fresh(
        &self,
        settings_room_version: &Option<Vec<u8>>,
        people_room_version: &Option<Vec<u8>>,
    ) -> Option<(u64, BTreeMap<String, JsonObject>)> {
        let guard = self.inner.lock().ok()?;
        let is_fresh = guard.hydrated
            && guard.settings_room_version == *settings_room_version
            && guard.people_room_version == *people_room_version;
        is_fresh.then(|| (guard.revision, guard.by_plugin.clone()))
    }

    /// Replaces the cached root plugin settings map and returns `(revision, changed_plugin_ids)`.
    /// Bumps the monotonic revision only on initial hydration or when at least one plugin entry changed.
    pub fn replace_all(
        &self,
        next: BTreeMap<String, JsonObject>,
        settings_room_version: Option<Vec<u8>>,
        people_room_version: Option<Vec<u8>>,
    ) -> (u64, BTreeSet<String>) {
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
        guard.settings_room_version = settings_room_version;
        guard.people_room_version = people_room_version;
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
    fn version_stamped_cache_detects_remote_settings_and_people_changes() {
        let idx = LocalSettingsIndex::new();
        let v1 = Some(vec![1u8]);
        let v2 = Some(vec![2u8]);
        let p1 = Some(vec![10u8]);
        let p2 = Some(vec![20u8]);
        assert!(idx.snapshot_if_fresh(&v1, &p1).is_none());

        let mut initial = BTreeMap::new();
        initial.insert("mosaico".to_string(), obj(r#"{"actions":[]}"#));
        let (rev1, changed1) = idx.replace_all(initial.clone(), v1.clone(), p1.clone());
        assert_eq!(rev1, 1);
        assert!(changed1.contains("mosaico"));
        assert!(idx.snapshot_if_fresh(&v1, &p1).is_some());

        // Remote SETTINGS_ROOM or PEOPLE_ROOM version bump invalidates freshness immediately.
        assert!(idx.snapshot_if_fresh(&v2, &p1).is_none());
        assert!(idx.snapshot_if_fresh(&v1, &p2).is_none());

        // Identical map at new version must not bump revision.
        let (rev2, changed2) = idx.replace_all(initial, v2.clone(), p1.clone());
        assert_eq!(rev2, 1);
        assert!(changed2.is_empty());

        // Changing one plugin bumps revision and reports only that plugin.
        let mut updated = BTreeMap::new();
        updated.insert("mosaico".to_string(), obj(r#"{"actions":[{"id":"a"}]}"#));
        let (rev3, changed3) = idx.replace_all(updated, v2.clone(), p1.clone());
        assert_eq!(rev3, 2);
        assert_eq!(changed3.into_iter().collect::<Vec<_>>(), vec!["mosaico"]);
    }
}
