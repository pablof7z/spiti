//! Shared UniFFI push-callback subscription primitive (`RevisionObserver` + `StreamSubscription`).
//!
//! Replaces `wait_*` async long-polling across sync, presence, and plugin streams.
//! Only the spawned Tokio task owns `Arc<dyn RevisionObserver>`, so calling
//! `StreamSubscription::cancel()` (or dropping the handle) aborts the task at its
//! next `.await` point and drops the foreign observer without cross-language retain cycles.

use std::sync::Arc;
use tokio::sync::watch;

/// Terminal reason delivered once when a push stream ends without caller cancellation.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum StreamCloseReason {
    /// Stream reached normal end-of-stream (e.g. sender dropped).
    Ended,
    /// Target resource was confirmed missing.
    NotFound { detail: String },
    /// Stream terminated due to a fatal configuration, provider, or panic error.
    Failed { detail: String },
}

/// Foreign observer implemented by Swift (`AsyncThrowingStream`) and Kotlin (`callbackFlow`).
///
/// Implementations must be non-blocking (yield into a local stream buffer only)
/// and must never capture `LocalNotes` or ViewModels strongly.
#[uniffi::export(with_foreign)]
pub trait RevisionObserver: Send + Sync {
    fn on_revision(&self, revision: u64);
    fn on_closed(&self, reason: StreamCloseReason);
}

/// RAII cancellation handle for a background UniFFI revision stream.
#[derive(uniffi::Object)]
pub struct StreamSubscription {
    abort_handle: tokio::task::AbortHandle,
}

impl StreamSubscription {
    pub(crate) fn from_abort_handle(abort_handle: tokio::task::AbortHandle) -> Arc<Self> {
        Arc::new(Self { abort_handle })
    }
}

#[uniffi::export]
impl StreamSubscription {
    /// Cancels the underlying Rust stream task at its next `.await` point.
    /// Idempotent and safe to call from any thread.
    pub fn cancel(&self) {
        self.abort_handle.abort();
    }
}

impl Drop for StreamSubscription {
    fn drop(&mut self) {
        self.abort_handle.abort();
    }
}

/// Spawns a Tokio task that observes a `tokio::sync::watch::Receiver<T>` and pushes
/// monotonic revisions to `observer` strictly off-lock.
///
/// Emits the initial revision immediately upon task startup, then emits on every
/// subsequent watch change (coalescing intermediate bursts automatically).
pub(crate) fn spawn_watch_subscription<T, F>(
    mut rx: watch::Receiver<T>,
    extract_rev: F,
    observer: Arc<dyn RevisionObserver>,
) -> Arc<StreamSubscription>
where
    T: Send + Sync + 'static,
    F: Fn(&T) -> u64 + Send + 'static,
{
    let handle = tokio::spawn(async move {
        let initial = {
            let value = rx.borrow_and_update();
            extract_rev(&value)
        };
        observer.on_revision(initial);

        while rx.changed().await.is_ok() {
            let rev = {
                let value = rx.borrow_and_update();
                extract_rev(&value)
            };
            observer.on_revision(rev);
        }

        observer.on_closed(StreamCloseReason::Ended);
    });
    StreamSubscription::from_abort_handle(handle.abort_handle())
}

fn map_plugin_error(err: spiti_extension_core::ExtensionError) -> StreamCloseReason {
    match err {
        spiti_extension_core::ExtensionError::NotFound(detail) => {
            StreamCloseReason::NotFound { detail }
        }
        other => StreamCloseReason::Failed {
            detail: other.to_string(),
        },
    }
}

