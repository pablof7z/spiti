use std::time::Duration;

use notes_peer::{
    LocalNotes,
    checkpoint::CheckpointStore,
    folder::FolderProjection,
    markdown::MarkdownRoot,
    workspace::{SETTINGS_ROOM, SettingsCatalog, apply_settings_json, read_settings_json},
    workspace_path::SettingsPath,
};
use serde_json::{Value, json};
use tempfile::tempdir;
use uuid::Uuid;

#[test]
fn settings_path_validation_and_scope_roundtrip() {
    let root = SettingsPath::from_scope_path("/").unwrap();
    assert_eq!(root.as_str(), ".settings.json");
    assert_eq!(root.scope_path(), "/");

    let nested = SettingsPath::from_scope_path("/Trips/Athens").unwrap();
    assert_eq!(nested.as_str(), "Trips/Athens/.settings.json");
    assert_eq!(nested.scope_path(), "/Trips/Athens");

    assert!(SettingsPath::parse("notes.md").is_err());
    assert!(SettingsPath::parse(".hidden/.settings.json").is_err());
    assert!(SettingsPath::parse("../.settings.json").is_err());
}

#[test]
fn nested_loro_map_merges_concurrent_disjoint_keys() {
    let base = loro::LoroDoc::new();
    let initial: serde_json::Map<String, Value> =
        serde_json::from_value(json!({ "appearance": { "font": "default" } })).unwrap();
    apply_settings_json(&base, &initial).unwrap();
    let snap = base.export(loro::ExportMode::Snapshot).unwrap();

    let peer_a = loro::LoroDoc::new();
    peer_a.set_peer_id(1).unwrap();
    peer_a.import(&snap).unwrap();
    let mut map_a = read_settings_json(&peer_a).unwrap();
    map_a.insert("appearance".into(), json!({ "font": "mono" }));
    apply_settings_json(&peer_a, &map_a).unwrap();

    let peer_b = loro::LoroDoc::new();
    peer_b.set_peer_id(2).unwrap();
    peer_b.import(&snap).unwrap();
    let mut map_b = read_settings_json(&peer_b).unwrap();
    map_b.insert("members".into(), json!(["pablo"]));
    apply_settings_json(&peer_b, &map_b).unwrap();

    peer_a
        .import(&peer_b.export(loro::ExportMode::all_updates()).unwrap())
        .unwrap();
    peer_b
        .import(&peer_a.export(loro::ExportMode::all_updates()).unwrap())
        .unwrap();

    let merged_a = read_settings_json(&peer_a).unwrap();
    let merged_b = read_settings_json(&peer_b).unwrap();
    assert_eq!(merged_a, merged_b);
    assert_eq!(merged_a["appearance"]["font"], json!("mono"));
    assert_eq!(merged_a["members"], json!(["pablo"]));
}

#[test]
fn duplicate_uuid_dedup_merges_disjoint_keys_before_tombstone() {
    let dir = tempdir().unwrap();
    let mut store = CheckpointStore::open(&dir.path().join("workspace.sqlite")).unwrap();
    let folder = MarkdownRoot::open(dir.path()).unwrap();

    let path = SettingsPath::from_scope_path("/engineering").unwrap();
    let id_a = Uuid::from_u128(1);
    let id_b = Uuid::from_u128(2);

    let cat_doc = store.load(SETTINGS_ROOM).unwrap();
    let cat = SettingsCatalog::load(&cat_doc.document).unwrap();
    cat.insert(&cat_doc.document, id_a, &path).unwrap();
    cat.insert(&cat_doc.document, id_b, &path).unwrap();

    let room_a = format!("settings/{id_a}");
    let room_b = format!("settings/{id_b}");
    let doc_a = store.load(&room_a).unwrap();
    let doc_b = store.load(&room_b).unwrap();
    apply_settings_json(
        &doc_a.document,
        json!({
            "appearance": { "font": "mono" },
            "pinned_by_person": { "alice": ["notes/alice.md"] },
        })
        .as_object()
        .unwrap(),
    )
    .unwrap();
    apply_settings_json(
        &doc_b.document,
        json!({
            "members": ["pablo"],
            "auto_hide_properties": [],
            "pinned_by_person": { "bob": ["notes/bob.md"] },
        })
        .as_object()
        .unwrap(),
    )
    .unwrap();
    store
        .save_all(&[
            (SETTINGS_ROOM, &cat_doc),
            (room_a.as_str(), &doc_a),
            (room_b.as_str(), &doc_b),
        ])
        .unwrap();

    let expected_pins = json!({"alice": ["notes/alice.md"], "bob": ["notes/bob.md"]});
    let peer = LocalNotes::open(
        dir.path()
            .join("workspace.sqlite")
            .to_string_lossy()
            .into_owned(),
    )
    .unwrap();
    let before: Value =
        serde_json::from_str(&peer.path_settings().unwrap()["/engineering"]).unwrap();
    assert_eq!(before["pinned_by_person"], expected_pins);

    let mut projection = FolderProjection::new(&mut store, &folder);
    projection.reconcile_settings().unwrap();

    let cat_after = SettingsCatalog::load(&store.load(SETTINGS_ROOM).unwrap().document).unwrap();
    let active: Vec<_> = cat_after.entries().collect();
    assert_eq!(active.len(), 1);
    assert_eq!(active[0].document, id_a);

    let merged = read_settings_json(&store.load(&room_a).unwrap().document).unwrap();
    assert_eq!(merged["appearance"]["font"], json!("mono"));
    assert_eq!(merged["members"], json!(["pablo"]));
    assert_eq!(merged["auto_hide_properties"], json!([]));
    assert_eq!(merged["pinned_by_person"], expected_pins);
    assert!(dir.path().join("engineering/.settings.json").exists());
}

