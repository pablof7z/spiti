//! Channel destinations, cached channel reads, and the shared live revision
//! stream for mounted and direct Mosaico conversations.

use std::borrow::Cow;
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::future::Future;
use std::pin::Pin;
use std::sync::Arc;
use std::task::Poll;
use std::time::Duration;

use fava_primitives::PublicKey;
use spiti_plugin_api::{ArtifactPayload, NodeCapabilities, PluginError, PluginRevisionStream};
use tokio::sync::watch;

use super::{
    DecodedProfile, LiveSessionRecord, MosaicoChannelPayloadDto, MosaicoMountOptions,
    MosaicoPathProvider, ResolvedChannel, build_live_session_records, decode_profiles_map,
    decode_statuses_map, merge_profile_events, resolve_channel_paths, resolve_group_id_in_channels,
};
use crate::client::{
    ActiveChannelStreamGuard, BackoffKey, BaseSubKind, CHAT_BACKFILL_LIMIT, MosaicoNip29Client,
    RelaySession, SyncedSubscription, ensure_hash_prefix,
};

struct RosterVirtualStream {
    rx: watch::Receiver<u64>,
}

impl PluginRevisionStream for RosterVirtualStream {
    fn initial_revision(&mut self) -> Result<Option<u64>, PluginError> {
        Ok(Some(*self.rx.borrow_and_update()))
    }

    fn next_revision<'a>(
        &'a mut self,
    ) -> Pin<Box<dyn Future<Output = Result<Option<u64>, PluginError>> + Send + 'a>> {
        Box::pin(async move {
            match self.rx.changed().await {
                Ok(()) => Ok(Some(*self.rx.borrow_and_update())),
                Err(_) => Ok(None),
            }
        })
    }
}

#[derive(Clone, Copy)]
pub(super) enum MosaicoResourcePath<'a> {
    Root,
    ChannelIndex,
    SessionIndex,
    Channel(&'a str),
    Session(&'a str),
    Unknown(&'a str),
}

impl<'a> MosaicoResourcePath<'a> {
    const CHANNELS: &'static str = "channels";
    const SESSIONS: &'static str = "sessions";

    pub(super) fn mounted(path: &'a str) -> Self {
        match (path, path.split_once('/')) {
            ("", _) => Self::Root,
            (Self::CHANNELS, _) => Self::ChannelIndex,
            (Self::SESSIONS, _) => Self::SessionIndex,
            (_, Some((Self::CHANNELS, channel))) => Self::Channel(channel),
            (_, Some((Self::SESSIONS, handle))) => Self::Session(handle.trim_start_matches('@')),
            _ => Self::Unknown(path),
        }
    }

    pub(super) fn rel_path(self) -> Cow<'a, str> {
        match self {
            Self::Root => "".into(),
            Self::ChannelIndex => Self::CHANNELS.into(),
            Self::SessionIndex => Self::SESSIONS.into(),
            Self::Unknown(path) => path.into(),
            Self::Channel(channel) => format!("{}/{channel}", Self::CHANNELS).into(),
            Self::Session(handle) => format!("{}/{handle}", Self::SESSIONS).into(),
        }
    }

    pub(super) fn direct_channel(channel: &'a str) -> Result<Self, PluginError> {
        let name = channel.trim().trim_start_matches('#').trim_matches('/');
        if name.is_empty() {
            return Err(PluginError::InvalidAction(
                "A channel name is required.".into(),
            ));
        }
        Ok(Self::Channel(name))
    }

    pub(super) fn channel(self) -> Option<&'a str> {
        match self {
            Self::Channel(channel) => Some(channel),
            _ => None,
        }
    }

    pub(super) fn session(self) -> Option<&'a str> {
        match self {
            Self::Session(handle) => Some(handle),
            _ => None,
        }
    }
}

enum TargetKind {
    Channel(String),
    Session(String),
}

struct WatchedSub {
    sub: Arc<SyncedSubscription>,
    rx: watch::Receiver<u64>,
}

impl WatchedSub {
    fn new(sub: Arc<SyncedSubscription>) -> Self {
        let mut rx = sub.subscribe_change();
        let _ = *rx.borrow_and_update();
        Self { sub, rx }
    }

    fn matches(&self, candidate: &Arc<SyncedSubscription>) -> bool {
        Arc::ptr_eq(&self.sub, candidate)
    }
}

