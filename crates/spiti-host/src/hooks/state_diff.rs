use std::{
    collections::{BTreeMap, HashMap},
    path::Path,
    sync::Arc,
    time::Duration,
};

use anyhow::Result;
use iroh::EndpointId;
use notes_peer::{
    LocalNotes,
    checkpoint::CheckpointStore,
    history::{latest_commit_attribution, note_last_saved_ms},
    logical_path::LogicalPath,
    workspace_path::WorkspacePath,
};
use serde_json::Value;
use uuid::Uuid;

use crate::{
    change_attribution::{
        has_non_agent_change_since, hook_frontmatter, load_plugin_room_doc, now_epoch_ms,
    },
    config::{HookConfig, HookEvent},
    note_edit::sha256_hex,
    plugin_prop_delta::{diff_indexed_plugin_props, resolve_current_plugin_version},
    search_engine::SearchRoster,
    workspace_peer::FolderWorkspace,
};

use super::{
    context::{
        build_note_context, capture_event_mappings, capture_linked_query_notes, live_assets_map,
        note_attachment_kinds_with_assets,
    },
    matcher::{EditOrigin, NoteEventContext, unified_line_diff},
    search::HookSearchCatalog,
};

#[derive(Clone, Debug)]
pub(super) struct KnownNoteState {
    path: String,
    content_sha256: String,
    frontmatter: BTreeMap<String, Value>,
    note_metadata: notes_peer::NoteMetadata,
    properties: HashMap<String, notes_peer::property_schema::PropertyObservation>,
    unavailable_property_keys: Vec<String>,
    search_roster: Arc<SearchRoster>,
    presence: Option<notes_peer::PeerNotePresence>,
    related_notes: Vec<notes_peer::SearchNote>,
    catalog_mappings: Vec<notes_peer::LogicalPathMapping>,
    last_markdown: String,
    pub(super) last_saved_ms: Option<i64>,
    last_version: loro::VersionVector,
    pub(super) archived: bool,
    pub(super) last_plugin_version: Option<loro::VersionVector>,
    pub(super) attachment_kinds: Option<Vec<notes_peer::workspace_path::AttachmentKind>>,
}

#[derive(Clone, Debug)]
pub(super) struct RecordedPluginPropChange {
    has_non_agent: bool,
    is_agent_author: bool,
    attribution: Option<notes_peer::history::CommitAttribution>,
}

#[derive(Clone, Debug)]
pub(super) struct PendingNote {
    pub(super) deadline: tokio::time::Instant,
    pub(super) saw_remote: bool,
    pub(super) is_explicit_save: bool,
    pub(super) plugin_props_changed: bool,
    pub(super) plugin_props_has_non_agent: bool,
    pub(super) plugin_props_is_agent_author: bool,
    pub(super) plugin_props_attribution: Option<notes_peer::history::CommitAttribution>,
}

impl PendingNote {
    pub(super) fn new(
        deadline: tokio::time::Instant,
        saw_remote: bool,
        is_explicit_save: bool,
    ) -> Self {
        Self {
            deadline,
            saw_remote,
            is_explicit_save,
            plugin_props_changed: false,
            plugin_props_has_non_agent: false,
            plugin_props_is_agent_author: false,
            plugin_props_attribution: None,
        }
    }

    pub(super) fn recorded_plugin_props(&self) -> Option<RecordedPluginPropChange> {
        self.plugin_props_changed.then(|| RecordedPluginPropChange {
            has_non_agent: self.plugin_props_has_non_agent,
            is_agent_author: self.plugin_props_is_agent_author,
            attribution: self.plugin_props_attribution.clone(),
        })
    }
}