#[test]
fn ffi_path_settings_project_prune_and_stay_invisible_to_notes_and_assets() {
    let storage = tempdir().unwrap();
    let folder = tempdir().unwrap();
    std::fs::create_dir_all(folder.path().join("Trips")).unwrap();
    std::fs::write(folder.path().join("Trips/packing.md"), "# Packing\n").unwrap();

    let local = LocalNotes::open_with_folder(
        storage
            .path()
            .join("workspace.sqlite")
            .to_str()
            .unwrap()
            .to_owned(),
        folder.path().to_str().unwrap().to_owned(),
    )
    .unwrap();

    // Set root and mixed-case Trips settings.
    local
        .set_path_settings("/".into(), Some(r#"{"appearance":{"font":"mono"}}"#.into()))
        .unwrap();
    local
        .set_path_settings(
            "/Trips".into(),
            Some(r#"{"children":{"athens":{"appearance":{"font":"serif"}}}}"#.into()),
        )
        .unwrap();

    assert!(folder.path().join(".settings.json").exists());
    assert!(folder.path().join("Trips/.settings.json").exists());

    // `.settings.json` MUST NOT appear in notes() or assets().
    let note_paths: Vec<String> = local.notes().unwrap().into_iter().map(|n| n.path).collect();
    assert!(!note_paths.iter().any(|p| p.contains(".settings.json")));
    let asset_paths: Vec<String> = local
        .list_assets()
        .unwrap()
        .into_iter()
        .map(|a| a.path)
        .collect();
    assert!(!asset_paths.iter().any(|p| p.contains(".settings.json")));

    // Reconciling folder on APFS preserves Trips casing without churning.
    local.reconcile_folder().unwrap();
    let loaded = local.path_settings().unwrap();
    assert!(loaded.contains_key("/"));
    assert!(loaded.contains_key("/Trips"));

    // Pruning via None deletes `.settings.json` on disk and removes from path_settings().
    local.set_path_settings("/Trips".into(), None).unwrap();
    assert!(!folder.path().join("Trips/.settings.json").exists());
    let after_prune = local.path_settings().unwrap();
    assert!(!after_prune.contains_key("/Trips"));
    assert!(after_prune.contains_key("/"));
}

#[test]
fn checked_path_settings_preserve_a_field_received_after_the_draft_read() {
    let storage = tempdir().unwrap();
    let path = storage.path().join("workspace.sqlite");
    let local = LocalNotes::open(path.to_str().unwrap().to_owned()).unwrap();
    let scope = "/Trips".to_owned();
    let original = r#"{"sort":"title"}"#;
    local
        .set_path_settings(scope.clone(), Some(original.to_owned()))
        .unwrap();
    let snapshot = local.path_settings().unwrap().remove(&scope);
    let received = r#"{"sort":"title","appearance":{"font":"mono"}}"#;
    local
        .set_path_settings(scope.clone(), Some(received.to_owned()))
        .unwrap();
    assert!(
        !local
            .set_path_settings_if_unchanged(
                scope.clone(),
                snapshot,
                Some(r#"{"sort":["-updatedAt","title"]}"#.to_owned()),
            )
            .unwrap()
    );
    let current = local.path_settings().unwrap().remove(&scope);
    assert_eq!(
        parse_json(current.as_deref().unwrap()),
        parse_json(received)
    );
    let updated = r#"{"sort":["-updatedAt","title"],"appearance":{"font":"mono"}}"#;
    assert!(
        local
            .set_path_settings_if_unchanged(scope.clone(), current, Some(updated.to_owned()))
            .unwrap()
    );
    assert_eq!(
        parse_json(&local.path_settings().unwrap()[&scope]),
        parse_json(updated)
    );
}

fn parse_json(raw: &str) -> serde_json::Value {
    serde_json::from_str(raw).unwrap()
}

#[test]
fn pin_uses_live_settings_and_preserves_other_members_after_a_stale_read() {
    let dir = tempdir().unwrap();
    let peer = LocalNotes::open(
        dir.path()
            .join("workspace.sqlite")
            .to_string_lossy()
            .into_owned(),
    )
    .unwrap();
    peer.create_group("Home".into(), "Alex".into(), true)
        .unwrap();
    let person = peer
        .current_person_id()
        .unwrap()
        .unwrap()
        .to_ascii_uppercase();
    let other = Uuid::new_v4().to_string().to_ascii_uppercase();
    let original = json!({
        "appearance": {"font": "mono"},
        "pinned_by_person": {(&person): ["views/todos.md"]},
    });
    peer.set_path_settings("/".into(), Some(original.to_string()))
        .unwrap();
    let _cached = peer.path_settings().unwrap();

    // The open app still has the old snapshot while newly synced settings arrive.
    let received = json!({
        "appearance": {"font": "serif", "font_size": "xl"},
        "unknown": {"preserve": [1, 2]},
        "pinned_by_person": {
            (&person): ["views/todos.md", "shopping.md"],
            (&other): ["trips/home.md"],
        },
    });
    peer.set_path_settings("/".into(), Some(received.to_string()))
        .unwrap();
    peer.set_layout_note_pinned("default".into(), "Project.md".into(), true)
        .unwrap();
    peer.set_layout_note_pinned("default".into(), "project.md".into(), true)
        .unwrap();

    let settings: Value = serde_json::from_str(&peer.path_settings().unwrap()["/"]).unwrap();
    assert_eq!(settings["appearance"], received["appearance"]);
    assert_eq!(settings["unknown"], received["unknown"]);
    assert_eq!(
        settings["pinned_by_person"][&other],
        json!(["trips/home.md"])
    );
    assert!(settings["pinned_by_person"].get(&person).is_none());
    let layouts = peer.person_layouts().unwrap();
    assert_eq!(layouts.len(), 1);
    assert_eq!(layouts[0].id, "default");
    assert_eq!(
        layouts[0].pinned_paths,
        vec!["views/todos.md", "shopping.md", "Project.md"]
    );

    peer.set_layout_note_pinned("default".into(), "PROJECT.md".into(), false)
        .unwrap();
    let layouts = peer.person_layouts().unwrap();
    assert_eq!(
        layouts[0].pinned_paths,
        vec!["views/todos.md", "shopping.md"]
    );
}

#[test]
fn folder_pins_use_local_identity_and_keep_an_explicit_empty_list() {
    let storage = tempdir().unwrap();
    let folder = tempdir().unwrap();
    let peer = LocalNotes::open_with_folder(
        storage
            .path()
            .join("workspace.sqlite")
            .to_string_lossy()
            .into_owned(),
        folder.path().to_string_lossy().into_owned(),
    )
    .unwrap();

    peer.set_layout_note_pinned("default".into(), "views/todos.md".into(), true)
        .unwrap();
    peer.set_layout_note_pinned("default".into(), "home.md".into(), true)
        .unwrap();
    let settings_path = folder.path().join(".settings.json");
    let read = || -> Value {
        serde_json::from_str(&std::fs::read_to_string(&settings_path).unwrap()).unwrap()
    };
    assert_eq!(
        read()["layouts_by_person"]["local"]["default"]["pinned_paths"],
        json!(["views/todos.md", "home.md"])
    );

    peer.set_layout_note_pinned("default".into(), "home.md".into(), false)
        .unwrap();
    peer.set_layout_note_pinned("default".into(), "views/todos.md".into(), false)
        .unwrap();
    peer.set_layout_note_pinned("default".into(), "missing.md".into(), false)
        .unwrap();
    assert_eq!(
        read()["layouts_by_person"]["local"]["default"]["pinned_paths"],
        json!([])
    );
}

#[test]
fn person_layouts_upsert_delete_root_normalization_and_move_delete_reconciliation() {
    let storage = tempdir().unwrap();
    let folder = tempdir().unwrap();
    let peer = LocalNotes::open_with_folder(
        storage
            .path()
            .join("workspace.sqlite")
            .to_string_lossy()
            .into_owned(),
        folder.path().to_string_lossy().into_owned(),
    )
    .unwrap();

    peer.save_note("projects/mosaico/home.md".into(), "# Mosaico\n".into())
        .unwrap();
    peer.save_note("projects/fava/home.md".into(), "# Fava\n".into())
        .unwrap();

    // Custom layout rejects "/" root path.
    let bad = notes_peer::WorkspaceLayoutRecord {
        id: "mosaico".into(),
        order: 1,
        name: "Mosaico".into(),
        icon: Some("🧩".into()),
        root_paths: vec!["/".into()],
        pinned_paths: vec![],
    };
    assert!(peer.upsert_person_layout(bad).is_err());

    // Single-root layout normalizes its directory scope (keeping at most one root) and note pins.
    let mosaico = notes_peer::WorkspaceLayoutRecord {
        id: "mosaico".into(),
        order: 1,
        name: "Mosaico".into(),
        icon: Some("🧩".into()),
        root_paths: vec!["projects/mosaico".into(), "/projects/fava/".into()],
        pinned_paths: vec!["projects/mosaico/home.md".into()],
    };
    peer.upsert_person_layout(mosaico).unwrap();
    let layouts = peer.person_layouts().unwrap();
    assert_eq!(layouts.len(), 2);
    assert_eq!(layouts[1].id, "mosaico");
    assert_eq!(layouts[1].root_paths, vec!["/projects/mosaico"]);
    assert_eq!(layouts[1].pinned_paths, vec!["projects/mosaico/home.md"]);

    // Moving directory remaps both root_paths and pinned_paths in SETTINGS_ROOM.
    peer.move_note_tree(
        "projects/mosaico/home.md".into(),
        Some("projects/mosaico".into()),
        true,
        "archive".into(),
    )
    .unwrap();
    let after_move = peer.person_layouts().unwrap();
    assert_eq!(after_move[1].root_paths, vec!["/archive/mosaico"]);
    assert_eq!(after_move[1].pinned_paths, vec!["archive/mosaico/home.md"]);

    // Deleting notes prunes vanished pinned_paths while preserving the layout's configured root
    // so a custom layout never silently degrades into a full-vault layout.
    peer.delete_notes_with_assets(vec!["archive/mosaico/home.md".into()])
        .unwrap();
    let after_delete = peer.person_layouts().unwrap();
    assert_eq!(after_delete[1].root_paths, vec!["/archive/mosaico"]);
    assert!(after_delete[1].pinned_paths.is_empty());

    // Default layout cannot be deleted; custom layout can.
    assert!(peer.delete_person_layout("default".into()).is_err());
    peer.delete_person_layout("mosaico".into()).unwrap();
    assert_eq!(peer.person_layouts().unwrap().len(), 1);
}

#[test]
fn peer_sync_converges_settings_and_handles_create_then_tombstone_without_approval_required() {
    let runtime = tokio::runtime::Runtime::new().unwrap();
    runtime.block_on(async {
        let dir_a = tempdir().unwrap();
        let dir_b = tempdir().unwrap();

        let local_a = LocalNotes::open(
            dir_a
                .path()
                .join("workspace.sqlite")
                .to_str()
                .unwrap()
                .to_owned(),
        )
        .unwrap();
        local_a
            .create_group("Home".into(), "Alex".into(), true)
            .unwrap();
        local_a.start_sync().await.unwrap();
        local_a
            .set_path_settings("/".into(), Some(r#"{"appearance":{"font":"mono"}}"#.into()))
            .unwrap();
        let invite = local_a.issue_invite("Casey".into()).unwrap();

        let local_b = LocalNotes::open(
            dir_b
                .path()
                .join("workspace.sqlite")
                .to_str()
                .unwrap()
                .to_owned(),
        )
        .unwrap();
        local_b.enroll(invite, true).await.unwrap();
        local_b.start_sync().await.unwrap();

        // Wait briefly for initial sync convergence.
        let mut converged = false;
        for _ in 0..50 {
            let settings = local_b.path_settings().unwrap();
            if settings.get("/").is_some_and(|v| v.contains("mono")) {
                converged = true;
                break;
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        assert!(converged, "peer B did not receive /.settings.json");

        // Create + immediately prune a path setting before push flushes; sync MUST NOT enter ApprovalRequired.
        local_a
            .set_path_settings(
                "/temp".into(),
                Some(r#"{"appearance":{"font":"serif"}}"#.into()),
            )
            .unwrap();
        local_a.set_path_settings("/temp".into(), None).unwrap();
        tokio::time::sleep(Duration::from_millis(500)).await;

        let snap_a = local_a.sync_snapshot();
        assert_ne!(
            format!("{:?}", snap_a.phase),
            "ApprovalRequired",
            "create+tombstone must not trigger ApprovalRequired"
        );
    });
}

#[test]
fn compact_external_settings_json_does_not_rewrite_on_second_reconcile() {
    let dir = tempdir().unwrap();
    let db = dir.path().join("workspace.sqlite");
    let folder = dir.path().join("notes");
    std::fs::create_dir_all(&folder).unwrap();

    let compact = r#"{"appearanceFont":"serif"}"#;
    let settings_file = folder.join(".settings.json");
    std::fs::write(&settings_file, compact).unwrap();

    let local = LocalNotes::open_with_folder(
        db.to_string_lossy().into_owned(),
        folder.to_string_lossy().into_owned(),
    )
    .unwrap();

    // Second reconcile must not rewrite the user's compact JSON file on disk.
    let second_changed = local.reconcile_folder().unwrap();
    assert!(
        !second_changed,
        "compact external .settings.json should not self-rewrite on second reconcile"
    );
    assert_eq!(std::fs::read_to_string(&settings_file).unwrap(), compact);

    // A genuine in-app / CRDT update still projects to disk.
    local
        .set_path_settings("/".into(), Some(r#"{"appearanceFont":"mono"}"#.into()))
        .unwrap();
    assert!(
        std::fs::read_to_string(&settings_file)
            .unwrap()
            .contains("\"mono\"")
    );
}

#[test]
fn settings_catalog_skips_historical_command_file_entries() {
    let dir = tempdir().unwrap();
    let db = dir.path().join("workspace.sqlite");
    let mut store = CheckpointStore::open(&db).unwrap();
    let cat_doc = store.load(SETTINGS_ROOM).unwrap();
    let valid_id = Uuid::from_u128(10);
    let historical_tombstoned_id = Uuid::from_u128(11);
    let historical_live_id = Uuid::from_u128(12);

    cat_doc
        .document
        .get_map("paths")
        .insert(&valid_id.to_string(), ".settings.json")
        .unwrap();
    cat_doc
        .document
        .get_map("paths")
        .insert(
            &historical_tombstoned_id.to_string(),
            ".commands/focus.json",
        )
        .unwrap();
    cat_doc
        .document
        .get_map("tombstones")
        .insert(&historical_tombstoned_id.to_string(), true)
        .unwrap();
    cat_doc
        .document
        .get_map("paths")
        .insert(&historical_live_id.to_string(), ".commands/daily.json")
        .unwrap();
    cat_doc.document.commit();

    let room_doc = store.load(&format!("settings/{valid_id}")).unwrap();
    apply_settings_json(
        &room_doc.document,
        json!({ "appearance": { "font": "mono" } })
            .as_object()
            .unwrap(),
    )
    .unwrap();
    store
        .save_all(&[
            (SETTINGS_ROOM, &cat_doc),
            (&format!("settings/{valid_id}"), &room_doc),
        ])
        .unwrap();

    assert!(
        SettingsCatalog::active_path(&cat_doc.document, historical_live_id)
            .unwrap()
            .is_none()
    );
    let peer = LocalNotes::open(db.to_string_lossy().into_owned()).unwrap();
    let loaded = peer.path_settings().unwrap();
    assert_eq!(loaded.len(), 1);
    assert!(loaded["/"].contains("\"mono\""));
}
