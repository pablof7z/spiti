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
use std::sync::{Arc, Mutex, OnceLock, RwLock, Weak};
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
use spiti_extension_core::ExtensionError;
use tokio::runtime::{Handle, Runtime};
use tokio::sync::{Notify, oneshot, watch};

use crate::provider::normalize_session_handles;
use crate::roster::{MosaicoSessionPropertiesDeltaDto, SessionRoster};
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
const INITIAL_RETRY_BACKOFF: Duration = Duration::from_secs(1);
const MAX_RETRY_BACKOFF: Duration = Duration::from_secs(30);
const MAX_SESSION_BUILD_ATTEMPTS: usize = 4;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub(crate) enum BaseSubKind {
    Groups,
    Profiles,
    Statuses,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub(crate) enum BackoffKey {
    Base(BaseSubKind),
    Channel(String),
}

struct BackoffState {
    failures: u32,
    next_retry_at: tokio::time::Instant,
}

fn backoff_delay(failures: u32) -> Duration {
    let shift = failures.saturating_sub(1).min(5);
    INITIAL_RETRY_BACKOFF
        .saturating_mul(1u32 << shift)
        .min(MAX_RETRY_BACKOFF)
}

fn bump_watch(tx: &watch::Sender<u64>) {
    tx.send_modify(|v| *v += 1);
}

#[derive(Default)]
struct RetryLifecycle {
    shutdown: bool,
    next_retry_token: u64,
    retry_handles: HashMap<BackoffKey, (u64, tokio::task::AbortHandle)>,
}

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

pub(crate) struct SyncedSubscription {
    _sub: Subscription,
    eose: Arc<AtomicBool>,
    eose_notify: Arc<Notify>,
    change_rev: watch::Sender<u64>,
    closed_reason: Arc<Mutex<Option<String>>>,
}

impl SyncedSubscription {
    pub(crate) async fn wait_initial_sync(&self, timeout: Duration) -> Result<(), ExtensionError> {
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
            return Err(ExtensionError::ProviderFailure(
                "Mosaico relay timed out waiting for EOSE".to_string(),
            ));
        }
        Ok(())
    }

    pub(crate) fn subscribe_change(&self) -> watch::Receiver<u64> {
        self.change_rev.subscribe()
    }

    pub(crate) fn closed_reason(&self) -> Option<String> {
        self.closed_reason.lock().ok().and_then(|g| g.clone())
    }

    pub(crate) fn check_closed(&self) -> Result<(), ExtensionError> {
        if let Some(reason) = self.closed_reason() {
            return Err(ExtensionError::ProviderFailure(format!(
                "Mosaico relay closed subscription: {reason}"
            )));
        }
        Ok(())
    }
}

pub(crate) struct ActiveChannelStreamGuard {
    session: Arc<RelaySession>,
    group_id: String,
}

impl Drop for ActiveChannelStreamGuard {
    fn drop(&mut self) {
        if let Ok(mut map) = self.session.active_channel_streams.lock() {
            if let Some(count) = map.get_mut(&self.group_id) {
                *count = count.saturating_sub(1);
                if *count == 0 {
                    map.remove(&self.group_id);
                }
            }
        }
    }
}

struct BaseSubSlots {
    groups: Mutex<Option<Arc<SyncedSubscription>>>,
    profiles: Mutex<Option<Arc<SyncedSubscription>>>,
    statuses: Mutex<Option<Arc<SyncedSubscription>>>,
}

impl Default for BaseSubSlots {
    fn default() -> Self {
        Self {
            groups: Mutex::new(None),
            profiles: Mutex::new(None),
            statuses: Mutex::new(None),
        }
    }
}

// Strict lock order: `lifecycle` -> base/channel slot -> `backoff` -> `roster.inner`.
// `closed_reason`, `active_channel_streams`, and `fetched_profile_authors` are leaf locks.
pub(crate) struct RelaySession {
    relay: RelayUrl,
    operator_pubkey: Option<PublicKey>,
    rt_handle: Handle,
    fava: Fava,
    base_subs: BaseSubSlots,
    roster: Arc<SessionRoster>,
    channels: Mutex<HashMap<String, Arc<SyncedSubscription>>>,
    active_channel_streams: Mutex<HashMap<String, usize>>,
    backoff: Mutex<HashMap<BackoffKey, BackoffState>>,
    lifecycle: Mutex<RetryLifecycle>,
    sub_change: watch::Sender<u64>,
    fetched_profile_authors: Mutex<HashSet<PublicKey>>,
}

impl RelaySession {
    fn base_slot(&self, kind: BaseSubKind) -> &Mutex<Option<Arc<SyncedSubscription>>> {
        match kind {
            BaseSubKind::Groups => &self.base_subs.groups,
            BaseSubKind::Profiles => &self.base_subs.profiles,
            BaseSubKind::Statuses => &self.base_subs.statuses,
        }
    }

    pub(crate) fn get_base_sub(&self, kind: BaseSubKind) -> Option<Arc<SyncedSubscription>> {
        self.base_slot(kind).lock().ok().and_then(|g| g.clone())
    }

    pub(crate) fn get_channel_sub(&self, group_id: &str) -> Option<Arc<SyncedSubscription>> {
        self.channels
            .lock()
            .ok()
            .and_then(|g| g.get(group_id).cloned())
    }

    pub(crate) fn subscribe_sub_change(&self) -> watch::Receiver<u64> {
        self.sub_change.subscribe()
    }

    pub(crate) fn clear_backoff(&self, key: &BackoffKey) {
        if let Ok(mut bo) = self.backoff.lock() {
            bo.remove(key);
        }
    }

    pub(crate) fn acquire_channel_stream(
        self: &Arc<Self>,
        group_id: &str,
    ) -> ActiveChannelStreamGuard {
        if let Ok(mut map) = self.active_channel_streams.lock() {
            *map.entry(group_id.to_string()).or_insert(0) += 1;
        }
        ActiveChannelStreamGuard {
            session: Arc::clone(self),
            group_id: group_id.to_string(),
        }
    }

