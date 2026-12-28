use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::rc::Rc;

use anyhow::Result;
use notes_peer::{
    checkpoint::CheckpointStore,
    logical_path::{LogicalPath, PathResolver},
    workspace::{ASSETS_ROOM, AssetsCatalog, CATALOG_ROOM, Catalog},
    workspace_path::{AssetPath, WorkspacePath},
};
use serde_json::Value;

use crate::{
    outline::{DocumentOutline, ParsedItem},
    write_tx::{LocatedReplacement, NoteEdit, StagedWrite},
};

use super::TreeEditResult;

#[derive(Clone, Debug)]
pub(super) struct StagedNote {
    pub original_path: Option<WorkspacePath>,
    pub path: WorkspacePath,
    pub original: Option<String>,
    pub current: Option<String>,
    pub dirty: bool,
    pub edits: Vec<NoteEdit>,
}

/// Consolidates all mutable planning accumulators for a single tree-edit pass.
#[derive(Default)]
pub(super) struct PlanState {
    pub blocked: Vec<TreeEditResult>,
    pub touched_for_baseline_check: Vec<(WorkspacePath, &'static str, bool)>,
    pub pending_add_to: Vec<(WorkspacePath, Vec<String>)>,
    pub all_moved_pairs: Vec<(WorkspacePath, WorkspacePath)>,
    pub pending_plugin_props: Vec<(WorkspacePath, String, String, Value)>,
    pub forced_checked_targets: Vec<(WorkspacePath, bool)>,
    pub allowed_broken_link_notes: HashSet<String>,
    pub resolved_photo_path: Option<AssetPath>,
}

pub(super) struct WorkspaceOverlay {
    notes: HashMap<String, StagedNote>,
    resolver_cache: RefCell<Option<Rc<PathResolver>>>,
    moved_destinations: HashSet<String>,
    moved_from_original: HashMap<String, (WorkspacePath, String)>,
    live_assets: Vec<(AssetPath, String)>,
    moved_assets: Vec<(AssetPath, AssetPath)>,
}

impl WorkspaceOverlay {
    pub(super) fn load(store: &CheckpointStore) -> Result<Self> {
        let mut notes = HashMap::new();
        if store.contains(CATALOG_ROOM)? {
            let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
            for entry in catalog.entries() {
                let room = format!("note/{}", entry.document);
                if !store.contains(&room)? {
                    continue;
                }
                let text = store.load(&room)?.document.get_text("content").to_string();
                let key = entry.path.comparison_key();
                notes.insert(
                    key,
                    StagedNote {
                        original_path: Some(entry.path.clone()),
                        path: entry.path.clone(),
                        original: Some(text.clone()),
                        current: Some(text),
                        dirty: false,
                        edits: Vec::new(),
                    },
                );
            }
        }
        let mut live_assets = Vec::new();
        if store.contains(ASSETS_ROOM)? {
            let assets_catalog = AssetsCatalog::load(&store.load(ASSETS_ROOM)?.document)?;
            for entry in assets_catalog.entries() {
                live_assets.push((
                    entry.path.clone(),
                    blake3::Hash::from_bytes(entry.blake3_hash)
                        .to_hex()
                        .to_string(),
                ));
            }
        }
        Ok(Self {
            notes,
            resolver_cache: RefCell::new(None),
            moved_destinations: HashSet::new(),
            moved_from_original: HashMap::new(),
            live_assets,
            moved_assets: Vec::new(),
        })
    }

    fn invalidate_resolver(&self) {
        self.resolver_cache.borrow_mut().take();
    }

    pub(super) fn path_resolver(&self) -> Rc<PathResolver> {
        if self.resolver_cache.borrow().is_none() {
            let active: Vec<WorkspacePath> = self
                .notes
                .values()
                .filter(|n| n.current.is_some())
                .map(|n| n.path.clone())
                .collect();
            *self.resolver_cache.borrow_mut() = Some(Rc::new(PathResolver::new(&active)));
        }
        Rc::clone(
            self.resolver_cache
                .borrow()
                .as_ref()
                .expect("resolver populated"),
        )
    }

    pub(super) fn post_edit_live_assets(&self) -> HashMap<String, AssetPath> {
        let moved: HashMap<String, AssetPath> = self
            .moved_assets
            .iter()
            .map(|(old, new)| (old.comparison_key(), new.clone()))
            .collect();
        self.live_assets
            .iter()
            .map(|(p, _)| {
                let current = moved.get(&p.comparison_key()).unwrap_or(p);
                (current.comparison_key(), current.clone())
            })
            .collect()
    }

    pub(super) fn display_path(&self, path: &WorkspacePath) -> String {
        self.path_resolver()
            .logical_for_storage(path)
            .as_str()
            .to_owned()
    }

