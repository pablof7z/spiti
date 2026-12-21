use std::{
    collections::BTreeSet,
    fs::File,
    io::{Read, Write},
    path::{Path, PathBuf},
};

use anyhow::{Result, ensure};
use blake3::Hash;
use rustix::{
    fs::{self, Mode, OFlags, RenameFlags},
    io::Errno,
};
use unicode_normalization::UnicodeNormalization;
use uuid::Uuid;

use crate::{
    ignore_rules::IgnoreStack,
    workspace_path::{AssetPath, AttachmentKind, SETTINGS_FILE_NAME, SettingsPath, WorkspacePath},
};

pub(crate) const MAX_MARKDOWN_BYTES: usize = 8 * 1024 * 1024;

pub const SETTING_APPLY_IGNORE_RULES: &str = "apply-ignore-rules";

#[derive(Debug)]
pub struct MarkdownProperty {
    pub key: String,
    pub value: String,
    pub yaml: String,
}

pub fn read_scalar_frontmatter(markdown: &str) -> (&str, Vec<MarkdownProperty>) {
    let markdown = markdown.strip_prefix('\u{feff}').unwrap_or(markdown);
    let mut scalars = Vec::new();
    let body = if let Some(rest) = markdown
        .strip_prefix("---\n")
        .or_else(|| markdown.strip_prefix("---\r\n"))
    {
        let mut cursor = 0usize;
        let mut closed_at = None;
        let mut raw_rows: Vec<(String, String)> = Vec::new();
        let mut valid_header = true;
        let mut in_multiline_block = false;
        let mut flow_close: Option<char> = None;
        for line in rest.split_inclusive('\n') {
            let trimmed = line.trim_end_matches(&['\r', '\n'][..]);
            if matches!(trimmed, "---" | "...") {
                closed_at = Some(cursor + line.len());
                break;
            }
            if trimmed.trim().is_empty() || trimmed.trim_start().starts_with('#') {
                cursor += line.len();
                continue;
            }
            if let Some(close) = flow_close {
                if strip_yaml_inline_comment(trimmed).trim().ends_with(close) {
                    flow_close = None;
                    in_multiline_block = false;
                }
                cursor += line.len();
                continue;
            }
            if in_multiline_block
                && (trimmed.starts_with(' ')
                    || trimmed.starts_with('\t')
                    || trimmed.starts_with('-'))
            {
                cursor += line.len();
                continue;
            }
            in_multiline_block = false;
            if trimmed.starts_with(' ') || trimmed.starts_with('\t') || trimmed.starts_with('-') {
                // Unexpected leading indentation / sequence without a preceding key: treat as opaque header.
                valid_header = false;
                break;
            }
            if let Some((raw_k, raw_v)) = trimmed.split_once(':') {
                let k = raw_k.trim().trim_matches('"').trim();
                if k.is_empty() {
                    valid_header = false;
                    break;
                }
                let (is_multiline, close) = starts_multiline_yaml_value(raw_v);
                if is_multiline {
                    in_multiline_block = true;
                    flow_close = close;
                } else {
                    raw_rows.push((k.to_owned(), raw_v.to_owned()));
                }
            } else {
                valid_header = false;
                break;
            }
            cursor += line.len();
        }
        if valid_header && let Some(body_start) = closed_at {
            scalars.extend(raw_rows.into_iter().filter_map(|(key, raw)| {
                let value = unquote_scalar(&raw)?;
                let yaml = strip_yaml_inline_comment(&raw).trim().to_owned();
                Some(MarkdownProperty { key, value, yaml })
            }));
            &rest[body_start..]
        } else {
            markdown
        }
    } else {
        markdown
    };

    (body, scalars)
}

fn strip_yaml_inline_comment(raw: &str) -> &str {
    let bytes = raw.as_bytes();
    let mut in_single = false;
    let mut in_double = false;
    let mut i = 0;
    while i < bytes.len() {
        let b = bytes[i];
        if in_double {
            if b == b'\\' && i + 1 < bytes.len() {
                i += 2;
                continue;
            }
            if b == b'"' {
                in_double = false;
            }
        } else if in_single {
            if b == b'\'' {
                if i + 1 < bytes.len() && bytes[i + 1] == b'\'' {
                    i += 2;
                    continue;
                }
                in_single = false;
            }
        } else if b == b'"' {
            in_double = true;
        } else if b == b'\'' {
            in_single = true;
        } else if b == b'#' && (i == 0 || bytes[i - 1] == b' ' || bytes[i - 1] == b'\t') {
            return &raw[..i];
        }
        i += 1;
    }
    raw
}