struct ActiveSessionWatch {
    session: Arc<RelaySession>,
    sub_change_rx: watch::Receiver<u64>,
    groups_sub: Option<WatchedSub>,
    profiles_sub: Option<WatchedSub>,
    statuses_sub: Option<WatchedSub>,
    channel_subs: BTreeMap<String, WatchedSub>,
    channel_guards: BTreeMap<String, ActiveChannelStreamGuard>,
    tracked_group_ids: BTreeSet<String>,
}

enum StreamPhase {
    NeedsInitialSync { clear_backoff: bool },
    Watching(ActiveSessionWatch),
}

enum StepOutcome {
    Revision(u64),
    Restart,
    Ended,
}

enum EnsureOutcome {
    Sub(Option<Arc<SyncedSubscription>>),
    ConfigChanged,
    ConfigClosed,
}

enum WaitSyncOutcome {
    Synced,
    ConfigChanged,
    ConfigClosed,
}

#[derive(Clone, Copy)]
enum WatchedWake {
    Groups,
    Profiles,
    Statuses,
    Channel,
    Closed,
}

enum SelectWake {
    Config(Result<(), watch::error::RecvError>),
    SubChange(Result<(), watch::error::RecvError>),
    Data(WatchedWake),
}

async fn ensure_base_with_config(
    client: &MosaicoNip29Client,
    session: &Arc<RelaySession>,
    kind: BaseSubKind,
    config_gen_rx: &mut watch::Receiver<u64>,
) -> Result<EnsureOutcome, PluginError> {
    tokio::select! {
        res = client.ensure_base_sub_async(session, kind) => res.map(EnsureOutcome::Sub),
        changed = config_gen_rx.changed() => {
            Ok(if changed.is_err() {
                EnsureOutcome::ConfigClosed
            } else {
                EnsureOutcome::ConfigChanged
            })
        }
    }
}

async fn ensure_channel_with_config(
    client: &MosaicoNip29Client,
    session: &Arc<RelaySession>,
    group_id: &str,
    config_gen_rx: &mut watch::Receiver<u64>,
) -> Result<EnsureOutcome, PluginError> {
    tokio::select! {
        res = client.ensure_channel_sub_async(session, group_id) => res.map(EnsureOutcome::Sub),
        changed = config_gen_rx.changed() => {
            Ok(if changed.is_err() {
                EnsureOutcome::ConfigClosed
            } else {
                EnsureOutcome::ConfigChanged
            })
        }
    }
}

async fn wait_subs_with_config(
    subs: &[Arc<SyncedSubscription>],
    timeout: Duration,
    config_gen_rx: &mut watch::Receiver<u64>,
) -> Result<WaitSyncOutcome, PluginError> {
    if subs.is_empty() {
        return Ok(WaitSyncOutcome::Synced);
    }
    let mut pending: Vec<_> = subs
        .iter()
        .map(|sub| Some(Box::pin(sub.wait_initial_sync(timeout))))
        .collect();
    let all_done = std::future::poll_fn(|cx| {
        let mut remaining = false;
        for slot in pending.iter_mut() {
            if let Some(fut) = slot.as_mut() {
                match fut.as_mut().poll(cx) {
                    Poll::Ready(Ok(())) => *slot = None,
                    Poll::Ready(Err(err)) => return Poll::Ready(Err(err)),
                    Poll::Pending => remaining = true,
                }
            }
        }
        if remaining {
            Poll::Pending
        } else {
            Poll::Ready(Ok(()))
        }
    });
    tokio::select! {
        res = all_done => res.map(|()| WaitSyncOutcome::Synced),
        changed = config_gen_rx.changed() => {
            Ok(if changed.is_err() {
                WaitSyncOutcome::ConfigClosed
            } else {
                WaitSyncOutcome::ConfigChanged
            })
        }
    }
}

