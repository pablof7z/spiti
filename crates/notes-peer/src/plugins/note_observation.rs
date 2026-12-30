//! Checkpoint-backed observation for open plugin reviews and their property index.

use std::collections::{HashMap, HashSet};
use std::sync::Arc;

use tokio::sync::watch;
use uuid::Uuid;

use crate::checkpoint::{
    BoundedRing, CheckpointStore, PluginChange, RingDelta, RoomChangeLog, RoomDelta,
};
use crate::ffi::LocalNotes;
use crate::logical_path::{LogicalPath, PathResolver};
use crate::subscription::{RevisionObserver, StreamCloseReason, StreamSubscription};
use crate::workspace::{note_room, parse_note_room_uuid};

use super::ffi::{
    FfiPluginError, FfiPluginNoteProperty, FfiPluginSyncDelta, FfiPluginSyncNote,
    NoteActionPrincipal, document_at_path,
};
use super::note_data::plugin_data_room;

pub(crate) struct NoteObservation {
    text: Arc<RoomChangeLog>,
    access: watch::Receiver<u64>,
    sidecar: Arc<BoundedRing<PluginChange>>,
}

impl NoteObservation {
    pub(crate) fn new(store: &CheckpointStore) -> Self {
        Self {
            text: store.review_change_log(),
            access: store.review_access_changes(),
            sidecar: store.plugin_change_log(),
        }
    }