    pub(crate) fn query_cached_groups(&self) -> Result<Vec<SimpleGroupMetadata>, ExtensionError> {
        let events = self
            .fava
            .query(
                Filter::new()
                    .kinds(KIND_SIMPLE_GROUP_METADATA)
                    .limit(CACHE_QUERY_LIMIT),
            )
            .only_on_relays([self.relay.clone()])
            .get()
            .map_err(|e| {
                ExtensionError::ProviderFailure(format!("Fava2 group query failed: {e}"))
            })?;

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

    pub(crate) fn query_cached_profiles(&self) -> Result<Vec<Arc<Event>>, ExtensionError> {
        self.fava
            .query(Filter::new().kinds(KIND_PROFILE).limit(CACHE_QUERY_LIMIT))
            .only_on_relays([self.relay.clone()])
            .get()
            .map_err(|e| {
                ExtensionError::ProviderFailure(format!("Fava2 profile query failed: {e}"))
            })
    }

    pub(crate) fn query_cached_statuses(&self) -> Result<Vec<Arc<Event>>, ExtensionError> {
        self.fava
            .query(
                Filter::new()
                    .kinds(KIND_STATUS)
                    .identifier("status")
                    .limit(CACHE_QUERY_LIMIT),
            )
            .only_on_relays([self.relay.clone()])
            .get()
            .map_err(|e| ExtensionError::ProviderFailure(format!("Fava2 status query failed: {e}")))
    }

    fn bump_sub_change(&self) {
        bump_watch(&self.sub_change);
    }

    pub(crate) fn is_shutdown(&self) -> bool {
        self.lifecycle.lock().map(|g| g.shutdown).unwrap_or(true)
    }

    fn is_backoff_active(&self, key: &BackoffKey) -> bool {
        let now = tokio::time::Instant::now();
        self.backoff
            .lock()
            .ok()
            .and_then(|g| g.get(key).map(|st| now < st.next_retry_at))
            .unwrap_or(false)
    }

    fn should_retry_key(&self, key: &BackoffKey) -> bool {
        match key {
            BackoffKey::Base(_) => true,
            BackoffKey::Channel(gid) => {
                let active_stream = self
                    .active_channel_streams
                    .lock()
                    .ok()
                    .and_then(|g| g.get(gid).copied())
                    .unwrap_or(0)
                    > 0;
                active_stream || self.roster.references_channel(gid)
            }
        }
    }

    fn slot_matches(&self, key: &BackoffKey, closed_slot: &Arc<Mutex<Option<String>>>) -> bool {
        match key {
            BackoffKey::Base(kind) => self.base_slot(*kind).lock().ok().is_some_and(|g| {
                g.as_ref()
                    .is_some_and(|cur| Arc::ptr_eq(&cur.closed_reason, closed_slot))
            }),
            BackoffKey::Channel(gid) => self.channels.lock().ok().is_some_and(|g| {
                g.get(gid)
                    .is_some_and(|cur| Arc::ptr_eq(&cur.closed_reason, closed_slot))
            }),
        }
    }

    fn evict_slot_if_matches(
        &self,
        key: &BackoffKey,
        closed_slot: &Arc<Mutex<Option<String>>>,
    ) -> bool {
        match key {
            BackoffKey::Base(kind) => {
                let Ok(mut g) = self.base_slot(*kind).lock() else {
                    return false;
                };
                if g.as_ref()
                    .is_some_and(|cur| Arc::ptr_eq(&cur.closed_reason, closed_slot))
                {
                    *g = None;
                    true
                } else {
                    false
                }
            }
            BackoffKey::Channel(gid) => {
                let Ok(mut g) = self.channels.lock() else {
                    return false;
                };
                if g.get(gid)
                    .is_some_and(|cur| Arc::ptr_eq(&cur.closed_reason, closed_slot))
                {
                    g.remove(gid);
                    true
                } else {
                    false
                }
            }
        }
    }

    fn ensure_sub_on_runtime(
        self: &Arc<Self>,
        key: &BackoffKey,
    ) -> Result<Option<Arc<SyncedSubscription>>, ExtensionError> {
        if self.is_shutdown() {
            return Ok(None);
        }
        let existing = match key {
            BackoffKey::Base(kind) => self.get_base_sub(*kind),
            BackoffKey::Channel(gid) => self.channels.lock().ok().and_then(|g| g.get(gid).cloned()),
        };
        if let Some(sub) = existing {
            if sub.closed_reason().is_none() {
                return Ok(Some(sub));
            }
        }
        if self.is_backoff_active(key) {
            return Ok(None);
        }

        let synced = start_managed_sub(self, key)?;

        enum InsertOutcome {
            Installed,
            UseExisting(Arc<SyncedSubscription>),
            Skip,
        }
        let outcome = {
            let Ok(lifecycle) = self.lifecycle.lock() else {
                return Err(ExtensionError::ProviderFailure(
                    "Retry lifecycle lock poisoned".to_string(),
                ));
            };
            if lifecycle.shutdown {
                InsertOutcome::Skip
            } else {
                match key {
                    BackoffKey::Base(kind) => {
                        let mut slot = self.base_slot(*kind).lock().map_err(|_| {
                            ExtensionError::ProviderFailure(
                                "Base sub slot lock poisoned".to_string(),
                            )
                        })?;
                        if let Some(existing) =
                            slot.as_ref().filter(|s| s.closed_reason().is_none())
                        {
                            InsertOutcome::UseExisting(Arc::clone(existing))
                        } else if self.is_backoff_active(key) {
                            InsertOutcome::Skip
                        } else {
                            *slot = Some(Arc::clone(&synced));
                            InsertOutcome::Installed
                        }
                    }
                    BackoffKey::Channel(gid) => {
                        let mut map = self.channels.lock().map_err(|_| {
                            ExtensionError::ProviderFailure("Channel map lock poisoned".to_string())
                        })?;
                        if let Some(existing) = map.get(gid).filter(|s| s.closed_reason().is_none())
                        {
                            InsertOutcome::UseExisting(Arc::clone(existing))
                        } else if self.is_backoff_active(key) {
                            InsertOutcome::Skip
                        } else {
                            map.insert(gid.clone(), Arc::clone(&synced));
                            InsertOutcome::Installed
                        }
                    }
                }
            }
        };

        match outcome {
            InsertOutcome::Skip => {
                synced.eose_notify.notify_waiters();
                bump_watch(&synced.change_rev);
                Ok(None)
            }
            InsertOutcome::UseExisting(existing) => Ok(Some(existing)),
            InsertOutcome::Installed => {
                if let Some(reason) = synced.closed_reason() {
                    handle_sub_closed(
                        self,
                        key,
                        &synced.closed_reason,
                        &synced.eose_notify,
                        &synced.change_rev,
                        &reason,
                    );
                    return Ok(None);
                }
                self.bump_sub_change();
                if synced.eose.load(Ordering::Acquire) {
                    handle_sub_eose(self, key, &synced.closed_reason, &synced.eose_notify);
                }
                Ok(Some(synced))
            }
        }
    }

    fn shutdown(&self) {
        let handles_to_abort = {
            let Ok(mut lc) = self.lifecycle.lock() else {
                return;
            };
            if lc.shutdown && lc.retry_handles.is_empty() {
                return;
            }
            lc.shutdown = true;
            lc.retry_handles
                .drain()
                .map(|(_, (_, handle))| handle)
                .collect::<Vec<_>>()
        };
        for handle in handles_to_abort {
            handle.abort();
        }

        let mut drained: Vec<Arc<SyncedSubscription>> = Vec::new();
        for kind in [
            BaseSubKind::Groups,
            BaseSubKind::Profiles,
            BaseSubKind::Statuses,
        ] {
            if let Ok(mut slot) = self.base_slot(kind).lock() {
                if let Some(sub) = slot.take() {
                    drained.push(sub);
                }
            }
        }
        if let Ok(mut ch) = self.channels.lock() {
            for (_, sub) in ch.drain() {
                drained.push(sub);
            }
        }

        for sub in drained {
            sub.eose_notify.notify_waiters();
            bump_watch(&sub.change_rev);
            drop(sub);
        }
        self.bump_sub_change();
    }
}

impl Drop for RelaySession {
    fn drop(&mut self) {
        self.shutdown();
    }
}

#[derive(Clone)]
struct ResolvedDefaultConfig {
    default_relay_url: Result<String, ExtensionError>,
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

type DefaultsCacheSlot = Arc<OnceLock<Result<ResolvedDefaultConfig, ExtensionError>>>;

#[derive(Default)]
struct DefaultsCacheState {
    generation: u64,
    slots: HashMap<DefaultsCacheKey, DefaultsCacheSlot>,
}

struct ClientInner {
    config: RwLock<MosaicoLocalConfig>,
    resolved_defaults: Mutex<DefaultsCacheState>,
    transport_override: Option<Arc<dyn Transport>>,
    initial_sync_timeout: Duration,
    runtime: Mutex<Option<Arc<Runtime>>>,
    sessions: Mutex<HashMap<(String, Option<PublicKey>), Arc<RelaySession>>>,
    roster_rev_tx: Arc<watch::Sender<u64>>,
    config_gen: watch::Sender<u64>,
    signer_resolution_count: AtomicU64,
}

impl ClientInner {
    fn new(config: MosaicoLocalConfig, transport_override: Option<Arc<dyn Transport>>) -> Self {
        let (config_gen, _rx) = watch::channel(1u64);
        let (roster_rev_tx, _roster_rx) = watch::channel(1u64);
        Self {
            config: RwLock::new(config),
            resolved_defaults: Mutex::new(DefaultsCacheState::default()),
            transport_override,
            initial_sync_timeout: INITIAL_SYNC_TIMEOUT,
            runtime: Mutex::new(None),
            sessions: Mutex::new(HashMap::new()),
            roster_rev_tx: Arc::new(roster_rev_tx),
            config_gen,
            signer_resolution_count: AtomicU64::new(0),
        }
    }

