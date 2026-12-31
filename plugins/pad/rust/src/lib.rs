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
    PluginNotePatch, PluginNoteSnapshot, PluginNoteStore, ResolvedTextAnchor, SpitiRustPlugin,
    TextAnchor,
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
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub answer: Option<PadAnswer>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PadAnswer {
    wording: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    option_id: Option<String>,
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

const QUESTION_SUFFIX: &str = ":question";
const QUESTION_KIND: &str = "question";

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
struct QuestionInput {
    options: Vec<QuestionOptionInput>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
struct QuestionOptionInput {
    wording: String,
}

#[derive(Clone, Default, Deserialize, Serialize)]
struct Question {
    options: Vec<QuestionOption>,
}

#[derive(Clone, Deserialize, Serialize)]
struct QuestionOption {
    id: String,
    wording: String,
}

impl TryFrom<QuestionInput> for Question {
    type Error = PluginError;

    fn try_from(input: QuestionInput) -> Result<Self, PluginError> {
        let options = input
            .options
            .into_iter()
            .map(|option| {
                if option.wording.trim().is_empty() {
                    return Err(PluginError::InvalidAction(
                        "question option wording must be nonempty".into(),
                    ));
                }
                Ok(QuestionOption {
                    id: format!("o-{}", Uuid::new_v4().simple()),
                    wording: option.wording,
                })
            })
            .collect::<Result<_, _>>()?;
        Ok(Self { options })
    }
}

/// Use the scalar kind when a question has no child record. An unreadable
/// child record cannot supply options or a typed classification.
fn normalized_question(
    annotation: &PadAnnotation,
    typed: Option<&Option<Question>>,
) -> Option<Question> {
    match typed {
        Some(question) => question.clone(),
        None if annotation.metadata.get("kind").and_then(Value::as_str) == Some(QUESTION_KIND) => {
            Some(Question::default())
        }
        None => None,
    }
}

fn read_questions(entries: &[PluginNoteEntry]) -> BTreeMap<&str, Option<Question>> {
    entries
        .iter()
        .filter_map(|entry| {
            let id = entry.key.strip_suffix(QUESTION_SUFFIX)?;
            Some((id, serde_json::from_str(&entry.value_json).ok()))
        })
        .collect()
}

#[derive(Serialize)]
struct ResolvedAnnotation {
    #[serde(flatten)]
    annotation: PadAnnotation,
    resolved_anchor: ResolvedTextAnchor,
    #[serde(skip_serializing_if = "Option::is_none")]
    question: Option<Question>,
}

#[derive(Debug, Default)]
pub struct PadPlugin;

impl PadPlugin {
    pub fn new() -> Self {
        Self
    }
}

impl SpitiRustPlugin for PadPlugin {
    fn uses_note_action_journal(&self) -> bool {
        true
    }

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
                        "body": { "type": "string", "description": "First comment or required question prompt" },
                        "question": {
                            "type": "object",
                            "description": "Create a question with ordered suggestions",
                            "required": ["options"],
                            "additionalProperties": false,
                            "properties": {
                                "options": {
                                    "type": "array",
                                    "items": {
                                        "type": "object",
                                        "required": ["wording"],
                                        "additionalProperties": false,
                                        "properties": {
                                            "wording": { "type": "string", "minLength": 1 }
                                        }
                                    }
                                }
                            }
                        },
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
                action_id: "send-review".to_string(),
                title: "Pad: Send Replies".to_string(),
                description: "Save a note's answers and replies together".to_string(),
                scope: CommandScope::Path,
                execution_mode: CommandExecutionMode::Headless,
                input_schema: serde_json::json!({
                    "type": "object",
                    "required": ["path", "entries"],
                    "properties": {
                        "path": { "type": "string" },
                        "entries": {
                            "type": "array", "minItems": 1,
                            "items": {
                                "type": "object",
                                "required": ["thread_id", "body"],
                                "properties": {
                                    "thread_id": { "type": "string" },
                                    "body": { "type": "string" },
                                    "answer": {
                                        "type": "object",
                                        "required": ["wording"],
                                        "properties": {
                                            "wording": { "type": "string" },
                                            "option_id": { "type": "string" }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }),
                produces_output: true,
                output_fields: Vec::new(),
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
        let action = PadNoteAction::decode(action_id, payload)?;
        if let PadNoteAction::List(args) = action {
            return handle_list(store, args.metadata.0);
        }
        store.apply_conditional_patch(PAD_PLUGIN_ID, &|snapshot| match &action {
            PadNoteAction::Create(args) => prepare_create(ctx, snapshot, args),
            PadNoteAction::CaptureComment(args) => capture_comment(snapshot, args),
            PadNoteAction::Reply(args) => prepare_reply(ctx, snapshot, args),
            PadNoteAction::SendReview(args) => prepare_review(ctx, snapshot, args, true),
            PadNoteAction::CommitReview(args) => prepare_review(ctx, snapshot, args, false),
            PadNoteAction::ReviewProjection(args) => prepare_review_projection(snapshot, args),
            PadNoteAction::Metadata(args) => {
                prepare_metadata(snapshot, &args.thread_id.0, &args.metadata.0)
            }
            PadNoteAction::Delete(args) => Ok(prepare_delete(snapshot, &args.thread_id.0)),
            PadNoteAction::List(_) => unreachable!("list handled before preparing a patch"),
        })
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

fn deserialize_question_input<'de, D: Deserializer<'de>>(
    deserializer: D,
) -> Result<Option<QuestionInput>, D::Error> {
    QuestionInput::deserialize(deserializer).map(Some)
}

#[derive(Debug, Default, Deserialize)]
struct PadListArgs {
    #[serde(default)]
    metadata: PadMetadataInput,
}

#[derive(Debug, Default, Deserialize)]
#[serde(deny_unknown_fields)]
struct PadProjectionBasis {
    document: Option<Uuid>,
    text_revision: Option<Vec<u8>>,
    #[serde(default)]
    anchors: BTreeMap<String, TextAnchor>,
}

#[derive(Debug, Deserialize)]
struct PadCreateArgs {
    #[serde(default, deserialize_with = "deserialize_present_body")]
    body: Option<Value>,
    #[serde(default, deserialize_with = "deserialize_question_input")]
    question: Option<QuestionInput>,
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
#[serde(deny_unknown_fields)]
struct PadReviewArgs {
    #[serde(rename = "path", default)]
    _path: Option<String>,
    entries: Vec<PadReviewEntry>,
    #[serde(default)]
    comments: Vec<PadRootDraft>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct PadCommentSelection {
    utf16_start: u32,
    utf16_end: u32,
    body_offset: u32,
    displayed_body: String,
}

#[derive(Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct PadCapturedComment {
    document_id: String,
    anchor: TextAnchor,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct PadRootDraft {
    draft_id: String,
    body: String,
    capture: PadCapturedComment,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct PadReviewEntry {
    thread_id: PadThreadId,
    body: String,
    answer: Option<PadAnswer>,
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
    SendReview(PadReviewArgs),
    CommitReview(PadReviewArgs),
    ReviewProjection(PadProjectionBasis),
    CaptureComment(PadCommentSelection),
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
            "capture-comment" => PadCommentSelection::deserialize(payload)
                .map(Self::CaptureComment)
                .map_err(|e| PluginError::InvalidAction(e.to_string())),
            "review-projection" => PadProjectionBasis::deserialize(payload)
                .map(Self::ReviewProjection)
                .map_err(|e| PluginError::InvalidAction(e.to_string())),
            "commit-review" => PadReviewArgs::deserialize(payload)
                .map(Self::CommitReview)
                .map_err(|e| PluginError::InvalidAction(e.to_string())),
            "send-review" => PadReviewArgs::deserialize(payload)
                .map(Self::SendReview)
                .map_err(|e| PluginError::InvalidAction(e.to_string())),
            "metadata" => PadMetadataArgs::deserialize(payload)
                .map(Self::Metadata)
                .map_err(|e| PluginError::InvalidAction(e.to_string())),
            "delete" => PadDeleteArgs::deserialize(payload)
                .map(Self::Delete)
                .map_err(|e| PluginError::InvalidAction(e.to_string())),
            other => Err(PluginError::InvalidAction(format!(
                "unknown pad action '{other}' (expected list, create, reply, send-review, metadata, or delete)"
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

fn load_annotation(entries: &[PluginNoteEntry], id: &str) -> Result<PadAnnotation, PluginError> {
    let entry = entries
        .iter()
        .find(|entry| entry.key == id)
        .ok_or_else(|| PluginError::NotFound(format!("pad annotation '{id}' not found")))?;
    StoredAnnotation::decode(&entry.value_json)
        .map_err(|e| PluginError::ProviderFailure(format!("corrupt pad annotation '{id}': {e}")))
}

fn encode_entry(key: String, value: &impl Serialize) -> Result<PluginNoteEntry, PluginError> {
    let value_json =
        serde_json::to_string(value).map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
    Ok(PluginNoteEntry { key, value_json })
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
    resolve: impl FnOnce(&[TextAnchor]) -> Result<Vec<ResolvedTextAnchor>, PluginError>,
    mut annotations: Vec<(PadAnnotation, Option<Question>)>,
    mut replies: BTreeMap<&str, Vec<PadMessage>>,
) -> Result<Vec<ResolvedAnnotation>, PluginError> {
    let anchors: Vec<TextAnchor> = annotations
        .iter()
        .map(|(item, _)| item.anchor.clone())
        .collect();
    let resolved = resolve(&anchors)?;
    for (annotation, _) in &mut annotations {
        if let Some(mut appended) = replies.remove(annotation.id.as_str()) {
            appended.sort_by(|a, b| a.at_ms.cmp(&b.at_ms).then_with(|| a.id.cmp(&b.id)));
            annotation.messages.extend(appended);
        }
    }
    Ok(annotations
        .into_iter()
        .zip(resolved)
        .map(
            |((annotation, question), resolved_anchor)| ResolvedAnnotation {
                annotation,
                resolved_anchor,
                question,
            },
        )
        .collect())
}

fn annotation_result(
    snapshot: &dyn PluginNoteSnapshot,
    annotation: PadAnnotation,
    question: Option<Question>,
    replies: BTreeMap<&str, Vec<PadMessage>>,
) -> Result<Value, PluginError> {
    let thread_id = annotation.id.clone();
    let mut resolved = resolve_annotations(
        |anchors| snapshot.resolve_text_anchors(anchors),
        vec![(annotation, question)],
        replies,
    )?;
    Ok(serde_json::json!({
        "thread_id": thread_id,
        "thread": resolved.pop(),
    }))
}

fn project_annotations(
    entries: &[PluginNoteEntry],
    filter: &Metadata,
) -> Vec<(PadAnnotation, Option<Question>)> {
    let questions = read_questions(entries);
    let mut items: Vec<_> = entries
        .iter()
        .filter(|entry| !entry.key.contains(':'))
        .filter_map(|entry| StoredAnnotation::decode(&entry.value_json).ok())
        .filter_map(|item| {
            let typed = questions.get(item.id.as_str());
            let question = normalized_question(&item, typed);
            let matches = filter.iter().all(|(key, value)| {
                if key == "kind" && question.is_some() {
                    return value.as_str() == Some(QUESTION_KIND);
                }
                if key == "kind" && typed.is_some() {
                    return value.is_null();
                }
                item.metadata.get(key).unwrap_or(&Value::Null) == value
            });
            matches.then_some((item, question))
        })
        .collect();
    items.sort_by(|(a, _), (b, _)| {
        a.created_at_ms
            .cmp(&b.created_at_ms)
            .then_with(|| a.id.cmp(&b.id))
    });
    items
}

fn handle_list(store: &dyn PluginNoteStore, filter: Metadata) -> Result<Value, PluginError> {
    let entries = store.read_entries(PAD_PLUGIN_ID)?;
    let resolved = resolve_annotations(
        |anchors| store.resolve_text_anchors(anchors),
        project_annotations(&entries, &filter),
        read_replies(&entries),
    )?;
    Ok(serde_json::json!({ "threads": resolved }))
}

/// Project current conversations and resolve only the slots absent from the caller's
/// accepted placement basis. The basis never supplies coordinates to native code.
fn prepare_review_projection(
    snapshot: &dyn PluginNoteSnapshot,
    basis: &PadProjectionBasis,
) -> Result<(PluginNotePatch, Value), PluginError> {
    let entries = snapshot.entries();
    let mut items = project_annotations(entries, &Metadata::new());
    let mut replies = read_replies(entries);
    let revision = snapshot.text_revision();
    let same_text = revision.is_some()
        && revision == basis.text_revision.as_deref()
        && basis.document.map(|id| id.to_string()) == snapshot.document_id();
    let mut changed = Vec::new();
    let mut anchors = Vec::new();
    for (item, _) in &mut items {
        if let Some(mut appended) = replies.remove(item.id.as_str()) {
            appended.sort_by(|a, b| a.at_ms.cmp(&b.at_ms).then_with(|| a.id.cmp(&b.id)));
            item.messages.extend(appended);
        }
        if !same_text || basis.anchors.get(&item.id) != Some(&item.anchor) {
            changed.push(item.id.clone());
            anchors.push(item.anchor.clone());
        }
    }
    let placements = if anchors.is_empty() {
        BTreeMap::new()
    } else {
        changed
            .into_iter()
            .zip(snapshot.resolve_text_anchors(&anchors)?)
            .collect()
    };
    let threads: Vec<_> = items
        .into_iter()
        .map(|(annotation, question)| {
            serde_json::json!({
                "id": annotation.id,
                "created_at_ms": annotation.created_at_ms,
                "messages": annotation.messages,
                "anchor": annotation.anchor,
                "question": question,
            })
        })
        .collect();
    Ok((
        PluginNotePatch::default(),
        serde_json::json!({
            "threads": threads,
            "placements": placements,
            "text_revision": revision,
            "markdown": if same_text { None } else { snapshot.markdown() },
        }),
    ))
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
        answer: None,
    })
}

fn prepare_create(
    ctx: &PluginNoteActionContext,
    snapshot: &dyn PluginNoteSnapshot,
    args: &PadCreateArgs,
) -> Result<(PluginNotePatch, Value), PluginError> {
    let messages: Vec<_> = args
        .body
        .as_ref()
        .map(|body| message(ctx, body))
        .transpose()?
        .into_iter()
        .collect();
    let question = args.question.clone().map(Question::try_from).transpose()?;
    let mut metadata = args.metadata.0.clone();
    if question.is_some() {
        if messages.is_empty() {
            return Err(PluginError::InvalidAction(
                "a question requires a nonempty prompt".into(),
            ));
        }
        if metadata
            .get("kind")
            .is_some_and(|kind| kind.as_str() != Some(QUESTION_KIND))
        {
            return Err(PluginError::InvalidAction(
                "question conflicts with metadata kind".into(),
            ));
        }
        metadata.insert("kind".into(), Value::String(QUESTION_KIND.into()));
    }

    let start = args.utf16_start.unwrap_or(0);
    let end = args.utf16_end.unwrap_or(start);
    let anchor = snapshot.create_text_anchor(start, end)?;
    if messages.is_empty() && anchor.exact.is_empty() {
        return Err(PluginError::InvalidAction(
            "select text to create a highlight".into(),
        ));
    }
    metadata.retain(|_, value| !value.is_null());
    let annotation = PadAnnotation {
        id: format!("t-{}", Uuid::new_v4().simple()),
        anchor,
        metadata,
        created_at_ms: now_ms(),
        messages,
    };
    let mut entries = vec![encode_entry(annotation.id.clone(), &annotation)?];
    if let Some(question) = question.as_ref() {
        entries.push(encode_entry(
            format!("{}{QUESTION_SUFFIX}", annotation.id),
            question,
        )?);
    }
    let question = question.or_else(|| normalized_question(&annotation, None));
    let result = annotation_result(snapshot, annotation, question, BTreeMap::new())?;
    Ok((
        PluginNotePatch {
            upserts: entries,
            deletes: Vec::new(),
        },
        result,
    ))
}

fn capture_comment(
    snapshot: &dyn PluginNoteSnapshot,
    selection: &PadCommentSelection,
) -> Result<(PluginNotePatch, Value), PluginError> {
    let reselect = || {
        PluginError::InvalidAction(
            "The note changed. Select the passage again before commenting.".into(),
        )
    };
    let markdown = snapshot.markdown().ok_or_else(reselect)?;
    let body_offset = selection.body_offset as usize;
    if selection.utf16_start < selection.body_offset
        || body_offset > markdown.encode_utf16().count()
        || !markdown
            .encode_utf16()
            .skip(body_offset)
            .eq(selection.displayed_body.encode_utf16())
    {
        return Err(reselect());
    }
    let capture = PadCapturedComment {
        document_id: snapshot.document_id().ok_or_else(reselect)?,
        anchor: snapshot.create_text_anchor(selection.utf16_start, selection.utf16_end)?,
    };
    let value =
        serde_json::to_value(capture).map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
    Ok((PluginNotePatch::default(), value))
}

fn prepare_review(
    ctx: &PluginNoteActionContext,
    snapshot: &dyn PluginNoteSnapshot,
    args: &PadReviewArgs,
    include_resolved_threads: bool,
) -> Result<(PluginNotePatch, Value), PluginError> {
    if args.entries.is_empty() && args.comments.is_empty() {
        return Err(PluginError::InvalidAction(
            "the review has no replies".into(),
        ));
    }

    let entries = snapshot.entries();
    let questions = read_questions(entries);
    let mut replies = read_replies(entries);
    let mut upserts = Vec::with_capacity(args.entries.len());
    for item in &args.entries {
        let id = item.thread_id.0.as_str();
        let annotation = load_annotation(entries, id).map_err(|error| match error {
            PluginError::NotFound(_) => PluginError::InvalidAction(
                "A conversation was deleted. Open Annotations to discard its draft.".into(),
            ),
            other => other,
        })?;
        let appended = replies.entry(id).or_default();
        let mut reply = message(ctx, &Value::String(item.body.clone()))?;
        if let Some(answer) = &item.answer {
            let question = normalized_question(&annotation, questions.get(id));
            let invalid = || PluginError::InvalidAction(format!("invalid answer for '{id}'"));
            let question = question.ok_or_else(invalid)?;
            if annotation
                .messages
                .iter()
                .chain(appended.iter())
                .any(|m| m.answer.is_some())
            {
                return Err(PluginError::InvalidAction(format!(
                    "question '{id}' already has an answer"
                )));
            }
            if answer.wording.trim().is_empty()
                || answer
                    .option_id
                    .as_ref()
                    .is_some_and(|id| !question.options.iter().any(|option| &option.id == id))
            {
                return Err(invalid());
            }
            reply.answer = Some(answer.clone());
        }
        append_reply(&annotation, appended, reply, &mut upserts)?;
    }
    let mut annotations = if include_resolved_threads {
        let ids: std::collections::BTreeSet<_> = args
            .entries
            .iter()
            .map(|item| item.thread_id.0.as_str())
            .collect();
        ids.into_iter()
            .map(|id| {
                let annotation = load_annotation(entries, id)?;
                let question = normalized_question(&annotation, questions.get(id));
                Ok((annotation, question))
            })
            .collect::<Result<Vec<_>, PluginError>>()?
    } else {
        Vec::new()
    };
    let mut created = BTreeMap::new();
    for draft in &args.comments {
        if snapshot.document_id().as_deref() != Some(draft.capture.document_id.as_str()) {
            return Err(PluginError::InvalidAction(
                "A comment draft belongs to a different note.".into(),
            ));
        }
        let annotation = PadAnnotation {
            id: format!("t-{}", Uuid::new_v4().simple()),
            anchor: draft.capture.anchor.clone(),
            metadata: Metadata::new(),
            created_at_ms: now_ms(),
            messages: vec![message(ctx, &Value::String(draft.body.clone()))?],
        };
        if created
            .insert(draft.draft_id.as_str(), annotation.id.clone())
            .is_some()
        {
            return Err(PluginError::InvalidAction(
                "Duplicate pending comment.".into(),
            ));
        }
        upserts.push(encode_entry(annotation.id.clone(), &annotation)?);
        if include_resolved_threads {
            annotations.push((annotation, None));
        }
    }
    let patch = PluginNotePatch {
        upserts,
        deletes: Vec::new(),
    };
    if !include_resolved_threads {
        return Ok((patch, serde_json::json!({ "created": created })));
    }
    let threads = resolve_annotations(
        |anchors| snapshot.resolve_text_anchors(anchors),
        annotations,
        replies,
    )?;
    Ok((
        patch,
        serde_json::json!({ "threads": threads, "created": created, "path": ctx.logical_path }),
    ))
}

fn append_reply(
    annotation: &PadAnnotation,
    appended: &mut Vec<PadMessage>,
    mut reply: PadMessage,
    upserts: &mut Vec<PluginNoteEntry>,
) -> Result<(), PluginError> {
    if let Some(last) = annotation
        .messages
        .iter()
        .chain(appended.iter())
        .map(|m| m.at_ms)
        .max()
    {
        reply.at_ms = reply.at_ms.max(last.saturating_add(1));
    }
    upserts.push(encode_entry(reply_key(&annotation.id, &reply), &reply)?);
    appended.push(reply);
    Ok(())
}

fn prepare_reply(
    ctx: &PluginNoteActionContext,
    snapshot: &dyn PluginNoteSnapshot,
    args: &PadReplyArgs,
) -> Result<(PluginNotePatch, Value), PluginError> {
    let id = args.thread_id.0.as_str();
    let entries = snapshot.entries();
    let annotation = load_annotation(entries, id)?;
    let mut replies = read_replies(entries);
    let mut upserts = Vec::new();
    append_reply(
        &annotation,
        replies.entry(id).or_default(),
        message(ctx, &args.body)?,
        &mut upserts,
    )?;
    let questions = read_questions(entries);
    let question = normalized_question(&annotation, questions.get(id));
    let result = annotation_result(snapshot, annotation, question, replies)?;
    Ok((
        PluginNotePatch {
            upserts,
            deletes: Vec::new(),
        },
        result,
    ))
}

fn prepare_metadata(
    snapshot: &dyn PluginNoteSnapshot,
    id: &str,
    changes: &Metadata,
) -> Result<(PluginNotePatch, Value), PluginError> {
    let entries = snapshot.entries();
    let mut annotation = load_annotation(entries, id)?;
    let questions = read_questions(entries);
    let typed = questions.get(id);
    if typed.is_some()
        && changes
            .get("kind")
            .is_some_and(|kind| kind.as_str() != Some(QUESTION_KIND))
    {
        return Err(PluginError::InvalidAction(
            "cannot change the kind of a typed question".into(),
        ));
    }
    for (key, value) in changes {
        if value.is_null() {
            annotation.metadata.remove(key);
        } else {
            annotation.metadata.insert(key.clone(), value.clone());
        }
    }
    let entry = encode_entry(annotation.id.clone(), &annotation)?;
    let question = normalized_question(&annotation, typed);
    let result = annotation_result(snapshot, annotation, question, read_replies(entries))?;
    Ok((
        PluginNotePatch {
            upserts: vec![entry],
            deletes: Vec::new(),
        },
        result,
    ))
}

fn prepare_delete(snapshot: &dyn PluginNoteSnapshot, id: &str) -> (PluginNotePatch, Value) {
    let prefix = format!("{id}:");
    let entries = snapshot.entries();
    let deleted = entries.iter().any(|entry| entry.key == id);
    let deletes = entries
        .iter()
        .filter(|entry| entry.key == id || entry.key.starts_with(&prefix))
        .map(|entry| entry.key.clone())
        .collect();
    (
        PluginNotePatch {
            upserts: Vec::new(),
            deletes,
        },
        serde_json::json!({ "deleted": deleted }),
    )
}

fn map_plugin_error(error: PluginError) -> spiti_extension_core::ExtensionError {
    match error {
        PluginError::NotFound(detail) => spiti_extension_core::ExtensionError::NotFound(detail),
        PluginError::CapabilityDenied(detail) => {
            spiti_extension_core::ExtensionError::CapabilityDenied(detail)
        }
        PluginError::InvalidConfig(detail) => {
            spiti_extension_core::ExtensionError::InvalidConfig(detail)
        }
        PluginError::InvalidAction(detail) => {
            spiti_extension_core::ExtensionError::InvalidInput(detail)
        }
        PluginError::ProviderFailure(detail) => {
            spiti_extension_core::ExtensionError::ProviderFailure(detail)
        }
    }
}

fn map_extension_error(error: spiti_extension_core::ExtensionError) -> PluginError {
    match error {
        spiti_extension_core::ExtensionError::NotFound(detail) => PluginError::NotFound(detail),
        spiti_extension_core::ExtensionError::CapabilityDenied(detail) => {
            PluginError::CapabilityDenied(detail)
        }
        spiti_extension_core::ExtensionError::InvalidConfig(detail) => {
            PluginError::InvalidConfig(detail)
        }
        spiti_extension_core::ExtensionError::InvalidInput(detail) => {
            PluginError::InvalidAction(detail)
        }
        spiti_extension_core::ExtensionError::ProviderFailure(detail) => {
            PluginError::ProviderFailure(detail)
        }
    }
}

struct SidecarNoteStoreAdapter<'a> {
    logical_path: String,
    inner: std::sync::Mutex<&'a mut dyn spiti_extension_core::NoteSidecarStore>,
}

impl PluginNoteStore for SidecarNoteStoreAdapter<'_> {
    fn note_logical_path(&self) -> &str {
        &self.logical_path
    }

    fn read_entries(&self, plugin_id: &str) -> Result<Vec<PluginNoteEntry>, PluginError> {
        let store = self
            .inner
            .lock()
            .map_err(|_| PluginError::ProviderFailure("sidecar store lock poisoned".into()))?;
        let entries = store.list(plugin_id).map_err(map_extension_error)?;
        Ok(entries
            .into_iter()
            .map(|entry| PluginNoteEntry {
                key: entry.key,
                value_json: entry.value_json,
            })
            .collect())
    }

    fn read_entry(&self, plugin_id: &str, key: &str) -> Result<Option<String>, PluginError> {
        let store = self
            .inner
            .lock()
            .map_err(|_| PluginError::ProviderFailure("sidecar store lock poisoned".into()))?;
        store.get(plugin_id, key).map_err(map_extension_error)
    }

    fn upsert_entries(
        &self,
        plugin_id: &str,
        entries: &[PluginNoteEntry],
    ) -> Result<(), PluginError> {
        let mut store = self
            .inner
            .lock()
            .map_err(|_| PluginError::ProviderFailure("sidecar store lock poisoned".into()))?;
        for entry in entries {
            store
                .upsert(plugin_id, &entry.key, &entry.value_json)
                .map_err(map_extension_error)?;
        }
        Ok(())
    }

    fn delete_entry(&self, plugin_id: &str, key: &str) -> Result<bool, PluginError> {
        let mut store = self
            .inner
            .lock()
            .map_err(|_| PluginError::ProviderFailure("sidecar store lock poisoned".into()))?;
        let existed = store
            .get(plugin_id, key)
            .map_err(map_extension_error)?
            .is_some();
        store.delete(plugin_id, key).map_err(map_extension_error)?;
        Ok(existed)
    }

    fn create_text_anchor(
        &self,
        utf16_start: u32,
        utf16_end: u32,
    ) -> Result<TextAnchor, PluginError> {
        let store = self
            .inner
            .lock()
            .map_err(|_| PluginError::ProviderFailure("sidecar store lock poisoned".into()))?;
        let anchor = store
            .create_anchor(utf16_start, utf16_end)
            .map_err(map_extension_error)?;
        Ok(TextAnchor {
            start_cursor: anchor.start_cursor,
            end_cursor: anchor.end_cursor,
            exact: anchor.exact,
            prefix: anchor.prefix,
            suffix: anchor.suffix,
            hint_utf16_start: anchor.hint_utf16_start,
        })
    }

    fn resolve_text_anchors(
        &self,
        anchors: &[TextAnchor],
    ) -> Result<Vec<ResolvedTextAnchor>, PluginError> {
        let store = self
            .inner
            .lock()
            .map_err(|_| PluginError::ProviderFailure("sidecar store lock poisoned".into()))?;
        let mut out = Vec::with_capacity(anchors.len());
        for anchor in anchors {
            let core_anchor = spiti_extension_core::TextAnchor {
                start_cursor: anchor.start_cursor.clone(),
                end_cursor: anchor.end_cursor.clone(),
                exact: anchor.exact.clone(),
                prefix: anchor.prefix.clone(),
                suffix: anchor.suffix.clone(),
                hint_utf16_start: anchor.hint_utf16_start,
            };
            let resolved = store
                .resolve_anchor(&core_anchor)
                .map_err(map_extension_error)?;
            out.push(ResolvedTextAnchor {
                status: match resolved.status {
                    spiti_extension_core::AnchorStatus::Exact => {
                        spiti_plugin_api::ResolvedAnchorStatus::Resolved
                    }
                    spiti_extension_core::AnchorStatus::Fuzzy => {
                        spiti_plugin_api::ResolvedAnchorStatus::Fallback
                    }
                    spiti_extension_core::AnchorStatus::Orphaned => {
                        spiti_plugin_api::ResolvedAnchorStatus::Orphaned
                    }
                },
                utf16_start: resolved.utf16_start,
                utf16_end: resolved.utf16_end,
                exact: resolved.exact,
            });
        }
        Ok(out)
    }
}

impl spiti_extension_core::HeadlessCommandHandler for PadPlugin {
    fn descriptors(&self) -> Vec<spiti_extension_core::CommandDescriptor> {
        self.note_action_descriptors()
            .into_iter()
            .map(|desc| spiti_extension_core::CommandDescriptor {
                id: format!("plugin.{PAD_PLUGIN_ID}.{}", desc.action_id),
                title: desc.title,
                description: desc.description,
                scope: match desc.scope {
                    CommandScope::App => spiti_extension_core::CommandScope::App,
                    CommandScope::Window => spiti_extension_core::CommandScope::Window,
                    CommandScope::Path => spiti_extension_core::CommandScope::Path,
                },
                execution_mode: match desc.execution_mode {
                    CommandExecutionMode::Headless => {
                        spiti_extension_core::CommandExecutionMode::Headless
                    }
                    CommandExecutionMode::Ui => spiti_extension_core::CommandExecutionMode::Ui,
                },
                input_schema: desc.input_schema,
                produces_output: desc.produces_output,
                output_fields: desc
                    .output_fields
                    .into_iter()
                    .map(|field| spiti_extension_core::CommandOutputField {
                        id: field.id,
                        label: field.label,
                        semantic_type: field.semantic_type,
                        may_be_missing: field.may_be_missing,
                    })
                    .collect(),
            })
            .collect()
    }

    fn execute(
        &self,
        command_id: &str,
        ctx: &spiti_extension_core::HeadlessCommandContext,
        store: Option<&mut dyn spiti_extension_core::NoteSidecarStore>,
        args: &BTreeMap<String, spiti_extension_core::CommandValue>,
    ) -> Result<spiti_extension_core::CommandValue, spiti_extension_core::ExtensionError> {
        let store = store.ok_or_else(|| {
            spiti_extension_core::ExtensionError::InvalidInput(
                "pad headless commands require a note sidecar store".into(),
            )
        })?;
        let action_id = command_id
            .strip_prefix("plugin.pad.")
            .or_else(|| command_id.strip_prefix("pad."))
            .unwrap_or(command_id);
        let payload = serde_json::to_value(args)
            .map_err(|e| spiti_extension_core::ExtensionError::InvalidInput(e.to_string()))?;
        let note_ctx = PluginNoteActionContext {
            group_id: ctx.group_id.clone(),
            logical_path: ctx.logical_path.clone().unwrap_or_default(),
            author: ctx.author.clone(),
            role: ctx.role.clone(),
            group_settings: None,
            invocation_context: None,
        };
        let adapter = SidecarNoteStoreAdapter {
            logical_path: note_ctx.logical_path.clone(),
            inner: std::sync::Mutex::new(store),
        };
        let result = self
            .invoke_note_action(&note_ctx, &adapter, action_id, &payload)
            .map_err(map_plugin_error)?;
        serde_json::from_value(result)
            .map_err(|e| spiti_extension_core::ExtensionError::ProviderFailure(e.to_string()))
    }
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;
    use std::sync::Mutex;

    use spiti_plugin_api::ResolvedAnchorStatus;

    use super::*;

    struct MemStore {
        entries: Mutex<BTreeMap<String, String>>,
        document_id: Uuid,
    }

    impl MemStore {
        fn new() -> Self {
            Self {
                entries: Mutex::new(BTreeMap::new()),
                document_id: Uuid::new_v4(),
            }
        }
    }

    struct MemSnapshot<'a> {
        store: &'a MemStore,
        entries: Vec<PluginNoteEntry>,
    }

    impl PluginNoteSnapshot for MemSnapshot<'_> {
        fn document_id(&self) -> Option<String> {
            Some(self.store.document_id.to_string())
        }

        fn markdown(&self) -> Option<String> {
            Some("# Note\n\n😀 selected".into())
        }

        fn entries(&self) -> &[PluginNoteEntry] {
            &self.entries
        }

        fn create_text_anchor(&self, start: u32, end: u32) -> Result<TextAnchor, PluginError> {
            self.store.create_text_anchor(start, end)
        }

        fn resolve_text_anchors(
            &self,
            anchors: &[TextAnchor],
        ) -> Result<Vec<ResolvedTextAnchor>, PluginError> {
            self.store.resolve_text_anchors(anchors)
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
        fn upsert_entries(
            &self,
            _plugin_id: &str,
            entries: &[PluginNoteEntry],
        ) -> Result<(), PluginError> {
            self.entries.lock().unwrap().extend(
                entries
                    .iter()
                    .cloned()
                    .map(|entry| (entry.key, entry.value_json)),
            );
            Ok(())
        }
        fn apply_conditional_patch(
            &self,
            plugin_id: &str,
            prepare: &spiti_plugin_api::PrepareNotePatch<'_>,
        ) -> Result<Value, PluginError> {
            let (patch, result) = prepare(&MemSnapshot {
                store: self,
                entries: self.read_entries(plugin_id)?,
            })?;
            let mut entries = self.entries.lock().unwrap();
            for key in patch.deletes {
                entries.remove(&key);
            }
            entries.extend(
                patch
                    .upserts
                    .into_iter()
                    .map(|entry| (entry.key, entry.value_json)),
            );
            Ok(result)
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
    fn typed_questions_preserve_option_identity_across_scalar_kind_edits() {
        let plugin = PadPlugin::new();
        let store = MemStore::new();
        let ctx = PluginNoteActionContext {
            group_id: "g1".into(),
            logical_path: "/projects/spec".into(),
            author: "Agent".into(),
            role: "agent".into(),
            group_settings: None,
            invocation_context: None,
        };
        let invoke =
            |action, payload: Value| plugin.invoke_note_action(&ctx, &store, action, &payload);
        let created = invoke(
            "create",
            serde_json::json!({
                "body": "Which approach?",
                "question": { "options": [{ "wording": "Keep it" }, { "wording": "Replace it" }] },
                "utf16_end": 8
            }),
        )
        .unwrap();
        let id = created["thread_id"].as_str().unwrap();
        let options = created["thread"]["question"]["options"].as_array().unwrap();
        assert_eq!(options[0]["wording"], "Keep it");
        assert_eq!(options[1]["wording"], "Replace it");
        assert_ne!(options[0]["id"], options[1]["id"]);
        assert_eq!(created["thread"]["metadata"]["kind"], "question");

        for kind in [None, Some(Value::String("comment".into()))] {
            let mut older_root =
                load_annotation(&store.read_entries(PAD_PLUGIN_ID).unwrap(), id).unwrap();
            older_root.metadata.remove("kind");
            if let Some(kind) = kind {
                older_root.metadata.insert("kind".into(), kind);
            }
            store
                .upsert_entry(
                    PAD_PLUGIN_ID,
                    id,
                    &serde_json::to_string(&older_root).unwrap(),
                )
                .unwrap();
            let listed = invoke(
                "list",
                serde_json::json!({ "metadata": { "kind": "question" } }),
            )
            .unwrap();
            assert_eq!(
                listed["threads"][0]["question"]["options"],
                created["thread"]["question"]["options"]
            );
            let comments = invoke(
                "list",
                serde_json::json!({ "metadata": { "kind": "comment" } }),
            )
            .unwrap();
            assert_eq!(comments["threads"], serde_json::json!([]));
        }
        assert!(
            invoke(
                "metadata",
                serde_json::json!({
                    "thread_id": id, "metadata": { "kind": null }
                })
            )
            .is_err()
        );
        assert_eq!(
            invoke("delete", serde_json::json!({ "thread_id": id })).unwrap()["deleted"],
            true
        );
        assert!(store.read_entries(PAD_PLUGIN_ID).unwrap().is_empty());

        let metadata_question = invoke(
            "create",
            serde_json::json!({
                "body": "Metadata-only prompt", "metadata": { "kind": "question" },
            }),
        )
        .unwrap();
        assert_eq!(
            metadata_question["thread"]["question"]["options"],
            serde_json::json!([])
        );
    }

    #[test]
    fn captured_comment_is_read_only_and_commits_with_an_existing_reply() {
        let plugin = PadPlugin::new();
        let store = MemStore::new();
        let replacement = MemStore::new();
        let ctx = PluginNoteActionContext {
            group_id: "g1".into(),
            logical_path: "/projects/spec".into(),
            author: "Reviewer".into(),
            role: "human".into(),
            group_settings: None,
            invocation_context: None,
        };
        let invoke =
            |action, payload: Value| plugin.invoke_note_action(&ctx, &store, action, &payload);
        let mut selection = serde_json::json!({
            "utf16_start": 11,
            "utf16_end": 19,
            "body_offset": 8,
            "displayed_body": "😀 selected"
        });
        let capture = invoke("capture-comment", selection.clone()).unwrap();
        assert_eq!(capture["anchor"]["hint_utf16_start"], 11);
        assert!(store.read_entries(PAD_PLUGIN_ID).unwrap().is_empty());
        selection["displayed_body"] = serde_json::json!("😀 changed!");
        assert!(invoke("capture-comment", selection).is_err());

        let thread = invoke("create", serde_json::json!({ "body": "Existing thread" })).unwrap();
        let mut request = serde_json::json!({
            "entries": [{ "thread_id": thread["thread_id"], "body": "A reply" }],
            "comments": [{ "draft_id": "draft", "body": "A **new** comment", "capture": capture }]
        });
        let original = store.read_entries(PAD_PLUGIN_ID).unwrap();
        request["entries"][0]["thread_id"] = serde_json::json!("t-missing");
        assert!(invoke("send-review", request.clone()).is_err());
        assert_eq!(store.read_entries(PAD_PLUGIN_ID).unwrap(), original);
        let mut root_only = request.clone();
        root_only["entries"] = serde_json::json!([]);
        assert!(
            plugin
                .invoke_note_action(&ctx, &replacement, "send-review", &root_only)
                .is_err()
        );
        assert!(replacement.read_entries(PAD_PLUGIN_ID).unwrap().is_empty());

        request["entries"][0]["thread_id"] = thread["thread_id"].clone();
        let result = invoke("send-review", request).unwrap();
        let root_id = &result["created"]["draft"];
        let threads = result["threads"].as_array().unwrap();
        let root = threads.iter().find(|item| item["id"] == *root_id).unwrap();
        assert_eq!(root["messages"][0]["body"], "A **new** comment");
        assert_eq!(root["resolved_anchor"]["utf16_start"], 11);
        assert_eq!(
            store.read_entries(PAD_PLUGIN_ID).unwrap().len(),
            original.len() + 2
        );
    }

    #[test]
    fn mixed_review_validates_all_entries_before_saving_and_retains_option_identity() {
        let plugin = PadPlugin::new();
        let store = MemStore::new();
        let ctx = PluginNoteActionContext {
            group_id: "g1".into(),
            logical_path: "/projects/spec".into(),
            author: "Reviewer".into(),
            role: "human".into(),
            group_settings: None,
            invocation_context: None,
        };
        let invoke =
            |action, payload: Value| plugin.invoke_note_action(&ctx, &store, action, &payload);
        let create_question = || {
            invoke(
                "create",
                serde_json::json!({
                    "body": "Which approach?",
                    "question": { "options": [{ "wording": "Keep it" }] }
                }),
            )
            .unwrap()
        };
        let question = create_question();
        let other_question = create_question();
        let comment = invoke("create", serde_json::json!({ "body": "Discuss this" })).unwrap();
        let send = |option: &Value| {
            invoke(
                "send-review",
                serde_json::json!({
                    "entries": [
                        { "thread_id": comment["thread_id"], "body": "A reply" },
                        {
                            "thread_id": question["thread_id"],
                            "body": "Keep it for now\n\n- **Reason**",
                            "answer": { "option_id": option, "wording": "Keep it for now" }
                        }
                    ]
                }),
            )
        };
        let original = store.read_entries(PAD_PLUGIN_ID).unwrap();
        assert!(send(&other_question["thread"]["question"]["options"][0]["id"]).is_err());
        assert_eq!(store.read_entries(PAD_PLUGIN_ID).unwrap(), original);

        let missing = invoke(
            "send-review",
            serde_json::json!({
                "entries": [
                    { "thread_id": comment["thread_id"], "body": "A reply" },
                    { "thread_id": "t-deleted", "body": "A reply to the deleted thread" }
                ]
            }),
        );
        assert!(
            matches!(missing, Err(PluginError::InvalidAction(detail)) if detail.contains("deleted"))
        );
        assert_eq!(store.read_entries(PAD_PLUGIN_ID).unwrap(), original);

        let option = &question["thread"]["question"]["options"][0]["id"];
        let sent = send(option).unwrap();
        let saved = sent["threads"]
            .as_array()
            .unwrap()
            .iter()
            .find(|t| t["id"] == question["thread_id"])
            .unwrap();
        assert_eq!(saved["messages"][1]["answer"]["option_id"], *option);
        assert_eq!(saved["messages"][1]["answer"]["wording"], "Keep it for now");
        assert_eq!(saved["question"]["options"][0]["wording"], "Keep it");
        assert_eq!(
            saved["messages"][1]["body"],
            "Keep it for now\n\n- **Reason**"
        );
        let committed = store.read_entries(PAD_PLUGIN_ID).unwrap();
        assert_eq!(committed.len(), original.len() + 2);
        assert!(send(option).is_err());
        assert_eq!(store.read_entries(PAD_PLUGIN_ID).unwrap(), committed);
    }

    #[test]
    fn invalid_typed_question_inputs_leave_no_entries() {
        let plugin = PadPlugin::new();
        let store = MemStore::new();
        let ctx = PluginNoteActionContext {
            group_id: "g1".into(),
            logical_path: "/projects/spec".into(),
            author: "Agent".into(),
            role: "agent".into(),
            group_settings: None,
            invocation_context: None,
        };
        for input in [
            serde_json::json!({"body":" ", "question":{"options":[]}}),
            serde_json::json!({"body":"Prompt", "question":null}),
            serde_json::json!({"body":"Prompt", "question":{"options":[{"wording":" "}]}}),
            serde_json::json!({"body":"Prompt", "question":{"options":[{"label":"A"}]}}),
            serde_json::json!({"body":"Prompt", "question":{"options":[{"wording":"A","id":"fake"}]}}),
            serde_json::json!({"body":"Prompt", "metadata":{"kind":"comment"}, "question":{"options":[]}}),
        ] {
            assert!(
                plugin
                    .invoke_note_action(&ctx, &store, "create", &input)
                    .is_err()
            );
        }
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
