//! Synthetic test plugin (`echo-test`) used to verify `054-plugin-architecture`
//! end-to-end without any external service dependency.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use spiti_plugin_api::{
    ArtifactPayload, DeltaKind, NodeCapabilities, PathProvider, PluginCapabilities,
    PluginDescriptor, PluginError, PluginHookContext, PluginHookSubscriber, ProviderAction,
    ProviderActionResult, ProviderContext, ProviderDelta, SpitiRustPlugin, StatusTone, VirtualNode,
    VirtualPage,
};

#[derive(Default)]
pub struct EchoTestPlugin {
    messages: Arc<Mutex<Vec<String>>>,
    hook_events: Arc<Mutex<Vec<String>>>,
}

impl EchoTestPlugin {
    pub fn new() -> Self {
        Self {
            messages: Arc::new(Mutex::new(vec!["hello from echo-test".to_string()])),
            hook_events: Arc::new(Mutex::new(Vec::new())),
        }
    }

    pub fn recorded_hook_events(&self) -> Vec<String> {
        self.hook_events.lock().unwrap().clone()
    }
}

impl SpitiRustPlugin for EchoTestPlugin {
    fn descriptor(&self) -> PluginDescriptor {
        PluginDescriptor {
            id: "echo-test",
            display_name: "Echo Test",
            capabilities: PluginCapabilities {
                provides_paths: true,
                supports_write_back: true,
                provides_hooks: true,
                provides_note_actions: false,
            },
        }
    }

    fn path_provider(&self) -> Option<Arc<dyn PathProvider>> {
        Some(Arc::new(EchoPathProvider {
            messages: Arc::clone(&self.messages),
        }))
    }

    fn hook_subscriber(&self) -> Option<Arc<dyn PluginHookSubscriber>> {
        Some(Arc::new(EchoHookSubscriber {
            events: Arc::clone(&self.hook_events),
        }))
    }
}

struct EchoPathProvider {
    messages: Arc<Mutex<Vec<String>>>,
}

impl PathProvider for EchoPathProvider {
    fn provider_id(&self) -> &'static str {
        "echo-test"
    }

    fn list_children(
        &self,
        _ctx: &ProviderContext,
        rel_path: &str,
        cursor: Option<&str>,
        limit: usize,
    ) -> Result<VirtualPage, PluginError> {
        if !rel_path.is_empty() {
            return Ok(VirtualPage {
                nodes: Vec::new(),
                next_cursor: None,
            });
        }
        let all = vec![
            VirtualNode {
                rel_path: "item-1".to_string(),
                title: "Echo Item 1".to_string(),
                resource_kind: "echo.item".to_string(),
                is_container: false,
                icon: Some("waveform".to_string()),
                badge_text: Some("live".to_string()),
                status_tone: Some(StatusTone::Active),
            },
            VirtualNode {
                rel_path: "item-2".to_string(),
                title: "Echo Item 2".to_string(),
                resource_kind: "echo.item".to_string(),
                is_container: false,
                icon: Some("waveform".to_string()),
                badge_text: None,
                status_tone: Some(StatusTone::Neutral),
            },
        ];
        let offset = cursor
            .and_then(|c| c.parse::<usize>().ok())
            .unwrap_or(0)
            .min(all.len());
        let page_size = limit.clamp(1, 200);
        let end = (offset + page_size).min(all.len());
        let next_cursor = (end < all.len()).then(|| end.to_string());
        Ok(VirtualPage {
            nodes: all[offset..end].to_vec(),
            next_cursor,
        })
    }

    fn stat(&self, _ctx: &ProviderContext, rel_path: &str) -> Result<VirtualNode, PluginError> {
        match rel_path {
            "" => Ok(VirtualNode {
                rel_path: String::new(),
                title: "Echo Test".to_string(),
                resource_kind: "echo.root".to_string(),
                is_container: true,
                icon: Some("waveform".to_string()),
                badge_text: None,
                status_tone: None,
            }),
            "item-1" | "item-2" => Ok(VirtualNode {
                rel_path: rel_path.to_string(),
                title: format!("Echo {rel_path}"),
                resource_kind: "echo.item".to_string(),
                is_container: false,
                icon: Some("waveform".to_string()),
                badge_text: None,
                status_tone: Some(StatusTone::Active),
            }),
            _ => Err(PluginError::NotFound(rel_path.to_string())),
        }
    }

    fn read(&self, ctx: &ProviderContext, rel_path: &str) -> Result<ArtifactPayload, PluginError> {
        let msgs = self.messages.lock().unwrap().clone();
        let body = serde_json::json!({
            "rel_path": rel_path,
            "mount_id": ctx.mount_id,
            "messages": msgs,
        });
        Ok(ArtifactPayload {
            resource_kind: if rel_path.is_empty() {
                "echo.root".to_string()
            } else {
                "echo.item".to_string()
            },
            content_type: "application/json".to_string(),
            bytes: body.to_string().into_bytes(),
            cursor: Some(msgs.len().to_string()),
            capabilities: NodeCapabilities {
                readable: true,
                streamable: true,
                writable: true,
            },
        })
    }

    fn poll_delta(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
        since_cursor: Option<&str>,
        _timeout: Duration,
    ) -> Result<Option<ProviderDelta>, PluginError> {
        let count = self.messages.lock().unwrap().len().to_string();
        if since_cursor == Some(count.as_str()) {
            return Ok(None);
        }
        let payload = self.read(ctx, rel_path)?;
        Ok(Some(ProviderDelta {
            cursor: count,
            kind: DeltaKind::Refresh,
            payload: Some(payload),
        }))
    }

    fn invoke(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
        action: ProviderAction,
    ) -> Result<ProviderActionResult, PluginError> {
        if action.action_id != "echo" {
            return Err(PluginError::InvalidAction(action.action_id));
        }
        let parsed: serde_json::Value = serde_json::from_str(&action.payload_json)
            .map_err(|e| PluginError::InvalidAction(e.to_string()))?;
        let text = parsed
            .get("message")
            .and_then(|v| v.as_str())
            .ok_or_else(|| PluginError::InvalidAction("missing message".to_string()))?;
        self.messages.lock().unwrap().push(text.to_string());
        let updated = self.read(ctx, rel_path)?;
        Ok(ProviderActionResult {
            ok: true,
            message: Some("echoed".to_string()),
            updated_payload: Some(updated),
        })
    }
}

struct EchoHookSubscriber {
    events: Arc<Mutex<Vec<String>>>,
}

impl PluginHookSubscriber for EchoHookSubscriber {
    fn subscriber_id(&self) -> &'static str {
        "echo-test"
    }

    fn on_note_event(&self, ctx: &PluginHookContext) -> Result<(), PluginError> {
        self.events
            .lock()
            .unwrap()
            .push(format!("{}:{}", ctx.event, ctx.logical_path));
        Ok(())
    }
}
