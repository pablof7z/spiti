use std::collections::{BTreeMap, HashMap};

use anyhow::Result;
use loro::VersionVector;
use notes_peer::{
    checkpoint::CheckpointStore,
    workspace::{note_room, parse_note_room_uuid},
};
use uuid::Uuid;

/// Reads the canonical indexed plugin-owned properties for a single published
/// winning-claim note (`published_only: true`, excluding drafts and losing
/// duplicate claims).
pub(crate) fn read_indexed_plugin_props_for_note(
    store: &mut CheckpointStore,
    uuid: Uuid,
) -> Result<BTreeMap<String, String>> {
    let room = note_room(uuid);
    let rows = store.read_indexed_plugin_properties_for_rooms(&[room.as_str()], true)?;
    let mut current = BTreeMap::new();
    for prop in rows {
        current.entry(prop.key).or_insert(prop.value);
    }
    Ok(current)
}

/// Reads all indexed plugin-owned properties for published winning-claim notes
/// (`include_drafts: false`), grouped by note UUID.
pub(crate) fn read_all_indexed_plugin_props_by_uuid(
    store: &mut CheckpointStore,
) -> Result<HashMap<Uuid, BTreeMap<String, String>>> {
    let rows = store.read_all_indexed_plugin_properties(false)?;
    let mut by_uuid: HashMap<Uuid, BTreeMap<String, String>> = HashMap::new();
    for prop in rows {
        let Some(uuid) = parse_note_room_uuid(&prop.room) else {
            continue;
        };
        by_uuid
            .entry(uuid)
            .or_default()
            .entry(prop.key)
            .or_insert(prop.value);
    }
    Ok(by_uuid)
}

/// Compares the currently indexed published plugin-owned properties for `uuid`
/// against `known_map`.
///
/// Uses `read_indexed_plugin_properties_for_rooms(&[note_room], true)` so
/// drafts and losing duplicate claims are excluded. Returns `Ok(true)` and
/// updates `known_map` in place when the map changed; returns `Ok(false)` when
/// unchanged.
pub(crate) fn diff_indexed_plugin_props(
    store: &mut CheckpointStore,
    uuid: Uuid,
    known_map: &mut BTreeMap<String, String>,
) -> Result<bool> {
    let current = read_indexed_plugin_props_for_note(store, uuid)?;
    if current == *known_map {
        return Ok(false);
    }
    *known_map = current;
    Ok(true)
}

