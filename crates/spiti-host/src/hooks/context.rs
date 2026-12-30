use std::{
    collections::{BTreeMap, HashMap, HashSet},
    path::Path,
    sync::Arc,
};

use anyhow::Result;
use iroh::EndpointId;
use notes_peer::{
    LocalNotes, checkpoint::CheckpointStore, history::extract_note_changes_with_limit,
    workspace_path::WorkspacePath,
};
use uuid::Uuid;

use crate::{
    change_attribution::{hook_frontmatter, now_epoch_ms},
    config::{HookEvent, slugify_group_name},
    search_engine::SearchRoster,
    note_edit::sha256_hex,
};

use super::{
    matcher::{EditOrigin, NoteEventContext, unified_line_diff},
    search::HookSearchCatalog,
};

/// Builds a `NoteEventContext` by inspecting a note directly from a `CheckpointStore`
/// (used by both the live watcher and `spiti hooks test`).
pub fn build_note_context_from_store(
    peer: &LocalNotes,
    store: &CheckpointStore,
    catalog: &HookSearchCatalog,
    group_id: Uuid,
    group_name: Option<String>,
    markdown_dir: &Path,
    local_endpoint: EndpointId,
    note_uuid: Uuid,
    path: String,
    event: HookEvent,
    fallback_is_local: bool,
) -> Result<NoteEventContext> {
    let logical_path = catalog.logical_path(&path);
    let room = format!("note/{note_uuid}");
    let checkpoint = if event == HookEvent::NoteDeleted || !store.contains(&room)? {
        None
    } else {
        Some(store.load(&room)?)
    };
    build_note_context(
        peer,
        store,
        &catalog.files,
        group_id,
        group_name,
        markdown_dir,
        local_endpoint,
        Some(note_uuid),
        path,
        logical_path,
        event,
        fallback_is_local,
        checkpoint.as_ref().map(|cp| &cp.document),
    )
}

#[allow(clippy::too_many_arguments)]
pub(super) fn build_note_context(
    peer: &LocalNotes,
    store: &CheckpointStore,
    files: &notes_peer::checkpoint::FileCatalog,
    group_id: Uuid,
    group_name: Option<String>,
    markdown_dir: &Path,
    local_endpoint: EndpointId,
    note_uuid: Option<Uuid>,
    path: String,
    logical_path: Option<String>,
    event: HookEvent,
    fallback_is_local: bool,
    document: Option<&loro::LoroDoc>,
) -> Result<NoteEventContext> {
    let projection = peer.property_read_context(store)?;
    let (roster, types, unavailable_property_keys) = peer.captured_query_context(&projection);
    let search_roster = Arc::new(SearchRoster::from_parts(roster, types));
    let group_slug = group_name
        .as_deref()
        .map(slugify_group_name)
        .filter(|s| !s.is_empty());
    let file_path = markdown_dir.join(&path);
    let note_id = note_uuid.map(|u| u.to_string());

    let Some((note_uuid, document)) = note_uuid.zip(document) else {
        return Ok(NoteEventContext {
            event,
            group_id,
            group_name,
            group_slug,
            note_id,
            path,
            logical_path,
            file_path,
            timestamp_ms: now_epoch_ms(),
            note_metadata: Default::default(),
            content_sha256: None,
            author_id: None,
            author_name: None,
            agent_session_id: None,
            is_local_device: fallback_is_local,
            edit_origin: EditOrigin::Unknown,
            added_lines: 0,
            removed_lines: 0,
            frontmatter: BTreeMap::new(),
            properties: HashMap::new(),
            unavailable_property_keys,
            search_roster,
            related_notes: Vec::new(),
            catalog_mappings_at_deletion: None,
            presence: None,
            attachment_kinds: Vec::new(),
            body: None,
            diff: None,
            archived_at_event: false,
        });
    };

    let text = document.get_text("content").to_string();
    let content_sha256 = Some(sha256_hex(&text));
    let room = format!("note/{note_uuid}");
    let (observed, note_metadata) =
        peer.project_note_properties(store, &projection, &room, &text, document)?;
    let frontmatter = hook_frontmatter(&observed.values);
    let linked_notes = capture_linked_query_notes(peer, store, files, &projection, &path, &text)?;

    let latest = extract_note_changes_with_limit(
        document,
        store.author(),
        local_endpoint,
        projection.people(),
        1,
    )?
    .pop();

    let (
        timestamp_ms,
        author_id,
        author_name,
        agent_session_id,
        is_local_device,
        added_lines,
        removed_lines,
        previous_markdown,
    ) = if let Some(change) = latest {
        (
            if change.timestamp_ms > 0 {
                change.timestamp_ms
            } else {
                now_epoch_ms()
            },
            change.author_id,
            change.author_name,
            change.agent_session_id,
            change.is_local_device,
            change.added_lines,
            change.removed_lines,
            change.previous_markdown,
        )
    } else {
        (
            now_epoch_ms(),
            None,
            None,
            None,
            fallback_is_local,
            0,
            0,
            None,
        )
    };
    let diff = previous_markdown
        .as_deref()
        .and_then(|prev| unified_line_diff(prev, &text));

    let presence = projection.note_presence(&room, &path);
    let is_agent_author = projection
        .people()
        .zip(author_id.as_deref())
        .is_some_and(|(roster, id)| roster.is_agent_npub(id));

    Ok(NoteEventContext {
        event,
        group_id,
        group_name,
        group_slug,
        note_id,
        path,
        logical_path,
        file_path,
        timestamp_ms,
        note_metadata,
        content_sha256,
        author_id,
        author_name,
        agent_session_id,
        is_local_device,
        edit_origin: if is_agent_author {
            EditOrigin::CliAgent
        } else {
            EditOrigin::Unknown
        },
        added_lines,
        removed_lines,
        frontmatter,
        properties: observed.values,
        unavailable_property_keys,
        search_roster,
        related_notes: linked_notes,
        catalog_mappings_at_deletion: None,
        presence,
        attachment_kinds: Vec::new(),
        body: Some(text),
        diff,
        archived_at_event: false,
    })
}