fn is_yaml_block_scalar_indicator(val: &str) -> bool {
    let mut chars = val.chars();
    let Some(first) = chars.next() else {
        return false;
    };
    if first != '|' && first != '>' {
        return false;
    }
    chars.all(|c| matches!(c, '-' | '+' | '1'..='9'))
}

fn starts_multiline_yaml_value(raw_v: &str) -> (bool, Option<char>) {
    let val = strip_yaml_inline_comment(raw_v).trim();
    if val.is_empty() || is_yaml_block_scalar_indicator(val) {
        return (true, None);
    }
    if val.starts_with('[') && !val.ends_with(']') {
        return (true, Some(']'));
    }
    if val.starts_with('{') && !val.ends_with('}') {
        return (true, Some('}'));
    }
    (false, None)
}

fn unquote_scalar(raw: &str) -> Option<String> {
    let stripped = strip_yaml_inline_comment(raw);
    let decoded = crate::property_schema::parse_property_yaml_scalar_str(stripped)?;
    let clean = decoded.trim();
    if clean.is_empty() {
        None
    } else {
        Some(clean.to_owned())
    }
}

#[uniffi::export]
pub fn read_fenced_markdown_body(markdown: String, language: String) -> Option<String> {
    fenced_markdown_body(&markdown, &language)
}

pub(crate) fn fenced_markdown_body(markdown: &str, language: &str) -> Option<String> {
    let attached = format!("```{language}");
    let separated = format!("``` {language}");
    let mut lines = markdown.lines().skip_while(|line| {
        let marker = line.trim();
        marker != attached && marker != separated
    });
    lines.next()?;
    let mut body = Vec::new();
    for line in lines {
        if line.trim() == "```" {
            return Some(body.join("\n"));
        }
        body.push(line);
    }
    None
}

pub struct MarkdownRoot {
    directory: File,
    root_path: PathBuf,
    use_ignore_rules: bool,
    global_ignore_override: Option<PathBuf>,
}

#[derive(Debug, Default)]
pub struct WorkspaceDiskListing {
    pub notes: BTreeSet<String>,
    pub assets: BTreeSet<String>,
    pub settings: BTreeSet<String>,
}

pub enum ProjectionOutcome {
    Complete,
    ExternalEdit,
    /// An editor saved between validation and the atomic replacement. Its
    /// previous content remains at this hidden sibling for reconciliation.
    DisplacedExternalEdit {
        sibling: String,
    },
}

impl MarkdownRoot {
    pub fn open(path: &Path) -> Result<Self> {
        Self::open_with_options(path, false, None)
    }

    /// Opens an arbitrary local directory with layered `~/.spiti/ignore` and `.gitignore` filtering.
    pub fn open_local_directory(path: &Path) -> Result<Self> {
        Self::open_with_options(path, true, None)
    }

    pub fn open_with_options(
        path: &Path,
        use_ignore_rules: bool,
        global_ignore_override: Option<PathBuf>,
    ) -> Result<Self> {
        let canonical = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
        let directory = fs::open(&canonical, directory_flags(), Mode::empty())?;
        Ok(Self {
            directory: directory.into(),
            root_path: canonical,
            use_ignore_rules,
            global_ignore_override,
        })
    }

    pub fn open_for_store(path: &Path, store: &crate::checkpoint::CheckpointStore) -> Result<Self> {
        let use_ignore = store.setting(SETTING_APPLY_IGNORE_RULES)?.as_deref() == Some(b"1");
        Self::open_with_options(path, use_ignore, None)
    }

    pub fn root_path(&self) -> &Path {
        &self.root_path
    }

    pub fn uses_ignore_rules(&self) -> bool {
        self.use_ignore_rules
    }

