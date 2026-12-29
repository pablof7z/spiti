//! Direct NIP-29 client powered by Fava2 (`fava` + `fava-simple-groups`).
//!
//! Connects directly to the configured Mosaico NIP-29 relay over WebSocket
//! (using Fava2's `WebSocketTransport`), keeps live in-memory subscriptions
//! for NIP-29 group metadata (`kind:39000`), profiles (`kind:0`), agent
//! statuses (`kind:30315`), and per-channel chat (`kind:9`), and publishes
//! signed `kind:9` replies and two-step `session.dispatch.v1` events via
//! `SimpleGroup`.

use std::collections::{HashMap, HashSet};
use std::future::Future;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock, RwLock};
use std::time::Duration;

use fava::{
    AuthenticationChallenge, AuthenticationDecision, AuthenticationDecisionFuture,
    AuthenticationPolicy, Fava, Filter, ObservationChange, PreparedAuthPolicy, Session,
    Subscription,
};
use fava_event_builder::EventBuilder;
use fava_event_store::EventStore;
use fava_event_store_memory::MemoryStoreBackend;
use fava_primitives::{Event, PublicKey, RelayUrl, SingleLetterTag, Tag};
use fava_publications::RelayAnswer;
use fava_publications_store_memory::MemoryPublicationStore;
use fava_relay::Transport;
use fava_relay_pools::FavaRelayPools;
use fava_signer::Signer;
use fava_signer_local::LocalSigner;
use fava_simple_groups::{
    KIND_SIMPLE_GROUP_METADATA, SimpleGroup, SimpleGroupMetadata, SimpleGroupPublish,
};
use fava_transport_websocket::WebSocketTransport;
use spiti_plugin_api::PluginError;
use tokio::runtime::Runtime;
use tokio::sync::Notify;

use crate::provider::normalize_session_handles;
use crate::roster::{MosaicoSessionPropertiesDeltaDto, RosterRevisionClock, SessionRoster};
use crate::signer::{
    MosaicoLocalConfig, parse_local_signer, resolve_operator_nsec, resolve_relay_url,
};

pub const KIND_PROFILE: u16 = 0;
pub const KIND_CHAT: u16 = 9;
pub const KIND_STATUS: u16 = 30315;
pub const MOSAICO_OP_SESSION_DISPATCH: &str = "session.dispatch.v1";
pub const CHAT_BACKFILL_LIMIT: usize = 200;

const CACHE_QUERY_LIMIT: usize = 10_000;
const INITIAL_SYNC_TIMEOUT: Duration = Duration::from_secs(4);
const PUBLISH_TIMEOUT: Duration = Duration::from_secs(8);
const DISPATCH_ACK_TIMEOUT: Duration = Duration::from_secs(15);

/// NIP-42 authentication policy that authenticates to the configured Mosaico
/// relay whenever a signing session is logged in.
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

struct SyncedSubscription {
    _sub: Subscription,
    eose: Arc<AtomicBool>,
    eose_notify: Arc<Notify>,
    change_notify: Arc<Notify>,
    closed_reason: Arc<Mutex<Option<String>>>,
}

impl SyncedSubscription {
    async fn wait_initial_sync(&self, timeout: Duration) -> Result<(), PluginError> {
        self.check_closed()?;
        if self.eose.load(Ordering::Acquire) {
            return Ok(());
        }
        let notified = self.eose_notify.notified();
        self.check_closed()?;
        if self.eose.load(Ordering::Acquire) {
            return Ok(());
        }
        let _ = tokio::time::timeout(timeout, notified).await;
        self.check_closed()?;
        if !self.eose.load(Ordering::Acquire) {
            return Err(PluginError::ProviderFailure(
                "Mosaico relay timed out waiting for EOSE".to_string(),
            ));
        }
        Ok(())
    }

    fn closed_reason(&self) -> Option<String> {
        self.closed_reason.lock().ok().and_then(|g| g.clone())
    }

    fn check_closed(&self) -> Result<(), PluginError> {
        if let Some(reason) = self.closed_reason() {
            return Err(PluginError::ProviderFailure(format!(
                "Mosaico relay closed subscription: {reason}"
            )));
        }
        Ok(())
    }
}

struct RelaySession {
    relay: RelayUrl,
    operator_pubkey: Option<PublicKey>,
    fava: Fava,
    groups: Arc<SyncedSubscription>,
    profiles: Arc<SyncedSubscription>,
    statuses: Arc<SyncedSubscription>,
    roster: Arc<SessionRoster>,
    channels: Arc<Mutex<HashMap<String, Arc<SyncedSubscription>>>>,
    fetched_profile_authors: Mutex<HashSet<PublicKey>>,
}

