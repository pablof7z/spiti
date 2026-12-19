//! Compiled `Pad for Spiti+` Rust plugin (`spiti-plugin-pad`).
//!
//! Stores KISS anchored comment threads inside each note's sibling `plugin/<note_uuid>`
//! room via `spiti_plugin_api::PluginNoteStore` (zero dependency on `notes-peer` or `LoroDoc`).

use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use spiti_plugin_api::{
    CommandExecutionMode, CommandScope, PluginActionDescriptor, PluginCapabilities,
    PluginDescriptor, PluginError, PluginNoteActionContext, PluginNoteActionResult,
    PluginNoteStore, ResolvedTextAnchor, SpitiRustPlugin, TextAnchor,
};
use uuid::Uuid;

pub const PAD_PLUGIN_ID: &str = "pad";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ThreadStatus {
    Open,
    Resolved,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PadMessage {
    pub id: String,
    pub role: String,
    pub author: String,
    pub body: String,
    pub at_ms: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PadThread {
    pub id: String,
    pub anchor: TextAnchor,
    pub status: ThreadStatus,
    pub created_at_ms: i64,
    pub messages: Vec<PadMessage>,
}

impl PadThread {
    pub fn needs_reply(&self) -> bool {
        if self.status != ThreadStatus::Open {
            return false;
        }
        self.messages
            .last()
            .is_some_and(|msg| msg.role.eq_ignore_ascii_case("human"))
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PadResolvedThread {
    pub id: String,
    pub status: ThreadStatus,
    pub needs_reply: bool,
    pub created_at_ms: i64,
    pub anchor: TextAnchor,
    pub resolved_anchor: ResolvedTextAnchor,
    pub messages: Vec<PadMessage>,
}

#[derive(Debug, Default)]
pub struct PadPlugin;

impl PadPlugin {
    pub fn new() -> Self {
        Self
    }
}

impl SpitiRustPlugin for PadPlugin {
    fn descriptor(&self) -> PluginDescriptor {
        PluginDescriptor {
            id: PAD_PLUGIN_ID,
            display_name: "Pad",
            capabilities: PluginCapabilities {
                provides_paths: false,
                supports_write_back: true,
                provides_hooks: false,
                provides_note_actions: true,
            },
        }
    }

    fn note_action_descriptors(&self) -> Vec<PluginActionDescriptor> {
        vec![
            PluginActionDescriptor {
                action_id: "list".to_string(),
                title: "Pad: List Comment Threads".to_string(),
                description: "List anchored Pad comment threads on a note".to_string(),
                scope: CommandScope::Path,
                execution_mode: CommandExecutionMode::Headless,
                input_schema: serde_json::json!({
                    "type": "object",
                    "required": ["path"],
                    "properties": {
                        "path": { "type": "string", "description": "Logical note path" },
                        "status": { "type": "string", "enum": ["open", "resolved"] },
                        "needs_reply": { "type": "boolean" }
                    }
                }),
                produces_output: true,
            },
            PluginActionDescriptor {
                action_id: "create".to_string(),
                title: "Pad: Create Comment Thread".to_string(),
                description: "Create a new anchored comment thread on a note".to_string(),
                scope: CommandScope::Path,
                execution_mode: CommandExecutionMode::Headless,
                input_schema: serde_json::json!({
                    "type": "object",
                    "required": ["path", "body"],
                    "properties": {
                        "path": { "type": "string", "description": "Logical note path" },
                        "body": { "type": "string", "description": "Initial comment body" },
                        "utf16_start": { "type": "integer", "minimum": 0 },
                        "utf16_end": { "type": "integer", "minimum": 0 }
                    }
                }),
                produces_output: true,
            },
            PluginActionDescriptor {
                action_id: "reply".to_string(),
                title: "Pad: Reply to Comment Thread".to_string(),
                description: "Append a reply message to an existing Pad comment thread".to_string(),
                scope: CommandScope::Path,
                execution_mode: CommandExecutionMode::Headless,
                input_schema: serde_json::json!({
                    "type": "object",
                    "required": ["path", "thread_id", "body"],
                    "properties": {
                        "path": { "type": "string", "description": "Logical note path" },
                        "thread_id": { "type": "string", "description": "Target thread ID" },
                        "body": { "type": "string", "description": "Reply body" }
                    }
                }),
                produces_output: true,
            },
            PluginActionDescriptor {
                action_id: "resolve".to_string(),
                title: "Pad: Resolve Comment Thread".to_string(),
                description: "Mark an open Pad comment thread as resolved".to_string(),
                scope: CommandScope::Path,
                execution_mode: CommandExecutionMode::Headless,
                input_schema: serde_json::json!({
                    "type": "object",
                    "required": ["path", "thread_id"],
                    "properties": {
                        "path": { "type": "string", "description": "Logical note path" },
                        "thread_id": { "type": "string", "description": "Target thread ID" }
                    }
                }),
                produces_output: true,
            },
            PluginActionDescriptor {
                action_id: "reopen".to_string(),
                title: "Pad: Reopen Comment Thread".to_string(),
                description: "Reopen a resolved Pad comment thread".to_string(),
                scope: CommandScope::Path,
                execution_mode: CommandExecutionMode::Headless,
                input_schema: serde_json::json!({
                    "type": "object",
                    "required": ["path", "thread_id"],
                    "properties": {
                        "path": { "type": "string", "description": "Logical note path" },
                        "thread_id": { "type": "string", "description": "Target thread ID" }
                    }
                }),
                produces_output: true,
            },
            PluginActionDescriptor {
                action_id: "delete".to_string(),
                title: "Pad: Delete Comment Thread".to_string(),
                description: "Delete a Pad comment thread from a note".to_string(),
                scope: CommandScope::Path,
                execution_mode: CommandExecutionMode::Headless,
                input_schema: serde_json::json!({
                    "type": "object",
                    "required": ["path", "thread_id"],
                    "properties": {
                        "path": { "type": "string", "description": "Logical note path" },
                        "thread_id": { "type": "string", "description": "Target thread ID" }
                    }
                }),
                produces_output: true,
            },
        ]
    }

    fn invoke_note_action(
        &self,
        ctx: &PluginNoteActionContext,
        store: &dyn PluginNoteStore,
        action_id: &str,
        payload_json: &str,
    ) -> Result<PluginNoteActionResult, PluginError> {
        let payload: serde_json::Value = if payload_json.trim().is_empty() {
            serde_json::json!({})
        } else {
            serde_json::from_str(payload_json).map_err(|e| {
                PluginError::InvalidAction(format!("invalid pad action JSON payload: {e}"))
            })?
        };
        match action_id {
            "list" => handle_list(store, &payload),
            "create" => handle_create(ctx, store, &payload),
            "reply" => handle_reply(ctx, store, &payload),
            "resolve" => handle_set_status(store, &payload, ThreadStatus::Resolved),
            "reopen" => handle_set_status(store, &payload, ThreadStatus::Open),
            "delete" => handle_delete(store, &payload),
            other => Err(PluginError::InvalidAction(format!(
                "unknown pad action '{other}' (expected list, create, reply, resolve, reopen, or delete)"
            ))),
        }
    }
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn load_all_threads(store: &dyn PluginNoteStore) -> Result<Vec<PadThread>, PluginError> {
    let entries = store.read_entries(PAD_PLUGIN_ID)?;
    let mut threads = Vec::with_capacity(entries.len());
    for entry in entries {
        if let Ok(thread) = serde_json::from_str::<PadThread>(&entry.value_json) {
            threads.push(thread);
        }
    }
    threads.sort_by(|a, b| {
        a.created_at_ms
            .cmp(&b.created_at_ms)
            .then_with(|| a.id.cmp(&b.id))
    });
    Ok(threads)
}

fn load_thread(store: &dyn PluginNoteStore, thread_id: &str) -> Result<PadThread, PluginError> {
    let raw = store
        .read_entry(PAD_PLUGIN_ID, thread_id)?
        .ok_or_else(|| PluginError::NotFound(format!("pad thread '{thread_id}' not found")))?;
    serde_json::from_str(&raw)
        .map_err(|e| PluginError::ProviderFailure(format!("corrupt pad thread '{thread_id}': {e}")))
}

fn save_thread(store: &dyn PluginNoteStore, thread: &PadThread) -> Result<(), PluginError> {
    let json = serde_json::to_string(thread)
        .map_err(|e| PluginError::ProviderFailure(format!("serialize pad thread: {e}")))?;
    store.upsert_entry(PAD_PLUGIN_ID, &thread.id, &json)
}

fn resolve_threads(
    store: &dyn PluginNoteStore,
    threads: Vec<PadThread>,
) -> Result<Vec<PadResolvedThread>, PluginError> {
    let anchors: Vec<TextAnchor> = threads.iter().map(|t| t.anchor.clone()).collect();
    let resolved = store.resolve_text_anchors(&anchors)?;
    Ok(threads
        .into_iter()
        .zip(resolved)
        .map(|(t, r)| PadResolvedThread {
            needs_reply: t.needs_reply(),
            id: t.id,
            status: t.status,
            created_at_ms: t.created_at_ms,
            anchor: t.anchor,
            resolved_anchor: r,
            messages: t.messages,
        })
        .collect())
}

fn handle_list(
    store: &dyn PluginNoteStore,
    payload: &serde_json::Value,
) -> Result<PluginNoteActionResult, PluginError> {
    let pending_only = payload
        .get("pending")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);
    let status_filter = payload.get("status").and_then(|v| v.as_str());
    let mut threads = load_all_threads(store)?;
    if pending_only {
        threads.retain(|t| t.needs_reply());
    } else if let Some(filter) = status_filter {
        match filter {
            "open" => threads.retain(|t| t.status == ThreadStatus::Open),
            "resolved" => threads.retain(|t| t.status == ThreadStatus::Resolved),
            "all" => {}
            other => {
                return Err(PluginError::InvalidAction(format!(
                    "invalid status filter '{other}' (expected open, resolved, or all)"
                )));
            }
        }
    }
    let resolved = resolve_threads(store, threads)?;
    let out = serde_json::to_string(&serde_json::json!({ "threads": resolved }))
        .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
    Ok(PluginNoteActionResult {
        ok: true,
        payload_json: out,
    })
}

fn handle_create(
    ctx: &PluginNoteActionContext,
    store: &dyn PluginNoteStore,
    payload: &serde_json::Value,
) -> Result<PluginNoteActionResult, PluginError> {
    let body = payload
        .get("body")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| PluginError::InvalidAction("missing non-empty 'body'".into()))?;
    let utf16_start = payload
        .get("utf16_start")
        .and_then(|v| v.as_u64())
        .unwrap_or(0) as u32;
    let utf16_end = payload
        .get("utf16_end")
        .and_then(|v| v.as_u64())
        .unwrap_or(utf16_start as u64) as u32;

    let anchor = store.create_text_anchor(utf16_start, utf16_end)?;
    let ts = now_ms();
    let thread_id = format!("t-{}", &Uuid::new_v4().simple().to_string()[..8]);
    let msg_id = format!("m-{}", &Uuid::new_v4().simple().to_string()[..8]);
    let thread = PadThread {
        id: thread_id,
        anchor,
        status: ThreadStatus::Open,
        created_at_ms: ts,
        messages: vec![PadMessage {
            id: msg_id,
            role: if ctx.role.is_empty() {
                "human".into()
            } else {
                ctx.role.clone()
            },
            author: if ctx.author.is_empty() {
                "User".into()
            } else {
                ctx.author.clone()
            },
            body: body.to_string(),
            at_ms: ts,
        }],
    };
    save_thread(store, &thread)?;
    let resolved = resolve_threads(store, vec![thread])?;
    let out = serde_json::to_string(&serde_json::json!({ "thread": resolved.into_iter().next() }))
        .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
    Ok(PluginNoteActionResult {
        ok: true,
        payload_json: out,
    })
}

fn handle_reply(
    ctx: &PluginNoteActionContext,
    store: &dyn PluginNoteStore,
    payload: &serde_json::Value,
) -> Result<PluginNoteActionResult, PluginError> {
    let thread_id = payload
        .get("thread_id")
        .and_then(|v| v.as_str())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| PluginError::InvalidAction("missing 'thread_id'".into()))?;
    let body = payload
        .get("body")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| PluginError::InvalidAction("missing non-empty 'body'".into()))?;

    let mut thread = load_thread(store, thread_id)?;
    let ts = now_ms();
    let msg_id = format!("m-{}", &Uuid::new_v4().simple().to_string()[..8]);
    thread.messages.push(PadMessage {
        id: msg_id,
        role: if ctx.role.is_empty() {
            "agent".into()
        } else {
            ctx.role.clone()
        },
        author: if ctx.author.is_empty() {
            "Agent".into()
        } else {
            ctx.author.clone()
        },
        body: body.to_string(),
        at_ms: ts,
    });
    if thread.status == ThreadStatus::Resolved {
        thread.status = ThreadStatus::Open;
    }
    save_thread(store, &thread)?;
    let resolved = resolve_threads(store, vec![thread])?;
    let out = serde_json::to_string(&serde_json::json!({ "thread": resolved.into_iter().next() }))
        .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
    Ok(PluginNoteActionResult {
        ok: true,
        payload_json: out,
    })
}

fn handle_set_status(
    store: &dyn PluginNoteStore,
    payload: &serde_json::Value,
    status: ThreadStatus,
) -> Result<PluginNoteActionResult, PluginError> {
    let thread_id = payload
        .get("thread_id")
        .and_then(|v| v.as_str())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| PluginError::InvalidAction("missing 'thread_id'".into()))?;
    let mut thread = load_thread(store, thread_id)?;
    thread.status = status;
    save_thread(store, &thread)?;
    let resolved = resolve_threads(store, vec![thread])?;
    let out = serde_json::to_string(&serde_json::json!({ "thread": resolved.into_iter().next() }))
        .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
    Ok(PluginNoteActionResult {
        ok: true,
        payload_json: out,
    })
}

