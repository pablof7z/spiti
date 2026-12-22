use std::collections::HashMap;
use std::fmt;

use anyhow::{Context, Result, bail, ensure};
use unicode_casefold::UnicodeCaseFold;
use unicode_normalization::UnicodeNormalization;

use crate::workspace_path::{AssetPath, AttachmentKind, WorkspacePath};

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum WorkspaceLinkTarget {
    External(String),
    Attachment {
        path: AssetPath,
        kind: AttachmentKind,
    },
    Note(WorkspacePath),
}

/// Formats a relative Markdown destination, wrapping in `<...>` whenever it contains
/// whitespace or parentheses so CommonMark parsers preserve the full path.
pub fn format_markdown_destination(relative_path: &str) -> String {
    if relative_path
        .chars()
        .any(|c| c.is_whitespace() || c == '(' || c == ')')
    {
        format!("<{relative_path}>")
    } else {
        relative_path.to_owned()
    }
}

/// Parses a standalone Markdown attachment line `![label](target)` or `![label](<target>)`,
/// returning `(label, unwrapped_target)`.
pub fn parse_standalone_attachment_line(line: &str) -> Option<(String, String)> {
    let trimmed = line.trim();
    let rest = trimmed.strip_prefix("![")?;
    let close_bracket = rest.find(']')?;
    let label = &rest[..close_bracket];
    if label.contains('[') || label.contains('\n') || label.contains('\r') {
        return None;
    }
    let after_bracket = &rest[close_bracket + 1..];
    let inner = after_bracket.strip_prefix('(')?.strip_suffix(')')?;
    if inner.is_empty() || inner.contains('\n') || inner.contains('\r') {
        return None;
    }
    let target = if let Some(angled) = inner.strip_prefix('<').and_then(|s| s.strip_suffix('>')) {
        if angled.is_empty() || angled.contains('>') {
            return None;
        }
        angled
    } else {
        if inner.contains(')') {
            return None;
        }
        inner
    };
    Some((label.to_owned(), target.to_owned()))
}

/// Canonical extensionless, slash-prefixed logical note address (`"/"`, `"/path1"`, `"/path1/path2"`).
///
/// `.md` is never stripped as an extension alias: `"/projects/workout.md"` is a literal logical path
/// whose storage file is `"projects/workout.md.md"`.
#[derive(Clone, Debug, Eq, PartialEq, Hash, Ord, PartialOrd)]
pub struct LogicalPath(String);

pub fn is_explicit_relative_path(reference: &str) -> bool {
    matches!(reference.trim().split('/').next(), Some("." | ".."))
}

impl LogicalPath {
    /// Parses a user/CLI/API logical path into canonical `/-prefixed` NFC form.
    ///
    /// - `"/"`, `"///"` -> `"/"`
    /// - `"path1"`, `"/path1"`, `"/path1/"` -> `"/path1"`
    /// - `"/projects/workout.md"` -> `"/projects/workout.md"` (literal)
    pub fn parse(raw: &str) -> Result<Self> {
        let trimmed = raw.trim();
        ensure!(!trimmed.is_empty(), "invalid note path: {raw:?}");

        let inner = trimmed.trim_matches('/');
        Self::parse_identity(&format!("/{inner}"))
    }

    /// Parse a catalog identity without trimming authored spaces from its leaf.
    pub fn parse_identity(raw: &str) -> Result<Self> {
        if raw == "/" {
            return Ok(Self::root());
        }
        let inner = raw
            .strip_prefix('/')
            .context("logical identity must start with /")?;
        ensure!(
            !inner.is_empty() && !inner.ends_with('/'),
            "invalid logical path: {raw:?}"
        );
        let inner: String = inner.nfc().collect();
        if crate::workspace_path::validate_portable_path(&inner).is_err() {
            WorkspacePath::parse(&format!("{inner}.md"))?;
        }
        Ok(Self(format!("/{inner}")))
    }

    pub fn root() -> Self {
        Self("/".to_owned())
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }

    pub fn is_root(&self) -> bool {
        self.0 == "/"
    }

    /// Returns the path without its leading `/` (`""` for root `"/"`).
    pub fn inner(&self) -> &str {
        self.0.strip_prefix('/').unwrap_or(&self.0)
    }

