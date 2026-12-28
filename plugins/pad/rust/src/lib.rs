//! Compiled `Pad for Spiti+` Rust plugin (`spiti-plugin-pad`).
//!
//! Stores anchored annotations inside each note's sibling `plugin/<note_uuid>`
//! room via `spiti_plugin_api::PluginNoteStore` (zero dependency on `notes-peer` or `LoroDoc`).

use std::collections::BTreeMap;
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Deserializer, Serialize};
use serde_json::Value;
use spiti_plugin_api::{
    CommandExecutionMode, CommandOutputField, CommandScope, PluginActionDescriptor,
    PluginCapabilities, PluginDescriptor, PluginError, PluginNoteActionContext, PluginNoteEntry,
    PluginNoteStore, ResolvedTextAnchor, SpitiRustPlugin, TextAnchor,
};
use uuid::Uuid;

pub const PAD_PLUGIN_ID: &str = "pad";

type Metadata = BTreeMap<String, Value>;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PadMessage {
    pub id: String,
    pub role: String,
    pub author: String,
    pub body: String,
    pub at_ms: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PadAnnotation {
    id: String,
    anchor: TextAnchor,
    #[serde(default)]
    metadata: Metadata,
    created_at_ms: i64,
    #[serde(default)]
    messages: Vec<PadMessage>,
}

#[derive(Deserialize)]
struct StoredAnnotation {
    #[serde(flatten)]
    annotation: PadAnnotation,
    // Existing sidecars stored this property next to the anchor.
    status: Option<String>,
}

impl StoredAnnotation {
    fn decode(raw: &str) -> serde_json::Result<PadAnnotation> {
        let Self {
            mut annotation,
            status,
        } = serde_json::from_str(raw)?;
        if let Some(status) = status {
            annotation
                .metadata
                .entry("status".into())
                .or_insert(Value::String(status));
        }
        Ok(annotation)
    }
}

#[derive(Serialize)]
struct ResolvedAnnotation {
    #[serde(flatten)]
    annotation: PadAnnotation,
    resolved_anchor: ResolvedTextAnchor,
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
                title: "Pad: List Annotations".to_string(),
                description:
                    "List anchored highlights and discussions, optionally matching properties"
                        .to_string(),
                scope: CommandScope::Path,
                execution_mode: CommandExecutionMode::Headless,
                input_schema: serde_json::json!({
                    "type": "object",
                    "required": ["path"],
                    "properties": {
                        "path": { "type": "string", "description": "Logical note path" },
                        "metadata": { "type": "object", "description": "Exact property values to match" }
                    }
                }),
                produces_output: true,
                output_fields: Vec::new(),
            },
            PluginActionDescriptor {
                action_id: "create".to_string(),
                title: "Pad: Create Annotation".to_string(),
                description: "Highlight a selection or add an anchored comment".to_string(),
                scope: CommandScope::Path,
                execution_mode: CommandExecutionMode::Headless,
                input_schema: serde_json::json!({
                    "type": "object",
                    "required": ["path"],
                    "properties": {
                        "path": { "type": "string", "description": "Logical note path" },
                        "body": { "type": "string", "description": "Optional first comment" },
                        "metadata": { "type": "object", "description": "Optional annotation properties" },
                        "utf16_start": { "type": "integer", "minimum": 0 },
                        "utf16_end": { "type": "integer", "minimum": 0 }
                    }
                }),
                produces_output: true,
                output_fields: vec![CommandOutputField {
                    id: "thread_id".to_string(),
                    label: "Annotation".to_string(),
                    semantic_type: "annotation".to_string(),
                    may_be_missing: false,
                }],
            },
            PluginActionDescriptor {
                action_id: "reply".to_string(),
                title: "Pad: Add Comment".to_string(),
                description: "Add a first comment or a reply to an existing annotation".to_string(),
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
                output_fields: vec![CommandOutputField {
                    id: "thread_id".to_string(),
                    label: "Annotation".to_string(),
                    semantic_type: "annotation".to_string(),
                    may_be_missing: false,
                }],
            },
            PluginActionDescriptor {
                action_id: "metadata".to_string(),
                title: "Pad: Update Annotation Properties".to_string(),
                description: "Set annotation properties, or remove a property with null"
                    .to_string(),
                scope: CommandScope::Path,
                execution_mode: CommandExecutionMode::Headless,
                input_schema: serde_json::json!({
                    "type": "object",
                    "required": ["path", "thread_id", "metadata"],
                    "properties": {
                        "path": { "type": "string" },
                        "thread_id": { "type": "string", "description": "Annotation ID" },
                        "metadata": { "type": "object", "description": "Properties to change" }
                    }
                }),
                produces_output: true,
                output_fields: vec![CommandOutputField {
                    id: "thread_id".to_string(),
                    label: "Annotation".to_string(),
                    semantic_type: "annotation".to_string(),
                    may_be_missing: false,
                }],
            },
            PluginActionDescriptor {
                action_id: "delete".to_string(),
                title: "Pad: Delete Annotation".to_string(),
                description: "Delete an annotation and its discussion from a note".to_string(),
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
                output_fields: Vec::new(),
            },
        ]
    }

    fn invoke_note_action(
        &self,
        ctx: &PluginNoteActionContext,
        store: &dyn PluginNoteStore,
        action_id: &str,
        payload: &Value,
    ) -> Result<Value, PluginError> {
        match PadNoteAction::decode(action_id, payload)? {
            PadNoteAction::List(args) => handle_list(store, args.metadata.0),
            PadNoteAction::Create(args) => handle_create(ctx, store, args),
            PadNoteAction::Reply(args) => handle_reply(ctx, store, args),
            PadNoteAction::Metadata(args) => {
                update_metadata(store, &args.thread_id.0, args.metadata.0)
            }
            PadNoteAction::Delete(args) => handle_delete(store, &args.thread_id.0),
        }
    }
}