#[derive(Clone)]
struct ResolvedDefaultConfig {
    default_relay_url: Result<String, PluginError>,
    signer: Option<Arc<LocalSigner>>,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
struct DefaultsCacheKey {
    generation: u64,
    env_relay: Option<String>,
    env_nsec: Option<String>,
    env_config: Option<String>,
    env_home: Option<String>,
    env_mosaico: Option<String>,
}

type DefaultsCacheSlot = Arc<OnceLock<Result<ResolvedDefaultConfig, PluginError>>>;

#[derive(Default)]
struct DefaultsCacheState {
    generation: u64,
    slots: HashMap<DefaultsCacheKey, DefaultsCacheSlot>,
}

/// Fava2-backed NIP-29 client shared by `MosaicoPathProvider`.
pub struct MosaicoNip29Client {
    config: RwLock<MosaicoLocalConfig>,
    resolved_defaults: Mutex<DefaultsCacheState>,
    transport_override: Option<Arc<dyn Transport>>,
    initial_sync_timeout: Duration,
    runtime: Mutex<Option<Arc<Runtime>>>,
    sessions: Mutex<HashMap<(String, Option<PublicKey>), Arc<RelaySession>>>,
    roster_clock: Arc<RosterRevisionClock>,
    signer_resolution_count: AtomicU64,
}

impl Default for MosaicoNip29Client {
    fn default() -> Self {
        Self::new()
    }
}

impl MosaicoNip29Client {
    pub fn new() -> Self {
        Self {
            config: RwLock::new(MosaicoLocalConfig::default()),
            resolved_defaults: Mutex::new(DefaultsCacheState::default()),
            transport_override: None,
            initial_sync_timeout: INITIAL_SYNC_TIMEOUT,
            runtime: Mutex::new(None),
            sessions: Mutex::new(HashMap::new()),
            roster_clock: Arc::new(RosterRevisionClock::new()),
            signer_resolution_count: AtomicU64::new(0),
        }
    }

    /// Creates a client with explicit local config and an injected Fava2 transport
    /// (used by deterministic unit tests with `MockTransport`).
    pub fn with_transport(config: MosaicoLocalConfig, transport: Arc<dyn Transport>) -> Self {
        Self {
            config: RwLock::new(config.normalized()),
            resolved_defaults: Mutex::new(DefaultsCacheState::default()),
            transport_override: Some(transport),
            initial_sync_timeout: INITIAL_SYNC_TIMEOUT,
            runtime: Mutex::new(None),
            sessions: Mutex::new(HashMap::new()),
            roster_clock: Arc::new(RosterRevisionClock::new()),
            signer_resolution_count: AtomicU64::new(0),
        }
    }

    #[cfg(test)]
    pub fn with_initial_sync_timeout(mut self, timeout: Duration) -> Self {
        self.initial_sync_timeout = timeout;
        self
    }

    pub fn update_local_config(&self, config: MosaicoLocalConfig) {
        // Hold the defaults cache mutex while updating `config` and advancing `generation`
        // so a concurrent `resolve_defaults` reader can never insert a stale-generation slot.
        if let Ok(mut cache) = self.resolved_defaults.lock() {
            if let Ok(mut guard) = self.config.write() {
                *guard = config.normalized();
            }
            cache.generation = cache.generation.wrapping_add(1);
            cache.slots.clear();
        } else if let Ok(mut guard) = self.config.write() {
            *guard = config.normalized();
        }
        if let Ok(mut guard) = self.sessions.lock() {
            guard.clear();
        }
        // Bump client-owned roster revision so any active `wait_roster_change`
        // waiters wake immediately and re-hydrate with `full_snapshot: true`.
        self.roster_clock.bump();
    }

    /// Asynchronously waits for the incremental session roster (or a config reset)
    /// to advance past `after_rev`. Survives `update_local_config` resets without deadlock.
    pub async fn wait_roster_change(&self, after_rev: u64) -> u64 {
        self.roster_clock.wait_change(after_rev).await
    }

    /// Returns a full snapshot (when `since_revision == 0` or lagged behind a
    /// session reset) or an incremental delta of session properties strictly from
    /// the Fava2 `.on_change`-maintained `SessionRoster`.
    pub fn session_properties_delta(
        &self,
        handles: &[String],
        since_revision: u64,
        mount_relay: Option<&str>,
    ) -> MosaicoSessionPropertiesDeltaDto {
        let normalized_handles = normalize_session_handles(handles);
        if normalized_handles.is_empty() {
            return MosaicoSessionPropertiesDeltaDto {
                revision: self.roster_clock.current(),
                full_snapshot: since_revision == 0,
                changed: std::collections::BTreeMap::new(),
            };
        }

        let session = match self.ensure_session(mount_relay) {
            Ok(s) => s,
            Err(_) => {
                return MosaicoSessionPropertiesDeltaDto::incomplete(
                    self.roster_clock.current(),
                    &normalized_handles,
                );
            }
        };

        let groups = Arc::clone(&session.groups);
        let profiles = Arc::clone(&session.profiles);
        let statuses = Arc::clone(&session.statuses);
        let sync_timeout = self.initial_sync_timeout;
        let base_synced = self.run_async(async move {
            groups.wait_initial_sync(sync_timeout).await?;
            profiles.wait_initial_sync(sync_timeout).await?;
            statuses.wait_initial_sync(sync_timeout).await?;
            Ok::<(), PluginError>(())
        });
        if !matches!(base_synced, Ok(Ok(()))) {
            return MosaicoSessionPropertiesDeltaDto::incomplete(
                self.roster_clock.current(),
                &normalized_handles,
            );
        }

        let group_ids = session.roster.group_ids_for_handles(&normalized_handles);
        let mut channel_subs = Vec::with_capacity(group_ids.len());
        for gid in &group_ids {
            if let Ok(sub) = self.ensure_channel_sub(&session, gid) {
                channel_subs.push((gid.clone(), sub));
            }
        }
        if !channel_subs.is_empty() {
            let roster = Arc::clone(&session.roster);
            let channels = Arc::clone(&session.channels);
            let _ = self.run_async(async move {
                for (gid, sub) in channel_subs {
                    match sub.wait_initial_sync(sync_timeout).await {
                        Ok(()) => {
                            roster.mark_channel_synced(&gid);
                        }
                        Err(_) => {
                            if sub.closed_reason().is_some() {
                                roster.mark_channel_unsynced(&gid);
                                if let Ok(mut map) = channels.lock() {
                                    if map
                                        .get(&gid)
                                        .is_some_and(|existing| Arc::ptr_eq(existing, &sub))
                                    {
                                        map.remove(&gid);
                                    }
                                }
                            }
                        }
                    }
                }
            });
        }

        session.roster.delta(&normalized_handles, since_revision)
    }

