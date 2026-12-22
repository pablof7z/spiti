//! Membership shared by the peers of one notes group.

use std::{
    collections::{BTreeMap, BTreeSet},
    net::SocketAddr,
};

use anyhow::{Context, Result, ensure};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use iroh::{EndpointAddr, EndpointId, SecretKey};
use loro::{LoroDoc, LoroValue, ValueOrContainer};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::{checkpoint::CheckpointStore, path_scope::PathScope};

pub const PEOPLE_ROOM: &str = ".household.json";
const GROUP: &str = "group";
const IDENTITY: &str = "identity";
const AUTO_HIDE_PROPERTIES: &str = "auto_hide_properties";
const PEOPLE: &str = "people";
const PEERS: &str = "peers";
const PEER_SCOPES: &str = "peer_scopes";
const AVATARS: &str = "avatars";
const REVOKED_PEOPLE: &str = "revoked_people";
const REVOKED_PEERS: &str = "revoked_peers";
const HIDDEN_PEOPLE: &str = "hidden_people";
const NOSTR_MEMBERS: &str = "nostr_members";
const NOSTR_MEMBER_ACTIVE: &str = "nostr_member_active";
const NOSTR_PEERS: &str = "nostr_peers";
const NOSTR_LORO_PEERS: &str = "nostr_loro_peers";
const MAX_INVITE: usize = 2048;
pub const MAX_AVATAR_BYTES: usize = 128 * 1024;
pub const DEFAULT_AUTO_HIDE_PROPERTIES: &[&str] = &["short-description", "description"];
static UNRESTRICTED_SCOPE: PathScope = PathScope::unrestricted();

pub fn default_auto_hide_properties() -> Vec<String> {
    DEFAULT_AUTO_HIDE_PROPERTIES
        .iter()
        .map(|key| (*key).to_owned())
        .collect()
}

pub fn normalize_property_keys(keys: &[String]) -> Result<Vec<String>> {
    let mut normalized = Vec::with_capacity(keys.len());
    let mut seen = std::collections::BTreeSet::new();
    for raw in keys {
        let trimmed = label(raw)?;
        let canonical = crate::property_schema::normalize_property_key_str(trimmed);
        if seen.insert(canonical) {
            normalized.push(trimmed.to_owned());
        }
    }
    Ok(normalized)
}
pub fn create(
    store: &mut CheckpointStore,
    name: &str,
    endpoint: EndpointId,
    display_name: &str,
) -> Result<Group> {
    let group = Group {
        id: Uuid::new_v4(),
        name: label(name)?.to_owned(),
    };
    let checkpoint = store.load(PEOPLE_ROOM)?;
    People::initialize(&checkpoint.document, &group)?;
    let person = GroupPerson {
        id: Uuid::new_v4(),
        name: label(display_name)?.to_owned(),
        detail: None,
    };
    People::put_person(&checkpoint.document, &person)?;
    let author = store.author();
    let mut extra_loro_peer_ids: Vec<u64> = store
        .local_fork_authors()?
        .into_iter()
        .filter(|id| *id != author)
        .collect();
    extra_loro_peer_ids.sort_unstable();
    People::put_peer(
        &checkpoint.document,
        &GroupPeer {
            endpoint,
            person: Some(person.id),
            loro_peer_id: Some(author),
            extra_loro_peer_ids,
            device_id: None,
            device_name: None,
            device_class: None,
        },
    )?;
    if store.contains(crate::workspace::CATALOG_ROOM)? {
        store.save(PEOPLE_ROOM, &checkpoint)?;
    } else {
        let catalog = store.load(crate::workspace::CATALOG_ROOM)?;
        store.save_all(&[
            (PEOPLE_ROOM, &checkpoint),
            (crate::workspace::CATALOG_ROOM, &catalog),
        ])?;
    }
    Ok(group)
}

pub fn issue(
    store: &mut CheckpointStore,
    issuer: EndpointId,
    name: Option<&str>,
) -> Result<GroupInvite> {
    issue_with_receipt(store, issuer, name, None)
}

pub(crate) fn issue_named_once(
    store: &mut CheckpointStore,
    issuer: EndpointId,
    name: &str,
) -> Result<GroupInvite> {
    let name = label(name)?;
    let receipt = format!("cli-invite:{name}");
    issue_with_receipt(store, issuer, Some(name), Some(&receipt))
}

fn issue_with_receipt(
    store: &mut CheckpointStore,
    issuer: EndpointId,
    name: Option<&str>,
    receipt: Option<&str>,
) -> Result<GroupInvite> {
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let roster = People::load(&checkpoint.document)?;
    let inviting_peer = roster
        .is_active_peer(&issuer)
        .then(|| roster.peers.get(&issuer))
        .flatten()
        .context("only a group member can invite")?;
    if let Some(receipt) = receipt
        && let Some(token) = store.setting(receipt)?
    {
        let invite = GroupInvite::decode(std::str::from_utf8(&token)?)?;
        ensure!(
            roster.is_active_peer(&invite.secret().public()),
            "this invitation was revoked; use a different recipient label for a new invitation"
        );
        return Ok(invite);
    }
    let person = name
        .map(|value| {
            label(value).map(|name| GroupPerson {
                id: Uuid::new_v4(),
                name: name.to_owned(),
                detail: None,
            })
        })
        .transpose()?;
    if let Some(person) = person.as_ref() {
        People::put_person(&checkpoint.document, person)?;
    }
    let key = SecretKey::generate();
    People::put_peer(
        &checkpoint.document,
        &GroupPeer {
            endpoint: key.public(),
            person: person.map(|entry| entry.id),
            loro_peer_id: None,
            extra_loro_peer_ids: Vec::new(),
            device_id: None,
            device_name: None,
            device_class: None,
        },
    )?;
    let invite =
        GroupInvite {
            group: roster.group.clone(),
            key: key.to_bytes(),
            contact: std::iter::once(inviting_peer)
                .chain(roster.peers.values().filter(|peer| {
                    peer.endpoint != issuer && roster.is_active_peer(&peer.endpoint)
                }))
                .take(8)
                .map(|peer| peer.endpoint)
                .collect(),
            loopback: None,
        };
    let token = invite.encode()?;
    if let Some(receipt) = receipt {
        store.save_with_settings(
            &[(PEOPLE_ROOM, &checkpoint)],
            &[(receipt, token.as_bytes())],
        )?;
    } else {
        store.save(PEOPLE_ROOM, &checkpoint)?;
    }
    Ok(invite)
}

pub fn rename_person(
    store: &mut CheckpointStore,
    endpoint: EndpointId,
    display_name: &str,
) -> Result<()> {
    let trimmed = label(display_name)?;
    if !store.contains(PEOPLE_ROOM)? {
        return Ok(());
    }
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let roster = People::load(&checkpoint.document)?;
    let peer = roster
        .active_peer(&endpoint)
        .context("only a group member can update their display name")?;
    let Some(person_id) = peer.person else {
        return Ok(());
    };
    let mut person = roster
        .people
        .get(&person_id)
        .cloned()
        .context("member record is missing")?;
    if person.name == trimmed {
        return Ok(());
    }
    person.name = trimmed.to_owned();
    People::put_person(&checkpoint.document, &person)?;
    store.save(PEOPLE_ROOM, &checkpoint)?;
    Ok(())
}

pub fn set_person_avatar(
    store: &mut CheckpointStore,
    endpoint: EndpointId,
    avatar: Option<&[u8]>,
) -> Result<()> {
    if let Some(bytes) = avatar {
        ensure!(
            !bytes.is_empty() && bytes.len() <= MAX_AVATAR_BYTES,
            "avatar size is out of bounds"
        );
    }
    if !store.contains(PEOPLE_ROOM)? {
        return Ok(());
    }
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let roster = People::load(&checkpoint.document)?;
    let peer = roster
        .active_peer(&endpoint)
        .context("only a group member can update their avatar")?;
    let Some(person_id) = peer.person else {
        return Ok(());
    };
    ensure!(
        roster.people.contains_key(&person_id),
        "member record is missing"
    );
    match avatar {
        Some(bytes) => {
            if roster.avatars.get(&person_id).map(Vec::as_slice) == Some(bytes) {
                return Ok(());
            }
            checkpoint
                .document
                .get_map(AVATARS)
                .insert(&person_id.to_string(), LoroValue::from(bytes.to_vec()))?;
        }
        None => {
            if !roster.avatars.contains_key(&person_id) {
                return Ok(());
            }
            checkpoint
                .document
                .get_map(AVATARS)
                .delete(&person_id.to_string())?;
        }
    }
    checkpoint.document.commit();
    store.save(PEOPLE_ROOM, &checkpoint)?;
    Ok(())
}

