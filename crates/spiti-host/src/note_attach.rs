use std::{path::PathBuf, sync::Arc};

use anyhow::{Result, bail, ensure};
use notes_peer::{
    LocalNotes,
    link_rewrite::{image_insertion_offset, relative_posix_path},
    logical_path::format_markdown_destination,
    workspace_ops,
    workspace_path::AssetPath,
};
use serde::Serialize;
use uuid::Uuid;

use crate::{
    cli_path::{missing_note_error, resolve_existing_with_hint},
    cli_session::EditSession,
    note_edit::{
        StagedNote, commit_staged_notes, publish_presence, read_existing_note, resolve_actor,
    },
    workspace_peer::FolderWorkspace,
};

#[derive(Debug, Clone, Serialize)]
pub struct AttachResponse {
    pub path: String,
    pub asset_path: String,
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
    let filename = format!(
        "{}.{extension}",
        notes_peer::workspace_path::slugify_label(&alt)
    );
    let tmp = TempBytesFile::write(&bytes, extension)?;

    let _guard = edit_lock.lock().await;
    let (display_path, storage_str, asset_path_str) =
        workspace.with_checkpoint(|store, files| {
            let actor = resolve_actor(store, session)?;
            let resolver = crate::cli_path::load_path_resolver(store)?;
            let (logical, existing, hint) = resolve_existing_with_hint(path, &resolver)?;
            let Some(note_storage) = existing else {
                bail!("{}", missing_note_error(&logical, hint.as_ref()));
            };
            let companion_dir = resolver.companion_dir_for_storage(&note_storage);
            let hash_hex = blake3::hash(&bytes).to_hex().to_string();
            let existing_pairs: Vec<(String, String)> =
                if store.contains(notes_peer::workspace::ASSETS_ROOM)? {
                    let catalog = notes_peer::workspace::AssetsCatalog::load(
                        &store.load(notes_peer::workspace::ASSETS_ROOM)?.document,
                    )?;
                    catalog
                        .entries()
                        .map(|entry| (entry.path.as_str().to_owned(), entry.blake3_hex()))
                        .collect()
                } else {
                    Vec::new()
                };
            let asset_path =
                AssetPath::propose_in_dir(&companion_dir, &filename, &existing_pairs, &hash_hex)?;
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
            let display_path = resolver
                .logical_for_storage(&note_storage)
                .as_str()
                .to_owned();
            commit_staged_notes(
                store,
                files,
                vec![StagedNote {
                    path: note_storage.clone(),
                    display_path: display_path.clone(),
                    original: Some(read_existing_note(store, &note_storage)?.unwrap_or_default()),
                    next: Some(updated),
                }],
                &actor,
            )?;
            Ok((
                display_path,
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
