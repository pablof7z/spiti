use std::{
    collections::BTreeSet,
    fs::File,
    io::{Read, Write},
    path::Path,
};

use anyhow::{Result, ensure};
use blake3::Hash;
use rustix::{
    fs::{self, Mode, OFlags, RenameFlags},
    io::Errno,
};
use unicode_normalization::UnicodeNormalization;
use uuid::Uuid;

use crate::workspace_path::{AssetPath, SETTINGS_FILE_NAME, SettingsPath, WorkspacePath};

pub(crate) const MAX_MARKDOWN_BYTES: usize = 8 * 1024 * 1024;
pub(crate) const MAX_ASSET_BYTES: usize = 6 * 1024 * 1024;

pub struct MarkdownRoot {
    directory: File,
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
        let directory = fs::open(path, directory_flags(), Mode::empty())?;
        Ok(Self {
            directory: directory.into(),
        })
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

    pub fn validate_writable_asset(&self, path: &AssetPath, bytes: &[u8]) -> Result<()> {
        ensure!(
            bytes.len() <= MAX_ASSET_BYTES,
            "File exceeds the workspace limit"
        );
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
        let mut listing = WorkspaceDiskListing::default();
        list_all_files(&self.directory, "", &mut listing)?;
        Ok(listing)
    }

    pub fn list(&self) -> Result<BTreeSet<String>> {
        let mut paths = BTreeSet::new();
        list_markdown(&self.directory, "", &mut paths)?;
        Ok(paths)
    }

    pub fn list_assets(&self) -> Result<BTreeSet<String>> {
        let mut paths = BTreeSet::new();
        list_asset_files(&self.directory, "", &mut paths)?;
        Ok(paths)
    }