pub fn rename_group(
    store: &mut CheckpointStore,
    endpoint: EndpointId,
    name: &str,
) -> Result<Group> {
    let trimmed = label(name)?;
    ensure!(
        store.contains(PEOPLE_ROOM)?,
        "this device is not linked to a group"
    );
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let roster = People::load(&checkpoint.document)?;
    ensure!(
        roster.is_active_peer(&endpoint),
        "only a group member can rename the group"
    );
    let mut group = roster.group;
    if group.name == trimmed {
        return Ok(group);
    }
    group.name = trimmed.to_owned();
    write(&checkpoint.document, GROUP, IDENTITY, &group)?;
    store.save(PEOPLE_ROOM, &checkpoint)?;
    Ok(group)
}

pub fn set_auto_hide_properties(
    store: &mut CheckpointStore,
    endpoint: EndpointId,
    keys: &[String],
) -> Result<Vec<String>> {
    let normalized = normalize_property_keys(keys)?;
    ensure!(
        store.contains(PEOPLE_ROOM)?,
        "this device is not linked to a group"
    );
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let roster = People::load(&checkpoint.document)?;
    ensure!(
        roster.is_active_peer(&endpoint),
        "only a group member can update group properties"
    );
    if read::<Vec<String>>(&checkpoint.document, GROUP, AUTO_HIDE_PROPERTIES)?.as_ref()
        == Some(&normalized)
    {
        return Ok(normalized);
    }
    write(
        &checkpoint.document,
        GROUP,
        AUTO_HIDE_PROPERTIES,
        &normalized,
    )?;
    store.save(PEOPLE_ROOM, &checkpoint)?;
    Ok(normalized)
}

pub fn remove_member(
    store: &mut CheckpointStore,
    issuer: EndpointId,
    person_id: Uuid,
) -> Result<()> {
    ensure!(
        store.contains(PEOPLE_ROOM)?,
        "this device is not linked to a group"
    );
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let roster = People::load(&checkpoint.document)?;
    ensure!(
        roster.is_active_peer(&issuer),
        "only an active group member can remove a member"
    );
    let caller_person = roster.peers.get(&issuer).and_then(|peer| peer.person);
    ensure!(
        caller_person != Some(person_id),
        "cannot remove yourself; leave the group instead"
    );
    if roster.revoked_people.contains(&person_id) || !roster.people.contains_key(&person_id) {
        return Ok(());
    }
    checkpoint
        .document
        .get_map(REVOKED_PEOPLE)
        .insert(&person_id.to_string(), LoroValue::from(true))?;
    let revoked_peers_map = checkpoint.document.get_map(REVOKED_PEERS);
    for (endpoint, peer) in &roster.peers {
        if peer.person == Some(person_id) {
            revoked_peers_map.insert(&endpoint.to_string(), LoroValue::from(true))?;
        }
    }
    checkpoint.document.commit();
    store.save(PEOPLE_ROOM, &checkpoint)?;
    Ok(())
}

pub fn set_member_hidden(
    store: &mut CheckpointStore,
    issuer: EndpointId,
    person_id: Uuid,
    hidden: bool,
) -> Result<()> {
    ensure!(
        store.contains(PEOPLE_ROOM)?,
        "this device is not linked to a group"
    );
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let roster = People::load(&checkpoint.document)?;
    ensure!(
        roster.is_active_peer(&issuer),
        "only an active group member can update member visibility"
    );
    ensure!(
        roster.is_active_person(&person_id),
        "cannot update visibility of an unknown or revoked member"
    );
    if roster.hidden_people.contains(&person_id) == hidden {
        return Ok(());
    }
    checkpoint
        .document
        .get_map(HIDDEN_PEOPLE)
        .insert(&person_id.to_string(), LoroValue::from(hidden))?;
    checkpoint.document.commit();
    store.save(PEOPLE_ROOM, &checkpoint)?;
    Ok(())
}

/// Derives a stable, deterministic RFC 9562 UUIDv8 for a virtual (peerless) group member
/// scoped to `group_id` and `stable_key`, so concurrent additions converge in Loro.
pub fn deterministic_virtual_member_id(group_id: Uuid, stable_key: &str) -> Uuid {
    let mut hasher = blake3::Hasher::new();
    hasher.update(b"spiti:virtual-member:v1:");
    hasher.update(group_id.as_bytes());
    hasher.update(b":");
    hasher.update(stable_key.trim().as_bytes());
    let digest = hasher.finalize();
    let mut bytes = [0u8; 16];
    bytes.copy_from_slice(&digest.as_bytes()[..16]);
    bytes[6] = (bytes[6] & 0x0f) | 0x80; // version 8
    bytes[8] = (bytes[8] & 0x3f) | 0x80; // RFC 4122/9562 variant
    Uuid::from_bytes(bytes)
}

/// Creates or updates a peerless (virtual) group member identity in `PEOPLE_ROOM`
/// (e.g. a non-session agent profile that can be assigned work and mentioned across devices).
pub fn upsert_virtual_member(
    store: &mut CheckpointStore,
    issuer: EndpointId,
    stable_key: &str,
    name: &str,
    detail: Option<&str>,
) -> Result<GroupPerson> {
    let key = stable_key.trim();
    ensure!(!key.is_empty(), "virtual member stable key cannot be empty");
    let trimmed_name = label(name)?.to_owned();
    let trimmed_detail = detail
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(|s| label(s).map(str::to_owned))
        .transpose()?;
    ensure!(
        store.contains(PEOPLE_ROOM)?,
        "this device is not linked to a group"
    );
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let roster = People::load(&checkpoint.document)?;
    ensure!(
        roster.is_active_peer(&issuer),
        "only an active group member can add a virtual member"
    );

    let deterministic_id = deterministic_virtual_member_id(roster.group.id, key);

    let person_id = if roster.is_active_person(&deterministic_id) {
        deterministic_id
    } else if let Some(existing) = roster.people.values().find(|p| {
        roster.is_active_person(&p.id)
            && p.name.eq_ignore_ascii_case(&trimmed_name)
            && p.detail == trimmed_detail
    }) {
        existing.id
    } else if roster.revoked_people.contains(&deterministic_id) {
        // Respect monotonic revocation tombstones: if the deterministic ID was previously
        // removed, allocate a fresh non-revoked UUID when explicitly re-added.
        Uuid::new_v4()
    } else {
        deterministic_id
    };

    let person = GroupPerson {
        id: person_id,
        name: trimmed_name,
        detail: trimmed_detail,
    };
    if roster.people.get(&person_id) == Some(&person) && !roster.hidden_people.contains(&person_id)
    {
        return Ok(person);
    }
    People::put_person(&checkpoint.document, &person)?;
    if roster.hidden_people.contains(&person_id) {
        checkpoint
            .document
            .get_map(HIDDEN_PEOPLE)
            .insert(&person_id.to_string(), LoroValue::from(false))?;
        checkpoint.document.commit();
    }
    store.save(PEOPLE_ROOM, &checkpoint)?;
    Ok(person)
}

/// Validates that `store` has a valid `PEOPLE_ROOM` where `issuer` is an active peer
/// mapped to an active `GroupPerson`, suitable for linking a new device peer.
pub(crate) fn validate_linked_device_issuer(
    store: &CheckpointStore,
    issuer: EndpointId,
) -> Result<()> {
    ensure!(
        store.contains(PEOPLE_ROOM)?,
        "this device is not linked to a group"
    );
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let roster = People::load(&checkpoint.document)?;
    ensure!(
        roster.is_active_peer(&issuer),
        "only an active group member can link a device"
    );
    let person_id = roster
        .peers
        .get(&issuer)
        .and_then(|peer| peer.person)
        .context("issuer peer is not mapped to a person")?;
    ensure!(
        roster.is_active_person(&person_id),
        "issuer member is not active"
    );
    Ok(())
}

