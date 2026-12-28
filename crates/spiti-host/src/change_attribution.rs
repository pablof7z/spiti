use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::time::{SystemTime, UNIX_EPOCH};

use anyhow::Result;
use loro::{LoroDoc, VersionVector};
use notes_peer::{
    checkpoint::CheckpointStore,
    group::People,
    history::parse_agent_session_message,
    property_schema::{PropertyObservation, PropertyProvider},
};
use serde_json::Value;
use uuid::Uuid;

pub(crate) fn now_epoch_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

pub(crate) fn load_plugin_room_doc(
    store: &CheckpointStore,
    note_uuid: Uuid,
) -> Result<Option<LoroDoc>> {
    let plugin_room = notes_peer::plugins::note_data::plugin_data_room(note_uuid);
    if !store.contains(&plugin_room)? {
        return Ok(None);
    }
    Ok(Some(store.load(&plugin_room)?.document))
}

pub(crate) fn hook_frontmatter(
    properties: &HashMap<String, PropertyObservation>,
) -> BTreeMap<String, Value> {
    properties
        .iter()
        .filter(|(_, observed)| {
            matches!(
                observed.provider,
                PropertyProvider::Authored | PropertyProvider::Plugin
            )
        })
        .map(|(key, observed)| {
            let value = match observed.provider {
                PropertyProvider::Plugin => Value::String(observed.raw.clone()),
                _ => observed.json_scalar(),
            };
            (key.clone(), value)
        })
        .collect()
}

fn is_agent_peer(people: Option<&People>, peer_id: u64) -> bool {
    people.is_some_and(|p| {
        matches!(
            p.author_for_peer_id(peer_id),
            Some(notes_peer::group::PeerAuthor::Nostr(member)) if member.is_agent
        )
    })
}

/// Returns `true` if any commit since `prev_version` was authored by a non-agent
/// (neither carrying an `agent-session:` commit message nor authored by a Nostr agent peer).
pub(crate) fn has_non_agent_change_since(
    doc: &LoroDoc,
    prev_version: Option<&VersionVector>,
    people: Option<&People>,
) -> bool {
    let tips: Vec<loro::ID> = doc.oplog_frontiers().iter().collect();
    if tips.is_empty() {
        return false;
    }
    let mut saw_human = false;
    let _ = doc.travel_change_ancestors(&tips, &mut |meta| {
        let end_counter = meta.id.counter.saturating_add(meta.len as i32);
        let prev_counter = prev_version
            .and_then(|vv| vv.get(&meta.id.peer).copied())
            .unwrap_or(0);
        if end_counter <= prev_counter {
            return std::ops::ControlFlow::Continue(());
        }
        let (agent_id, _) = parse_agent_session_message(Some(meta.message()));
        if agent_id.is_none() && !is_agent_peer(people, meta.id.peer) {
            saw_human = true;
            return std::ops::ControlFlow::Break(());
        }
        std::ops::ControlFlow::Continue(())
    });
    saw_human
}

/// Summarizes whether every catalog commit since a previous version came from an agent
/// (via `agent-session:` commit message OR Nostr `People::is_agent` peer identity).
#[derive(Clone, Debug, Default)]
pub(crate) struct CatalogAgentAttribution {
    pub agent_only: bool,
    pub session_id: Option<String>,
}

pub(crate) fn catalog_agent_attribution_since(
    doc: &LoroDoc,
    prev_version: &VersionVector,
    people: Option<&People>,
) -> CatalogAgentAttribution {
    let tips: Vec<loro::ID> = doc.oplog_frontiers().iter().collect();
    if tips.is_empty() {
        return CatalogAgentAttribution::default();
    }
    let mut saw_any = false;
    let mut saw_human = false;
    let mut sessions: BTreeSet<String> = BTreeSet::new();
    let _ = doc.travel_change_ancestors(&tips, &mut |meta| {
        let end_counter = meta.id.counter.saturating_add(meta.len as i32);
        let prev_counter = prev_version.get(&meta.id.peer).copied().unwrap_or(0);
        if end_counter <= prev_counter {
            return std::ops::ControlFlow::Continue(());
        }
        saw_any = true;
        let (agent_id, _) = parse_agent_session_message(Some(meta.message()));
        if let Some(id) = agent_id {
            sessions.insert(id);
        } else if !is_agent_peer(people, meta.id.peer) {
            saw_human = true;
            return std::ops::ControlFlow::Break(());
        }
        std::ops::ControlFlow::Continue(())
    });
    if !saw_any || saw_human {
        CatalogAgentAttribution::default()
    } else {
        CatalogAgentAttribution {
            agent_only: true,
            session_id: sessions.into_iter().next(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use notes_peer::group::{Group, NostrMember};

    fn people_with_nostr_agent(peer_id: u64, is_agent: bool) -> People {
        let npub = "npub1testagent00000000000000000000000000000000000000000000000000".to_owned();
        let mut nostr_members = BTreeMap::new();
        nostr_members.insert(
            npub.clone(),
            NostrMember {
                npub: npub.clone(),
                name: "Bot".to_owned(),
                detail: None,
                is_agent,
            },
        );
        let mut nostr_loro_peers = BTreeMap::new();
        nostr_loro_peers.insert(peer_id, npub);
        People {
            group: Group {
                id: Uuid::new_v4(),
                name: "Test".to_owned(),
            },
            people: BTreeMap::new(),
            peers: BTreeMap::new(),
            peer_scopes: BTreeMap::new(),
            avatars: BTreeMap::new(),
            auto_hide_properties: Vec::new(),
            revoked_people: BTreeSet::new(),
            revoked_peers: BTreeSet::new(),
            hidden_people: BTreeSet::new(),
            nostr_members,
            nostr_member_active: BTreeMap::new(),
            nostr_peers: BTreeMap::new(),
            nostr_loro_peers,
        }
    }

    #[test]
    fn catalog_agent_attribution_recognizes_nostr_agent_peer_without_session_message() {
        let doc = LoroDoc::new();
        doc.set_peer_id(101).unwrap();
        let before = doc.oplog_vv();
        doc.get_text("content").insert(0, "agent move").unwrap();
        doc.commit();

        let agent_people = people_with_nostr_agent(101, true);
        let attr = catalog_agent_attribution_since(&doc, &before, Some(&agent_people));
        assert!(attr.agent_only);
        assert_eq!(attr.session_id, None);
        assert!(!has_non_agent_change_since(
            &doc,
            Some(&before),
            Some(&agent_people)
        ));

        let human_people = people_with_nostr_agent(101, false);
        let human_attr = catalog_agent_attribution_since(&doc, &before, Some(&human_people));
        assert!(!human_attr.agent_only);
        assert!(has_non_agent_change_since(
            &doc,
            Some(&before),
            Some(&human_people)
        ));
    }
}
