//! Shared panic-containment boundary for compiled in-process Rust plugins.
//!
//! Compiled plugins share Spiti+'s process. Every host dispatch into a
//! `SpitiRustPlugin`, `PathProvider`, or `PluginHookSubscriber` routes through
//! this module so an unwinding panic becomes a structured `PluginError` instead
//! of crashing the app or daemon.

use std::any::Any;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::Arc;
use std::time::Duration;

use spiti_plugin_api::{
    ArtifactPayload, PathProvider, PluginError, PluginHookContext, PluginHookSubscriber,
    ProviderAction, ProviderActionResult, ProviderContext, ProviderDelta, VirtualNode, VirtualPage,
};

/// Extracts a human-readable message from a caught unwind payload.
pub fn format_panic_payload(payload: &(dyn Any + Send)) -> String {
    if let Some(s) = payload.downcast_ref::<&str>() {
        (*s).to_string()
    } else if let Some(s) = payload.downcast_ref::<String>() {
        s.clone()
    } else {
        "non-string panic payload".to_string()
    }
}

/// Runs a fallible plugin operation inside `catch_unwind`, converting any
/// unwinding panic into `PluginError::ProviderFailure`.
pub fn call_plugin<T, F>(plugin_id: &str, op: &str, f: F) -> Result<T, PluginError>
where
    F: FnOnce() -> Result<T, PluginError>,
{
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(result) => result,
        Err(payload) => {
            let reason = format_panic_payload(payload.as_ref());
            Err(PluginError::ProviderFailure(format!(
                "plugin `{plugin_id}` panicked in {op}: {reason}"
            )))
        }
    }
}

/// Runs an infallible plugin query/lookup inside `catch_unwind`, converting any
/// unwinding panic into `PluginError::ProviderFailure`.
pub fn call_plugin_infallible<T, F>(plugin_id: &str, op: &str, f: F) -> Result<T, PluginError>
where
    F: FnOnce() -> T,
{
    call_plugin(plugin_id, op, || Ok(f()))
}

/// Panic-isolating wrapper around any compiled `PathProvider`.
pub struct GuardedPathProvider {
    plugin_id: &'static str,
    inner: Arc<dyn PathProvider>,
}

impl GuardedPathProvider {
    pub fn new(plugin_id: &'static str, inner: Arc<dyn PathProvider>) -> Self {
        Self { plugin_id, inner }
    }
}

impl PathProvider for GuardedPathProvider {
    fn provider_id(&self) -> &'static str {
        call_plugin_infallible(self.plugin_id, "path_provider.provider_id", || {
            self.inner.provider_id()
        })
        .unwrap_or(self.plugin_id)
    }

    fn list_children(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
        cursor: Option<&str>,
        limit: usize,
    ) -> Result<VirtualPage, PluginError> {
        call_plugin(self.plugin_id, "path_provider.list_children", || {
            self.inner.list_children(ctx, rel_path, cursor, limit)
        })
    }

    fn stat(&self, ctx: &ProviderContext, rel_path: &str) -> Result<VirtualNode, PluginError> {
        call_plugin(self.plugin_id, "path_provider.stat", || {
            self.inner.stat(ctx, rel_path)
        })
    }

    fn read(&self, ctx: &ProviderContext, rel_path: &str) -> Result<ArtifactPayload, PluginError> {
        call_plugin(self.plugin_id, "path_provider.read", || {
            self.inner.read(ctx, rel_path)
        })
    }

    fn poll_delta(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
        since_cursor: Option<&str>,
        timeout: Duration,
    ) -> Result<Option<ProviderDelta>, PluginError> {
        call_plugin(self.plugin_id, "path_provider.poll_delta", || {
            self.inner.poll_delta(ctx, rel_path, since_cursor, timeout)
        })
    }

    fn invoke(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
        action: ProviderAction,
    ) -> Result<ProviderActionResult, PluginError> {
        call_plugin(self.plugin_id, "path_provider.invoke", || {
            self.inner.invoke(ctx, rel_path, action)
        })
    }
}

/// Panic-isolating wrapper around any compiled `PluginHookSubscriber`.
pub struct GuardedHookSubscriber {
    plugin_id: &'static str,
    inner: Arc<dyn PluginHookSubscriber>,
}

impl GuardedHookSubscriber {
    pub fn new(plugin_id: &'static str, inner: Arc<dyn PluginHookSubscriber>) -> Self {
        Self { plugin_id, inner }
    }
}

impl PluginHookSubscriber for GuardedHookSubscriber {
    fn subscriber_id(&self) -> &'static str {
        call_plugin_infallible(self.plugin_id, "hook_subscriber.subscriber_id", || {
            self.inner.subscriber_id()
        })
        .unwrap_or(self.plugin_id)
    }

    fn on_note_event(&self, ctx: &PluginHookContext) -> Result<(), PluginError> {
        call_plugin(self.plugin_id, "hook_subscriber.on_note_event", || {
            self.inner.on_note_event(ctx)
        })
    }
}