    pub fn leaf(&self) -> Option<&str> {
        let inner = self.inner();
        if inner.is_empty() {
            None
        } else {
            Some(inner.rsplit_once('/').map_or(inner, |(_, leaf)| leaf))
        }
    }

    pub fn parent(&self) -> Option<Self> {
        let inner = self.inner();
        if inner.is_empty() {
            return None;
        }
        match inner.rsplit_once('/') {
            Some((dir, _)) => Some(Self(format!("/{dir}"))),
            None => Some(Self::root()),
        }
    }

    /// Binds an explicitly relative query operand without looking up a target.
    pub fn resolve_relative(&self, reference: &str) -> Option<Self> {
        let reference = reference.trim();
        if !is_explicit_relative_path(reference) || reference.contains(['\\', '\0']) {
            return None;
        }
        let segments = join_path_segments(self.inner(), reference)?;
        if segments.is_empty() {
            Some(Self::root())
        } else {
            Self::parse(&segments.join("/")).ok()
        }
    }

    /// True if the last segment ends with `.md` (ASCII case-insensitive).
    pub fn ends_with_md_extension(&self) -> bool {
        self.leaf().is_some_and(|leaf| {
            leaf.len() >= 3 && leaf[leaf.len() - 3..].eq_ignore_ascii_case(".md")
        })
    }

    pub fn comparison_key(&self) -> String {
        path_comparison_key(self.0.as_str())
    }

    /// Whether this path is equal to or a descendant of `ancestor` in the logical namespace.
    pub fn is_at_or_below(&self, ancestor: &Self) -> bool {
        if ancestor.is_root() {
            return true;
        }
        crate::workspace_path::folded_path_is_at_or_below(
            &self.comparison_key(),
            &ancestor.comparison_key(),
        )
    }

    /// Canonical storage path used when creating a brand new note at this logical address.
    ///
    /// - `"/"` -> `"README.md"`
    /// - `"/path1"` -> `"path1.md"` (never `"path1/README.md"`)
    /// - `"/path1/path2"` -> `"path1/path2.md"`
    /// - `"/projects/workout.md"` -> `"projects/workout.md.md"`
    pub fn storage_path_for_create(&self) -> Result<WorkspacePath> {
        if self.is_root() {
            WorkspacePath::parse("README.md")
        } else {
            WorkspacePath::parse(&format!("{}.md", self.inner()))
        }
    }
}

pub(crate) fn path_comparison_key(path: &str) -> String {
    path.case_fold().nfc().collect()
}

#[derive(uniffi::Record)]
pub struct LogicalPathIdentity {
    pub authored_path: String,
    pub leaf: Option<String>,
    pub comparison_key: String,
}

impl From<&LogicalPath> for LogicalPathIdentity {
    fn from(identity: &LogicalPath) -> Self {
        Self {
            authored_path: identity.as_str().to_owned(),
            leaf: identity.leaf().map(str::to_owned),
            comparison_key: identity.comparison_key(),
        }
    }
}

#[uniffi::export]
pub fn parse_logical_path_identity(path: String) -> Option<LogicalPathIdentity> {
    LogicalPath::parse_identity(&path)
        .ok()
        .as_ref()
        .map(LogicalPathIdentity::from)
}

#[uniffi::export]
pub fn logical_path_ancestors(path: String) -> Vec<LogicalPathIdentity> {
    let mut ancestors: Vec<_> =
        std::iter::successors(LogicalPath::parse_identity(&path).ok(), LogicalPath::parent)
            .map(|path| LogicalPathIdentity::from(&path))
            .collect();
    ancestors.reverse();
    ancestors
}

#[uniffi::export]
pub fn storage_directory_scope_identity(directory: String) -> Option<LogicalPathIdentity> {
    parse_logical_path_identity(format!("/{}", directory.trim_matches('/')))
}

#[uniffi::export]
pub fn logical_path_comparison_key(path: String) -> String {
    path_comparison_key(&path)
}

impl fmt::Display for LogicalPath {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

/// Resolved logical metadata for an existing storage `WorkspacePath`.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct LogicalPathInfo {
    pub storage_path: WorkspacePath,
    pub logical_path: LogicalPath,
    /// Directory where child notes of this page live (`""` for root, `"path1"` for `/path1`,
    /// `"path1/README"` for `/path1/README` when `path1.md` also exists).
    pub companion_dir: String,
    /// True only when this storage file is root `README.md` or a solo `<dir>/README.md`
    /// (i.e. `<dir>.md` does NOT exist). False when `path1.md` and `path1/README.md` coexist.
    pub is_folder_readme: bool,
    /// Another file claims this logical address when it is written as a Markdown storage link.
    pub logical_matches_storage_path: bool,
}

