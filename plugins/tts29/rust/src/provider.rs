//! Mount-relative `PathProvider` for TTS29 (`plugins/tts29/rust`).
//!
//! Virtual hierarchy under any TTS29 mount (e.g. `/tts29`):
//! - `""`               -> inbox container (`tts29.inbox`) listing top-level threads/items
//! - `"items/<id>"`     -> individual `SpokenItem` (`tts29.item`), container when it has children

use std::sync::Arc;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use spiti_plugin_api::{
    ArtifactPayload, DeltaKind, NodeCapabilities, PathProvider, PluginError, ProviderAction,
    ProviderActionResult, ProviderContext, ProviderDelta, StatusTone, VirtualNode, VirtualPage,
};
use tts29_protocol::{AcknowledgementState, AudioStatus, QuestionAnswer, SpokenItem};

use crate::client::{ProjectedTts29Group, Tts29Nip29Client, find_item_recursive};
use crate::config::{ResolvedTts29Target, Tts29LocalConfig, Tts29MountOptions};

pub const RESOURCE_KIND_INBOX: &str = "tts29.inbox";
pub const RESOURCE_KIND_ITEM: &str = "tts29.item";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Tts29InboxPayload {
    pub relay: String,
    pub group_id: String,
    pub signed_in_pubkey: Option<String>,
    pub blossom_urls: Vec<String>,
    pub items: Vec<SpokenItem>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Tts29ItemPayload {
    pub relay: String,
    pub group_id: String,
    pub signed_in_pubkey: Option<String>,
    pub blossom_urls: Vec<String>,
    pub item: SpokenItem,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LatestUnheardResult {
    pub item_id: Option<String>,
    pub title: Option<String>,
}

pub struct Tts29PathProvider {
    client: Arc<Tts29Nip29Client>,
}

impl Tts29PathProvider {
    pub fn new(client: Arc<Tts29Nip29Client>) -> Self {
        Self { client }
    }

    pub fn update_local_config(&self, config: Tts29LocalConfig) {
        self.client.update_local_config(config);
    }

    fn resolve_target(&self, ctx: &ProviderContext) -> Result<ResolvedTts29Target, PluginError> {
        let local = self.client.local_config();
        let mount = Tts29MountOptions::parse(&ctx.options_json)?;
        ResolvedTts29Target::resolve(&local, &mount)
    }

    pub fn query_plugin(&self, query_id: &str, params_json: &str) -> Result<Vec<u8>, PluginError> {
        match query_id {
            "latest_unheard" => {
                let mount = Tts29MountOptions::parse(params_json).unwrap_or_default();
                let local = self.client.local_config();
                let target = ResolvedTts29Target::resolve(&local, &mount)?;
                let projected = self.client.project_group(&target)?;
                let latest = projected
                    .snapshot
                    .items
                    .iter()
                    .find(|item| !is_archived(item) && !is_heard(item));
                let result = LatestUnheardResult {
                    item_id: latest.map(|i| i.id.clone()),
                    title: latest.map(item_display_title),
                };
                serde_json::to_vec(&result).map_err(|e| PluginError::ProviderFailure(e.to_string()))
            }
            _ => Err(PluginError::InvalidAction(format!(
                "unknown TTS29 query `{query_id}`"
            ))),
        }
    }

    fn build_payload(
        &self,
        target: &ResolvedTts29Target,
        rel_path: &str,
        projected: ProjectedTts29Group,
    ) -> Result<ArtifactPayload, PluginError> {
        let normalized = normalize_rel_path(rel_path);
        let cursor = Some(projected.revision.to_string());
        if normalized.is_empty() {
            let items: Vec<SpokenItem> = projected
                .snapshot
                .items
                .into_iter()
                .filter(|item| target.include_archived || !is_archived(item))
                .collect();
            let payload = Tts29InboxPayload {
                relay: target.relay.clone(),
                group_id: target.group_id.clone(),
                signed_in_pubkey: projected.signed_in_pubkey,
                blossom_urls: target.blossom_urls.clone(),
                items,
            };
            let bytes = serde_json::to_vec(&payload)
                .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
            return Ok(ArtifactPayload {
                resource_kind: RESOURCE_KIND_INBOX.into(),
                content_type: "application/json".into(),
                bytes,
                cursor,
                capabilities: NodeCapabilities {
                    readable: true,
                    streamable: true,
                    writable: false,
                },
            });
        }

        let item_id = parse_item_id(&normalized).ok_or_else(|| {
            PluginError::NotFound(format!("unknown TTS29 virtual path `{normalized}`"))
        })?;
        let item = find_item_recursive(&projected.snapshot.items, item_id)
            .cloned()
            .ok_or_else(|| PluginError::NotFound(format!("TTS29 item `{item_id}` not found")))?;
        let payload = Tts29ItemPayload {
            relay: target.relay.clone(),
            group_id: target.group_id.clone(),
            signed_in_pubkey: projected.signed_in_pubkey,
            blossom_urls: target.blossom_urls.clone(),
            item,
        };
        let bytes = serde_json::to_vec(&payload)
            .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        Ok(ArtifactPayload {
            resource_kind: RESOURCE_KIND_ITEM.into(),
            content_type: "application/json".into(),
            bytes,
            cursor,
            capabilities: NodeCapabilities {
                readable: true,
                streamable: true,
                writable: true,
            },
        })
    }
}

impl PathProvider for Tts29PathProvider {
    fn provider_id(&self) -> &'static str {
        "tts29"
    }

    fn list_children(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
        cursor: Option<&str>,
        limit: usize,
    ) -> Result<VirtualPage, PluginError> {
        let target = self.resolve_target(ctx)?;
        let projected = self.client.project_group(&target)?;
        let normalized = normalize_rel_path(rel_path);

        let items: Vec<&SpokenItem> = if normalized.is_empty() {
            projected
                .snapshot
                .items
                .iter()
                .filter(|item| target.include_archived || !is_archived(item))
                .collect()
        } else if let Some(item_id) = parse_item_id(&normalized) {
            let item =
                find_item_recursive(&projected.snapshot.items, item_id).ok_or_else(|| {
                    PluginError::NotFound(format!("TTS29 item `{item_id}` not found"))
                })?;
            item.children.iter().collect()
        } else {
            return Err(PluginError::NotFound(format!(
                "unknown TTS29 virtual path `{normalized}`"
            )));
        };

        let offset: usize = cursor.and_then(|c| c.parse().ok()).unwrap_or(0);
        let page_limit = limit.clamp(1, 200);
        let total = items.len();
        let slice = items.into_iter().skip(offset).take(page_limit);
        let nodes: Vec<VirtualNode> = slice.map(item_to_virtual_node).collect();
        let next_cursor = if offset + nodes.len() < total {
            Some((offset + nodes.len()).to_string())
        } else {
            None
        };
        Ok(VirtualPage { nodes, next_cursor })
    }

    fn stat(&self, ctx: &ProviderContext, rel_path: &str) -> Result<VirtualNode, PluginError> {
        let target = self.resolve_target(ctx)?;
        let projected = self.client.project_group(&target)?;
        let normalized = normalize_rel_path(rel_path);

        if normalized.is_empty() {
            let unheard = projected
                .snapshot
                .items
                .iter()
                .filter(|i| !is_archived(i) && !is_heard(i))
                .count();
            return Ok(VirtualNode {
                rel_path: String::new(),
                title: "TTS29".into(),
                resource_kind: RESOURCE_KIND_INBOX.into(),
                is_container: true,
                icon: Some("waveform".into()),
                badge_text: (unheard > 0).then(|| unheard.to_string()),
                status_tone: Some(if unheard > 0 {
                    StatusTone::Active
                } else {
                    StatusTone::Neutral
                }),
            });
        }

        let item_id = parse_item_id(&normalized).ok_or_else(|| {
            PluginError::NotFound(format!("unknown TTS29 virtual path `{normalized}`"))
        })?;
        let item = find_item_recursive(&projected.snapshot.items, item_id)
            .ok_or_else(|| PluginError::NotFound(format!("TTS29 item `{item_id}` not found")))?;
        Ok(item_to_virtual_node(item))
    }

    fn read(&self, ctx: &ProviderContext, rel_path: &str) -> Result<ArtifactPayload, PluginError> {
        let target = self.resolve_target(ctx)?;
        let projected = self.client.project_group(&target)?;
        self.build_payload(&target, rel_path, projected)
    }

    fn poll_delta(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
        since_cursor: Option<&str>,
        timeout: Duration,
    ) -> Result<Option<ProviderDelta>, PluginError> {
        let target = self.resolve_target(ctx)?;
        let since_rev = since_cursor
            .and_then(|c| c.parse::<u64>().ok())
            .unwrap_or(0);
        let Some(projected) = self.client.wait_for_change(&target, since_rev, timeout)? else {
            return Ok(None);
        };
        let cursor = projected.revision.to_string();
        match self.build_payload(&target, rel_path, projected) {
            Ok(payload) => Ok(Some(ProviderDelta {
                cursor,
                kind: DeltaKind::Upsert,
                payload: Some(payload),
            })),
            Err(PluginError::NotFound(_)) => Ok(Some(ProviderDelta {
                cursor,
                kind: DeltaKind::Remove,
                payload: None,
            })),
            Err(err) => Err(err),
        }
    }

    fn invoke(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
        action: ProviderAction,
    ) -> Result<ProviderActionResult, PluginError> {
        let target = self.resolve_target(ctx)?;
        let normalized = normalize_rel_path(rel_path);
        let item_id = parse_item_id(&normalized).ok_or_else(|| {
            PluginError::InvalidAction(format!(
                "action `{}` requires an item path `items/<id>`",
                action.action_id
            ))
        })?;

        let projected = match action.action_id.as_str() {
            "mark_heard" => self.client.publish_heard(&target, item_id)?,
            "set_archived" => {
                #[derive(Deserialize)]
                struct ArchivePayload {
                    archived: bool,
                }
                let parsed: ArchivePayload =
                    serde_json::from_str(&action.payload_json).map_err(|e| {
                        PluginError::InvalidAction(format!("invalid archive payload: {e}"))
                    })?;
                self.client
                    .publish_archive(&target, item_id, parsed.archived)?
            }
            "regenerate_audio" => {
                #[derive(Deserialize, Default)]
                struct RegenPayload {
                    #[serde(default)]
                    voice: Option<String>,
                }
                let parsed: RegenPayload = if action.payload_json.trim().is_empty() {
                    RegenPayload::default()
                } else {
                    serde_json::from_str(&action.payload_json).map_err(|e| {
                        PluginError::InvalidAction(format!("invalid regenerate payload: {e}"))
                    })?
                };
                self.client
                    .publish_regenerate(&target, item_id, parsed.voice)?
            }
            "submit_answer" => {
                #[derive(Deserialize)]
                struct AnswerPayload {
                    #[serde(default)]
                    content: String,
                    answers: Vec<QuestionAnswer>,
                }
                let parsed: AnswerPayload =
                    serde_json::from_str(&action.payload_json).map_err(|e| {
                        PluginError::InvalidAction(format!("invalid answer payload: {e}"))
                    })?;
                let content = if parsed.content.trim().is_empty() {
                    parsed
                        .answers
                        .iter()
                        .map(|a| format!("{}: {}", a.question_id, a.values.join(", ")))
                        .collect::<Vec<_>>()
                        .join(" · ")
                } else {
                    parsed.content
                };
                self.client
                    .publish_answer(&target, item_id, content, parsed.answers)?
            }
            other => {
                return Err(PluginError::InvalidAction(format!(
                    "unsupported TTS29 action `{other}`"
                )));
            }
        };

        let updated_payload = self.build_payload(&target, rel_path, projected).ok();
        Ok(ProviderActionResult {
            ok: true,
            message: None,
            updated_payload,
        })
    }
}

fn normalize_rel_path(rel_path: &str) -> String {
    rel_path.trim().trim_matches('/').to_string()
}

fn parse_item_id(normalized: &str) -> Option<&str> {
    let id = normalized.strip_prefix("items/")?;
    if id.is_empty() || id.contains('/') {
        return None;
    }
    Some(id)
}

fn is_heard(item: &SpokenItem) -> bool {
    item.locally_heard
        || item
            .acknowledgement
            .as_ref()
            .is_some_and(|a| a.state == AcknowledgementState::Heard)
}

fn is_archived(item: &SpokenItem) -> bool {
    item.locally_archived
        || item.locally_auto_archived
        || item.acknowledgement.as_ref().is_some_and(|a| {
            a.state == AcknowledgementState::Archived || a.state == AcknowledgementState::Dismissed
        })
}

fn has_unanswered_questions(item: &SpokenItem) -> bool {
    !item.questions.is_empty() && item.answer.is_none()
}

fn item_display_title(item: &SpokenItem) -> String {
    let trimmed = item.subject.trim();
    if !trimmed.is_empty() {
        return trimmed.to_string();
    }
    item.body
        .lines()
        .map(str::trim)
        .find(|line| !line.is_empty())
        .map(|line| {
            line.trim_start_matches('#')
                .trim()
                .chars()
                .take(80)
                .collect()
        })
        .filter(|s: &String| !s.is_empty())
        .unwrap_or_else(|| format!("TTS29 {}", &item.id[..item.id.len().min(8)]))
}

fn item_to_virtual_node(item: &SpokenItem) -> VirtualNode {
    let unanswered = has_unanswered_questions(item);
    let heard = is_heard(item);
    let (icon, badge_text, status_tone) = match &item.audio_status {
        AudioStatus::Failed { .. } => (
            "exclamationmark.triangle",
            Some("Failed".to_string()),
            StatusTone::Error,
        ),
        AudioStatus::Pending | AudioStatus::Synthesizing => (
            "waveform.badge.magnifyingglass",
            Some("Generating".to_string()),
            StatusTone::Warning,
        ),
        AudioStatus::Ready | AudioStatus::Streaming => {
            if unanswered {
                (
                    "questionmark.bubble",
                    Some("Question".to_string()),
                    StatusTone::Warning,
                )
            } else if !heard {
                ("waveform", Some("Unheard".to_string()), StatusTone::Active)
            } else {
                ("checkmark.circle", None, StatusTone::Neutral)
            }
        }
    };

    VirtualNode {
        rel_path: format!("items/{}", item.id),
        title: item_display_title(item),
        resource_kind: RESOURCE_KIND_ITEM.into(),
        is_container: !item.children.is_empty(),
        icon: Some(icon.into()),
        badge_text,
        status_tone: Some(status_tone),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use fava_primitives::RelayUrl;
    use fava_signer::Signer;
    use fava_signer_local::LocalSigner;
    use fava_transport_mock::MockTransport;
    use tts29_protocol::{
        DurableArtifact, FrozenAudioChunk, FrozenSpokenItem, Question, QuestionKind,
        QuestionOption, SynthesisTiming, SynthesisWordTiming, compose_audio_chunk,
        compose_spoken_item,
    };

    fn test_signer(seed: u8) -> (LocalSigner, String) {
        let secret = [seed; 32];
        let hex_key: String = secret.iter().map(|b| format!("{b:02x}")).collect();
        let signer = LocalSigner::try_from(secret).expect("valid test signer");
        (signer, hex_key)
    }

    fn make_ctx(group: &str, mount: &str, relay: &str, nip29_group: &str) -> ProviderContext {
        ProviderContext {
            group_id: group.into(),
            mount_id: mount.into(),
            options_json: serde_json::json!({
                "relay": relay,
                "group_id": nip29_group,
                "blossom_urls": ["https://blossom.example.test"]
            })
            .to_string(),
        }
    }

    fn signed_spoken_item(
        signer: &LocalSigner,
        group_id: &str,
        subject: &str,
        body: &str,
        created_at: u64,
        with_question: bool,
    ) -> fava_primitives::Event {
        let questions = if with_question {
            vec![Question {
                id: "deploy".into(),
                kind: QuestionKind::SingleChoice,
                short_title: "Deploy".into(),
                title: "Ship this change?".into(),
                description: None,
                options: vec![
                    QuestionOption {
                        id: "ship".into(),
                        title: "Ship now".into(),
                        description: None,
                    },
                    QuestionOption {
                        id: "hold".into(),
                        title: "Hold".into(),
                        description: None,
                    },
                ],
            }]
        } else {
            Vec::new()
        };
        let draft = FrozenSpokenItem {
            author: signer.public_key().to_hex(),
            created_at,
            group_id: group_id.into(),
            agent_name: "clay-302-agy".into(),
            voice: None,
            project_name: Some("spiti".into()),
            thread: Some("spec-review".into()),
            originating_session: None,
            subject: subject.into(),
            summary: "Walkthrough summary".into(),
            body: body.into(),
            audio: None,
            timing: None,
            attachments: vec![DurableArtifact {
                url: "https://blossom.example.test/abcd".into(),
                sha256: "a".repeat(64),
                media_type: "image/png".into(),
                byte_count: 1024,
                label: Some("diagram.png".into()),
            }],
            questions,
            attach: None,
        };
        let builder = compose_spoken_item(&draft).expect("valid spoken item");
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        rt.block_on(async { signer.sign(builder).await.expect("sign item") })
    }

    #[test]
    fn mount_discovery_group_isolation_hydration_and_bidirectional_writeback() {
        let relay = "wss://relay.tts29.test";
        let relay_url = RelayUrl::parse(relay).unwrap();
        let transport = Arc::new(MockTransport::new());
        let (agent_signer, _) = test_signer(0x11);
        let (user_signer, user_hex) = test_signer(0x22);

        // Seed two isolated NIP-29 groups on the mock relay.
        let body_with_cue =
            r#"Look at the diagram. <!-- cue: show "diagram.png"; point 0.50,0.50 --> Great."#;
        let personal_item = signed_spoken_item(
            &agent_signer,
            "personal-tts",
            "Spiti Plugin Spec Walkthrough",
            body_with_cue,
            1_700_000_100,
            true,
        );
        let personal_item_id = personal_item.id.to_hex();
        let other_group_item = signed_spoken_item(
            &agent_signer,
            "work-tts",
            "Other Group Item",
            "Should stay isolated.",
            1_700_000_101,
            false,
        );
        let mock_relay = transport.relay(&relay_url);
        mock_relay.store([personal_item, other_group_item]);

        let client = Arc::new(Tts29Nip29Client::with_transport(
            Arc::clone(&transport) as Arc<dyn fava_relay::Transport>
        ));
        let provider = Tts29PathProvider::new(client);
        provider.update_local_config(Tts29LocalConfig {
            relay: Some(relay.into()),
            group_id: Some("personal-tts".into()),
            nsec: Some(user_hex),
            blossom_urls: vec!["https://blossom.example.test".into()],
        });

        let personal_ctx = make_ctx("spiti-personal", "m1", relay, "personal-tts");
        let work_ctx = make_ctx("spiti-work", "m2", relay, "work-tts");

        // 1. Group isolation & pending audio status before audio chunk arrives.
        let personal_page = provider.list_children(&personal_ctx, "", None, 50).unwrap();
        assert_eq!(personal_page.nodes.len(), 1);
        assert_eq!(
            personal_page.nodes[0].title,
            "Spiti Plugin Spec Walkthrough"
        );
        assert_eq!(
            personal_page.nodes[0].badge_text.as_deref(),
            Some("Generating")
        );
        assert_eq!(
            personal_page.nodes[0].status_tone,
            Some(StatusTone::Warning)
        );

        let work_page = provider.list_children(&work_ctx, "", None, 50).unwrap();
        assert_eq!(work_page.nodes.len(), 1);
        assert_eq!(work_page.nodes[0].title, "Other Group Item");

        // 2. Text-first read works while audio is still pending.
        let item_rel = format!("items/{personal_item_id}");
        let initial_read = provider.read(&personal_ctx, &item_rel).unwrap();
        let initial_payload: Tts29ItemPayload =
            serde_json::from_slice(&initial_read.bytes).unwrap();
        assert_eq!(initial_payload.item.audio_status, AudioStatus::Pending);
        assert_eq!(initial_payload.item.attachments.len(), 1);
        assert_eq!(
            initial_payload.signed_in_pubkey.as_deref(),
            Some(user_signer.public_key().to_hex().as_str())
        );

        // 3. Push audio chunk + word timing -> poll_delta hydrates to Ready with TranscriptTiming & StageTimeline.
        let chunk_draft = FrozenAudioChunk {
            author: agent_signer.public_key().to_hex(),
            created_at: 1_700_000_110,
            group_id: "personal-tts".into(),
            target_id: personal_item_id.clone(),
            seq: 0,
            total: Some(1),
            is_final: true,
            duration_ms: Some(1_200),
            artifact: DurableArtifact {
                url: "https://blossom.example.test/audio0.mp3".into(),
                sha256: "b".repeat(64),
                media_type: "audio/mpeg".into(),
                byte_count: 8192,
                label: None,
            },
            timing: Some(SynthesisTiming {
                duration_ms: 1_200,
                words: vec![
                    SynthesisWordTiming {
                        word: "Look".into(),
                        start_ms: 0,
                        end_ms: 200,
                    },
                    SynthesisWordTiming {
                        word: "at".into(),
                        start_ms: 200,
                        end_ms: 350,
                    },
                    SynthesisWordTiming {
                        word: "the".into(),
                        start_ms: 350,
                        end_ms: 500,
                    },
                    SynthesisWordTiming {
                        word: "diagram".into(),
                        start_ms: 500,
                        end_ms: 900,
                    },
                    SynthesisWordTiming {
                        word: "Great".into(),
                        start_ms: 900,
                        end_ms: 1_200,
                    },
                ],
            }),
        };
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let chunk_event = rt.block_on(async {
            agent_signer
                .sign(compose_audio_chunk(&chunk_draft).unwrap())
                .await
                .unwrap()
        });
        rt.block_on(mock_relay.push(chunk_event));

        let delta = provider
            .poll_delta(
                &personal_ctx,
                &item_rel,
                initial_read.cursor.as_deref(),
                Duration::from_secs(2),
            )
            .unwrap()
            .expect("expected poll_delta hydration after audio chunk arrived");
        let hydrated: Tts29ItemPayload =
            serde_json::from_slice(&delta.payload.unwrap().bytes).unwrap();
        assert_eq!(hydrated.item.audio_status, AudioStatus::Ready);
        assert!(hydrated.item.transcript_timing.is_some());
        assert!(hydrated.item.stage_timeline.is_some());

        // 4. Write-back: submit_answer + retry idempotency.
        let events_before = transport.events().len();
        let ans_res = provider
            .invoke(
                &personal_ctx,
                &item_rel,
                ProviderAction {
                    action_id: "submit_answer".into(),
                    payload_json: serde_json::json!({
                        "answers": [{"question_id": "deploy", "values": ["ship"]}]
                    })
                    .to_string(),
                },
            )
            .unwrap();
        assert!(ans_res.ok);
        assert_eq!(transport.events().len(), events_before + 1);
        let after_ans: Tts29ItemPayload =
            serde_json::from_slice(&ans_res.updated_payload.unwrap().bytes).unwrap();
        assert!(after_ans.item.answer.is_some());

        // Retrying the exact same answer is idempotent (zero duplicate relay publish).
        let _ = provider
            .invoke(
                &personal_ctx,
                &item_rel,
                ProviderAction {
                    action_id: "submit_answer".into(),
                    payload_json: serde_json::json!({
                        "answers": [{"question_id": "deploy", "values": ["ship"]}]
                    })
                    .to_string(),
                },
            )
            .unwrap();
        assert_eq!(transport.events().len(), events_before + 1);

        // 5. Write-back: mark_heard + idempotency + regenerate_audio + archive/unarchive.
        let heard_res = provider
            .invoke(
                &personal_ctx,
                &item_rel,
                ProviderAction {
                    action_id: "mark_heard".into(),
                    payload_json: "{}".into(),
                },
            )
            .unwrap();
        assert!(heard_res.ok);
        let events_after_heard = transport.events().len();
        assert_eq!(events_after_heard, events_before + 2);
        // Retry mark_heard is idempotent.
        let _ = provider
            .invoke(
                &personal_ctx,
                &item_rel,
                ProviderAction {
                    action_id: "mark_heard".into(),
                    payload_json: "{}".into(),
                },
            )
            .unwrap();
        assert_eq!(transport.events().len(), events_after_heard);

        // Regenerate audio publishes kind:7 regenerate event.
        let regen_res = provider
            .invoke(
                &personal_ctx,
                &item_rel,
                ProviderAction {
                    action_id: "regenerate_audio".into(),
                    payload_json: r#"{"voice":"af_heart"}"#.into(),
                },
            )
            .unwrap();
        assert!(regen_res.ok);
        assert_eq!(transport.events().len(), events_after_heard + 1);

        // Archive hides item from default inbox listing; unarchive restores it.
        let arch_res = provider
            .invoke(
                &personal_ctx,
                &item_rel,
                ProviderAction {
                    action_id: "set_archived".into(),
                    payload_json: r#"{"archived":true}"#.into(),
                },
            )
            .unwrap();
        assert!(arch_res.ok);
        let after_arch = provider.list_children(&personal_ctx, "", None, 50).unwrap();
        assert!(after_arch.nodes.is_empty());

        let unarch_res = provider
            .invoke(
                &personal_ctx,
                &item_rel,
                ProviderAction {
                    action_id: "set_archived".into(),
                    payload_json: r#"{"archived":false}"#.into(),
                },
            )
            .unwrap();
        assert!(unarch_res.ok);
        let after_unarch = provider.list_children(&personal_ctx, "", None, 50).unwrap();
        assert_eq!(after_unarch.nodes.len(), 1);
    }
}