    #[cfg(test)]
    pub fn signer_resolution_count(&self) -> u64 {
        self.signer_resolution_count.load(Ordering::Acquire)
    }

    #[cfg(test)]
    pub fn roster_event_count(&self, mount_relay: Option<&str>) -> u64 {
        self.ensure_session(mount_relay)
            .map(|s| s.roster.incremental_event_count())
            .unwrap_or(0)
    }

    fn local_config(&self) -> MosaicoLocalConfig {
        self.config.read().map(|g| g.clone()).unwrap_or_default()
    }

    fn resolve_defaults(&self) -> Result<ResolvedDefaultConfig, PluginError> {
        let (local_cfg, cache_key, slot) = {
            let mut cache = self.resolved_defaults.lock().map_err(|_| {
                PluginError::ProviderFailure("Mosaico defaults cache lock poisoned".to_string())
            })?;
            let local_cfg = self.local_config();
            let env_relay = if local_cfg.relay.is_none() {
                std::env::var("MOSAICO_RELAY").ok()
            } else {
                None
            };
            let env_nsec = if local_cfg.nsec.is_none() {
                std::env::var("MOSAICO_NSEC").ok()
            } else {
                None
            };
            let env_config = if local_cfg.relay.is_none() || local_cfg.nsec.is_none() {
                std::env::var("MOSAICO_CONFIG").ok()
            } else {
                None
            };
            let env_home = if local_cfg.relay.is_none() || local_cfg.nsec.is_none() {
                std::env::var("MOSAICO_HOME").ok()
            } else {
                None
            };
            let env_mosaico = if local_cfg.relay.is_none() || local_cfg.nsec.is_none() {
                std::env::var("MOSAICO").ok()
            } else {
                None
            };
            let cache_key = DefaultsCacheKey {
                generation: cache.generation,
                env_relay,
                env_nsec,
                env_config,
                env_home,
                env_mosaico,
            };
            let slot = Arc::clone(
                cache
                    .slots
                    .entry(cache_key.clone())
                    .or_insert_with(|| Arc::new(OnceLock::new())),
            );
            (local_cfg, cache_key, slot)
        };

        let result = slot
            .get_or_init(|| {
                let default_relay_url = resolve_relay_url(None, &local_cfg);
                let signer = self.resolve_signer(&local_cfg)?.map(Arc::new);
                self.signer_resolution_count.fetch_add(1, Ordering::AcqRel);
                Ok(ResolvedDefaultConfig {
                    default_relay_url,
                    signer,
                })
            })
            .clone();

        // Never permanently cache a missing/invalid relay or signer error; evict the failed
        // slot so creating or repairing `~/.mosaico/config.json` recovers on the next call.
        let should_evict = match &result {
            Err(_) => true,
            Ok(cfg) => cfg.default_relay_url.is_err(),
        };
        if should_evict {
            if let Ok(mut cache) = self.resolved_defaults.lock() {
                if cache
                    .slots
                    .get(&cache_key)
                    .is_some_and(|existing| Arc::ptr_eq(existing, &slot))
                {
                    cache.slots.remove(&cache_key);
                }
            }
        }
        result
    }

    fn runtime(&self) -> Result<Arc<Runtime>, PluginError> {
        let mut guard = self.runtime.lock().map_err(|_| {
            PluginError::ProviderFailure("Mosaico runtime lock poisoned".to_string())
        })?;
        if let Some(rt) = guard.as_ref() {
            return Ok(Arc::clone(rt));
        }
        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("spiti-mosaico-fava")
            .enable_all()
            .build()
            .map_err(|e| {
                PluginError::ProviderFailure(format!("Failed to start Mosaico runtime: {e}"))
            })?;
        let rt = Arc::new(rt);
        *guard = Some(Arc::clone(&rt));
        Ok(rt)
    }

    /// Executes an async future on the dedicated Mosaico Tokio runtime without
    /// calling `block_on` on the caller thread (safe even when called from an
    /// outer Tokio runtime).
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
            .map_err(|_| PluginError::ProviderFailure("Mosaico runtime task cancelled".to_string()))
    }

    fn resolve_signer(
        &self,
        local_cfg: &MosaicoLocalConfig,
    ) -> Result<Option<LocalSigner>, PluginError> {
        match resolve_operator_nsec(local_cfg) {
            Ok(raw) => Ok(Some(parse_local_signer(&raw)?)),
            Err(PluginError::CapabilityDenied(_)) => Ok(None),
            Err(other) => Err(other),
        }
    }