    pub(super) fn join_path(&self, note_path: &WorkspacePath, suffix: &str) -> String {
        let base = self.display_path(note_path);
        if base == "/" {
            format!("/{suffix}")
        } else {
            format!("{base}/{suffix}")
        }
    }

    pub(super) fn existing_keys(&self) -> HashSet<String> {
        self.notes
            .iter()
            .filter(|(_, n)| n.current.is_some())
            .map(|(k, _)| k.clone())
            .collect()
    }

    pub(super) fn get_text(&self, path: &WorkspacePath) -> Option<&str> {
        self.notes
            .get(&path.comparison_key())
            .and_then(|n| n.current.as_deref())
    }

    pub(super) fn original_text(&self, key: &str) -> Option<&str> {
        self.notes.get(key).and_then(|n| n.original.as_deref())
    }

    pub(super) fn set_text(&mut self, path: WorkspacePath, text: String) {
        let key = path.comparison_key();
        match self.notes.get_mut(&key) {
            Some(entry) => {
                let presence_or_path_changed = entry.current.is_none() || entry.path != path;
                entry.path = path;
                if !entry.edits.is_empty()
                    && let Some(previous) = &entry.current
                    && previous != &text
                {
                    entry
                        .edits
                        .push(NoteEdit::from_markdown_change(previous, &text));
                }
                entry.current = Some(text);
                entry.dirty = true;
                if presence_or_path_changed {
                    self.invalidate_resolver();
                }
            }
            None => {
                self.notes.insert(
                    key,
                    StagedNote {
                        original_path: None,
                        path,
                        original: None,
                        current: Some(text),
                        dirty: true,
                        edits: Vec::new(),
                    },
                );
                self.invalidate_resolver();
            }
        }
    }

    pub(super) fn replace_text(
        &mut self,
        path: &WorkspacePath,
        text: String,
        replacements: Vec<LocatedReplacement>,
    ) {
        let entry = self
            .notes
            .get_mut(&path.comparison_key())
            .expect("validated existing note");
        if entry.edits.is_empty()
            && entry.current != entry.original
            && let Some(previous) = &entry.current
        {
            entry.edits.push(NoteEdit::Markdown(previous.clone()));
        }
        entry.edits.push(NoteEdit::Replacements(replacements));
        entry.current = Some(text);
        entry.dirty = true;
    }

    pub(super) fn mark_deleted(&mut self, path: &WorkspacePath) {
        if let Some(entry) = self.notes.get_mut(&path.comparison_key()) {
            entry.current = None;
            entry.edits.clear();
            entry.dirty = true;
            self.invalidate_resolver();
        }
    }

    /// Case-only rename within the same comparison_key slot: preserves `original_path`
    /// and invalidates the cached `PathResolver`.
    pub(super) fn rename_in_place(
        &mut self,
        old_path: &WorkspacePath,
        new_path: WorkspacePath,
        text: String,
    ) {
        if let Some(entry) = self.notes.get_mut(&old_path.comparison_key()) {
            entry.path = new_path;
            entry.current = Some(text);
            entry.edits.clear();
            entry.dirty = true;
            self.invalidate_resolver();
        }
    }

    pub(super) fn snapshot_current_texts(&self) -> HashMap<String, Option<String>> {
        self.notes
            .iter()
            .map(|(k, n)| (k.clone(), n.current.clone()))
            .collect()
    }

    pub(super) fn record_changed_keys_since(
        &self,
        before: &HashMap<String, Option<String>>,
        target: &mut HashSet<String>,
    ) {
        for (key, note) in &self.notes {
            if before.get(key) != Some(&note.current) {
                target.insert(key.clone());
            }
        }
    }

    pub(super) fn is_moved_destination(&self, key: &str) -> bool {
        self.moved_destinations.contains(key)
    }

    pub(super) fn mark_moved_destination(&mut self, key: String) {
        self.moved_destinations.insert(key);
    }

    pub(super) fn moved_from_original(&self, key: &str) -> Option<&(WorkspacePath, String)> {
        self.moved_from_original.get(key)
    }

    pub(super) fn record_moved_from_original(
        &mut self,
        new_key: String,
        origin: (WorkspacePath, String),
    ) {
        self.moved_from_original.insert(new_key, origin);
    }

    pub(super) fn live_assets(&self) -> &[(AssetPath, String)] {
        &self.live_assets
    }

    pub(super) fn add_live_asset_if_missing(&mut self, path: AssetPath, hash_hex: String) {
        if !self
            .live_assets
            .iter()
            .any(|(p, _)| p.comparison_key() == path.comparison_key())
        {
            self.live_assets.push((path, hash_hex));
        }
    }

    pub(super) fn record_moved_asset(&mut self, old_asset: AssetPath, new_asset: AssetPath) {
        self.moved_assets.push((old_asset, new_asset));
    }

