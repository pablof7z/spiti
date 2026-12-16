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

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct WorkspacePath(String);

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
        let normalized: String = scope.nfc().collect();
        let trimmed = normalized.trim().trim_matches('/');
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

    pub fn as_str(&self) -> &str {
        &self.0
    }

    pub fn comparison_key(&self) -> String {
        self.0.as_str().case_fold().nfc().collect()
    }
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