/// Spawns a Tokio task that drives a compiled `RevisionStream`
/// and forwards revisions and terminal close reasons to `observer`.
pub(crate) fn spawn_plugin_stream_subscription(
    mut stream: Box<dyn spiti_extension_core::RevisionStream>,
    observer: Arc<dyn RevisionObserver>,
) -> Arc<StreamSubscription> {
    let handle = tokio::spawn(async move {
        match stream.initial_revision() {
            Ok(Some(rev)) => observer.on_revision(rev),
            Ok(None) => {}
            Err(err) => {
                observer.on_closed(map_plugin_error(err));
                return;
            }
        }

        loop {
            match stream.next_revision().await {
                Ok(Some(rev)) => observer.on_revision(rev),
                Ok(None) => {
                    observer.on_closed(StreamCloseReason::Ended);
                    break;
                }
                Err(err) => {
                    observer.on_closed(map_plugin_error(err));
                    break;
                }
            }
        }
    });
    StreamSubscription::from_abort_handle(handle.abort_handle())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;
    use std::sync::atomic::{AtomicBool, Ordering};
    use tokio::sync::Notify;

    struct RecordingObserver {
        revisions: Mutex<Vec<u64>>,
        closed: Mutex<Option<StreamCloseReason>>,
        notified: Notify,
        dropped: Arc<AtomicBool>,
    }

    impl Drop for RecordingObserver {
        fn drop(&mut self) {
            self.dropped.store(true, Ordering::Release);
            self.notified.notify_waiters();
        }
    }

    impl RevisionObserver for RecordingObserver {
        fn on_revision(&self, revision: u64) {
            self.revisions.lock().unwrap().push(revision);
            self.notified.notify_waiters();
        }

        fn on_closed(&self, reason: StreamCloseReason) {
            *self.closed.lock().unwrap() = Some(reason);
            self.notified.notify_waiters();
        }
    }

    #[tokio::test]
    async fn watch_subscription_emits_initial_coalesces_bursts_and_drops_observer_on_cancel() {
        let (tx, rx) = watch::channel(10u64);
        let dropped = Arc::new(AtomicBool::new(false));
        let obs = Arc::new(RecordingObserver {
            revisions: Mutex::new(Vec::new()),
            closed: Mutex::new(None),
            notified: Notify::new(),
            dropped: Arc::clone(&dropped),
        });

        let sub =
            spawn_watch_subscription(rx, |v| *v, Arc::clone(&obs) as Arc<dyn RevisionObserver>);

        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            while obs.revisions.lock().unwrap().is_empty() {
                obs.notified.notified().await;
            }
        })
        .await
        .expect("initial revision should arrive");
        assert_eq!(*obs.revisions.lock().unwrap(), vec![10]);

        for rev in 11..=500 {
            tx.send_replace(rev);
        }
        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            while obs.revisions.lock().unwrap().last().copied() != Some(500) {
                obs.notified.notified().await;
            }
        })
        .await
        .expect("final coalesced revision should arrive");
        assert!(obs.revisions.lock().unwrap().len() < 50);

        let weak_obs = Arc::downgrade(&obs);
        drop(obs);
        assert!(
            weak_obs.upgrade().is_some(),
            "task should still hold observer"
        );

        sub.cancel();
        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            while !dropped.load(Ordering::Acquire) {
                tokio::task::yield_now().await;
            }
        })
        .await
        .expect("cancel should abort task and drop observer");
        assert!(weak_obs.upgrade().is_none());
    }

    #[tokio::test]
    async fn watch_subscription_emits_ended_when_sender_drops() {
        let (tx, rx) = watch::channel(1u64);
        let dropped = Arc::new(AtomicBool::new(false));
        let obs = Arc::new(RecordingObserver {
            revisions: Mutex::new(Vec::new()),
            closed: Mutex::new(None),
            notified: Notify::new(),
            dropped,
        });

        let _sub =
            spawn_watch_subscription(rx, |v| *v, Arc::clone(&obs) as Arc<dyn RevisionObserver>);

        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            while obs.revisions.lock().unwrap().is_empty() {
                obs.notified.notified().await;
            }
        })
        .await
        .expect("initial revision");

        drop(tx);
        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            while obs.closed.lock().unwrap().is_none() {
                obs.notified.notified().await;
            }
        })
        .await
        .expect("on_closed should fire on sender drop");
        assert_eq!(*obs.closed.lock().unwrap(), Some(StreamCloseReason::Ended));
    }
}