/// Error returned when resolving a logical path for write/create.
#[derive(Clone, Debug, Eq, PartialEq, thiserror::Error)]
pub enum ResolveWriteError {
    #[error("{detail}")]
    InvalidPath { detail: String },
    #[error("{detail}")]
    StorageCollision {
        occupied_storage_path: String,
        owner_logical_path: String,
        detail: String,
    },
}

/// Result of resolving a logical path for write/create operations.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum ResolvedWrite {
    Existing(WorkspacePath),
    Create(WorkspacePath),
}

impl ResolvedWrite {
    pub fn storage_path(&self) -> &WorkspacePath {
        match self {
            Self::Existing(p) | Self::Create(p) => p,
        }
    }

    pub fn is_create(&self) -> bool {
        matches!(self, Self::Create(_))
    }
}

#[derive(uniffi::Object)]
pub struct WorkspaceScopePrefix {
    key: String,
    depth: usize,
}

#[uniffi::export]
impl WorkspaceScopePrefix {
    #[uniffi::constructor]
    pub fn new(directory: String) -> Self {
        Self::from_path(&directory)
    }

    pub fn relative_path(&self, path: String) -> Option<String> {
        self.strip(&path).map(str::to_owned)
    }
}

impl WorkspaceScopePrefix {
    fn from_path(directory: &str) -> Self {
        let directory = directory.trim_matches('/');
        let key = if directory.is_empty() {
            String::new()
        } else {
            format!("{}/", path_comparison_key(directory))
        };
        Self {
            key,
            depth: directory.split('/').filter(|part| !part.is_empty()).count(),
        }
    }

    fn strip<'a>(&self, path: &'a str) -> Option<&'a str> {
        let relative = path.strip_prefix('/').unwrap_or(path);
        if !path_comparison_key(relative).starts_with(&self.key) {
            return None;
        }
        let mut suffix = relative;
        for _ in 0..self.depth {
            suffix = suffix.split_once('/')?.1;
        }
        Some(suffix)
    }
}

pub struct ResolvedScope {
    pub directory: String,
    pub leaf: String,
    pub owner: Option<WorkspacePath>,
}

/// Single-source-of-truth bidirectional disambiguator between storage `WorkspacePath`s and
/// canonical `LogicalPath`s for a workspace catalog.
#[derive(Clone, Debug)]
pub struct PathResolver {
    storage_order: Vec<WorkspacePath>,
    storage_by_key: HashMap<String, WorkspacePath>,
    storage_to_info: HashMap<String, LogicalPathInfo>,
    logical_to_storage: HashMap<String, WorkspacePath>,
}

impl PathResolver {
    pub fn from_resolved_paths(entries: impl IntoIterator<Item = LogicalPathInfo>) -> Self {
        let mut storage_order = Vec::new();
        let mut storage_by_key = HashMap::new();
        let mut storage_to_info = HashMap::new();
        let mut logical_to_storage = HashMap::new();
        for info in entries {
            let key = info.storage_path.comparison_key();
            storage_by_key.insert(key.clone(), info.storage_path.clone());
            if info.logical_matches_storage_path
                && let Ok(storage) = WorkspacePath::parse_normalized(info.logical_path.inner())
            {
                storage_by_key
                    .entry(storage.comparison_key())
                    .or_insert(storage);
            }
            logical_to_storage.insert(
                info.logical_path.comparison_key(),
                info.storage_path.clone(),
            );
            if !storage_to_info.contains_key(&key) {
                storage_order.push(info.storage_path.clone());
            }
            storage_to_info.insert(key, info);
        }
        Self {
            storage_order,
            storage_by_key,
            storage_to_info,
            logical_to_storage,
        }
    }