    fn watermark(&self) -> FfiNoteObservationWatermark {
        FfiNoteObservationWatermark {
            text: self.text.current_seq(),
            access: *self.access.borrow(),
            sidecar: self.sidecar.current_seq(),
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiNoteObservationWatermark {
    pub text: u64,
    pub access: u64,
    pub sidecar: u64,
}

#[derive(uniffi::Record)]
pub struct FfiObservedNote {
    pub path: String,
    pub document: Option<String>,
    pub bootstrap: bool,
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct FfiAdmittedNoteRevision {
    pub document: String,
    pub path: String,
    pub text: Vec<u8>,
    pub sidecar: Option<Vec<u8>>,
}

#[derive(uniffi::Record)]
pub struct FfiObservedNoteUpdate {
    pub path: String,
    pub revision: Option<FfiAdmittedNoteRevision>,
}

#[derive(uniffi::Record)]
pub struct FfiNoteObservationDelta {
    pub watermark: FfiNoteObservationWatermark,
    pub updates: Vec<FfiObservedNoteUpdate>,
    pub dirty_documents: Vec<String>,
    pub changed_paths: Vec<String>,
    pub full_index: bool,
}

#[uniffi::export(async_runtime = "tokio")]
impl LocalNotes {
    pub async fn subscribe_note_observations(
        &self,
        observer: Arc<dyn RevisionObserver>,
    ) -> Arc<StreamSubscription> {
        let clock = &self.note_observation;
        let mut text = clock.text.subscribe();
        let mut access = clock.access.clone();
        let mut sidecar = clock.sidecar.subscribe();
        let handle = tokio::spawn(async move {
            let mut wake: u64 = 0;
            loop {
                observer.on_revision(wake);
                let changed = tokio::select! {
                    value = text.changed() => value,
                    value = access.changed() => value,
                    value = sidecar.changed() => value,
                };
                if changed.is_err() {
                    break;
                }
                wake = wake.wrapping_add(1);
            }
            observer.on_closed(StreamCloseReason::Ended);
        });
        StreamSubscription::from_abort_handle(handle.abort_handle())
    }
}

#[uniffi::export]
impl LocalNotes {
    /// Reads only the in-memory publication clocks. Safe at the UI delivery boundary.
    pub fn note_observation_watermark(&self) -> FfiNoteObservationWatermark {
        self.note_observation.watermark()
    }

    /// The caller owns its cursor. This read does not consume any change or index work.
    pub fn read_note_observations(
        &self,
        since: Option<FfiNoteObservationWatermark>,
        observed: Vec<FfiObservedNote>,
    ) -> Result<FfiNoteObservationDelta, FfiPluginError> {
        let store = self.store_lock().map_err(provider_failure)?;
        let clock = &self.note_observation;
        let watermark = clock.watermark();
        let (topology, changed, buckets, dirty_documents, full_index) = if let Some(since) = since {
            let (mut topology, mut changed, buckets) = match clock.text.since(since.text, None) {
                RoomDelta::Rooms { rooms, .. } => (
                    since.access != watermark.access,
                    rooms
                        .iter()
                        .filter_map(|room| parse_note_room_uuid(room))
                        .collect::<HashSet<_>>(),
                    rooms
                        .iter()
                        .filter_map(|room| room.strip_prefix("claim/").map(str::to_owned))
                        .collect::<HashSet<_>>(),
                ),
                RoomDelta::FullSync { .. } => (true, HashSet::new(), HashSet::new()),
            };
            let (dirty, full_index): (Vec<String>, bool) = match clock.sidecar.since(since.sidecar)
            {
                RingDelta::Entries { entries, .. } => {
                    let mut dirty = HashSet::new();
                    for entry in entries {
                        changed.insert(entry.note_id);
                        if entry.local_origin != Some(self.origin_id()) {
                            dirty.insert(entry.note_id.to_string());
                        }
                    }
                    (dirty.into_iter().collect(), false)
                }
                RingDelta::Overflow { .. } => {
                    topology = true;
                    (Vec::new(), true)
                }
            };
            (topology, changed, buckets, dirty, full_index)
        } else {
            (true, HashSet::new(), HashSet::new(), Vec::new(), true)
        };
        let candidates: Vec<_> = observed
            .into_iter()
            .filter_map(|observation| {
                let previous = observation
                    .document
                    .as_deref()
                    .and_then(|id| Uuid::parse_str(id).ok());
                let bucket_changed = !buckets.is_empty()
                    && LogicalPath::parse(&observation.path)
                        .and_then(|path| path.storage_path_for_create())
                        .is_ok_and(|path| buckets.contains(&path.comparison_key()));
                let document = if topology || observation.bootstrap || bucket_changed {
                    previous.or_else(|| document_at_path(&store, &observation.path))
                } else {
                    let id = previous?;
                    if !changed.contains(&id) {
                        return None;
                    }
                    Some(id)
                };
                Some((observation.path, document))
            })
            .collect();

        let mut updates = Vec::with_capacity(candidates.len());
        let mut revisions = HashMap::new();
        let mut changed_paths = Vec::new();
        if !candidates.is_empty() || !dirty_documents.is_empty() {
            let principal = NoteActionPrincipal::read(&store, self.peer_arc().endpoint_id()).ok();
            for (path, document) in candidates {
                let revision = if let (Some(principal), Some(document)) = (&principal, document) {
                    if let Some(revision) = revisions.get(&document) {
                        Option::<FfiAdmittedNoteRevision>::clone(revision)
                    } else {
                        let revision = admitted_revision(&store, principal, document)?;
                        revisions.insert(document, revision.clone());
                        revision
                    }
                } else {
                    None
                };
                updates.push(FfiObservedNoteUpdate { path, revision });
            }
            if let Some(principal) = principal {
                for id in dirty_documents
                    .iter()
                    .filter_map(|id| Uuid::parse_str(id).ok())
                {
                    if let Some(Some(revision)) = revisions.get(&id) {
                        changed_paths.push(revision.path.clone());
                    } else if !revisions.contains_key(&id)
                        && let Some(storage) = principal.admitted_path(&store, id)
                    {
                        changed_paths.push(
                            PathResolver::canonical_logical_path(&storage)
                                .as_str()
                                .to_owned(),
                        );
                    }
                }
            }
        }
        Ok(FfiNoteObservationDelta {
            watermark,
            updates,
            dirty_documents,
            changed_paths,
            full_index,
        })
    }

    /// Property readback is independent of open-note publication and can be retried.
    pub fn read_note_observation_properties(
        &self,
        documents: Vec<String>,
        full_refresh: bool,
    ) -> Result<FfiPluginSyncDelta, FfiPluginError> {
        let mut store = self.store_lock().map_err(provider_failure)?;
        let principal = NoteActionPrincipal::read(&store, self.peer_arc().endpoint_id()).ok();
        let mut changed_notes = Vec::new();
        let mut rooms = Vec::new();
        if let Some(principal) = &principal {
            for id in documents.iter().filter_map(|id| Uuid::parse_str(id).ok()) {
                let Some(storage) = principal.admitted_path(&store, id) else {
                    continue;
                };
                changed_notes.push(FfiPluginSyncNote {
                    logical_path: PathResolver::canonical_logical_path(&storage)
                        .as_str()
                        .to_owned(),
                    storage_path: storage.as_str().to_owned(),
                });
                rooms.push(note_room(id));
            }
        }
        let indexed = if full_refresh && principal.is_some() {
            store.read_all_indexed_plugin_properties(true)
        } else if !rooms.is_empty() {
            let rooms: Vec<_> = rooms.iter().map(String::as_str).collect();
            store.read_indexed_plugin_properties_for_rooms(&rooms, false)
        } else {
            Ok(Vec::new())
        }
        .map_err(provider_failure)?;
        let registry = self.plugin_registry();
        let updated_properties = indexed
            .into_iter()
            .filter_map(|property| {
                if full_refresh {
                    let principal = principal.as_ref()?;
                    let storage =
                        crate::workspace_path::WorkspacePath::parse(&property.storage_path).ok()?;
                    let path = PathResolver::canonical_logical_path(&storage);
                    let document = document_at_path(&store, path.as_str())?;
                    principal.admitted_path(&store, document)?;
                }
                let desc = registry.property_descriptor(&property.plugin_id, &property.key)?;
                Some(FfiPluginNoteProperty {
                    storage_path: property.storage_path,
                    plugin_id: property.plugin_id,
                    key: property.key,
                    label: desc.label.to_owned(),
                    value: property.value,
                    property_type: desc.kind.into(),
                })
            })
            .collect();
        Ok(FfiPluginSyncDelta {
            full_refresh,
            changed_notes,
            updated_properties,
        })
    }
}

fn admitted_revision(
    store: &CheckpointStore,
    principal: &NoteActionPrincipal,
    document: Uuid,
) -> Result<Option<FfiAdmittedNoteRevision>, FfiPluginError> {
    let Some(storage) = principal.admitted_path(store, document) else {
        return Ok(None);
    };
    let Some(text) = store
        .applied_version_header(&note_room(document))
        .map_err(provider_failure)?
    else {
        return Ok(None);
    };
    let sidecar = store
        .applied_version_header(&plugin_data_room(document))
        .map_err(provider_failure)?;
    Ok(Some(FfiAdmittedNoteRevision {
        document: document.to_string(),
        path: PathResolver::canonical_logical_path(&storage)
            .as_str()
            .to_owned(),
        text,
        sidecar,
    }))
}

fn provider_failure(detail: impl ToString) -> FfiPluginError {
    FfiPluginError::ProviderFailure {
        detail: detail.to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::workspace::{CATALOG_ROOM, Catalog, write_note_content};
    use crate::workspace_path::WorkspacePath;
    use std::sync::Mutex;

    fn fixture() -> (tempfile::TempDir, LocalNotes) {
        let directory = tempfile::tempdir().unwrap();
        let store = CheckpointStore::open(&directory.path().join("notes.sqlite")).unwrap();
        let notes = LocalNotes::from_store(Arc::new(Mutex::new(store))).unwrap();
        (directory, notes)
    }

    fn observe(path: &str, document: Uuid) -> FfiObservedNote {
        FfiObservedNote {
            path: path.into(),
            document: Some(document.to_string()),
            bootstrap: false,
        }
    }

    #[test]
    fn empty_competitor_checkpoint_revokes_only_the_admitted_claim() {
        let (_directory, notes) = fixture();
        let first = Uuid::from_u128(1);
        let second = Uuid::from_u128(2);
        let unrelated = Uuid::from_u128(3);
        {
            let mut store = notes.store_lock().unwrap();
            let checkpoint = store.load(CATALOG_ROOM).unwrap();
            for (id, path) in [
                (first, "Notes/Plan.md"),
                (second, "notes/PLAN.md"),
                (unrelated, "Else.md"),
            ] {
                Catalog::load(&checkpoint.document)
                    .unwrap()
                    .insert_draft(
                        &checkpoint.document,
                        id,
                        &WorkspacePath::parse(path).unwrap(),
                        None,
                    )
                    .unwrap();
            }
            let second_note = store.load(&note_room(second)).unwrap();
            write_note_content(&second_note.document, "Second note").unwrap();
            store
                .save_all(&[
                    (CATALOG_ROOM, &checkpoint),
                    (&note_room(second), &second_note),
                ])
                .unwrap();
        }

        let target = || vec![observe("/notes/PLAN", second)];
        let initial = notes.read_note_observations(None, target()).unwrap();
        let admitted = initial.updates[0].revision.as_ref().unwrap();
        assert_eq!(admitted.document, second.to_string());

        let save_empty = |id| {
            let mut store = notes.store_lock().unwrap();
            let room = note_room(id);
            let empty = store.load(&room).unwrap();
            store.save(&room, &empty).unwrap();
        };
        let delete = |id| {
            notes
                .store_lock()
                .unwrap()
                .save_and_delete_rooms(&[], &[&note_room(id)])
                .unwrap();
        };
        save_empty(unrelated);
        let control = notes
            .read_note_observations(Some(initial.watermark), target())
            .unwrap();
        assert!(control.updates.is_empty());
        delete(unrelated);
        let control = notes
            .read_note_observations(Some(control.watermark), target())
            .unwrap();
        assert!(control.updates.is_empty());

        save_empty(first);
        let denied = notes
            .read_note_observations(Some(control.watermark), target())
            .unwrap();
        assert!(denied.updates[0].revision.is_none());
        delete(first);
        let restored = notes
            .read_note_observations(Some(denied.watermark), target())
            .unwrap();
        assert_eq!(restored.updates[0].revision.as_ref(), Some(admitted));
    }

    #[test]
    fn unrelated_rename_preserves_the_observed_revision_among_twelve_thousand_claims() {
        let (_directory, notes) = fixture();
        notes
            .save_note("Review.md".into(), "Observed".into())
            .unwrap();
        let observed = {
            let mut store = notes.store_lock().unwrap();
            let document = document_at_path(&store, "/review").unwrap();
            let checkpoint = store.load(CATALOG_ROOM).unwrap();
            let catalog = Catalog::load(&checkpoint.document).unwrap();
            for index in 1..=12_000 {
                catalog
                    .insert(
                        &checkpoint.document,
                        Uuid::from_u128(index),
                        &WorkspacePath::parse(&format!("Other/{index}.md")).unwrap(),
                    )
                    .unwrap();
            }
            store.save(CATALOG_ROOM, &checkpoint).unwrap();
            document
        };
        let targets = || vec![observe("/Review", observed)];
        let before = notes.read_note_observations(None, targets()).unwrap();
        {
            let mut store = notes.store_lock().unwrap();
            let checkpoint = store.load(CATALOG_ROOM).unwrap();
            Catalog::load(&checkpoint.document)
                .unwrap()
                .move_path(
                    &checkpoint.document,
                    Uuid::from_u128(12_000),
                    &WorkspacePath::parse("Other/Renamed.md").unwrap(),
                    None,
                )
                .unwrap();
            store.save(CATALOG_ROOM, &checkpoint).unwrap();
        }
        let after = notes
            .read_note_observations(Some(before.watermark), targets())
            .unwrap();
        assert_eq!(after.updates.len(), 1);
        assert!(after.updates[0].revision.is_some());
        assert_eq!(after.updates[0].revision, before.updates[0].revision);
        assert!(after.changed_paths.is_empty());
        assert!(after.dirty_documents.is_empty());
    }

    #[test]
    fn scope_revocation_supersedes_queued_review_delivery() {
        let (_directory, notes) = fixture();
        notes
            .create_group("Review".into(), "Reviewer".into(), false)
            .unwrap();
        notes
            .save_note("allowed.md".into(), "Allowed".into())
            .unwrap();
        notes
            .save_note("restricted.md".into(), "Restricted".into())
            .unwrap();
        let targets = || {
            ["allowed", "restricted"]
                .into_iter()
                .map(|name| FfiObservedNote {
                    path: format!("/{name}"),
                    document: None,
                    bootstrap: true,
                })
                .collect()
        };
        let first = notes.read_note_observations(None, targets()).unwrap();
        assert!(first.updates.iter().all(|note| note.revision.is_some()));
        notes
            .delete_notes_with_assets(vec!["restricted.md".into()])
            .unwrap();
        assert_ne!(first.watermark, notes.note_observation_watermark());
        let next = notes
            .read_note_observations(Some(first.watermark), targets())
            .unwrap();
        assert_eq!(next.updates[0].revision, first.updates[0].revision);
        assert!(next.updates[1].revision.is_none());
        assert!(next.changed_paths.is_empty());
    }

    #[cfg(feature = "bundled-plugins")]
    #[test]
    fn lost_response_and_property_failure_keep_identity_publication_and_exact_receipt() {
        use serde_json::json;

        let (directory, notes) = fixture();
        let notes = notes.with_plugin_registry(super::super::PluginRegistry::new(vec![Arc::new(
            spiti_plugin_pad::PadPlugin,
        )]));
        notes
            .save_note("review.md".into(), "Review passage".into())
            .unwrap();
        notes
            .save_note("closed.md".into(), "Closed passage".into())
            .unwrap();
        let target = |path| {
            let store = notes.store_lock().unwrap();
            document_at_path(&store, path).unwrap()
        };
        let observed = || vec![observe("/review", target("/review"))];
        let invoke = |path, action, payload| {
            notes.invoke_plugin_note_action_internal(
                path,
                "pad",
                action,
                payload,
                "Reviewer".into(),
                "human".into(),
                None,
            )
        };
        let root = invoke(
            "/review",
            "create",
            json!({
                "body":"Comment", "utf16_start":0, "utf16_end":6,
            }),
        )
        .unwrap()
        .payload["thread_id"]
            .clone();
        let question = invoke(
            "/review",
            "create",
            json!({"body":"Which plan?", "question":{"options":[{"wording":"Tuesday"}]}}),
        )
        .unwrap()
        .payload["thread_id"]
            .clone();
        let initial = notes.read_note_observations(None, observed()).unwrap();
        let projection = invoke(
            "/review",
            "review-projection",
            json!({
                "_spiti_note_action": {"payload":{}}
            }),
        )
        .unwrap()
        .payload;
        let request = json!({"_spiti_note_action": {
            "binding": projection["binding"], "incarnation": projection["incarnation"],
            "attempt": Uuid::new_v4(), "payload": {"entries": [
                {"thread_id": root, "body":"One reply"},
                {"thread_id": question, "body":"Tuesday", "answer":{"wording":"Tuesday"}}
            ]}
        }});
        let faults = rusqlite::Connection::open(directory.path().join("notes.sqlite")).unwrap();
        faults
            .execute_batch(
                "CREATE TRIGGER reject_review_checkpoint BEFORE UPDATE ON room_checkpoint
                 WHEN NEW.room LIKE 'plugin/%' BEGIN SELECT RAISE(ABORT, 'fixture write failure'); END;",
            )
            .unwrap();
        assert!(matches!(
            invoke("/review", "commit-review", request.clone()),
            Err(FfiPluginError::InvalidAction { .. }),
        ));
        let listed = invoke("/review", "list", json!({})).unwrap().payload;
        assert!(
            listed["threads"]
                .as_array()
                .unwrap()
                .iter()
                .all(|thread| thread["messages"].as_array().unwrap().len() == 1)
        );
        assert_eq!(notes.note_observation_watermark(), initial.watermark);
        faults
            .execute_batch("DROP TRIGGER reject_review_checkpoint;")
            .unwrap();
        let committed = invoke("/review", "commit-review", request.clone()).unwrap();
        assert!(committed.did_mutate && committed.journaled);
        assert!(committed.updated_properties.is_empty());
        invoke(
            "/closed",
            "create",
            json!({"body":"Closed", "utf16_start":0, "utf16_end":6}),
        )
        .unwrap();

        faults
            .execute_batch("ALTER TABLE search_property RENAME TO withheld_index;")
            .unwrap();
        let delta = notes
            .read_note_observations(Some(initial.watermark), observed())
            .unwrap();
        assert_eq!(delta.dirty_documents.len(), 2);
        assert_eq!(delta.updates.len(), 1);
        assert!(
            notes
                .read_note_observation_properties(delta.dirty_documents.clone(), false)
                .is_err()
        );
        let reply = invoke("/review", "list", json!({})).unwrap().payload;
        assert!(
            reply["threads"]
                .as_array()
                .unwrap()
                .iter()
                .all(|thread| thread["messages"].as_array().unwrap().len() == 2)
        );
        let receipt = invoke("/review", "commit-review", request).unwrap();
        assert_eq!(receipt.payload, committed.payload);
        assert!(!receipt.did_mutate);
        assert_eq!(notes.note_observation_watermark(), delta.watermark);

        notes
            .plugin_changes()
            .set_seq_for_test(delta.watermark.sidecar.wrapping_add(10000));
        let overflow = notes
            .read_note_observations(Some(delta.watermark), observed())
            .unwrap();
        assert!(overflow.full_index);
        assert!(
            notes
                .read_note_observation_properties(delta.dirty_documents.clone(), true)
                .is_err()
        );
        faults
            .execute_batch("ALTER TABLE withheld_index RENAME TO search_property;")
            .unwrap();
        let properties = notes
            .read_note_observation_properties(delta.dirty_documents, false)
            .unwrap();
        assert_eq!(properties.changed_notes.len(), 2);
        assert!(
            notes
                .read_note_observation_properties(Vec::new(), true)
                .unwrap()
                .full_refresh
        );
    }

    #[cfg(feature = "bundled-plugins")]
    #[test]
    fn offline_answers_keep_both_histories_and_converge_after_sidecar_exchange() {
        use serde_json::json;

        let attach_pad = |notes: LocalNotes| {
            notes.with_plugin_registry(super::super::PluginRegistry::new(vec![Arc::new(
                spiti_plugin_pad::PadPlugin,
            )]))
        };
        let (_first_dir, first) = fixture();
        let (_second_dir, second) = fixture();
        let first = attach_pad(first);
        let second = attach_pad(second);
        first
            .save_note("review.md".into(), "Review passage".into())
            .unwrap();
        let document = document_at_path(&first.store_lock().unwrap(), "/review").unwrap();
        let invoke = |notes: &LocalNotes, action, payload| {
            notes
                .invoke_plugin_note_action_internal(
                    "/review",
                    "pad",
                    action,
                    payload,
                    "Reviewer".into(),
                    "human".into(),
                    None,
                )
                .unwrap()
                .payload
        };
        let question = invoke(
            &first,
            "create",
            json!({
                "body":"Which plan?", "question": {"options":[{"wording":"Tuesday"}]},
            }),
        )["thread_id"]
            .clone();
        let comment = invoke(&first, "create", json!({"body":"Review this"}))["thread_id"].clone();
        let sidecar = plugin_data_room(document);
        let export = |notes: &LocalNotes, room| {
            notes
                .store_lock()
                .unwrap()
                .load(room)
                .unwrap()
                .document
                .export(loro::ExportMode::Snapshot)
                .unwrap()
        };
        let import = |notes: &LocalNotes, room, bytes: &[u8]| {
            let mut store = notes.store_lock().unwrap();
            let checkpoint = store.load(room).unwrap();
            checkpoint.document.import(bytes).unwrap();
            store.save(room, &checkpoint).unwrap();
        };
        let text_room = note_room(document);
        for room in [CATALOG_ROOM, &text_room, &sidecar] {
            import(&second, room, &export(&first, room));
        }
        let submit = |notes: &LocalNotes, wording, reply| {
            let basis = invoke(
                notes,
                "review-projection",
                json!({"_spiti_note_action":{"payload":{}}}),
            );
            let mut entries = vec![json!({
                "thread_id":question, "body":wording, "answer":{"wording":wording},
            })];
            if reply {
                entries.push(json!({"thread_id":comment, "body":"One comment reply"}));
            }
            invoke(
                notes,
                "commit-review",
                json!({"_spiti_note_action":{
                    "binding":basis["binding"], "incarnation":basis["incarnation"],
                    "attempt":Uuid::new_v4(), "payload":{"entries":entries},
                }}),
            );
        };
        submit(&first, "Tuesday", true);
        submit(&second, "Wednesday", false);

        let threads = |notes| {
            invoke(notes, "list", json!({}))["threads"]
                .as_array()
                .unwrap()
                .clone()
        };
        let messages = |threads: &[serde_json::Value], id: &serde_json::Value| {
            threads.iter().find(|thread| &thread["id"] == id).unwrap()["messages"]
                .as_array()
                .unwrap()
                .clone()
        };
        assert_eq!(messages(&threads(&first), &question)[1]["body"], "Tuesday");
        assert_eq!(
            messages(&threads(&second), &question)[1]["body"],
            "Wednesday"
        );
        let from_first = export(&first, &sidecar);
        let from_second = export(&second, &sidecar);
        import(&first, &sidecar, &from_second);
        import(&second, &sidecar, &from_first);
        let first = threads(&first);
        let second = threads(&second);
        let answers = messages(&first, &question);
        assert_eq!(answers, messages(&second, &question));
        assert_eq!(answers.len(), 3);
        let discussion = messages(&first, &comment);
        assert_eq!(discussion, messages(&second, &comment));
        assert_eq!(discussion[1]["body"], "One comment reply");
    }

    #[test]
    fn material_text_import_targets_document_after_rename_and_ignores_coverage() {
        let (_directory, notes) = fixture();
        notes.save_note("old.md".into(), "Original".into()).unwrap();
        let original = {
            let store = notes.store_lock().unwrap();
            document_at_path(&store, "/old").unwrap()
        };
        {
            let mut store = notes.store_lock().unwrap();
            let checkpoint = store.load(CATALOG_ROOM).unwrap();
            Catalog::load(&checkpoint.document)
                .unwrap()
                .move_path(
                    &checkpoint.document,
                    original,
                    &WorkspacePath::parse("new.md").unwrap(),
                    None,
                )
                .unwrap();
            store.save(CATALOG_ROOM, &checkpoint).unwrap();
        }
        notes
            .save_note("old.md".into(), "Replacement".into())
            .unwrap();
        let replacement = {
            let store = notes.store_lock().unwrap();
            document_at_path(&store, "/old").unwrap()
        };
        let targets = || vec![observe("/new", original), observe("/old", replacement)];
        let initial = notes.read_note_observations(None, targets()).unwrap();
        let room = note_room(original);
        {
            let mut store = notes.store_lock().unwrap();
            let checkpoint = store.load(&room).unwrap();
            write_note_content(&checkpoint.document, "Original revised").unwrap();
            store
                .save_from_peer(&room, &checkpoint, notes.peer_arc().endpoint_id(), false)
                .unwrap();
        }
        let edited = notes
            .read_note_observations(Some(initial.watermark), targets())
            .unwrap();
        assert_eq!(edited.updates.len(), 1);
        assert_eq!(edited.updates[0].path, "/new");
        assert_ne!(edited.updates[0].revision, initial.updates[0].revision);
        {
            let mut store = notes.store_lock().unwrap();
            let mut checkpoint = store.load(&room).unwrap();
            checkpoint.confirmed_coverage = Some(checkpoint.document.oplog_vv());
            store.save(&room, &checkpoint).unwrap();
        }
        let coverage = notes
            .read_note_observations(Some(edited.watermark.clone()), targets())
            .unwrap();
        assert_eq!(coverage.watermark, edited.watermark);
        assert!(coverage.updates.is_empty());
    }
}