    fn make_ignore_stack(&self) -> Option<IgnoreStack> {
        self.use_ignore_rules
            .then(|| IgnoreStack::from_global(self.global_ignore_override.as_deref()))
    }

    /// Resolves an on-disk asset path strictly inside `self.directory` without following symlinks
    /// and respecting ignore rules when enabled. Never copies bytes into `LocalBlobStore`.
    pub fn resolve_direct_asset_path(&self, path: &AssetPath) -> Result<Option<(PathBuf, u64)>> {
        let mut ignore = self.make_ignore_stack();
        if let Some(stack) = ignore.as_mut() {
            stack.push_dir_gitignore(&self.directory, "");
        }
        let segments: Vec<&str> = path.as_str().split('/').collect();
        let mut current: Option<File> = None;
        let mut rel_prefix = String::new();
        for (idx, segment) in segments.iter().enumerate() {
            let dir = current.as_ref().unwrap_or(&self.directory);
            let rel = format!("{rel_prefix}{segment}");
            let is_last = idx + 1 == segments.len();
            if let Some(stack) = ignore.as_ref()
                && stack.is_ignored(&rel, !is_last)
            {
                return Ok(None);
            }
            if is_last {
                match fs::statat(dir, *segment, fs::AtFlags::SYMLINK_NOFOLLOW) {
                    Ok(stat)
                        if fs::FileType::from_raw_mode(stat.st_mode)
                            == fs::FileType::RegularFile =>
                    {
                        return Ok(Some((
                            self.root_path.join(path.as_str()),
                            stat.st_size as u64,
                        )));
                    }
                    Ok(_) | Err(Errno::NOENT | Errno::LOOP | Errno::NOTDIR | Errno::ACCESS) => {
                        return Ok(None);
                    }
                    Err(error) => return Err(error.into()),
                }
            } else {
                match fs::openat(dir, *segment, directory_flags(), Mode::empty()) {
                    Ok(fd) => {
                        let next_dir = File::from(fd);
                        rel_prefix = format!("{rel}/");
                        if let Some(stack) = ignore.as_mut() {
                            stack.push_dir_gitignore(&next_dir, &rel_prefix);
                        }
                        current = Some(next_dir);
                    }
                    Err(Errno::NOENT | Errno::LOOP | Errno::NOTDIR | Errno::ACCESS) => {
                        return Ok(None);
                    }
                    Err(error) => return Err(error.into()),
                }
            }
        }
        Ok(None)
    }

    /// Lists non-ignored media/document attachment assets directly from disk (no blob copying).
    pub fn list_direct_attachment_assets(&self) -> Result<Vec<(AssetPath, PathBuf, u64)>> {
        let mut ignore = self.make_ignore_stack();
        let mut out = Vec::new();
        walk_workspace_files(
            &self.directory,
            "",
            false,
            ignore.as_mut(),
            &mut |path, _| {
                let Ok(asset) = AssetPath::parse(&path) else {
                    return;
                };
                if !is_direct_attachment_candidate(&asset) {
                    return;
                }
                let full_path = self.root_path.join(asset.as_str());
                let byte_len = std::fs::symlink_metadata(&full_path)
                    .ok()
                    .filter(|meta| meta.file_type().is_file())
                    .map(|meta| meta.len())
                    .unwrap_or(0);
                out.push((asset, full_path, byte_len));
            },
        )?;
        Ok(out)
    }

    /// Returns true if a `.settings.json` file already exists at `path` on disk.
    pub fn settings_file_exists(&self, path: &SettingsPath) -> bool {
        match self.parent_str(path.as_str(), false) {
            Ok((parent, name)) => matches!(
                fs::statat(&parent, name, fs::AtFlags::SYMLINK_NOFOLLOW),
                Ok(stat) if fs::FileType::from_raw_mode(stat.st_mode) == fs::FileType::RegularFile
            ),
            Err(_) => false,
        }
    }

    pub fn folder_identity(&self) -> Result<String> {
        let stat = fs::fstat(&self.directory)?;
        Ok(format!("{}:{}", stat.st_dev, stat.st_ino))
    }

    pub fn validate_writable_note(&self, path: &WorkspacePath, markdown: &str) -> Result<()> {
        ensure!(
            markdown.len() <= MAX_MARKDOWN_BYTES,
            "Markdown exceeds the workspace limit"
        );
        self.validate_writable_path(path.as_str())
    }

