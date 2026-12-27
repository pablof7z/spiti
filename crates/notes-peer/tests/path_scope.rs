use std::{
    collections::BTreeMap,
    sync::{Arc, Mutex},
    time::Duration,
};

use anyhow::{Context, Result};
use notes_peer::{
    LocalNotes, PeerNoteDownload, PeerSyncPhase, PeerSyncSnapshot, WorkspaceError,
    checkpoint::CheckpointStore,
    plugins::{
        ffi::{FfiPluginError, FfiResolvedPath},
        note_data::plugin_data_room,
    },
    workspace::{
        ASSETS_ROOM, AssetsCatalog, CATALOG_ROOM, Catalog, SETTINGS_ROOM, SettingsCatalog,
    },
};
use tempfile::tempdir;
use tokio::time::timeout;
use uuid::Uuid;

async fn wait_until_sync(
    peer: &LocalNotes,
    predicate: impl Fn(&PeerSyncSnapshot) -> bool,
) -> Result<PeerSyncSnapshot> {
    timeout(Duration::from_secs(15), async {
        let mut snapshot = peer.sync_snapshot();
        while !predicate(&snapshot) {
            let rev = peer.wait_for_sync_change(snapshot.revision).await;
            snapshot = peer.sync_snapshot();
            assert!(snapshot.revision >= rev);
        }
        Ok(snapshot)
    })
    .await
    .context("timed out waiting for sync condition")?
}

fn note_id_for_path(state_path: &std::path::Path, storage_path: &str) -> Result<Uuid> {
    let store = CheckpointStore::open(state_path)?;
    let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
    catalog
        .entries()
        .find(|entry| entry.path.as_str() == storage_path)
        .map(|entry| entry.document)
        .with_context(|| format!("missing catalog entry for {storage_path}"))
}

fn settings_id_for_scope(state_path: &std::path::Path, scope_path: &str) -> Result<Uuid> {
    let store = CheckpointStore::open(state_path)?;
    let catalog = SettingsCatalog::load(&store.load(SETTINGS_ROOM)?.document)?;
    catalog
        .entries()
        .find(|entry| entry.path.scope_path() == scope_path)
        .map(|entry| entry.document)
        .with_context(|| format!("missing settings entry for {scope_path}"))
}

fn asset_hash_for_path(state_path: &std::path::Path, asset_path: &str) -> Result<[u8; 32]> {
    let store = CheckpointStore::open(state_path)?;
    let catalog = AssetsCatalog::load(&store.load(ASSETS_ROOM)?.document)?;
    catalog
        .entries()
        .find(|entry| entry.path.as_str() == asset_path)
        .map(|entry| entry.blake3_hash)
        .with_context(|| format!("missing asset entry for {asset_path}"))
}