/// Atomically links a new device peer (`GroupPeer`) bound to the issuer's existing `GroupPerson`
/// in this group, revoking any prior active peers for `(person_id, device_id)` other than
/// `issuer`, persisting `path_scope` when restricted, committing once to SQLite, and returning
/// the group metadata, new secret key, and full `PEOPLE_ROOM` Loro snapshot.
pub(crate) fn commit_linked_device_peer(
    store: &mut CheckpointStore,
    issuer: EndpointId,
    device_id: Uuid,
    device_name: &str,
    device_class: Option<&str>,
    path_scope: &PathScope,
) -> Result<(Group, SecretKey, Vec<u8>)> {
    let trimmed_name = label(device_name)?.to_owned();
    let trimmed_class = device_class
        .map(str::trim)
        .filter(|v| !v.is_empty())
        .map(|v| label(v).map(str::to_owned))
        .transpose()?;
    ensure!(
        store.contains(PEOPLE_ROOM)?,
        "this device is not linked to a group"
    );
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let roster = People::load(&checkpoint.document)?;
    ensure!(
        roster.is_active_peer(&issuer),
        "only an active group member can link a device"
    );
    let person_id = roster
        .peers
        .get(&issuer)
        .and_then(|peer| peer.person)
        .context("issuer peer is not mapped to a person")?;
    ensure!(
        roster.is_active_person(&person_id),
        "issuer member is not active"
    );

    let prior_peers: Vec<EndpointId> = roster
        .peers
        .values()
        .filter(|peer| {
            peer.endpoint != issuer
                && peer.person == Some(person_id)
                && peer.device_id == Some(device_id)
                && roster.is_active_peer(&peer.endpoint)
        })
        .map(|peer| peer.endpoint)
        .collect();
    if !prior_peers.is_empty() {
        let revoked = checkpoint.document.get_map(REVOKED_PEERS);
        for endpoint in &prior_peers {
            revoked.insert(&endpoint.to_string(), LoroValue::from(true))?;
        }
    }

    let key = SecretKey::generate();
    People::put_peer(
        &checkpoint.document,
        &GroupPeer {
            endpoint: key.public(),
            person: Some(person_id),
            loro_peer_id: None,
            extra_loro_peer_ids: Vec::new(),
            device_id: Some(device_id),
            device_name: Some(trimmed_name),
            device_class: trimmed_class,
        },
    )?;
    if !path_scope.is_unrestricted() {
        People::put_peer_scope(&checkpoint.document, key.public(), path_scope)?;
    }

    let updated = People::load(&checkpoint.document)?;
    roster.validate_successor(&updated)?;
    store.save(PEOPLE_ROOM, &checkpoint)?;
    let snapshot = checkpoint.document.export(loro::ExportMode::Snapshot)?;
    Ok((roster.group, key, snapshot))
}

/// Stamps persistent per-install device metadata onto this device's `GroupPeer` entry.
pub fn register_device_metadata(
    store: &mut CheckpointStore,
    endpoint: EndpointId,
    device_id: Uuid,
    device_name: &str,
    device_class: Option<&str>,
) -> Result<bool> {
    if !store.contains(PEOPLE_ROOM)? {
        return Ok(false);
    }
    let trimmed_name = label(device_name)?.to_owned();
    let trimmed_class = device_class
        .map(str::trim)
        .filter(|v| !v.is_empty())
        .map(|v| label(v).map(str::to_owned))
        .transpose()?;
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let roster = People::load(&checkpoint.document)?;
    let Some(mut peer) = roster.peers.get(&endpoint).cloned() else {
        return Ok(false);
    };
    let mut changed = false;
    if peer.device_id != Some(device_id) {
        peer.device_id = Some(device_id);
        changed = true;
    }
    if peer.device_name.as_deref() != Some(trimmed_name.as_str()) {
        peer.device_name = Some(trimmed_name);
        changed = true;
    }
    if peer.device_class != trimmed_class {
        peer.device_class = trimmed_class;
        changed = true;
    }
    if !changed {
        return Ok(false);
    }
    People::put_peer(&checkpoint.document, &peer)?;
    store.save(PEOPLE_ROOM, &checkpoint)?;
    Ok(true)
}

/// Monotonically revokes another linked device belonging to the issuer's own `GroupPerson`
/// by tombstoning matching `EndpointId`s in `REVOKED_PEERS` (keeping `PEERS` intact for history).
pub fn revoke_device_peers(
    store: &mut CheckpointStore,
    issuer: EndpointId,
    target_device_id: Option<Uuid>,
    target_endpoint: Option<EndpointId>,
) -> Result<bool> {
    ensure!(
        target_device_id.is_some() || target_endpoint.is_some(),
        "a target device_id or endpoint is required"
    );
    if !store.contains(PEOPLE_ROOM)? {
        return Ok(false);
    }
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let roster = People::load(&checkpoint.document)?;
    ensure!(
        roster.is_active_peer(&issuer),
        "only an active group member can remove a device"
    );
    let caller_person = roster
        .peers
        .get(&issuer)
        .and_then(|peer| peer.person)
        .context("issuer peer is not mapped to a person")?;
    let matching: Vec<EndpointId> = roster
        .peers
        .values()
        .filter(|peer| {
            peer.person == Some(caller_person)
                && !roster.revoked_peers.contains(&peer.endpoint)
                && (target_device_id.is_some_and(|id| peer.device_id == Some(id))
                    || target_endpoint.is_some_and(|ep| peer.endpoint == ep))
        })
        .map(|peer| peer.endpoint)
        .collect();
    ensure!(
        !matching.contains(&issuer),
        "cannot remove the current device; leave the group instead"
    );
    if matching.is_empty() {
        return Ok(false);
    }
    let map = checkpoint.document.get_map(REVOKED_PEERS);
    for ep in &matching {
        map.insert(&ep.to_string(), LoroValue::from(true))?;
    }
    checkpoint.document.commit();
    store.save(PEOPLE_ROOM, &checkpoint)?;
    Ok(true)
}

/// Records this device's local Loro `peer_id` on its `GroupPeer` entry in `.household.json`
/// so all household members can attribute historical CRDT edits to the right person.
pub fn register_peer_author(store: &mut CheckpointStore, endpoint: EndpointId) -> Result<bool> {
    if !store.contains(PEOPLE_ROOM)? {
        return Ok(false);
    }
    let author = store.author();
    let local_forks = store.local_fork_authors()?;
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let roster = People::load(&checkpoint.document)?;
    let Some(mut peer) = roster.peers.get(&endpoint).cloned() else {
        return Ok(false);
    };
    let mut changed = false;
    if peer.loro_peer_id != Some(author) {
        peer.loro_peer_id = Some(author);
        changed = true;
    }
    for fork_id in local_forks {
        if fork_id != author && !peer.extra_loro_peer_ids.contains(&fork_id) {
            peer.extra_loro_peer_ids.push(fork_id);
            changed = true;
        }
    }
    if !changed {
        return Ok(false);
    }
    peer.extra_loro_peer_ids.sort_unstable();
    People::put_peer(&checkpoint.document, &peer)?;
    store.save(PEOPLE_ROOM, &checkpoint)?;
    Ok(true)
}

/// Records an ephemeral Loro fork `peer_id` created by local folder reconciliation
/// on this device's `GroupPeer` entry in `.household.json`.
pub fn register_fork_author(store: &mut CheckpointStore, fork_peer_id: u64) -> Result<bool> {
    if !store.contains(PEOPLE_ROOM)? {
        return Ok(false);
    }
    let author = store.author();
    if fork_peer_id == author {
        return Ok(false);
    }
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let roster = People::load(&checkpoint.document)?;
    if let Some(npub) = roster.nostr_loro_peers.get(&author).cloned() {
        if roster.nostr_loro_peers.get(&fork_peer_id) == Some(&npub) {
            return Ok(false);
        }
        checkpoint
            .document
            .get_map(NOSTR_LORO_PEERS)
            .insert(&fork_peer_id.to_string(), LoroValue::from(npub))?;
        checkpoint.document.commit();
        store.save(PEOPLE_ROOM, &checkpoint)?;
        return Ok(true);
    }
    let Some(mut peer) = roster
        .peers
        .values()
        .find(|peer| peer.loro_peer_id == Some(author))
        .cloned()
    else {
        return Ok(false);
    };
    if peer.extra_loro_peer_ids.contains(&fork_peer_id) {
        return Ok(false);
    }
    peer.extra_loro_peer_ids.push(fork_peer_id);
    peer.extra_loro_peer_ids.sort_unstable();
    People::put_peer(&checkpoint.document, &peer)?;
    store.save(PEOPLE_ROOM, &checkpoint)?;
    Ok(true)
}