pub(super) fn diff_known_plugin_props_for_uuid(
    store: &mut CheckpointStore,
    uuid: Uuid,
    known_plugin_props: &mut HashMap<Uuid, BTreeMap<String, String>>,
) -> Result<bool> {
    match known_plugin_props.get_mut(&uuid) {
        Some(existing) => {
            let changed = diff_indexed_plugin_props(store, uuid, existing)?;
            if existing.is_empty() {
                known_plugin_props.remove(&uuid);
            }
            Ok(changed)
        }
        None => {
            let mut current = BTreeMap::new();
            let changed = diff_indexed_plugin_props(store, uuid, &mut current)?;
            if changed && !current.is_empty() {
                known_plugin_props.insert(uuid, current);
            }
            Ok(changed)
        }
    }
}

pub(super) fn last_saved_advanced(current: Option<i64>, previous: Option<i64>) -> bool {
    match (current, previous) {
        (Some(curr), Some(prev)) => curr > prev,
        (Some(_), None) => true,
        (None, _) => false,
    }
}

pub(super) fn snapshot_known_notes(
    peer: &LocalNotes,
    store: &mut CheckpointStore,
    compute_attachment_kinds: bool,
) -> Result<HashMap<Uuid, KnownNoteState>> {
    let mut map = HashMap::new();
    let files = store.file_catalog()?;
    let projection = peer.property_read_context_preloaded(store, false)?;
    let (roster, types, unavailable_property_keys) = peer.captured_query_context(&projection);
    let search_roster = Arc::new(SearchRoster::from_parts(roster, types));
    let live_assets = compute_attachment_kinds.then(|| live_assets_map(store));
    for entry in files.winning_claims() {
        let room = format!("note/{}", entry.document);
        let (text, last_saved_ms, last_version, note_metadata, properties) =
            if store.contains(&room)? {
                let cp = store.load(&room)?;
                let text = cp.document.get_text("content").to_string();
                let saved = note_last_saved_ms(&cp.document);
                let vv = cp.document.oplog_vv();
                let (resolved, metadata) =
                    peer.project_note_properties(store, &projection, &room, &text, &cp.document)?;
                (text, saved, vv, metadata, resolved.values)
            } else {
                (
                    String::new(),
                    None,
                    loro::VersionVector::new(),
                    Default::default(),
                    HashMap::new(),
                )
            };
        let sha = sha256_hex(&text);
        let frontmatter = hook_frontmatter(&properties);
        let archived = files.is_archived(&entry.path);
        let related_notes = if archived {
            Vec::new()
        } else {
            capture_linked_query_notes(
                peer,
                store,
                &files,
                &projection,
                entry.path.as_str(),
                &text,
            )?
        };
        let plugin_room = notes_peer::plugins::note_data::plugin_data_room(entry.document);
        let last_plugin_version = resolve_current_plugin_version(store, &plugin_room)
            .ok()
            .flatten();
        let attachment_kinds = live_assets.as_ref().map(|assets| {
            note_attachment_kinds_with_assets(files.resolver(), entry.path.as_str(), &text, assets)
        });
        map.insert(
            entry.document,
            KnownNoteState {
                path: entry.path.as_str().to_owned(),
                content_sha256: sha,
                frontmatter,
                note_metadata,
                properties,
                unavailable_property_keys: unavailable_property_keys.clone(),
                search_roster: Arc::clone(&search_roster),
                presence: projection.note_presence(&room, entry.path.as_str()),
                catalog_mappings: capture_event_mappings(
                    &files,
                    entry.path.as_str(),
                    &related_notes,
                )?,
                related_notes,
                last_markdown: text,
                last_saved_ms,
                last_version,
                archived,
                last_plugin_version,
                attachment_kinds,
            },
        );
    }
    Ok(map)
}

