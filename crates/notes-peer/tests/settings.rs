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
        json!({ "appearance": { "font": "mono" } })
            .as_object()
            .unwrap(),
    )
    .unwrap();
    apply_settings_json(
        &doc_b.document,
        json!({ "members": ["pablo"], "auto_hide_properties": [] })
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
        .assets()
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