/// Updates an active peer's persisted `PathScope` in `PEOPLE_ROOM`'s `peer_scopes` map.
pub fn set_peer_path_scope(
    store: &mut CheckpointStore,
    peer: EndpointId,
    scope: PathScope,
) -> Result<()> {
    ensure!(
        store.contains(PEOPLE_ROOM)?,
        "this device is not linked to a group"
    );
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let roster = People::load(&checkpoint.document)?;
    ensure!(
        roster.is_active_peer(&peer),
        "only an active group member can update its path scope"
    );
    if roster.peer_scope(&peer) == &scope {
        return Ok(());
    }
    People::put_peer_scope(&checkpoint.document, peer, &scope)?;
    store.save(PEOPLE_ROOM, &checkpoint)?;
    Ok(())
}

/// Creates a new Nostr-identity group with the founder's `npub`, `endpoint`, and `loro_peer_id`
/// registered in `PEOPLE_ROOM` (no `FolderPeer` or random member UUID).
pub fn create_with_nostr(
    store: &mut CheckpointStore,
    name: &str,
    endpoint: EndpointId,
    founder_npub: &str,
    display_name: &str,
) -> Result<Group> {
    let npub =
        crate::nostr_identity::normalize_npub(founder_npub).context("invalid founder npub")?;
    let group = Group {
        id: Uuid::new_v4(),
        name: label(name)?.to_owned(),
    };
    let checkpoint = store.load(PEOPLE_ROOM)?;
    People::initialize(&checkpoint.document, &group)?;
    let member = NostrMember {
        npub: npub.clone(),
        name: label(display_name)?.to_owned(),
        detail: None,
        is_agent: false,
    };
    write(&checkpoint.document, NOSTR_MEMBERS, &npub, &member)?;
    checkpoint
        .document
        .get_map(NOSTR_MEMBER_ACTIVE)
        .insert(&npub, LoroValue::from(true))?;
    checkpoint
        .document
        .get_map(NOSTR_PEERS)
        .insert(&endpoint.to_string(), LoroValue::from(npub.clone()))?;
    let author = store.author();
    checkpoint
        .document
        .get_map(NOSTR_LORO_PEERS)
        .insert(&author.to_string(), LoroValue::from(npub.clone()))?;
    for fork_id in store.local_fork_authors()? {
        if fork_id != author {
            checkpoint
                .document
                .get_map(NOSTR_LORO_PEERS)
                .insert(&fork_id.to_string(), LoroValue::from(npub.clone()))?;
        }
    }
    checkpoint.document.commit();
    if store.contains(crate::workspace::CATALOG_ROOM)? {
        store.save(PEOPLE_ROOM, &checkpoint)?;
    } else {
        let catalog = store.load(crate::workspace::CATALOG_ROOM)?;
        store.save_all(&[
            (PEOPLE_ROOM, &checkpoint),
            (crate::workspace::CATALOG_ROOM, &catalog),
        ])?;
    }
    Ok(group)
}

/// Adds or re-admits a Nostr member (`npub`) to the group. Any active member can add/re-add
/// any other `npub`. Profile metadata lives in `NOSTR_MEMBERS` and active status in the
/// independent `NOSTR_MEMBER_ACTIVE` LWW map.
pub fn add_member_npub(
    store: &mut CheckpointStore,
    issuer_endpoint: Option<EndpointId>,
    issuer_npub: Option<&str>,
    target_npub: &str,
    name: &str,
    detail: Option<&str>,
    is_agent: bool,
) -> Result<NostrMember> {
    ensure!(
        store.contains(PEOPLE_ROOM)?,
        "this device is not linked to a group"
    );
    let canonical_target =
        crate::nostr_identity::normalize_npub(target_npub).context("invalid target npub")?;
    let trimmed_name = label(name)?.to_owned();
    let trimmed_detail = detail
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(|s| label(s).map(str::to_owned))
        .transpose()?;
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let roster = People::load(&checkpoint.document)?;
    let caller_active = issuer_npub.is_some_and(|npub| roster.is_active_npub(npub))
        || issuer_endpoint.is_some_and(|ep| roster.is_active_peer(&ep));
    ensure!(
        caller_active,
        "only an active group member can add a member"
    );
    let member = NostrMember {
        npub: canonical_target.clone(),
        name: trimmed_name,
        detail: trimmed_detail,
        is_agent,
    };
    if roster.nostr_members.get(&canonical_target) != Some(&member) {
        write(
            &checkpoint.document,
            NOSTR_MEMBERS,
            &canonical_target,
            &member,
        )?;
    }
    if !roster.is_active_npub(&canonical_target) {
        checkpoint
            .document
            .get_map(NOSTR_MEMBER_ACTIVE)
            .insert(&canonical_target, LoroValue::from(true))?;
        checkpoint.document.commit();
    }
    store.save(PEOPLE_ROOM, &checkpoint)?;
    Ok(member)
}

/// Marks a Nostr member (`npub`) inactive (`active = false`) in `NOSTR_MEMBER_ACTIVE` while
/// preserving their profile record in `NOSTR_MEMBERS` so historical author names still resolve.
pub fn remove_member_npub(
    store: &mut CheckpointStore,
    issuer_endpoint: Option<EndpointId>,
    issuer_npub: Option<&str>,
    target_npub: &str,
) -> Result<()> {
    ensure!(
        store.contains(PEOPLE_ROOM)?,
        "this device is not linked to a group"
    );
    let canonical_target =
        crate::nostr_identity::normalize_npub(target_npub).context("invalid target npub")?;
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let roster = People::load(&checkpoint.document)?;
    let caller_active = issuer_npub.is_some_and(|npub| roster.is_active_npub(npub))
        || issuer_endpoint.is_some_and(|ep| roster.is_active_peer(&ep));
    ensure!(
        caller_active,
        "only an active group member can remove a member"
    );
    if !roster.is_active_npub(&canonical_target) {
        return Ok(());
    }
    checkpoint
        .document
        .get_map(NOSTR_MEMBER_ACTIVE)
        .insert(&canonical_target, LoroValue::from(false))?;
    checkpoint.document.commit();
    store.save(PEOPLE_ROOM, &checkpoint)?;
    Ok(())
}

/// Idempotently registers `endpoint -> npub` in `NOSTR_PEERS`.
pub fn register_endpoint_for_npub(
    store: &mut CheckpointStore,
    endpoint: EndpointId,
    npub: &str,
) -> Result<bool> {
    if !store.contains(PEOPLE_ROOM)? {
        return Ok(false);
    }
    let canonical = crate::nostr_identity::normalize_npub(npub).context("invalid npub")?;
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let roster = People::load(&checkpoint.document)?;
    if roster.nostr_peers.get(&endpoint).map(String::as_str) == Some(canonical.as_str()) {
        return Ok(false);
    }
    checkpoint
        .document
        .get_map(NOSTR_PEERS)
        .insert(&endpoint.to_string(), LoroValue::from(canonical))?;
    checkpoint.document.commit();
    store.save(PEOPLE_ROOM, &checkpoint)?;
    Ok(true)
}