    pub fn validate_writable_asset_path(&self, path: &AssetPath) -> Result<()> {
        self.validate_writable_path(path.as_str())
    }

    fn validate_writable_path(&self, raw: &str) -> Result<()> {
        let (directories, name) = raw.rsplit_once('/').unwrap_or(("", raw));
        let mut current = self.directory.try_clone()?;
        for component in directories
            .split('/')
            .filter(|component| !component.is_empty())
        {
            match fs::openat(&current, component, directory_flags(), Mode::empty()) {
                Ok(next) => current = next.into(),
                Err(Errno::NOENT) => return Ok(()),
                Err(error) => return Err(error.into()),
            }
        }
        match fs::statat(&current, name, fs::AtFlags::SYMLINK_NOFOLLOW) {
            Ok(stat) => {
                ensure!(
                    fs::FileType::from_raw_mode(stat.st_mode) == fs::FileType::RegularFile,
                    "workspace entry is not a regular file"
                );
                Ok(())
            }
            Err(Errno::NOENT) => Ok(()),
            Err(error) => Err(error.into()),
        }
    }

    pub fn read(&self, path: &WorkspacePath) -> Result<Option<String>> {
        match self.parent(path, false) {
            Ok((parent, name)) => read_file(&parent, name),
            Err(error) if error.downcast_ref::<Errno>() == Some(&Errno::NOENT) => Ok(None),
            Err(error) => Err(error),
        }
    }

    pub fn people_file(&self) -> Result<Option<String>> {
        read_file(&self.directory, ".household.json")
    }

    pub fn displaced(&self, path: &WorkspacePath, job: Uuid) -> Result<Option<String>> {
        let (parent, _) = self.parent(path, false)?;
        read_file(&parent, &staged_name(job))
    }

    pub fn remove_displaced(&self, path: &WorkspacePath, job: Uuid, expected: Hash) -> Result<()> {
        let (parent, _) = self.parent(path, false)?;
        let name = staged_name(job);
        if fingerprint(&parent, &name)? == Some(expected) {
            fs::unlinkat(&parent, &name, fs::AtFlags::empty())?;
        }
        Ok(())
    }

    /// Removes a projected file if it is missing or still matches the last projected fingerprint.
    pub fn remove_if_unmodified(&self, path: &WorkspacePath, expected: Hash) -> Result<bool> {
        let (parent, name) = match self.parent(path, false) {
            Ok(parts) => parts,
            Err(error) if error.downcast_ref::<Errno>() == Some(&Errno::NOENT) => return Ok(true),
            Err(error) => return Err(error),
        };
        match fingerprint(&parent, name)? {
            None => Ok(true),
            Some(current) if current == expected => {
                match fs::unlinkat(&parent, name, fs::AtFlags::empty()) {
                    Ok(()) | Err(Errno::NOENT) => Ok(true),
                    Err(error) => Err(error.into()),
                }
            }
            Some(_) => Ok(false),
        }
    }

    /// Returns `true` only if `path` exists on disk with the exact NFC-normalized
    /// segment casing (not merely via case-insensitive filesystem lookup on APFS).
    pub fn has_exact_casing(&self, path: &WorkspacePath) -> Result<bool> {
        let mut current: Option<File> = None;
        let segments: Vec<&str> = path.as_str().split('/').collect();
        for (idx, segment) in segments.iter().enumerate() {
            let dir = current.as_ref().unwrap_or(&self.directory);
            let mut exact_name: Option<String> = None;
            for entry in fs::Dir::read_from(dir)? {
                let entry = entry?;
                let Ok(name) = entry.file_name().to_str() else {
                    continue;
                };
                let normalized: String = name.nfc().collect();
                if normalized == *segment {
                    exact_name = Some(name.to_owned());
                    break;
                }
            }
            let Some(found_name) = exact_name else {
                return Ok(false);
            };
            if idx + 1 < segments.len() {
                match fs::openat(dir, &found_name, directory_flags(), Mode::empty()) {
                    Ok(fd) => current = Some(File::from(fd)),
                    Err(Errno::NOENT | Errno::LOOP | Errno::NOTDIR) => return Ok(false),
                    Err(error) => return Err(error.into()),
                }
            }
        }
        Ok(true)
    }