    fn ensure_session(&self, mount_relay: Option<&str>) -> Result<Arc<RelaySession>, PluginError> {
        let defaults = self.resolve_defaults()?;
        let relay_url_str = match mount_relay.map(str::trim).filter(|s| !s.is_empty()) {
            Some(override_relay) => override_relay.to_string(),
            None => defaults.default_relay_url?,
        };
        let relay = RelayUrl::parse(&relay_url_str).map_err(|e| {
            PluginError::InvalidConfig(format!("Invalid Mosaico relay URL `{relay_url_str}`: {e}"))
        })?;
        let signer = defaults.signer;
        let signer_pubkey = signer.as_ref().map(|s| s.public_key());
        let cache_key = (relay_url_str, signer_pubkey);

        let mut guard = self.sessions.lock().map_err(|_| {
            PluginError::ProviderFailure("Mosaico session lock poisoned".to_string())
        })?;
        if let Some(existing) = guard.get(&cache_key) {
            return Ok(Arc::clone(existing));
        }

        let transport_override = self.transport_override.clone();
        let roster = Arc::new(SessionRoster::new(Arc::clone(&self.roster_clock)));
        let new_session = self.run_async(async move {
            let store = MemoryPublicationStore::new();
            let cache = Arc::new(EventStore::new(MemoryStoreBackend::unbounded()));
            let pool = match transport_override {
                Some(t) => FavaRelayPools::builder(t),
                None => FavaRelayPools::builder(
                    Arc::new(WebSocketTransport::new()) as Arc<dyn Transport>
                ),
            };
            let auth_signer: Option<Arc<dyn Signer>> =
                signer.as_ref().map(|s| Arc::clone(s) as Arc<dyn Signer>);
            let auth_policy = RelayAuthPolicy {
                relay: relay.clone(),
                signer: auth_signer,
            };

            let fava = Fava::builder(store, cache, pool)
                .auth_policies([PreparedAuthPolicy::from(auth_policy)])
                .build()
                .map_err(|e| PluginError::ProviderFailure(format!("Fava2 init failed: {e}")))?;

            if let Some(local_signer) = signer {
                fava.log_in(Session::Signer(local_signer));
            }

            // Use `groupable(false)` so `kind:39000` rooms are never absorbed into
            // high-churn `kind:0` profile REQs on relays with per-REQ event caps.
            let roster_groups = Arc::clone(&roster);
            let groups = start_synced_sub(
                &fava,
                &relay,
                Filter::new().kinds(KIND_SIMPLE_GROUP_METADATA),
                Some(Arc::new(move |change| {
                    roster_groups.apply_groups_change(change);
                })),
            );
            let roster_profiles = Arc::clone(&roster);
            let profiles = start_synced_sub(
                &fava,
                &relay,
                Filter::new().kinds(KIND_PROFILE),
                Some(Arc::new(move |change| {
                    roster_profiles.apply_profiles_change(change);
                })),
            );
            let roster_statuses = Arc::clone(&roster);
            let statuses = start_synced_sub(
                &fava,
                &relay,
                Filter::new().kinds(KIND_STATUS).identifier("status"),
                Some(Arc::new(move |change| {
                    roster_statuses.apply_statuses_change(change);
                })),
            );

            Ok::<_, PluginError>(Arc::new(RelaySession {
                relay,
                operator_pubkey: signer_pubkey,
                fava,
                groups,
                profiles,
                statuses,
                roster,
                channels: Arc::new(Mutex::new(HashMap::new())),
                fetched_profile_authors: Mutex::new(HashSet::new()),
            }))
        })??;

        guard.insert(cache_key, Arc::clone(&new_session));
        Ok(new_session)
    }

    fn ensure_channel_sub(
        &self,
        session: &Arc<RelaySession>,
        group_id: &str,
    ) -> Result<Arc<SyncedSubscription>, PluginError> {
        let mut guard = session
            .channels
            .lock()
            .map_err(|_| PluginError::ProviderFailure("Channel map lock poisoned".to_string()))?;
        if let Some(sub) = guard.get(group_id) {
            if sub.closed_reason().is_none() {
                return Ok(Arc::clone(sub));
            }
            guard.remove(group_id);
        }

        let group = SimpleGroup::new(group_id, [session.relay.as_str()]).map_err(|e| {
            PluginError::InvalidAction(format!("Invalid NIP-29 group `{group_id}`: {e}"))
        })?;
        let eose = Arc::new(AtomicBool::new(false));
        let eose_notify = Arc::new(Notify::new());
        let change_notify = Arc::new(Notify::new());
        let closed_reason = Arc::new(Mutex::new(None));

        let eose_flag = Arc::clone(&eose);
        let eose_n = Arc::clone(&eose_notify);
        let change_n = Arc::clone(&change_notify);
        let closed_slot = Arc::clone(&closed_reason);
        let closed_slot_for_eose = Arc::clone(&closed_reason);
        let closed_n = Arc::clone(&eose_notify);
        let fava = session.fava.clone();
        let roster_for_eose = Arc::clone(&session.roster);
        let gid_for_eose = group_id.to_string();
        let roster_for_closed = Arc::clone(&session.roster);
        let gid_for_closed = group_id.to_string();
        let channels_for_closed = Arc::downgrade(&session.channels);
        let roster_for_change = Arc::clone(&session.roster);
        let gid_for_change = group_id.to_string();

        let sub = self.run_async(async move {
            group
                .content_subscribe(&fava, move |filter| {
                    filter.kinds(KIND_CHAT).limit(CHAT_BACKFILL_LIMIT)
                })
                .groupable(false)
                .on_eose(move |_, _| {
                    let is_closed = closed_slot_for_eose
                        .lock()
                        .ok()
                        .is_some_and(|slot| slot.is_some());
                    if !is_closed {
                        roster_for_eose.mark_channel_synced(&gid_for_eose);
                        eose_flag.store(true, Ordering::Release);
                    }
                    eose_n.notify_waiters();
                })
                .on_closed(move |_, _, reason| {
                    if let Ok(mut slot) = closed_slot.lock() {
                        *slot = Some(reason.to_string());
                    }
                    roster_for_closed.mark_channel_unsynced(&gid_for_closed);
                    if let Some(channels) = channels_for_closed.upgrade() {
                        if let Ok(mut map) = channels.lock() {
                            if map.get(&gid_for_closed).is_some_and(|existing| {
                                Arc::ptr_eq(&existing.closed_reason, &closed_slot)
                            }) {
                                map.remove(&gid_for_closed);
                            }
                        }
                    }
                    closed_n.notify_waiters();
                })
                .on_change(move |change| {
                    roster_for_change.apply_channel_change(&gid_for_change, change);
                    change_n.notify_waiters();
                })
                .start()
        })?;

        let synced = Arc::new(SyncedSubscription {
            _sub: sub,
            eose,
            eose_notify,
            change_notify,
            closed_reason,
        });
        guard.insert(group_id.to_string(), Arc::clone(&synced));
        Ok(synced)
    }

