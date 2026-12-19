//! Direct NIP-29 client for TTS29 powered by Fava2 + `tts29-core` + `tts29-protocol`.
//!
//! Sessions are keyed by `(relay, group_id, signer_pubkey)` so multiple Spiti+
//! groups or mounts stay strictly isolated.

use std::collections::HashMap;
use std::future::Future;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use fava::{
    AuthenticationChallenge, AuthenticationDecision, AuthenticationDecisionFuture,
    AuthenticationPolicy, Fava, Filter, PreparedAuthPolicy, Session, Subscription,
};
use fava_event_builder::EventBuilder;
use fava_event_store::EventStore;
use fava_event_store_memory::MemoryStoreBackend;
use fava_primitives::{PublicKey, RelayUrl, SingleLetterTag, Tag, Timestamp};
use fava_publications::RelayAnswer;
use fava_publications_store_memory::MemoryPublicationStore;
use fava_relay::Transport;
use fava_relay_pools::FavaRelayPools;
use fava_signer::Signer;
use fava_signer_local::LocalSigner;
use fava_simple_groups::{SimpleGroup, SimpleGroupPublish};
use fava_transport_websocket::WebSocketTransport;
use spiti_plugin_api::PluginError;
use tokio::runtime::Runtime;
use tokio::sync::Notify;
use tts29_core::{KernelConfiguration, ObservationEvidence, QueueSnapshot};
use tts29_protocol::{
    ATTACHMENT_ITEM_KIND, AUDIO_CHUNK_KIND, FrozenAnswer, FrozenArchiveStatus,
    FrozenRegenerateAudio, QuestionAnswer, RELATED_EVENT_KIND, ROOT_ITEM_KIND,
    SYNTHESIS_STATUS_KIND, VERSION, compose_answer, compose_archive_status,
    compose_regenerate_audio,
};

use crate::config::{ResolvedTts29Target, Tts29LocalConfig, parse_local_signer};

const CACHE_QUERY_LIMIT: usize = 5_000;
const INITIAL_SYNC_TIMEOUT: Duration = Duration::from_secs(4);
const PUBLISH_TIMEOUT: Duration = Duration::from_secs(8);

struct RelayAuthPolicy {
    relay: RelayUrl,
    signer: Option<Arc<dyn Signer>>,
}

impl AuthenticationPolicy for RelayAuthPolicy {
    fn decide(&self, challenge: AuthenticationChallenge) -> AuthenticationDecisionFuture {
        let decision = if challenge.relay == self.relay {
            if let Some(signer) = &self.signer {
                AuthenticationDecision::Authenticate {
                    signer: Arc::clone(signer),
                }
            } else {
                AuthenticationDecision::Decline
            }
        } else {
            AuthenticationDecision::Decline
        };
        Box::pin(async move { Some(decision) })
    }
}

struct GroupSession {
    relay: RelayUrl,
    group_id: String,
    signer: Option<LocalSigner>,
    signer_pubkey: Option<PublicKey>,
    fava: Fava,
    _sub: Subscription,
    eose: Arc<AtomicBool>,
    eose_notify: Arc<Notify>,
    change_notify: Arc<Notify>,
    revision: Arc<AtomicU64>,
    closed_reason: Arc<Mutex<Option<String>>>,
}

impl GroupSession {
    async fn wait_initial_sync(&self, timeout: Duration) -> Result<(), PluginError> {
        if let Some(reason) = self.closed_reason() {
            return Err(PluginError::ProviderFailure(format!(
                "TTS29 relay closed subscription: {reason}"
            )));
        }
        if self.eose.load(Ordering::Acquire) {
            return Ok(());
        }
        let notified = self.eose_notify.notified();
        if self.eose.load(Ordering::Acquire) {
            return self.check_closed();
        }
        let _ = tokio::time::timeout(timeout, notified).await;
        self.check_closed()
    }

    fn closed_reason(&self) -> Option<String> {
        self.closed_reason.lock().ok().and_then(|g| g.clone())
    }

    fn check_closed(&self) -> Result<(), PluginError> {
        if let Some(reason) = self.closed_reason() {
            return Err(PluginError::ProviderFailure(format!(
                "TTS29 relay closed subscription: {reason}"
            )));
        }
        Ok(())
    }

    fn current_revision(&self) -> u64 {
        self.revision.load(Ordering::Acquire)
    }