    pub fn list_all(&self) -> Result<WorkspaceDiskListing> {
        self.list_all_with_options(true)
    }

    pub fn list_all_with_options(&self, include_assets: bool) -> Result<WorkspaceDiskListing> {
        let mut listing = WorkspaceDiskListing::default();
        let mut ignore = self.make_ignore_stack();
        walk_workspace_files(
            &self.directory,
            "",
            true,
            ignore.as_mut(),
            &mut |path, is_settings_file| {
                if is_settings_file {
                    if SettingsPath::parse(&path).is_ok() {
                        listing.settings.insert(path);
                    }
                } else if WorkspacePath::parse(&path).is_ok() {
                    listing.notes.insert(path);
                } else if include_assets && AssetPath::parse(&path).is_ok() {
                    listing.assets.insert(path);
                }
            },
        )?;
        Ok(listing)
    }

    pub fn list(&self) -> Result<BTreeSet<String>> {
        let mut paths = BTreeSet::new();
        let mut ignore = self.make_ignore_stack();
        walk_workspace_files(
            &self.directory,
            "",
            false,
            ignore.as_mut(),
            &mut |path, _| {
                if WorkspacePath::parse(&path).is_ok() {
                    paths.insert(path);
                }
            },
        )?;
        Ok(paths)
    }

    pub fn list_assets(&self) -> Result<BTreeSet<String>> {
        let mut paths = BTreeSet::new();
        let mut ignore = self.make_ignore_stack();
        walk_workspace_files(
            &self.directory,
            "",
            false,
            ignore.as_mut(),
            &mut |path, _| {
                if AssetPath::parse(&path).is_ok() {
                    paths.insert(path);
                }
            },
        )?;
        Ok(paths)
    }

    pub fn list_settings(&self) -> Result<BTreeSet<String>> {
        let mut paths = BTreeSet::new();
        let mut ignore = self.make_ignore_stack();
        walk_workspace_files(
            &self.directory,
            "",
            true,
            ignore.as_mut(),
            &mut |path, is_settings_file| {
                if is_settings_file && SettingsPath::parse(&path).is_ok() {
                    paths.insert(path);
                }
            },
        )?;
        Ok(paths)
    }

    pub fn read_settings(&self, path: &SettingsPath) -> Result<Option<String>> {
        match self.parent_str(path.as_str(), false) {
            Ok((parent, name)) => read_file(&parent, name),
            Err(error) if error.downcast_ref::<Errno>() == Some(&Errno::NOENT) => Ok(None),
            Err(error) => Err(error),
        }
    }

    pub fn project_settings(
        &self,
        id: Uuid,
        path: &SettingsPath,
        expected: Option<Hash>,
        text: &str,
    ) -> Result<ProjectionOutcome> {
        let (parent, name) = self.parent_str(path.as_str(), true)?;
        project_file(&parent, name, id, expected, text)
    }

    pub fn remove_settings_if_unmodified(
        &self,
        path: &SettingsPath,
        expected: Hash,
    ) -> Result<bool> {
        let (parent, name) = match self.parent_str(path.as_str(), false) {
            Ok(parts) => parts,
            Err(error) if error.downcast_ref::<Errno>() == Some(&Errno::NOENT) => return Ok(true),
            Err(error) => return Err(error),
        };
        match fingerprint(&parent, name)? {
            None => Ok(true),
            Some(current) if current == expected => {
                match fs::unlinkat(&parent, name, fs::AtFlags::empty()) {
                    Ok(()) | Err(Errno::NOENT) => Ok(true),
                    Err(error) => Err(error.into()),
                }
            }
            Some(_) => Ok(false),
        }
    }

    pub fn open_asset(&self, path: &AssetPath) -> Result<Option<File>> {
        match self.parent_str(path.as_str(), false) {
            Ok((parent, name)) => open_regular_file(&parent, name),
            Err(error) if error.downcast_ref::<Errno>() == Some(&Errno::NOENT) => Ok(None),
            Err(error) => Err(error),
        }
    }

