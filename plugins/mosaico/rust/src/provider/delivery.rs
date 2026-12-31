//! Sends prompts and question answers through the Mosaico relay.

use std::collections::HashMap;
use std::sync::Arc;

use super::MosaicoActionResult;
use fava_event_builder::EventBuilder;
use fava_primitives::{Event, PublicKey};
use fava_signer::Signer;
use fava_signer_local::LocalSigner;
use percent_encoding::{AsciiSet, NON_ALPHANUMERIC, utf8_percent_encode};
use serde::Deserialize;
use spiti_extension_core::ExtensionError;

use super::conversation::MosaicoResourcePath;
use super::{
    DecodedProfile, MosaicoMountOptions, MosaicoPathProvider, event_tag_rows, truncate_chars,
};
use crate::client::{
    CHAT_BACKFILL_LIMIT, KIND_CHAT, MOSAICO_OP_SESSION_DISPATCH, custom_tag, strip_hash_prefix,
};

/// Result of dispatching a rendered Mosaico Action prompt over NIP-29.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DispatchActionPromptResult {
    pub event_id: String,
    pub dispatched_new_session: bool,
    pub agent: Option<String>,
    pub channel: Option<String>,
    pub uri: Option<String>,
}

fn percent_encode_uri_component(input: &str) -> String {
    const URI_COMPONENT: &AsciiSet = &NON_ALPHANUMERIC
        .remove(b'-')
        .remove(b'_')
        .remove(b'.')
        .remove(b'~');
    utf8_percent_encode(input, URI_COMPONENT).to_string()
}

pub(super) fn format_mosaico_channel_uri(
    channel: &str,
    agent: Option<&str>,
    relay: Option<&str>,
) -> String {
    let encoded_channel = channel
        .trim_matches('/')
        .split('/')
        .filter(|segment| !segment.is_empty())
        .map(percent_encode_uri_component)
        .collect::<Vec<_>>()
        .join("/");
    let mut query = Vec::new();
    if let Some(agent) = agent {
        query.push(format!("agent={}", percent_encode_uri_component(agent)));
    }
    if let Some(relay) = relay {
        query.push(format!("relay={}", percent_encode_uri_component(relay)));
    }
    if query.is_empty() {
        format!("mosaico://{encoded_channel}/")
    } else {
        format!("mosaico://{encoded_channel}/?{}", query.join("&"))
    }
}

fn displayed_agent_handle(handle: &str) -> Option<String> {
    let handle = handle.trim().trim_start_matches('@');
    (!handle.is_empty() && !handle.starts_with("npub1") && PublicKey::from_hex(handle).is_err())
        .then(|| handle.to_string())
}

#[derive(Debug, Deserialize)]
pub(super) struct SendToSessionPayload {
    pub target: String,
    pub message: String,
}

#[derive(Debug, Deserialize)]
pub(super) struct DispatchAgentPayload {
    pub target: String,
    pub workspace: String,
    pub message: String,
    #[serde(default)]
    pub channels: Vec<String>,
}

#[derive(Debug, Deserialize)]
pub(super) struct AnswerQuestionPayload {
    pub question_event_id: String,
    pub answers: Vec<nip29_questions::QuestionAnswer>,
}

#[derive(Debug)]
pub(super) enum MosaicoProviderAction {
    SendToSession(SendToSessionPayload),
    DispatchAgent(DispatchAgentPayload),
    AnswerQuestion(AnswerQuestionPayload),
}

impl MosaicoProviderAction {
    pub(super) fn decode_str(action_id: &str, raw: &str) -> Result<Self, ExtensionError> {
        match action_id {
            "send_to_session" => serde_json::from_str::<SendToSessionPayload>(raw)
                .map(Self::SendToSession)
                .map_err(|e| {
                    ExtensionError::InvalidAction(format!("invalid send_to_session payload: {e}"))
                }),
            "dispatch_agent" => serde_json::from_str::<DispatchAgentPayload>(raw)
                .map(Self::DispatchAgent)
                .map_err(|e| {
                    ExtensionError::InvalidAction(format!("invalid dispatch_agent payload: {e}"))
                }),
            "answer_question" => serde_json::from_str::<AnswerQuestionPayload>(raw)
                .map(Self::AnswerQuestion)
                .map_err(|e| {
                    ExtensionError::InvalidAction(format!("invalid answer_question payload: {e}"))
                }),
            other => Err(ExtensionError::InvalidAction(format!(
                "unsupported Mosaico action: {other}"
            ))),
        }
    }
}