    fn bump_revision(&self) -> u64 {
        let next = self.revision.fetch_add(1, Ordering::AcqRel) + 1;
        self.change_notify.notify_waiters();
        next
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
struct SessionKey {
    relay: String,
    group_id: String,
    signer_pubkey: Option<String>,
}

/// Snapshot returned by `Tts29Nip29Client::project_group`.
#[derive(Debug, Clone)]
pub struct ProjectedTts29Group {
    pub snapshot: QueueSnapshot,
    pub revision: u64,
    pub signed_in_pubkey: Option<String>,
}

pub struct Tts29Nip29Client {
    runtime: Mutex<Option<Arc<Runtime>>>,
    local_config: RwLock<Tts29LocalConfig>,
    transport_override: Option<Arc<dyn Transport>>,
    sessions: Mutex<HashMap<SessionKey, Arc<GroupSession>>>,
}

impl Default for Tts29Nip29Client {
    fn default() -> Self {
        Self::new()
    }
}

impl Tts29Nip29Client {
    pub fn new() -> Self {
        Self::build(None)
    }

    pub fn with_transport(transport: Arc<dyn Transport>) -> Self {
        Self::build(Some(transport))
    }

    fn build(transport_override: Option<Arc<dyn Transport>>) -> Self {
        Self {
            runtime: Mutex::new(None),
            local_config: RwLock::new(Tts29LocalConfig::default()),
            transport_override,
            sessions: Mutex::new(HashMap::new()),
        }
    }

    fn runtime(&self) -> Result<Arc<Runtime>, PluginError> {
        let mut guard = self
            .runtime
            .lock()
            .map_err(|_| PluginError::ProviderFailure("TTS29 runtime lock poisoned".into()))?;
        if let Some(rt) = guard.as_ref() {
            return Ok(Arc::clone(rt));
        }
        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("spiti-tts29-fava")
            .enable_all()
            .build()
            .map_err(|e| PluginError::ProviderFailure(format!("TTS29 runtime init failed: {e}")))?;
        let rt = Arc::new(rt);
        *guard = Some(Arc::clone(&rt));
        Ok(rt)
    }

    fn run_async<F, T>(&self, fut: F) -> Result<T, PluginError>
    where
        F: Future<Output = T> + Send + 'static,
        T: Send + 'static,
    {
        let rt = self.runtime()?;
        let (tx, rx) = std::sync::mpsc::sync_channel(1);
        rt.spawn(async move {
            let result = fut.await;
            let _ = tx.send(result);
        });
        rx.recv()
            .map_err(|_| PluginError::ProviderFailure("TTS29 runtime task cancelled".into()))
    }

    pub fn local_config(&self) -> Tts29LocalConfig {
        self.local_config
            .read()
            .map(|g| g.clone())
            .unwrap_or_default()
    }

    pub fn update_local_config(&self, config: Tts29LocalConfig) {
        if let Ok(mut guard) = self.local_config.write() {
            *guard = config;
        }
        if let Ok(mut map) = self.sessions.lock() {
            map.clear();
        }
    }

    fn resolve_signer(&self) -> Result<Option<LocalSigner>, PluginError> {
        let cfg = self.local_config();
        match cfg.nsec.as_deref() {
            Some(raw) => Ok(Some(parse_local_signer(raw)?)),
            None => Ok(None),
        }
    }

    fn get_or_open_session(
        &self,
        target: &ResolvedTts29Target,
    ) -> Result<Arc<GroupSession>, PluginError> {
        let signer = self.resolve_signer()?;
        let signer_pubkey = signer.as_ref().map(|s| s.public_key());
        let key = SessionKey {
            relay: target.relay.clone(),
            group_id: target.group_id.clone(),
            signer_pubkey: signer_pubkey.map(|pk| pk.to_hex()),
        };

        if let Ok(map) = self.sessions.lock() {
            if let Some(existing) = map.get(&key) {
                if existing.closed_reason().is_none() {
                    return Ok(Arc::clone(existing));
                }
            }
        }

        let relay = RelayUrl::parse(&target.relay).map_err(|e| {
            PluginError::InvalidConfig(format!("invalid TTS29 relay URL `{}`: {e}", target.relay))
        })?;
        let group_id = target.group_id.clone();
        let transport_override = self.transport_override.clone();

        let session_arc = self.run_async(async move {
            let pub_store = MemoryPublicationStore::new();
            let cache = Arc::new(EventStore::new(MemoryStoreBackend::unbounded()));
            let pool = match transport_override {
                Some(t) => FavaRelayPools::builder(t),
                None => FavaRelayPools::builder(
                    Arc::new(WebSocketTransport::new()) as Arc<dyn Transport>
                ),
            };
            let auth_signer: Option<Arc<dyn Signer>> = signer
                .as_ref()
                .map(|s| Arc::new(s.clone()) as Arc<dyn Signer>);
            let auth_policy = RelayAuthPolicy {
                relay: relay.clone(),
                signer: auth_signer,
            };

            let fava = Fava::builder(pub_store, cache, pool)
                .auth_policies([PreparedAuthPolicy::from(auth_policy)])
                .build()
                .map_err(|e| PluginError::ProviderFailure(format!("Fava2 init failed: {e}")))?;

            if let Some(local_signer) = signer.as_ref() {
                fava.log_in(Session::Signer(Arc::new(local_signer.clone())));
            }

            let group = SimpleGroup::new(&group_id, [relay.as_str()]).map_err(|e| {
                PluginError::InvalidConfig(format!("invalid NIP-29 group `{group_id}`: {e}"))
            })?;

            let eose = Arc::new(AtomicBool::new(false));
            let eose_notify = Arc::new(Notify::new());
            let change_notify = Arc::new(Notify::new());
            let revision = Arc::new(AtomicU64::new(1));
            let closed_reason = Arc::new(Mutex::new(None));

            let eose_flag = Arc::clone(&eose);
            let eose_n = Arc::clone(&eose_notify);
            let change_n = Arc::clone(&change_notify);
            let rev_bg = Arc::clone(&revision);
            let closed_slot = Arc::clone(&closed_reason);
            let closed_flag = Arc::clone(&eose);
            let closed_n = Arc::clone(&eose_notify);

            let sub = group
                .content_subscribe(&fava, |filter| {
                    filter
                        .kinds([
                            ROOT_ITEM_KIND,
                            ATTACHMENT_ITEM_KIND,
                            AUDIO_CHUNK_KIND,
                            SYNTHESIS_STATUS_KIND,
                            RELATED_EVENT_KIND,
                        ])
                        .limit(CACHE_QUERY_LIMIT)
                })
                .groupable(false)
                .on_eose(move |_, _| {
                    eose_flag.store(true, Ordering::Release);
                    eose_n.notify_waiters();
                })
                .on_closed(move |_, _, reason| {
                    if let Ok(mut slot) = closed_slot.lock() {
                        *slot = Some(reason.to_string());
                    }
                    closed_flag.store(true, Ordering::Release);
                    closed_n.notify_waiters();
                })
                .on_change(move |_| {
                    rev_bg.fetch_add(1, Ordering::AcqRel);
                    change_n.notify_waiters();
                })
                .start();

            let group_session = Arc::new(GroupSession {
                relay,
                group_id,
                signer,
                signer_pubkey,
                fava,
                _sub: sub,
                eose,
                eose_notify,
                change_notify,
                revision,
                closed_reason,
            });
            group_session
                .wait_initial_sync(INITIAL_SYNC_TIMEOUT)
                .await?;
            Ok::<_, PluginError>(group_session)
        })??;

        if let Ok(mut map) = self.sessions.lock() {
            map.insert(key, Arc::clone(&session_arc));
        }
        Ok(session_arc)
    }

    pub fn project_group(
        &self,
        target: &ResolvedTts29Target,
    ) -> Result<ProjectedTts29Group, PluginError> {
        let session = self.get_or_open_session(target)?;
        let filter = Filter::new()
            .kinds([
                ROOT_ITEM_KIND,
                ATTACHMENT_ITEM_KIND,
                AUDIO_CHUNK_KIND,
                SYNTHESIS_STATUS_KIND,
                RELATED_EVENT_KIND,
            ])
            .custom_tags(
                SingleLetterTag::from_char('h').expect("valid tag"),
                [target.group_id.clone()],
            )
            .limit(CACHE_QUERY_LIMIT);

        let events = session
            .fava
            .query(filter)
            .only_on_relays([session.relay.clone()])
            .get()
            .map_err(|e| PluginError::ProviderFailure(format!("Fava2 TTS29 query failed: {e}")))?;

        let config = KernelConfiguration {
            relay: target.relay.clone(),
            group_id: target.group_id.clone(),
            store_path: None,
            viewer_pubkey: session.signer_pubkey.map(|pk| pk.to_hex()),
            presentation_state_path: None,
            preference_state_json: None,
            supported_session_resolvers: Vec::new(),
            local_iterm2_sessions_path: None,
        };
        let evidence = ObservationEvidence {
            source_count: events.len(),
            shortfall_count: 0,
            head_answered: false,
        };
        let snapshot = tts29_core::project(&config, &events, &evidence);
        Ok(ProjectedTts29Group {
            snapshot,
            revision: session.current_revision(),
            signed_in_pubkey: session.signer_pubkey.map(|pk| pk.to_hex()),
        })
    }

    pub fn wait_for_change(
        &self,
        target: &ResolvedTts29Target,
        since_revision: u64,
        timeout: Duration,
    ) -> Result<Option<ProjectedTts29Group>, PluginError> {
        let session = self.get_or_open_session(target)?;
        if session.current_revision() > since_revision {
            return self.project_group(target).map(Some);
        }
        let session_bg = Arc::clone(&session);
        let changed = self.run_async(async move {
            let notified = session_bg.change_notify.notified();
            if session_bg.current_revision() > since_revision {
                return true;
            }
            let _ = tokio::time::timeout(timeout, notified).await;
            session_bg.current_revision() > since_revision
        })?;
        if changed {
            self.project_group(target).map(Some)
        } else {
            Ok(None)
        }
    }

    pub fn publish_heard(
        &self,
        target: &ResolvedTts29Target,
        item_id: &str,
    ) -> Result<ProjectedTts29Group, PluginError> {
        let session = self.get_or_open_session(target)?;
        let pubkey = require_signer_pubkey(&session)?;
        let projected = self.project_group(target)?;
        if find_item_recursive(&projected.snapshot.items, item_id)
            .and_then(|item| item.acknowledgement.as_ref())
            .is_some_and(|ack| {
                ack.author == pubkey.to_hex()
                    && ack.state == tts29_protocol::AcknowledgementState::Heard
            })
        {
            return Ok(projected);
        }

        let builder = EventBuilder::new()
            .kind(RELATED_EVENT_KIND)
            .pubkey(pubkey)
            .created_at(Timestamp::from_secs(now_unix_secs()))
            .set_content(String::new())
            .add_tags([
                Tag::custom("h", [target.group_id.clone()]),
                Tag::custom(
                    "e",
                    [item_id.to_string(), String::new(), "root".to_string()],
                ),
                Tag::custom("tts29", ["ack".to_string(), VERSION.to_string()]),
                Tag::custom("state", ["heard".to_string()]),
            ]);
        self.publish_event(&session, builder)?;
        self.project_group(target)
    }

    pub fn publish_archive(
        &self,
        target: &ResolvedTts29Target,
        item_id: &str,
        archived: bool,
    ) -> Result<ProjectedTts29Group, PluginError> {
        let session = self.get_or_open_session(target)?;
        let pubkey = require_signer_pubkey(&session)?;
        let projected = self.project_group(target)?;
        if let Some(existing) = find_item_recursive(&projected.snapshot.items, item_id) {
            let currently_archived = existing.acknowledgement.as_ref().is_some_and(|ack| {
                ack.state == tts29_protocol::AcknowledgementState::Archived
                    || ack.state == tts29_protocol::AcknowledgementState::Dismissed
            });
            if currently_archived == archived {
                return Ok(projected);
            }
        }

        let draft = FrozenArchiveStatus {
            author: pubkey.to_hex(),
            created_at: now_unix_secs(),
            group_id: target.group_id.clone(),
            target_id: item_id.to_string(),
            archived,
        };
        let builder = compose_archive_status(&draft).map_err(|e| {
            PluginError::InvalidAction(format!("invalid archive action for `{item_id}`: {e}"))
        })?;
        self.publish_event(&session, builder)?;
        self.project_group(target)
    }

    pub fn publish_regenerate(
        &self,
        target: &ResolvedTts29Target,
        item_id: &str,
        voice: Option<String>,
    ) -> Result<ProjectedTts29Group, PluginError> {
        let session = self.get_or_open_session(target)?;
        let pubkey = require_signer_pubkey(&session)?;
        let draft = FrozenRegenerateAudio {
            author: pubkey.to_hex(),
            created_at: now_unix_secs(),
            group_id: target.group_id.clone(),
            target_id: item_id.to_string(),
            voice,
        };
        let builder = compose_regenerate_audio(&draft).map_err(|e| {
            PluginError::InvalidAction(format!("invalid regenerate action for `{item_id}`: {e}"))
        })?;
        self.publish_event(&session, builder)?;
        self.project_group(target)
    }

    pub fn publish_answer(
        &self,
        target: &ResolvedTts29Target,
        item_id: &str,
        content: String,
        answers: Vec<QuestionAnswer>,
    ) -> Result<ProjectedTts29Group, PluginError> {
        let session = self.get_or_open_session(target)?;
        let pubkey = require_signer_pubkey(&session)?;
        let projected = self.project_group(target)?;
        if let Some(existing) = find_item_recursive(&projected.snapshot.items, item_id) {
            if let Some(bundle) = &existing.answer {
                if bundle.answers == answers {
                    return Ok(projected);
                }
            }
        }

        let draft = FrozenAnswer {
            author: pubkey.to_hex(),
            created_at: now_unix_secs(),
            group_id: target.group_id.clone(),
            root_event_id: item_id.to_string(),
            content,
            answers,
        };
        let builder = compose_answer(&draft).map_err(|e| {
            PluginError::InvalidAction(format!("invalid answer action for `{item_id}`: {e}"))
        })?;
        self.publish_event(&session, builder)?;
        self.project_group(target)
    }

    fn publish_event(
        &self,
        session: &Arc<GroupSession>,
        draft: EventBuilder,
    ) -> Result<String, PluginError> {
        let signer = session.signer.clone().ok_or_else(|| {
            PluginError::CapabilityDenied(
                "TTS29 write-back requires a signing key (configure nsec in Settings > TTS29)"
                    .into(),
            )
        })?;
        let group = SimpleGroup::new(&session.group_id, [session.relay.as_str()]).map_err(|e| {
            PluginError::InvalidAction(format!("invalid NIP-29 group `{}`: {e}", session.group_id))
        })?;
        let fava = session.fava.clone();
        let relay = session.relay.clone();
        let session_bg = Arc::clone(session);

        self.run_async(async move {
            let pub_id = group
                .publish(&fava, draft)
                .with_session(Session::Signer(Arc::new(signer)))
                .start()
                .map_err(|e| PluginError::ProviderFailure(format!("Fava2 publish failed: {e}")))?;

            let Some(mut state_live) = fava.publication(pub_id) else {
                session_bg.bump_revision();
                return Ok(String::new());
            };

            let deadline = tokio::time::Instant::now() + PUBLISH_TIMEOUT;
            loop {
                let snap = state_live.snapshot();
                if let Some(err) = &snap.signing_error {
                    return Err(PluginError::ProviderFailure(format!(
                        "TTS29 signing failed: {err}"
                    )));
                }
                if let Some(answer) = snap.record.answers.get(&relay) {
                    return match answer {
                        RelayAnswer::Accepted { .. } => {
                            session_bg.bump_revision();
                            Ok(snap.record.event.id.to_hex())
                        }
                        RelayAnswer::Refused { message } => Err(PluginError::ProviderFailure(
                            format!("TTS29 relay refused event: {message}"),
                        )),
                    };
                }
                if snap.record.gave_up.contains(&relay) {
                    return Err(PluginError::ProviderFailure(
                        "TTS29 relay did not accept event before giving up".into(),
                    ));
                }
                let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
                if remaining.is_zero() {
                    return Err(PluginError::ProviderFailure(
                        "Timed out waiting for TTS29 relay OK".into(),
                    ));
                }
                if tokio::time::timeout(remaining, state_live.changed())
                    .await
                    .is_err()
                {
                    return Err(PluginError::ProviderFailure(
                        "Timed out waiting for TTS29 relay OK".into(),
                    ));
                }
            }
        })?
    }
}

pub fn find_item_recursive<'a>(
    items: &'a [tts29_protocol::SpokenItem],
    id: &str,
) -> Option<&'a tts29_protocol::SpokenItem> {
    for item in items {
        if item.id == id {
            return Some(item);
        }
        if let Some(found) = find_item_recursive(&item.children, id) {
            return Some(found);
        }
        if let Some(found) = find_item_recursive(&item.previous_versions, id) {
            return Some(found);
        }
    }
    None
}

fn require_signer_pubkey(session: &GroupSession) -> Result<PublicKey, PluginError> {
    session.signer_pubkey.ok_or_else(|| {
        PluginError::CapabilityDenied(
            "TTS29 write-back requires a signing key (configure nsec in Settings > TTS29)".into(),
        )
    })
}

fn now_unix_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}
