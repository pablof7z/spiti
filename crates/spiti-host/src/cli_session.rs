use std::env;

use notes_peer::{
    history::{AgentCommitAttribution, CommitActor, format_commit_attribution},
    nostr_identity::{NostrKeypair, SignedAgentProof},
};
use serde::{Deserialize, Serialize};

/// Explicit caller identity carried on write RPCs for commit attribution and presence.
#[derive(Clone, Debug, Eq, PartialEq, Deserialize, Serialize)]
pub struct EditSession {
    pub id: String,
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub agent_proof: Option<SignedAgentProof>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub actor: Option<CommitActor>,
}

impl EditSession {
    pub fn display_actor(&self) -> CommitActor {
        if let Some(actor) = &self.actor {
            return actor.clone();
        }
        let id = self
            .agent_proof
            .as_ref()
            .map(|p| &p.npub)
            .unwrap_or(&self.id);
        let name = self
            .title
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(&self.id);
        CommitActor {
            system: "agent".into(),
            id: id.chars().filter(|c| !c.is_control()).take(128).collect(),
            handle: name.chars().filter(|c| !c.is_control()).take(60).collect(),
        }
    }

    pub fn to_commit_attribution(&self) -> AgentCommitAttribution {
        AgentCommitAttribution {
            session_id: self.id.clone(),
            session_title: self.title.clone(),
            actor: Some(self.display_actor()),
        }
    }

    pub fn commit_message(&self) -> String {
        format_commit_attribution(&self.to_commit_attribution())
    }
}

fn trimmed_var(env_get: &impl Fn(&str) -> Option<String>, key: &str) -> Option<String> {
    env_get(key)
        .map(|v| v.trim().to_owned())
        .filter(|v| !v.is_empty())
}

/// Resolves caller identity strictly from explicit environment variables.
pub fn resolve_current_cli_session() -> Option<EditSession> {
    resolve_cli_session_from(|key| env::var(key).ok())
}

pub(crate) fn resolve_cli_session_from(
    env_get: impl Fn(&str) -> Option<String>,
) -> Option<EditSession> {
    let agent_proof = trimmed_var(&env_get, "AGENT_NSEC")
        .and_then(|nsec| NostrKeypair::from_nsec(&nsec).ok())
        .map(|kp| {
            let now_ms = crate::change_attribution::now_epoch_ms();
            SignedAgentProof::sign(&kp, now_ms)
        });
    let title = trimmed_var(&env_get, "SPITI_SESSION_TITLE");

    if trimmed_var(&env_get, "SPITI_HOOK_LOOPBACK").as_deref() == Some("1") {
        return Some(EditSession {
            id: crate::hooks::HOOK_LOOPBACK_SESSION_ID.to_owned(),
            title,
            agent_proof,
            actor: None,
        });
    }

    let explicit_id = trimmed_var(&env_get, "SPITI_SESSION_ID");
    let pubkey = trimmed_var(&env_get, "MOSAICO_PUBKEY");
    let handle = trimmed_var(&env_get, "MOSAICO_HANDLE")
        .or_else(|| trimmed_var(&env_get, "SPITI_ACTOR_HANDLE"));

    let actor = match (&pubkey, &handle) {
        (Some(pk), Some(h)) => CommitActor::new("mosaico", pk, h),
        (None, Some(h)) => CommitActor::new("agent", explicit_id.as_deref().unwrap_or(h), h),
        _ => None,
    };

    let id = explicit_id
        .or_else(|| pubkey.map(|pk| format!("mosaico:{pk}")))
        .or_else(|| agent_proof.as_ref().map(|p| format!("agent:{}", p.npub)))
        .or_else(|| {
            actor
                .as_ref()
                .map(|a| format!("{}:{}", a.system, a.handle.trim_start_matches('@')))
        })?;

    Some(EditSession {
        id,
        title,
        agent_proof,
        actor,
    })
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;

    use super::*;

    fn env_of(pairs: &[(&str, &str)]) -> impl Fn(&str) -> Option<String> {
        let map: HashMap<String, String> = pairs
            .iter()
            .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
            .collect();
        move |k| map.get(k).cloned()
    }

    #[test]
    fn loopback_takes_precedence_and_ignores_mosaico_actor() {
        let session = resolve_cli_session_from(env_of(&[
            ("SPITI_HOOK_LOOPBACK", "1"),
            ("SPITI_SESSION_ID", "custom"),
            ("MOSAICO_PUBKEY", "npub1abc"),
            ("MOSAICO_HANDLE", "agent"),
        ]))
        .expect("resolved");
        assert_eq!(session.id, crate::hooks::HOOK_LOOPBACK_SESSION_ID);
        assert!(session.actor.is_none());
    }

    #[test]
    fn explicit_env_resolves_session_and_mosaico_actor() {
        let session = resolve_cli_session_from(env_of(&[
            ("SPITI_SESSION_ID", "s-42"),
            ("MOSAICO_PUBKEY", "npub1abc"),
            ("MOSAICO_HANDLE", "pace-agy"),
        ]))
        .expect("resolved");
        assert_eq!(session.id, "s-42");
        assert_eq!(
            session
                .actor
                .as_ref()
                .map(|a| (a.system.as_str(), a.handle.as_str())),
            Some(("mosaico", "@pace-agy"))
        );
    }

    #[test]
    fn ambient_terminal_vars_produce_no_session() {
        let session = resolve_cli_session_from(env_of(&[
            ("TERM_SESSION_ID", "term-1"),
            ("TMUX_PANE", "%3"),
            ("CODEX_THREAD_ID", "thread-9"),
        ]));
        assert!(session.is_none());
    }

    #[test]
    fn handle_without_session_id_still_produces_agent_session() {
        let spiti_actor = resolve_cli_session_from(env_of(&[("SPITI_ACTOR_HANDLE", "helper-bot")]))
            .expect("resolved from SPITI_ACTOR_HANDLE");
        assert_eq!(spiti_actor.id, "agent:helper-bot");
        assert_eq!(
            spiti_actor
                .actor
                .as_ref()
                .map(|a| (a.system.as_str(), a.handle.as_str())),
            Some(("agent", "helper-bot"))
        );

        let mosaico_actor = resolve_cli_session_from(env_of(&[("MOSAICO_HANDLE", "@gale-agy")]))
            .expect("resolved from MOSAICO_HANDLE");
        assert_eq!(mosaico_actor.id, "agent:gale-agy");
        assert_eq!(
            mosaico_actor
                .actor
                .as_ref()
                .map(|a| (a.system.as_str(), a.handle.as_str())),
            Some(("agent", "@gale-agy"))
        );
    }
}
