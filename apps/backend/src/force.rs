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
    /// Run `spiti hooks test` even when the hook's group, path, or search filter does not match.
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
        Self::IgnoreHookFilter,
    ];

    pub const fn as_str(self) -> &'static str {
        match self {
            Self::AcceptMdExtension => "accept-md-extension",
            Self::SkipReadCheck => "skip-read-check",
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
            Self::IgnoreHookFilter => {
                "Run `spiti hooks test` even when the hook's filter does not match."
            }
        }
    }

    pub fn parse(raw: &str) -> Result<Self> {
        let trimmed = raw.trim();
        match trimmed.to_ascii_lowercase().as_str() {
            "accept-md-extension" => Ok(Self::AcceptMdExtension),
            "skip-read-check" => Ok(Self::SkipReadCheck),
            "ignore-hook-filter" => Ok(Self::IgnoreHookFilter),
            _ => bail!(
                "unknown --force option \"{trimmed}\". Run \"spiti --force-help\" to list all valid options."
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

pub fn parse_force_value(raw: &str) -> Result<Vec<ForceOption>> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.starts_with('-') {
        bail!(
            "--force requires an explicit option name (e.g. --force skip-read-check). Run \"spiti --force-help\" to list all force options."
        );
    }
    let mut parsed = Vec::new();
    for part in trimmed.split(',') {
        let token = part.trim();
        if token.is_empty() {
            bail!(
                "empty option in --force \"{raw}\". Run \"spiti --force-help\" to list all valid options."
            );
        }
        parsed.push(ForceOption::parse(token)?);
    }
    Ok(parsed)
}

/// Parses `--force <opt>` or `--force=<opt>` at `args[*idx]` and advances `*idx`.
/// Rejects bare `--force` with a hint pointing to `--force-help`.
pub fn consume_cli_force_arg(args: &[String], idx: &mut usize) -> Result<Vec<ForceOption>> {
    let arg = args[*idx].as_str();
    if let Some(val) = arg.strip_prefix("--force=") {
        let opts = parse_force_value(val)?;
        *idx += 1;
        return Ok(opts);
    }
    if arg == "--force" {
        let Some(next) = args.get(*idx + 1) else {
            bail!(
                "--force requires an explicit option name (e.g. --force skip-read-check). Run \"spiti --force-help\" to list all force options."
            );
        };
        let opts = parse_force_value(next)?;
        *idx += 2;
        return Ok(opts);
    }
    bail!("expected --force argument, got {arg:?}")
}

pub fn format_force_help() -> String {
    let mut out = String::from(
        "Available --force options (pass as --force <option>, repeatable or comma-separated, or JSON \"force\": [\"<option>\"]):\n\n",
    );
    for opt in ForceOption::ALL {
        out.push_str(&format!("  {:<22}{}\n", opt.as_str(), opt.description()));
    }
    out
}
