use anyhow::{Context, Result, bail};
use notes_peer::workspace_path::{AssetPath, WorkspacePath};

use crate::{link_rewrite::image_insertion_offset, outline::relative_posix_path};

use super::overlay::WorkspaceOverlay;

pub(super) struct PhotoAttachment {
    filename: String,
    pub bytes: Vec<u8>,
    alt: String,
}

impl PhotoAttachment {
    pub(super) fn new(bytes: Vec<u8>, alt: &str) -> Result<Self> {
        anyhow::ensure!(!bytes.is_empty(), "photo must not be empty");
        let extension = detect_image_extension(&bytes)?;
        let alt = alt.split_whitespace().collect::<Vec<_>>().join(" ");
        anyhow::ensure!(
            !alt.is_empty() && alt.len() <= 512,
            "provide 1–512 bytes of photo description"
        );
        // The note image codec recognizes single-line alt text without square brackets.
        let alt = alt.replace('[', "(").replace(']', ")");
        let slug = notes_peer::workspace_path::slugify_label(&alt);
        let filename = format!("{slug}.{extension}");
        Ok(Self {
            filename,
            bytes,
            alt,
        })
    }

    pub(super) fn append_to(
        &self,
        overlay: &mut WorkspaceOverlay,
        note: &WorkspacePath,
    ) -> Result<AssetPath> {
        let companion_dir = overlay.path_resolver().companion_dir_for_storage(note);
        let hash_hex = blake3::hash(&self.bytes).to_hex().to_string();
        let existing_pairs: Vec<(String, String)> = overlay
            .live_assets()
            .iter()
            .map(|(p, h)| (p.as_str().to_owned(), h.clone()))
            .collect();
        let asset_path =
            AssetPath::propose_in_dir(&companion_dir, &self.filename, &existing_pairs, &hash_hex)?;
        overlay.add_live_asset_if_missing(asset_path.clone(), hash_hex);

        let text = overlay
            .get_text(note)
            .context("attachment note is missing")?;
        let relative = relative_posix_path(note.as_str(), asset_path.as_str());
        let formatted_dest = notes_peer::logical_path::format_markdown_destination(&relative);
        if let Some(offset) = image_insertion_offset(text, &relative) {
            let (before, after) = text.split_at(offset);
            let updated = format!(
                "{}\n\n![{}]({formatted_dest})\n\n{after}",
                before.trim_end_matches(['\r', '\n']),
                self.alt,
            );
            overlay.set_text(
                note.clone(),
                updated.trim_end_matches('\n').to_owned() + "\n",
            );
        }
        Ok(asset_path)
    }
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