/// Idempotently registers `loro_peer_id -> npub` in `NOSTR_LORO_PEERS`.
pub fn register_loro_peer_for_npub(
    store: &mut CheckpointStore,
    loro_peer_id: u64,
    npub: &str,
) -> Result<bool> {
    if !store.contains(PEOPLE_ROOM)? {
        return Ok(false);
    }
    let canonical = crate::nostr_identity::normalize_npub(npub).context("invalid npub")?;
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let roster = People::load(&checkpoint.document)?;
    if roster
        .nostr_loro_peers
        .get(&loro_peer_id)
        .map(String::as_str)
        == Some(canonical.as_str())
    {
        return Ok(false);
    }
    checkpoint
        .document
        .get_map(NOSTR_LORO_PEERS)
        .insert(&loro_peer_id.to_string(), LoroValue::from(canonical))?;
    checkpoint.document.commit();
    store.save(PEOPLE_ROOM, &checkpoint)?;
    Ok(true)
}
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct Group {
    pub id: Uuid,
    pub name: String,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct GroupPerson {
    pub id: Uuid,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct GroupPeer {
    pub endpoint: EndpointId,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub person: Option<Uuid>,
    #[serde(
        default,
        skip_serializing_if = "Option::is_none",
        with = "optional_peer_id"
    )]
    pub loro_peer_id: Option<u64>,
    #[serde(default, skip_serializing_if = "Vec::is_empty", with = "peer_id_list")]
    pub extra_loro_peer_ids: Vec<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device_id: Option<Uuid>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device_class: Option<String>,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct NostrMember {
    pub npub: String,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
    #[serde(default, skip_serializing_if = "is_false")]
    pub is_agent: bool,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum PeerAuthor<'a> {
    Nostr(&'a NostrMember),
    Person(&'a GroupPerson),
    FolderPeer,
}

fn is_false(value: &bool) -> bool {
    !*value
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct PersonFile {
    pub id: Uuid,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
    #[serde(default, skip_serializing_if = "is_false")]
    pub hidden: bool,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct PeopleFile {
    pub people: Vec<PersonFile>,
    pub peers: Vec<GroupPeer>,
    #[serde(default = "default_auto_hide_properties")]
    pub auto_hide_properties: Vec<String>,
}

pub struct People {
    pub group: Group,
    pub people: BTreeMap<Uuid, GroupPerson>,
    pub peers: BTreeMap<EndpointId, GroupPeer>,
    pub peer_scopes: BTreeMap<EndpointId, PathScope>,
    pub avatars: BTreeMap<Uuid, Vec<u8>>,
    pub auto_hide_properties: Vec<String>,
    pub revoked_people: BTreeSet<Uuid>,
    pub revoked_peers: BTreeSet<EndpointId>,
    pub hidden_people: BTreeSet<Uuid>,
    pub nostr_members: BTreeMap<String, NostrMember>,
    pub nostr_member_active: BTreeMap<String, bool>,
    pub nostr_peers: BTreeMap<EndpointId, String>,
    pub nostr_loro_peers: BTreeMap<u64, String>,
}

impl People {
    pub fn initialize(document: &LoroDoc, group: &Group) -> Result<()> {
        ensure!(
            read::<Group>(document, GROUP, IDENTITY)?.is_none(),
            "group is already initialized"
        );
        label(&group.name)?;
        write(document, GROUP, IDENTITY, group)?;
        write(
            document,
            GROUP,
            AUTO_HIDE_PROPERTIES,
            &default_auto_hide_properties(),
        )
    }

    pub fn load(document: &LoroDoc) -> Result<Self> {
        let group: Group = read(document, GROUP, IDENTITY)?.context("missing group identity")?;
        let auto_hide_properties = read::<Vec<String>>(document, GROUP, AUTO_HIDE_PROPERTIES)?
            .unwrap_or_else(default_auto_hide_properties);
        let hidden_people = load_hidden_people(document)?;
        let raw_people: Vec<GroupPerson> = entries(document, PEOPLE)?;
        let file = PeopleFile {
            people: raw_people
                .into_iter()
                .map(|person| PersonFile {
                    hidden: hidden_people.contains(&person.id),
                    id: person.id,
                    name: person.name,
                    detail: person.detail,
                })
                .collect(),
            peers: entries(document, PEERS)?,
            auto_hide_properties,
        };
        let mut loaded = Self::from_file(group, file)?;
        loaded.peer_scopes = load_peer_scopes(document)?;
        loaded.avatars = load_avatars(document, &loaded.people)?;
        loaded.revoked_people = load_revoked_people(document)?;
        loaded.revoked_peers = load_revoked_peers(document)?;
        loaded.hidden_people = hidden_people;
        loaded.nostr_members = load_nostr_members(document)?;
        loaded.nostr_member_active = load_nostr_member_active(document)?;
        loaded.nostr_peers = load_nostr_peers(document)?;
        loaded.nostr_loro_peers = load_nostr_loro_peers(document)?;
        Ok(loaded)
    }

    pub fn from_file(group: Group, file: PeopleFile) -> Result<Self> {
        label(&group.name)?;
        let auto_hide_properties = normalize_property_keys(&file.auto_hide_properties)?;
        let mut people = BTreeMap::new();
        let mut hidden_people = BTreeSet::new();
        for entry in file.people {
            label(&entry.name)?;
            if let Some(detail) = &entry.detail {
                label(detail)?;
            }
            if entry.hidden {
                hidden_people.insert(entry.id);
            }
            let person = GroupPerson {
                id: entry.id,
                name: entry.name,
                detail: entry.detail,
            };
            ensure!(
                people.insert(person.id, person).is_none(),
                "duplicate person"
            );
        }
        let mut peers = BTreeMap::new();
        for peer in file.peers {
            ensure!(
                peer.person.is_none_or(|id| people.contains_key(&id)),
                "unknown person"
            );
            ensure!(
                peers.insert(peer.endpoint, peer).is_none(),
                "duplicate peer"
            );
        }
        Ok(Self {
            group,
            people,
            peers,
            peer_scopes: BTreeMap::new(),
            avatars: BTreeMap::new(),
            auto_hide_properties,
            revoked_people: BTreeSet::new(),
            revoked_peers: BTreeSet::new(),
            hidden_people,
            nostr_members: BTreeMap::new(),
            nostr_member_active: BTreeMap::new(),
            nostr_peers: BTreeMap::new(),
            nostr_loro_peers: BTreeMap::new(),
        })
    }

    pub fn peer_scope(&self, endpoint: &EndpointId) -> &PathScope {
        self.peer_scopes
            .get(endpoint)
            .unwrap_or(&UNRESTRICTED_SCOPE)
    }

    pub fn is_nostr_group(&self) -> bool {
        !self.nostr_members.is_empty()
    }

    pub fn is_active_npub(&self, npub: &str) -> bool {
        let key = crate::nostr_identity::normalize_npub(npub).unwrap_or_else(|| npub.to_owned());
        self.nostr_member_active.get(&key).copied().unwrap_or(false)
    }

    pub fn is_agent_npub(&self, npub: &str) -> bool {
        let key = crate::nostr_identity::normalize_npub(npub).unwrap_or_else(|| npub.to_owned());
        self.nostr_members.get(&key).is_some_and(|m| m.is_agent)
    }

    pub fn npub_for_endpoint(&self, endpoint: &EndpointId) -> Option<&str> {
        self.nostr_peers.get(endpoint).map(String::as_str)
    }

    pub fn active_peer_endpoints(&self) -> Vec<EndpointId> {
        let mut endpoints = BTreeSet::new();
        for (ep, npub) in &self.nostr_peers {
            if self.is_active_npub(npub) {
                endpoints.insert(*ep);
            }
        }
        for ep in self.peers.keys() {
            if self.is_active_peer(ep) {
                endpoints.insert(*ep);
            }
        }
        endpoints.into_iter().collect()
    }

    pub fn is_active_person(&self, person_id: &Uuid) -> bool {
        self.people.contains_key(person_id) && !self.revoked_people.contains(person_id)
    }

    pub fn active_peer(&self, endpoint: &EndpointId) -> Option<&GroupPeer> {
        self.is_active_peer(endpoint)
            .then(|| self.peers.get(endpoint))
            .flatten()
    }

    pub fn is_active_peer(&self, endpoint: &EndpointId) -> bool {
        if let Some(npub) = self.nostr_peers.get(endpoint) {
            return self.is_active_npub(npub);
        }
        let Some(peer) = self.peers.get(endpoint) else {
            return false;
        };
        if self.revoked_peers.contains(endpoint) {
            return false;
        }
        !peer
            .person
            .is_some_and(|id| self.revoked_people.contains(&id))
    }

    /// Reject updates that change group identity or erase a monotonic revocation tombstone.
    pub fn validate_successor(&self, candidate: &Self) -> Result<()> {
        ensure!(
            self.group.id == candidate.group.id,
            "membership changed group identity"
        );
        ensure!(
            self.revoked_people.is_subset(&candidate.revoked_people),
            "people file removed a revoked person tombstone"
        );
        ensure!(
            self.revoked_peers.is_subset(&candidate.revoked_peers),
            "people file removed a revoked peer tombstone"
        );
        for endpoint in self.peers.keys() {
            if !self.is_active_peer(endpoint) && candidate.is_active_peer(endpoint) {
                anyhow::bail!("people file resurrected an inactive peer");
            }
        }
        Ok(())
    }

    pub fn file(&self) -> PeopleFile {
        PeopleFile {
            people: self
                .people
                .values()
                .filter(|person| self.is_active_person(&person.id))
                .map(|person| PersonFile {
                    id: person.id,
                    name: person.name.clone(),
                    detail: person.detail.clone(),
                    hidden: self.hidden_people.contains(&person.id),
                })
                .collect(),
            peers: self
                .peers
                .values()
                .filter(|peer| self.is_active_peer(&peer.endpoint))
                .cloned()
                .collect(),
            auto_hide_properties: self.auto_hide_properties.clone(),
        }
    }

    pub fn author_for_peer_id(&self, peer_id: u64) -> Option<PeerAuthor<'_>> {
        if let Some(npub) = self.nostr_loro_peers.get(&peer_id) {
            if let Some(member) = self.nostr_members.get(npub) {
                return Some(PeerAuthor::Nostr(member));
            }
        }
        let peer = self.peers.values().find(|peer| {
            peer.loro_peer_id == Some(peer_id) || peer.extra_loro_peer_ids.contains(&peer_id)
        })?;
        match peer.person.and_then(|id| self.people.get(&id)) {
            Some(person) => Some(PeerAuthor::Person(person)),
            None => Some(PeerAuthor::FolderPeer),
        }
    }

    pub fn put_person(document: &LoroDoc, person: &GroupPerson) -> Result<()> {
        label(&person.name)?;
        if let Some(detail) = &person.detail {
            label(detail)?;
        }
        write(document, PEOPLE, &person.id.to_string(), person)
    }

    pub fn put_peer(document: &LoroDoc, peer: &GroupPeer) -> Result<()> {
        if let Some(id) = peer.person {
            ensure!(
                read::<GroupPerson>(document, PEOPLE, &id.to_string())?.is_some(),
                "unknown person"
            );
        }
        write(document, PEERS, &peer.endpoint.to_string(), peer)
    }

    pub fn put_peer_scope(
        document: &LoroDoc,
        endpoint: EndpointId,
        scope: &PathScope,
    ) -> Result<()> {
        let key = endpoint.to_string();
        let map = document.get_map(PEER_SCOPES);
        if scope.is_unrestricted() {
            map.delete(&key)?;
        } else {
            map.insert(&key, serde_json::to_string(scope)?)?;
        }
        document.commit();
        Ok(())
    }

    pub fn replace_file(&self, document: &LoroDoc, file: PeopleFile) -> Result<()> {
        self.apply_file_changes(document, self.file(), file)
    }

    pub fn apply_file_changes(
        &self,
        document: &LoroDoc,
        base: PeopleFile,
        file: PeopleFile,
    ) -> Result<()> {
        let previous = Self::from_file(self.group.clone(), base)?;
        let next = Self::from_file(self.group.clone(), file)?;

        // Validate every precondition before mutating `document` so failures leave LoroDoc untouched.
        for (id, person) in &next.people {
            if previous.people.get(id) != Some(person) {
                ensure!(
                    !self.revoked_people.contains(id),
                    "cannot modify or re-add a revoked person"
                );
                label(&person.name)?;
                if let Some(detail) = &person.detail {
                    label(detail)?;
                }
            }
        }
        for (endpoint, peer) in &next.peers {
            if previous.peers.get(endpoint) != Some(peer) {
                ensure!(
                    !self.revoked_peers.contains(endpoint),
                    "cannot modify or re-add a revoked peer"
                );
                ensure!(
                    !(self.peers.contains_key(endpoint) && !self.is_active_peer(endpoint)),
                    "cannot resurrect an inactive peer"
                );
                ensure!(
                    !peer
                        .person
                        .is_some_and(|id| self.revoked_people.contains(&id)),
                    "cannot bind a peer to a revoked person"
                );
                if let Some(id) = peer.person {
                    ensure!(
                        next.people.contains_key(&id) || self.people.contains_key(&id),
                        "unknown person"
                    );
                }
            }
        }
        for id in next.people.keys() {
            let was_hidden = previous.hidden_people.contains(id);
            let is_hidden = next.hidden_people.contains(id);
            if was_hidden != is_hidden {
                ensure!(
                    !self.revoked_people.contains(id),
                    "cannot update visibility of a revoked person"
                );
            }
        }

        // All validations passed; apply mutations atomically.
        for (id, person) in &next.people {
            if previous.people.get(id) != Some(person) {
                Self::put_person(document, person)?;
            }
        }
        for (endpoint, peer) in &next.peers {
            if previous.peers.get(endpoint) != Some(peer) {
                Self::put_peer(document, peer)?;
            }
        }
        for endpoint in previous
            .peers
            .keys()
            .filter(|key| !next.peers.contains_key(*key))
        {
            document
                .get_map(REVOKED_PEERS)
                .insert(&endpoint.to_string(), LoroValue::from(true))?;
        }
        for id in previous
            .people
            .keys()
            .filter(|key| !next.people.contains_key(*key))
        {
            document
                .get_map(REVOKED_PEOPLE)
                .insert(&id.to_string(), LoroValue::from(true))?;
            let revoked_peers_map = document.get_map(REVOKED_PEERS);
            for (endpoint, peer) in &self.peers {
                if peer.person == Some(*id) && !next.peers.contains_key(endpoint) {
                    revoked_peers_map.insert(&endpoint.to_string(), LoroValue::from(true))?;
                }
            }
        }
        for id in next.people.keys() {
            let was_hidden = previous.hidden_people.contains(id);
            let is_hidden = next.hidden_people.contains(id);
            if was_hidden != is_hidden {
                document
                    .get_map(HIDDEN_PEOPLE)
                    .insert(&id.to_string(), LoroValue::from(is_hidden))?;
            }
        }
        if previous.auto_hide_properties != next.auto_hide_properties {
            write(
                document,
                GROUP,
                AUTO_HIDE_PROPERTIES,
                &next.auto_hide_properties,
            )?;
        }
        let updated = Self::load(document)?;
        self.validate_successor(&updated)?;
        document.commit();
        Ok(())
    }
}

#[derive(Clone, Deserialize, Eq, PartialEq, Serialize)]
pub struct GroupInvite {
    pub group: Group,
    key: [u8; 32],
    contact: Vec<EndpointId>,
    pub loopback: Option<SocketAddr>,
}

impl GroupInvite {
    pub fn encode(&self) -> Result<String> {
        let token = URL_SAFE_NO_PAD.encode(serde_json::to_vec(self)?);
        ensure!(token.len() <= MAX_INVITE, "invite is too long");
        Ok(token)
    }

    pub fn decode(token: &str) -> Result<Self> {
        ensure!(token.len() <= MAX_INVITE, "invite is too long");
        let invite: Self = serde_json::from_slice(&URL_SAFE_NO_PAD.decode(token)?)?;
        label(&invite.group.name)?;
        ensure!(
            !invite.contact.is_empty() && invite.contact.len() <= 8,
            "invalid invite contacts"
        );
        ensure!(
            invite
                .loopback
                .is_none_or(|address| address.ip().is_loopback() && address.port() != 0),
            "invalid local fixture address"
        );
        Ok(invite)
    }

    pub fn secret(&self) -> SecretKey {
        SecretKey::from_bytes(&self.key)
    }

    #[cfg(test)]
    pub(crate) fn contact_for_test(&mut self, peer: EndpointId) {
        self.contact = vec![peer];
    }

    pub fn addresses(&self) -> impl Iterator<Item = EndpointAddr> + '_ {
        self.contact.iter().map(|&id| {
            let mut address = EndpointAddr::new(id);
            if let Some(local) = self.loopback {
                address = address.with_ip_addr(local);
            }
            address
        })
    }
}

pub fn label(raw: &str) -> Result<&str> {
    let name = raw.trim();
    ensure!(
        !name.is_empty()
            && name.len() <= 120
            && !name
                .chars()
                .any(|ch| ch.is_control() || matches!(ch, '\u{2028}' | '\u{2029}')),
        "invalid group label"
    );
    Ok(name)
}

fn read<T: for<'a> Deserialize<'a>>(document: &LoroDoc, map: &str, key: &str) -> Result<Option<T>> {
    match document.get_map(map).get(key) {
        Some(ValueOrContainer::Value(LoroValue::String(value))) => {
            Ok(Some(serde_json::from_str(&value)?))
        }
        None => Ok(None),
        _ => anyhow::bail!("invalid group record"),
    }
}

fn entries<T: for<'a> Deserialize<'a> + GroupRecord>(
    document: &LoroDoc,
    map: &str,
) -> Result<Vec<T>> {
    let LoroValue::Map(records) = document.get_map(map).get_deep_value() else {
        anyhow::bail!("invalid group table");
    };
    records
        .iter()
        .map(|(key, value)| {
            let LoroValue::String(value) = value else {
                anyhow::bail!("invalid group record")
            };
            let row: T = serde_json::from_str(value)?;
            ensure!(row.key() == *key, "group record has the wrong key");
            Ok(row)
        })
        .collect()
}

trait GroupRecord {
    fn key(&self) -> String;
}
impl GroupRecord for GroupPerson {
    fn key(&self) -> String {
        self.id.to_string()
    }
}
impl GroupRecord for GroupPeer {
    fn key(&self) -> String {
        self.endpoint.to_string()
    }
}

impl GroupRecord for NostrMember {
    fn key(&self) -> String {
        self.npub.clone()
    }
}

fn load_peer_scopes(document: &LoroDoc) -> Result<BTreeMap<EndpointId, PathScope>> {
    let LoroValue::Map(records) = document.get_map(PEER_SCOPES).get_deep_value() else {
        anyhow::bail!("invalid peer scopes table");
    };
    let mut scopes = BTreeMap::new();
    for (key, value) in records.iter() {
        let ep: EndpointId = key.parse()?;
        ensure!(
            ep.to_string() == *key,
            "peer scope record has noncanonical key"
        );
        let LoroValue::String(raw) = value else {
            anyhow::bail!("invalid peer scope record");
        };
        let scope: PathScope = serde_json::from_str(raw)?;
        if !scope.is_unrestricted() {
            scopes.insert(ep, scope);
        }
    }
    Ok(scopes)
}

fn load_avatars(
    document: &LoroDoc,
    people: &BTreeMap<Uuid, GroupPerson>,
) -> Result<BTreeMap<Uuid, Vec<u8>>> {
    let LoroValue::Map(records) = document.get_map(AVATARS).get_deep_value() else {
        anyhow::bail!("invalid avatar table");
    };
    let mut avatars = BTreeMap::new();
    for (key, value) in records.iter() {
        let id = Uuid::parse_str(key)?;
        ensure!(id.to_string() == *key, "avatar record has noncanonical key");
        let LoroValue::Binary(bytes) = value else {
            anyhow::bail!("invalid avatar record");
        };
        ensure!(
            !bytes.is_empty() && bytes.len() <= MAX_AVATAR_BYTES,
            "avatar size is out of bounds"
        );
        if people.contains_key(&id) {
            avatars.insert(id, bytes.as_slice().to_vec());
        }
    }
    Ok(avatars)
}

fn load_hidden_people(document: &LoroDoc) -> Result<BTreeSet<Uuid>> {
    let LoroValue::Map(records) = document.get_map(HIDDEN_PEOPLE).get_deep_value() else {
        anyhow::bail!("invalid hidden people table");
    };
    let mut hidden = BTreeSet::new();
    for (key, value) in records.iter() {
        let id = Uuid::parse_str(key)?;
        ensure!(
            id.to_string() == *key,
            "hidden person record has noncanonical key"
        );
        if matches!(value, LoroValue::Bool(true)) {
            hidden.insert(id);
        }
    }
    Ok(hidden)
}

fn load_revoked_people(document: &LoroDoc) -> Result<BTreeSet<Uuid>> {
    let LoroValue::Map(records) = document.get_map(REVOKED_PEOPLE).get_deep_value() else {
        anyhow::bail!("invalid revoked people table");
    };
    let mut revoked = BTreeSet::new();
    for (key, value) in records.iter() {
        let id = Uuid::parse_str(key)?;
        ensure!(
            id.to_string() == *key,
            "revoked person record has noncanonical key"
        );
        if matches!(value, LoroValue::Bool(true)) {
            revoked.insert(id);
        }
    }
    Ok(revoked)
}

fn load_revoked_peers(document: &LoroDoc) -> Result<BTreeSet<EndpointId>> {
    let LoroValue::Map(records) = document.get_map(REVOKED_PEERS).get_deep_value() else {
        anyhow::bail!("invalid revoked peers table");
    };
    let mut revoked = BTreeSet::new();
    for (key, value) in records.iter() {
        let ep: EndpointId = key.parse()?;
        ensure!(
            ep.to_string() == *key,
            "revoked peer record has noncanonical key"
        );
        if matches!(value, LoroValue::Bool(true)) {
            revoked.insert(ep);
        }
    }
    Ok(revoked)
}

fn load_nostr_members(document: &LoroDoc) -> Result<BTreeMap<String, NostrMember>> {
    let raw: Vec<NostrMember> = entries(document, NOSTR_MEMBERS)?;
    let mut map = BTreeMap::new();
    for member in raw {
        map.insert(member.npub.clone(), member);
    }
    Ok(map)
}

fn load_nostr_member_active(document: &LoroDoc) -> Result<BTreeMap<String, bool>> {
    let LoroValue::Map(records) = document.get_map(NOSTR_MEMBER_ACTIVE).get_deep_value() else {
        anyhow::bail!("invalid nostr member active table");
    };
    let mut map = BTreeMap::new();
    for (key, value) in records.iter() {
        if let LoroValue::Bool(active) = value {
            map.insert(key.clone(), *active);
        }
    }
    Ok(map)
}

fn load_nostr_peers(document: &LoroDoc) -> Result<BTreeMap<EndpointId, String>> {
    let LoroValue::Map(records) = document.get_map(NOSTR_PEERS).get_deep_value() else {
        anyhow::bail!("invalid nostr peers table");
    };
    let mut map = BTreeMap::new();
    for (key, value) in records.iter() {
        let ep: EndpointId = key.parse()?;
        if let LoroValue::String(npub) = value {
            map.insert(ep, npub.to_string());
        }
    }
    Ok(map)
}

fn load_nostr_loro_peers(document: &LoroDoc) -> Result<BTreeMap<u64, String>> {
    let LoroValue::Map(records) = document.get_map(NOSTR_LORO_PEERS).get_deep_value() else {
        anyhow::bail!("invalid nostr loro peers table");
    };
    let mut map = BTreeMap::new();
    for (key, value) in records.iter() {
        let peer_id: u64 = key.parse()?;
        if let LoroValue::String(npub) = value {
            map.insert(peer_id, npub.to_string());
        }
    }
    Ok(map)
}

fn write(document: &LoroDoc, map: &str, key: &str, value: &impl Serialize) -> Result<()> {
    document
        .get_map(map)
        .insert(key, serde_json::to_string(value)?)?;
    document.commit();
    Ok(())
}

mod optional_peer_id {
    use serde::{Deserialize, Deserializer, Serializer, de};

    pub fn serialize<S>(value: &Option<u64>, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        match value {
            Some(id) => serializer.serialize_str(&id.to_string()),
            None => serializer.serialize_none(),
        }
    }

    pub fn deserialize<'de, D>(deserializer: D) -> Result<Option<u64>, D::Error>
    where
        D: Deserializer<'de>,
    {
        #[derive(Deserialize)]
        #[serde(untagged)]
        enum PeerIdRepr {
            String(String),
            Number(u64),
        }

        match Option::<PeerIdRepr>::deserialize(deserializer)? {
            None => Ok(None),
            Some(PeerIdRepr::Number(id)) => Ok(Some(id)),
            Some(PeerIdRepr::String(text)) => {
                text.parse::<u64>().map(Some).map_err(de::Error::custom)
            }
        }
    }
}

mod peer_id_list {
    use serde::{Deserialize, Deserializer, Serializer, de, ser::SerializeSeq};

    pub fn serialize<S>(values: &[u64], serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        let mut seq = serializer.serialize_seq(Some(values.len()))?;
        for id in values {
            seq.serialize_element(&id.to_string())?;
        }
        seq.end()
    }

    pub fn deserialize<'de, D>(deserializer: D) -> Result<Vec<u64>, D::Error>
    where
        D: Deserializer<'de>,
    {
        #[derive(Deserialize)]
        #[serde(untagged)]
        enum PeerIdRepr {
            String(String),
            Number(u64),
        }

        let raw = Vec::<PeerIdRepr>::deserialize(deserializer)?;
        raw.into_iter()
            .map(|entry| match entry {
                PeerIdRepr::Number(id) => Ok(id),
                PeerIdRepr::String(text) => text.parse::<u64>().map_err(de::Error::custom),
            })
            .collect()
    }
}

#[cfg(test)]
mod virtual_member_tests {
    use super::*;
    use crate::checkpoint::CheckpointStore;

    #[test]
    fn upsert_virtual_member_is_deterministic_idempotent_and_readdable_after_removal() {
        let dir = tempfile::tempdir().unwrap();
        let mut store = CheckpointStore::open(&dir.path().join("state.sqlite")).unwrap();
        let issuer = SecretKey::generate().public();
        let _group = create(&mut store, "Personal", issuer, "Pablo").unwrap();

        let first = upsert_virtual_member(
            &mut store,
            issuer,
            "mosaico:agent:dev-pi",
            "dev-pi",
            Some("Mosaico · pi"),
        )
        .unwrap();
        let second = upsert_virtual_member(
            &mut store,
            issuer,
            "mosaico:agent:dev-pi",
            "dev-pi",
            Some("Mosaico · pi"),
        )
        .unwrap();
        assert_eq!(first.id, second.id);
        assert_eq!(first.name, "dev-pi");
        assert_eq!(first.detail.as_deref(), Some("Mosaico · pi"));

        let roster = People::load(&store.load(PEOPLE_ROOM).unwrap().document).unwrap();
        assert!(roster.is_active_person(&first.id));
        assert!(roster.peers.values().all(|p| p.person != Some(first.id)));

        // Remove and re-add: respects monotonic revocation by allocating a fresh UUID.
        remove_member(&mut store, issuer, first.id).unwrap();
        let roster_after_remove = People::load(&store.load(PEOPLE_ROOM).unwrap().document).unwrap();
        assert!(!roster_after_remove.is_active_person(&first.id));

        let readded = upsert_virtual_member(
            &mut store,
            issuer,
            "mosaico:agent:dev-pi",
            "dev-pi",
            Some("Mosaico · pi"),
        )
        .unwrap();
        assert_ne!(readded.id, first.id);
        let roster_after_readd = People::load(&store.load(PEOPLE_ROOM).unwrap().document).unwrap();
        assert!(roster_after_readd.is_active_person(&readded.id));
        roster_after_remove
            .validate_successor(&roster_after_readd)
            .unwrap();

        // Calling again after re-add matches existing active person instead of duplicating.
        let readded_again = upsert_virtual_member(
            &mut store,
            issuer,
            "mosaico:agent:dev-pi",
            "dev-pi",
            Some("Mosaico · pi"),
        )
        .unwrap();
        assert_eq!(readded_again.id, readded.id);
    }

    #[test]
    fn set_peer_path_scope_persists_clears_and_validates_membership() {
        let dir = tempfile::tempdir().unwrap();
        let mut store = CheckpointStore::open(&dir.path().join("state.sqlite")).unwrap();
        let issuer = SecretKey::generate().public();
        let outsider = SecretKey::generate().public();
        let _group = create(&mut store, "Personal", issuer, "Pablo").unwrap();

        // Default scope is unrestricted and omitted from `peer_scopes`.
        let roster = People::load(&store.load(PEOPLE_ROOM).unwrap().document).unwrap();
        assert!(roster.peer_scope(&issuer).is_unrestricted());
        assert!(roster.peer_scopes.is_empty());

        // Outsider cannot set a path scope.
        assert!(
            set_peer_path_scope(
                &mut store,
                outsider,
                PathScope::parse(["/journal"]).unwrap(),
            )
            .is_err()
        );

        // Active peer sets restricted scope and reloads cleanly.
        let scoped = PathScope::parse(["/journal", "/work/alpha"]).unwrap();
        set_peer_path_scope(&mut store, issuer, scoped.clone()).unwrap();
        let roster = People::load(&store.load(PEOPLE_ROOM).unwrap().document).unwrap();
        assert_eq!(roster.peer_scope(&issuer), &scoped);
        assert_eq!(roster.peer_scopes.get(&issuer), Some(&scoped));

        // Resetting to unrestricted deletes the map entry cleanly.
        set_peer_path_scope(&mut store, issuer, PathScope::unrestricted()).unwrap();
        let roster = People::load(&store.load(PEOPLE_ROOM).unwrap().document).unwrap();
        assert!(roster.peer_scope(&issuer).is_unrestricted());
        assert!(roster.peer_scopes.is_empty());
    }

    #[test]
    fn commit_linked_device_peer_sets_scope_and_idempotently_revokes_prior_device_without_self_revoke()
     {
        let dir = tempfile::tempdir().unwrap();
        let mut store = CheckpointStore::open(&dir.path().join("state.sqlite")).unwrap();
        let issuer = SecretKey::generate().public();
        let outsider = SecretKey::generate().public();
        let group = create(&mut store, "Personal", issuer, "Pablo").unwrap();
        let shared_device_id = Uuid::new_v4();
        let other_device_id = Uuid::new_v4();

        // Even if the issuer shares the same device_id, retrying must never self-revoke issuer.
        register_device_metadata(&mut store, issuer, shared_device_id, "Host", Some("mac"))
            .unwrap();

        // Outsider cannot link a device.
        assert!(
            commit_linked_device_peer(
                &mut store,
                outsider,
                shared_device_id,
                "Laptop",
                Some("mac"),
                &PathScope::unrestricted(),
            )
            .is_err()
        );

        // Link another unrelated device first so we can verify it is not affected.
        let (_, other_key, _) = commit_linked_device_peer(
            &mut store,
            issuer,
            other_device_id,
            "iPad",
            Some("ipad"),
            &PathScope::unrestricted(),
        )
        .unwrap();

        // First link for shared_device_id with restricted scope.
        let journal_scope = PathScope::parse(["/journal"]).unwrap();
        let (linked_group, first_key, first_snapshot) = commit_linked_device_peer(
            &mut store,
            issuer,
            shared_device_id,
            "Rocking Life",
            Some("iphone"),
            &journal_scope,
        )
        .unwrap();
        assert_eq!(linked_group, group);
        let roster = People::load(&store.load(PEOPLE_ROOM).unwrap().document).unwrap();
        assert!(roster.is_active_peer(&issuer));
        assert!(roster.is_active_peer(&other_key.public()));
        assert!(roster.is_active_peer(&first_key.public()));
        assert_eq!(roster.peer_scope(&first_key.public()), &journal_scope);
        assert!(roster.peer_scope(&other_key.public()).is_unrestricted());
        assert!(!roster.peer_scopes.contains_key(&other_key.public()));

        let snap_doc = LoroDoc::new();
        snap_doc.import(&first_snapshot).unwrap();
        let snap_roster = People::load(&snap_doc).unwrap();
        assert_eq!(snap_roster.peer_scope(&first_key.public()), &journal_scope);

        // Retry with the same device_id revokes first_key without revoking issuer or other_key.
        let work_scope = PathScope::parse(["/work"]).unwrap();
        let (_, second_key, second_snapshot) = commit_linked_device_peer(
            &mut store,
            issuer,
            shared_device_id,
            "Rocking Life",
            Some("iphone"),
            &work_scope,
        )
        .unwrap();
        assert_ne!(first_key.public(), second_key.public());
        let roster_after = People::load(&store.load(PEOPLE_ROOM).unwrap().document).unwrap();
        assert!(roster_after.is_active_peer(&issuer));
        assert!(roster_after.is_active_peer(&other_key.public()));
        assert!(!roster_after.is_active_peer(&first_key.public()));
        assert!(roster_after.revoked_peers.contains(&first_key.public()));
        assert!(roster_after.is_active_peer(&second_key.public()));
        assert_eq!(roster_after.peer_scope(&second_key.public()), &work_scope);

        let snap2_doc = LoroDoc::new();
        snap2_doc.import(&second_snapshot).unwrap();
        let snap2_roster = People::load(&snap2_doc).unwrap();
        assert!(!snap2_roster.is_active_peer(&first_key.public()));
        assert!(snap2_roster.is_active_peer(&second_key.public()));
        assert_eq!(snap2_roster.peer_scope(&second_key.public()), &work_scope);
    }
}
