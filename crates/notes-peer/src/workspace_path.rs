use std::collections::HashSet;

use anyhow::{Result, ensure};
use unicode_casefold::UnicodeCaseFold;
use unicode_normalization::{UnicodeNormalization, is_nfc};
use uuid::Uuid;

/// Diacritic-folding slugifier matching iOS `WorkspacePath.proposeChildPath`.
pub fn slugify_label(label: &str) -> String {
    let mut out = String::new();
    let mut last_dash = true;
    for ch in label.nfd() {
        if ch.is_ascii_alphanumeric() {
            out.push(ch.to_ascii_lowercase());
            last_dash = false;
        } else if ch.is_ascii_whitespace() || ch == '-' || ch == '_' || ch == '/' {
            if !last_dash && !out.is_empty() {
                out.push('-');
                last_dash = true;
            }
        } else if !unicode_normalization::char::is_combining_mark(ch)
            && !ch.is_alphanumeric()
            && !last_dash
            && !out.is_empty()
        {
            out.push('-');
            last_dash = true;
        }
    }
    let trimmed = out.trim_matches('-');
    let capped = if trimmed.len() > 120 {
        trimmed[..120].trim_matches('-')
    } else {
        trimmed
    };
    if capped.is_empty() {
        "note".to_owned()
    } else {
        capped.to_owned()
    }
}

const MAX_PATH_BYTES: usize = 1024;
const MAX_COMPONENT_BYTES: usize = 240;

pub const SETTINGS_FILE_NAME: &str = ".settings.json";

#[derive(Clone, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub struct WorkspacePath(String);

#[derive(Clone, Copy, Debug, Eq, PartialEq, Hash)]
pub enum AttachmentKind {
    Image,
    Audio,
    File,
}

impl AttachmentKind {
    pub fn from_path(path: &str) -> Self {
        let leaf = path.rsplit_once('/').map_or(path, |(_, l)| l);
        let Some((_, ext)) = leaf.rsplit_once('.') else {
            return Self::File;
        };
        match ext.to_ascii_lowercase().as_str() {
            "jpg" | "jpeg" | "png" | "webp" | "heic" | "heif" | "gif" => Self::Image,
            "m4a" | "mp3" | "wav" | "aac" | "ogg" | "opus" | "caf" | "flac" => Self::Audio,
            _ => Self::File,
        }
    }