async fn wait_any_watched_sub(
    groups_sub: &mut Option<WatchedSub>,
    profiles_sub: &mut Option<WatchedSub>,
    statuses_sub: &mut Option<WatchedSub>,
    channel_subs: &mut BTreeMap<String, WatchedSub>,
) -> WatchedWake {
    type WatchFut<'a> =
        Pin<Box<dyn Future<Output = Result<(), watch::error::RecvError>> + Send + 'a>>;
    let mut futs: Vec<(WatchedWake, WatchFut<'_>)> = Vec::with_capacity(3 + channel_subs.len());
    if let Some(w) = groups_sub.as_mut() {
        futs.push((WatchedWake::Groups, Box::pin(w.rx.changed())));
    }
    if let Some(w) = profiles_sub.as_mut() {
        futs.push((WatchedWake::Profiles, Box::pin(w.rx.changed())));
    }
    if let Some(w) = statuses_sub.as_mut() {
        futs.push((WatchedWake::Statuses, Box::pin(w.rx.changed())));
    }
    for w in channel_subs.values_mut() {
        futs.push((WatchedWake::Channel, Box::pin(w.rx.changed())));
    }
    if futs.is_empty() {
        return std::future::pending().await;
    }
    std::future::poll_fn(|cx| {
        for (source, fut) in futs.iter_mut() {
            if let Poll::Ready(res) = fut.as_mut().poll(cx) {
                return Poll::Ready(if res.is_ok() {
                    *source
                } else {
                    WatchedWake::Closed
                });
            }
        }
        Poll::Pending
    })
    .await
}

fn reconcile_sub_slot(
    slot: &mut Option<WatchedSub>,
    current: Option<Arc<SyncedSubscription>>,
) -> bool {
    match current {
        Some(sub) => {
            let replace = slot.as_ref().is_none_or(|existing| !existing.matches(&sub));
            if replace {
                *slot = Some(WatchedSub::new(sub));
            }
            replace
        }
        None => {
            *slot = None;
            false
        }
    }
}

fn reconcile_sub_slots(watch: &mut ActiveSessionWatch) -> bool {
    let mut replaced = false;
    replaced |= reconcile_sub_slot(
        &mut watch.groups_sub,
        watch.session.get_base_sub(BaseSubKind::Groups),
    );
    replaced |= reconcile_sub_slot(
        &mut watch.profiles_sub,
        watch.session.get_base_sub(BaseSubKind::Profiles),
    );
    replaced |= reconcile_sub_slot(
        &mut watch.statuses_sub,
        watch.session.get_base_sub(BaseSubKind::Statuses),
    );
    for gid in &watch.tracked_group_ids {
        match watch.session.get_channel_sub(gid) {
            Some(sub) => {
                let replace = watch
                    .channel_subs
                    .get(gid)
                    .is_none_or(|existing| !existing.matches(&sub));
                if replace {
                    watch.channel_subs.insert(gid.clone(), WatchedSub::new(sub));
                    replaced = true;
                }
            }
            None => {
                watch.channel_subs.remove(gid);
            }
        }
    }
    replaced
}

struct TargetConversationStream {
    client: Arc<MosaicoNip29Client>,
    opts: MosaicoMountOptions,
    target: TargetKind,
    config_gen_rx: watch::Receiver<u64>,
    next_rev: u64,
    phase: StreamPhase,
}

impl TargetConversationStream {
    fn bump_rev(&mut self) -> u64 {
        self.next_rev = self.next_rev.saturating_add(1);
        self.next_rev
    }

    fn restart_on_config_change(&self) -> bool {
        self.config_gen_rx.has_changed().unwrap_or(false)
    }

    async fn run_initial_sync(
        &mut self,
        initial_clear_backoff: bool,
    ) -> Result<StepOutcome, PluginError> {
        let mut clear_backoff = initial_clear_backoff;
        let timeout = self.client.initial_sync_timeout();

        'sync: loop {
            let attempt_clear_backoff = std::mem::take(&mut clear_backoff);
            let _ = *self.config_gen_rx.borrow_and_update();

            let session = tokio::select! {
                res = self.client.ensure_session_async(self.opts.relay.as_deref()) => match res {
                    Ok(s) => s,
                    Err(err) => {
                        if self.restart_on_config_change() {
                            continue 'sync;
                        }
                        return Err(err);
                    }
                },
                changed = self.config_gen_rx.changed() => {
                    if changed.is_err() {
                        return Ok(StepOutcome::Ended);
                    }
                    continue 'sync;
                }
            };

            let mut sub_change_rx = session.subscribe_sub_change();
            let _ = *sub_change_rx.borrow_and_update();

            if attempt_clear_backoff {
                session.clear_backoff(&BackoffKey::Base(BaseSubKind::Groups));
                session.clear_backoff(&BackoffKey::Base(BaseSubKind::Profiles));
                session.clear_backoff(&BackoffKey::Base(BaseSubKind::Statuses));
            }

            let groups_sub = match ensure_base_with_config(
                &self.client,
                &session,
                BaseSubKind::Groups,
                &mut self.config_gen_rx,
            )
            .await
            {
                Ok(EnsureOutcome::Sub(Some(sub))) => sub,
                Ok(EnsureOutcome::ConfigChanged) => continue 'sync,
                Ok(EnsureOutcome::ConfigClosed) => return Ok(StepOutcome::Ended),
                Ok(EnsureOutcome::Sub(None)) => {
                    if session.is_shutdown() || self.restart_on_config_change() {
                        continue 'sync;
                    }
                    return Err(PluginError::ProviderFailure(
                        "Mosaico groups subscription unavailable".to_string(),
                    ));
                }
                Err(err) => {
                    if session.is_shutdown() || self.restart_on_config_change() {
                        continue 'sync;
                    }
                    return Err(err);
                }
            };

            let profiles_sub = match ensure_base_with_config(
                &self.client,
                &session,
                BaseSubKind::Profiles,
                &mut self.config_gen_rx,
            )
            .await
            {
                Ok(EnsureOutcome::Sub(Some(sub))) => sub,
                Ok(EnsureOutcome::ConfigChanged) => continue 'sync,
                Ok(EnsureOutcome::ConfigClosed) => return Ok(StepOutcome::Ended),
                Ok(EnsureOutcome::Sub(None)) => {
                    if session.is_shutdown() || self.restart_on_config_change() {
                        continue 'sync;
                    }
                    return Err(PluginError::ProviderFailure(
                        "Mosaico profiles subscription unavailable".to_string(),
                    ));
                }
                Err(err) => {
                    if session.is_shutdown() || self.restart_on_config_change() {
                        continue 'sync;
                    }
                    return Err(err);
                }
            };

            let statuses_sub = match ensure_base_with_config(
                &self.client,
                &session,
                BaseSubKind::Statuses,
                &mut self.config_gen_rx,
            )
            .await
            {
                Ok(EnsureOutcome::Sub(sub)) => sub,
                Ok(EnsureOutcome::ConfigChanged) => continue 'sync,
                Ok(EnsureOutcome::ConfigClosed) => return Ok(StepOutcome::Ended),
                Err(err) => {
                    if session.is_shutdown() || self.restart_on_config_change() {
                        continue 'sync;
                    }
                    if matches!(self.target, TargetKind::Session(_)) {
                        return Err(err);
                    }
                    None
                }
            };

            let mut required_base = vec![Arc::clone(&groups_sub), Arc::clone(&profiles_sub)];
            if matches!(self.target, TargetKind::Session(_)) {
                let Some(ref statuses) = statuses_sub else {
                    if session.is_shutdown() || self.restart_on_config_change() {
                        continue 'sync;
                    }
                    return Err(PluginError::ProviderFailure(
                        "Mosaico statuses subscription unavailable".to_string(),
                    ));
                };
                required_base.push(Arc::clone(statuses));
            }

            match wait_subs_with_config(&required_base, timeout, &mut self.config_gen_rx).await {
                Ok(WaitSyncOutcome::Synced) => {}
                Ok(WaitSyncOutcome::ConfigChanged) => continue 'sync,
                Ok(WaitSyncOutcome::ConfigClosed) => return Ok(StepOutcome::Ended),
                Err(err) => {
                    if session.is_shutdown() || self.restart_on_config_change() {
                        continue 'sync;
                    }
                    return Err(err);
                }
            }

            if session.is_shutdown() || self.restart_on_config_change() {
                continue 'sync;
            }

            // Subscribe per-instance watches before reading the cache so updates between
            // resolution and entering steady-state watching are never lost.
            let groups_w = WatchedSub::new(groups_sub);
            let profiles_w = WatchedSub::new(profiles_sub);
            let statuses_w = statuses_sub.map(WatchedSub::new);

            let channels = resolve_channel_paths(&session.query_cached_groups()?);
            let mut profiles = decode_profiles_map(session.query_cached_profiles()?);

            let resolved_gids: BTreeSet<String> = match &self.target {
                TargetKind::Channel(target) => {
                    let Some(gid) = resolve_group_id_in_channels(target, &channels) else {
                        if session.is_shutdown() || self.restart_on_config_change() {
                            continue 'sync;
                        }
                        return Err(PluginError::NotFound(format!(
                            "channel {}",
                            ensure_hash_prefix(target)
                        )));
                    };
                    BTreeSet::from([gid])
                }
                TargetKind::Session(handle) => {
                    let statuses = decode_statuses_map(session.query_cached_statuses()?);
                    let missing: Vec<PublicKey> = statuses
                        .keys()
                        .copied()
                        .filter(|pk| !profiles.contains_key(pk))
                        .collect();
                    if !missing.is_empty() {
                        let events = tokio::select! {
                            res = self.client.fetch_profiles_for_authors_async(
                                self.opts.relay.as_deref(),
                                &missing,
                            ) => match res {
                                Ok(evs) => evs,
                                Err(err) => {
                                    if session.is_shutdown() || self.restart_on_config_change() {
                                        continue 'sync;
                                    }
                                    return Err(err);
                                }
                            },
                            changed = self.config_gen_rx.changed() => {
                                if changed.is_err() {
                                    return Ok(StepOutcome::Ended);
                                }
                                continue 'sync;
                            }
                        };
                        if session.is_shutdown() || self.restart_on_config_change() {
                            continue 'sync;
                        }
                        merge_profile_events(&mut profiles, events);
                    }
                    let sessions =
                        build_live_session_records(&self.opts, statuses, &profiles, &channels);
                    let Some(found) = sessions
                        .into_iter()
                        .find(|s| s.dto.handle.eq_ignore_ascii_case(handle))
                    else {
                        if session.is_shutdown() || self.restart_on_config_change() {
                            continue 'sync;
                        }
                        return Err(PluginError::NotFound(format!("session @{handle}")));
                    };
                    found.group_ids.into_iter().collect()
                }
            };

            let mut channel_guards = BTreeMap::new();
            let mut raw_channel_subs = Vec::with_capacity(resolved_gids.len());
            for gid in &resolved_gids {
                channel_guards.insert(gid.clone(), session.acquire_channel_stream(gid));
                if attempt_clear_backoff {
                    session.clear_backoff(&BackoffKey::Channel(gid.clone()));
                }
                let ch_sub = match ensure_channel_with_config(
                    &self.client,
                    &session,
                    gid,
                    &mut self.config_gen_rx,
                )
                .await
                {
                    Ok(EnsureOutcome::Sub(Some(sub))) => sub,
                    Ok(EnsureOutcome::ConfigChanged) => continue 'sync,
                    Ok(EnsureOutcome::ConfigClosed) => return Ok(StepOutcome::Ended),
                    Ok(EnsureOutcome::Sub(None)) => {
                        if session.is_shutdown() || self.restart_on_config_change() {
                            continue 'sync;
                        }
                        return Err(PluginError::ProviderFailure(format!(
                            "Mosaico channel subscription `{gid}` unavailable"
                        )));
                    }
                    Err(err) => {
                        if session.is_shutdown() || self.restart_on_config_change() {
                            continue 'sync;
                        }
                        return Err(err);
                    }
                };
                raw_channel_subs.push((gid.clone(), ch_sub));
            }

            let wait_targets: Vec<Arc<SyncedSubscription>> = raw_channel_subs
                .iter()
                .map(|(_, sub)| Arc::clone(sub))
                .collect();
            match wait_subs_with_config(&wait_targets, timeout, &mut self.config_gen_rx).await {
                Ok(WaitSyncOutcome::Synced) => {}
                Ok(WaitSyncOutcome::ConfigChanged) => continue 'sync,
                Ok(WaitSyncOutcome::ConfigClosed) => return Ok(StepOutcome::Ended),
                Err(err) => {
                    if session.is_shutdown() || self.restart_on_config_change() {
                        continue 'sync;
                    }
                    return Err(err);
                }
            }

            if session.is_shutdown() || self.restart_on_config_change() {
                continue 'sync;
            }

            let mut channel_subs = BTreeMap::new();
            for (gid, sub) in raw_channel_subs {
                channel_subs.insert(gid, WatchedSub::new(sub));
            }

            self.phase = StreamPhase::Watching(ActiveSessionWatch {
                session,
                sub_change_rx,
                groups_sub: Some(groups_w),
                profiles_sub: Some(profiles_w),
                statuses_sub: statuses_w,
                channel_subs,
                channel_guards,
                tracked_group_ids: resolved_gids,
            });
            return Ok(StepOutcome::Revision(self.bump_rev()));
        }
    }

    async fn reconcile_session_channels(&mut self) -> Result<Option<StepOutcome>, PluginError> {
        let TargetKind::Session(ref handle) = self.target else {
            return Ok(None);
        };
        let handle = handle.clone();
        let StreamPhase::Watching(ref mut watch) = self.phase else {
            return Ok(None);
        };
        let (Ok(groups_raw), Ok(profiles_raw), Ok(statuses_raw)) = (
            watch.session.query_cached_groups(),
            watch.session.query_cached_profiles(),
            watch.session.query_cached_statuses(),
        ) else {
            return Ok(None);
        };
        let channels = resolve_channel_paths(&groups_raw);
        let profiles = decode_profiles_map(profiles_raw);
        let statuses = decode_statuses_map(statuses_raw);
        let sessions = build_live_session_records(&self.opts, statuses, &profiles, &channels);
        let Some(found) = sessions
            .into_iter()
            .find(|s| s.dto.handle.eq_ignore_ascii_case(&handle))
        else {
            return Ok(None);
        };
        let new_gids: BTreeSet<String> = found.group_ids.into_iter().collect();
        watch.tracked_group_ids.retain(|gid| new_gids.contains(gid));
        watch.channel_subs.retain(|gid, _| new_gids.contains(gid));
        watch.channel_guards.retain(|gid, _| new_gids.contains(gid));

        let added: Vec<String> = new_gids
            .into_iter()
            .filter(|gid| !watch.tracked_group_ids.contains(gid))
            .collect();
        for gid in added {
            watch
                .channel_guards
                .insert(gid.clone(), watch.session.acquire_channel_stream(&gid));
            watch.tracked_group_ids.insert(gid.clone());
            // Do not clear backoff after initial load; RelaySession owns reconnect backoff.
            match ensure_channel_with_config(
                &self.client,
                &watch.session,
                &gid,
                &mut self.config_gen_rx,
            )
            .await
            {
                Ok(EnsureOutcome::Sub(Some(sub))) => {
                    watch.channel_subs.insert(gid, WatchedSub::new(sub));
                }
                Ok(EnsureOutcome::Sub(None)) | Err(_) => {
                    if watch.session.is_shutdown()
                        || self.config_gen_rx.has_changed().unwrap_or(false)
                    {
                        let _ = self.config_gen_rx.borrow_and_update();
                        self.phase = StreamPhase::NeedsInitialSync {
                            clear_backoff: false,
                        };
                        return Ok(Some(StepOutcome::Restart));
                    }
                }
                Ok(EnsureOutcome::ConfigChanged) => {
                    self.phase = StreamPhase::NeedsInitialSync {
                        clear_backoff: false,
                    };
                    return Ok(Some(StepOutcome::Restart));
                }
                Ok(EnsureOutcome::ConfigClosed) => return Ok(Some(StepOutcome::Ended)),
            }
        }
        Ok(None)
    }

    async fn wait_next_change(&mut self) -> Result<StepOutcome, PluginError> {
        let wake = {
            let StreamPhase::Watching(ref mut watch) = self.phase else {
                return Ok(StepOutcome::Restart);
            };
            let ActiveSessionWatch {
                sub_change_rx,
                groups_sub,
                profiles_sub,
                statuses_sub,
                channel_subs,
                ..
            } = watch;
            tokio::select! {
                res = self.config_gen_rx.changed() => SelectWake::Config(res),
                res = sub_change_rx.changed() => SelectWake::SubChange(res),
                source = wait_any_watched_sub(groups_sub, profiles_sub, statuses_sub, channel_subs) => {
                    SelectWake::Data(source)
                }
            }
        };

        match wake {
            SelectWake::Config(Ok(())) => {
                self.phase = StreamPhase::NeedsInitialSync {
                    clear_backoff: false,
                };
                Ok(StepOutcome::Restart)
            }
            SelectWake::Config(Err(_)) => Ok(StepOutcome::Ended),
            SelectWake::SubChange(Err(_)) => {
                self.phase = StreamPhase::NeedsInitialSync {
                    clear_backoff: false,
                };
                Ok(StepOutcome::Restart)
            }
            SelectWake::SubChange(Ok(())) => {
                let (is_shutdown, replaced) = {
                    let StreamPhase::Watching(ref mut watch) = self.phase else {
                        return Ok(StepOutcome::Restart);
                    };
                    if watch.session.is_shutdown() {
                        (true, false)
                    } else {
                        (false, reconcile_sub_slots(watch))
                    }
                };
                if is_shutdown {
                    self.phase = StreamPhase::NeedsInitialSync {
                        clear_backoff: false,
                    };
                    return Ok(StepOutcome::Restart);
                }
                if let Some(outcome) = self.reconcile_session_channels().await? {
                    return Ok(outcome);
                }
                if replaced {
                    Ok(StepOutcome::Revision(self.bump_rev()))
                } else {
                    Ok(StepOutcome::Restart)
                }
            }
            SelectWake::Data(WatchedWake::Closed) => {
                let replaced = match &mut self.phase {
                    StreamPhase::Watching(watch) => reconcile_sub_slots(watch),
                    StreamPhase::NeedsInitialSync { .. } => return Ok(StepOutcome::Restart),
                };
                if replaced {
                    Ok(StepOutcome::Revision(self.bump_rev()))
                } else {
                    Ok(StepOutcome::Restart)
                }
            }
            SelectWake::Data(WatchedWake::Statuses | WatchedWake::Profiles) => {
                if let Some(outcome) = self.reconcile_session_channels().await? {
                    return Ok(outcome);
                }
                Ok(StepOutcome::Revision(self.bump_rev()))
            }
            SelectWake::Data(WatchedWake::Groups | WatchedWake::Channel) => {
                Ok(StepOutcome::Revision(self.bump_rev()))
            }
        }
    }

    async fn poll_next(&mut self) -> Result<Option<u64>, PluginError> {
        loop {
            let outcome = match &mut self.phase {
                StreamPhase::NeedsInitialSync { clear_backoff } => {
                    let clear = std::mem::take(clear_backoff);
                    self.run_initial_sync(clear).await?
                }
                StreamPhase::Watching(_) => self.wait_next_change().await?,
            };
            match outcome {
                StepOutcome::Revision(rev) => return Ok(Some(rev)),
                StepOutcome::Restart => continue,
                StepOutcome::Ended => return Ok(None),
            }
        }
    }
}