    pub fn new<'a>(existing: impl IntoIterator<Item = &'a WorkspacePath>) -> Self {
        let mut storage_by_key: HashMap<String, WorkspacePath> = HashMap::new();
        let mut ordered: Vec<WorkspacePath> = Vec::new();
        for path in existing {
            let key = path.comparison_key();
            if storage_by_key.insert(key, path.clone()).is_none() {
                ordered.push(path.clone());
            }
        }

        let mut resolver = Self::from_resolved_paths(
            ordered
                .iter()
                .map(|storage| compute_info(storage, &storage_by_key)),
        );
        resolver.storage_by_key = storage_by_key;
        resolver.storage_order = ordered;
        resolver
    }

    /// Returns the resolved logical metadata for any storage path (whether currently in the catalog
    /// or newly constructed).
    pub fn info_for_storage(&self, storage: &WorkspacePath) -> LogicalPathInfo {
        let mut info = self
            .storage_to_info
            .get(&storage.comparison_key())
            .cloned()
            .unwrap_or_else(|| compute_info(storage, &self.storage_by_key));
        info.logical_matches_storage_path =
            WorkspacePath::parse_normalized(info.logical_path.inner()).is_ok_and(|candidate| {
                self.storage_by_key
                    .contains_key(&candidate.comparison_key())
            });
        info
    }

    /// Maps a storage path to its canonical `LogicalPath`.
    pub fn logical_for_storage(&self, storage: &WorkspacePath) -> LogicalPath {
        self.info_for_storage(storage).logical_path
    }

    /// Returns the companion directory for child notes of `storage`.
    pub fn companion_dir_for_storage(&self, storage: &WorkspacePath) -> String {
        self.info_for_storage(storage).companion_dir
    }

    /// True iff `storage` is root `README.md` or a solo `<dir>/README.md` (not shadowed by `<dir>.md`).
    pub fn is_folder_readme(&self, storage: &WorkspacePath) -> bool {
        self.info_for_storage(storage).is_folder_readme
    }

    /// Bijective lookup of an existing storage path by its canonical logical address.
    pub fn resolve_existing(&self, logical: &LogicalPath) -> Option<WorkspacePath> {
        self.logical_to_storage
            .get(&logical.comparison_key())
            .cloned()
    }

    pub fn existing_scope_folder(
        &self,
        logical: &LogicalPath,
        mut eligible: impl FnMut(&WorkspacePath) -> bool,
    ) -> Option<String> {
        if logical.is_root() {
            return None;
        }
        let prefix = WorkspaceScopePrefix::from_path(logical.inner());
        self.storage_order.iter().find_map(|storage| {
            let suffix = prefix.strip(storage.as_str())?;
            if !eligible(storage) {
                return None;
            }
            storage.as_str()[..storage.as_str().len() - suffix.len()]
                .strip_suffix('/')
                .map(str::to_owned)
        })
    }

    pub fn existing_scope(&self, logical: &LogicalPath) -> Option<ResolvedScope> {
        let owner = self.resolve_existing(logical);
        let directory = if logical.is_root() {
            String::new()
        } else if let Some(owner) = &owner {
            self.companion_dir_for_storage(owner)
        } else {
            self.existing_scope_folder(logical, |_| true)?
        };
        let leaf = directory.rsplit('/').next().unwrap_or("").to_owned();
        Some(ResolvedScope {
            directory,
            leaf,
            owner,
        })
    }

    pub fn resolve_scope(&self, logical: &LogicalPath) -> ResolvedScope {
        self.existing_scope(logical)
            .unwrap_or_else(|| ResolvedScope {
                directory: logical.inner().to_owned(),
                leaf: logical.leaf().unwrap_or("").to_owned(),
                owner: None,
            })
    }

    pub fn resolve_action_directory(&self, anchor: &LogicalPath, target: &str) -> Option<String> {
        let anchor_directory = self.resolve_scope(anchor).directory;
        let directory =
            crate::workspace_path::quick_action_storage_directory(target, &anchor_directory)?;
        let mut logical = LogicalPath::parse_identity(&format!("/{directory}")).ok()?;
        let mut suffix = Vec::new();
        while !logical.is_root() {
            if let Some(cased) = self.existing_scope_folder(&logical, |_| true).or_else(|| {
                self.resolve_existing(&logical)
                    .map(|owner| self.companion_dir_for_storage(&owner))
            }) {
                return Some(
                    std::iter::once(cased.as_str())
                        .chain(suffix.iter().rev().map(String::as_str))
                        .collect::<Vec<_>>()
                        .join("/"),
                );
            }
            suffix.push(logical.leaf()?.to_owned());
            logical = logical.parent()?;
        }
        Some(directory)
    }

    /// Resolves a logical path for write/create.
    ///
    /// - If the logical path already exists in the catalog, returns `ResolvedWrite::Existing`.
    /// - Otherwise returns `ResolvedWrite::Create(<inner>.md)` (or `README.md` for `/`),
    ///   failing loudly if that storage file already backs a different logical address
    ///   (e.g. targeting `/path1/README` when solo `path1/README.md` already backs `/path1`).
    pub fn resolve_for_write(
        &self,
        logical: &LogicalPath,
    ) -> std::result::Result<ResolvedWrite, ResolveWriteError> {
        if let Some(existing) = self.resolve_existing(logical) {
            return Ok(ResolvedWrite::Existing(existing));
        }

        let target =
            logical
                .storage_path_for_create()
                .map_err(|err| ResolveWriteError::InvalidPath {
                    detail: err.to_string(),
                })?;
        if let Some(occupied) = self.storage_by_key.get(&target.comparison_key()) {
            let owner = self.logical_for_storage(occupied);
            let detail = format!(
                "cannot target \"{logical}\" because storage path \"{}\" already backs \"{owner}\"; use \"{owner}\" instead",
                occupied.as_str()
            );
            return Err(ResolveWriteError::StorageCollision {
                occupied_storage_path: occupied.as_str().to_owned(),
                owner_logical_path: owner.as_str().to_owned(),
                detail,
            });
        }

        Ok(ResolvedWrite::Create(target))
    }

    /// When `resolve_existing(logical)` returns `None`, checks whether the caller likely passed a
    /// storage `.md` suffix or hidden `README` segment and returns the canonical `LogicalPath`
    /// of the existing note they probably meant.
    pub fn suggest_hint_for_missing(&self, logical: &LogicalPath) -> Option<LogicalPath> {
        if self.resolve_existing(logical).is_some() {
            return None;
        }

        // 1. Strip `.md` first so coexisting `projects/README.md` suggests `/projects/README`
        //    rather than `/projects`.
        if logical.ends_with_md_extension() {
            let s = logical.as_str();
            let without_md = &s[..s.len() - 3];
            if let Ok(candidate) = LogicalPath::parse(without_md) {
                if let Some(found) = self.resolve_existing(&candidate) {
                    return Some(self.logical_for_storage(&found));
                }
                if let Some(parent_hint) = self.suggest_readme_parent(&candidate) {
                    return Some(parent_hint);
                }
            }
        }

        // 2. Check `/README` or `/<dir>/README` when solo `README.md` backs `/` or `/<dir>`.
        self.suggest_readme_parent(logical)
    }

    fn suggest_readme_parent(&self, candidate: &LogicalPath) -> Option<LogicalPath> {
        if candidate
            .leaf()
            .is_some_and(|leaf| leaf.eq_ignore_ascii_case("README"))
            && let Some(parent) = candidate.parent()
            && let Some(found) = self.resolve_existing(&parent)
            && self.is_folder_readme(&found)
        {
            return Some(self.logical_for_storage(&found));
        }
        None
    }

    /// Single unified Markdown link resolver across notes, live attachments, and external URLs.
    /// Checks external URLs first, then live workspace attachments, then logical/storage notes.
    pub fn resolve_workspace_link(
        &self,
        raw_target: &str,
        from_storage: &WorkspacePath,
        live_assets_by_key: &HashMap<String, AssetPath>,
    ) -> Option<WorkspaceLinkTarget> {
        let target = raw_target.trim();
        if target.is_empty() {
            return None;
        }
        if has_uri_scheme(target) {
            return Some(WorkspaceLinkTarget::External(target.to_owned()));
        }
        let (stack, trailing_slash) = prepare_markdown_target(target, from_storage)?;

        if stack.is_empty() {
            let root = LogicalPath::root();
            let note = self
                .resolve_existing(&root)
                .or_else(|| WorkspacePath::parse("README.md").ok())?;
            return Some(WorkspaceLinkTarget::Note(note));
        }

        let joined = stack.join("/");
        let ends_with_md = stack.last().is_some_and(|last| {
            last.len() >= 3 && last[last.len() - 3..].eq_ignore_ascii_case(".md")
        });

        if !trailing_slash && !ends_with_md {
            let key: String = joined.as_str().case_fold().nfc().collect();
            if let Some(asset) = live_assets_by_key.get(&key) {
                return Some(WorkspaceLinkTarget::Attachment {
                    kind: asset.kind(),
                    path: asset.clone(),
                });
            }
        }

        if trailing_slash {
            let logical = LogicalPath::parse(&joined).ok()?;
            let note = self
                .resolve_existing(&logical)
                .or_else(|| logical.storage_path_for_create().ok())?;
            return Some(WorkspaceLinkTarget::Note(note));
        }

        if ends_with_md {
            if let Ok(as_storage) = WorkspacePath::parse_normalized(&joined)
                && let Some(found) = self.storage_by_key.get(&as_storage.comparison_key())
            {
                return Some(WorkspaceLinkTarget::Note(found.clone()));
            }
            if let Ok(as_logical) = LogicalPath::parse(&joined)
                && let Some(found) = self.resolve_existing(&as_logical)
            {
                return Some(WorkspaceLinkTarget::Note(found));
            }
            return WorkspacePath::parse_normalized(&joined)
                .ok()
                .map(WorkspaceLinkTarget::Note);
        }

        let logical = LogicalPath::parse(&joined).ok()?;
        let note = self
            .resolve_existing(&logical)
            .or_else(|| logical.storage_path_for_create().ok())?;
        Some(WorkspaceLinkTarget::Note(note))
    }

    /// Resolves an embedded attachment target `![label](target)` to a canonical `AssetPath`
    /// without appending `.md` (even if the blob has not yet synced locally).
    /// Resolves a Markdown link when the caller only accepts workspace notes.
    pub fn resolve_note_link(
        &self,
        raw_target: &str,
        from_storage: &WorkspacePath,
    ) -> Option<WorkspacePath> {
        let empty = HashMap::new();
        match self.resolve_workspace_link(raw_target, from_storage, &empty)? {
            WorkspaceLinkTarget::Note(path) => Some(path),
            WorkspaceLinkTarget::External(_) | WorkspaceLinkTarget::Attachment { .. } => None,
        }
    }

    pub fn resolve_embed_asset(
        &self,
        raw_target: &str,
        from_storage: &WorkspacePath,
        live_assets_by_key: &HashMap<String, AssetPath>,
    ) -> Option<AssetPath> {
        let target = raw_target.trim();
        if target.is_empty() || has_uri_scheme(target) {
            return None;
        }
        let (stack, _) = prepare_markdown_target(target, from_storage)?;
        if stack.is_empty() {
            return None;
        }
        let joined: String = stack.join("/").nfc().collect();
        let key: String = joined.as_str().case_fold().nfc().collect();
        if let Some(existing) = live_assets_by_key.get(&key) {
            return Some(existing.clone());
        }
        AssetPath::parse(&joined).ok()
    }
}