#[derive(Debug, Deserialize)]
struct DirectChannelActionMeta {
    channel: Option<String>,
    #[serde(default)]
    relay: Option<String>,
}

impl MosaicoPathProvider {
    pub fn invoke_direct_channel(
        &self,
        action_id: &str,
        params_json: &str,
    ) -> Result<MosaicoActionResult, ExtensionError> {
        let meta: DirectChannelActionMeta = serde_json::from_str(params_json).map_err(|error| {
            ExtensionError::InvalidAction(format!("invalid {action_id} params JSON: {error}"))
        })?;
        let channel = meta
            .channel
            .as_deref()
            .ok_or_else(|| ExtensionError::InvalidAction("A channel name is required.".into()))?;
        let relay = meta
            .relay
            .as_deref()
            .map(str::trim)
            .filter(|value| !value.is_empty());
        let destination = MosaicoResourcePath::direct_channel(channel)?;
        if action_id == "dispatch_agent" {
            return Err(ExtensionError::InvalidAction(
                "Agent dispatch requires a mounted Mosaico view.".into(),
            ));
        }
        let action = MosaicoProviderAction::decode_str(action_id, params_json)?;
        self.invoke_target(&Self::direct_channel_options(relay), destination, action)
    }

    fn publish_session_mention(
        &self,
        relay: Option<&str>,
        group_id: &str,
        target: &str,
        target_pk: PublicKey,
        message: &str,
    ) -> Result<String, ExtensionError> {
        let body = displayed_agent_handle(target)
            .map(|handle| format!("@{handle}"))
            .filter(|mention| !message.contains(mention))
            .map_or_else(
                || message.to_string(),
                |mention| format!("{mention} {message}"),
            );
        let draft = EventBuilder::new()
            .kind(KIND_CHAT)
            .set_content(body)
            .tag(custom_tag("p", [target_pk.to_hex()]));
        self.client.publish_group_event(relay, group_id, draft)
    }

    fn dispatch_to_backend_agent(
        &self,
        relay: Option<&str>,
        backend_pk: PublicKey,
        target: &str,
        workspace: &str,
        route_group_id: &str,
        channel_group_ids: &[String],
        message: &str,
    ) -> Result<(String, String, PublicKey), ExtensionError> {
        let nonce = LocalSigner::generate().public_key().to_hex();
        let backend_hex = backend_pk.to_hex();
        let mut dispatch_draft = EventBuilder::new()
            .kind(KIND_CHAT)
            .set_content(format!("Dispatch @{target} in #{workspace}"))
            .tag(custom_tag("mosaico-op", [MOSAICO_OP_SESSION_DISPATCH]))
            .tag(custom_tag("p", [backend_hex.as_str()]))
            .tag(custom_tag("dispatch", [backend_hex.as_str(), target]))
            .tag(custom_tag("workspace", [workspace]))
            .tag(custom_tag("dispatch-nonce", [&nonce[..16]]));

        for ch in channel_group_ids {
            dispatch_draft = dispatch_draft.tag(custom_tag("channel", [ch.as_str()]));
        }

        // Step 1: publish `session.dispatch.v1` to spawn the session.
        let dispatch_event_id =
            self.client
                .publish_group_event(relay, route_group_id, dispatch_draft)?;

        // Step 2: wait for the spawned session's `kind:30315` ACK (`["e", dispatch_event_id]`),
        // then send the actual prompt `p`-tagged to that spawned session.
        let spawned_pubkey = self.client.wait_dispatch_ack(relay, &dispatch_event_id)?;
        let prompt_draft = EventBuilder::new()
            .kind(KIND_CHAT)
            .set_content(message.to_string())
            .tag(custom_tag("p", [spawned_pubkey.to_hex()]));
        let prompt_event_id =
            self.client
                .publish_group_event(relay, route_group_id, prompt_draft)?;

        Ok((dispatch_event_id, prompt_event_id, spawned_pubkey))
    }