impl PluginRevisionStream for TargetConversationStream {
    fn initial_revision(&mut self) -> Result<Option<u64>, PluginError> {
        Ok(None)
    }

    fn next_revision<'a>(
        &'a mut self,
    ) -> Pin<Box<dyn Future<Output = Result<Option<u64>, PluginError>> + Send + 'a>> {
        Box::pin(async move { self.poll_next().await })
    }
}

impl MosaicoPathProvider {
    pub(super) fn direct_channel_options(relay: Option<&str>) -> MosaicoMountOptions {
        MosaicoMountOptions {
            relay: relay.map(str::to_string),
            ..MosaicoMountOptions::default()
        }
    }

    pub fn read_direct_channel(
        &self,
        channel: &str,
        relay: Option<&str>,
    ) -> Result<(MosaicoChannelPayloadDto, String), PluginError> {
        let target = MosaicoResourcePath::direct_channel(channel)?;
        let ch = target
            .channel()
            .ok_or_else(|| PluginError::InvalidAction("A channel name is required.".into()))?;
        self.read_channel_dto(&Self::direct_channel_options(relay), ch)
    }

    /// Incremental channel delta returning only messages with `created_at >= since_created_at`
    /// alongside updated `online_agents`, avoiding full-history re-serialization on stream ticks.
    pub fn read_direct_channel_delta(
        &self,
        channel: &str,
        relay: Option<&str>,
        since_created_at: u64,
    ) -> Result<(MosaicoChannelPayloadDto, String), PluginError> {
        let (mut dto, cursor) = self.read_direct_channel(channel, relay)?;
        if since_created_at > 0 {
            dto.messages
                .retain(|msg| msg.created_at >= since_created_at);
        }
        Ok((dto, cursor))
    }