    pub fn list_settings(&self) -> Result<BTreeSet<String>> {
        let mut paths = BTreeSet::new();
        list_settings_files(&self.directory, "", &mut paths)?;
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

    pub fn read_bytes(&self, path: &AssetPath) -> Result<Option<Vec<u8>>> {
        match self.parent_str(path.as_str(), false) {
            Ok((parent, name)) => read_file_bytes(&parent, name, MAX_ASSET_BYTES),
            Err(error) if error.downcast_ref::<Errno>() == Some(&Errno::NOENT) => Ok(None),
            Err(error) => Err(error),
        }
    }

    pub fn project_bytes(
        &self,
        id: Uuid,
        path: &AssetPath,
        expected: Option<Hash>,
        bytes: &[u8],
    ) -> Result<ProjectionOutcome> {
        let (parent, name) = self.parent_str(path.as_str(), true)?;
        project_bytes_file(&parent, name, id, expected, bytes, MAX_ASSET_BYTES)
    }

    pub fn remove_asset_if_unmodified(&self, path: &AssetPath, expected: Hash) -> Result<bool> {
        let (parent, name) = match self.parent_str(path.as_str(), false) {
            Ok(parts) => parts,
            Err(error) if error.downcast_ref::<Errno>() == Some(&Errno::NOENT) => return Ok(true),
            Err(error) => return Err(error),
        };
        match fingerprint_bytes(&parent, name, MAX_ASSET_BYTES)? {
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
    project_bytes_file(
        parent,
        name,
        id,
        expected,
        markdown.as_bytes(),
        MAX_MARKDOWN_BYTES,
    )
}

fn project_bytes_file(
    parent: &File,
    name: &str,
    id: Uuid,
    expected: Option<Hash>,
    bytes: &[u8],
    max_bytes: usize,
) -> Result<ProjectionOutcome> {
    ensure!(bytes.len() <= max_bytes, "file exceeds the workspace limit");
    let sibling = staged_name(id);
    let desired = blake3::hash(bytes);
    let current = fingerprint_bytes(parent, name, max_bytes)?;
    let displaced = fingerprint_bytes(parent, &sibling, max_bytes)?;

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
    let displaced = fingerprint_bytes(parent, &sibling, max_bytes)?;
    finish_projection(parent, sibling, displaced, expected, desired)
}

fn staged_name(id: Uuid) -> String {
    format!(".household-write-{id}")
}

fn list_all_files(
    directory: &File,
    prefix: &str,
    listing: &mut WorkspaceDiskListing,
) -> Result<()> {
    for entry in fs::Dir::read_from(directory)? {
        let entry = entry?;
        let Ok(name) = entry.file_name().to_str() else {
            continue;
        };
        let normalized: String = name.nfc().collect();
        let is_settings_file = normalized == SETTINGS_FILE_NAME;
        if normalized.starts_with('.') && !is_settings_file {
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
                    Err(Errno::NOENT) => continue,
                    Err(error) => return Err(error.into()),
                }
            }
            known => known,
        };
        match file_type {
            fs::FileType::Directory if !normalized.starts_with('.') => {
                match fs::openat(directory, name, directory_flags(), Mode::empty()) {
                    Ok(fd) => list_all_files(&File::from(fd), &format!("{path}/"), listing)?,
                    Err(Errno::NOENT | Errno::LOOP | Errno::NOTDIR) => continue,
                    Err(error) => return Err(error.into()),
                }
            }
            fs::FileType::RegularFile if is_settings_file => {
                if SettingsPath::parse(&path).is_ok() {
                    listing.settings.insert(path);
                }
            }
            fs::FileType::RegularFile if !normalized.starts_with('.') => {
                if WorkspacePath::parse(&path).is_ok() {
                    listing.notes.insert(path.clone());
                }
                if AssetPath::parse(&path).is_ok() {
                    listing.assets.insert(path);
                }
            }
            _ => {}
        }
    }
    Ok(())
}

fn list_markdown(directory: &File, prefix: &str, paths: &mut BTreeSet<String>) -> Result<()> {
    for entry in fs::Dir::read_from(directory)? {
        let entry = entry?;
        let Ok(name) = entry.file_name().to_str() else {
            continue;
        };
        let normalized: String = name.nfc().collect();
        if normalized.starts_with('.') {
            continue;
        }
        let path = format!("{prefix}{normalized}");
        if path.len() > 1024 {
            continue;
        }
        let stat = match fs::statat(directory, name, fs::AtFlags::SYMLINK_NOFOLLOW) {
            Ok(stat) => stat,
            Err(Errno::NOENT) => continue,
            Err(error) => return Err(error.into()),
        };
        match fs::FileType::from_raw_mode(stat.st_mode) {
            fs::FileType::Directory => {
                match fs::openat(directory, name, directory_flags(), Mode::empty()) {
                    Ok(fd) => list_markdown(&File::from(fd), &format!("{path}/"), paths)?,
                    Err(Errno::NOENT | Errno::LOOP | Errno::NOTDIR) => continue,
                    Err(error) => return Err(error.into()),
                }
            }
            fs::FileType::RegularFile if WorkspacePath::parse(&path).is_ok() => {
                paths.insert(path);
            }
            _ => {}
        }
    }
    Ok(())
}

fn list_asset_files(directory: &File, prefix: &str, paths: &mut BTreeSet<String>) -> Result<()> {
    for entry in fs::Dir::read_from(directory)? {
        let entry = entry?;
        let Ok(name) = entry.file_name().to_str() else {
            continue;
        };
        let normalized: String = name.nfc().collect();
        if normalized.starts_with('.') {
            continue;
        }
        let path = format!("{prefix}{normalized}");
        if path.len() > 1024 {
            continue;
        }
        let stat = match fs::statat(directory, name, fs::AtFlags::SYMLINK_NOFOLLOW) {
            Ok(stat) => stat,
            Err(Errno::NOENT) => continue,
            Err(error) => return Err(error.into()),
        };
        match fs::FileType::from_raw_mode(stat.st_mode) {
            fs::FileType::Directory => {
                match fs::openat(directory, name, directory_flags(), Mode::empty()) {
                    Ok(fd) => list_asset_files(&File::from(fd), &format!("{path}/"), paths)?,
                    Err(Errno::NOENT | Errno::LOOP | Errno::NOTDIR) => continue,
                    Err(error) => return Err(error.into()),
                }
            }
            fs::FileType::RegularFile if AssetPath::parse(&path).is_ok() => {
                paths.insert(path);
            }
            _ => {}
        }
    }
    Ok(())
}

fn list_settings_files(directory: &File, prefix: &str, paths: &mut BTreeSet<String>) -> Result<()> {
    for entry in fs::Dir::read_from(directory)? {
        let entry = entry?;
        let Ok(name) = entry.file_name().to_str() else {
            continue;
        };
        let normalized: String = name.nfc().collect();
        let is_settings_file = normalized == SETTINGS_FILE_NAME;
        if normalized.starts_with('.') && !is_settings_file {
            continue;
        }
        let path = format!("{prefix}{normalized}");
        if path.len() > 1024 {
            continue;
        }
        let stat = match fs::statat(directory, name, fs::AtFlags::SYMLINK_NOFOLLOW) {
            Ok(stat) => stat,
            Err(Errno::NOENT) => continue,
            Err(error) => return Err(error.into()),
        };
        match fs::FileType::from_raw_mode(stat.st_mode) {
            fs::FileType::Directory if !is_settings_file => {
                match fs::openat(directory, name, directory_flags(), Mode::empty()) {
                    Ok(fd) => list_settings_files(&File::from(fd), &format!("{path}/"), paths)?,
                    Err(Errno::NOENT | Errno::LOOP | Errno::NOTDIR) => continue,
                    Err(error) => return Err(error.into()),
                }
            }
            fs::FileType::RegularFile if is_settings_file && SettingsPath::parse(&path).is_ok() => {
                paths.insert(path);
            }
            _ => {}
        }
    }
    Ok(())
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

fn read_file_bytes(directory: &File, name: &str, max_bytes: usize) -> Result<Option<Vec<u8>>> {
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
    let mut bytes = Vec::new();
    file.take((max_bytes + 1) as u64).read_to_end(&mut bytes)?;
    ensure!(bytes.len() <= max_bytes, "File exceeds the workspace limit");
    Ok(Some(bytes))
}

fn fingerprint(directory: &File, name: &str) -> Result<Option<Hash>> {
    Ok(read_file(directory, name)?.map(|markdown| blake3::hash(markdown.as_bytes())))
}

fn fingerprint_bytes(directory: &File, name: &str, max_bytes: usize) -> Result<Option<Hash>> {
    Ok(read_file_bytes(directory, name, max_bytes)?.map(|bytes| blake3::hash(&bytes)))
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