    pub(super) fn active_children_under_prefix(
        &self,
        exclude_key: &str,
        dir_prefix_lower: &str,
    ) -> Vec<WorkspacePath> {
        let mut children: Vec<WorkspacePath> = self
            .notes
            .values()
            .filter(|n| {
                n.current.is_some()
                    && n.path.comparison_key() != exclude_key
                    && !dir_prefix_lower.is_empty()
                    && n.path
                        .as_str()
                        .to_ascii_lowercase()
                        .starts_with(dir_prefix_lower)
            })
            .map(|n| n.path.clone())
            .collect();
        children.sort_by(|a, b| a.as_str().cmp(b.as_str()));
        children
    }

    pub(super) fn other_active_notes(
        &self,
        exclude_keys: &HashSet<String>,
    ) -> Vec<(WorkspacePath, String)> {
        self.notes
            .values()
            .filter(|n| n.current.is_some() && !exclude_keys.contains(&n.path.comparison_key()))
            .map(|n| (n.path.clone(), n.current.clone().unwrap_or_default()))
            .collect()
    }

    pub(super) fn dirty_changed_notes_for_link_check(
        &self,
        allowed_notes: &HashSet<String>,
    ) -> Vec<&StagedNote> {
        let mut dirty_notes: Vec<&StagedNote> = self
            .notes
            .values()
            .filter(|n| {
                n.dirty
                    && n.current.is_some()
                    && n.original != n.current
                    && !allowed_notes.contains(&n.path.comparison_key())
            })
            .collect();
        dirty_notes.sort_by(|a, b| a.path.as_str().cmp(b.path.as_str()));
        dirty_notes
    }

    pub(super) fn into_sorted_dirty_notes(self) -> (Vec<StagedNote>, Vec<(AssetPath, AssetPath)>) {
        let mut dirty_notes: Vec<StagedNote> = self
            .notes
            .into_values()
            .filter(|n| {
                n.dirty
                    && (n.original != n.current
                        || n.original_path.as_ref().is_some_and(|orig| orig != &n.path))
            })
            .collect();
        dirty_notes.sort_by(|a, b| a.path.as_str().cmp(b.path.as_str()));
        (dirty_notes, self.moved_assets)
    }

    pub(super) fn resolve_linked_child(&self, candidate: &WorkspacePath) -> WorkspacePath {
        if self.get_text(candidate).is_some() {
            return candidate.clone();
        }
        let resolver = self.path_resolver();
        if let Ok(lp) = LogicalPath::parse(&candidate.companion_dir())
            && let Some(existing) = resolver.resolve_existing(&lp)
        {
            return existing;
        }
        candidate.clone()
    }

    pub(super) fn has_any_note_under_prefix(&self, prefix_segments: &[String]) -> bool {
        let prefix = format!("{}/", prefix_segments.join("/").to_ascii_lowercase());
        self.notes.values().any(|n| {
            n.current.is_some() && n.path.as_str().to_ascii_lowercase().starts_with(&prefix)
        })
    }

    pub(super) fn count_incoming_links(
        &self,
        target: &WorkspacePath,
        exclude_parent: &WorkspacePath,
    ) -> usize {
        let target_key = target.comparison_key();
        let exclude_key = exclude_parent.comparison_key();
        let mut count = 0usize;
        for (key, note) in &self.notes {
            if key == &exclude_key {
                continue;
            }
            let Some(text) = note.current.as_deref() else {
                continue;
            };
            if let Ok(outline) = DocumentOutline::parse(&note.path, text) {
                for sec in &outline.sections {
                    if items_link_to(&sec.items, &target_key) {
                        count += 1;
                    }
                }
            }
        }
        count
    }
}

pub(super) fn items_link_to(items: &[ParsedItem], target_key: &str) -> bool {
    for item in items {
        if item
            .resolved_path
            .as_ref()
            .is_some_and(|p| p.comparison_key() == target_key)
        {
            return true;
        }
        if items_link_to(&item.children, target_key) {
            return true;
        }
    }
    false
}

pub(super) fn build_staged_writes<'a>(dirty_notes: &'a [StagedNote]) -> Vec<StagedWrite<'a>> {
    let mut staged = Vec::with_capacity(dirty_notes.len());
    for n in dirty_notes {
        if let Some(orig_path) = n.original_path.as_ref()
            && orig_path != &n.path
        {
            // Case-only rename in a single comparison_key slot: emit explicit delete of old
            // casing followed by create of new casing.
            staged.push(StagedWrite {
                path: orig_path,
                original: n.original.as_deref(),
                current: None,
                edits: &[],
            });
            if let Some(curr) = n.current.as_deref() {
                staged.push(StagedWrite {
                    path: &n.path,
                    original: None,
                    current: Some(curr),
                    edits: &[],
                });
            }
        } else {
            staged.push(StagedWrite {
                path: &n.path,
                original: n.original.as_deref(),
                current: n.current.as_deref(),
                edits: &n.edits,
            });
        }
    }
    staged
}