fn prepare_markdown_target(
    mut target: &str,
    from_storage: &WorkspacePath,
) -> Option<(Vec<String>, bool)> {
    if target.starts_with('<') && target.ends_with('>') && target.len() >= 2 {
        target = &target[1..target.len() - 1];
    }
    let decoded = percent_decode(target.split(['#', '?']).next()?);
    if decoded.is_empty() || decoded.contains(['\\', '\0']) {
        return None;
    }
    let base = if decoded.starts_with('/') {
        ""
    } else {
        from_storage.parent_dir()
    };
    Some((join_path_segments(base, &decoded)?, decoded.ends_with('/')))
}

fn join_path_segments(base: &str, target: &str) -> Option<Vec<String>> {
    let mut segments: Vec<String> = base
        .split('/')
        .filter(|part| !part.is_empty())
        .map(ToOwned::to_owned)
        .collect();
    for part in target.split('/').filter(|part| !part.is_empty()) {
        match part {
            "." => continue,
            ".." => {
                segments.pop()?;
            }
            _ if part.starts_with('.') || part.contains(':') => return None,
            _ => segments.push(part.to_owned()),
        }
    }
    Some(segments)
}

fn compute_info(
    storage: &WorkspacePath,
    storage_by_key: &HashMap<String, WorkspacePath>,
) -> LogicalPathInfo {
    let raw = storage.as_str();
    if raw.eq_ignore_ascii_case("README.md") {
        return LogicalPathInfo {
            storage_path: storage.clone(),
            logical_path: LogicalPath::root(),
            companion_dir: String::new(),
            is_folder_readme: true,
            logical_matches_storage_path: false,
        };
    }

    if storage.is_readme() {
        let dir = storage.parent_dir();
        let sibling_exists = WorkspacePath::parse(&format!("{dir}.md"))
            .ok()
            .is_some_and(|sibling| storage_by_key.contains_key(&sibling.comparison_key()));

        if !sibling_exists {
            return LogicalPathInfo {
                storage_path: storage.clone(),
                logical_path: LogicalPath(format!("/{dir}")),
                companion_dir: dir.to_owned(),
                is_folder_readme: true,
                logical_matches_storage_path: false,
            };
        }

        // Coexisting `<dir>.md` + `<dir>/README.md`: treat `<dir>/README.md` as an ordinary child note.
        let leaf = raw.rsplit_once('/').map_or(raw, |(_, l)| l);
        let leaf_stem = &leaf[..leaf.len() - 3];
        let full_stem = format!("{dir}/{leaf_stem}");
        return LogicalPathInfo {
            storage_path: storage.clone(),
            logical_path: LogicalPath(format!("/{full_stem}")),
            companion_dir: full_stem,
            is_folder_readme: false,
            logical_matches_storage_path: false,
        };
    }

    let stem = &raw[..raw.len() - 3];
    LogicalPathInfo {
        storage_path: storage.clone(),
        logical_path: LogicalPath(format!("/{stem}")),
        companion_dir: stem.to_owned(),
        is_folder_readme: false,
        logical_matches_storage_path: false,
    }
}