    fn find_backend_for_agent<'a>(
        profiles: &'a HashMap<PublicKey, DecodedProfile>,
        target: &str,
        workspace_hint: Option<&str>,
    ) -> Option<&'a DecodedProfile> {
        profiles
            .values()
            .filter(|p| p.is_backend)
            .find(|p| {
                p.agents
                    .iter()
                    .any(|(slug, _)| slug.eq_ignore_ascii_case(target))
                    && workspace_hint.is_none_or(|ws| {
                        p.workspaces.is_empty()
                            || p.workspaces.iter().any(|w| w.eq_ignore_ascii_case(ws))
                    })
            })
            .or_else(|| {
                profiles.values().find(|p| {
                    p.is_backend
                        && p.agents
                            .iter()
                            .any(|(slug, _)| slug.eq_ignore_ascii_case(target))
                })
            })
    }

    /// Dispatches a rendered Mosaico Action prompt to either a live active session
    /// or a permanent agent (spawning a new session via `session.dispatch.v1`) over NIP-29.
    pub fn dispatch_action_prompt(
        &self,
        target: &str,
        message: &str,
        workspace_hint: Option<&str>,
        relay_override: Option<&str>,
    ) -> Result<DispatchActionPromptResult, ExtensionError> {
        let opts = MosaicoMountOptions {
            relay: relay_override.map(ToString::to_string),
            ..MosaicoMountOptions::default()
        };
        let channels = self.load_channels(&opts)?;
        let profiles = self.load_profiles(&opts).unwrap_or_default();
        let sessions = self
            .load_sessions(&opts, &profiles, &channels)
            .unwrap_or_default();

        // 1. If `target` matches an active session handle on the relay, message it directly.
        if let Some(session) = sessions
            .iter()
            .find(|s| s.dto.handle.eq_ignore_ascii_case(target))
            && let Some(group_id) = session.group_ids.first()
        {
            let event_id = self.publish_session_mention(
                opts.relay.as_deref(),
                group_id,
                target,
                session.pubkey,
                message,
            )?;
            let channel = channels
                .iter()
                .find(|c| c.group_id == *group_id)
                .map(|c| strip_hash_prefix(&c.display_path).to_string());
            let agent = displayed_agent_handle(&session.dto.handle);
            let uri = channel.as_deref().map(|name| {
                format_mosaico_channel_uri(name, agent.as_deref(), opts.relay.as_deref())
            });
            return Ok(DispatchActionPromptResult {
                event_id,
                dispatched_new_session: false,
                agent,
                channel,
                uri,
            });
        }

        // 2. Otherwise resolve `target` as a permanent agent advertised by a Mosaico backend.
        let requested_workspace = workspace_hint
            .map(|w| strip_hash_prefix(w).trim().to_string())
            .filter(|w| !w.is_empty());

        let backend =
            Self::find_backend_for_agent(&profiles, target, requested_workspace.as_deref())
                .ok_or_else(|| {
                    ExtensionError::NotFound(format!(
                        "No active Mosaico session or permanent agent `{target}` found on relay"
                    ))
                })?;

        let workspace = requested_workspace
            .or_else(|| backend.workspaces.first().cloned())
            .or_else(|| {
                channels
                    .first()
                    .map(|c| strip_hash_prefix(&c.display_path).to_string())
            })
            .ok_or_else(|| {
                ExtensionError::InvalidAction(format!(
                    "Cannot determine workspace for permanent agent `{target}`"
                ))
            })?;

        let route_group_id = self
            .resolve_group_id(&workspace, &channels)
            .unwrap_or_else(|| strip_hash_prefix(&workspace).to_string());

        let (_, prompt_event_id, spawned_pubkey) = self.dispatch_to_backend_agent(
            opts.relay.as_deref(),
            backend.pubkey,
            target,
            &workspace,
            &route_group_id,
            std::slice::from_ref(&route_group_id),
            message,
        )?;

        let hydrated = self.hydrate_missing_profiles(&opts, &profiles, &[spawned_pubkey]);
        let resolved_agent = hydrated
            .get(&spawned_pubkey)
            .and_then(|p| displayed_agent_handle(&p.handle));
        let resolved_channel = channels
            .iter()
            .find(|c| c.group_id == route_group_id)
            .map(|c| strip_hash_prefix(&c.display_path).to_string());
        let uri = resolved_channel.as_deref().map(|name| {
            format_mosaico_channel_uri(name, resolved_agent.as_deref(), opts.relay.as_deref())
        });
        Ok(DispatchActionPromptResult {
            event_id: prompt_event_id,
            dispatched_new_session: true,
            agent: resolved_agent,
            channel: resolved_channel,
            uri,
        })
    }

    pub(super) fn invoke_target(
        &self,
        opts: &MosaicoMountOptions,
        destination: MosaicoResourcePath<'_>,
        action: MosaicoProviderAction,
    ) -> Result<MosaicoActionResult, ExtensionError> {
        match action {
            MosaicoProviderAction::SendToSession(payload) => {
                let target = payload.target.trim().trim_start_matches('@');
                if target.is_empty() {
                    return Err(ExtensionError::InvalidAction(
                        "missing target handle".to_string(),
                    ));
                }
                let message = payload.message.trim();
                if message.is_empty() {
                    return Err(ExtensionError::InvalidAction("missing message".to_string()));
                }

                let session_opts = opts.including_stopped_sessions();
                let channels = self.load_channels(&session_opts)?;
                let profiles = self.load_profiles(&session_opts)?;
                let sessions = self.load_sessions(&session_opts, &profiles, &channels)?;

                let target_session = sessions
                    .iter()
                    .find(|s| s.dto.handle.eq_ignore_ascii_case(target));
                let target_pk = target_session
                    .map(|s| s.pubkey)
                    .or_else(|| {
                        profiles
                            .values()
                            .find(|p| !p.is_backend && p.handle.eq_ignore_ascii_case(target))
                            .map(|p| p.pubkey)
                    })
                    .or_else(|| PublicKey::from_hex(target).ok())
                    .ok_or_else(|| {
                        ExtensionError::NotFound(format!(
                            "Mosaico session @{target} not found on relay"
                        ))
                    })?;

                let group_id = if let Some(channel) = destination.channel() {
                    self.channel_group_id(channel, &channels)?
                } else if let Some(gid) = target_session.and_then(|s| s.group_ids.first().cloned())
                {
                    gid
                } else {
                    return Err(ExtensionError::InvalidAction(format!(
                        "Cannot determine NIP-29 channel for @{target}"
                    )));
                };

                let event_id = self.publish_session_mention(
                    opts.relay.as_deref(),
                    &group_id,
                    target,
                    target_pk,
                    message,
                )?;
                let updated = self.read_target(opts, destination).ok();
                Ok(MosaicoActionResult {
                    message: Some(match displayed_agent_handle(target) {
                        Some(handle) => format!("Sent to @{handle} ({event_id})"),
                        None => format!("Sent to the linked agent ({event_id})"),
                    }),
                    updated_payload: updated,
                })
            }
            MosaicoProviderAction::DispatchAgent(payload) => {
                let target = payload.target.trim();
                if target.is_empty() {
                    return Err(ExtensionError::InvalidAction(
                        "missing target agent".to_string(),
                    ));
                }
                let workspace = strip_hash_prefix(&payload.workspace).trim();
                if workspace.is_empty() {
                    return Err(ExtensionError::InvalidAction(
                        "missing workspace".to_string(),
                    ));
                }
                let message = payload.message.trim();
                if message.is_empty() {
                    return Err(ExtensionError::InvalidAction("missing message".to_string()));
                }

                let channels = self.load_channels(opts)?;
                let profiles = self.load_profiles(opts)?;

                let backend = Self::find_backend_for_agent(&profiles, target, Some(workspace))
                    .ok_or_else(|| {
                        ExtensionError::NotFound(format!(
                            "No Mosaico backend advertising agent `{target}` for workspace `{workspace}`"
                        ))
                    })?;

                let route_group_id = self
                    .resolve_group_id(workspace, &channels)
                    .unwrap_or_else(|| strip_hash_prefix(workspace).to_string());
                let mut extra_channels: Vec<String> = payload
                    .channels
                    .iter()
                    .map(|c| {
                        self.resolve_group_id(c, &channels)
                            .unwrap_or_else(|| strip_hash_prefix(c).to_string())
                    })
                    .collect();
                if extra_channels.is_empty() {
                    extra_channels.push(route_group_id.clone());
                }

                let (dispatch_event_id, prompt_event_id, _) = self.dispatch_to_backend_agent(
                    opts.relay.as_deref(),
                    backend.pubkey,
                    target,
                    workspace,
                    &route_group_id,
                    &extra_channels,
                    message,
                )?;

                Ok(MosaicoActionResult {
                    message: Some(format!(
                        "Dispatched @{target} ({dispatch_event_id}, prompt {prompt_event_id})"
                    )),
                    updated_payload: None,
                })
            }
            MosaicoProviderAction::AnswerQuestion(payload) => {
                let question_event_id = payload.question_event_id.trim();
                if question_event_id.is_empty() {
                    return Err(ExtensionError::InvalidAction(
                        "missing question_event_id".to_string(),
                    ));
                }
                let answers = payload.answers;

                let session_opts = opts.including_stopped_sessions();
                let channels = self.load_channels(&session_opts)?;
                let profiles = self.load_profiles(&session_opts)?;

                let candidate_group_ids: Vec<String> = if let Some(channel) = destination.channel()
                {
                    vec![self.channel_group_id(channel, &channels)?]
                } else if let Some(handle) = destination.session() {
                    self.find_session_conversation(handle, &session_opts, &profiles, &channels)?
                        .group_ids
                } else {
                    return Err(ExtensionError::InvalidAction(
                        "answer_question requires a channel or session path".to_string(),
                    ));
                };

                let mut matched: Option<(String, Arc<Event>)> = None;
                for gid in &candidate_group_ids {
                    let events = self.client.fetch_channel_messages(
                        opts.relay.as_deref(),
                        gid,
                        CHAT_BACKFILL_LIMIT,
                    )?;
                    if let Some(ev) = events
                        .into_iter()
                        .find(|ev| ev.id.to_hex() == question_event_id)
                    {
                        matched = Some((gid.clone(), ev));
                        break;
                    }
                }
                let (target_group_id, question_event) = matched.ok_or_else(|| {
                    ExtensionError::NotFound(format!(
                        "question event {question_event_id} not found in channel cache"
                    ))
                })?;

                let rows = event_tag_rows(&question_event);
                let questions = nip29_questions::parse_questions(&rows).unwrap_or_default();
                if questions.is_empty() {
                    return Err(ExtensionError::InvalidAction(format!(
                        "event {question_event_id} does not contain valid structured questions"
                    )));
                }
                if !nip29_questions::valid_question_answers(&questions, &answers) {
                    return Err(ExtensionError::InvalidAction(
                        "answers failed validation against question schema".to_string(),
                    ));
                }

                let formatted = nip29_questions::format_answer_content(&questions, &answers);
                let author_handle = profiles
                    .get(&question_event.pubkey)
                    .map(|p| p.handle.as_str())
                    .filter(|h| !h.is_empty());
                let raw_content = match author_handle {
                    Some(handle) => format!("@{handle} {formatted}"),
                    None => formatted,
                };
                let content = truncate_chars(&raw_content, nip29_questions::MAX_CONTENT_CHARS);

                let contribution =
                    nip29_questions::AnswerContribution::new(question_event_id, content, answers)
                        .map_err(|e| ExtensionError::InvalidAction(e.to_string()))?;

                let mut draft = EventBuilder::new()
                    .kind(KIND_CHAT)
                    .set_content(contribution.content().to_string())
                    .tag(custom_tag("p", [question_event.pubkey.to_hex()]));
                for row in contribution.ordered_rows() {
                    if let Some((tag_name, rest)) = row.split_first() {
                        draft = draft.tag(custom_tag(tag_name, rest.iter().cloned()));
                    }
                }

                let event_id = self.client.publish_group_event(
                    opts.relay.as_deref(),
                    &target_group_id,
                    draft,
                )?;
                let updated = self.read_target(opts, destination).ok();
                Ok(MosaicoActionResult {
                    message: Some(format!("Answered question ({event_id})")),
                    updated_payload: updated,
                })
            }
        }
    }
}

#[cfg(test)]
mod uri_conformance_tests {
    use super::format_mosaico_channel_uri;

    #[test]
    fn mosaico_uri_conformance_fixture_matches_formatter() {
        let raw = include_str!("../../../tests/uri-conformance.json");
        let fixture: serde_json::Value = serde_json::from_str(raw).unwrap();
        for case in fixture["validCases"].as_array().unwrap() {
            let channel = case["channel"].as_str().unwrap();
            let agent = case["agent"].as_str();
            let relay = case["relay"].as_str();
            let expected = case["canonicalUri"].as_str().unwrap();
            assert_eq!(format_mosaico_channel_uri(channel, agent, relay), expected);
        }
    }
}
