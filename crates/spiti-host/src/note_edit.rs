use std::{
    collections::{BTreeMap, HashMap, HashSet},
    path::PathBuf,
    sync::Arc,
};

use anyhow::{Context, Result, bail, ensure};
use loro::{LoroValue, VersionVector};
use notes_peer::{
    LocalNotes,
    checkpoint::{CheckpointStore, FileProjection, RoomCheckpoint, RoomStore},
    folder::FolderProjection,
    frontmatter::Frontmatter as FrontmatterDoc,
    group::{PEOPLE_ROOM, People},
    link_rewrite::{image_insertion_offset, relative_posix_path},
    logical_path::format_markdown_destination,
    markdown::MarkdownRoot,
    path_scope::PathScope,
    presence::PresenceActivity,
    workspace::{CATALOG_ROOM, Catalog, note_room, read_note_content},
    workspace_ops,
    workspace_path::{AssetPath, WorkspacePath},
};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};
use uuid::Uuid;

use crate::{
    change_attribution::now_epoch_ms,
    cli_path::{missing_note_error, resolve_existing_with_hint, resolve_for_write},
    cli_session::EditSession,
    workspace_peer::FolderWorkspace,
};

pub const MAX_NOTE_BYTES: usize = 8 * 1024 * 1024;
const CLI_EXTERNAL_PRESENCE_TTL_SECS: u64 = 5;

pub fn sha256_hex(text: &str) -> String {
    let digest = Sha256::digest(text.as_bytes());
    let mut out = String::with_capacity(64);
    for byte in digest {
        use std::fmt::Write;
        let _ = write!(&mut out, "{byte:02x}");
    }
    out
}