/// Recognizes the scheme of an absolute URI without deciding whether it can be opened.
#[uniffi::export]
pub fn workspace_link_has_uri_scheme(target: String) -> bool {
    has_uri_scheme(target.trim())
}

/// These established schemes take precedence over a host-and-port interpretation.
#[uniffi::export]
pub fn workspace_link_has_reserved_uri_scheme(target: String) -> bool {
    uri_scheme(target.trim()).is_some_and(|scheme| {
        let scheme = scheme.to_ascii_lowercase();
        is_document_local_scheme(&scheme)
            || matches!(
                scheme.as_str(),
                "http" | "https" | "mailto" | "tel" | "sms" | "ftp" | "ssh"
            )
    })
}

/// Returns the original URI spelling after validation for platform navigation.
#[uniffi::export]
pub fn workspace_link_openable_uri(target: String) -> Option<String> {
    let trimmed = target.trim();
    if trimmed
        .chars()
        .any(|c| c.is_whitespace() || c.is_control() || c == '\\')
    {
        return None;
    }
    let url = url::Url::parse(trimmed).ok()?;
    if is_document_local_scheme(url.scheme()) {
        return None;
    }
    if matches!(url.scheme(), "http" | "https") {
        // The URL parser may repair a missing authority. Dispatch the authored URI
        // only if it already has an authority in its original spelling.
        let authority = trimmed
            .split_once(':')?
            .1
            .strip_prefix("//")?
            .split(['/', '?', '#'])
            .next()?;
        if authority.is_empty() || url.host().is_none() {
            return None;
        }
    }
    Some(trimmed.to_owned())
}

fn is_document_local_scheme(scheme: &str) -> bool {
    matches!(scheme, "about" | "blob" | "data" | "file" | "javascript")
}

fn has_uri_scheme(target: &str) -> bool {
    uri_scheme(target).is_some()
}

fn uri_scheme(target: &str) -> Option<&str> {
    let (scheme, _) = target.split_once(':')?;
    let mut bytes = scheme.bytes();
    (bytes.next().is_some_and(|byte| byte.is_ascii_alphabetic())
        && bytes.all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'+' | b'-' | b'.')))
    .then_some(scheme)
}

fn percent_decode(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%'
            && i + 2 < bytes.len()
            && let (Some(hi), Some(lo)) = (hex_val(bytes[i + 1]), hex_val(bytes[i + 2]))
        {
            out.push((hi << 4) | lo);
            i += 3;
            continue;
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8(out).unwrap_or_else(|_| input.to_owned())
}

fn hex_val(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    }
}