fn handle_delete(
    store: &dyn PluginNoteStore,
    payload: &serde_json::Value,
) -> Result<PluginNoteActionResult, PluginError> {
    let thread_id = payload
        .get("thread_id")
        .and_then(|v| v.as_str())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| PluginError::InvalidAction("missing 'thread_id'".into()))?;
    let deleted = store.delete_entry(PAD_PLUGIN_ID, thread_id)?;
    let out = serde_json::to_string(&serde_json::json!({ "deleted": deleted }))
        .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
    Ok(PluginNoteActionResult {
        ok: true,
        payload_json: out,
    })
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;
    use std::sync::Mutex;

    use spiti_plugin_api::{PluginNoteEntry, ResolvedAnchorStatus};

    use super::*;

    struct MemStore {
        entries: Mutex<BTreeMap<String, String>>,
    }

    impl MemStore {
        fn new() -> Self {
            Self {
                entries: Mutex::new(BTreeMap::new()),
            }
        }
    }

    impl PluginNoteStore for MemStore {
        fn note_logical_path(&self) -> &str {
            "/projects/spec"
        }
        fn read_entries(&self, _plugin_id: &str) -> Result<Vec<PluginNoteEntry>, PluginError> {
            Ok(self
                .entries
                .lock()
                .unwrap()
                .iter()
                .map(|(k, v)| PluginNoteEntry {
                    key: k.clone(),
                    value_json: v.clone(),
                })
                .collect())
        }
        fn read_entry(&self, _plugin_id: &str, key: &str) -> Result<Option<String>, PluginError> {
            Ok(self.entries.lock().unwrap().get(key).cloned())
        }
        fn upsert_entry(
            &self,
            _plugin_id: &str,
            key: &str,
            value_json: &str,
        ) -> Result<(), PluginError> {
            self.entries
                .lock()
                .unwrap()
                .insert(key.to_string(), value_json.to_string());
            Ok(())
        }
        fn delete_entry(&self, _plugin_id: &str, key: &str) -> Result<bool, PluginError> {
            Ok(self.entries.lock().unwrap().remove(key).is_some())
        }
        fn create_text_anchor(
            &self,
            utf16_start: u32,
            utf16_end: u32,
        ) -> Result<TextAnchor, PluginError> {
            Ok(TextAnchor {
                start_cursor: vec![1],
                end_cursor: vec![2],
                exact: if utf16_start == utf16_end {
                    String::new()
                } else {
                    "selected".into()
                },
                prefix: String::new(),
                suffix: String::new(),
                hint_utf16_start: utf16_start,
            })
        }
        fn resolve_text_anchors(
            &self,
            anchors: &[TextAnchor],
        ) -> Result<Vec<ResolvedTextAnchor>, PluginError> {
            Ok(anchors
                .iter()
                .map(|a| ResolvedTextAnchor {
                    status: ResolvedAnchorStatus::Resolved,
                    utf16_start: Some(a.hint_utf16_start),
                    utf16_end: Some(a.hint_utf16_start + a.exact.len() as u32),
                    exact: a.exact.clone(),
                })
                .collect())
        }
    }

    #[test]
    fn thread_lifecycle_create_reply_resolve_reopen() {
        let plugin = PadPlugin::new();
        let store = MemStore::new();
        let human = PluginNoteActionContext {
            group_id: "g1".into(),
            logical_path: "/projects/spec".into(),
            author: "Pablo".into(),
            role: "human".into(),
        };
        let agent = PluginNoteActionContext {
            group_id: "g1".into(),
            logical_path: "/projects/spec".into(),
            author: "shore-agy".into(),
            role: "agent".into(),
        };

        let created = plugin
            .invoke_note_action(
                &human,
                &store,
                "create",
                r#"{"body":"Clarify this","utf16_start":10,"utf16_end":18}"#,
            )
            .unwrap();
        let v: serde_json::Value = serde_json::from_str(&created.payload_json).unwrap();
        let thread_id = v["thread"]["id"].as_str().unwrap().to_string();
        assert_eq!(v["thread"]["needs_reply"], true);

        let replied = plugin
            .invoke_note_action(
                &agent,
                &store,
                "reply",
                &format!(r#"{{"thread_id":"{thread_id}","body":"Done!"}}"#),
            )
            .unwrap();
        let v: serde_json::Value = serde_json::from_str(&replied.payload_json).unwrap();
        assert_eq!(v["thread"]["needs_reply"], false);

        let resolved = plugin
            .invoke_note_action(
                &human,
                &store,
                "resolve",
                &format!(r#"{{"thread_id":"{thread_id}"}}"#),
            )
            .unwrap();
        let v: serde_json::Value = serde_json::from_str(&resolved.payload_json).unwrap();
        assert_eq!(v["thread"]["status"], "resolved");
    }
}