pub(super) fn capture_linked_query_notes(
    peer: &LocalNotes,
    store: &CheckpointStore,
    catalog: &notes_peer::checkpoint::FileCatalog,
    projection: &notes_peer::PropertyReadContext,
    parent_path: &str,
    markdown: &str,
) -> Result<Vec<notes_peer::SearchNote>> {
    let source = WorkspacePath::parse(parent_path)?;
    let mut seen = HashSet::from([source.comparison_key()]);
    let mut notes = Vec::new();
    for link in notes_peer::link_rewrite::extract_internal_links(markdown) {
        let Some(path) = catalog
            .resolver()
            .resolve_note_link(&link.target_path, &source)
        else {
            continue;
        };
        let Some(candidate) = catalog.exact(&path) else {
            continue;
        };
        if catalog.is_archived(&candidate.path) || !seen.insert(candidate.path.comparison_key()) {
            continue;
        }
        let checkpoint = store.load(&candidate.room)?;
        let document = &checkpoint.document;
        let markdown = document.get_text("content").to_string();
        let (properties, history) =
            peer.project_note_properties(store, projection, &candidate.room, &markdown, document)?;
        notes.push(notes_peer::SearchNote {
            path: candidate.path.as_str().to_owned(),
            markdown,
            properties: properties.values,
            created_at_ms: history.created_at_ms,
            updated_at_ms: history.updated_at_ms,
        });
    }
    Ok(notes)
}

pub(super) fn capture_event_mappings(
    catalog: &notes_peer::checkpoint::FileCatalog,
    source: &str,
    linked: &[notes_peer::SearchNote],
) -> Result<Vec<notes_peer::LogicalPathMapping>> {
    std::iter::once(source)
        .chain(linked.iter().map(|note| note.path.as_str()))
        .map(|path| {
            let path = WorkspacePath::parse(path)?;
            Ok(notes_peer::LogicalPathMapping::from_path(
                catalog.resolver(),
                &path,
            ))
        })
        .collect()
}

pub(super) fn live_assets_map(
    store: &CheckpointStore,
) -> HashMap<String, notes_peer::workspace_path::AssetPath> {
    store
        .contains(notes_peer::workspace::ASSETS_ROOM)
        .ok()
        .filter(|exists| *exists)
        .and_then(|_| store.load(notes_peer::workspace::ASSETS_ROOM).ok())
        .and_then(|cp| notes_peer::workspace_ops::live_assets_in_checkpoint(&cp).ok())
        .unwrap_or_default()
}

pub(super) fn note_attachment_kinds_with_assets(
    resolver: &notes_peer::logical_path::PathResolver,
    storage_path: &str,
    markdown: &str,
    live_assets: &HashMap<String, notes_peer::workspace_path::AssetPath>,
) -> Vec<notes_peer::workspace_path::AttachmentKind> {
    let Ok(source) = WorkspacePath::parse(storage_path) else {
        return Vec::new();
    };
    let mut kinds = Vec::new();
    for asset in notes_peer::link_rewrite::referenced_assets_in_body(
        markdown,
        &source,
        resolver,
        live_assets,
    ) {
        if !kinds.contains(&asset.kind) {
            kinds.push(asset.kind);
        }
    }
    kinds
}

pub(super) fn note_attachment_kinds(
    store: &CheckpointStore,
    resolver: &notes_peer::logical_path::PathResolver,
    storage_path: &str,
    markdown: &str,
) -> Vec<notes_peer::workspace_path::AttachmentKind> {
    let live_assets = live_assets_map(store);
    note_attachment_kinds_with_assets(resolver, storage_path, markdown, &live_assets)
}