    /// Returns all NIP-29 group metadata events (`kind:39000`) on the relay.
    pub fn fetch_group_metadata(
        &self,
        mount_relay: Option<&str>,
    ) -> Result<Vec<SimpleGroupMetadata>, PluginError> {
        let session = self.ensure_session(mount_relay)?;
        let groups = Arc::clone(&session.groups);
        self.run_async(async move { groups.wait_initial_sync(INITIAL_SYNC_TIMEOUT).await })??;

        let events = session
            .fava
            .query(
                Filter::new()
                    .kinds(KIND_SIMPLE_GROUP_METADATA)
                    .limit(CACHE_QUERY_LIMIT),
            )
            .only_on_relays([session.relay.clone()])
            .get()
            .map_err(|e| PluginError::ProviderFailure(format!("Fava2 group query failed: {e}")))?;

        let mut latest_by_id: HashMap<String, (u64, SimpleGroupMetadata)> = HashMap::new();
        for ev in events {
            if let Some(meta) = SimpleGroupMetadata::from_event(&ev) {
                let ts = ev.created_at.as_secs();
                match latest_by_id.get(&meta.id) {
                    Some((prev_ts, _)) if *prev_ts > ts => {}
                    _ => {
                        latest_by_id.insert(meta.id.clone(), (ts, meta));
                    }
                }
            }
        }
        let mut out: Vec<SimpleGroupMetadata> =
            latest_by_id.into_values().map(|(_, m)| m).collect();
        out.sort_by(|a, b| a.id.cmp(&b.id));
        Ok(out)
    }

    /// Returns the configured operator's public key for the active relay session, if signed in.
    pub fn operator_pubkey(&self, mount_relay: Option<&str>) -> Option<PublicKey> {
        self.ensure_session(mount_relay)
            .ok()
            .and_then(|s| s.operator_pubkey)
    }

    /// Returns latest `kind:0` profile events on the relay.
    pub fn fetch_profiles(
        &self,
        mount_relay: Option<&str>,
    ) -> Result<Vec<Arc<Event>>, PluginError> {
        let session = self.ensure_session(mount_relay)?;
        let profiles = Arc::clone(&session.profiles);
        self.run_async(async move { profiles.wait_initial_sync(INITIAL_SYNC_TIMEOUT).await })??;

        session
            .fava
            .query(Filter::new().kinds(KIND_PROFILE).limit(CACHE_QUERY_LIMIT))
            .only_on_relays([session.relay.clone()])
            .get()
            .map_err(|e| PluginError::ProviderFailure(format!("Fava2 profile query failed: {e}")))
    }

    /// Fetches `kind:0` profile events for specific authors via targeted
    /// `authors`-filtered REQs so relays that cap unfiltered `kind:0` queries
    /// still resolve every chat sender and mentioned participant.
    pub fn fetch_profiles_for_authors(
        &self,
        mount_relay: Option<&str>,
        authors: &[PublicKey],
    ) -> Result<Vec<Arc<Event>>, PluginError> {
        if authors.is_empty() {
            return Ok(Vec::new());
        }
        let session = self.ensure_session(mount_relay)?;
        let missing: Vec<PublicKey> = {
            let fetched = session.fetched_profile_authors.lock().map_err(|_| {
                PluginError::ProviderFailure("Fetched profile authors lock poisoned".to_string())
            })?;
            let mut dedup = HashSet::new();
            authors
                .iter()
                .copied()
                .filter(|pk| !fetched.contains(pk) && dedup.insert(*pk))
                .collect()
        };

        if !missing.is_empty() {
            let fava = session.fava.clone();
            let relay = session.relay.clone();
            let missing_for_async = missing.clone();
            let completed = self.run_async(async move {
                let mut synced_pks = Vec::new();
                for chunk in missing_for_async.chunks(100) {
                    let sub = start_synced_sub(
                        &fava,
                        &relay,
                        Filter::new().kinds(KIND_PROFILE).authors(chunk.to_vec()),
                        None,
                    );
                    let _ = sub.wait_initial_sync(INITIAL_SYNC_TIMEOUT).await;
                    if sub.eose.load(Ordering::Acquire) && sub.closed_reason().is_none() {
                        synced_pks.extend_from_slice(chunk);
                    }
                    // `sub` drops here, closing the one-shot REQ while keeping received events in Fava2's cache.
                }
                synced_pks
            })?;
            if !completed.is_empty() {
                if let Ok(mut fetched) = session.fetched_profile_authors.lock() {
                    fetched.extend(completed);
                }
            }
        }

        session
            .fava
            .query(
                Filter::new()
                    .kinds(KIND_PROFILE)
                    .authors(authors.to_vec())
                    .limit(CACHE_QUERY_LIMIT),
            )
            .only_on_relays([session.relay.clone()])
            .get()
            .map_err(|e| {
                PluginError::ProviderFailure(format!("Fava2 author profile query failed: {e}"))
            })
    }