/// Resolves the current `VersionVector` of `room` without deserializing the
/// Loro snapshot blob when no pending updates exist.
///
/// Falls back to `store.load(room)?.document.oplog_vv()` only when
/// `has_pending == true`.
pub(crate) fn resolve_current_plugin_version(
    store: &CheckpointStore,
    room: &str,
) -> Result<Option<VersionVector>> {
    match store.applied_version_and_pending(room)? {
        None => Ok(None),
        Some((applied_bytes, false)) => Ok(Some(VersionVector::decode(&applied_bytes)?)),
        Some((_, true)) => Ok(Some(store.load(room)?.document.oplog_vv())),
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Mutex;

    use notes_peer::{
        plugins::note_data::{LoroPluginNoteStore, plugin_data_room},
        spiti_plugin_api::PluginNoteStore,
        workspace::{CATALOG_ROOM, Catalog},
        workspace_path::WorkspacePath,
    };

    use super::*;

    fn create_published_note(store: &mut CheckpointStore, path: &str, body: &str) -> Uuid {
        let id = Uuid::new_v4();
        let wp = WorkspacePath::parse(path).unwrap();
        let catalog_cp = store.load(CATALOG_ROOM).unwrap();
        let catalog = Catalog::load(&catalog_cp.document).unwrap();
        catalog.insert(&catalog_cp.document, id, &wp).unwrap();
        let room = note_room(id);
        let note_cp = store.load(&room).unwrap();
        note_cp
            .document
            .get_text("content")
            .update(body, Default::default())
            .unwrap();
        note_cp.document.commit();
        store
            .save_with_projections(&[(CATALOG_ROOM, &catalog_cp), (&room, &note_cp)], &[])
            .unwrap();
        id
    }

    #[test]
    fn resolve_current_plugin_version_handles_missing_clean_and_pending_rooms() {
        let tmp = tempfile::TempDir::new().unwrap();
        let db_path = tmp.path().join("state.db");
        let store = Mutex::new(CheckpointStore::open(&db_path).unwrap());

        let id = {
            let mut guard = store.lock().unwrap();
            create_published_note(&mut guard, "notes/ver.md", "# Ver\n")
        };
        let p_room = plugin_data_room(id);

        // Missing room -> None.
        {
            let guard = store.lock().unwrap();
            assert_eq!(
                resolve_current_plugin_version(&guard, &p_room).unwrap(),
                None
            );
        }

        // Clean persisted plugin room (has_pending == false).
        let plugin_store = LoroPluginNoteStore::new(&store, id, "/notes/ver".into());
        plugin_store
            .upsert_entry("pad", "thread-1", r#"{"open":true}"#)
            .unwrap();
        {
            let guard = store.lock().unwrap();
            let (_, has_pending) = guard.applied_version_and_pending(&p_room).unwrap().unwrap();
            assert!(!has_pending);
            let expected = guard.load(&p_room).unwrap().document.oplog_vv();
            let resolved = resolve_current_plugin_version(&guard, &p_room).unwrap();
            assert_eq!(resolved, Some(expected));
        }

        // Dirty plugin room with out-of-order pending updates (has_pending == true).
        {
            let mut guard = store.lock().unwrap();
            let remote = loro::LoroDoc::new();
            remote.set_peer_id(999_001).unwrap();
            remote.get_map("pad").insert("t1", "v1").unwrap();
            remote.commit();
            let after_first = remote.oplog_vv();
            remote.get_map("pad").insert("t2", "v2").unwrap();
            remote.commit();
            let out_of_order_update = remote
                .export(loro::ExportMode::updates(&after_first))
                .unwrap();

            let cp = guard.load(&p_room).unwrap();
            cp.document.import(&out_of_order_update).unwrap();
            guard.save(&p_room, &cp).unwrap();

            let (_, has_pending) = guard.applied_version_and_pending(&p_room).unwrap().unwrap();
            assert!(has_pending);
            let expected = guard.load(&p_room).unwrap().document.oplog_vv();
            let resolved = resolve_current_plugin_version(&guard, &p_room).unwrap();
            assert_eq!(resolved, Some(expected));
        }
    }

    #[test]
    fn diff_indexed_plugin_props_detects_property_changes_ignores_pad_and_excludes_drafts() {
        let tmp = tempfile::TempDir::new().unwrap();
        let db_path = tmp.path().join("state.db");
        let store = Mutex::new(CheckpointStore::open(&db_path).unwrap());

        let (published_id, draft_id) = {
            let mut guard = store.lock().unwrap();
            let pub_id = create_published_note(&mut guard, "notes/pub.md", "# Pub\n");
            let draft_id = Uuid::new_v4();
            let wp = WorkspacePath::parse("notes/draft.md").unwrap();
            let catalog_cp = guard.load(CATALOG_ROOM).unwrap();
            let catalog = Catalog::load(&catalog_cp.document).unwrap();
            catalog
                .insert_draft(&catalog_cp.document, draft_id, &wp, None)
                .unwrap();
            let d_room = note_room(draft_id);
            let note_cp = guard.load(&d_room).unwrap();
            note_cp
                .document
                .get_text("content")
                .update("# Draft\n", Default::default())
                .unwrap();
            note_cp.document.commit();
            guard
                .save_with_projections(&[(CATALOG_ROOM, &catalog_cp), (&d_room, &note_cp)], &[])
                .unwrap();
            (pub_id, draft_id)
        };

        let mut known_pub = BTreeMap::new();
        let mut known_draft = BTreeMap::new();

        // Non-property `pad` write on published note -> unchanged (false).
        let pub_plugin = LoroPluginNoteStore::new(&store, published_id, "/notes/pub".into());
        pub_plugin
            .upsert_entry("pad", "thread-1", r#"{"status":"open"}"#)
            .unwrap();
        {
            let mut guard = store.lock().unwrap();
            assert!(!diff_indexed_plugin_props(&mut guard, published_id, &mut known_pub).unwrap());
            assert!(known_pub.is_empty());
        }

        // Property-changing write (`mosaico = true`) on published note -> changed (true).
        pub_plugin
            .upsert_entry("mosaico", "enabled", "true")
            .unwrap();
        {
            let mut guard = store.lock().unwrap();
            assert!(diff_indexed_plugin_props(&mut guard, published_id, &mut known_pub).unwrap());
            assert_eq!(known_pub.get("mosaico").map(String::as_str), Some("true"));
            // Second diff with no new property change -> unchanged (false).
            assert!(!diff_indexed_plugin_props(&mut guard, published_id, &mut known_pub).unwrap());
        }

        // Property-changing write on draft -> excluded by published_only: true -> unchanged (false).
        let draft_plugin = LoroPluginNoteStore::new(&store, draft_id, "/notes/draft".into());
        draft_plugin
            .upsert_entry("mosaico", "enabled", "true")
            .unwrap();
        {
            let mut guard = store.lock().unwrap();
            assert!(!diff_indexed_plugin_props(&mut guard, draft_id, &mut known_draft).unwrap());
            assert!(known_draft.is_empty());
        }

        // Clearing property on published note -> changed (true) and known_pub becomes empty.
        pub_plugin.delete_entry("mosaico", "enabled").unwrap();
        {
            let mut guard = store.lock().unwrap();
            assert!(diff_indexed_plugin_props(&mut guard, published_id, &mut known_pub).unwrap());
            assert!(known_pub.is_empty());
        }

        // Losing duplicate claim at the same path -> excluded by published_only: true -> unchanged.
        let loser_id = {
            let mut guard = store.lock().unwrap();
            let winner_id = Uuid::from_u128(1);
            let loser_id = Uuid::from_u128(2);
            let wp = WorkspacePath::parse("notes/dup.md").unwrap();
            let catalog_cp = guard.load(CATALOG_ROOM).unwrap();
            let catalog = Catalog::load(&catalog_cp.document).unwrap();
            catalog
                .insert(&catalog_cp.document, winner_id, &wp)
                .unwrap();
            catalog.insert(&catalog_cp.document, loser_id, &wp).unwrap();
            let w_room = note_room(winner_id);
            let l_room = note_room(loser_id);
            let w_cp = guard.load(&w_room).unwrap();
            w_cp.document
                .get_text("content")
                .update("# Winner\n", Default::default())
                .unwrap();
            w_cp.document.commit();
            let l_cp = guard.load(&l_room).unwrap();
            l_cp.document
                .get_text("content")
                .update("# Loser\n", Default::default())
                .unwrap();
            l_cp.document.commit();
            guard
                .save_with_projections(
                    &[
                        (CATALOG_ROOM, &catalog_cp),
                        (&w_room, &w_cp),
                        (&l_room, &l_cp),
                    ],
                    &[],
                )
                .unwrap();
            loser_id
        };
        let loser_plugin = LoroPluginNoteStore::new(&store, loser_id, "/notes/dup".into());
        loser_plugin
            .upsert_entry("mosaico", "enabled", "true")
            .unwrap();
        let mut known_loser = BTreeMap::new();
        {
            let mut guard = store.lock().unwrap();
            assert!(!diff_indexed_plugin_props(&mut guard, loser_id, &mut known_loser).unwrap());
            assert!(known_loser.is_empty());
        }
    }
}