#[derive(Debug, Default)]
struct PadMetadataInput(Metadata);

impl<'de> Deserialize<'de> for PadMetadataInput {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let raw = Value::deserialize(deserializer)?;
        let properties = raw
            .as_object()
            .ok_or_else(|| serde::de::Error::custom("'metadata' must be an object"))?;
        let mut metadata = Metadata::new();
        for (key, value) in properties {
            if key.trim().is_empty() || value.is_object() || value.is_array() {
                return Err(serde::de::Error::custom(
                    "metadata requires nonempty property names and scalar values",
                ));
            }
            metadata.insert(key.clone(), value.clone());
        }
        Ok(Self(metadata))
    }
}

#[derive(Debug)]
struct PadThreadId(String);

impl<'de> Deserialize<'de> for PadThreadId {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let id = String::deserialize(deserializer)?;
        if id.starts_with("t-") && !id.contains(':') {
            Ok(Self(id))
        } else {
            Err(serde::de::Error::custom("missing or invalid 'thread_id'"))
        }
    }
}

fn deserialize_present_body<'de, D: Deserializer<'de>>(
    deserializer: D,
) -> Result<Option<Value>, D::Error> {
    Value::deserialize(deserializer).map(Some)
}

#[derive(Debug, Default, Deserialize)]
struct PadListArgs {
    #[serde(default)]
    metadata: PadMetadataInput,
}

#[derive(Debug, Deserialize)]
struct PadCreateArgs {
    #[serde(default, deserialize_with = "deserialize_present_body")]
    body: Option<Value>,
    #[serde(default)]
    utf16_start: Option<u32>,
    #[serde(default)]
    utf16_end: Option<u32>,
    #[serde(default)]
    metadata: PadMetadataInput,
}

#[derive(Debug, Deserialize)]
struct PadReplyArgs {
    thread_id: PadThreadId,
    #[serde(default)]
    body: Value,
}

#[derive(Debug, Deserialize)]
struct PadMetadataArgs {
    thread_id: PadThreadId,
    #[serde(default)]
    metadata: PadMetadataInput,
}

#[derive(Debug, Deserialize)]
struct PadDeleteArgs {
    thread_id: PadThreadId,
}

enum PadNoteAction {
    List(PadListArgs),
    Create(PadCreateArgs),
    Reply(PadReplyArgs),
    Metadata(PadMetadataArgs),
    Delete(PadDeleteArgs),
}

