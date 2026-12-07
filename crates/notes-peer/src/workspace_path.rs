use anyhow::{Result, ensure};
use unicode_casefold::UnicodeCaseFold;
use unicode_normalization::{UnicodeNormalization, is_nfc};
use uuid::Uuid;

const MAX_PATH_BYTES: usize = 1024;
const MAX_COMPONENT_BYTES: usize = 240;

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct WorkspacePath(String);

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct AssetPath(String);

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
            path.rsplit_once('.').is_some_and(|(_, ext)| {
                matches!(
                    ext.to_ascii_lowercase().as_str(),
                    "jpg" | "jpeg" | "png" | "webp" | "heic"
                )
            }),
            "asset path must name a supported image file"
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