#[tokio::test]
async fn full_and_scoped_peers_sync_in_scope_bidirectionally_and_exclude_out_of_scope() -> Result<()>
{
    let temp = tempdir()?;
    let founder_dir = temp.path().join("founder");
    let scoped_dir = temp.path().join("scoped");
    std::fs::create_dir_all(&founder_dir)?;
    std::fs::create_dir_all(&scoped_dir)?;
    let founder_db = founder_dir.join("state.sqlite");
    let scoped_db = scoped_dir.join("state.sqlite");

    let founder = LocalNotes::open(founder_db.to_string_lossy().into_owned())?;
    founder.create_group("Personal".into(), "Alex".into(), true)?;

    // Notes: in-scope (including case-variant `/Journal/...`) and out-of-scope (root, sibling `/journal-old`, `/secret`).
    founder.save_note("README.md".into(), "# Home\nRoot note".into())?;
    founder.save_note(
        "Journal/2026-12-21.md".into(),
        "# Dec 21\nMorning walk".into(),
    )?;
    founder.save_note("journal/2026-12-22.md".into(), "# Dec 22\nGym".into())?;
    founder.save_note(
        "journal-old/2025-01-01.md".into(),
        "# Old archive\nSibling excluded".into(),
    )?;
    founder.save_note("secret/plan.md".into(), "# Secret\nTop secret".into())?;

    // Assets: in-scope (case-variant) vs sibling and out-of-scope.
    let in_bytes = b"in-scope-jpeg-bytes";
    let sibling_bytes = b"sibling-jpeg-bytes";
    let secret_bytes = b"secret-jpeg-bytes";
    let in_src = temp.path().join("in.jpg");
    let sibling_src = temp.path().join("sibling.jpg");
    let secret_src = temp.path().join("secret.jpg");
    std::fs::write(&in_src, in_bytes)?;
    std::fs::write(&sibling_src, sibling_bytes)?;
    std::fs::write(&secret_src, secret_bytes)?;
    founder.import_asset_from_file(
        in_src.to_string_lossy().into_owned(),
        "Journal/2026-12-21/in-scope.jpg".into(),
    )?;
    founder.import_asset_from_file(
        sibling_src.to_string_lossy().into_owned(),
        "journal-old/sibling.jpg".into(),
    )?;
    founder.import_asset_from_file(
        secret_src.to_string_lossy().into_owned(),
        "secret/private.jpg".into(),
    )?;

    // Settings: root, in-scope `/journal`, sibling `/journal-old`, out-of-scope `/secret`.
    founder.set_path_settings("/".into(), Some(r#"{"appearanceFont":"root"}"#.into()))?;
    founder.set_path_settings(
        "/journal".into(),
        Some(r#"{"appearanceFont":"serif"}"#.into()),
    )?;
    founder.set_path_settings(
        "/journal-old".into(),
        Some(r#"{"appearanceFont":"mono"}"#.into()),
    )?;
    founder.set_path_settings(
        "/secret".into(),
        Some(r#"{"appearanceFont":"sans"}"#.into()),
    )?;

    // Plugin data on an in-scope note and an out-of-scope note.
    let in_scope_action = founder.invoke_plugin_note_action(
        "/Journal/2026-12-21".into(),
        "pad".into(),
        "create".into(),
        r#"{"body":"in-scope thread"}"#.into(),
        "Alex".into(),
        "human".into(),
        None,
    )?;
    assert!(in_scope_action.ok && in_scope_action.did_mutate);
    let secret_action = founder.invoke_plugin_note_action(
        "/secret/plan".into(),
        "pad".into(),
        "create".into(),
        r#"{"body":"secret thread"}"#.into(),
        "Alex".into(),
        "human".into(),
        None,
    )?;
    assert!(secret_action.ok && secret_action.did_mutate);

    founder.start_sync().await?;
    let invite = founder.issue_invite("Rocking Life".into())?;

    let scoped = LocalNotes::open(scoped_db.to_string_lossy().into_owned())?;
    scoped.enroll(invite, true).await?;
    scoped.set_path_scope(vec!["/journal".into()])?;
    assert_eq!(scoped.path_scope()?, vec!["/journal".to_owned()]);

    scoped.synchronize().await?;

    // Download counts and initial sync completion only count in-scope notes.
    assert_eq!(
        scoped.note_download()?,
        Some(PeerNoteDownload {
            received: 2,
            total: 2,
        })
    );
    assert!(scoped.sync_snapshot().is_initial_sync_complete);

    // Notes returned by LocalNotes::notes() include case-variant and exclude sibling + out-of-scope.
    let mut scoped_note_paths: Vec<String> = scoped.notes()?.into_iter().map(|n| n.path).collect();
    scoped_note_paths.sort();
    assert_eq!(
        scoped_note_paths,
        vec![
            "Journal/2026-12-21.md".to_owned(),
            "journal/2026-12-22.md".to_owned(),
        ]
    );

    // Out-of-scope note rooms, settings rooms, plugin rooms, and blobs NEVER arrived on disk.
    let root_id = note_id_for_path(&founder_db, "README.md")?;
    let in_scope_id = note_id_for_path(&founder_db, "Journal/2026-12-21.md")?;
    let sibling_id = note_id_for_path(&founder_db, "journal-old/2025-01-01.md")?;
    let secret_id = note_id_for_path(&founder_db, "secret/plan.md")?;
    let root_settings_id = settings_id_for_scope(&founder_db, "/")?;
    let journal_settings_id = settings_id_for_scope(&founder_db, "/journal")?;
    let sibling_settings_id = settings_id_for_scope(&founder_db, "/journal-old")?;
    let secret_settings_id = settings_id_for_scope(&founder_db, "/secret")?;
    let in_hash = asset_hash_for_path(&founder_db, "Journal/2026-12-21/in-scope.jpg")?;
    let sibling_hash = asset_hash_for_path(&founder_db, "journal-old/sibling.jpg")?;
    let secret_hash = asset_hash_for_path(&founder_db, "secret/private.jpg")?;

    {
        let raw_scoped = CheckpointStore::open(&scoped_db)?;
        assert!(raw_scoped.contains(&format!("note/{in_scope_id}"))?);
        assert!(!raw_scoped.contains(&format!("note/{root_id}"))?);
        assert!(!raw_scoped.contains(&format!("note/{sibling_id}"))?);
        assert!(!raw_scoped.contains(&format!("note/{secret_id}"))?);

        assert!(raw_scoped.contains(&format!("settings/{journal_settings_id}"))?);
        assert!(!raw_scoped.contains(&format!("settings/{root_settings_id}"))?);
        assert!(!raw_scoped.contains(&format!("settings/{sibling_settings_id}"))?);
        assert!(!raw_scoped.contains(&format!("settings/{secret_settings_id}"))?);

        assert!(raw_scoped.contains(&plugin_data_room(in_scope_id))?);
        assert!(!raw_scoped.contains(&plugin_data_room(secret_id))?);

        assert!(raw_scoped.blob_store().has_blob(&in_hash));
        assert!(!raw_scoped.blob_store().has_blob(&sibling_hash));
        assert!(!raw_scoped.blob_store().has_blob(&secret_hash));
    }

    let materialized = scoped
        .local_asset_path("Journal/2026-12-21/in-scope.jpg".into())?
        .context("in-scope blob must materialize")?;
    assert_eq!(std::fs::read(materialized)?, in_bytes);

    let scoped_settings = scoped.path_settings()?;
    assert_eq!(scoped_settings.len(), 1);
    assert!(scoped_settings.contains_key("/journal"));

    // Bidirectional sync: scoped peer writes in-scope note, blob, settings, and plugin data.
    scoped.save_note(
        "Journal/2026-12-21.md".into(),
        "# Dec 21\nMorning walk + coffee".into(),
    )?;
    scoped.save_note("journal/from-scoped.md".into(), "# From scoped".into())?;
    let reply_bytes = b"scoped-reply-blob";
    let reply_src = temp.path().join("reply.jpg");
    std::fs::write(&reply_src, reply_bytes)?;
    scoped.import_asset_from_file(
        reply_src.to_string_lossy().into_owned(),
        "journal/from-scoped/reply.jpg".into(),
    )?;
    scoped.set_path_settings(
        "/journal/2026".into(),
        Some(r#"{"appearanceFont":"mono"}"#.into()),
    )?;
    let scoped_action = scoped.invoke_plugin_note_action(
        "/Journal/2026-12-21".into(),
        "pad".into(),
        "create".into(),
        r#"{"body":"from scoped"}"#.into(),
        "Scoped".into(),
        "human".into(),
        None,
    )?;
    assert!(scoped_action.ok && scoped_action.did_mutate);

    scoped.synchronize().await?;

    let founder_notes: BTreeMap<String, String> = founder
        .notes()?
        .into_iter()
        .map(|n| (n.path, n.markdown))
        .collect();
    assert_eq!(
        founder_notes
            .get("Journal/2026-12-21.md")
            .map(String::as_str),
        Some("# Dec 21\nMorning walk + coffee")
    );
    assert_eq!(
        founder_notes
            .get("journal/from-scoped.md")
            .map(String::as_str),
        Some("# From scoped")
    );
    assert_eq!(
        founder_notes.get("secret/plan.md").map(String::as_str),
        Some("# Secret\nTop secret")
    );
    let founder_reply_blob = founder
        .local_asset_path("journal/from-scoped/reply.jpg".into())?
        .context("blob from scoped peer must arrive on founder")?;
    assert_eq!(std::fs::read(founder_reply_blob)?, reply_bytes);
    assert!(founder.path_settings()?.contains_key("/journal/2026"));

    let founder_pad_list = founder.invoke_plugin_note_action(
        "/Journal/2026-12-21".into(),
        "pad".into(),
        "list".into(),
        "{}".into(),
        "Alex".into(),
        "human".into(),
        None,
    )?;
    assert!(founder_pad_list.ok && !founder_pad_list.did_mutate);
    assert!(
        founder_pad_list.payload_json.contains("from scoped"),
        "plugin sidecar entry from scoped peer must replicate to founder: {}",
        founder_pad_list.payload_json
    );

    scoped.pause().await;
    founder.pause().await;
    Ok(())
}

#[tokio::test]
async fn scoped_peer_enforces_own_scope_across_local_reads_and_writes() -> Result<()> {
    let temp = tempdir()?;
    let founder_dir = temp.path().join("founder");
    let scoped_dir = temp.path().join("scoped");
    std::fs::create_dir_all(&founder_dir)?;
    std::fs::create_dir_all(&scoped_dir)?;
    let founder_db = founder_dir.join("state.sqlite");
    let scoped_db = scoped_dir.join("state.sqlite");

    let founder = LocalNotes::open(founder_db.to_string_lossy().into_owned())?;
    founder.create_group("Personal".into(), "Alex".into(), true)?;
    founder.save_note("README.md".into(), "# Home".into())?;
    founder.save_note(
        "journal/day1.md".into(),
        "# Day 1\n![pic](day1/shared.jpg)".into(),
    )?;
    founder.save_note(
        "secret/plan.md".into(),
        "# Secret\nAlso uses ![pic](../journal/day1/shared.jpg)".into(),
    )?;
    founder.save_note("journal-old/archive.md".into(), "# Archive".into())?;

    let shared_src = temp.path().join("shared.jpg");
    let secret_asset_src = temp.path().join("secret.jpg");
    let icon_src = temp.path().join("icon.png");
    std::fs::write(&shared_src, b"shared-photo")?;
    std::fs::write(&secret_asset_src, b"secret-photo")?;
    std::fs::write(&icon_src, b"\x89PNG\r\n\x1a\nicon")?;
    founder.import_asset_from_file(
        shared_src.to_string_lossy().into_owned(),
        "journal/day1/shared.jpg".into(),
    )?;
    founder.import_asset_from_file(
        secret_asset_src.to_string_lossy().into_owned(),
        "secret/private.jpg".into(),
    )?;
    founder.import_asset_from_file(
        icon_src.to_string_lossy().into_owned(),
        "journal/icon.png".into(),
    )?;
    founder.import_asset_from_file(
        icon_src.to_string_lossy().into_owned(),
        "secret/icon.png".into(),
    )?;

    founder.start_sync().await?;
    let invite = founder.issue_invite("Scoped".into())?;
    let scoped = LocalNotes::open(scoped_db.to_string_lossy().into_owned())?;
    scoped.enroll(invite, true).await?;
    scoped.set_path_scope(vec!["/journal".into()])?;
    scoped.synchronize().await?;

    // 1. Reads filter strictly by own_scope.
    let note_paths: Vec<String> = scoped.notes()?.into_iter().map(|n| n.path).collect();
    assert_eq!(note_paths, vec!["journal/day1.md".to_owned()]);

    let search = scoped.notes_for_search_request(None)?;
    assert_eq!(
        search
            .catalog_mappings
            .iter()
            .map(|m| m.storage_path.as_str())
            .collect::<Vec<_>>(),
        vec!["journal/day1.md"]
    );
    assert_eq!(search.notes.len(), 1);
    assert_eq!(search.notes[0].path, "journal/day1.md");

    let mut asset_paths: Vec<String> = scoped.list_assets()?.into_iter().map(|a| a.path).collect();
    asset_paths.sort();
    assert_eq!(
        asset_paths,
        vec![
            "journal/day1/shared.jpg".to_owned(),
            "journal/icon.png".to_owned(),
        ]
    );
    assert_eq!(scoped.local_asset_path("secret/private.jpg".into())?, None);

    let icons = scoped.folder_icon_assets()?;
    assert_eq!(
        icons.get("journal").map(String::as_str),
        Some("journal/icon.png")
    );
    assert!(!icons.contains_key("secret"));

    assert!(matches!(
        scoped.note_edit_snapshot("secret/plan.md".into()),
        Err(WorkspaceError::Read)
    ));
    assert!(scoped.note_changes("secret/plan.md".into())?.is_empty());

    // 2. Out-of-scope writes fail with WorkspaceError::Save.
    assert!(matches!(
        scoped.save_note("secret/new.md".into(), "nope".into()),
        Err(WorkspaceError::Save)
    ));
    assert!(matches!(
        scoped.save_note("journal-old/new.md".into(), "nope".into()),
        Err(WorkspaceError::Save)
    ));
    assert!(matches!(
        scoped.save_note("README.md".into(), "nope".into()),
        Err(WorkspaceError::Save)
    ));
    assert!(matches!(
        scoped.import_asset_from_file(
            secret_asset_src.to_string_lossy().into_owned(),
            "secret/denied.jpg".into(),
        ),
        Err(WorkspaceError::Save)
    ));
    assert!(matches!(
        scoped.set_path_settings("/".into(), Some(r#"{"a":1}"#.into())),
        Err(WorkspaceError::Save)
    ));
    assert!(matches!(
        scoped.set_path_settings("/secret".into(), Some(r#"{"a":1}"#.into())),
        Err(WorkspaceError::Save)
    ));
    assert!(matches!(
        scoped.set_layout_note_pinned("all".into(), "journal/day1.md".into(), true),
        Err(WorkspaceError::Save)
    ));
    assert!(matches!(
        scoped.move_note_tree("secret/plan.md".into(), None, false, "journal".into()),
        Err(WorkspaceError::Save)
    ));
    assert!(matches!(
        scoped.move_note_tree("journal/day1.md".into(), None, false, "secret".into()),
        Err(WorkspaceError::Save)
    ));
    assert!(matches!(
        scoped.delete_notes_with_assets(vec!["secret/plan.md".into()]),
        Err(WorkspaceError::Save)
    ));

    // 3. Plugin endpoints gate out-of-scope paths.
    assert!(matches!(
        scoped.resolve_path("/secret/plan".into())?,
        FfiResolvedPath::NotFound { .. }
    ));
    assert!(matches!(
        scoped.invoke_plugin_note_action(
            "/secret/plan".into(),
            "pad".into(),
            "list".into(),
            "{}".into(),
            "Scoped".into(),
            "human".into(),
            None,
        ),
        Err(FfiPluginError::CapabilityDenied { .. })
    ));
    assert!(matches!(
        scoped.invoke_plugin_note_action(
            "/secret/plan".into(),
            "pad".into(),
            "create".into(),
            r#"{"body":"denied"}"#.into(),
            "Scoped".into(),
            "human".into(),
            None,
        ),
        Err(FfiPluginError::CapabilityDenied { .. })
    ));

    // 4. Deleting an in-scope note when restricted skips auto-tombstoning companion assets
    //    (because out-of-scope notes like secret/plan.md may still reference shared.jpg).
    scoped.delete_notes_with_assets(vec!["journal/day1.md".into()])?;
    assert!(scoped.notes()?.is_empty());
    assert!(
        scoped
            .list_assets()?
            .iter()
            .any(|asset| asset.path == "journal/day1/shared.jpg"),
        "restricted delete_notes_with_assets must not auto-tombstone companion assets"
    );

    scoped.pause().await;
    founder.pause().await;
    Ok(())
}

#[tokio::test]
async fn live_move_note_tree_into_scope_transfers_note_and_blob() -> Result<()> {
    let temp = tempdir()?;
    let scoped_dir = temp.path().join("scoped");
    let full_dir = temp.path().join("full");
    std::fs::create_dir_all(&scoped_dir)?;
    std::fs::create_dir_all(&full_dir)?;
    let scoped_db = scoped_dir.join("state.sqlite");
    let full_db = full_dir.join("state.sqlite");

    // Founder is scoped to `/journal`; Guest (full) connects outbound to Founder so
    // Guest's persistent `sync_with_peer` pushes live `move_note_tree` changes directly.
    let scoped = LocalNotes::open(scoped_db.to_string_lossy().into_owned())?;
    scoped.create_group("Live move".into(), "Alex".into(), true)?;
    scoped.set_path_scope(vec!["/journal".into()])?;
    scoped.start_sync().await?;
    let invite = scoped.issue_invite("Desktop".into())?;

    let full = LocalNotes::open(full_db.to_string_lossy().into_owned())?;
    full.enroll(invite, true).await?;
    full.start_sync().await?;

    wait_until_sync(&full, |s| {
        s.phase == PeerSyncPhase::Synced && s.connected_peers == 1
    })
    .await?;

    // Full peer creates an out-of-scope note and companion blob.
    let blob_bytes = b"moved-into-scope-photo-bytes";
    let src_photo = temp.path().join("pic.jpg");
    std::fs::write(&src_photo, blob_bytes)?;
    full.save_note(
        "archive/draft.md".into(),
        "# Draft\n\n![pic](draft/pic.jpg)\n".into(),
    )?;
    full.import_asset_from_file(
        src_photo.to_string_lossy().into_owned(),
        "archive/draft/pic.jpg".into(),
    )?;

    // Wait briefly for CATALOG_ROOM / ASSETS_ROOM to propagate, and verify neither body nor blob arrived on scoped peer.
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(scoped.notes()?.is_empty());
    let moved_hash = asset_hash_for_path(&full_db, "archive/draft/pic.jpg")?;
    assert!(
        !CheckpointStore::open(&scoped_db)?
            .blob_store()
            .has_blob(&moved_hash)
    );

    // Move `archive/draft.md` into `journal` while both peers stay live-connected.
    let outcome = full.move_note_tree("archive/draft.md".into(), None, false, "journal".into())?;
    assert_eq!(outcome.primary_new_path, "journal/draft.md");

    // Scoped peer receives BOTH the moved note and its companion blob automatically without synchronize().
    wait_until_sync(&scoped, |s| {
        s.is_initial_sync_complete
            && scoped
                .notes()
                .ok()
                .is_some_and(|notes| notes.iter().any(|n| n.path == "journal/draft.md"))
            && scoped
                .local_asset_path("journal/draft/pic.jpg".into())
                .ok()
                .flatten()
                .is_some()
    })
    .await?;

    let arrived_note = scoped
        .notes()?
        .into_iter()
        .find(|n| n.path == "journal/draft.md")
        .context("moved note missing on scoped peer")?;
    assert!(arrived_note.markdown.contains("# Draft"));
    let arrived_blob = scoped
        .local_asset_path("journal/draft/pic.jpg".into())?
        .context("moved blob missing on scoped peer")?;
    assert_eq!(std::fs::read(arrived_blob)?, blob_bytes);

    full.pause().await;
    scoped.pause().await;
    Ok(())
}

#[tokio::test]
async fn live_set_path_scope_widening_triggers_catch_up_without_approval_required() -> Result<()> {
    let temp = tempdir()?;
    let founder_dir = temp.path().join("founder");
    let scoped_dir = temp.path().join("scoped");
    std::fs::create_dir_all(&founder_dir)?;
    std::fs::create_dir_all(&scoped_dir)?;
    let founder_db = founder_dir.join("state.sqlite");
    let scoped_db = scoped_dir.join("state.sqlite");

    let founder = LocalNotes::open(founder_db.to_string_lossy().into_owned())?;
    founder.create_group("Live widen".into(), "Alex".into(), true)?;
    founder.save_note("journal/day1.md".into(), "# Day 1".into())?;
    founder.save_note("projects/alpha.md".into(), "# Alpha".into())?;
    founder.save_note("secret/private.md".into(), "# Secret".into())?;
    let spec_bytes = b"alpha-attachment-bytes";
    let spec_src = temp.path().join("spec.bin");
    std::fs::write(&spec_src, spec_bytes)?;
    founder.import_asset_from_file(
        spec_src.to_string_lossy().into_owned(),
        "projects/alpha/spec.bin".into(),
    )?;

    founder.start_sync().await?;
    let invite = founder.issue_invite("Mobile".into())?;

    let scoped = LocalNotes::open(scoped_db.to_string_lossy().into_owned())?;
    scoped.enroll(invite, true).await?;
    scoped.set_path_scope(vec!["/journal".into()])?;
    scoped.start_sync().await?;

    let initial = wait_until_sync(&scoped, |s| {
        s.phase == PeerSyncPhase::Synced
            && s.connected_peers == 1
            && s.is_initial_sync_complete
            && s.download
                == Some(PeerNoteDownload {
                    received: 1,
                    total: 1,
                })
    })
    .await?;
    assert_eq!(initial.phase, PeerSyncPhase::Synced);
    assert_eq!(scoped.notes()?.len(), 1);
    assert_eq!(
        scoped.local_asset_path("projects/alpha/spec.bin".into())?,
        None
    );

    // Widen scope live without calling synchronize().
    scoped.set_path_scope(vec!["/journal".into(), "/projects".into()])?;

    // Observe sync snapshots until newly in-scope note and blob arrive, ensuring ApprovalRequired never occurs.
    let widened = timeout(Duration::from_secs(15), async {
        let mut snapshot = scoped.sync_snapshot();
        loop {
            assert_ne!(
                snapshot.phase,
                PeerSyncPhase::ApprovalRequired,
                "widening path scope must never trigger ApprovalRequired"
            );
            let has_alpha = scoped
                .notes()
                .ok()
                .is_some_and(|notes| notes.iter().any(|n| n.path == "projects/alpha.md"));
            let has_blob = scoped
                .local_asset_path("projects/alpha/spec.bin".into())
                .ok()
                .flatten()
                .is_some();
            if snapshot.phase == PeerSyncPhase::Synced
                && snapshot.is_initial_sync_complete
                && snapshot.download
                    == Some(PeerNoteDownload {
                        received: 2,
                        total: 2,
                    })
                && has_alpha
                && has_blob
            {
                return Ok::<_, anyhow::Error>(snapshot);
            }
            let rev = scoped.wait_for_sync_change(snapshot.revision).await;
            snapshot = scoped.sync_snapshot();
            assert!(snapshot.revision >= rev);
        }
    })
    .await
    .context("timed out waiting for widened scope catch_up")??;

    assert_eq!(widened.phase, PeerSyncPhase::Synced);
    let mut paths: Vec<String> = scoped.notes()?.into_iter().map(|n| n.path).collect();
    paths.sort();
    assert_eq!(
        paths,
        vec!["journal/day1.md".to_owned(), "projects/alpha.md".to_owned(),]
    );
    let blob_path = scoped
        .local_asset_path("projects/alpha/spec.bin".into())?
        .context("widened blob must materialize")?;
    assert_eq!(std::fs::read(blob_path)?, spec_bytes);

    let secret_id = note_id_for_path(&founder_db, "secret/private.md")?;
    assert!(!CheckpointStore::open(&scoped_db)?.contains(&format!("note/{secret_id}"))?);

    scoped.pause().await;
    founder.pause().await;
    Ok(())
}

#[tokio::test]
async fn blob_server_rejects_unauthorized_get_and_put() -> Result<()> {
    use iroh::{Endpoint, RelayMode, SecretKey, endpoint::presets};
    use notes_peer::{
        blobs::{
            BlobOp, LocalBlobStore, fetch_blob_from_peer, push_blob_to_peer, serve_blob_connection,
        },
        transport::BLOB_ALPN,
    };

    let temp = tempdir()?;
    let server_blobs = LocalBlobStore::new(
        temp.path().join("server/blobs"),
        temp.path().join("server/attachments"),
    );
    let client_blobs = LocalBlobStore::new(
        temp.path().join("client/blobs"),
        temp.path().join("client/attachments"),
    );

    let allowed_src = temp.path().join("allowed.bin");
    let denied_src = temp.path().join("denied.bin");
    let put_denied_src = temp.path().join("put_denied.bin");
    std::fs::write(&allowed_src, b"allowed-payload")?;
    std::fs::write(&denied_src, b"denied-payload")?;
    std::fs::write(&put_denied_src, b"put-denied-payload")?;

    let (allowed_hash, allowed_len) = server_blobs.ingest_file(&allowed_src)?;
    let (denied_hash, denied_len) = server_blobs.ingest_file(&denied_src)?;
    let (put_denied_hash, put_denied_len) = client_blobs.ingest_file(&put_denied_src)?;

    let server_ep = Endpoint::builder(presets::Minimal)
        .clear_ip_transports()
        .alpns(vec![BLOB_ALPN.to_vec()])
        .secret_key(SecretKey::generate())
        .bind_addr((std::net::Ipv4Addr::LOCALHOST, 0))?
        .relay_mode(RelayMode::Disabled)
        .bind()
        .await?;
    let client_ep = Endpoint::builder(presets::Minimal)
        .clear_ip_transports()
        .alpns(vec![BLOB_ALPN.to_vec()])
        .secret_key(SecretKey::generate())
        .bind_addr((std::net::Ipv4Addr::LOCALHOST, 0))?
        .relay_mode(RelayMode::Disabled)
        .bind()
        .await?;

    let server_addr = server_ep.addr();
    let server_blobs_clone = server_blobs.clone();
    let server_task = tokio::spawn(async move {
        let incoming = server_ep.accept().await.expect("incoming conn");
        let conn = incoming.await.expect("accept conn");
        let authorize = Arc::new(move |_remote, _op: BlobOp, hash: [u8; 32]| hash == allowed_hash);
        serve_blob_connection(conn, server_blobs_clone, authorize, Arc::new(|_| {})).await;
    });

    let conn = client_ep.connect(server_addr, BLOB_ALPN).await?;

    // Allowed GET succeeds.
    assert!(fetch_blob_from_peer(&conn, &client_blobs, allowed_hash, allowed_len).await?);
    assert!(client_blobs.has_blob(&allowed_hash));

    // Denied GET fails and never stores blob locally.
    assert!(
        fetch_blob_from_peer(&conn, &client_blobs, denied_hash, denied_len)
            .await
            .is_err()
    );
    assert!(!client_blobs.has_blob(&denied_hash));

    // Denied PUT returns Ok(false) (or error) and NEVER writes blob on server.
    let put_res = push_blob_to_peer(&conn, &client_blobs, put_denied_hash, put_denied_len).await;
    assert!(put_res.map_or(true, |accepted| !accepted));
    assert!(!server_blobs.has_blob(&put_denied_hash));

    drop(conn);
    server_task.abort();
    client_ep.close().await;
    Ok(())
}

#[tokio::test]
async fn live_coexisting_dir_md_remapping_readme_into_scope_transfers_without_stall() -> Result<()>
{
    let temp = tempdir()?;
    let scoped_db = temp.path().join("scoped.sqlite");
    let full_db = temp.path().join("full.sqlite");

    // `scoped` is restricted to `/journal/README`; `full` pushes live edits over a warm link.
    let scoped = LocalNotes::open(scoped_db.to_string_lossy().into_owned())?;
    scoped.create_group("Coexist".into(), "Alex".into(), true)?;
    scoped.set_path_scope(vec!["/journal/README".into()])?;
    scoped.start_sync().await?;
    let invite = scoped.issue_invite("Desktop".into())?;

    let full = LocalNotes::open(full_db.to_string_lossy().into_owned())?;
    full.enroll(invite, true).await?;
    full.start_sync().await?;

    wait_until_sync(&full, |s| {
        s.phase == PeerSyncPhase::Synced && s.connected_peers == 1
    })
    .await?;

    // 1. Solo `journal/README.md` resolves to `/journal` (out of scope for `/journal/README`).
    full.save_note("journal/README.md".into(), "# Important README".into())?;
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(
        scoped.note_download()?,
        Some(PeerNoteDownload {
            received: 0,
            total: 0
        })
    );
    assert!(scoped.notes()?.is_empty());

    // 2. Creating `journal.md` while live-connected remaps unmodified `journal/README.md` into
    //    `/journal/README` (in scope). Live sync must deliver it automatically without stalling.
    full.save_note("journal.md".into(), "# Journal Index".into())?;

    wait_until_sync(&scoped, |s| {
        s.is_initial_sync_complete
            && s.download
                == Some(PeerNoteDownload {
                    received: 1,
                    total: 1,
                })
            && scoped.notes().ok().is_some_and(|notes| {
                notes
                    .iter()
                    .any(|n| n.path == "journal/README.md" && n.markdown == "# Important README")
            })
    })
    .await?;

    // 3. Removing `journal.md` drops `journal/README.md` back out of scope; edits made while out
    //    of scope arrive live when `journal.md` is later recreated.
    full.apply_workspace_changes(vec![], vec!["journal.md".into()])?;
    wait_until_sync(&scoped, |s| {
        s.download
            == Some(PeerNoteDownload {
                received: 0,
                total: 0,
            })
    })
    .await?;
    full.save_note(
        "journal/README.md".into(),
        "# Important README\nEdited while out of scope".into(),
    )?;
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(scoped.notes()?.is_empty());

    full.save_note("journal.md".into(), "# Journal Index v2".into())?;
    wait_until_sync(&scoped, |s| {
        s.is_initial_sync_complete
            && scoped.notes().ok().is_some_and(|notes| {
                notes.iter().any(|n| {
                    n.path == "journal/README.md"
                        && n.markdown == "# Important README\nEdited while out of scope"
                })
            })
    })
    .await?;

    full.pause().await;
    scoped.pause().await;
    Ok(())
}

#[tokio::test]
async fn scoped_peer_rejects_folder_open_and_reconcile_without_mutating_out_of_scope_data()
-> Result<()> {
    let temp = tempdir()?;
    let founder_db = temp.path().join("founder.sqlite");
    let scoped_db = temp.path().join("scoped.sqlite");
    let scoped_dir = temp.path().join("scoped_folder");
    std::fs::create_dir_all(&scoped_dir)?;

    let founder = LocalNotes::open(founder_db.to_string_lossy().into_owned())?;
    founder.create_group("Personal".into(), "Alex".into(), true)?;
    founder.save_note("journal/day1.md".into(), "# Day 1".into())?;
    founder.save_note("secret/plan.md".into(), "# Top Secret Plan".into())?;
    founder.start_sync().await?;
    let invite = founder.issue_invite("Laptop".into())?;

    // Part A: A folder-backed peer narrowed to `/journal` rejects `reconcile_folder()` so disk
    // files outside scope cannot be imported or poison remote peers.
    {
        let scoped = LocalNotes::open_with_folder(
            scoped_db.to_string_lossy().into_owned(),
            scoped_dir.to_string_lossy().into_owned(),
        )?;
        scoped.enroll(invite, true).await?;
        scoped.set_path_scope(vec!["/journal".into()])?;
        scoped.synchronize().await?;

        std::fs::create_dir_all(scoped_dir.join("secret"))?;
        std::fs::write(scoped_dir.join("secret/bypass.md"), "# Bypassed scope")?;
        std::fs::write(scoped_dir.join("secret/bypass.jpg"), b"bypass-jpg")?;
        std::fs::write(scoped_dir.join(".settings.json"), r#"{"bypass":true}"#)?;

        assert!(matches!(
            scoped.reconcile_folder(),
            Err(WorkspaceError::Save)
        ));

        let raw = CheckpointStore::open(&scoped_db)?;
        let cat = Catalog::load(&raw.load(CATALOG_ROOM)?.document)?;
        assert!(!cat.entries().any(|e| e.path.as_str() == "secret/bypass.md"));
        let assets = AssetsCatalog::load(&raw.load(ASSETS_ROOM)?.document)?;
        assert!(
            !assets
                .entries()
                .any(|e| e.path.as_str() == "secret/bypass.jpg")
        );
        let settings = SettingsCatalog::load(&raw.load(SETTINGS_ROOM)?.document)?;
        assert!(!settings.entries().any(|e| e.path.scope_path() == "/"));

        scoped.synchronize().await?;
        assert_eq!(
            founder.note_download()?,
            Some(PeerNoteDownload {
                received: 2,
                total: 2
            })
        );
        assert!(founder.sync_snapshot().is_initial_sync_complete);
        scoped.pause().await;
    }

    // Reopening an already-scoped SQLite store with folder projection is rejected up front.
    assert!(matches!(
        LocalNotes::open_with_folder(
            scoped_db.to_string_lossy().into_owned(),
            scoped_dir.to_string_lossy().into_owned(),
        ),
        Err(WorkspaceError::Save)
    ));
    assert!(matches!(
        LocalNotes::open_with_local_directory(
            scoped_db.to_string_lossy().into_owned(),
            scoped_dir.to_string_lossy().into_owned(),
        ),
        Err(WorkspaceError::Save)
    ));

    // Part B: Narrowing scope after an unrestricted folder sync and deleting local out-of-scope
    // mirror files must not tombstone remote out-of-scope notes.
    {
        let peer2_db = temp.path().join("peer2.sqlite");
        let peer2_dir = temp.path().join("peer2_folder");
        std::fs::create_dir_all(&peer2_dir)?;
        let invite2 = founder.issue_invite("Laptop2".into())?;

        let peer2 = LocalNotes::open_with_folder(
            peer2_db.to_string_lossy().into_owned(),
            peer2_dir.to_string_lossy().into_owned(),
        )?;
        peer2.enroll(invite2, true).await?;
        peer2.synchronize().await?;
        peer2.reconcile_folder()?;
        assert!(peer2_dir.join("secret/plan.md").exists());

        peer2.set_path_scope(vec!["/journal".into()])?;
        std::fs::remove_file(peer2_dir.join("secret/plan.md"))?;
        assert!(matches!(
            peer2.reconcile_folder(),
            Err(WorkspaceError::Save)
        ));
        peer2.synchronize().await?;

        assert!(
            founder
                .notes()?
                .iter()
                .any(|n| n.path == "secret/plan.md" && n.markdown == "# Top Secret Plan"),
            "founder's out-of-scope secret/plan.md must remain intact"
        );
        peer2.pause().await;
    }

    founder.pause().await;
    Ok(())
}

#[tokio::test]
async fn scoped_peer_plugin_group_config_filters_out_of_scope_pattern_mounts() -> Result<()> {
    let temp = tempdir()?;
    let founder_db = temp.path().join("founder.sqlite");
    let scoped_db = temp.path().join("scoped.sqlite");

    let founder = LocalNotes::open(founder_db.to_string_lossy().into_owned())?;
    founder.create_group("Personal".into(), "Alex".into(), true)?;
    founder.set_path_settings(
        "/journal".into(),
        Some(
            serde_json::json!({
                "plugins": {
                    "mounts": [
                        {
                            "id": "m-in-exact",
                            "plugin": "mosaico",
                            "mount_path": "/journal/chat",
                            "options": {}
                        },
                        {
                            "id": "m-out-exact",
                            "plugin": "mosaico",
                            "mount_path": "/secret/chat",
                            "options": {}
                        },
                        {
                            "id": "m-in-pattern",
                            "plugin": "mosaico",
                            "pattern": "/journal/*/agents",
                            "options": {}
                        },
                        {
                            "id": "m-wild-pattern",
                            "plugin": "mosaico",
                            "pattern": "/*/agents",
                            "options": {}
                        },
                        {
                            "id": "m-out-pattern",
                            "plugin": "mosaico",
                            "pattern": "/secret/*",
                            "options": {}
                        },
                        {
                            "id": "m-sibling-pattern",
                            "plugin": "mosaico",
                            "pattern": "/journal-old/*",
                            "options": {}
                        },
                        {
                            "id": "m-other-pattern",
                            "plugin": "mosaico",
                            "pattern": "/projects/*/agents",
                            "options": {}
                        }
                    ]
                }
            })
            .to_string(),
        ),
    )?;
    founder.start_sync().await?;
    let invite = founder.issue_invite("Scoped".into())?;

    let scoped = LocalNotes::open(scoped_db.to_string_lossy().into_owned())?;
    scoped.enroll(invite, true).await?;
    scoped.set_path_scope(vec!["/journal".into()])?;
    scoped.synchronize().await?;

    let mounts = scoped.plugin_mounts()?;
    let mut visible_ids: Vec<String> = mounts.into_iter().map(|m| m.id).collect();
    visible_ids.sort();
    assert_eq!(
        visible_ids,
        vec![
            "m-in-exact".to_owned(),
            "m-in-pattern".to_owned(),
            "m-wild-pattern".to_owned(),
        ]
    );

    scoped.pause().await;
    founder.pause().await;
    Ok(())
}