    pub fn open_direct_channel_stream(
        &self,
        channel: &str,
        relay: Option<&str>,
    ) -> Result<Box<dyn PluginRevisionStream>, PluginError> {
        let target = MosaicoResourcePath::direct_channel(channel)?;
        self.open_target_stream(&Self::direct_channel_options(relay), target)
    }

    pub(super) fn open_target_stream(
        &self,
        opts: &MosaicoMountOptions,
        destination: MosaicoResourcePath<'_>,
    ) -> Result<Box<dyn PluginRevisionStream>, PluginError> {
        if matches!(destination, MosaicoResourcePath::Root) {
            let rx = self.client.subscribe_roster();
            return Ok(Box::new(RosterVirtualStream { rx }));
        }
        let (target, effective_opts) = match destination {
            MosaicoResourcePath::Channel(channel) => {
                (TargetKind::Channel(channel.to_string()), opts.clone())
            }
            MosaicoResourcePath::Session(handle) => (
                TargetKind::Session(handle.to_string()),
                opts.including_stopped_sessions(),
            ),
            MosaicoResourcePath::Root
            | MosaicoResourcePath::ChannelIndex
            | MosaicoResourcePath::SessionIndex
            | MosaicoResourcePath::Unknown(_) => {
                return Err(PluginError::NotFound(format!(
                    "unsupported virtual stream: {}",
                    destination.rel_path()
                )));
            }
        };
        let config_gen_rx = self.client.config_gen_subscribe();
        Ok(Box::new(TargetConversationStream {
            client: Arc::clone(&self.client),
            opts: effective_opts,
            target,
            config_gen_rx,
            next_rev: 0,
            phase: StreamPhase::NeedsInitialSync {
                clear_backoff: true,
            },
        }))
    }