    pub fn fingerprint_asset(&self, path: &AssetPath) -> Result<Option<(Hash, u64)>> {
        match self.parent_str(path.as_str(), false) {
            Ok((parent, name)) => stream_fingerprint(&parent, name),
            Err(error) if error.downcast_ref::<Errno>() == Some(&Errno::NOENT) => Ok(None),
            Err(error) => Err(error),
        }
    }

    pub fn project_asset_from_file(
        &self,
        id: Uuid,
        path: &AssetPath,
        expected: Option<Hash>,
        source_file: &Path,
        desired: Hash,
    ) -> Result<ProjectionOutcome> {
        let (parent, name) = self.parent_str(path.as_str(), true)?;
        let sibling = staged_name(id);
        let current = stream_fingerprint(&parent, name)?.map(|(h, _)| h);
        let displaced = stream_fingerprint(&parent, &sibling)?.map(|(h, _)| h);

        if current == Some(desired) {
            if displaced.is_none() {
                return Ok(ProjectionOutcome::Complete);
            }
            return finish_projection(&parent, sibling, displaced, expected, desired);
        }
        if current != expected {
            return Ok(ProjectionOutcome::ExternalEdit);
        }
        if displaced.is_some() && displaced != Some(desired) {
            return Ok(ProjectionOutcome::DisplacedExternalEdit { sibling });
        }
        if displaced.is_none() {
            let mut src = File::open(source_file)?;
            let fd = fs::openat(
                &parent,
                &sibling,
                OFlags::WRONLY | OFlags::CREATE | OFlags::EXCL | OFlags::NOFOLLOW | OFlags::CLOEXEC,
                Mode::RUSR | Mode::WUSR,
            )?;
            let mut staged = File::from(fd);
            std::io::copy(&mut src, &mut staged)?;
        }

        let flags = if expected.is_some() {
            RenameFlags::EXCHANGE
        } else {
            RenameFlags::NOREPLACE
        };
        match fs::renameat_with(&parent, &sibling, &parent, name, flags) {
            Ok(()) => {}
            Err(Errno::EXIST | Errno::NOENT) => return Ok(ProjectionOutcome::ExternalEdit),
            Err(error) => return Err(error.into()),
        }
        let displaced = stream_fingerprint(&parent, &sibling)?.map(|(h, _)| h);
        finish_projection(&parent, sibling, displaced, expected, desired)
    }

    pub fn remove_asset_if_unmodified(&self, path: &AssetPath, expected: Hash) -> Result<bool> {
        let (parent, name) = match self.parent_str(path.as_str(), false) {
            Ok(parts) => parts,
            Err(error) if error.downcast_ref::<Errno>() == Some(&Errno::NOENT) => return Ok(true),
            Err(error) => return Err(error),
        };
        match stream_fingerprint(&parent, name)?.map(|(h, _)| h) {
            None => Ok(true),
            Some(current) if current == expected => {
                match fs::unlinkat(&parent, name, fs::AtFlags::empty()) {
                    Ok(()) | Err(Errno::NOENT) => Ok(true),
                    Err(error) => Err(error.into()),
                }
            }
            Some(_) => Ok(false),
        }
    }

    /// The caller records a stable job ID and previous fingerprint before
    /// attempting projection. Retrying that job after a restart is safe.
    pub fn project(
        &self,
        id: Uuid,
        path: &WorkspacePath,
        expected: Option<Hash>,
        markdown: &str,
    ) -> Result<ProjectionOutcome> {
        let (parent, name) = self.parent(path, true)?;
        project_file(&parent, name, id, expected, markdown)
    }

    pub fn project_people(
        &self,
        id: Uuid,
        expected: Option<Hash>,
        text: &str,
    ) -> Result<ProjectionOutcome> {
        project_file(&self.directory, ".household.json", id, expected, text)
    }