    pub fn is_image(self) -> bool {
        matches!(self, Self::Image)
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct AssetPath(String);

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct SettingsPath(String);

impl WorkspacePath {
    pub fn parse(path: &str) -> Result<Self> {
        validate_portable_path(path)?;
        ensure!(
            path.rsplit_once('.')
                .is_some_and(|(_, ext)| ext.eq_ignore_ascii_case("md")),
            "workspace path must name a Markdown file"
        );
        Ok(Self(path.to_owned()))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }

    pub fn comparison_key(&self) -> String {
        self.0.as_str().case_fold().nfc().collect()
    }

    pub fn parse_normalized(path: &str) -> Result<Self> {
        let normalized: String = path.trim().trim_start_matches('/').nfc().collect();
        Self::parse(&normalized)
    }

    pub fn is_readme(&self) -> bool {
        let leaf = self.0.rsplit_once('/').map_or(self.0.as_str(), |(_, l)| l);
        leaf.eq_ignore_ascii_case("README.md")
    }

    pub fn parent_dir(&self) -> &str {
        self.0.rsplit_once('/').map_or("", |(dir, _)| dir)
    }

    pub fn readme_for_dir(dir: &str) -> Result<Self> {
        let normalized: String = dir.trim().trim_matches('/').nfc().collect();
        if normalized.is_empty() {
            Self::parse("README.md")
        } else {
            Self::parse(&format!("{normalized}/README.md"))
        }
    }

    /// Formats this storage path for CLI outputs so the on-disk `README.md` convention stays hidden:
    /// - `README.md` -> `"/"`
    /// - `projects/spiti/README.md` -> `"projects/spiti"`
    /// - `projects/spiti/ideas/hooks.md` -> `"projects/spiti/ideas/hooks.md"`
    pub fn cli_display_path(&self) -> String {
        if self.is_readme() {
            let dir = self.parent_dir();
            if dir.is_empty() {
                "/".to_owned()
            } else {
                dir.to_owned()
            }
        } else {
            self.0.clone()
        }
    }

    pub fn companion_dir(&self) -> String {
        let (directory, leaf) = self.0.rsplit_once('/').unwrap_or(("", self.as_str()));
        let mut prefix = directory.to_owned();
        if !self.is_readme() {
            if !prefix.is_empty() {
                prefix.push('/');
            }
            prefix.push_str(leaf.rsplit_once('.').expect("validated extension").0);
        }
        prefix
    }

    pub fn propose_child_path(
        &self,
        label: &str,
        existing_comparison_keys: &HashSet<String>,
    ) -> Result<Self> {
        Self::propose_child_path_in_dir(&self.companion_dir(), label, existing_comparison_keys)
    }

    pub fn propose_child_path_in_dir(
        companion_dir: &str,
        label: &str,
        existing_comparison_keys: &HashSet<String>,
    ) -> Result<Self> {
        let slug = slugify_label(label);
        let base_dir = if companion_dir.is_empty() {
            String::new()
        } else {
            format!("{companion_dir}/")
        };
        let first = Self::parse(&format!("{base_dir}{slug}.md"))?;
        if !existing_comparison_keys.contains(&first.comparison_key()) {
            return Ok(first);
        }
        for n in 2..=10_000 {
            let candidate = Self::parse(&format!("{base_dir}{slug}-{n}.md"))?;
            if !existing_comparison_keys.contains(&candidate.comparison_key()) {
                return Ok(candidate);
            }
        }
        anyhow::bail!("could not allocate unique child path for {label:?}")
    }

    pub fn child(&self, label: &str, id: Uuid) -> Result<Self> {
        let (directory, leaf) = self.0.rsplit_once('/').unwrap_or(("", self.as_str()));
        let mut prefix = directory.to_owned();
        if !leaf.eq_ignore_ascii_case("README.md") {
            if !prefix.is_empty() {
                prefix.push('/');
            }
            prefix.push_str(leaf.rsplit_once('.').expect("validated extension").0);
        }
        if !prefix.is_empty() {
            prefix.push('/');
        }
        let slug = label
            .split(|c: char| !c.is_ascii_alphanumeric())
            .filter(|part| !part.is_empty())
            .collect::<Vec<_>>()
            .join("-")
            .to_ascii_lowercase();
        let slug = slug
            .get(..slug.len().min(120))
            .unwrap_or_default()
            .trim_matches('-');
        let slug = if slug.is_empty() { "note" } else { slug };
        Self::parse(&format!("{prefix}{slug}-{}.md", id.simple()))
    }
}

impl AssetPath {
    pub fn parse(path: &str) -> Result<Self> {
        validate_portable_path(path)?;
        ensure!(
            !path
                .rsplit_once('.')
                .is_some_and(|(_, ext)| ext.eq_ignore_ascii_case("md")),
            "asset path must not name a Markdown file"
        );
        Ok(Self(path.to_owned()))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }

    pub fn comparison_key(&self) -> String {
        self.0.as_str().case_fold().nfc().collect()
    }

    pub fn parent_dir(&self) -> &str {
        self.0.rsplit_once('/').map_or("", |(dir, _)| dir)
    }

    pub fn file_name(&self) -> &str {
        self.0.rsplit_once('/').map_or(self.0.as_str(), |(_, l)| l)
    }

    pub fn kind(&self) -> AttachmentKind {
        AttachmentKind::from_path(&self.0)
    }

    /// Whether this asset lives at or below `prefix` in the logical namespace.
    /// Compares folded keys directly without round-tripping through `LogicalPath::parse`
    /// so 238-240 byte asset filenames remain valid.
    pub fn is_at_or_below(&self, prefix: &crate::logical_path::LogicalPath) -> bool {
        if prefix.is_root() {
            return true;
        }
        folded_path_is_at_or_below(&self.comparison_key(), &prefix.comparison_key())
    }

    /// Sanitizes an OS-supplied filename into a portable, NFC-normalized asset filename,
    /// preserving readable spaces/parentheses and extension. Rejects `.md` files.
    pub fn sanitize_filename(raw: &str) -> Option<String> {
        let leaf = raw.rsplit(['/', '\\']).next().unwrap_or(raw).trim();
        let nfc: String = leaf.nfc().collect();
        let mut cleaned = String::with_capacity(nfc.len());
        for ch in nfc.chars() {
            if ch.is_control() || r#"\<>:"|?*"#.contains(ch) {
                cleaned.push('-');
            } else {
                cleaned.push(ch);
            }
        }
        let trimmed = cleaned.trim_start_matches('.').trim_end_matches(['.', ' ']);
        if trimmed.is_empty() {
            return None;
        }

        let (raw_stem, raw_ext) = match trimmed.rsplit_once('.') {
            Some((s, e)) if !s.is_empty() && !e.is_empty() => {
                (s.trim_end_matches(['.', ' ']), Some(e))
            }
            _ => (trimmed, None),
        };
        if raw_ext.is_some_and(|e| e.eq_ignore_ascii_case("md")) {
            return None;
        }
        let mut stem = if raw_stem.is_empty() {
            "attachment".to_owned()
        } else {
            raw_stem.to_owned()
        };
        if reserved_device_name(&stem) {
            stem.push_str("-file");
        }

        let ext_suffix = raw_ext.map(|e| format!(".{e}")).unwrap_or_default();
        let max_stem_bytes = MAX_COMPONENT_BYTES.saturating_sub(ext_suffix.len());
        if stem.len() > max_stem_bytes {
            let mut end = max_stem_bytes;
            while end > 0 && !stem.is_char_boundary(end) {
                end -= 1;
            }
            stem.truncate(end);
            stem = stem.trim_end_matches(['.', ' ']).to_owned();
            if stem.is_empty() {
                stem = "attachment".to_owned();
            }
        }

        let candidate = format!("{stem}{ext_suffix}");
        if validate_portable_path(&candidate).is_ok() {
            Some(candidate)
        } else {
            None
        }
    }

    /// Proposes a companion-directory asset path for `original_filename`, reusing an existing
    /// path when `(path, blake3_hash)` matches and disambiguating (`-2`, `-3`, ...) only on
    /// byte-different collisions.
    pub fn propose_in_dir(
        companion_dir: &str,
        original_filename: &str,
        existing: &[(String, String)],
        new_blake3_hash: &str,
    ) -> Result<Self> {
        let dir_nfc: String = companion_dir.trim().trim_matches('/').nfc().collect();
        let filename = Self::sanitize_filename(original_filename)
            .ok_or_else(|| anyhow::anyhow!("invalid or unsupported attachment filename"))?;

        let (stem, ext_suffix) = match filename.rsplit_once('.') {
            Some((s, e)) if !s.is_empty() && !e.is_empty() => (s.to_owned(), format!(".{e}")),
            _ => (filename.clone(), String::new()),
        };

        let existing_by_key: std::collections::HashMap<String, (String, String)> = existing
            .iter()
            .map(|(p, h)| {
                let key: String = p.as_str().case_fold().nfc().collect();
                (key, (p.clone(), h.to_ascii_lowercase()))
            })
            .collect();
        let target_hash = new_blake3_hash.to_ascii_lowercase();

        let make_candidate = |name: String| -> Result<Self> {
            let full = if dir_nfc.is_empty() {
                name
            } else {
                format!("{dir_nfc}/{name}")
            };
            Self::parse(&full)
        };

        let first = make_candidate(filename)?;
        match existing_by_key.get(&first.comparison_key()) {
            None => return Ok(first),
            Some((existing_path, existing_hash))
                if !target_hash.is_empty() && *existing_hash == target_hash =>
            {
                return Self::parse(existing_path);
            }
            Some(_) => {}
        }

        for n in 2..=10_000 {
            let suffix = format!("-{n}{ext_suffix}");
            let max_stem = MAX_COMPONENT_BYTES.saturating_sub(suffix.len());
            let mut base = stem.clone();
            if base.len() > max_stem {
                let mut end = max_stem;
                while end > 0 && !base.is_char_boundary(end) {
                    end -= 1;
                }
                base.truncate(end);
                base = base.trim_end_matches(['.', ' ']).to_owned();
            }
            let candidate = make_candidate(format!("{base}{suffix}"))?;
            match existing_by_key.get(&candidate.comparison_key()) {
                None => return Ok(candidate),
                Some((existing_path, existing_hash))
                    if !target_hash.is_empty() && *existing_hash == target_hash =>
                {
                    return Self::parse(existing_path);
                }
                Some(_) => {}
            }
        }
        anyhow::bail!("could not allocate unique asset path for {original_filename:?}")
    }
}

impl SettingsPath {
    pub fn parse(path: &str) -> Result<Self> {
        ensure!(
            path.len() <= MAX_PATH_BYTES && is_nfc(path),
            "settings path is not a portable Unicode path"
        );
        if path == SETTINGS_FILE_NAME {
            return Ok(Self(path.to_owned()));
        }
        let Some(dir) = path.strip_suffix(&format!("/{SETTINGS_FILE_NAME}")) else {
            anyhow::bail!("settings path must end with .settings.json");
        };
        ensure!(!dir.is_empty(), "settings directory must not be empty");
        validate_portable_path(dir)?;
        Ok(Self(path.to_owned()))
    }