pub(super) fn schedule_catalog_diff(
    workspace: &FolderWorkspace,
    hooks: &[HookConfig],
    hook_known: &[HashMap<Uuid, KnownNoteState>],
    pending: &mut HashMap<(Uuid, usize), PendingNote>,
    now: tokio::time::Instant,
    catalog_remote: bool,
    settings_remote: bool,
    include_all_existing: bool,
) {
    let catalog_map: HashMap<Uuid, String> = workspace
        .with_checkpoint(|store, _| {
            let catalog = store.file_catalog()?;
            Ok(catalog
                .winning_claims()
                .map(|entry| (entry.document, entry.path.as_str().to_owned()))
                .collect())
        })
        .unwrap_or_default();

    for (hook_idx, hook) in hooks.iter().enumerate() {
        if !hook.enabled {
            continue;
        }
        let known_notes = &hook_known[hook_idx];
        let deadline = now + Duration::from_secs(hook.debounce_secs);

        for (uuid, path) in &catalog_map {
            let catalog_entry_changed = match known_notes.get(uuid) {
                None => true,
                Some(prev) => prev.path != *path,
            };
            if catalog_entry_changed || include_all_existing {
                let entry_remote = if catalog_entry_changed {
                    catalog_remote
                } else {
                    settings_remote
                };
                pending
                    .entry((*uuid, hook_idx))
                    .and_modify(|p| {
                        if !p.is_explicit_save {
                            p.deadline = deadline;
                        }
                        p.saw_remote |= entry_remote;
                    })
                    .or_insert_with(|| PendingNote::new(deadline, entry_remote, false));
            }
        }
        for uuid in known_notes.keys() {
            if !catalog_map.contains_key(uuid) {
                pending
                    .entry((*uuid, hook_idx))
                    .and_modify(|p| {
                        if !p.is_explicit_save {
                            p.deadline = deadline;
                        }
                        p.saw_remote |= catalog_remote;
                    })
                    .or_insert_with(|| PendingNote::new(deadline, catalog_remote, false));
            }
        }
    }
}

pub(super) fn schedule_attachment_diff(
    workspace: &FolderWorkspace,
    hooks: &[HookConfig],
    hook_known: &[HashMap<Uuid, KnownNoteState>],
    pending: &mut HashMap<(Uuid, usize), PendingNote>,
    now: tokio::time::Instant,
    saw_remote: bool,
) {
    let relevant_hooks: Vec<usize> = hooks
        .iter()
        .enumerate()
        .filter_map(|(idx, hook)| {
            (hook.enabled && !hook.attachment_kinds.is_empty()).then_some(idx)
        })
        .collect();
    if relevant_hooks.is_empty() {
        return;
    }
    let Ok(changed_pairs) = workspace.with_checkpoint(|store, _| {
        let files = store.file_catalog()?;
        let live_assets = live_assets_map(store);
        let mut changed = Vec::new();
        for entry in files.winning_claims() {
            if files.is_archived(&entry.path) {
                continue;
            }
            for &hook_idx in &relevant_hooks {
                let Some(prev) = hook_known[hook_idx].get(&entry.document) else {
                    continue;
                };
                let current_kinds = note_attachment_kinds_with_assets(
                    files.resolver(),
                    entry.path.as_str(),
                    &prev.last_markdown,
                    &live_assets,
                );
                let changed_for_hook = match prev.attachment_kinds.as_deref() {
                    Some(prev_kinds) => prev_kinds != current_kinds.as_slice(),
                    None => !current_kinds.is_empty(),
                };
                if changed_for_hook {
                    changed.push((entry.document, hook_idx));
                }
            }
        }
        Ok(changed)
    }) else {
        return;
    };
    for (uuid, hook_idx) in changed_pairs {
        let deadline = now + Duration::from_secs(hooks[hook_idx].debounce_secs);
        pending
            .entry((uuid, hook_idx))
            .and_modify(|p| {
                if !p.is_explicit_save {
                    p.deadline = deadline;
                }
                p.saw_remote |= saw_remote;
            })
            .or_insert_with(|| PendingNote::new(deadline, saw_remote, false));
    }
}