    /// Returns latest `kind:30315` (`d="status"`) events on the relay.
    pub fn fetch_statuses(
        &self,
        mount_relay: Option<&str>,
    ) -> Result<Vec<Arc<Event>>, PluginError> {
        let session = self.ensure_session(mount_relay)?;
        let statuses = Arc::clone(&session.statuses);
        self.run_async(async move { statuses.wait_initial_sync(INITIAL_SYNC_TIMEOUT).await })??;

        session
            .fava
            .query(
                Filter::new()
                    .kinds(KIND_STATUS)
                    .identifier("status")
                    .limit(CACHE_QUERY_LIMIT),
            )
            .only_on_relays([session.relay.clone()])
            .get()
            .map_err(|e| PluginError::ProviderFailure(format!("Fava2 status query failed: {e}")))
    }

    /// Returns `kind:9` chat events for a specific NIP-29 group id (`h` tag).
    pub fn fetch_channel_messages(
        &self,
        mount_relay: Option<&str>,
        group_id: &str,
        limit: usize,
    ) -> Result<Vec<Arc<Event>>, PluginError> {
        let session = self.ensure_session(mount_relay)?;
        let ch_sub = self.ensure_channel_sub(&session, group_id)?;
        let ch_sub_wait = Arc::clone(&ch_sub);
        self.run_async(async move { ch_sub_wait.wait_initial_sync(INITIAL_SYNC_TIMEOUT).await })??;

        let h_tag = SingleLetterTag::from_char('h')
            .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        let mut events = session
            .fava
            .query(
                Filter::new()
                    .kinds(KIND_CHAT)
                    .custom_tags(h_tag, [group_id.to_string()])
                    .limit(limit),
            )
            .only_on_relays([session.relay.clone()])
            .get()
            .map_err(|e| PluginError::ProviderFailure(format!("Fava2 chat query failed: {e}")))?;

        events.sort_by_key(|e| (e.created_at.as_secs(), e.id));
        Ok(events)
    }

    /// Waits up to `timeout` for any new `kind:9` event on any of `group_ids`,
    /// or (when `include_statuses` is true) any `kind:30315` status update.
    pub fn wait_any_change(
        &self,
        mount_relay: Option<&str>,
        group_ids: &[String],
        include_statuses: bool,
        timeout: Duration,
    ) -> Result<bool, PluginError> {
        let session = self.ensure_session(mount_relay)?;
        let mut subs: Vec<Arc<SyncedSubscription>> = Vec::new();
        for gid in group_ids {
            subs.push(self.ensure_channel_sub(&session, gid)?);
        }
        if include_statuses {
            subs.push(Arc::clone(&session.statuses));
        }
        if subs.is_empty() {
            return Ok(false);
        }
        let wait_timeout = timeout.max(Duration::from_millis(50));
        self.run_async(async move {
            for sub in &subs {
                sub.wait_initial_sync(INITIAL_SYNC_TIMEOUT).await?;
            }
            let merged = Arc::new(Notify::new());
            let mut tasks = Vec::with_capacity(subs.len());
            for sub in subs {
                let target = Arc::clone(&merged);
                tasks.push(tokio::spawn(async move {
                    sub.change_notify.notified().await;
                    target.notify_one();
                }));
            }
            let changed = tokio::time::timeout(wait_timeout, merged.notified())
                .await
                .is_ok();
            for handle in tasks {
                handle.abort();
            }
            Ok::<_, PluginError>(changed)
        })?
    }

    /// Waits up to `DISPATCH_ACK_TIMEOUT` for a spawned session's `kind:30315`
    /// ACK event carrying `["e", dispatch_event_id]`, returning the spawned
    /// session's `PublicKey`.
    pub fn wait_dispatch_ack(
        &self,
        mount_relay: Option<&str>,
        dispatch_event_id: &str,
    ) -> Result<PublicKey, PluginError> {
        let session = self.ensure_session(mount_relay)?;
        let target_id = dispatch_event_id.to_string();
        let statuses = Arc::clone(&session.statuses);
        let fava = session.fava.clone();
        let relay = session.relay.clone();

        self.run_async(async move {
            statuses.wait_initial_sync(INITIAL_SYNC_TIMEOUT).await?;
            let deadline = tokio::time::Instant::now() + DISPATCH_ACK_TIMEOUT;
            loop {
                let events = fava
                    .query(
                        Filter::new()
                            .kinds(KIND_STATUS)
                            .identifier("status")
                            .limit(CACHE_QUERY_LIMIT),
                    )
                    .only_on_relays([relay.clone()])
                    .get()
                    .map_err(|e| {
                        PluginError::ProviderFailure(format!("Fava2 status query failed: {e}"))
                    })?;

                for ev in events {
                    if first_tag_value(&ev, "e") == Some(target_id.as_str()) {
                        return Ok(ev.pubkey);
                    }
                }

                let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
                if remaining.is_zero() {
                    return Err(PluginError::ProviderFailure(format!(
                        "Timed out waiting for spawned session ACK for dispatch {target_id}"
                    )));
                }
                let _ = tokio::time::timeout(
                    remaining.min(Duration::from_millis(500)),
                    statuses.change_notify.notified(),
                )
                .await;
            }
        })?
    }

