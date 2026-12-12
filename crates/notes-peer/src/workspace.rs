use std::collections::{BTreeMap, BTreeSet, HashSet};

use anyhow::{Context, Result, bail, ensure};
use loro::{LoroDoc, LoroValue, VersionVector};
use uuid::Uuid;

use crate::{
    checkpoint::CheckpointStore,
    group::{PeerAuthor, People},
    workspace_path::{AssetPath, WorkspacePath},
};

pub fn remote_version_token(
    vv: &VersionVector,
    local_author: u64,
    local_fork_authors: &HashSet<u64>,
    current_member_id: Option<Uuid>,
    people: Option<&People>,
) -> String {
    let mut entries: Vec<(u64, i32)> = vv
        .iter()
        .filter_map(|(&peer_id, &counter)| {
            if counter <= 0 || peer_id == local_author || local_fork_authors.contains(&peer_id) {
                return None;
            }
            if let (Some(member_id), Some(people)) = (current_member_id, people)
                && matches!(
                    people.author_for_peer_id(peer_id),
                    Some(PeerAuthor::Person(person)) if person.id == member_id
                )
            {
                return None;
            }
            Some((peer_id, counter))
        })
        .collect();
    entries.sort_unstable_by_key(|(peer_id, _)| *peer_id);
    entries
        .into_iter()
        .map(|(peer_id, counter)| format!("{peer_id}:{counter}"))
        .collect::<Vec<_>>()
        .join(",")
}

pub const CATALOG_ROOM: &str = "catalog";
pub const ASSETS_ROOM: &str = "assets";
const PATHS: &str = "paths";
const TOMBSTONES: &str = "tombstones";

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct CatalogEntry {
    pub document: Uuid,
    pub path: WorkspacePath,
}

pub struct Catalog {
    paths: BTreeMap<Uuid, WorkspacePath>,
    tombstones: BTreeSet<Uuid>,
}

impl Catalog {
    pub fn load(document: &LoroDoc) -> Result<Self> {
        let LoroValue::Map(paths) = document.get_map(PATHS).get_deep_value() else {
            bail!("invalid workspace catalog");
        };
        let LoroValue::Map(tombstones) = document.get_map(TOMBSTONES).get_deep_value() else {
            bail!("invalid workspace tombstones");
        };
        let paths = paths
            .iter()
            .map(|(key, value)| {
                let id = canonical_id(key)?;
                let LoroValue::String(path) = value else {
                    bail!("invalid catalog entry");
                };
                Ok((id, WorkspacePath::parse(path)?))
            })
            .collect::<Result<BTreeMap<_, _>>>()?;
        let tombstones = tombstones
            .iter()
            .map(|(key, value)| {
                let id = canonical_id(key)?;
                ensure!(matches!(value, LoroValue::Bool(true)), "invalid tombstone");
                Ok(id)
            })
            .collect::<Result<BTreeSet<_>>>()?;
        Ok(Self { paths, tombstones })
    }

    /// Reject changes that try to rewrite a path claim or erase a tombstone.
    pub fn validate_successor(&self, candidate: &Self) -> Result<()> {
        ensure!(
            self.tombstones.is_subset(&candidate.tombstones),
            "catalog removed a tombstone"
        );
        for (id, path) in &self.paths {
            ensure!(
                candidate.paths.get(id) == Some(path),
                "catalog changed an existing path"
            );
        }
        Ok(())
    }

    pub fn insert(&self, document: &LoroDoc, id: Uuid, path: &WorkspacePath) -> Result<()> {
        ensure!(
            !self.paths.contains_key(&id) && !self.tombstones.contains(&id),
            "document ID is already in use"
        );
        document
            .get_map(PATHS)
            .insert(&id.to_string(), path.as_str())?;
        document.commit();
        Ok(())
    }

    pub fn delete(&self, document: &LoroDoc, id: Uuid) -> Result<()> {
        self.paths.get(&id).context("unknown workspace document")?;
        document.get_map(TOMBSTONES).insert(&id.to_string(), true)?;
        document.commit();
        Ok(())
    }

