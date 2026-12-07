use std::{
    collections::BTreeSet,
    fs::File,
    io::{Read, Write},
    path::Path,
};

use anyhow::{Result, ensure};
use blake3::Hash;
use notes_peer::workspace_path::WorkspacePath;
use rustix::{
    fs::{self, Mode, OFlags, RenameFlags},
    io::Errno,
};
use uuid::Uuid;

const MAX_MARKDOWN_BYTES: usize = 8 * 1024 * 1024;

pub struct MarkdownRoot {
    directory: File,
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
            parent.sync_all()?;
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
                    Ok(()) | Err(Errno::NOENT) => {
                        parent.sync_all()?;
                        Ok(true)
                    }
                    Err(error) => Err(error.into()),
                }
            }
            Some(_) => Ok(false),
        }
    }

    pub fn list(&self) -> Result<BTreeSet<String>> {
        let mut paths = BTreeSet::new();
        list_markdown(&self.directory, "", &mut paths)?;
        Ok(paths)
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
        let (directories, name) = path
            .as_str()
            .rsplit_once('/')
            .unwrap_or(("", path.as_str()));
        let mut current = self.directory.try_clone()?;
        for component in directories
            .split('/')
            .filter(|component| !component.is_empty())
        {
            let next = match fs::openat(&current, component, directory_flags(), Mode::empty()) {
                Ok(next) => next,
                Err(Errno::NOENT) if create => {
                    match fs::mkdirat(&current, component, Mode::RUSR | Mode::WUSR | Mode::XUSR) {
                        Ok(()) => current.sync_all()?,
                        Err(Errno::EXIST) => {}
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
    ensure!(
        markdown.len() <= MAX_MARKDOWN_BYTES,
        "file exceeds the workspace limit"
    );
    let sibling = staged_name(id);
    let desired = blake3::hash(markdown.as_bytes());
    let current = fingerprint(parent, name)?;
    let displaced = fingerprint(parent, &sibling)?;

    if current == Some(desired) {
        let fd = fs::openat(
            parent,
            name,
            OFlags::RDONLY | OFlags::NONBLOCK | OFlags::NOFOLLOW | OFlags::CLOEXEC,
            Mode::empty(),
        )?;
        File::from(fd).sync_all()?;
        parent.sync_all()?;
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
        staged.write_all(markdown.as_bytes())?;
        staged.sync_all()?;
        parent.sync_all()?;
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
    parent.sync_all()?;
    let displaced = fingerprint(parent, &sibling)?;
    finish_projection(parent, sibling, displaced, expected, desired)
}
fn staged_name(id: Uuid) -> String {
    format!(".household-write-{id}")
}

fn list_markdown(directory: &File, prefix: &str, paths: &mut BTreeSet<String>) -> Result<()> {
    for entry in fs::Dir::read_from(directory)? {
        let entry = entry?;
        let Ok(name) = entry.file_name().to_str() else {
            continue;
        };
        if name.starts_with('.') {
            continue;
        }
        let path = format!("{prefix}{name}");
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
        parent.sync_all()?;
    }
    Ok(ProjectionOutcome::Complete)
}