    /// Publishes a signed `kind:9` event into NIP-29 group `group_id` via Fava2 `SimpleGroup`.
    pub fn publish_group_event(
        &self,
        mount_relay: Option<&str>,
        group_id: &str,
        draft: EventBuilder,
    ) -> Result<String, PluginError> {
        let defaults = self.resolve_defaults()?;
        let signer = defaults.signer.ok_or_else(|| {
            PluginError::CapabilityDenied(
                "No Nostr signing key configured in Settings → Nostr".to_string(),
            )
        })?;
        let session = self.ensure_session(mount_relay)?;
        let group = SimpleGroup::new(group_id, [session.relay.as_str()]).map_err(|e| {
            PluginError::InvalidAction(format!("Invalid NIP-29 group `{group_id}`: {e}"))
        })?;
        let fava = session.fava.clone();
        let relay = session.relay.clone();

        self.run_async(async move {
            let pub_id = group
                .publish(&fava, draft)
                .with_session(Session::Signer(signer))
                .start()
                .map_err(|e| PluginError::ProviderFailure(format!("Fava2 publish failed: {e}")))?;

            let Some(mut state_live) = fava.publication(pub_id) else {
                return Ok(String::new());
            };

            let deadline = tokio::time::Instant::now() + PUBLISH_TIMEOUT;
            loop {
                let snap = state_live.snapshot();
                if let Some(err) = &snap.signing_error {
                    return Err(PluginError::ProviderFailure(format!(
                        "Mosaico signing failed: {err}"
                    )));
                }
                if let Some(answer) = snap.record.answers.get(&relay) {
                    return match answer {
                        RelayAnswer::Accepted { .. } => Ok(snap.record.event.id.to_hex()),
                        RelayAnswer::Refused { message } => Err(PluginError::ProviderFailure(
                            format!("Relay refused event: {message}"),
                        )),
                    };
                }
                if snap.record.gave_up.contains(&relay) {
                    return Err(PluginError::ProviderFailure(
                        "Relay did not accept event before giving up".to_string(),
                    ));
                }
                let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
                if remaining.is_zero() {
                    return Err(PluginError::ProviderFailure(
                        "Timed out waiting for relay OK".to_string(),
                    ));
                }
                if tokio::time::timeout(remaining, state_live.changed())
                    .await
                    .is_err()
                {
                    return Err(PluginError::ProviderFailure(
                        "Timed out waiting for relay OK".to_string(),
                    ));
                }
            }
        })?
    }
}

fn start_synced_sub(
    fava: &Fava,
    relay: &RelayUrl,
    filter: Filter,
    on_observation_change: Option<Arc<dyn Fn(ObservationChange) + Send + Sync>>,
) -> Arc<SyncedSubscription> {
    let eose = Arc::new(AtomicBool::new(false));
    let eose_notify = Arc::new(Notify::new());
    let change_notify = Arc::new(Notify::new());
    let closed_reason = Arc::new(Mutex::new(None));

    let eose_flag = Arc::clone(&eose);
    let eose_n = Arc::clone(&eose_notify);
    let change_n = Arc::clone(&change_notify);
    let closed_slot = Arc::clone(&closed_reason);
    let closed_n = Arc::clone(&eose_notify);

    let sub = fava
        .subscribe(filter)
        .only_on_relays([relay.clone()])
        .groupable(false)
        .on_eose(move |_, _| {
            eose_flag.store(true, Ordering::Release);
            eose_n.notify_waiters();
        })
        .on_closed(move |_, _, reason| {
            if let Ok(mut slot) = closed_slot.lock() {
                *slot = Some(reason.to_string());
            }
            closed_n.notify_waiters();
        })
        .on_change(move |change| {
            if let Some(cb) = &on_observation_change {
                cb(change);
            }
            change_n.notify_waiters();
        })
        .start();

    Arc::new(SyncedSubscription {
        _sub: sub,
        eose,
        eose_notify,
        change_notify,
        closed_reason,
    })
}

/// Ensures channel paths always carry Mosaico's required leading `#`.
pub fn ensure_hash_prefix(channel: &str) -> String {
    let trimmed = channel.trim().trim_start_matches('/');
    if trimmed.starts_with('#') {
        trimmed.to_string()
    } else {
        format!("#{trimmed}")
    }
}

/// Strips leading `#` for mount-relative path segments (`channels/household/android`).
pub fn strip_hash_prefix(channel: &str) -> &str {
    channel.trim().trim_start_matches('#')
}

/// Extracts the first value of a tag named `name` (`tag[1]`).
pub fn first_tag_value<'a>(event: &'a Event, name: &str) -> Option<&'a str> {
    event.tags.iter().find_map(|t| {
        let s = t.as_slice();
        if s.first().map(String::as_str) == Some(name) {
            s.get(1).map(String::as_str)
        } else {
            None
        }
    })
}

/// Returns true if any tag has `name` as its kind (`tag[0]`).
pub fn has_tag(event: &Event, name: &str) -> bool {
    event.tags.iter().any(|t| t.kind() == name)
}

/// Extracts all values (`tag[1]`) of tags named `name`.
pub fn all_tag_values(event: &Event, name: &str) -> Vec<String> {
    event
        .tags
        .iter()
        .filter_map(|t| {
            let s = t.as_slice();
            if s.first().map(String::as_str) == Some(name) {
                s.get(1).cloned()
            } else {
                None
            }
        })
        .collect()
}