    fn parent<'a>(&self, path: &'a WorkspacePath, create: bool) -> Result<(File, &'a str)> {
        self.parent_str(path.as_str(), create)
    }

    fn parent_str<'a>(&self, raw: &'a str, create: bool) -> Result<(File, &'a str)> {
        let (directories, name) = raw.rsplit_once('/').unwrap_or(("", raw));
        let mut current = self.directory.try_clone()?;
        for component in directories
            .split('/')
            .filter(|component| !component.is_empty())
        {
            let next = match fs::openat(&current, component, directory_flags(), Mode::empty()) {
                Ok(next) => next,
                Err(Errno::NOENT) if create => {
                    match fs::mkdirat(&current, component, Mode::RUSR | Mode::WUSR | Mode::XUSR) {
                        Ok(()) | Err(Errno::EXIST) => {}
                        Err(error) => return Err(error.into()),
                    }
                    fs::openat(&current, component, directory_flags(), Mode::empty())?
                }
                Err(error) => return Err(error.into()),
            };
            current = next.into();
        }
        Ok((current, name))
    }
}

fn project_file(
    parent: &File,
    name: &str,
    id: Uuid,
    expected: Option<Hash>,
    markdown: &str,
) -> Result<ProjectionOutcome> {
    let bytes = markdown.as_bytes();
    ensure!(
        bytes.len() <= MAX_MARKDOWN_BYTES,
        "file exceeds the workspace limit"
    );
    let sibling = staged_name(id);
    let desired = blake3::hash(bytes);
    let current = fingerprint(parent, name)?;
    let displaced = fingerprint(parent, &sibling)?;

    if current == Some(desired) {
        if displaced.is_none() {
            return Ok(ProjectionOutcome::Complete);
        }
        return finish_projection(parent, sibling, displaced, expected, desired);
    }
    if current != expected {
        return Ok(ProjectionOutcome::ExternalEdit);
    }
    if displaced.is_some() && displaced != Some(desired) {
        return Ok(ProjectionOutcome::DisplacedExternalEdit { sibling });
    }
    if displaced.is_none() {
        let fd = fs::openat(
            parent,
            &sibling,
            OFlags::WRONLY | OFlags::CREATE | OFlags::EXCL | OFlags::NOFOLLOW | OFlags::CLOEXEC,
            Mode::RUSR | Mode::WUSR,
        )?;
        let mut staged = File::from(fd);
        staged.write_all(bytes)?;
    }

    let flags = if expected.is_some() {
        RenameFlags::EXCHANGE
    } else {
        RenameFlags::NOREPLACE
    };
    match fs::renameat_with(parent, &sibling, parent, name, flags) {
        Ok(()) => {}
        Err(Errno::EXIST | Errno::NOENT) => return Ok(ProjectionOutcome::ExternalEdit),
        Err(error) => return Err(error.into()),
    }
    let displaced = fingerprint(parent, &sibling)?;
    finish_projection(parent, sibling, displaced, expected, desired)
}

fn staged_name(id: Uuid) -> String {
    format!(".household-write-{id}")
}

fn is_direct_attachment_candidate(asset: &AssetPath) -> bool {
    if asset.kind() != AttachmentKind::File {
        return true;
    }
    let leaf = asset
        .as_str()
        .rsplit_once('/')
        .map_or(asset.as_str(), |(_, l)| l);
    let Some((_, ext)) = leaf.rsplit_once('.') else {
        return false;
    };
    matches!(
        ext.to_ascii_lowercase().as_str(),
        "pdf" | "svg" | "mp4" | "mov" | "webm"
    )
}