    pub fn from_scope_path(scope: &str) -> Result<Self> {
        Self::from_exact_scope_path(scope.trim())
    }

    /// Converts a scope from the workspace catalog without trimming filename whitespace.
    pub(crate) fn from_exact_scope_path(scope: &str) -> Result<Self> {
        let normalized: String = scope.nfc().collect();
        let trimmed = normalized.trim_matches('/');
        if trimmed.is_empty() {
            return Self::parse(SETTINGS_FILE_NAME);
        }
        Self::parse(&format!("{trimmed}/{SETTINGS_FILE_NAME}"))
    }

    pub fn scope_path(&self) -> String {
        if self.0 == SETTINGS_FILE_NAME {
            return "/".to_owned();
        }
        let dir = self
            .0
            .strip_suffix(&format!("/{SETTINGS_FILE_NAME}"))
            .unwrap_or(&self.0);
        format!("/{dir}")
    }

    pub(crate) fn scope_comparison_key(&self) -> String {
        self.scope_path().case_fold().nfc().collect()
    }

    pub fn contains_note(&self, note: &WorkspacePath) -> bool {
        let scope_key = self.scope_comparison_key();
        if scope_key == "/" {
            return true;
        }
        let fold_scope = |dir: &str| -> String {
            let trimmed = dir.trim_matches('/');
            if trimmed.is_empty() {
                "/".to_owned()
            } else {
                let folded: String = trimmed.case_fold().nfc().collect();
                format!("/{folded}")
            }
        };
        let parent_key = fold_scope(note.parent_dir());
        if parent_key == scope_key
            || parent_key
                .strip_prefix(&scope_key)
                .is_some_and(|rest| rest.starts_with('/'))
        {
            return true;
        }
        let companion_key = fold_scope(&note.companion_dir());
        companion_key == scope_key
            || companion_key
                .strip_prefix(&scope_key)
                .is_some_and(|rest| rest.starts_with('/'))
    }