    pub(super) fn find_session_conversation(
        &self,
        handle: &str,
        opts: &MosaicoMountOptions,
        profiles: &HashMap<PublicKey, DecodedProfile>,
        channels: &[ResolvedChannel],
    ) -> Result<LiveSessionRecord, PluginError> {
        self.load_sessions(opts, profiles, channels)?
            .into_iter()
            .find(|session| session.dto.handle.eq_ignore_ascii_case(handle))
            .ok_or_else(|| PluginError::NotFound(format!("session @{handle}")))
    }

    pub(super) fn channel_group_id(
        &self,
        target: &str,
        channels: &[ResolvedChannel],
    ) -> Result<String, PluginError> {
        self.resolve_group_id(target, channels)
            .ok_or_else(|| PluginError::NotFound(format!("channel {}", ensure_hash_prefix(target))))
    }

    pub(super) fn read_channel_dto(
        &self,
        opts: &MosaicoMountOptions,
        target: &str,
    ) -> Result<(MosaicoChannelPayloadDto, String), PluginError> {
        let channels = self.load_channels(opts)?;
        let profiles = self.load_profiles(opts)?;
        let group_id = self.channel_group_id(target, &channels)?;
        let channel_definition = channels.iter().find(|c| c.group_id == group_id);
        let about = channel_definition
            .map(|c| c.about.clone())
            .unwrap_or_default();
        let channel_display = channel_definition
            .map(|c| c.display_path.clone())
            .unwrap_or_else(|| "Mosaico Channel".to_string());
        let (messages, raw_cursor) =
            self.fetch_channel_message_dtos(opts, &group_id, CHAT_BACKFILL_LIMIT, &profiles)?;
        let online_agents = self.load_online_agents_cached(opts, &group_id, &profiles, &channels);
        let cursor_token = raw_cursor.format_token();
        let dto = MosaicoChannelPayloadDto {
            channel: channel_display,
            about,
            online_agents,
            messages,
        };
        Ok((dto, cursor_token))
    }

    pub(super) fn read_channel(
        &self,
        opts: &MosaicoMountOptions,
        target: &str,
    ) -> Result<ArtifactPayload, PluginError> {
        let (dto, cursor_token) = self.read_channel_dto(opts, target)?;
        let bytes =
            serde_json::to_vec(&dto).map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        Ok(ArtifactPayload {
            resource_kind: "mosaico.channel".to_string(),
            content_type: "application/json".to_string(),
            bytes,
            cursor: Some(cursor_token),
            capabilities: NodeCapabilities {
                readable: true,
                streamable: true,
                writable: true,
            },
        })
    }
}