    fn local_config(&self) -> MosaicoLocalConfig {
        self.config.read().map(|g| g.clone()).unwrap_or_default()
    }

    fn prepare_defaults_slot(
        &self,
    ) -> Result<(MosaicoLocalConfig, DefaultsCacheKey, DefaultsCacheSlot), ExtensionError> {
        let mut cache = self.resolved_defaults.lock().map_err(|_| {
            ExtensionError::ProviderFailure("Mosaico defaults cache lock poisoned".to_string())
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
        Ok((local_cfg, cache_key, slot))
    }

    fn init_defaults_slot(
        &self,
        local_cfg: &MosaicoLocalConfig,
        slot: &DefaultsCacheSlot,
    ) -> Result<ResolvedDefaultConfig, ExtensionError> {
        slot.get_or_init(|| {
            let default_relay_url = resolve_relay_url(None, local_cfg);
            let signer = resolve_signer(local_cfg)?.map(Arc::new);
            self.signer_resolution_count.fetch_add(1, Ordering::AcqRel);
            Ok(ResolvedDefaultConfig {
                default_relay_url,
                signer,
            })
        })
        .clone()
    }

    fn evict_failed_defaults_slot(
        &self,
        cache_key: &DefaultsCacheKey,
        slot: &DefaultsCacheSlot,
        result: &Result<ResolvedDefaultConfig, ExtensionError>,
    ) {
        // Never permanently cache a missing/invalid relay or signer error; evict the failed
        // slot so creating or repairing `~/.mosaico/config.json` recovers on the next call.
        let should_evict = match result {
            Err(_) => true,
            Ok(cfg) => cfg.default_relay_url.is_err(),
        };
        if should_evict {
            if let Ok(mut cache) = self.resolved_defaults.lock() {
                if cache
                    .slots
                    .get(cache_key)
                    .is_some_and(|existing| Arc::ptr_eq(existing, slot))
                {
                    cache.slots.remove(cache_key);
                }
            }
        }
    }

    #[cfg(test)]
    fn resolve_defaults(&self) -> Result<ResolvedDefaultConfig, ExtensionError> {
        let (local_cfg, cache_key, slot) = self.prepare_defaults_slot()?;
        let result = self.init_defaults_slot(&local_cfg, &slot);
        self.evict_failed_defaults_slot(&cache_key, &slot, &result);
        result
    }

    async fn resolve_defaults_async(
        self: &Arc<Self>,
    ) -> Result<ResolvedDefaultConfig, ExtensionError> {
        let (local_cfg, cache_key, slot) = self.prepare_defaults_slot()?;
        let result = if let Some(cached) = slot.get() {
            cached.clone()
        } else {
            let this = Arc::clone(self);
            let slot_for_init = Arc::clone(&slot);
            tokio::task::spawn_blocking(move || this.init_defaults_slot(&local_cfg, &slot_for_init))
                .await
                .map_err(|_| {
                    ExtensionError::ProviderFailure("Mosaico defaults task failed".to_string())
                })?
        };
        self.evict_failed_defaults_slot(&cache_key, &slot, &result);
        result
    }

    fn runtime(&self) -> Result<Arc<Runtime>, ExtensionError> {
        let mut guard = self.runtime.lock().map_err(|_| {
            ExtensionError::ProviderFailure("Mosaico runtime lock poisoned".to_string())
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
                ExtensionError::ProviderFailure(format!("Failed to start Mosaico runtime: {e}"))
            })?;
        let rt = Arc::new(rt);
        *guard = Some(Arc::clone(&rt));
        Ok(rt)
    }

    async fn ensure_session_on_runtime(
        self: &Arc<Self>,
        rt_handle: Handle,
        mount_relay: Option<&str>,
    ) -> Result<Arc<RelaySession>, ExtensionError> {
        for _attempt in 0..MAX_SESSION_BUILD_ATTEMPTS {
            let gen_before = *self.config_gen.borrow();
            let defaults = self.resolve_defaults_async().await?;
            let relay_url_str = match mount_relay.map(str::trim).filter(|s| !s.is_empty()) {
                Some(override_relay) => override_relay.to_string(),
                None => defaults.default_relay_url?,
            };
            let relay = RelayUrl::parse(&relay_url_str).map_err(|e| {
                ExtensionError::InvalidConfig(format!(
                    "Invalid Mosaico relay URL `{relay_url_str}`: {e}"
                ))
            })?;
            let signer = defaults.signer;
            let signer_pubkey = signer.as_ref().map(|s| s.public_key());
            let cache_key = (relay_url_str, signer_pubkey);

            {
                let guard = self.sessions.lock().map_err(|_| {
                    ExtensionError::ProviderFailure("Mosaico session lock poisoned".to_string())
                })?;
                if *self.config_gen.borrow() != gen_before {
                    continue;
                }
                if let Some(existing) = guard.get(&cache_key) {
                    return Ok(Arc::clone(existing));
                }
            }

            let new_session = build_relay_session(
                relay,
                signer,
                signer_pubkey,
                self.transport_override.clone(),
                Arc::clone(&self.roster_rev_tx),
                rt_handle.clone(),
            )?;

            enum InstallOutcome {
                Installed(Arc<RelaySession>),
                UseExisting(Arc<RelaySession>),
                ConfigChanged,
            }
            let outcome = {
                let mut guard = self.sessions.lock().map_err(|_| {
                    ExtensionError::ProviderFailure("Mosaico session lock poisoned".to_string())
                })?;
                if *self.config_gen.borrow() != gen_before {
                    InstallOutcome::ConfigChanged
                } else if let Some(existing) = guard.get(&cache_key) {
                    InstallOutcome::UseExisting(Arc::clone(existing))
                } else {
                    guard.insert(cache_key, Arc::clone(&new_session));
                    InstallOutcome::Installed(new_session.clone())
                }
            };

            match outcome {
                InstallOutcome::Installed(session) => {
                    for kind in [
                        BaseSubKind::Groups,
                        BaseSubKind::Profiles,
                        BaseSubKind::Statuses,
                    ] {
                        let _ = session.ensure_sub_on_runtime(&BackoffKey::Base(kind));
                    }
                    return Ok(session);
                }
                InstallOutcome::UseExisting(existing) => {
                    new_session.shutdown();
                    return Ok(existing);
                }
                InstallOutcome::ConfigChanged => {
                    new_session.shutdown();
                }
            }
        }
        Err(ExtensionError::ProviderFailure(
            "Mosaico config changed repeatedly while connecting to relay".to_string(),
        ))
    }

    async fn fetch_profiles_for_authors_on_runtime(
        self: &Arc<Self>,
        rt_handle: Handle,
        mount_relay: Option<&str>,
        authors: Vec<PublicKey>,
    ) -> Result<Vec<Arc<Event>>, ExtensionError> {
        if authors.is_empty() {
            return Ok(Vec::new());
        }
        let session = self
            .ensure_session_on_runtime(rt_handle, mount_relay)
            .await?;
        let missing: Vec<PublicKey> = {
            let fetched = session.fetched_profile_authors.lock().map_err(|_| {
                ExtensionError::ProviderFailure("Fetched profile authors lock poisoned".to_string())
            })?;
            let mut dedup = HashSet::new();
            authors
                .iter()
                .copied()
                .filter(|pk| !fetched.contains(pk) && dedup.insert(*pk))
                .collect()
        };

        if !missing.is_empty() {
            let mut synced_pks = Vec::new();
            for chunk in missing.chunks(100) {
                if session.is_shutdown() {
                    return Err(ExtensionError::ProviderFailure(
                        "Mosaico relay session shut down while fetching author profiles"
                            .to_string(),
                    ));
                }
                let sub = start_oneshot_sub(
                    &session.fava,
                    &session.relay,
                    Filter::new().kinds(KIND_PROFILE).authors(chunk.to_vec()),
                );
                sub.wait_initial_sync(self.initial_sync_timeout).await?;
                if sub.eose.load(Ordering::Acquire) && sub.closed_reason().is_none() {
                    synced_pks.extend_from_slice(chunk);
                }
                // `sub` drops here, closing the one-shot REQ while keeping received events in Fava2's cache.
            }
            if !synced_pks.is_empty() {
                if let Ok(mut fetched) = session.fetched_profile_authors.lock() {
                    fetched.extend(synced_pks);
                }
            }
        }

        session
            .fava
            .query(
                Filter::new()
                    .kinds(KIND_PROFILE)
                    .authors(authors)
                    .limit(CACHE_QUERY_LIMIT),
            )
            .only_on_relays([session.relay.clone()])
            .get()
            .map_err(|e| {
                ExtensionError::ProviderFailure(format!("Fava2 author profile query failed: {e}"))
            })
    }
}

/// Fava2-backed NIP-29 client shared by `MosaicoPathProvider`.
pub struct MosaicoNip29Client {
    inner: Arc<ClientInner>,
}

impl Default for MosaicoNip29Client {
    fn default() -> Self {
        Self::new()
    }
}

impl MosaicoNip29Client {
    pub fn new() -> Self {
        Self {
            inner: Arc::new(ClientInner::new(MosaicoLocalConfig::default(), None)),
        }
    }

    /// Creates a client with explicit local config and an injected Fava2 transport
    /// (used by deterministic unit tests with `MockTransport`).
    pub fn with_transport(config: MosaicoLocalConfig, transport: Arc<dyn Transport>) -> Self {
        Self {
            inner: Arc::new(ClientInner::new(config.normalized(), Some(transport))),
        }
    }

    #[cfg(test)]
    pub fn with_initial_sync_timeout(mut self, timeout: Duration) -> Self {
        if let Some(inner) = Arc::get_mut(&mut self.inner) {
            inner.initial_sync_timeout = timeout;
        }
        self
    }

    pub fn config_gen_subscribe(&self) -> watch::Receiver<u64> {
        self.inner.config_gen.subscribe()
    }

    pub fn subscribe_roster(&self) -> watch::Receiver<u64> {
        self.ensure_roster_producer_started(None);
        self.inner.roster_rev_tx.subscribe()
    }

    /// Producer lifecycle entrypoint: ensures the default `RelaySession` and base
    /// subscriptions (`Groups`, `Profiles`, `Statuses`) are active on the Tokio runtime
    /// so steady-state delta reads do not bootstrap sessions on the read path.
    pub fn ensure_roster_producer_started(&self, mount_relay: Option<&str>) {
        let Ok(rt) = self.runtime() else {
            return;
        };
        let inner = Arc::clone(&self.inner);
        let rt_handle = rt.handle().clone();
        let mount_relay_owned = mount_relay.map(ToString::to_string);
        rt.spawn(async move {
            if let Ok(session) = inner
                .ensure_session_on_runtime(rt_handle, mount_relay_owned.as_deref())
                .await
            {
                for kind in [
                    BaseSubKind::Groups,
                    BaseSubKind::Profiles,
                    BaseSubKind::Statuses,
                ] {
                    let _ = session.ensure_sub_on_runtime(&BackoffKey::Base(kind));
                }
            }
        });
    }

    pub fn update_local_config(&self, config: MosaicoLocalConfig) {
        // Hold the defaults cache mutex while updating `config` and advancing `generation`
        // so a concurrent `resolve_defaults` reader can never insert a stale-generation slot.
        if let Ok(mut cache) = self.inner.resolved_defaults.lock() {
            if let Ok(mut guard) = self.inner.config.write() {
                *guard = config.normalized();
            }
            cache.generation = cache.generation.wrapping_add(1);
            cache.slots.clear();
        } else if let Ok(mut guard) = self.inner.config.write() {
            *guard = config.normalized();
        }

        // Hold `sessions` lock across draining, bumping `config_gen`, and bumping
        // `roster_rev_tx`, then shut down drained sessions off-lock.
        let drained = {
            if let Ok(mut guard) = self.inner.sessions.lock() {
                let drained: Vec<Arc<RelaySession>> = guard.drain().map(|(_, s)| s).collect();
                bump_watch(&self.inner.config_gen);
                bump_watch(&self.inner.roster_rev_tx);
                drained
            } else {
                bump_watch(&self.inner.config_gen);
                bump_watch(&self.inner.roster_rev_tx);
                Vec::new()
            }
        };
        for session in drained {
            session.shutdown();
        }
    }

    /// Returns a full snapshot (when `since_revision == 0` or lagged behind a
    /// session reset) or an incremental delta of session properties strictly from
    /// the Fava2 `.on_change`-maintained `SessionRoster`. Non-blocking: starts
    /// base and referenced channel subscriptions without waiting for EOSE.
    pub fn session_properties_delta(
        &self,
        handles: &[String],
        since_revision: u64,
        mount_relay: Option<&str>,
    ) -> MosaicoSessionPropertiesDeltaDto {
        let normalized_handles = normalize_session_handles(handles);
        if normalized_handles.is_empty() {
            return MosaicoSessionPropertiesDeltaDto {
                revision: *self.inner.roster_rev_tx.borrow(),
                full_snapshot: since_revision == 0,
                changed: std::collections::BTreeMap::new(),
            };
        }

        let inner = Arc::clone(&self.inner);
        let handles_owned = normalized_handles.clone();
        let mount_relay_owned = mount_relay.map(ToString::to_string);
        let rt_handle = match self.runtime() {
            Ok(rt) => rt.handle().clone(),
            Err(_) => {
                return MosaicoSessionPropertiesDeltaDto::incomplete(
                    *self.inner.roster_rev_tx.borrow(),
                    &normalized_handles,
                );
            }
        };

        let result = self.run_async(async move {
            let session = inner
                .ensure_session_on_runtime(rt_handle, mount_relay_owned.as_deref())
                .await?;
            for kind in [
                BaseSubKind::Groups,
                BaseSubKind::Profiles,
                BaseSubKind::Statuses,
            ] {
                let _ = session.ensure_sub_on_runtime(&BackoffKey::Base(kind));
            }
            let group_ids = session.roster.group_ids_for_handles(&handles_owned);
            for gid in &group_ids {
                let _ = session.ensure_sub_on_runtime(&BackoffKey::Channel(gid.clone()));
            }
            Ok::<_, ExtensionError>(session.roster.delta(&handles_owned, since_revision))
        });

        match result {
            Ok(Ok(delta)) => delta,
            _ => MosaicoSessionPropertiesDeltaDto::incomplete(
                *self.inner.roster_rev_tx.borrow(),
                &normalized_handles,
            ),
        }
    }

    #[cfg(test)]
    pub fn signer_resolution_count(&self) -> u64 {
        self.inner.signer_resolution_count.load(Ordering::Acquire)
    }

    #[cfg(test)]
    pub fn roster_event_count(&self, mount_relay: Option<&str>) -> u64 {
        self.ensure_session(mount_relay)
            .map(|s| s.roster.incremental_event_count())
            .unwrap_or(0)
    }

    #[cfg(test)]
    fn resolve_defaults(&self) -> Result<ResolvedDefaultConfig, ExtensionError> {
        self.inner.resolve_defaults()
    }

    fn runtime(&self) -> Result<Arc<Runtime>, ExtensionError> {
        self.inner.runtime()
    }

    /// Executes an async future on the dedicated Mosaico Tokio runtime without
    /// calling `block_on` on the caller thread (safe even when called from an
    /// outer Tokio runtime).
    fn run_async<F, T>(&self, fut: F) -> Result<T, ExtensionError>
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
        rx.recv().map_err(|_| {
            ExtensionError::ProviderFailure("Mosaico runtime task cancelled".to_string())
        })
    }

    async fn spawn_oneshot<F, T>(&self, fut: F) -> Result<T, ExtensionError>
    where
        F: Future<Output = T> + Send + 'static,
        T: Send + 'static,
    {
        let rt = self.runtime()?;
        let (tx, rx) = oneshot::channel();
        rt.spawn(async move {
            let _ = tx.send(fut.await);
        });
        rx.await.map_err(|_| {
            ExtensionError::ProviderFailure("Mosaico runtime task cancelled".to_string())
        })
    }

    pub(crate) fn initial_sync_timeout(&self) -> Duration {
        self.inner.initial_sync_timeout
    }

    pub(crate) async fn ensure_session_async(
        &self,
        mount_relay: Option<&str>,
    ) -> Result<Arc<RelaySession>, ExtensionError> {
        let inner = Arc::clone(&self.inner);
        let rt_handle = self.runtime()?.handle().clone();
        let mount_relay_owned = mount_relay.map(ToString::to_string);
        self.spawn_oneshot(async move {
            inner
                .ensure_session_on_runtime(rt_handle, mount_relay_owned.as_deref())
                .await
        })
        .await?
    }

    pub(crate) async fn ensure_base_sub_async(
        &self,
        session: &Arc<RelaySession>,
        kind: BaseSubKind,
    ) -> Result<Option<Arc<SyncedSubscription>>, ExtensionError> {
        let session = Arc::clone(session);
        self.spawn_oneshot(async move { session.ensure_sub_on_runtime(&BackoffKey::Base(kind)) })
            .await?
    }

    pub(crate) async fn ensure_channel_sub_async(
        &self,
        session: &Arc<RelaySession>,
        group_id: &str,
    ) -> Result<Option<Arc<SyncedSubscription>>, ExtensionError> {
        let session = Arc::clone(session);
        let key = BackoffKey::Channel(group_id.to_string());
        self.spawn_oneshot(async move { session.ensure_sub_on_runtime(&key) })
            .await?
    }

    pub async fn fetch_profiles_for_authors_async(
        &self,
        mount_relay: Option<&str>,
        authors: &[PublicKey],
    ) -> Result<Vec<Arc<Event>>, ExtensionError> {
        let inner = Arc::clone(&self.inner);
        let rt_handle = self.runtime()?.handle().clone();
        let mount_relay_owned = mount_relay.map(ToString::to_string);
        let authors_owned = authors.to_vec();
        self.spawn_oneshot(async move {
            inner
                .fetch_profiles_for_authors_on_runtime(
                    rt_handle,
                    mount_relay_owned.as_deref(),
                    authors_owned,
                )
                .await
        })
        .await?
    }

    fn ensure_session(
        &self,
        mount_relay: Option<&str>,
    ) -> Result<Arc<RelaySession>, ExtensionError> {
        let inner = Arc::clone(&self.inner);
        let rt_handle = self.runtime()?.handle().clone();
        let mount_relay_owned = mount_relay.map(ToString::to_string);
        self.run_async(async move {
            inner
                .ensure_session_on_runtime(rt_handle, mount_relay_owned.as_deref())
                .await
        })?
    }

    /// Reads cached `kind:30315` statuses and `kind:0` profiles without waiting
    /// for initial sync or hydrating missing authors.
    pub(crate) fn query_cached_statuses_and_profiles(
        &self,
        mount_relay: Option<&str>,
    ) -> Result<(Vec<Arc<Event>>, Vec<Arc<Event>>), ExtensionError> {
        let session = self.ensure_session(mount_relay)?;
        let statuses = session.query_cached_statuses()?;
        let profiles = session.query_cached_profiles()?;
        Ok((statuses, profiles))
    }

    /// Returns all NIP-29 group metadata events (`kind:39000`) on the relay.
    pub fn fetch_group_metadata(
        &self,
        mount_relay: Option<&str>,
    ) -> Result<Vec<SimpleGroupMetadata>, ExtensionError> {
        let inner = Arc::clone(&self.inner);
        let rt_handle = self.runtime()?.handle().clone();
        let mount_relay_owned = mount_relay.map(ToString::to_string);
        self.run_async(async move {
            let session = inner
                .ensure_session_on_runtime(rt_handle, mount_relay_owned.as_deref())
                .await?;
            let groups = session
                .ensure_sub_on_runtime(&BackoffKey::Base(BaseSubKind::Groups))?
                .ok_or_else(|| {
                    ExtensionError::ProviderFailure(
                        "Mosaico groups subscription temporarily unavailable".to_string(),
                    )
                })?;
            groups.wait_initial_sync(inner.initial_sync_timeout).await?;

            session.query_cached_groups()
        })?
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
    ) -> Result<Vec<Arc<Event>>, ExtensionError> {
        let inner = Arc::clone(&self.inner);
        let rt_handle = self.runtime()?.handle().clone();
        let mount_relay_owned = mount_relay.map(ToString::to_string);
        self.run_async(async move {
            let session = inner
                .ensure_session_on_runtime(rt_handle, mount_relay_owned.as_deref())
                .await?;
            let profiles = session
                .ensure_sub_on_runtime(&BackoffKey::Base(BaseSubKind::Profiles))?
                .ok_or_else(|| {
                    ExtensionError::ProviderFailure(
                        "Mosaico profiles subscription temporarily unavailable".to_string(),
                    )
                })?;
            profiles
                .wait_initial_sync(inner.initial_sync_timeout)
                .await?;

            session.query_cached_profiles()
        })?
    }

    /// Fetches `kind:0` profile events for specific authors via targeted
    /// `authors`-filtered REQs so relays that cap unfiltered `kind:0` queries
    /// still resolve every chat sender and mentioned participant.
    pub fn fetch_profiles_for_authors(
        &self,
        mount_relay: Option<&str>,
        authors: &[PublicKey],
    ) -> Result<Vec<Arc<Event>>, ExtensionError> {
        if authors.is_empty() {
            return Ok(Vec::new());
        }
        let inner = Arc::clone(&self.inner);
        let rt_handle = self.runtime()?.handle().clone();
        let mount_relay_owned = mount_relay.map(ToString::to_string);
        let authors_owned = authors.to_vec();
        self.run_async(async move {
            inner
                .fetch_profiles_for_authors_on_runtime(
                    rt_handle,
                    mount_relay_owned.as_deref(),
                    authors_owned,
                )
                .await
        })?
    }

    /// Returns latest `kind:30315` (`d="status"`) events on the relay.
    pub fn fetch_statuses(
        &self,
        mount_relay: Option<&str>,
    ) -> Result<Vec<Arc<Event>>, ExtensionError> {
        let inner = Arc::clone(&self.inner);
        let rt_handle = self.runtime()?.handle().clone();
        let mount_relay_owned = mount_relay.map(ToString::to_string);
        self.run_async(async move {
            let session = inner
                .ensure_session_on_runtime(rt_handle, mount_relay_owned.as_deref())
                .await?;
            let statuses = session
                .ensure_sub_on_runtime(&BackoffKey::Base(BaseSubKind::Statuses))?
                .ok_or_else(|| {
                    ExtensionError::ProviderFailure(
                        "Mosaico statuses subscription temporarily unavailable".to_string(),
                    )
                })?;
            statuses
                .wait_initial_sync(inner.initial_sync_timeout)
                .await?;

            session.query_cached_statuses()
        })?
    }

    /// Returns `kind:9` chat events for a specific NIP-29 group id (`h` tag).
    pub fn fetch_channel_messages(
        &self,
        mount_relay: Option<&str>,
        group_id: &str,
        limit: usize,
    ) -> Result<Vec<Arc<Event>>, ExtensionError> {
        let inner = Arc::clone(&self.inner);
        let rt_handle = self.runtime()?.handle().clone();
        let mount_relay_owned = mount_relay.map(ToString::to_string);
        let group_id_owned = group_id.to_string();
        self.run_async(async move {
            let session = inner
                .ensure_session_on_runtime(rt_handle, mount_relay_owned.as_deref())
                .await?;
            let ch_sub = session
                .ensure_sub_on_runtime(&BackoffKey::Channel(group_id_owned.clone()))?
                .ok_or_else(|| {
                    ExtensionError::ProviderFailure(format!(
                        "Mosaico channel subscription `{group_id_owned}` temporarily unavailable"
                    ))
                })?;
            ch_sub.wait_initial_sync(inner.initial_sync_timeout).await?;

            let h_tag = SingleLetterTag::from_char('h')
                .map_err(|e| ExtensionError::ProviderFailure(e.to_string()))?;
            let mut events = session
                .fava
                .query(
                    Filter::new()
                        .kinds(KIND_CHAT)
                        .custom_tags(h_tag, [group_id_owned])
                        .limit(limit),
                )
                .only_on_relays([session.relay.clone()])
                .get()
                .map_err(|e| {
                    ExtensionError::ProviderFailure(format!("Fava2 chat query failed: {e}"))
                })?;

            events.sort_by_key(|e| (e.created_at.as_secs(), e.id));
            Ok(events)
        })?
    }

    /// Waits up to `DISPATCH_ACK_TIMEOUT` for a spawned session's `kind:30315`
    /// ACK event carrying `["e", dispatch_event_id]`, returning the spawned
    /// session's `PublicKey`.
    pub fn wait_dispatch_ack(
        &self,
        mount_relay: Option<&str>,
        dispatch_event_id: &str,
    ) -> Result<PublicKey, ExtensionError> {
        let session = self.ensure_session(mount_relay)?;
        let target_id = dispatch_event_id.to_string();
        let sync_timeout = self.inner.initial_sync_timeout;

        self.run_async(async move {
            let deadline = tokio::time::Instant::now() + DISPATCH_ACK_TIMEOUT;
            loop {
                if session.is_shutdown() {
                    return Err(ExtensionError::ProviderFailure(
                        "Mosaico relay session shut down while waiting for dispatch ACK"
                            .to_string(),
                    ));
                }
                let mut sub_change_rx = session.sub_change.subscribe();
                let _ = *sub_change_rx.borrow_and_update();

                let statuses_opt = session.get_base_sub(BaseSubKind::Statuses);
                let mut change_rx = if let Some(statuses) = statuses_opt {
                    if !statuses.eose.load(Ordering::Acquire) {
                        let remaining =
                            deadline.saturating_duration_since(tokio::time::Instant::now());
                        if remaining.is_zero() {
                            return Err(ExtensionError::ProviderFailure(format!(
                                "Timed out waiting for spawned session ACK for dispatch {target_id}"
                            )));
                        }
                        let wait_res = tokio::select! {
                            res = statuses.wait_initial_sync(remaining.min(sync_timeout)) => Some(res),
                            _ = sub_change_rx.changed() => None,
                        };
                        if let Some(Err(_)) = wait_res {
                            if statuses.closed_reason().is_some() {
                                continue;
                            }
                            let remaining =
                                deadline.saturating_duration_since(tokio::time::Instant::now());
                            if remaining.is_zero() {
                                return Err(ExtensionError::ProviderFailure(format!(
                                    "Timed out waiting for spawned session ACK for dispatch {target_id}"
                                )));
                            }
                            let _ = tokio::time::timeout(
                                remaining.min(sync_timeout),
                                sub_change_rx.changed(),
                            )
                            .await;
                            continue;
                        }
                        if wait_res.is_none() {
                            continue;
                        }
                    }
                    // Subscribe and borrow `change_rev` before calling `fava.query(...)` so no update is missed.
                    let mut rx = statuses.subscribe_change();
                    let _ = *rx.borrow_and_update();
                    Some(rx)
                } else {
                    let _ = session.ensure_sub_on_runtime(&BackoffKey::Base(BaseSubKind::Statuses));
                    None
                };

                if session.is_shutdown() {
                    return Err(ExtensionError::ProviderFailure(
                        "Mosaico relay session shut down while waiting for dispatch ACK"
                            .to_string(),
                    ));
                }

                let events = session
                    .fava
                    .query(
                        Filter::new()
                            .kinds(KIND_STATUS)
                            .identifier("status")
                            .limit(CACHE_QUERY_LIMIT),
                    )
                    .only_on_relays([session.relay.clone()])
                    .get()
                    .map_err(|e| {
                        ExtensionError::ProviderFailure(format!("Fava2 status query failed: {e}"))
                    })?;

                for ev in events {
                    if first_tag_value(&ev, "e") == Some(target_id.as_str()) {
                        return Ok(ev.pubkey);
                    }
                }

                let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
                if remaining.is_zero() {
                    return Err(ExtensionError::ProviderFailure(format!(
                        "Timed out waiting for spawned session ACK for dispatch {target_id}"
                    )));
                }
                match change_rx.as_mut() {
                    Some(rx) => {
                        let _ = tokio::time::timeout(remaining, async {
                            tokio::select! {
                                _ = rx.changed() => {}
                                _ = sub_change_rx.changed() => {}
                            }
                        })
                        .await;
                    }
                    None => {
                        let _ = tokio::time::timeout(remaining, sub_change_rx.changed()).await;
                    }
                }
            }
        })?
    }

    /// Publishes a signed `kind:9` event into NIP-29 group `group_id` via Fava2 `SimpleGroup`.
    pub fn publish_group_event(
        &self,
        mount_relay: Option<&str>,
        group_id: &str,
        draft: EventBuilder,
    ) -> Result<String, ExtensionError> {
        let inner = Arc::clone(&self.inner);
        let rt_handle = self.runtime()?.handle().clone();
        let mount_relay_owned = mount_relay.map(ToString::to_string);
        let group_id_owned = group_id.to_string();

        self.run_async(async move {
            let defaults = inner.resolve_defaults_async().await?;
            let signer = defaults.signer.ok_or_else(|| {
                ExtensionError::CapabilityDenied(
                    "No Nostr signing key configured in Settings → Nostr".to_string(),
                )
            })?;
            let session = inner
                .ensure_session_on_runtime(rt_handle, mount_relay_owned.as_deref())
                .await?;
            let group =
                SimpleGroup::new(&group_id_owned, [session.relay.as_str()]).map_err(|e| {
                    ExtensionError::InvalidAction(format!(
                        "Invalid NIP-29 group `{group_id_owned}`: {e}"
                    ))
                })?;
            let fava = session.fava.clone();
            let relay = session.relay.clone();

            let pub_id = group
                .publish(&fava, draft)
                .with_session(Session::Signer(signer))
                .start()
                .map_err(|e| {
                    ExtensionError::ProviderFailure(format!("Fava2 publish failed: {e}"))
                })?;

            let Some(mut state_live) = fava.publication(pub_id) else {
                return Ok(String::new());
            };

            let deadline = tokio::time::Instant::now() + PUBLISH_TIMEOUT;
            loop {
                let snap = state_live.snapshot();
                if let Some(err) = &snap.signing_error {
                    return Err(ExtensionError::ProviderFailure(format!(
                        "Mosaico signing failed: {err}"
                    )));
                }
                if let Some(answer) = snap.record.answers.get(&relay) {
                    return match answer {
                        RelayAnswer::Accepted { .. } => Ok(snap.record.event.id.to_hex()),
                        RelayAnswer::Refused { message } => Err(ExtensionError::ProviderFailure(
                            format!("Relay refused event: {message}"),
                        )),
                    };
                }
                if snap.record.gave_up.contains(&relay) {
                    return Err(ExtensionError::ProviderFailure(
                        "Relay did not accept event before giving up".to_string(),
                    ));
                }
                let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
                if remaining.is_zero() {
                    return Err(ExtensionError::ProviderFailure(
                        "Timed out waiting for relay OK".to_string(),
                    ));
                }
                if tokio::time::timeout(remaining, state_live.changed())
                    .await
                    .is_err()
                {
                    return Err(ExtensionError::ProviderFailure(
                        "Timed out waiting for relay OK".to_string(),
                    ));
                }
            }
        })?
    }
}

fn resolve_signer(local_cfg: &MosaicoLocalConfig) -> Result<Option<LocalSigner>, ExtensionError> {
    match resolve_operator_nsec(local_cfg) {
        Ok(raw) => Ok(Some(parse_local_signer(&raw)?)),
        Err(ExtensionError::CapabilityDenied(_)) => Ok(None),
        Err(other) => Err(other),
    }
}

fn build_relay_session(
    relay: RelayUrl,
    signer: Option<Arc<LocalSigner>>,
    operator_pubkey: Option<PublicKey>,
    transport_override: Option<Arc<dyn Transport>>,
    roster_rev_tx: Arc<watch::Sender<u64>>,
    rt_handle: Handle,
) -> Result<Arc<RelaySession>, ExtensionError> {
    let store = MemoryPublicationStore::new();
    let cache = Arc::new(EventStore::new(MemoryStoreBackend::unbounded()));
    let pool = match transport_override {
        Some(t) => FavaRelayPools::builder(t),
        None => FavaRelayPools::builder(Arc::new(WebSocketTransport::new()) as Arc<dyn Transport>),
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
        .map_err(|e| ExtensionError::ProviderFailure(format!("Fava2 init failed: {e}")))?;

    if let Some(local_signer) = signer {
        fava.log_in(Session::Signer(local_signer));
    }

    let (sub_change, _rx) = watch::channel(1u64);
    Ok(Arc::new(RelaySession {
        relay,
        operator_pubkey,
        rt_handle,
        fava,
        base_subs: BaseSubSlots::default(),
        roster: Arc::new(SessionRoster::new(roster_rev_tx)),
        channels: Mutex::new(HashMap::new()),
        active_channel_streams: Mutex::new(HashMap::new()),
        backoff: Mutex::new(HashMap::new()),
        lifecycle: Mutex::new(RetryLifecycle::default()),
        sub_change,
        fetched_profile_authors: Mutex::new(HashSet::new()),
    }))
}

fn handle_sub_eose(
    session: &Arc<RelaySession>,
    key: &BackoffKey,
    closed_slot: &Arc<Mutex<Option<String>>>,
    eose_notify: &Arc<Notify>,
) {
    let matched = {
        let Ok(lifecycle) = session.lifecycle.lock() else {
            eose_notify.notify_waiters();
            return;
        };
        if lifecycle.shutdown || !session.slot_matches(key, closed_slot) {
            false
        } else {
            if let Ok(mut bo) = session.backoff.lock() {
                bo.remove(key);
            }
            match key {
                BackoffKey::Base(kind) => session.roster.mark_base_synced(*kind),
                BackoffKey::Channel(gid) => session.roster.mark_channel_synced(gid),
            }
            true
        }
    };
    if matched {
        session.bump_sub_change();
    }
    eose_notify.notify_waiters();
}

fn handle_sub_closed(
    session: &Arc<RelaySession>,
    key: &BackoffKey,
    closed_slot: &Arc<Mutex<Option<String>>>,
    eose_notify: &Arc<Notify>,
    change_rev: &watch::Sender<u64>,
    reason: &str,
) {
    if let Ok(mut slot) = closed_slot.lock() {
        slot.get_or_insert_with(|| reason.to_string());
    }
    let evicted = {
        let Ok(mut lifecycle) = session.lifecycle.lock() else {
            bump_watch(change_rev);
            eose_notify.notify_waiters();
            return;
        };
        let evicted = session.evict_slot_if_matches(key, closed_slot);
        if evicted {
            match key {
                BackoffKey::Base(kind) => session.roster.mark_base_unsynced(*kind),
                BackoffKey::Channel(gid) => session.roster.mark_channel_unsynced(gid),
            }
            if !lifecycle.shutdown {
                let delay = if let Ok(mut bo) = session.backoff.lock() {
                    let entry = bo.entry(key.clone()).or_insert_with(|| BackoffState {
                        failures: 0,
                        next_retry_at: tokio::time::Instant::now(),
                    });
                    entry.failures = entry.failures.saturating_add(1);
                    let delay = backoff_delay(entry.failures);
                    entry.next_retry_at = tokio::time::Instant::now() + delay;
                    delay
                } else {
                    INITIAL_RETRY_BACKOFF
                };
                schedule_retry_locked(&mut lifecycle, session, key.clone(), delay);
            }
        }
        evicted
    };
    if evicted {
        session.bump_sub_change();
    }
    bump_watch(change_rev);
    eose_notify.notify_waiters();
}

fn schedule_retry_locked(
    lifecycle: &mut RetryLifecycle,
    session: &Arc<RelaySession>,
    key: BackoffKey,
    delay: Duration,
) {
    lifecycle.next_retry_token = lifecycle.next_retry_token.wrapping_add(1);
    let token = lifecycle.next_retry_token;
    let deadline = tokio::time::Instant::now() + delay;
    let session_weak = Arc::downgrade(session);
    let key_for_task = key.clone();
    let join_handle = session.rt_handle.spawn(async move {
        tokio::time::sleep_until(deadline).await; // timer-allow: retry-backoff
        let Some(session) = session_weak.upgrade() else {
            return;
        };
        let proceed = {
            let Ok(mut lc) = session.lifecycle.lock() else {
                return;
            };
            if lc
                .retry_handles
                .get(&key_for_task)
                .is_some_and(|(t, _)| *t == token)
            {
                lc.retry_handles.remove(&key_for_task);
            }
            !lc.shutdown
        };
        if !proceed || !session.should_retry_key(&key_for_task) {
            return;
        }
        let _ = session.ensure_sub_on_runtime(&key_for_task);
    });
    if let Some((_, prev)) = lifecycle
        .retry_handles
        .insert(key, (token, join_handle.abort_handle()))
    {
        prev.abort();
    }
}

fn start_managed_sub(
    session: &Arc<RelaySession>,
    key: &BackoffKey,
) -> Result<Arc<SyncedSubscription>, ExtensionError> {
    let eose = Arc::new(AtomicBool::new(false));
    let eose_notify = Arc::new(Notify::new());
    let (change_rev, _rx) = watch::channel(1u64);
    let closed_reason = Arc::new(Mutex::new(None));

    let eose_flag = Arc::clone(&eose);
    let eose_n_for_eose = Arc::clone(&eose_notify);
    let eose_n_for_closed = Arc::clone(&eose_notify);
    let closed_slot_for_eose = Arc::clone(&closed_reason);
    let closed_slot_for_closed = Arc::clone(&closed_reason);
    let change_rev_for_closed = change_rev.clone();
    let change_rev_for_change = change_rev.clone();
    let session_weak_for_eose: Weak<RelaySession> = Arc::downgrade(session);
    let session_weak_for_closed: Weak<RelaySession> = Arc::downgrade(session);
    let key_for_eose = key.clone();
    let key_for_closed = key.clone();
    let key_for_change = key.clone();
    let roster_for_change = Arc::clone(&session.roster);

    let on_eose = move |_: &Subscription, _: &RelayUrl| {
        let is_closed = closed_slot_for_eose
            .lock()
            .ok()
            .is_some_and(|slot| slot.is_some());
        if is_closed {
            eose_n_for_eose.notify_waiters();
            return;
        }
        eose_flag.store(true, Ordering::Release);
        if let Some(session) = session_weak_for_eose.upgrade() {
            handle_sub_eose(
                &session,
                &key_for_eose,
                &closed_slot_for_eose,
                &eose_n_for_eose,
            );
        } else {
            eose_n_for_eose.notify_waiters();
        }
    };
    let on_closed = move |_: &Subscription, _: &RelayUrl, reason: &str| {
        let reason = reason.to_string();
        if let Ok(mut slot) = closed_slot_for_closed.lock() {
            slot.get_or_insert_with(|| reason.clone());
        }
        if let Some(session) = session_weak_for_closed.upgrade() {
            handle_sub_closed(
                &session,
                &key_for_closed,
                &closed_slot_for_closed,
                &eose_n_for_closed,
                &change_rev_for_closed,
                &reason,
            );
        } else {
            bump_watch(&change_rev_for_closed);
            eose_n_for_closed.notify_waiters();
        }
    };
    let on_change = move |change: ObservationChange| -> fava::ObservationAdmission {
        match &key_for_change {
            BackoffKey::Base(BaseSubKind::Groups) => roster_for_change.apply_groups_change(change),
            BackoffKey::Base(BaseSubKind::Profiles) => {
                roster_for_change.apply_profiles_change(change)
            }
            BackoffKey::Base(BaseSubKind::Statuses) => {
                roster_for_change.apply_statuses_change(change)
            }
            BackoffKey::Channel(gid) => roster_for_change.apply_channel_change(gid, change),
        }
        bump_watch(&change_rev_for_change);
        fava::ObservationAdmission::Accepted
    };

    // Use `groupable(false)` so `kind:39000` rooms and chat backfills are never
    // absorbed into high-churn `kind:0` profile REQs on relays with per-REQ event caps.
    let sub = match key {
        BackoffKey::Base(kind) => {
            let filter = match kind {
                BaseSubKind::Groups => Filter::new().kinds(KIND_SIMPLE_GROUP_METADATA),
                BaseSubKind::Profiles => Filter::new().kinds(KIND_PROFILE),
                BaseSubKind::Statuses => Filter::new().kinds(KIND_STATUS).identifier("status"),
            };
            session
                .fava
                .subscribe(filter)
                .only_on_relays([session.relay.clone()])
                .groupable(false)
                .on_eose(on_eose)
                .on_closed(on_closed)
                .on_change_admitted(on_change)
                .start()
        }
        BackoffKey::Channel(gid) => {
            let group = SimpleGroup::new(gid, [session.relay.as_str()]).map_err(|e| {
                ExtensionError::InvalidAction(format!("Invalid NIP-29 group `{gid}`: {e}"))
            })?;
            group
                .content_subscribe(&session.fava, move |filter| {
                    filter.kinds(KIND_CHAT).limit(CHAT_BACKFILL_LIMIT)
                })
                .groupable(false)
                .on_eose(on_eose)
                .on_closed(on_closed)
                .on_change_admitted(on_change)
                .start()
        }
    };

    Ok(Arc::new(SyncedSubscription {
        _sub: sub,
        eose,
        eose_notify,
        change_rev,
        closed_reason,
    }))
}

fn start_oneshot_sub(fava: &Fava, relay: &RelayUrl, filter: Filter) -> Arc<SyncedSubscription> {
    let eose = Arc::new(AtomicBool::new(false));
    let eose_notify = Arc::new(Notify::new());
    let (change_rev, _rx) = watch::channel(1u64);
    let closed_reason = Arc::new(Mutex::new(None));

    let eose_flag = Arc::clone(&eose);
    let eose_n = Arc::clone(&eose_notify);
    let change_rev_for_closed = change_rev.clone();
    let change_rev_for_change = change_rev.clone();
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
            bump_watch(&change_rev_for_closed);
            closed_n.notify_waiters();
        })
        .on_change_admitted(move |_| {
            bump_watch(&change_rev_for_change);
            fava::ObservationAdmission::Accepted
        })
        .start();

    Arc::new(SyncedSubscription {
        _sub: sub,
        eose,
        eose_notify,
        change_rev,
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