#[derive(Clone, Debug, Default, Eq, PartialEq, Deserialize, Serialize)]
pub struct ReplaceSpec {
    pub old: String,
    pub new: String,
}

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
pub struct NotePatch {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub content: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub replace: Vec<ReplaceSpec>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub properties: BTreeMap<String, Value>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub unset_properties: Vec<String>,
    #[serde(default)]
    pub delete: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub if_match: Option<String>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct NotePatchEntry {
    pub path: String,
    #[serde(flatten)]
    pub patch: NotePatch,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(untagged)]
pub enum ApplyBatch {
    List(Vec<NotePatchEntry>),
    Map(BTreeMap<String, NotePatch>),
}

impl ApplyBatch {
    pub fn into_entries(self) -> Vec<NotePatchEntry> {
        match self {
            Self::List(entries) => entries,
            Self::Map(map) => map
                .into_iter()
                .map(|(path, patch)| NotePatchEntry { path, patch })
                .collect(),
        }
    }
}

#[derive(Clone, Debug, Serialize)]
pub struct EditResult {
    pub path: String,
    pub status: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub sha256: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub change_id: Option<String>,
}

#[derive(Clone, Debug, Serialize)]
pub struct EditResponse {
    pub results: Vec<EditResult>,
}

#[derive(Clone, Debug, Serialize)]
pub struct MoveResponse {
    pub from: String,
    pub to: String,
    pub moved_notes: usize,
    pub moved_assets: usize,
}

#[derive(Clone, Debug, Serialize)]
pub struct AttachResponse {
    pub path: String,
    pub asset_path: String,
}

struct StagedNote {
    path: WorkspacePath,
    display_path: String,
    original: Option<String>,
    next: Option<String>,
}

struct ActorContext {
    loro_peer_id: Option<u64>,
    default_creator_npub: Option<String>,
    commit_message: Option<String>,
}

pub fn write_live_note_to_store(
    store: &mut CheckpointStore,
    files: &MarkdownRoot,
    path: &WorkspacePath,
    markdown: &str,
    commit_message: Option<&str>,
) -> Result<String> {
    let original = read_existing_note(store, path)?;
    let staged = vec![StagedNote {
        path: path.clone(),
        display_path: format!("/{}", path.as_str()),
        original,
        next: Some(markdown.to_owned()),
    }];
    let actor = ActorContext {
        loro_peer_id: None,
        default_creator_npub: default_creator_npub(store)?,
        commit_message: commit_message.map(str::to_owned),
    };
    let committed = commit_staged_notes(store, files, staged, &actor)?;
    Ok(committed
        .into_iter()
        .find(|r| r.change_id.is_some())
        .and_then(|r| r.change_id)
        .unwrap_or_else(|| "0:0".into()))
}

pub async fn apply_edits(
    workspace: &FolderWorkspace,
    peer: &Arc<LocalNotes>,
    edit_lock: &tokio::sync::Mutex<()>,
    entries: Vec<NotePatchEntry>,
    session: Option<&EditSession>,
) -> Result<EditResponse> {
    let _guard = edit_lock.lock().await;
    let plugin_owners: HashMap<String, String> = peer
        .plugin_owned_property_descriptors()
        .into_iter()
        .map(|d| (d.key.to_ascii_lowercase(), d.plugin_id))
        .collect();

    let (results, presence_paths, plugin_mutations, has_note_mutations) =
        workspace.with_checkpoint(|store, files| {
            let actor = resolve_actor(store, session)?;
            let catalog_doc = store.load(CATALOG_ROOM)?;
            let catalog = Catalog::load(&catalog_doc.document)?;
            let existing_paths: Vec<WorkspacePath> = catalog.entries().map(|e| e.path).collect();
            let resolver = notes_peer::logical_path::PathResolver::new(&existing_paths);
            let claims = catalog.claims();

            let mut staged: Vec<StagedNote> = Vec::new();
            let mut plugin_mutations: Vec<(String, String, String, Value)> = Vec::new();
            let mut seen_keys = HashSet::new();

            for entry in entries {
                let (logical, resolved) = resolve_for_write(&entry.path, &resolver)?;
                let storage = resolved.storage_path().clone();
                let key = storage.comparison_key();
                ensure!(seen_keys.insert(key.clone()), "duplicate patch path: {logical}");
                let display_path = resolver.logical_for_storage(&storage).as_str().to_owned();
                let original = claims
                    .get(&key)
                    .and_then(|g| g.first())
                    .map(|e| store.load(&note_room(e.document)))
                    .transpose()?
                    .map(|cp| read_note_content(&cp.document));

                if let Some(expected) = entry.patch.if_match.as_deref() {
                    let current = original
                        .as_deref()
                        .with_context(|| format!("if_match failed: note not found: {logical}"))?;
                    let actual = sha256_hex(current);
                    ensure!(
                        actual.eq_ignore_ascii_case(expected.trim()),
                        "if_match conflict on {logical}: expected {expected}, actual {actual}"
                    );
                }

                if entry.patch.delete {
                    ensure!(original.is_some(), "note not found: {logical}");
                    staged.push(StagedNote {
                        path: storage,
                        display_path,
                        original,
                        next: None,
                    });
                    continue;
                }

                let mut regular_props = BTreeMap::new();
                for (k, v) in entry.patch.properties {
                    if let Some(plugin_id) = plugin_owners.get(&k.to_ascii_lowercase()) {
                        ensure!(
                            original.is_some()
                                || entry.patch.content.is_some()
                                || !entry.patch.replace.is_empty(),
                            "note not found: {logical}"
                        );
                        plugin_mutations.push((display_path.clone(), plugin_id.clone(), k, v));
                    } else {
                        regular_props.insert(k, v);
                    }
                }
                for k in entry.patch.unset_properties {
                    if let Some(plugin_id) = plugin_owners.get(&k.to_ascii_lowercase()) {
                        plugin_mutations.push((
                            display_path.clone(),
                            plugin_id.clone(),
                            k,
                            Value::Null,
                        ));
                    } else {
                        regular_props.insert(k, Value::Null);
                    }
                }

                let touches_markdown = entry.patch.content.is_some()
                    || !entry.patch.replace.is_empty()
                    || !regular_props.is_empty()
                    || original.is_none();
                if !touches_markdown {
                    continue;
                }

                let mut text = original.clone().unwrap_or_default();
                if let Some(new_body) = entry.patch.content {
                    ensure!(
                        !FrontmatterDoc::parse(&new_body)?.has_frontmatter(),
                        "content must be body markdown without leading YAML frontmatter; pass properties via --prop / \"properties\""
                    );
                    let parsed = FrontmatterDoc::parse(&text)?;
                    text = if parsed.has_frontmatter() {
                        let prefix_len = text.len() - parsed.body().len();
                        format!("{}{new_body}", &text[..prefix_len])
                    } else {
                        new_body
                    };
                }
                for rep in entry.patch.replace {
                    ensure!(!rep.old.is_empty(), "replace target must not be empty");
                    let count = text.matches(&rep.old).count();
                    ensure!(count > 0, "replace target not found in {logical}");
                    ensure!(count == 1, "replace target matches {count} times in {logical}");
                    text = text.replacen(&rep.old, &rep.new, 1);
                }
                if !regular_props.is_empty() {
                    let parsed = FrontmatterDoc::parse(&text)?;
                    text = parsed.apply_patches(&regular_props)?;
                }
                ensure!(
                    text.len() <= MAX_NOTE_BYTES,
                    "note exceeds 8 MiB size limit: {logical}"
                );
                staged.push(StagedNote {
                    path: storage,
                    display_path,
                    original,
                    next: Some(text),
                });
            }

            let has_note_mutations = !staged.is_empty();
            let presence_paths: Vec<String> = staged
                .iter()
                .filter(|s| s.next.is_some())
                .map(|s| s.path.as_str().to_owned())
                .collect();
            let results = if has_note_mutations {
                let expanded = expand_checked_sync(store, staged)?;
                commit_staged_notes(store, files, expanded, &actor)?
            } else {
                Vec::new()
            };
            Ok((results, presence_paths, plugin_mutations, has_note_mutations))
        })?;

    let mut results = results;
    apply_plugin_mutations(peer, session, &plugin_mutations, &mut results)?;
    for path in presence_paths {
        publish_presence(peer, &path, session);
    }
    if has_note_mutations {
        peer.notify_local_data_changed();
        peer.nudge_sync();
    }
    Ok(EditResponse { results })
}

pub async fn apply_move(
    workspace: &FolderWorkspace,
    peer: &Arc<LocalNotes>,
    edit_lock: &tokio::sync::Mutex<()>,
    from: &str,
    to: &str,
    session: Option<&EditSession>,
) -> Result<MoveResponse> {
    let _guard = edit_lock.lock().await;
    let (outcome, from_display, to_display, primary_storage) =
        workspace.with_checkpoint(|store, files| {
            let resolver = crate::cli_path::load_path_resolver(store)?;
            let (from_logical, existing, hint) = resolve_existing_with_hint(from, &resolver)?;
            let Some(src_storage) = existing else {
                bail!("{}", missing_note_error(&from_logical, hint.as_ref()));
            };
            let (dst_logical, _) = resolve_for_write(to, &resolver)?;
            ensure!(!dst_logical.is_root(), "cannot move a note onto the workspace root");
            let dst_storage = dst_logical.storage_path_for_create()?;
            let msg = session.map(EditSession::commit_message);
            let outcome = workspace_ops::move_note_to_path(
                store,
                Some(files),
                src_storage.as_str(),
                &dst_storage,
                msg.as_deref(),
                &PathScope::unrestricted(),
            )?;
            let primary = outcome.primary_new_path.clone();
            Ok((
                outcome,
                resolver.logical_for_storage(&src_storage).as_str().to_owned(),
                dst_logical.as_str().to_owned(),
                primary,
            ))
        })?;

    publish_presence(peer, &primary_storage, session);
    peer.notify_local_data_changed();
    peer.nudge_sync();
    Ok(MoveResponse {
        from: from_display,
        to: to_display,
        moved_notes: outcome.note_mapping.len(),
        moved_assets: outcome.asset_mapping.len(),
    })
}

pub async fn attach_file(
    workspace: &FolderWorkspace,
    peer: &Arc<LocalNotes>,
    edit_lock: &tokio::sync::Mutex<()>,
    path: &str,
    bytes: Vec<u8>,
    alt: &str,
    session: Option<&EditSession>,
) -> Result<AttachResponse> {
    ensure!(!bytes.is_empty(), "attachment must not be empty");
    let extension = detect_image_extension(&bytes)?;
    let alt = alt.split_whitespace().collect::<Vec<_>>().join(" ");
    ensure!(
        !alt.is_empty() && alt.len() <= 512,
        "provide 1–512 bytes of attachment description"
    );
    let alt = alt.replace('[', "(").replace(']', ")");
    let filename = format!("{}.{extension}", notes_peer::workspace_path::slugify_label(&alt));
    let tmp = TempBytesFile::write(&bytes, extension)?;

    let _guard = edit_lock.lock().await;
    let (display_path, storage_str, asset_path_str) =
        workspace.with_checkpoint(|store, files| {
            let resolver = crate::cli_path::load_path_resolver(store)?;
            let (logical, existing, hint) = resolve_existing_with_hint(path, &resolver)?;
            let Some(note_storage) = existing else {
                bail!("{}", missing_note_error(&logical, hint.as_ref()));
            };
            let companion_dir = resolver.companion_dir_for_storage(&note_storage);
            let hash_hex = blake3::hash(&bytes).to_hex().to_string();
            let existing_assets = workspace_ops::live_assets_in_checkpoint(
                &store.load(notes_peer::workspace::ASSETS_ROOM)?,
            )
            .unwrap_or_default();
            let existing_pairs: Vec<(String, String)> = existing_assets
                .values()
                .map(|p| (p.as_str().to_owned(), String::new()))
                .collect();
            let asset_path = AssetPath::propose_in_dir(
                &companion_dir,
                &filename,
                &existing_pairs,
                &hash_hex,
            )?;
            workspace_ops::import_asset_from_file(store, Some(files), &tmp.path, &asset_path)?;

            let text = read_existing_note(store, &note_storage)?.unwrap_or_default();
            let relative = relative_posix_path(note_storage.as_str(), asset_path.as_str());
            let dest = format_markdown_destination(&relative);
            let updated = if let Some(offset) = image_insertion_offset(&text, &relative) {
                let (before, after) = text.split_at(offset);
                format!(
                    "{}\n\n![{alt}]({dest})\n\n{after}",
                    before.trim_end_matches(['\r', '\n'])
                )
                .trim_end_matches('\n')
                .to_owned()
                    + "\n"
            } else {
                text
            };
            let msg = session.map(EditSession::commit_message);
            write_live_note_to_store(store, files, &note_storage, &updated, msg.as_deref())?;
            Ok((
                resolver.logical_for_storage(&note_storage).as_str().to_owned(),
                note_storage.as_str().to_owned(),
                asset_path.as_str().to_owned(),
            ))
        })?;

    publish_presence(peer, &storage_str, session);
    peer.notify_local_data_changed();
    peer.nudge_sync();
    Ok(AttachResponse {
        path: display_path,
        asset_path: asset_path_str,
    })
}

fn read_existing_note(store: &CheckpointStore, path: &WorkspacePath) -> Result<Option<String>> {
    if !store.contains(CATALOG_ROOM)? {
        return Ok(None);
    }
    let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
    let claims = catalog.claims();
    let Some(entry) = claims.get(&path.comparison_key()).and_then(|g| g.first()) else {
        return Ok(None);
    };
    let cp = store.load(&note_room(entry.document))?;
    Ok(Some(read_note_content(&cp.document)))
}

fn expand_checked_sync(
    store: &mut CheckpointStore,
    mut staged: Vec<StagedNote>,
) -> Result<Vec<StagedNote>> {
    let edited: Vec<(WorkspacePath, Option<String>, String)> = staged
        .iter()
        .filter_map(|s| Some((s.path.clone(), s.original.clone(), s.next.clone()?)))
        .collect();
    let overrides: BTreeMap<WorkspacePath, Option<String>> = staged
        .iter()
        .map(|s| (s.path.clone(), s.next.clone()))
        .collect();
    let propagated = workspace_ops::plan_checked_sync_updates(store, &edited, &overrides)?;
    if propagated.is_empty() {
        return Ok(staged);
    }
    for (path, new_md) in propagated {
        if let Some(existing) = staged
            .iter_mut()
            .find(|s| s.path.comparison_key() == path.comparison_key())
        {
            existing.next = Some(new_md);
        } else {
            let original = read_existing_note(store, &path)?;
            if original.as_deref() != Some(new_md.as_str()) {
                staged.push(StagedNote {
                    display_path: format!("/{}", path.as_str()),
                    path,
                    original,
                    next: Some(new_md),
                });
            }
        }
    }
    Ok(staged)
}

fn commit_staged_notes(
    store: &mut CheckpointStore,
    files: &MarkdownRoot,
    staged: Vec<StagedNote>,
    actor: &ActorContext,
) -> Result<Vec<EditResult>> {
    let ts = now_epoch_ms();
    let catalog_doc = store.load(CATALOG_ROOM)?;
    let mut catalog = Catalog::load(&catalog_doc.document)?;
    let claimed_keys: HashSet<String> = staged
        .iter()
        .filter(|s| s.next.is_some())
        .map(|s| s.path.comparison_key())
        .collect();
    let _ = catalog.evict_colliding_drafts(
        &catalog_doc.document,
        &claimed_keys,
        actor.commit_message.as_deref(),
    )?;
    let claims = catalog.claims();

    let mut checkpoints: Vec<(String, RoomCheckpoint)> = Vec::new();
    let mut projections: Vec<FileProjection> = Vec::new();
    let mut disk_deletes: Vec<(WorkspacePath, Option<blake3::Hash>)> = Vec::new();
    let mut deleted_paths: Vec<String> = Vec::new();
    let mut results: Vec<EditResult> = Vec::new();

    for write in staged {
        let key = write.path.comparison_key();
        let existing_id = claims.get(&key).and_then(|g| g.first()).map(|e| e.document);
        match write.next {
            None => {
                if let Some(doc_id) = existing_id {
                    let room = note_room(doc_id);
                    let prev_expected = store
                        .projection(&room)?
                        .and_then(|p| p.expected)
                        .and_then(|hex| blake3::Hash::from_hex(&hex).ok());
                    catalog.delete_with_message(
                        &catalog_doc.document,
                        doc_id,
                        actor.commit_message.as_deref(),
                    )?;
                    projections.push(FileProjection {
                        room,
                        path: write.path.as_str().to_owned(),
                        job: Uuid::new_v4(),
                        expected: None,
                        expected_version: Vec::new(),
                        pending: false,
                    });
                    disk_deletes.push((write.path.clone(), prev_expected));
                    deleted_paths.push(write.path.as_str().to_owned());
                }
                results.push(EditResult {
                    path: write.display_path,
                    status: "deleted",
                    sha256: None,
                    change_id: None,
                });
            }
            Some(new_text) => {
                let (doc_id, is_create) = match existing_id {
                    Some(id) => (id, false),
                    None => {
                        let id = Uuid::new_v4();
                        catalog.insert_with_message(
                            &catalog_doc.document,
                            id,
                            &write.path,
                            actor.commit_message.as_deref(),
                        )?;
                        (id, true)
                    }
                };
                let room = note_room(doc_id);
                let previous = store.projection(&room)?;
                let note_cp = match actor.loro_peer_id {
                    Some(peer_id) => store.load_with_author(&room, peer_id, 0)?,
                    None => store.load(&room)?,
                };
                let is_empty = note_cp.document.oplog_vv().is_empty();
                let text = note_cp.document.get_text("content");
                if text.to_string() != new_text {
                    text.update(&new_text, Default::default())?;
                    let meta = note_cp.document.get_map("note");
                    if is_empty {
                        meta.insert("created", true)?;
                        meta.insert("created_at_ms", LoroValue::I64(ts))?;
                        if let Some(creator) = &actor.default_creator_npub {
                            meta.insert("created_by", creator.clone())?;
                        }
                    }
                    meta.insert("updated_at_ms", LoroValue::I64(ts))?;
                    if let Some(msg) = actor.commit_message.as_deref() {
                        note_cp.document.set_next_commit_message(msg);
                    }
                    note_cp.document.commit();
                }
                let change_id = note_cp
                    .document
                    .oplog_frontiers()
                    .iter()
                    .next()
                    .map(|id| format!("{}:{}", id.peer, id.counter));
                projections.push(FileProjection {
                    room: room.clone(),
                    path: write.path.as_str().to_owned(),
                    job: Uuid::new_v4(),
                    expected_version: previous.as_ref().map_or_else(
                        || VersionVector::default().encode(),
                        |j| j.expected_version.clone(),
                    ),
                    expected: previous.and_then(|j| j.expected),
                    pending: true,
                });
                checkpoints.push((room, note_cp));
                results.push(EditResult {
                    path: write.display_path,
                    status: if is_create { "created" } else { "applied" },
                    sha256: Some(sha256_hex(&new_text)),
                    change_id,
                });
            }
        }
    }

    let mut cp_refs: Vec<(&str, &RoomCheckpoint)> = Vec::with_capacity(checkpoints.len() + 1);
    cp_refs.push((CATALOG_ROOM, &catalog_doc));
    for (room, cp) in &checkpoints {
        cp_refs.push((room.as_str(), cp));
    }
    store.save_with_projections(&cp_refs, &projections)?;

    for (path, prev_expected) in disk_deletes {
        if let Some(expected) = prev_expected {
            let _ = files.remove_if_unmodified(&path, expected);
        }
    }
    let mut folder = FolderProjection::new(store, files);
    for (room, _) in &checkpoints {
        let _ = folder.load_room(room);
    }
    if !deleted_paths.is_empty() {
        let _ = workspace_ops::reconcile_deleted_layout_paths(store, Some(files), &deleted_paths);
    }
    Ok(results)
}

fn apply_plugin_mutations(
    peer: &LocalNotes,
    session: Option<&EditSession>,
    mutations: &[(String, String, String, Value)],
    results: &mut Vec<EditResult>,
) -> Result<()> {
    if mutations.is_empty() {
        return Ok(());
    }
    let author = session
        .map(|s| s.id.clone())
        .unwrap_or_else(|| "cli".to_owned());
    let role = if session.is_some() { "agent" } else { "human" }.to_owned();
    for (display_path, plugin_id, key, val) in mutations {
        peer.invoke_plugin_note_action_internal(
            display_path,
            plugin_id,
            "set_property",
            serde_json::json!({ "key": key, "value": val }),
            author.clone(),
            role.clone(),
            None,
        )
        .map_err(|e| anyhow::anyhow!("{e}"))?;
        if !results.iter().any(|r| r.path == *display_path) {
            results.push(EditResult {
                path: display_path.clone(),
                status: "applied",
                sha256: None,
                change_id: None,
            });
        }
    }
    Ok(())
}

fn publish_presence(peer: &LocalNotes, path: &str, session: Option<&EditSession>) {
    let Some(session) = session.filter(|s| s.id != crate::hooks::HOOK_LOOPBACK_SESSION_ID) else {
        return;
    };
    let actor = session.display_actor();
    let _ = peer.publish_external_presence(
        path.to_owned(),
        actor.system,
        actor.id,
        actor.handle,
        PresenceActivity::Editing,
        CLI_EXTERNAL_PRESENCE_TTL_SECS,
    );
}

fn resolve_actor(store: &mut CheckpointStore, session: Option<&EditSession>) -> Result<ActorContext> {
    let commit_message = session.map(EditSession::commit_message);
    let verified_npub = session
        .and_then(|s| s.agent_proof.as_ref())
        .map(|proof| proof.verify(now_epoch_ms()))
        .transpose()?;
    let loro_peer_id = if let Some(ref npub) = verified_npub {
        if store.contains(PEOPLE_ROOM)? {
            let roster = People::load(&store.load(PEOPLE_ROOM)?.document)?;
            if roster.is_nostr_group() {
                ensure!(
                    roster.is_active_npub(npub),
                    "agent npub is not an active member of this group"
                );
            }
        }
        let peer_id = store.agent_loro_peer_id(npub)?;
        let _ = notes_peer::group::register_loro_peer_for_npub(store, peer_id, npub)?;
        Some(peer_id)
    } else {
        None
    };
    let default_creator_npub = verified_npub.or(default_creator_npub(store)?);
    Ok(ActorContext {
        loro_peer_id,
        default_creator_npub,
        commit_message,
    })
}

fn default_creator_npub(store: &CheckpointStore) -> Result<Option<String>> {
    Ok(store
        .setting("nostr_nsec")?
        .and_then(|bytes| std::str::from_utf8(&bytes).ok().map(str::to_owned))
        .and_then(|s| notes_peer::nostr_identity::NostrKeypair::from_nsec(&s).ok())
        .map(|kp| kp.npub()))
}

fn detect_image_extension(bytes: &[u8]) -> Result<&'static str> {
    if bytes.starts_with(&[0xff, 0xd8, 0xff]) && bytes.len() > 25 && bytes.ends_with(&[0xff, 0xd9])
    {
        Ok("jpg")
    } else if bytes.starts_with(b"\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR")
        && bytes.len() > 45
        && bytes.ends_with(b"\x00\x00\x00\x00IEND\xae\x42\x60\x82")
    {
        Ok("png")
    } else if bytes.starts_with(b"RIFF")
        && bytes.get(8..12) == Some(b"WEBP")
        && bytes.len() > 20
        && u32::from_le_bytes(bytes[4..8].try_into()?) as usize == bytes.len() - 8
    {
        Ok("webp")
    } else if bytes.len() > 32
        && bytes.get(4..8) == Some(b"ftyp")
        && matches!(
            bytes.get(8..12),
            Some(b"heic" | b"heix" | b"hevc" | b"hevx" | b"mif1")
        )
        && u32::from_be_bytes(bytes[..4].try_into()?) as usize <= bytes.len() - 8
    {
        Ok("heic")
    } else {
        bail!("photo must be a complete JPEG, PNG, WebP or HEIC file");
    }
}

struct TempBytesFile {
    path: PathBuf,
}

impl TempBytesFile {
    fn write(bytes: &[u8], ext: &str) -> Result<Self> {
        let path = std::env::temp_dir().join(format!("spiti-attach-{}.{ext}", Uuid::new_v4()));
        std::fs::write(&path, bytes)?;
        Ok(Self { path })
    }
}

impl Drop for TempBytesFile {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.path);
    }
}