    pub fn entries(&self) -> impl Iterator<Item = CatalogEntry> + '_ {
        self.paths
            .iter()
            .filter(|(id, _)| !self.tombstones.contains(id))
            .map(|(id, path)| CatalogEntry {
                document: *id,
                path: path.clone(),
            })
    }

    pub(crate) fn note_rooms(&self, store: &CheckpointStore) -> Result<Vec<(bool, String)>> {
        let mut rooms = self
            .entries()
            .map(|entry| {
                let room = format!("note/{}", entry.document);
                let available = store.has_document(&room)?;
                let is_home = entry.path.as_str().eq_ignore_ascii_case("README.md");
                Ok((available, !is_home, room))
            })
            .collect::<Result<Vec<_>>>()?;
        // The on-disk checkpoints are the resume cursor. Fetch missing notes
        // first, but still exchange known notes to pick up concurrent edits.
        rooms.sort_by_key(|(available, not_home, _)| (*available, *not_home));
        Ok(rooms.into_iter().map(|(available, _, room)| (available, room)).collect())
    }

    pub fn tombstoned_entries(&self) -> impl Iterator<Item = CatalogEntry> + '_ {
        self.paths
            .iter()
            .filter(|(id, _)| self.tombstones.contains(id))
            .map(|(id, path)| CatalogEntry {
                document: *id,
                path: path.clone(),
            })
    }

    pub fn claims(&self) -> BTreeMap<String, Vec<CatalogEntry>> {
        let mut claims = BTreeMap::<String, Vec<CatalogEntry>>::new();
        for entry in self.entries() {
            claims
                .entry(entry.path.comparison_key())
                .or_default()
                .push(entry);
        }
        claims
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct AssetEntry {
    pub document: Uuid,
    pub path: AssetPath,
}

pub struct AssetsCatalog {
    paths: BTreeMap<Uuid, AssetPath>,
    tombstones: BTreeSet<Uuid>,
}

impl AssetsCatalog {
    pub fn load(document: &LoroDoc) -> Result<Self> {
        let LoroValue::Map(paths) = document.get_map(PATHS).get_deep_value() else {
            bail!("invalid assets catalog");
        };
        let LoroValue::Map(tombstones) = document.get_map(TOMBSTONES).get_deep_value() else {
            bail!("invalid assets tombstones");
        };
        let paths = paths
            .iter()
            .map(|(key, value)| {
                let id = canonical_id(key)?;
                let LoroValue::String(path) = value else {
                    bail!("invalid asset catalog entry");
                };
                Ok((id, AssetPath::parse(path)?))
            })
            .collect::<Result<BTreeMap<_, _>>>()?;
        let tombstones = tombstones
            .iter()
            .map(|(key, value)| {
                let id = canonical_id(key)?;
                ensure!(matches!(value, LoroValue::Bool(true)), "invalid tombstone");
                Ok(id)
            })
            .collect::<Result<BTreeSet<_>>>()?;
        Ok(Self { paths, tombstones })
    }

    pub fn validate_successor(&self, candidate: &Self) -> Result<()> {
        ensure!(
            self.tombstones.is_subset(&candidate.tombstones),
            "assets catalog removed a tombstone"
        );
        for (id, path) in &self.paths {
            ensure!(
                candidate.paths.get(id) == Some(path),
                "assets catalog changed an existing path"
            );
        }
        Ok(())
    }

    pub fn insert(&self, document: &LoroDoc, id: Uuid, path: &AssetPath) -> Result<()> {
        ensure!(
            !self.paths.contains_key(&id) && !self.tombstones.contains(&id),
            "asset ID is already in use"
        );
        document
            .get_map(PATHS)
            .insert(&id.to_string(), path.as_str())?;
        document.commit();
        Ok(())
    }

    pub fn tombstone(&self, document: &LoroDoc, id: Uuid) -> Result<()> {
        ensure!(self.paths.contains_key(&id), "unknown asset ID");
        document.get_map(TOMBSTONES).insert(&id.to_string(), true)?;
        document.commit();
        Ok(())
    }

    pub fn entries(&self) -> impl Iterator<Item = AssetEntry> + '_ {
        self.paths
            .iter()
            .filter(|(id, _)| !self.tombstones.contains(id))
            .map(|(id, path)| AssetEntry {
                document: *id,
                path: path.clone(),
            })
    }

    pub fn tombstoned_entries(&self) -> impl Iterator<Item = AssetEntry> + '_ {
        self.paths
            .iter()
            .filter(|(id, _)| self.tombstones.contains(id))
            .map(|(id, path)| AssetEntry {
                document: *id,
                path: path.clone(),
            })
    }

    pub fn claims(&self) -> BTreeMap<String, Vec<AssetEntry>> {
        let mut claims = BTreeMap::<String, Vec<AssetEntry>>::new();
        for entry in self.entries() {
            claims
                .entry(entry.path.comparison_key())
                .or_default()
                .push(entry);
        }
        claims
    }
}

fn canonical_id(value: &str) -> Result<Uuid> {
    let id = Uuid::parse_str(value)?;
    ensure!(id.to_string() == value, "noncanonical document ID");
    Ok(id)
}
