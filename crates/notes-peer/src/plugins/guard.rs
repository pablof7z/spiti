//! Shared panic-containment boundary for compiled in-process Rust plugins.
//!
//! Compiled plugins share Spiti+'s process. Every host dispatch into a
//! `SpitiRustPlugin`, `PathProvider`, or `PluginHookSubscriber` routes through
//! this module so an unwinding panic becomes a structured `PluginError` instead
//! of crashing the app or daemon.

use std::any::Any;
use std::future::Future;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::pin::Pin;
use std::sync::Arc;

use futures_util::FutureExt;
use spiti_plugin_api::{
    ArtifactPayload, PathProvider, PluginError, PluginHookContext, PluginHookSubscriber,
    PluginRevisionStream, ProviderAction, ProviderActionResult, ProviderContext, VirtualNode,
    VirtualPage,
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

/// Panic-isolating, fused wrapper around any compiled `PluginRevisionStream`.
///
/// Catches unwinding panics in `initial_revision()`, inner `next_revision()` future
/// construction, and polling `next_revision()`, mapping them to `PluginError::ProviderFailure`
/// and fusing the stream after any panic, `Err`, or `Ok(None)`.
pub struct GuardedPluginRevisionStream {
    plugin_id: &'static str,
    inner: Box<dyn PluginRevisionStream>,
    fused: bool,
}

impl GuardedPluginRevisionStream {
    pub fn new(plugin_id: &'static str, inner: Box<dyn PluginRevisionStream>) -> Self {
        Self {
            plugin_id,
            inner,
            fused: false,
        }
    }
}

impl PluginRevisionStream for GuardedPluginRevisionStream {
    fn initial_revision(&mut self) -> Result<Option<u64>, PluginError> {
        if self.fused {
            return Ok(None);
        }
        let result = call_plugin(self.plugin_id, "plugin_stream.initial_revision", || {
            self.inner.initial_revision()
        });
        if result.is_err() {
            self.fused = true;
        }
        result
    }

    fn next_revision<'a>(
        &'a mut self,
    ) -> Pin<Box<dyn Future<Output = Result<Option<u64>, PluginError>> + Send + 'a>> {
        let plugin_id = self.plugin_id;
        let fused = &mut self.fused;
        let inner = &mut self.inner;
        Box::pin(async move {
            if *fused {
                return Ok(None);
            }
            match AssertUnwindSafe(async move { inner.next_revision().await })
                .catch_unwind()
                .await
            {
                Ok(Ok(Some(rev))) => Ok(Some(rev)),
                Ok(Ok(None)) => {
                    *fused = true;
                    Ok(None)
                }
                Ok(Err(err)) => {
                    *fused = true;
                    Err(err)
                }
                Err(payload) => {
                    *fused = true;
                    let reason = format_panic_payload(payload.as_ref());
                    Err(PluginError::ProviderFailure(format!(
                        "plugin `{plugin_id}` panicked in plugin_stream.next_revision: {reason}"
                    )))
                }
            }
        })
    }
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

    fn open_stream(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
    ) -> Result<Box<dyn PluginRevisionStream>, PluginError> {
        let stream = call_plugin(self.plugin_id, "path_provider.open_stream", || {
            self.inner.open_stream(ctx, rel_path)
        })?;
        Ok(Box::new(GuardedPluginRevisionStream::new(
            self.plugin_id,
            stream,
        )))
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