#[allow(clippy::too_many_arguments)]
pub(super) fn process_ready_note(
    peer: &LocalNotes,
    store: &CheckpointStore,
    catalog: &HookSearchCatalog,
    group_id: Uuid,
    group_name: Option<String>,
    markdown_dir: &Path,
    local_endpoint: EndpointId,
    note_uuid: Uuid,
    saw_remote: bool,
    emit_note_saved: bool,
    compute_attachment_kinds: bool,
    recorded_plugin_props: Option<&RecordedPluginPropChange>,
    known_notes: &mut HashMap<Uuid, KnownNoteState>,
) -> Result<Option<NoteEventContext>> {
    let files = &catalog.files;
    let catalog_path = match files.winning_claim_for(note_uuid) {
        Some(winner) if winner.document == note_uuid => Some(winner.path.as_str().to_owned()),
        Some(_) => {
            // A live losing claim is neither an update to the winning note nor a deletion.
            known_notes.remove(&note_uuid);
            return Ok(None);
        }
        None => None,
    };

    let Some(path) = catalog_path else {
        let Some(prev) = known_notes.remove(&note_uuid) else {
            return Ok(None);
        };
        let logical_path = prev
            .catalog_mappings
            .first()
            .map(|path| path.logical_path.clone());
        let archived_by_ancestor = logical_path
            .as_deref()
            .map(LogicalPath::parse)
            .transpose()?
            .is_some_and(|path| files.logical_archive_ancestor(&path).is_some());
        let mut ctx = build_note_context(
            peer,
            store,
            files,
            group_id,
            group_name,
            markdown_dir,
            local_endpoint,
            Some(note_uuid),
            prev.path,
            logical_path,
            HookEvent::NoteDeleted,
            !saw_remote,
            None,
        )?;
        ctx.is_local_device = !saw_remote;
        ctx.frontmatter = prev.frontmatter;
        ctx.note_metadata = prev.note_metadata;
        ctx.archived_at_event = prev.archived || archived_by_ancestor;
        ctx.properties = prev.properties;
        ctx.unavailable_property_keys = prev.unavailable_property_keys;
        ctx.search_roster = prev.search_roster;
        ctx.presence = prev.presence;
        ctx.related_notes = prev.related_notes;
        ctx.catalog_mappings_at_deletion = Some(prev.catalog_mappings);
        ctx.diff = unified_line_diff(&prev.last_markdown, "");
        ctx.body = Some(prev.last_markdown);
        if compute_attachment_kinds {
            if let Some(prev_kinds) = prev.attachment_kinds {
                ctx.attachment_kinds = prev_kinds;
            } else {
                catalog.populate_attachment_kinds(store, &mut ctx);
            }
        }
        return Ok(Some(ctx));
    };

    let room = format!("note/{note_uuid}");
    if !store.contains(&room)? {
        return Ok(None);
    }

    let current_doc = store.load(&room)?.document;
    let current_last_saved_ms = note_last_saved_ms(&current_doc);
    let current_version = current_doc.oplog_vv();
    let plugin_room = notes_peer::plugins::note_data::plugin_data_room(note_uuid);
    let current_plugin_version = resolve_current_plugin_version(store, &plugin_room)?;
    let event = if emit_note_saved {
        HookEvent::NoteSaved
    } else if known_notes.contains_key(&note_uuid) {
        HookEvent::NoteUpdated
    } else {
        HookEvent::NoteCreated
    };

    let mut ctx = build_note_context(
        peer,
        store,
        files,
        group_id,
        group_name,
        markdown_dir,
        local_endpoint,
        Some(note_uuid),
        path.clone(),
        catalog.logical_path(&path),
        event,
        !saw_remote,
        Some(&current_doc),
    )?;
    if compute_attachment_kinds {
        catalog.populate_attachment_kinds(store, &mut ctx);
    }
    ctx.archived_at_event = files.is_archived(&WorkspacePath::parse(&path)?);

    let new_sha = ctx.content_sha256.clone().unwrap_or_default();
    let (
        body_changed,
        path_changed,
        props_changed,
        attachment_kinds_changed,
        explicit_save,
        note_advanced,
        plugin_advanced,
        prev_version,
        prev_plugin_version,
    ) = if let Some(prev) = known_notes.get(&note_uuid) {
        let body_changed = prev.content_sha256 != new_sha;
        let path_changed = prev.path != path;
        let props_changed = prev.frontmatter != ctx.frontmatter;
        let attachment_kinds_changed = compute_attachment_kinds
            && match prev.attachment_kinds.as_deref() {
                Some(prev_kinds) => prev_kinds != ctx.attachment_kinds.as_slice(),
                None => !ctx.attachment_kinds.is_empty(),
            };
        let explicit_save =
            emit_note_saved && last_saved_advanced(current_last_saved_ms, prev.last_saved_ms);
        let note_advanced = prev.last_version != current_version;
        let plugin_advanced = props_changed
            && (recorded_plugin_props.is_some()
                || prev.last_plugin_version != current_plugin_version);
        (
            body_changed,
            path_changed,
            props_changed,
            attachment_kinds_changed,
            explicit_save,
            note_advanced,
            plugin_advanced,
            Some(prev.last_version.clone()),
            prev.last_plugin_version.clone(),
        )
    } else {
        (
            true,
            true,
            true,
            false,
            emit_note_saved,
            true,
            false,
            None,
            None,
        )
    };

    if let Some(prev) = known_notes.get_mut(&note_uuid)
        && !body_changed
        && !path_changed
        && !props_changed
        && !attachment_kinds_changed
        && !explicit_save
    {
        prev.last_version = current_version;
        prev.archived = ctx.archived_at_event;
        prev.last_plugin_version = current_plugin_version;
        prev.attachment_kinds = compute_attachment_kinds.then(|| ctx.attachment_kinds.clone());
        return Ok(None);
    }

    let current_plugin_doc = if plugin_advanced && recorded_plugin_props.is_none() {
        load_plugin_room_doc(store, note_uuid)?
    } else {
        None
    };

    if !note_advanced && plugin_advanced {
        if let Some(recorded) = recorded_plugin_props {
            if let Some(attr) = recorded.attribution.as_ref() {
                ctx.timestamp_ms = if attr.timestamp_ms > 0 {
                    attr.timestamp_ms
                } else {
                    now_epoch_ms()
                };
                ctx.author_id = attr.author_id.clone();
                ctx.author_name = attr.author_name.clone();
                ctx.agent_session_id = attr.agent_session_id.clone();
                ctx.is_local_device = !saw_remote && attr.is_local_device;
            } else {
                ctx.timestamp_ms = now_epoch_ms();
                ctx.author_id = None;
                ctx.author_name = None;
                ctx.agent_session_id = None;
                ctx.is_local_device = !saw_remote;
            }
            if recorded.is_agent_author {
                ctx.edit_origin = EditOrigin::CliAgent;
            }
            if (ctx.agent_session_id.is_some() || ctx.edit_origin == EditOrigin::CliAgent)
                && recorded.has_non_agent
            {
                ctx.agent_session_id = None;
                if ctx.edit_origin == EditOrigin::CliAgent {
                    ctx.edit_origin = EditOrigin::Unknown;
                }
            }
        } else if let Some(plugin_doc) = current_plugin_doc.as_ref() {
            let projection = peer.property_read_context(store)?;
            if let Some(attr) = latest_commit_attribution(
                plugin_doc,
                store.author(),
                local_endpoint,
                projection.people(),
            ) {
                ctx.timestamp_ms = if attr.timestamp_ms > 0 {
                    attr.timestamp_ms
                } else {
                    now_epoch_ms()
                };
                ctx.author_id = attr.author_id;
                ctx.author_name = attr.author_name;
                ctx.agent_session_id = attr.agent_session_id;
                ctx.is_local_device = !saw_remote && attr.is_local_device;
            } else {
                ctx.timestamp_ms = now_epoch_ms();
                ctx.author_id = None;
                ctx.author_name = None;
                ctx.agent_session_id = None;
                ctx.is_local_device = !saw_remote;
            }
            let is_plugin_agent = projection
                .people()
                .zip(ctx.author_id.as_deref())
                .is_some_and(|(roster, id)| roster.is_agent_npub(id));
            if is_plugin_agent {
                ctx.edit_origin = EditOrigin::CliAgent;
            }
            if (ctx.agent_session_id.is_some() || ctx.edit_origin == EditOrigin::CliAgent)
                && has_non_agent_change_since(
                    plugin_doc,
                    prev_plugin_version.as_ref(),
                    projection.people(),
                )
            {
                ctx.agent_session_id = None;
                if ctx.edit_origin == EditOrigin::CliAgent {
                    ctx.edit_origin = EditOrigin::Unknown;
                }
            }
        }
        ctx.added_lines = 0;
        ctx.removed_lines = 0;
        ctx.diff = None;
    } else if !note_advanced
        && (props_changed || attachment_kinds_changed)
        && !body_changed
        && !path_changed
        && !explicit_save
    {
        // Resolved properties or linked attachments changed outside the note room.
        ctx.timestamp_ms = now_epoch_ms();
        ctx.author_id = None;
        ctx.author_name = None;
        ctx.agent_session_id = None;
        ctx.is_local_device = !saw_remote;
        ctx.added_lines = 0;
        ctx.removed_lines = 0;
        ctx.diff = None;
    } else {
        // If any commit in either changed room since the hook's last known version came from a
        // human, do not let a trailing agent edit inside the same debounce window suppress it.
        let projection = peer.property_read_context(store)?;
        let human_in_note =
            has_non_agent_change_since(&current_doc, prev_version.as_ref(), projection.people());
        let human_in_plugin = plugin_advanced
            && match recorded_plugin_props {
                Some(recorded) => recorded.has_non_agent,
                None => current_plugin_doc.as_ref().is_some_and(|pd| {
                    has_non_agent_change_since(
                        pd,
                        prev_plugin_version.as_ref(),
                        projection.people(),
                    )
                }),
            };
        if (ctx.agent_session_id.is_some() || ctx.edit_origin == EditOrigin::CliAgent)
            && (human_in_note || human_in_plugin)
        {
            ctx.agent_session_id = None;
            if ctx.edit_origin == EditOrigin::CliAgent {
                ctx.edit_origin = EditOrigin::Unknown;
            }
        }
        ctx.is_local_device = !saw_remote;
        if emit_note_saved && let Some(ts) = current_last_saved_ms {
            ctx.timestamp_ms = ts;
        }
        ctx.diff = if ctx.event == HookEvent::NoteCreated {
            None
        } else if let Some(prev) = known_notes.get(&note_uuid) {
            unified_line_diff(
                prev.last_markdown.as_str(),
                ctx.body.as_deref().unwrap_or(""),
            )
        } else {
            None
        };
    }

    known_notes.insert(
        note_uuid,
        KnownNoteState {
            path,
            content_sha256: new_sha,
            frontmatter: ctx.frontmatter.clone(),
            note_metadata: ctx.note_metadata.clone(),
            properties: ctx.properties.clone(),
            unavailable_property_keys: ctx.unavailable_property_keys.clone(),
            search_roster: Arc::clone(&ctx.search_roster),
            presence: ctx.presence.clone(),
            catalog_mappings: capture_event_mappings(files, &ctx.path, &ctx.related_notes)?,
            related_notes: ctx.related_notes.clone(),
            last_markdown: ctx.body.clone().unwrap_or_default(),
            last_saved_ms: current_last_saved_ms,
            last_version: current_version,
            archived: ctx.archived_at_event,
            last_plugin_version: current_plugin_version,
            attachment_kinds: compute_attachment_kinds.then(|| ctx.attachment_kinds.clone()),
        },
    );
    Ok(Some(ctx))
}
