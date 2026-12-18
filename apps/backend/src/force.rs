use std::collections::BTreeSet;
use std::fmt;

use anyhow::{Result, bail};
use serde::{Deserialize, Serialize};

/// Explicit, scoped safety overrides for `--force <option>` and JSON `"force": [...]`.
///
/// Bare `--force` is intentionally unsupported so callers must state exactly which safety guard
/// they are overriding.
#[derive(Clone, Copy, Debug, Eq, PartialEq, Ord, PartialOrd, Hash, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum ForceOption {
    /// Allow creating a note whose logical path ends in `.md` (stored as `<path>.md` on disk,
    /// e.g. `/projects/workout.md` -> `projects/workout.md.md`).
    AcceptMdExtension,
    /// Allow whole-note overwrite or delete without a prior `spiti read` in this session.
    SkipReadCheck,
    /// Allow writing internal links whose targets do not currently exist in the workspace.
    AllowBrokenLinks,
    /// Run `spiti hook test` even when the hook's group, path, or search filter does not match.
    IgnoreHookFilter,
}

impl<'de> Deserialize<'de> for ForceOption {
    fn deserialize<D>(deserializer: D) -> std::result::Result<Self, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        let raw = String::deserialize(deserializer)?;
        Self::parse(&raw).map_err(serde::de::Error::custom)
    }
}

impl ForceOption {
    pub const ALL: &'static [Self] = &[
        Self::AcceptMdExtension,
        Self::SkipReadCheck,
        Self::AllowBrokenLinks,
        Self::IgnoreHookFilter,
    ];

    pub const fn as_str(self) -> &'static str {
        match self {
            Self::AcceptMdExtension => "accept-md-extension",
            Self::SkipReadCheck => "skip-read-check",
            Self::AllowBrokenLinks => "allow-broken-links",
            Self::IgnoreHookFilter => "ignore-hook-filter",
        }
    }

    pub const fn description(self) -> &'static str {
        match self {
            Self::AcceptMdExtension => {
                "Allow creating a note whose logical path ends in .md (stored on disk as <path>.md, e.g. /projects/workout.md -> projects/workout.md.md)."
            }
            Self::SkipReadCheck => {
                "Allow whole-note overwrite or delete without a prior `spiti read` in this session."
            }
            Self::AllowBrokenLinks => {
                "Allow writing internal links whose targets do not exist in the workspace."
            }
            Self::IgnoreHookFilter => {
                "Run `spiti hook test` even when the hook's filter does not match."
            }
        }
    }

    pub fn parse(raw: &str) -> Result<Self> {
        let trimmed = raw.trim();
        match trimmed.to_ascii_lowercase().as_str() {
            "accept-md-extension" => Ok(Self::AcceptMdExtension),
            "skip-read-check" => Ok(Self::SkipReadCheck),
            "allow-broken-links" => Ok(Self::AllowBrokenLinks),
            "ignore-hook-filter" => Ok(Self::IgnoreHookFilter),
            _ => bail!(
                "unknown --force option \"{trimmed}\" (valid: accept-md-extension, skip-read-check, allow-broken-links, ignore-hook-filter)"
            ),
        }
    }
}

impl fmt::Display for ForceOption {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct ForceFlags {
    options: BTreeSet<ForceOption>,
}

impl ForceFlags {
    pub fn from_slice(options: &[ForceOption]) -> Self {
        Self {
            options: options.iter().copied().collect(),
        }
    }

    pub fn has(&self, option: ForceOption) -> bool {
        self.options.contains(&option)
    }

    pub fn extend(&mut self, options: impl IntoIterator<Item = ForceOption>) {
        self.options.extend(options);
    }

    pub fn union(&self, extra: &[ForceOption]) -> Self {
        let mut combined = self.clone();
        combined.extend(extra.iter().copied());
        combined
    }

    pub fn to_vec(&self) -> Vec<ForceOption> {
        self.options.iter().copied().collect()
    }
}