/// Helper to build a custom tag from string slices.
pub fn custom_tag(name: &str, values: impl IntoIterator<Item = impl Into<String>>) -> Tag {
    Tag::custom(name, values)
}

#[cfg(test)]
pub(crate) static ENV_TEST_LOCK: Mutex<()> = Mutex::new(());

#[cfg(test)]
mod defaults_cache_tests {
    use super::*;
    use std::ffi::OsString;
    use std::sync::{Arc, Barrier};

    struct EnvGuard {
        _lock: std::sync::MutexGuard<'static, ()>,
        vars: Vec<(&'static str, Option<OsString>)>,
    }

    impl EnvGuard {
        fn set(pairs: &[(&'static str, Option<&str>)]) -> Self {
            let lock = ENV_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
            let mut vars = Vec::with_capacity(pairs.len());
            for &(k, v) in pairs {
                vars.push((k, std::env::var_os(k)));
                match v {
                    Some(val) => unsafe { std::env::set_var(k, val) },
                    None => unsafe { std::env::remove_var(k) },
                }
            }
            Self { _lock: lock, vars }
        }
    }

    impl Drop for EnvGuard {
        fn drop(&mut self) {
            for (k, prev) in &self.vars {
                match prev {
                    Some(val) => unsafe { std::env::set_var(k, val) },
                    None => unsafe { std::env::remove_var(k) },
                }
            }
        }
    }

    fn temp_config_path(name: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "spiti-defaults-cache-{}-{}",
            std::process::id(),
            name
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir.join("config.json")
    }

    #[test]
    fn default_relay_error_is_not_permanently_cached_after_config_created() {
        let cfg_path = temp_config_path("relay-err");
        let _env = EnvGuard::set(&[
            ("MOSAICO_RELAY", None),
            ("MOSAICO_NSEC", None),
            ("MOSAICO", None),
            ("MOSAICO_HOME", None),
            ("MOSAICO_CONFIG", Some(cfg_path.to_str().unwrap())),
        ]);
        let client = MosaicoNip29Client::new();
        let first = client.resolve_defaults().unwrap().default_relay_url;
        assert!(first.is_err(), "expected missing-config error initially");

        std::fs::write(&cfg_path, r#"{"relay":"wss://recovered.test.local"}"#).unwrap();
        let second = client.resolve_defaults().unwrap().default_relay_url;
        assert_eq!(second.as_deref(), Ok("wss://recovered.test.local"));
    }

    #[test]
    fn mosaico_config_env_change_invalidates_defaults_cache() {
        let cfg_a = temp_config_path("cfg-a");
        let cfg_b = temp_config_path("cfg-b");
        std::fs::write(&cfg_a, r#"{"relay":"wss://a.test.local"}"#).unwrap();
        std::fs::write(&cfg_b, r#"{"relay":"wss://b.test.local"}"#).unwrap();
        let _env = EnvGuard::set(&[
            ("MOSAICO_RELAY", None),
            ("MOSAICO_NSEC", None),
            ("MOSAICO", None),
            ("MOSAICO_HOME", None),
            ("MOSAICO_CONFIG", Some(cfg_a.to_str().unwrap())),
        ]);
        let client = MosaicoNip29Client::new();
        assert_eq!(
            client
                .resolve_defaults()
                .unwrap()
                .default_relay_url
                .as_deref(),
            Ok("wss://a.test.local")
        );
        unsafe { std::env::set_var("MOSAICO_CONFIG", &cfg_b) };
        assert_eq!(
            client
                .resolve_defaults()
                .unwrap()
                .default_relay_url
                .as_deref(),
            Ok("wss://b.test.local")
        );
    }

    #[test]
    fn concurrent_update_local_config_never_poisons_defaults_cache() {
        let _lock = ENV_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let cfg_1 = MosaicoLocalConfig {
            relay: Some("wss://old.test.local".to_string()),
            nsec: Some("11".repeat(32)),
        };
        let cfg_2 = MosaicoLocalConfig {
            relay: Some("wss://new.test.local".to_string()),
            nsec: Some("22".repeat(32)),
        };
        let signer_2 = parse_local_signer(cfg_2.nsec.as_deref().unwrap()).unwrap();
        for _ in 0..500 {
            let client = Arc::new(MosaicoNip29Client::new());
            client.update_local_config(cfg_1.clone());
            let barrier = Arc::new(Barrier::new(5));
            let mut readers = Vec::new();
            for _ in 0..4 {
                let c1 = Arc::clone(&client);
                let b1 = Arc::clone(&barrier);
                readers.push(std::thread::spawn(move || {
                    b1.wait();
                    let _ = c1.resolve_defaults();
                }));
            }
            let c2 = Arc::clone(&client);
            let b2 = Arc::clone(&barrier);
            let new_cfg = cfg_2.clone();
            let t2 = std::thread::spawn(move || {
                b2.wait();
                std::thread::yield_now();
                c2.update_local_config(new_cfg);
            });
            for t in readers {
                t.join().unwrap();
            }
            t2.join().unwrap();

            let resolved = client.resolve_defaults().unwrap();
            assert_eq!(
                resolved.default_relay_url.as_deref(),
                Ok("wss://new.test.local")
            );
            assert_eq!(
                resolved.signer.map(|s| s.public_key()),
                Some(signer_2.public_key())
            );
        }
    }
}