    pub fn remap_scope_prefix(&self, src: &Self, dst: &Self) -> Option<Self> {
        let self_key = self.scope_comparison_key();
        let src_key = src.scope_comparison_key();
        if self_key == src_key {
            return Some(dst.clone());
        }
        let self_scope = self.scope_path();
        let src_scope = src.scope_path();
        let self_segments: Vec<&str> = self_scope.split('/').filter(|s| !s.is_empty()).collect();
        let src_segments: Vec<&str> = src_scope.split('/').filter(|s| !s.is_empty()).collect();
        if src_segments.is_empty() || self_segments.len() <= src_segments.len() {
            return None;
        }
        let prefix_matches = self_segments.iter().zip(src_segments.iter()).all(|(a, b)| {
            let a_fold: String = a.case_fold().nfc().collect();
            let b_fold: String = b.case_fold().nfc().collect();
            a_fold == b_fold
        });
        if !prefix_matches {
            return None;
        }
        let dst_scope = dst.scope_path();
        let suffix = self_segments[src_segments.len()..].join("/");
        let combined = if dst_scope == "/" {
            format!("/{suffix}")
        } else {
            format!("{dst_scope}/{suffix}")
        };
        Self::from_exact_scope_path(&combined).ok()
    }

    /// Whether this settings file applies at or below `prefix` in the logical namespace.
    /// Root `.settings.json` has scope `"/"` and matches only `prefix.is_root()`.
    pub fn is_at_or_below(&self, prefix: &crate::logical_path::LogicalPath) -> bool {
        if prefix.is_root() {
            return true;
        }
        folded_path_is_at_or_below(&self.scope_comparison_key(), &prefix.comparison_key())
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }

    pub fn comparison_key(&self) -> String {
        self.0.as_str().case_fold().nfc().collect()
    }
}

/// Shared folded-slash containment check over Unicode case-folded NFC keys.
/// Leading slashes are optional on both inputs so `LogicalPath` (`"/a/b"`),
/// `AssetPath` (`"a/b"`), and `SettingsPath::scope_comparison_key()` (`"/"` or `"/a"`)
/// share one boundary-safe prefix rule without exposing key formats outside the path layer.
pub(crate) fn folded_path_is_at_or_below(path_key: &str, ancestor_key: &str) -> bool {
    let path = path_key.strip_prefix('/').unwrap_or(path_key);
    let ancestor = ancestor_key.strip_prefix('/').unwrap_or(ancestor_key);
    if ancestor.is_empty() {
        return true;
    }
    path == ancestor
        || path
            .strip_prefix(ancestor)
            .is_some_and(|rest| rest.starts_with('/'))
}

fn validate_portable_path(path: &str) -> Result<()> {
    ensure!(
        path.len() <= MAX_PATH_BYTES && is_nfc(path),
        "workspace path is not a portable Unicode path"
    );
    for component in path.split('/') {
        ensure!(
            !component.is_empty()
                && component.len() <= MAX_COMPONENT_BYTES
                && !component.starts_with('.')
                && !component.ends_with(['.', ' '])
                && !component.contains(|c: char| c.is_control() || r#"\<>:"|?*"#.contains(c))
                && !reserved_device_name(component),
            "workspace path contains an invalid component"
        );
    }
    Ok(())
}

fn reserved_device_name(component: &str) -> bool {
    let stem = component
        .split('.')
        .next()
        .unwrap_or_default()
        .to_ascii_uppercase();
    matches!(stem.as_str(), "CON" | "PRN" | "AUX" | "NUL")
        || stem
            .strip_prefix("COM")
            .or_else(|| stem.strip_prefix("LPT"))
            .is_some_and(|number| {
                matches!(
                    number,
                    "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" | "¹" | "²" | "³"
                )
            })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn readme_helpers_and_cli_display_path() {
        let root = WorkspacePath::parse("README.md").unwrap();
        assert!(root.is_readme());
        assert_eq!(root.parent_dir(), "");
        assert_eq!(root.cli_display_path(), "/");
        assert_eq!(WorkspacePath::readme_for_dir("").unwrap(), root);
        assert_eq!(WorkspacePath::readme_for_dir("/").unwrap(), root);

        let folder = WorkspacePath::parse("projects/spiti/README.md").unwrap();
        assert!(folder.is_readme());
        assert_eq!(folder.parent_dir(), "projects/spiti");
        assert_eq!(folder.cli_display_path(), "projects/spiti");
        assert_eq!(
            WorkspacePath::readme_for_dir("/projects/spiti/").unwrap(),
            folder
        );

        let regular =
            WorkspacePath::parse("projects/spiti/plans/cli-hide-readme-pages.md").unwrap();
        assert!(!regular.is_readme());
        assert_eq!(regular.parent_dir(), "projects/spiti/plans");
        assert_eq!(
            regular.cli_display_path(),
            "projects/spiti/plans/cli-hide-readme-pages.md"
        );
    }
}