fn walk_workspace_files<F: FnMut(String, bool)>(
    directory: &File,
    prefix: &str,
    include_settings: bool,
    mut ignore: Option<&mut IgnoreStack>,
    on_file: &mut F,
) -> Result<()> {
    let ignore_checkpoint = ignore
        .as_deref_mut()
        .map(|stack| stack.push_dir_gitignore(directory, prefix));
    let result = (|| -> Result<()> {
        for entry in fs::Dir::read_from(directory)? {
            let entry = entry?;
            let Ok(name) = entry.file_name().to_str() else {
                continue;
            };
            let normalized: String = name.nfc().collect();
            let is_settings_file = normalized == SETTINGS_FILE_NAME;
            if normalized.starts_with('.') && !(include_settings && is_settings_file) {
                continue;
            }
            let path = format!("{prefix}{normalized}");
            if path.len() > 1024 {
                continue;
            }
            let file_type = match entry.file_type() {
                fs::FileType::Unknown => {
                    match fs::statat(directory, name, fs::AtFlags::SYMLINK_NOFOLLOW) {
                        Ok(stat) => fs::FileType::from_raw_mode(stat.st_mode),
                        Err(Errno::NOENT | Errno::ACCESS) => continue,
                        Err(error) => return Err(error.into()),
                    }
                }
                known => known,
            };
            match file_type {
                fs::FileType::Directory if !normalized.starts_with('.') => {
                    if let Some(stack) = ignore.as_deref()
                        && stack.is_ignored(&path, true)
                    {
                        continue;
                    }
                    match fs::openat(directory, name, directory_flags(), Mode::empty()) {
                        Ok(fd) => walk_workspace_files(
                            &File::from(fd),
                            &format!("{path}/"),
                            include_settings,
                            ignore.as_deref_mut(),
                            on_file,
                        )?,
                        Err(Errno::NOENT | Errno::LOOP | Errno::NOTDIR | Errno::ACCESS) => continue,
                        Err(error) => return Err(error.into()),
                    }
                }
                fs::FileType::RegularFile => {
                    if !is_settings_file
                        && let Some(stack) = ignore.as_deref()
                        && stack.is_ignored(&path, false)
                    {
                        continue;
                    }
                    on_file(path, is_settings_file);
                }
                _ => {}
            }
        }
        Ok(())
    })();
    if let (Some(stack), Some(checkpoint)) = (ignore, ignore_checkpoint) {
        stack.pop_to(checkpoint);
    }
    result
}

fn directory_flags() -> OFlags {
    OFlags::RDONLY | OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC
}

fn read_file(directory: &File, name: &str) -> Result<Option<String>> {
    let fd = match fs::openat(
        directory,
        name,
        OFlags::RDONLY | OFlags::NONBLOCK | OFlags::NOFOLLOW | OFlags::CLOEXEC,
        Mode::empty(),
    ) {
        Ok(fd) => fd,
        Err(Errno::NOENT) => return Ok(None),
        Err(error) => return Err(error.into()),
    };
    let file = File::from(fd);
    ensure!(
        file.metadata()?.is_file(),
        "workspace entry is not a regular file"
    );
    let mut markdown = String::new();
    file.take((MAX_MARKDOWN_BYTES + 1) as u64)
        .read_to_string(&mut markdown)?;
    ensure!(
        markdown.len() <= MAX_MARKDOWN_BYTES,
        "Markdown exceeds the workspace limit"
    );
    Ok(Some(markdown))
}

fn open_regular_file(directory: &File, name: &str) -> Result<Option<File>> {
    let fd = match fs::openat(
        directory,
        name,
        OFlags::RDONLY | OFlags::NONBLOCK | OFlags::NOFOLLOW | OFlags::CLOEXEC,
        Mode::empty(),
    ) {
        Ok(fd) => fd,
        Err(Errno::NOENT) => return Ok(None),
        Err(error) => return Err(error.into()),
    };
    let file = File::from(fd);
    ensure!(
        file.metadata()?.is_file(),
        "workspace entry is not a regular file"
    );
    Ok(Some(file))
}

fn stream_fingerprint(directory: &File, name: &str) -> Result<Option<(Hash, u64)>> {
    let Some(mut file) = open_regular_file(directory, name)? else {
        return Ok(None);
    };
    let mut hasher = blake3::Hasher::new();
    let mut buf = [0u8; 64 * 1024];
    let mut total = 0u64;
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
        total += n as u64;
    }
    Ok(Some((hasher.finalize(), total)))
}

fn fingerprint(directory: &File, name: &str) -> Result<Option<Hash>> {
    Ok(read_file(directory, name)?.map(|markdown| blake3::hash(markdown.as_bytes())))
}

fn finish_projection(
    parent: &File,
    sibling: String,
    displaced: Option<Hash>,
    expected: Option<Hash>,
    desired: Hash,
) -> Result<ProjectionOutcome> {
    if let Some(displaced) = displaced {
        if Some(displaced) != expected && displaced != desired {
            return Ok(ProjectionOutcome::DisplacedExternalEdit { sibling });
        }
        fs::unlinkat(parent, &sibling, fs::AtFlags::empty())?;
    }
    Ok(ProjectionOutcome::Complete)
}