impl PadNoteAction {
    fn decode(action_id: &str, payload: &Value) -> Result<Self, PluginError> {
        match action_id {
            "list" => {
                if payload.is_null() {
                    return Ok(Self::List(PadListArgs::default()));
                }
                PadListArgs::deserialize(payload)
                    .map(Self::List)
                    .map_err(|e| PluginError::InvalidAction(e.to_string()))
            }
            "create" => PadCreateArgs::deserialize(payload)
                .map(Self::Create)
                .map_err(|e| PluginError::InvalidAction(e.to_string())),
            "reply" => PadReplyArgs::deserialize(payload)
                .map(Self::Reply)
                .map_err(|e| PluginError::InvalidAction(e.to_string())),
            "metadata" => PadMetadataArgs::deserialize(payload)
                .map(Self::Metadata)
                .map_err(|e| PluginError::InvalidAction(e.to_string())),
            "delete" => PadDeleteArgs::deserialize(payload)
                .map(Self::Delete)
                .map_err(|e| PluginError::InvalidAction(e.to_string())),
            other => Err(PluginError::InvalidAction(format!(
                "unknown pad action '{other}' (expected list, create, reply, metadata, or delete)"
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

fn load_annotation(store: &dyn PluginNoteStore, id: &str) -> Result<PadAnnotation, PluginError> {
    let raw = store
        .read_entry(PAD_PLUGIN_ID, id)?
        .ok_or_else(|| PluginError::NotFound(format!("pad annotation '{id}' not found")))?;
    StoredAnnotation::decode(&raw)
        .map_err(|e| PluginError::ProviderFailure(format!("corrupt pad annotation '{id}': {e}")))
}

fn save_annotation(
    store: &dyn PluginNoteStore,
    annotation: &PadAnnotation,
) -> Result<(), PluginError> {
    let json = serde_json::to_string(annotation)
        .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
    store.upsert_entry(PAD_PLUGIN_ID, &annotation.id, &json)
}

fn reply_key(id: &str, message: &PadMessage) -> String {
    format!("{id}:{}", message.id)
}

fn read_replies(entries: &[PluginNoteEntry]) -> BTreeMap<&str, Vec<PadMessage>> {
    // Each reply owns a key so two participants can append from independent replicas.
    let mut replies: BTreeMap<&str, Vec<PadMessage>> = BTreeMap::new();
    for entry in entries {
        if let Some((id, _)) = entry.key.split_once(':')
            && let Ok(message) = serde_json::from_str::<PadMessage>(&entry.value_json)
        {
            replies.entry(id).or_default().push(message);
        }
    }
    replies
}

fn resolve_annotations(
    store: &dyn PluginNoteStore,
    mut annotations: Vec<PadAnnotation>,
    mut replies: BTreeMap<&str, Vec<PadMessage>>,
) -> Result<Vec<ResolvedAnnotation>, PluginError> {
    let anchors: Vec<TextAnchor> = annotations.iter().map(|item| item.anchor.clone()).collect();
    let resolved = store.resolve_text_anchors(&anchors)?;
    for annotation in &mut annotations {
        if let Some(mut appended) = replies.remove(annotation.id.as_str()) {
            appended.sort_by(|a, b| a.at_ms.cmp(&b.at_ms).then_with(|| a.id.cmp(&b.id)));
            annotation.messages.extend(appended);
        }
    }
    Ok(annotations
        .into_iter()
        .zip(resolved)
        .map(|(annotation, resolved_anchor)| ResolvedAnnotation {
            annotation,
            resolved_anchor,
        })
        .collect())
}

fn annotation_result(
    store: &dyn PluginNoteStore,
    annotation: PadAnnotation,
) -> Result<Value, PluginError> {
    let thread_id = annotation.id.clone();
    let entries = store.read_entries(PAD_PLUGIN_ID)?;
    let mut resolved = resolve_annotations(store, vec![annotation], read_replies(&entries))?;
    Ok(serde_json::json!({
        "thread_id": thread_id,
        "thread": resolved.pop(),
    }))
}

fn handle_list(store: &dyn PluginNoteStore, filter: Metadata) -> Result<Value, PluginError> {
    let entries = store.read_entries(PAD_PLUGIN_ID)?;
    let mut items: Vec<_> = entries
        .iter()
        .filter(|entry| !entry.key.contains(':'))
        .filter_map(|entry| StoredAnnotation::decode(&entry.value_json).ok())
        .filter(|item| {
            filter
                .iter()
                .all(|(key, value)| item.metadata.get(key).unwrap_or(&Value::Null) == value)
        })
        .collect();
    items.sort_by(|a, b| {
        a.created_at_ms
            .cmp(&b.created_at_ms)
            .then_with(|| a.id.cmp(&b.id))
    });
    let resolved = resolve_annotations(store, items, read_replies(&entries))?;
    Ok(serde_json::json!({ "threads": resolved }))
}

fn message(ctx: &PluginNoteActionContext, body: &Value) -> Result<PadMessage, PluginError> {
    let body = body
        .as_str()
        .map(str::trim)
        .filter(|text| !text.is_empty())
        .ok_or_else(|| PluginError::InvalidAction("'body' must be nonempty text".into()))?;
    Ok(PadMessage {
        id: format!("m-{}", Uuid::new_v4().simple()),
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
        body: body.to_owned(),
        at_ms: now_ms(),
    })
}

fn handle_create(
    ctx: &PluginNoteActionContext,
    store: &dyn PluginNoteStore,
    args: PadCreateArgs,
) -> Result<Value, PluginError> {
    let messages: Vec<_> = args
        .body
        .as_ref()
        .map(|body| message(ctx, body))
        .transpose()?
        .into_iter()
        .collect();
    let start = args.utf16_start.unwrap_or(0);
    let end = args.utf16_end.unwrap_or(start);
    let anchor = store.create_text_anchor(start, end)?;
    if messages.is_empty() && anchor.exact.is_empty() {
        return Err(PluginError::InvalidAction(
            "select text to create a highlight".into(),
        ));
    }
    let mut metadata = args.metadata.0;
    metadata.retain(|_, value| !value.is_null());
    let annotation = PadAnnotation {
        id: format!("t-{}", Uuid::new_v4().simple()),
        anchor,
        metadata,
        created_at_ms: now_ms(),
        messages,
    };
    save_annotation(store, &annotation)?;
    annotation_result(store, annotation)
}

fn handle_reply(
    ctx: &PluginNoteActionContext,
    store: &dyn PluginNoteStore,
    args: PadReplyArgs,
) -> Result<Value, PluginError> {
    let id = args.thread_id.0.as_str();
    let annotation = load_annotation(store, id)?;
    let mut reply = message(ctx, &args.body)?;
    let entries = store.read_entries(PAD_PLUGIN_ID)?;
    let mut replies = read_replies(&entries);
    let appended = replies.entry(id).or_default();
    if let Some(last) = annotation
        .messages
        .iter()
        .chain(appended.iter())
        .map(|m| m.at_ms)
        .max()
    {
        // A reply follows the messages its author saw, even within the same millisecond.
        reply.at_ms = reply.at_ms.max(last.saturating_add(1));
    }
    let json =
        serde_json::to_string(&reply).map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
    store.upsert_entry(PAD_PLUGIN_ID, &reply_key(id, &reply), &json)?;
    appended.push(reply);
    let thread_id = annotation.id.clone();
    let mut resolved = resolve_annotations(store, vec![annotation], replies)?;
    Ok(serde_json::json!({
        "thread_id": thread_id,
        "thread": resolved.pop(),
    }))
}

fn update_metadata(
    store: &dyn PluginNoteStore,
    id: &str,
    changes: Metadata,
) -> Result<Value, PluginError> {
    let mut annotation = load_annotation(store, id)?;
    for (key, value) in changes {
        if value.is_null() {
            annotation.metadata.remove(&key);
        } else {
            annotation.metadata.insert(key, value);
        }
    }
    save_annotation(store, &annotation)?;
    annotation_result(store, annotation)
}

fn handle_delete(store: &dyn PluginNoteStore, id: &str) -> Result<Value, PluginError> {
    let prefix = format!("{id}:");
    let deleted = store.delete_entry(PAD_PLUGIN_ID, id)?;
    for entry in store.read_entries(PAD_PLUGIN_ID)? {
        if entry.key.starts_with(&prefix) {
            store.delete_entry(PAD_PLUGIN_ID, &entry.key)?;
        }
    }
    Ok(serde_json::json!({ "deleted": deleted }))
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;
    use std::sync::Mutex;

    use spiti_plugin_api::ResolvedAnchorStatus;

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
    fn highlight_and_comments_share_id_and_explicit_properties() {
        let plugin = PadPlugin::new();
        let store = MemStore::new();
        let human = PluginNoteActionContext {
            group_id: "g1".into(),
            logical_path: "/projects/spec".into(),
            author: "Pablo".into(),
            role: "human".into(),
            group_settings: None,
            invocation_context: None,
        };
        let agent = PluginNoteActionContext {
            author: "Review agent".into(),
            role: "agent".into(),
            ..human.clone()
        };
        let invoke = |ctx: &PluginNoteActionContext, action, payload: Value| {
            plugin
                .invoke_note_action(ctx, &store, action, &payload)
                .unwrap()
        };
        let created = invoke(
            &human,
            "create",
            serde_json::json!({
                "utf16_start": 3,
                "utf16_end": 11,
                "metadata": {"source": "meeting"},
            }),
        );
        let mark = &created["thread"];
        let id = mark["id"].as_str().unwrap();
        assert_eq!(mark["messages"], serde_json::json!([]));
        assert_eq!(mark["metadata"], serde_json::json!({"source": "meeting"}));

        invoke(
            &human,
            "reply",
            serde_json::json!({"thread_id": id, "body": "Which date?"}),
        );
        let answered = invoke(
            &agent,
            "reply",
            serde_json::json!({"thread_id": id, "body": "Tuesday."}),
        );
        assert_eq!(answered["thread"]["id"], id);
        assert_eq!(answered["thread"]["anchor"], mark["anchor"]);
        assert_eq!(answered["thread"]["messages"][0]["role"], "human");
        assert_eq!(answered["thread"]["messages"][1]["role"], "agent");
        assert_eq!(answered["thread"]["metadata"], mark["metadata"]);

        invoke(
            &agent,
            "metadata",
            serde_json::json!({
                "thread_id": id,
                "metadata": {"source": null, "status": "verified", "confidence": 2},
            }),
        );
        let filtered = invoke(
            &agent,
            "list",
            serde_json::json!({"metadata": {"status": "verified"}}),
        );
        assert_eq!(filtered["threads"][0]["id"], id);
        assert_eq!(
            filtered["threads"][0]["metadata"],
            serde_json::json!({"status":"verified", "confidence":2})
        );
        assert_eq!(
            filtered["threads"][0]["messages"].as_array().unwrap().len(),
            2
        );

        assert_eq!(
            invoke(&human, "delete", serde_json::json!({"thread_id": id}))["deleted"],
            true
        );
        assert!(store.read_entries(PAD_PLUGIN_ID).unwrap().is_empty());
    }

    #[test]
    fn normalizes_existing_status_without_rewriting_persisted_annotation() {
        let raw = serde_json::json!({
            "id": "t-existing",
            "anchor": {
                "start_cursor": [1], "end_cursor": [2], "exact": "selected",
                "prefix": "", "suffix": "", "hint_utf16_start": 0
            },
            "status": "resolved",
            "created_at_ms": 1,
            "messages": [
                {"id":"m-existing", "role":"human", "author":"Pablo", "body":"Original", "at_ms": 1}
            ]
        });
        let store = MemStore::new();
        store
            .upsert_entry(PAD_PLUGIN_ID, "t-existing", &raw.to_string())
            .unwrap();
        let listing = handle_list(&store, Metadata::new()).unwrap();
        assert_eq!(listing["threads"][0]["metadata"]["status"], "resolved");
        assert_eq!(listing["threads"][0]["messages"][0]["body"], "Original");
        assert_eq!(
            store
                .read_entry(PAD_PLUGIN_ID, "t-existing")
                .unwrap()
                .unwrap(),
            raw.to_string()
        );
    }
}
