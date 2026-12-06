use std::{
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

    /// The caller records a stable job ID and previous fingerprint before
    /// attempting projection. Retrying that job after a restart is safe.
    pub fn project(
        &self,
        id: Uuid,
        path: &WorkspacePath,
        expected: Option<Hash>,
        markdown: &str,
    ) -> Result<ProjectionOutcome> {
        ensure!(
            markdown.len() <= MAX_MARKDOWN_BYTES,
            "Markdown exceeds the workspace limit"
        );
        let (parent, name) = self.parent(path, true)?;
        let sibling = format!(".household-write-{id}");
        let desired = blake3::hash(markdown.as_bytes());
        let current = fingerprint(&parent, name)?;
        let displaced = fingerprint(&parent, &sibling)?;

        if current == Some(desired) {
            let fd = fs::openat(
                &parent,
                name,
                OFlags::RDONLY | OFlags::NONBLOCK | OFlags::NOFOLLOW | OFlags::CLOEXEC,
                Mode::empty(),
            )?;
            File::from(fd).sync_all()?;
            parent.sync_all()?;
            return finish_projection(&parent, sibling, displaced, expected, desired);
        }
        if current != expected {
            return Ok(ProjectionOutcome::ExternalEdit);
        }
        if displaced.is_some() && displaced != Some(desired) {
            return Ok(ProjectionOutcome::DisplacedExternalEdit { sibling });
        }
        if displaced.is_none() {
            let fd = fs::openat(
                &parent,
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
        match fs::renameat_with(&parent, &sibling, &parent, name, flags) {
            Ok(()) => {}
            Err(Errno::EXIST | Errno::NOENT) => return Ok(ProjectionOutcome::ExternalEdit),
            Err(error) => return Err(error.into()),
        }
        parent.sync_all()?;
        let displaced = fingerprint(&parent, &sibling)?;
        finish_projection(&parent, sibling, displaced, expected, desired)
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
