//! Typed UniFFI clients (`PadStore`, `MosaicoClient`) and CAS module-settings helpers
//! exported on `LocalNotes` inside the single `NotesPeer` UniFFI module.
//!
//! All `#[derive(uniffi::Error)]` enums strictly use `detail: String` (never `message`).

use std::collections::{BTreeMap, HashMap};
use std::sync::Arc;

use crate::checkpoint::CheckpointStore;
use crate::logical_path::{LogicalPath, PathResolver};
use crate::plugins::config::{
    MountBinding, MountMatcher, MountOptionsUpdate, active_mount_scope, parse_exact_mount_path,
    parse_group_mounts, parse_group_mounts_from_map, remove_mount_in_root_map,
    update_mount_options_in_settings_map, upsert_mount_in_root_map,
};
use crate::plugins::note_data::LoroNoteSidecarStore;
use crate::plugins::router::{MountPointNode, NamespaceRouter, ResolvedPath};
use crate::property_schema::FfiPropertyType;
use crate::workspace_path::WorkspacePath;
use serde::{Deserialize, Serialize};
use spiti_extension_core::{
    CommandInvocationContext, ExtensionCapabilities, ExtensionDescriptor, ExtensionError,
    JsonObject, MountContext, NoteActionContext, StatusTone,
};
use std::collections::BTreeSet;

use crate::ffi::LocalNotes;
use crate::plugins::config::{
    parse_group_plugin_settings, set_plugin_settings_in_root_map, validate_plugin_id,
};

// MARK: - LocalNotes Module Settings CAS + Typed Client Accessors

#[uniffi::export]
impl LocalNotes {
    /// Returns a typed `PadStore` handle backed by this `LocalNotes` instance.
    pub fn pad_store(self: Arc<Self>) -> Arc<PadStore> {
        Arc::new(PadStore { peer: self })
    }

    /// Returns a typed `MosaicoClient` handle sharing the single `Arc<MosaicoPlugin>`
    /// (and its single Fava2 relay pool) owned by this `LocalNotes`'s registry.
    pub fn mosaico_client(self: Arc<Self>) -> Arc<MosaicoClient> {
        #[cfg(feature = "bundled-plugins")]
        let mosaico = self.plugin_registry().mosaico_plugin();
        #[cfg(not(feature = "bundled-plugins"))]
        let mosaico = None;
        Arc::new(MosaicoClient {
            peer: self,
            #[cfg(feature = "bundled-plugins")]
            mosaico,
        })
    }

    /// Reads the synced JSON object at `plugins.settings.<module_id>` in root `.settings.json`.
    pub fn read_module_settings(
        &self,
        module_id: String,
    ) -> Result<Option<String>, FfiPluginError> {
        validate_plugin_id(&module_id)?;
        let store = self
            .store_lock()
            .map_err(|detail| FfiPluginError::ProviderFailure { detail })?;
        let settings_by_scope =
            Self::path_settings_locked(&store).map_err(|e| FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            })?;
        let all = parse_group_plugin_settings(&settings_by_scope);
        match all.get(&module_id) {
            None => Ok(None),
            Some(obj) => {
                obj.to_json_string()
                    .map(Some)
                    .map_err(|e| FfiPluginError::ProviderFailure {
                        detail: e.to_string(),
                    })
            }
        }
    }

    /// Atomically updates `plugins.settings.<module_id>` in root `.settings.json` only if
    /// its current JSON value equals `expected_json` (semantic JSON equality).
    /// Returns `Ok(true)` if the write was committed, or `Ok(false)` on a CAS mismatch.
    pub fn set_module_settings_if_unchanged(
        &self,
        module_id: String,
        expected_json: Option<String>,
        next_json: Option<String>,
    ) -> Result<bool, FfiPluginError> {
        validate_plugin_id(&module_id)?;
        let expected_value: Option<serde_json::Value> = match expected_json {
            None => None,
            Some(raw) if raw.trim().is_empty() => None,
            Some(raw) => {
                Some(
                    serde_json::from_str(&raw).map_err(|e| FfiPluginError::InvalidConfig {
                        detail: format!("invalid expected_json: {e}"),
                    })?,
                )
            }
        };
        let next_obj: Option<JsonObject> = match next_json {
            None => None,
            Some(raw) if raw.trim().is_empty() => None,
            Some(raw) => Some(JsonObject::from_json_str(&raw)?),
        };

        enum CasOutcome {
            Mismatch,
            Ffi(FfiPluginError),
        }

        let result = self.mutate_root_settings_map(
            |e| {
                CasOutcome::Ffi(FfiPluginError::ProviderFailure {
                    detail: e.to_string(),
                })
            },
            |existing| {
                let current_value = existing
                    .get("plugins")
                    .and_then(|v| v.as_object())
                    .and_then(|p| p.get("settings"))
                    .and_then(|v| v.as_object())
                    .and_then(|s| s.get(&module_id))
                    .filter(|v| v.is_object())
                    .cloned();
                if current_value != expected_value {
                    return Err(CasOutcome::Mismatch);
                }
                set_plugin_settings_in_root_map(existing, &module_id, next_obj.clone())
                    .map_err(|e| CasOutcome::Ffi(e.into()))?;
                Ok(())
            },
        );
        match result {
            Ok(()) => {
                let _ = self.ensure_local_settings_hydrated();
                Ok(true)
            }
            Err(CasOutcome::Mismatch) => Ok(false),
            Err(CasOutcome::Ffi(err)) => Err(err),
        }
    }
}

// MARK: - PadStore (Typed UniFFI)

#[derive(Debug, Clone, thiserror::Error, uniffi::Error)]
pub enum PadError {
    #[error("not found: {detail}")]
    NotFound { detail: String },
    #[error("unavailable: {detail}")]
    Unavailable { detail: String },
    #[error("superseded: {detail}")]
    Superseded { detail: String },
    #[error("invalid input: {detail}")]
    InvalidInput { detail: String },
    #[error("rejected: {detail}")]
    Rejected { detail: String },
    #[error("provider failure: {detail}")]
    ProviderFailure { detail: String },
}

impl From<FfiPluginError> for PadError {
    fn from(error: FfiPluginError) -> Self {
        match error {
            FfiPluginError::NotFound { detail } => Self::Unavailable { detail },
            FfiPluginError::Conflict { detail } => Self::Superseded { detail },
            FfiPluginError::InvalidAction { detail } => Self::Rejected { detail },
            FfiPluginError::InvalidConfig { detail } => Self::InvalidInput { detail },
            FfiPluginError::CapabilityDenied { detail } => Self::Rejected { detail },
            FfiPluginError::ProviderFailure { detail } => Self::ProviderFailure { detail },
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct FfiPadNoteBinding {
    pub workspace: String,
    pub endpoint: String,
    pub document: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct FfiPadAnchor {
    pub start_cursor: Vec<u8>,
    pub end_cursor: Vec<u8>,
    pub exact: String,
    pub prefix: String,
    pub suffix: String,
    pub hint_utf16_start: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct FfiPadResolvedAnchor {
    pub status: String,
    pub utf16_start: Option<u32>,
    pub utf16_end: Option<u32>,
    pub exact: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct FfiPadAnswer {
    pub wording: String,
    pub option_id: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct FfiPadMessage {
    pub id: String,
    pub role: String,
    pub author: String,
    pub body: String,
    pub at_ms: i64,
    pub answer: Option<FfiPadAnswer>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct FfiPadQuestionOption {
    pub id: String,
    pub wording: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct FfiPadQuestion {
    pub options: Vec<FfiPadQuestionOption>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct FfiPadProjectedThread {
    pub id: String,
    pub created_at_ms: i64,
    pub anchor: FfiPadAnchor,
    pub messages: Vec<FfiPadMessage>,
    pub question: Option<FfiPadQuestion>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPadProjectionRequest {
    pub binding: Option<FfiPadNoteBinding>,
    pub expected_document: Option<String>,
    pub basis_document: Option<String>,
    pub text_revision: Option<Vec<u8>>,
    pub anchors: HashMap<String, FfiPadAnchor>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPadProjectionResponse {
    pub binding: FfiPadNoteBinding,
    pub incarnation: String,
    pub path: String,
    pub threads: Vec<FfiPadProjectedThread>,
    pub placements: HashMap<String, FfiPadResolvedAnchor>,
    pub text_revision: Option<Vec<u8>>,
    pub markdown: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPadCaptureCommentRequest {
    pub binding: Option<FfiPadNoteBinding>,
    pub expected_document: Option<String>,
    pub utf16_start: u32,
    pub utf16_end: u32,
    pub body_offset: u32,
    pub displayed_body: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct FfiPadCapturedComment {
    pub document_id: String,
    pub anchor: FfiPadAnchor,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPadCaptureCommentResponse {
    pub binding: FfiPadNoteBinding,
    pub incarnation: String,
    pub path: String,
    pub capture: FfiPadCapturedComment,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct FfiPadReviewEntry {
    pub thread_id: String,
    pub body: String,
    pub answer: Option<FfiPadAnswer>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct FfiPadReviewNewComment {
    pub draft_id: String,
    pub body: String,
    pub capture: FfiPadCapturedComment,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPadCommitReviewRequest {
    pub binding: FfiPadNoteBinding,
    pub incarnation: String,
    pub attempt: String,
    pub entries: Vec<FfiPadReviewEntry>,
    pub comments: Vec<FfiPadReviewNewComment>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPadCommitReviewResponse {
    pub binding: FfiPadNoteBinding,
    pub incarnation: String,
    pub path: String,
    pub created: HashMap<String, String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct FfiPadThread {
    pub id: String,
    pub created_at_ms: i64,
    pub resolved_anchor: FfiPadResolvedAnchor,
    pub messages: Vec<FfiPadMessage>,
    pub question: Option<FfiPadQuestion>,
}

#[derive(Deserialize)]
struct WireListThreadsResult {
    threads: Vec<FfiPadThread>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPadCreateThreadResult {
    pub thread_id: String,
}

#[derive(Deserialize)]
struct WireBoundResult<T> {
    binding: FfiPadNoteBinding,
    incarnation: String,
    path: String,
    result: T,
}

#[derive(Deserialize)]
struct WireProjectionResult {
    threads: Vec<FfiPadProjectedThread>,
    placements: HashMap<String, FfiPadResolvedAnchor>,
    text_revision: Option<Vec<u8>>,
    markdown: Option<String>,
}

#[derive(Deserialize)]
struct WireCommitReviewResult {
    created: HashMap<String, String>,
}

#[derive(Deserialize)]
struct WireCreateThreadResult {
    thread_id: String,
}

#[derive(uniffi::Object)]
pub struct PadStore {
    peer: Arc<LocalNotes>,
}

#[uniffi::export]
impl PadStore {
    pub fn document_revision(&self, _logical_path: String) -> u64 {
        self.peer
            .store_lock()
            .map(|store| store.commit_seq())
            .unwrap_or(0)
    }

    pub fn review_projection(
        &self,
        logical_path: String,
        request: FfiPadProjectionRequest,
        author: String,
        role: String,
    ) -> Result<FfiPadProjectionResponse, PadError> {
        let payload = serde_json::json!({
            "_spiti_note_action": {
                "binding": request.binding,
                "expectedDocument": request.expected_document,
                "payload": {
                    "document": request.basis_document,
                    "text_revision": request.text_revision,
                    "anchors": request.anchors,
                }
            }
        });
        let result = self.peer.execute_plugin_note_action(
            &logical_path,
            "pad",
            "review-projection",
            payload,
            author,
            role,
            None,
        )?;
        let decoded: WireBoundResult<WireProjectionResult> = serde_json::from_value(result.payload)
            .map_err(|e| PadError::ProviderFailure {
                detail: format!("failed to decode pad review projection: {e}"),
            })?;
        Ok(FfiPadProjectionResponse {
            binding: decoded.binding,
            incarnation: decoded.incarnation,
            path: decoded.path,
            threads: decoded.result.threads,
            placements: decoded.result.placements,
            text_revision: decoded.result.text_revision,
            markdown: decoded.result.markdown,
        })
    }

    pub fn capture_comment(
        &self,
        logical_path: String,
        request: FfiPadCaptureCommentRequest,
        author: String,
        role: String,
    ) -> Result<FfiPadCaptureCommentResponse, PadError> {
        let payload = serde_json::json!({
            "_spiti_note_action": {
                "binding": request.binding,
                "expectedDocument": request.expected_document,
                "payload": {
                    "utf16_start": request.utf16_start,
                    "utf16_end": request.utf16_end,
                    "body_offset": request.body_offset,
                    "displayed_body": request.displayed_body,
                }
            }
        });
        let result = self.peer.execute_plugin_note_action(
            &logical_path,
            "pad",
            "capture-comment",
            payload,
            author,
            role,
            None,
        )?;
        let decoded: WireBoundResult<FfiPadCapturedComment> =
            serde_json::from_value(result.payload).map_err(|e| PadError::ProviderFailure {
                detail: format!("failed to decode pad captured comment: {e}"),
            })?;
        Ok(FfiPadCaptureCommentResponse {
            binding: decoded.binding,
            incarnation: decoded.incarnation,
            path: decoded.path,
            capture: decoded.result,
        })
    }

    pub fn commit_review(
        &self,
        logical_path: String,
        request: FfiPadCommitReviewRequest,
        author: String,
        role: String,
    ) -> Result<FfiPadCommitReviewResponse, PadError> {
        let payload = serde_json::json!({
            "_spiti_note_action": {
                "binding": request.binding,
                "incarnation": request.incarnation,
                "attempt": request.attempt,
                "payload": {
                    "entries": request.entries,
                    "comments": request.comments,
                }
            }
        });
        let result = self.peer.execute_plugin_note_action(
            &logical_path,
            "pad",
            "commit-review",
            payload,
            author,
            role,
            None,
        )?;
        let decoded: WireBoundResult<WireCommitReviewResult> =
            serde_json::from_value(result.payload).map_err(|e| PadError::ProviderFailure {
                detail: format!("failed to decode pad commit review response: {e}"),
            })?;
        Ok(FfiPadCommitReviewResponse {
            binding: decoded.binding,
            incarnation: decoded.incarnation,
            path: decoded.path,
            created: decoded.result.created,
        })
    }

    pub fn create_thread(
        &self,
        logical_path: String,
        utf16_start: u32,
        utf16_end: u32,
        body: Option<String>,
        author: String,
        role: String,
    ) -> Result<FfiPadCreateThreadResult, PadError> {
        let mut map = serde_json::Map::new();
        map.insert("utf16_start".into(), serde_json::json!(utf16_start));
        map.insert("utf16_end".into(), serde_json::json!(utf16_end));
        if let Some(body) = body {
            map.insert("body".into(), serde_json::json!(body));
        }
        let result = self.peer.execute_plugin_note_action(
            &logical_path,
            "pad",
            "create",
            serde_json::Value::Object(map),
            author,
            role,
            None,
        )?;
        let decoded: WireCreateThreadResult =
            serde_json::from_value(result.payload).map_err(|e| PadError::ProviderFailure {
                detail: format!("failed to decode pad create result: {e}"),
            })?;
        Ok(FfiPadCreateThreadResult {
            thread_id: decoded.thread_id,
        })
    }

    pub fn list_threads(
        &self,
        logical_path: String,
        author: String,
        role: String,
    ) -> Result<Vec<FfiPadThread>, PadError> {
        let result = self.peer.execute_plugin_note_action(
            &logical_path,
            "pad",
            "list",
            serde_json::json!({}),
            author,
            role,
            None,
        )?;
        let decoded: WireListThreadsResult =
            serde_json::from_value(result.payload).map_err(|e| PadError::ProviderFailure {
                detail: format!("failed to decode pad list result: {e}"),
            })?;
        Ok(decoded.threads)
    }

    pub fn reply_thread(
        &self,
        logical_path: String,
        thread_id: String,
        body: String,
        author: String,
        role: String,
    ) -> Result<FfiPadThread, PadError> {
        let payload = serde_json::json!({
            "thread_id": thread_id,
            "body": body,
        });
        let result = self.peer.execute_plugin_note_action(
            &logical_path,
            "pad",
            "reply",
            payload,
            author,
            role,
            None,
        )?;
        #[derive(Deserialize)]
        struct WireReplyThreadResult {
            thread: FfiPadThread,
        }
        let decoded: WireReplyThreadResult =
            serde_json::from_value(result.payload).map_err(|e| PadError::ProviderFailure {
                detail: format!("failed to decode pad reply result: {e}"),
            })?;
        Ok(decoded.thread)
    }

    pub fn create_question(
        &self,
        logical_path: String,
        utf16_start: u32,
        utf16_end: u32,
        prompt: String,
        options: Vec<String>,
        author: String,
        role: String,
    ) -> Result<FfiPadCreateThreadResult, PadError> {
        let option_objs: Vec<serde_json::Value> = options
            .into_iter()
            .map(|wording| serde_json::json!({ "wording": wording }))
            .collect();
        let payload = serde_json::json!({
            "body": prompt,
            "question": { "options": option_objs },
            "utf16_start": utf16_start,
            "utf16_end": utf16_end,
        });
        let result = self.peer.execute_plugin_note_action(
            &logical_path,
            "pad",
            "create",
            payload,
            author,
            role,
            None,
        )?;
        let decoded: WireCreateThreadResult =
            serde_json::from_value(result.payload).map_err(|e| PadError::ProviderFailure {
                detail: format!("failed to decode pad create_question result: {e}"),
            })?;
        Ok(FfiPadCreateThreadResult {
            thread_id: decoded.thread_id,
        })
    }

    pub fn delete_thread(
        &self,
        logical_path: String,
        thread_id: String,
        author: String,
        role: String,
    ) -> Result<(), PadError> {
        let payload = serde_json::json!({ "thread_id": thread_id });
        self.peer.execute_plugin_note_action(
            &logical_path,
            "pad",
            "delete",
            payload,
            author,
            role,
            None,
        )?;
        Ok(())
    }
}

// MARK: - MosaicoClient (Typed UniFFI)

#[derive(Debug, Clone, thiserror::Error, uniffi::Error)]
pub enum MosaicoError {
    #[error("not found: {detail}")]
    NotFound { detail: String },
    #[error("invalid config: {detail}")]
    InvalidConfig { detail: String },
    #[error("invalid input: {detail}")]
    InvalidInput { detail: String },
    #[error("conflict: {detail}")]
    Conflict { detail: String },
    #[error("provider failure: {detail}")]
    ProviderFailure { detail: String },
}

impl From<ExtensionError> for MosaicoError {
    fn from(error: ExtensionError) -> Self {
        match error {
            ExtensionError::NotFound(detail) => Self::NotFound { detail },
            ExtensionError::InvalidConfig(detail) => Self::InvalidConfig { detail },
            ExtensionError::InvalidInput(detail) | ExtensionError::InvalidAction(detail) => {
                Self::InvalidInput { detail }
            }
            ExtensionError::CapabilityDenied(detail) => Self::InvalidInput { detail },
            ExtensionError::ProviderFailure(detail) => Self::ProviderFailure { detail },
        }
    }
}

impl From<FfiPluginError> for MosaicoError {
    fn from(error: FfiPluginError) -> Self {
        match error {
            FfiPluginError::NotFound { detail } => Self::NotFound { detail },
            FfiPluginError::Conflict { detail } => Self::Conflict { detail },
            FfiPluginError::InvalidConfig { detail } => Self::InvalidConfig { detail },
            FfiPluginError::InvalidAction { detail } => Self::InvalidInput { detail },
            FfiPluginError::CapabilityDenied { detail } => Self::InvalidInput { detail },
            FfiPluginError::ProviderFailure { detail } => Self::ProviderFailure { detail },
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoQuestionOption {
    pub id: String,
    pub title: String,
    pub description: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoQuestion {
    pub id: String,
    pub kind: String,
    pub short_title: String,
    pub title: String,
    pub description: Option<String>,
    pub options: Vec<FfiMosaicoQuestionOption>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct FfiMosaicoQuestionAnswer {
    pub question_id: String,
    pub values: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoAnswerSummary {
    pub event_id: String,
    pub author: String,
    pub created_at: u64,
    pub answers: Vec<FfiMosaicoQuestionAnswer>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoMessage {
    pub id: String,
    pub from: String,
    pub is_self: bool,
    pub recipients: Vec<String>,
    pub body: String,
    pub created_at: u64,
    pub questions: Vec<FfiMosaicoQuestion>,
    pub answer: Option<FfiMosaicoAnswerSummary>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoSessionSummary {
    pub handle: String,
    pub agent: String,
    pub state: String,
    pub title: String,
    pub activity: String,
    pub host: String,
    pub running: bool,
    pub channels: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoPermanentAgent {
    pub slug: String,
    pub harness: String,
    pub use_criteria: String,
    pub source_kind: Option<String>,
    pub description: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoChannelPayload {
    pub channel: String,
    pub about: String,
    pub online_agents: Vec<FfiMosaicoSessionSummary>,
    pub messages: Vec<FfiMosaicoMessage>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoChannelResource {
    pub payload: FfiMosaicoChannelPayload,
    pub cursor: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoSessionPayload {
    pub handle: String,
    pub agent: String,
    pub state: String,
    pub title: String,
    pub activity: String,
    pub host: String,
    pub channels: Vec<String>,
    pub messages: Vec<FfiMosaicoMessage>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoSessionResource {
    pub payload: FfiMosaicoSessionPayload,
    pub cursor: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoRosterPayload {
    pub workspace: Option<String>,
    pub sessions: Vec<FfiMosaicoSessionSummary>,
    pub permanent_agents: Vec<FfiMosaicoPermanentAgent>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoCatalogChannel {
    pub path: String,
    pub workspace: String,
    pub about: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoCatalog {
    pub workspaces: Vec<String>,
    pub channels: Vec<FfiMosaicoCatalogChannel>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoSessionPropertyState {
    pub unanswered_questions: Option<bool>,
    pub unanswered_count: u32,
    pub complete: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoSessionPropertiesDelta {
    pub revision: u64,
    pub full_snapshot: bool,
    pub changed: HashMap<String, FfiMosaicoSessionPropertyState>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct FfiMosaicoActionDefinition {
    pub id: String,
    pub title: String,
    pub prompt: String,
    pub ask_question: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoAskPromptSpec {
    pub key: String,
    pub question: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoActionInspection {
    pub action: FfiMosaicoActionDefinition,
    pub ask_prompts: Vec<FfiMosaicoAskPromptSpec>,
    pub uses_selection: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoActionProjectionDelta {
    pub revision: u64,
    pub full_snapshot: bool,
    pub actions: Vec<FfiMosaicoActionInspection>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoChannelActionResult {
    pub updated: Option<FfiMosaicoChannelPayload>,
    pub cursor: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMosaicoSessionActionResult {
    pub updated: Option<FfiMosaicoSessionPayload>,
    pub cursor: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct FfiMosaicoMountFilterSelections {
    pub include_workspaces: Vec<String>,
    pub exclude_workspaces: Vec<String>,
    pub include_channels: Vec<String>,
    pub exclude_channels: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct FfiMosaicoMountFilters {
    pub workspace: Option<String>,
    pub include_workspaces: Vec<String>,
    pub exclude_workspaces: Vec<String>,
    pub include_channels: Vec<String>,
    pub exclude_channels: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct FfiMosaicoMountFilterEdit {
    pub filter: String,
    pub value: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct FfiMosaicoPickerItem {
    pub id: String,
    pub value: String,
    pub description: String,
    pub selected: bool,
    pub available: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize, uniffi::Record)]
pub struct FfiMosaicoMountFilterState {
    pub selections: FfiMosaicoMountFilterSelections,
    pub rows: HashMap<String, Vec<FfiMosaicoPickerItem>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, uniffi::Record)]
pub struct FfiMosaicoMountDraft {
    pub view: String,
    pub include_stopped_sessions: bool,
    pub selections: FfiMosaicoMountFilterSelections,
}

#[cfg(feature = "bundled-plugins")]
mod mosaico_conv {
    use super::*;
    use spiti_plugin_mosaico::actions::{
        ActionInspection, MosaicoAction, MosaicoActionProjectionDeltaDto,
    };
    use spiti_plugin_mosaico::provider::{
        MosaicoCatalogDto, MosaicoChannelPayloadDto, MosaicoMessageDto, MosaicoPermanentAgentDto,
        MosaicoRosterPayloadDto, MosaicoSessionPayloadDto, MosaicoSessionSummaryDto,
    };
    use spiti_plugin_mosaico::roster::MosaicoSessionPropertiesDeltaDto;

    pub fn map_message(msg: MosaicoMessageDto) -> FfiMosaicoMessage {
        let questions = msg
            .questions
            .into_iter()
            .filter_map(|q| serde_json::to_value(&q).ok())
            .filter_map(|val| {
                let obj = val.as_object()?;
                let id = obj.get("id")?.as_str()?.to_string();
                let kind = obj.get("kind")?.as_str()?.to_string();
                let short_title = obj
                    .get("short_title")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let title = obj.get("title")?.as_str()?.to_string();
                let description = obj
                    .get("description")
                    .and_then(|v| v.as_str())
                    .map(ToString::to_string);
                let options = obj
                    .get("options")
                    .and_then(|v| v.as_array())
                    .map(|arr| {
                        arr.iter()
                            .filter_map(|o| {
                                let o_obj = o.as_object()?;
                                Some(FfiMosaicoQuestionOption {
                                    id: o_obj.get("id")?.as_str()?.to_string(),
                                    title: o_obj.get("title")?.as_str()?.to_string(),
                                    description: o_obj
                                        .get("description")
                                        .and_then(|v| v.as_str())
                                        .map(ToString::to_string),
                                })
                            })
                            .collect()
                    })
                    .unwrap_or_default();
                Some(FfiMosaicoQuestion {
                    id,
                    kind,
                    short_title,
                    title,
                    description,
                    options,
                })
            })
            .collect();

        let answer = msg
            .answer
            .and_then(|ans| serde_json::to_value(&ans).ok())
            .and_then(|val| {
                let obj = val.as_object()?;
                let event_id = obj.get("event_id")?.as_str()?.to_string();
                let author = obj.get("author")?.as_str()?.to_string();
                let created_at = obj.get("created_at")?.as_u64()?;
                let answers = obj
                    .get("answers")
                    .and_then(|v| v.as_array())
                    .map(|arr| {
                        arr.iter()
                            .filter_map(|a| {
                                serde_json::from_value::<FfiMosaicoQuestionAnswer>(a.clone()).ok()
                            })
                            .collect()
                    })
                    .unwrap_or_default();
                Some(FfiMosaicoAnswerSummary {
                    event_id,
                    author,
                    created_at,
                    answers,
                })
            });

        FfiMosaicoMessage {
            id: msg.id,
            from: msg.from,
            is_self: msg.is_self,
            recipients: msg.recipients,
            body: msg.body,
            created_at: msg.created_at,
            questions,
            answer,
        }
    }

    pub fn map_session_summary(s: MosaicoSessionSummaryDto) -> FfiMosaicoSessionSummary {
        FfiMosaicoSessionSummary {
            handle: s.handle,
            agent: s.agent,
            state: s.state,
            title: s.title,
            activity: s.activity,
            host: s.host,
            running: s.running,
            channels: s.channels,
        }
    }

    pub fn map_permanent_agent(a: MosaicoPermanentAgentDto) -> FfiMosaicoPermanentAgent {
        FfiMosaicoPermanentAgent {
            slug: a.slug,
            harness: a.harness,
            use_criteria: a.use_criteria,
            source_kind: (!a.source_kind.is_empty()).then_some(a.source_kind),
            description: (!a.description.is_empty()).then_some(a.description),
        }
    }

    pub fn map_channel(c: MosaicoChannelPayloadDto) -> FfiMosaicoChannelPayload {
        FfiMosaicoChannelPayload {
            channel: c.channel,
            about: c.about,
            online_agents: c
                .online_agents
                .into_iter()
                .map(map_session_summary)
                .collect(),
            messages: c.messages.into_iter().map(map_message).collect(),
        }
    }

    pub fn map_session(s: MosaicoSessionPayloadDto) -> FfiMosaicoSessionPayload {
        FfiMosaicoSessionPayload {
            handle: s.handle,
            agent: s.agent,
            state: s.state,
            title: s.title,
            activity: s.activity,
            host: s.host,
            channels: s.channels,
            messages: s.messages.into_iter().map(map_message).collect(),
        }
    }

    pub fn map_roster(r: MosaicoRosterPayloadDto) -> FfiMosaicoRosterPayload {
        FfiMosaicoRosterPayload {
            workspace: r.workspace,
            sessions: r.sessions.into_iter().map(map_session_summary).collect(),
            permanent_agents: r
                .permanent_agents
                .into_iter()
                .map(map_permanent_agent)
                .collect(),
        }
    }

    pub fn map_catalog(c: MosaicoCatalogDto) -> FfiMosaicoCatalog {
        FfiMosaicoCatalog {
            workspaces: c.workspaces,
            channels: c
                .channels
                .into_iter()
                .map(|ch| FfiMosaicoCatalogChannel {
                    path: ch.path,
                    workspace: ch.workspace,
                    about: ch.about,
                })
                .collect(),
        }
    }

    pub fn map_session_props_delta(
        d: MosaicoSessionPropertiesDeltaDto,
    ) -> FfiMosaicoSessionPropertiesDelta {
        FfiMosaicoSessionPropertiesDelta {
            revision: d.revision,
            full_snapshot: d.full_snapshot,
            changed: d
                .changed
                .into_iter()
                .map(|(k, v)| {
                    (
                        k,
                        FfiMosaicoSessionPropertyState {
                            unanswered_questions: v.unanswered_questions,
                            unanswered_count: v.unanswered_count as u32,
                            complete: v.complete,
                        },
                    )
                })
                .collect(),
        }
    }

    pub fn map_action_def(a: MosaicoAction) -> FfiMosaicoActionDefinition {
        FfiMosaicoActionDefinition {
            id: a.id,
            title: a.title,
            prompt: a.prompt,
            ask_question: a.ask_question,
        }
    }

    pub fn map_action_inspection(i: ActionInspection) -> FfiMosaicoActionInspection {
        FfiMosaicoActionInspection {
            action: map_action_def(i.action),
            ask_prompts: i
                .ask_prompts
                .into_iter()
                .map(|p| FfiMosaicoAskPromptSpec {
                    key: p.key,
                    question: p.question,
                })
                .collect(),
            uses_selection: i.uses_selection,
        }
    }

    pub fn map_action_projection_delta(
        d: MosaicoActionProjectionDeltaDto,
    ) -> FfiMosaicoActionProjectionDelta {
        FfiMosaicoActionProjectionDelta {
            revision: d.revision,
            full_snapshot: d.full_snapshot,
            actions: d.actions.into_iter().map(map_action_inspection).collect(),
        }
    }
}

#[derive(uniffi::Object)]
pub struct MosaicoClient {
    peer: Arc<LocalNotes>,
    #[cfg(feature = "bundled-plugins")]
    mosaico: Option<Arc<spiti_plugin_mosaico::MosaicoPlugin>>,
}

impl MosaicoClient {
    #[cfg(feature = "bundled-plugins")]
    fn require_mosaico(&self) -> Result<&Arc<spiti_plugin_mosaico::MosaicoPlugin>, MosaicoError> {
        self.mosaico.as_ref().ok_or_else(|| MosaicoError::NotFound {
            detail: "Mosaico module is not available in this build".into(),
        })
    }
}

impl MosaicoClient {
    #[cfg(feature = "bundled-plugins")]
    fn resolve_mosaico_mount(
        &self,
        logical_path: &str,
    ) -> Result<(MountContext, String), MosaicoError> {
        let lp = LogicalPath::parse(logical_path).map_err(|_| MosaicoError::InvalidInput {
            detail: format!("invalid logical path: {logical_path}"),
        })?;
        let (paths, config, group_id) = self.peer.snapshot_namespace_inputs()?;
        let resolver = PathResolver::new(&paths);
        let router =
            NamespaceRouter::new(&resolver, &config, self.peer.plugin_registry(), group_id);
        let (provider, ctx, _mount_root, rel_path) = router.resolve_provider(&lp)?;
        if provider.module_id() != "mosaico" {
            return Err(MosaicoError::NotFound {
                detail: format!("path `{logical_path}` is not a Mosaico mount"),
            });
        }
        Ok((ctx, rel_path))
    }

    #[cfg(feature = "bundled-plugins")]
    fn mutate_mosaico_settings(
        &self,
        mutation_id: &str,
        params_json: &str,
    ) -> Result<(), MosaicoError> {
        let mosaico = self.require_mosaico()?;
        self.peer.mutate_root_settings_map(
            |e| MosaicoError::ProviderFailure {
                detail: e.to_string(),
            },
            |existing| {
                let current = existing
                    .get("plugins")
                    .and_then(|v| v.as_object())
                    .and_then(|p| p.get("settings"))
                    .and_then(|v| v.as_object())
                    .and_then(|s| s.get("mosaico"))
                    .and_then(|v| v.as_object())
                    .map(|m| JsonObject::from_map(m.clone()));
                let next =
                    mosaico.mutate_actions_settings(mutation_id, params_json, current.as_ref())?;
                Ok(set_plugin_settings_in_root_map(existing, "mosaico", next)?)
            },
        )?;
        let _ = self.peer.ensure_local_settings_hydrated();
        Ok(())
    }
}

#[uniffi::export]
impl MosaicoClient {
    pub fn update_local_config(
        &self,
        relay: Option<String>,
        nsec: Option<String>,
    ) -> Result<(), MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            self.require_mosaico()?
                .update_local_config_typed(relay, nsec)?;
            Ok(())
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = (relay, nsec);
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub fn load_catalog(&self, relay: Option<String>) -> Result<FfiMosaicoCatalog, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let catalog = self
                .require_mosaico()?
                .load_catalog_typed(relay.as_deref())?;
            Ok(mosaico_conv::map_catalog(catalog))
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = relay;
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub fn edit_mount_filters(
        &self,
        filters: FfiMosaicoMountFilters,
        catalog: FfiMosaicoCatalog,
        edit: Option<FfiMosaicoMountFilterEdit>,
    ) -> Result<FfiMosaicoMountFilterState, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let catalog_json = serde_json::json!({
                "workspaces": catalog.workspaces,
                "channels": catalog.channels.into_iter().map(|ch| serde_json::json!({
                    "path": ch.path,
                    "workspace": ch.workspace,
                    "about": ch.about,
                })).collect::<Vec<_>>(),
            });
            let params = serde_json::json!({
                "filters": filters,
                "catalog": catalog_json,
                "edit": edit,
            });
            let params_str =
                serde_json::to_string(&params).map_err(|e| MosaicoError::InvalidInput {
                    detail: e.to_string(),
                })?;
            let bytes = self
                .require_mosaico()?
                .edit_mount_filters_json(&params_str)?;
            serde_json::from_slice(&bytes).map_err(|e| MosaicoError::ProviderFailure {
                detail: format!("failed to decode mount filter state: {e}"),
            })
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = (filters, catalog, edit);
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub fn save_mount_options(
        &self,
        expected_group_id: String,
        original: Option<FfiMountBinding>,
        path: Option<String>,
        draft: FfiMosaicoMountDraft,
    ) -> Result<FfiMountBinding, MosaicoError> {
        let edits_json = serde_json::to_string(&draft).map_err(|e| MosaicoError::InvalidInput {
            detail: e.to_string(),
        })?;
        Ok(self.peer.save_plugin_mount_options(
            expected_group_id,
            "mosaico".into(),
            original,
            path,
            edits_json,
        )?)
    }

    pub fn read_roster(
        &self,
        logical_path: String,
    ) -> Result<FfiMosaicoRosterPayload, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let (ctx, rel_path) = self.resolve_mosaico_mount(&logical_path)?;
            let resource = self
                .require_mosaico()?
                .provider()
                .read_mounted(&ctx, &rel_path)?;
            let dto: spiti_plugin_mosaico::provider::MosaicoRosterPayloadDto =
                serde_json::from_slice(&resource.bytes).map_err(|e| {
                    MosaicoError::ProviderFailure {
                        detail: format!("failed to decode roster payload: {e}"),
                    }
                })?;
            Ok(mosaico_conv::map_roster(dto))
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = logical_path;
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub fn read_session(
        &self,
        logical_path: String,
    ) -> Result<FfiMosaicoSessionResource, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let (ctx, rel_path) = self.resolve_mosaico_mount(&logical_path)?;
            let resource = self
                .require_mosaico()?
                .provider()
                .read_mounted(&ctx, &rel_path)?;
            let dto: spiti_plugin_mosaico::provider::MosaicoSessionPayloadDto =
                serde_json::from_slice(&resource.bytes).map_err(|e| {
                    MosaicoError::ProviderFailure {
                        detail: format!("failed to decode session payload: {e}"),
                    }
                })?;
            Ok(FfiMosaicoSessionResource {
                payload: mosaico_conv::map_session(dto),
                cursor: resource.cursor,
            })
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = logical_path;
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub fn read_channel_mounted(
        &self,
        logical_path: String,
    ) -> Result<FfiMosaicoChannelResource, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let (ctx, rel_path) = self.resolve_mosaico_mount(&logical_path)?;
            let resource = self
                .require_mosaico()?
                .provider()
                .read_mounted(&ctx, &rel_path)?;
            let dto: spiti_plugin_mosaico::provider::MosaicoChannelPayloadDto =
                serde_json::from_slice(&resource.bytes).map_err(|e| {
                    MosaicoError::ProviderFailure {
                        detail: format!("failed to decode mounted channel payload: {e}"),
                    }
                })?;
            Ok(FfiMosaicoChannelResource {
                payload: mosaico_conv::map_channel(dto),
                cursor: resource.cursor,
            })
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = logical_path;
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub fn read_channel_direct(
        &self,
        channel: String,
        relay: Option<String>,
    ) -> Result<FfiMosaicoChannelResource, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let (dto, cursor) = self
                .require_mosaico()?
                .read_direct_channel_typed(&channel, relay.as_deref())?;
            Ok(FfiMosaicoChannelResource {
                payload: mosaico_conv::map_channel(dto),
                cursor: Some(cursor),
            })
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = (channel, relay);
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub fn read_channel_delta_direct(
        &self,
        channel: String,
        relay: Option<String>,
        since_created_at: u64,
    ) -> Result<FfiMosaicoChannelResource, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let (dto, cursor) = self.require_mosaico()?.read_direct_channel_delta_typed(
                &channel,
                relay.as_deref(),
                since_created_at,
            )?;
            Ok(FfiMosaicoChannelResource {
                payload: mosaico_conv::map_channel(dto),
                cursor: Some(cursor),
            })
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = (channel, relay, since_created_at);
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub fn send_session_reply(
        &self,
        logical_path: String,
        target: String,
        message: String,
    ) -> Result<FfiMosaicoSessionActionResult, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let payload_json =
                serde_json::json!({ "target": target, "message": message }).to_string();
            let (ctx, rel_path) = self.resolve_mosaico_mount(&logical_path)?;
            let result = self.require_mosaico()?.provider().invoke_mounted(
                &ctx,
                &rel_path,
                "send_to_session",
                &payload_json,
            )?;
            let (updated, cursor) = match result.updated_payload {
                Some(payload) => {
                    let dto: spiti_plugin_mosaico::provider::MosaicoSessionPayloadDto =
                        serde_json::from_slice(&payload.bytes).map_err(|e| {
                            MosaicoError::ProviderFailure {
                                detail: format!("failed to decode session reply payload: {e}"),
                            }
                        })?;
                    (Some(mosaico_conv::map_session(dto)), payload.cursor)
                }
                None => (None, None),
            };
            Ok(FfiMosaicoSessionActionResult { updated, cursor })
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = (logical_path, target, message);
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub fn answer_session_question(
        &self,
        logical_path: String,
        question_event_id: String,
        answers: Vec<FfiMosaicoQuestionAnswer>,
    ) -> Result<FfiMosaicoSessionActionResult, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let payload_json = serde_json::json!({
                "question_event_id": question_event_id,
                "answers": answers,
            })
            .to_string();
            let (ctx, rel_path) = self.resolve_mosaico_mount(&logical_path)?;
            let result = self.require_mosaico()?.provider().invoke_mounted(
                &ctx,
                &rel_path,
                "answer_question",
                &payload_json,
            )?;
            let (updated, cursor) = match result.updated_payload {
                Some(payload) => {
                    let dto: spiti_plugin_mosaico::provider::MosaicoSessionPayloadDto =
                        serde_json::from_slice(&payload.bytes).map_err(|e| {
                            MosaicoError::ProviderFailure {
                                detail: format!("failed to decode session answer payload: {e}"),
                            }
                        })?;
                    (Some(mosaico_conv::map_session(dto)), payload.cursor)
                }
                None => (None, None),
            };
            Ok(FfiMosaicoSessionActionResult { updated, cursor })
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = (logical_path, question_event_id, answers);
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub fn send_channel_reply_mounted(
        &self,
        logical_path: String,
        target: String,
        message: String,
    ) -> Result<FfiMosaicoChannelActionResult, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let payload_json =
                serde_json::json!({ "target": target, "message": message }).to_string();
            let (ctx, rel_path) = self.resolve_mosaico_mount(&logical_path)?;
            let result = self.require_mosaico()?.provider().invoke_mounted(
                &ctx,
                &rel_path,
                "send_to_session",
                &payload_json,
            )?;
            let (updated, cursor) = match result.updated_payload {
                Some(payload) => {
                    let dto: spiti_plugin_mosaico::provider::MosaicoChannelPayloadDto =
                        serde_json::from_slice(&payload.bytes).map_err(|e| {
                            MosaicoError::ProviderFailure {
                                detail: format!("failed to decode channel reply payload: {e}"),
                            }
                        })?;
                    (Some(mosaico_conv::map_channel(dto)), payload.cursor)
                }
                None => (None, None),
            };
            Ok(FfiMosaicoChannelActionResult { updated, cursor })
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = (logical_path, target, message);
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub fn answer_channel_question_mounted(
        &self,
        logical_path: String,
        question_event_id: String,
        answers: Vec<FfiMosaicoQuestionAnswer>,
    ) -> Result<FfiMosaicoChannelActionResult, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let payload_json = serde_json::json!({
                "question_event_id": question_event_id,
                "answers": answers,
            })
            .to_string();
            let (ctx, rel_path) = self.resolve_mosaico_mount(&logical_path)?;
            let result = self.require_mosaico()?.provider().invoke_mounted(
                &ctx,
                &rel_path,
                "answer_question",
                &payload_json,
            )?;
            let (updated, cursor) = match result.updated_payload {
                Some(payload) => {
                    let dto: spiti_plugin_mosaico::provider::MosaicoChannelPayloadDto =
                        serde_json::from_slice(&payload.bytes).map_err(|e| {
                            MosaicoError::ProviderFailure {
                                detail: format!("failed to decode channel answer payload: {e}"),
                            }
                        })?;
                    (Some(mosaico_conv::map_channel(dto)), payload.cursor)
                }
                None => (None, None),
            };
            Ok(FfiMosaicoChannelActionResult { updated, cursor })
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = (logical_path, question_event_id, answers);
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub fn send_channel_reply_direct(
        &self,
        channel: String,
        relay: Option<String>,
        target: String,
        message: String,
    ) -> Result<FfiMosaicoChannelActionResult, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let params_json = serde_json::json!({
                "channel": channel,
                "relay": relay,
                "target": target,
                "message": message,
            })
            .to_string();
            let result = self
                .require_mosaico()?
                .invoke_direct_channel_typed("send_to_session", &params_json)?;
            let (updated, cursor) = match result.updated_payload {
                Some(payload) => {
                    let dto: spiti_plugin_mosaico::provider::MosaicoChannelPayloadDto =
                        serde_json::from_slice(&payload.bytes).map_err(|e| {
                            MosaicoError::ProviderFailure {
                                detail: format!(
                                    "failed to decode direct channel reply payload: {e}"
                                ),
                            }
                        })?;
                    (Some(mosaico_conv::map_channel(dto)), payload.cursor)
                }
                None => (None, None),
            };
            Ok(FfiMosaicoChannelActionResult { updated, cursor })
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = (channel, relay, target, message);
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub fn answer_channel_question_direct(
        &self,
        channel: String,
        relay: Option<String>,
        question_event_id: String,
        answers: Vec<FfiMosaicoQuestionAnswer>,
    ) -> Result<FfiMosaicoChannelActionResult, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let params_json = serde_json::json!({
                "channel": channel,
                "relay": relay,
                "question_event_id": question_event_id,
                "answers": answers,
            })
            .to_string();
            let result = self
                .require_mosaico()?
                .invoke_direct_channel_typed("answer_question", &params_json)?;
            let (updated, cursor) = match result.updated_payload {
                Some(payload) => {
                    let dto: spiti_plugin_mosaico::provider::MosaicoChannelPayloadDto =
                        serde_json::from_slice(&payload.bytes).map_err(|e| {
                            MosaicoError::ProviderFailure {
                                detail: format!(
                                    "failed to decode direct channel answer payload: {e}"
                                ),
                            }
                        })?;
                    (Some(mosaico_conv::map_channel(dto)), payload.cursor)
                }
                None => (None, None),
            };
            Ok(FfiMosaicoChannelActionResult { updated, cursor })
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = (channel, relay, question_event_id, answers);
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub fn set_note_enabled(
        &self,
        logical_path: String,
        enabled: bool,
        author: String,
    ) -> Result<(), MosaicoError> {
        let payload = serde_json::json!({ "enabled": enabled });
        self.peer.execute_plugin_note_action(
            &logical_path,
            "mosaico",
            "set_enabled",
            payload,
            author,
            "human".into(),
            None,
        )?;
        Ok(())
    }

    pub fn set_note_agent(
        &self,
        logical_path: String,
        agent: Option<String>,
        author: String,
    ) -> Result<(), MosaicoError> {
        let payload = serde_json::json!({ "agent": agent });
        self.peer.execute_plugin_note_action(
            &logical_path,
            "mosaico",
            "set_agent",
            payload,
            author,
            "human".into(),
            None,
        )?;
        Ok(())
    }

    pub fn send_headless_action(
        &self,
        logical_path: String,
        action_id: String,
        payload_json: String,
        invocation_context_json: Option<String>,
    ) -> Result<String, MosaicoError> {
        let payload: serde_json::Value = if payload_json.trim().is_empty() {
            serde_json::Value::Object(serde_json::Map::new())
        } else {
            serde_json::from_str(&payload_json).map_err(|e| MosaicoError::InvalidInput {
                detail: format!("invalid payload_json: {e}"),
            })?
        };
        let invocation_context = match invocation_context_json {
            Some(ref raw) if !raw.trim().is_empty() => {
                let parsed: CommandInvocationContext =
                    serde_json::from_str(raw).map_err(|e| MosaicoError::InvalidInput {
                        detail: format!("invalid invocation_context_json: {e}"),
                    })?;
                Some(parsed)
            }
            _ => None,
        };
        let result = self.peer.execute_plugin_note_action(
            &logical_path,
            "mosaico",
            &action_id,
            payload,
            String::new(),
            "human".into(),
            invocation_context,
        )?;
        serde_json::to_string(&result.payload).map_err(|e| MosaicoError::ProviderFailure {
            detail: format!("failed to serialize note action result: {e}"),
        })
    }

    pub fn session_properties_delta(
        &self,
        handles: Vec<String>,
        since_revision: u64,
        relay: Option<String>,
    ) -> Result<FfiMosaicoSessionPropertiesDelta, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let delta = self.require_mosaico()?.session_properties_delta_typed(
                &handles,
                since_revision,
                relay.as_deref(),
            );
            Ok(mosaico_conv::map_session_props_delta(delta))
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = (handles, since_revision, relay);
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub fn actions_projection_delta(
        &self,
        since_revision: u64,
    ) -> Result<FfiMosaicoActionProjectionDelta, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let _ = self.peer.ensure_local_settings_hydrated();
            let delta = self
                .require_mosaico()?
                .actions_projection_delta_typed(since_revision)?;
            Ok(mosaico_conv::map_action_projection_delta(delta))
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = since_revision;
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub fn upsert_action(
        &self,
        action: FfiMosaicoActionDefinition,
        replacing_id: Option<String>,
    ) -> Result<(), MosaicoError> {
        let (mutation_id, params_json) = match replacing_id {
            Some(old_id) if !old_id.eq_ignore_ascii_case(&action.id) => (
                "rename_action",
                serde_json::json!({ "old_id": old_id, "action": action }).to_string(),
            ),
            _ => (
                "upsert_action",
                serde_json::to_string(&action).map_err(|e| MosaicoError::InvalidInput {
                    detail: e.to_string(),
                })?,
            ),
        };
        #[cfg(feature = "bundled-plugins")]
        {
            self.mutate_mosaico_settings(mutation_id, &params_json)
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = (mutation_id, params_json);
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub fn delete_action(&self, id: String) -> Result<(), MosaicoError> {
        let params_json = serde_json::json!({ "id": id }).to_string();
        #[cfg(feature = "bundled-plugins")]
        {
            self.mutate_mosaico_settings("delete_action", &params_json)
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = params_json;
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub fn inspect_invoked_action(
        &self,
        action_id: String,
        has_selection: bool,
    ) -> Result<FfiMosaicoActionInspection, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let _ = self.peer.ensure_local_settings_hydrated();
            let inspection = self
                .require_mosaico()?
                .inspect_invoked_action_typed(&action_id, has_selection)?;
            Ok(mosaico_conv::map_action_inspection(inspection))
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = (action_id, has_selection);
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub fn preview_action(
        &self,
        prompt: String,
        path: String,
        group: String,
        selection: Option<String>,
        selection_offset: Option<u32>,
        inputs: HashMap<String, String>,
    ) -> Result<String, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let btree: BTreeMap<String, String> = inputs.into_iter().collect();
            Ok(self.require_mosaico()?.preview_action_typed(
                &prompt,
                &path,
                &group,
                selection,
                selection_offset.map(|n| n as usize),
                btree,
            )?)
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = (prompt, path, group, selection, selection_offset, inputs);
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl MosaicoClient {
    pub async fn subscribe_roster(
        &self,
        observer: Arc<dyn crate::subscription::RevisionObserver>,
    ) -> Result<Arc<crate::subscription::StreamSubscription>, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let mosaico = Arc::clone(self.require_mosaico()?);
            let stream = tokio::task::spawn_blocking(move || mosaico.open_session_roster_stream())
                .await
                .map_err(|e| MosaicoError::ProviderFailure {
                    detail: format!("roster stream setup failed: {e}"),
                })?;
            Ok(crate::subscription::spawn_plugin_stream_subscription(
                stream, observer,
            ))
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = observer;
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub async fn subscribe_channel_direct(
        &self,
        channel: String,
        relay: Option<String>,
        observer: Arc<dyn crate::subscription::RevisionObserver>,
    ) -> Result<Arc<crate::subscription::StreamSubscription>, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let mosaico = Arc::clone(self.require_mosaico()?);
            let stream = tokio::task::spawn_blocking(move || {
                mosaico.open_direct_channel_stream(&channel, relay.as_deref())
            })
            .await
            .map_err(|e| MosaicoError::ProviderFailure {
                detail: format!("conversation stream setup failed: {e}"),
            })??;
            Ok(crate::subscription::spawn_plugin_stream_subscription(
                stream, observer,
            ))
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = (channel, relay, observer);
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }

    pub async fn subscribe_virtual_path(
        &self,
        logical_path: String,
        observer: Arc<dyn crate::subscription::RevisionObserver>,
    ) -> Result<Arc<crate::subscription::StreamSubscription>, MosaicoError> {
        #[cfg(feature = "bundled-plugins")]
        {
            let mosaico = Arc::clone(self.require_mosaico()?);
            let (ctx, rel_path) = self.resolve_mosaico_mount(&logical_path)?;
            let stream = tokio::task::spawn_blocking(move || {
                mosaico.provider().open_mounted_stream(&ctx, &rel_path)
            })
            .await
            .map_err(|e| MosaicoError::ProviderFailure {
                detail: format!("virtual stream setup failed: {e}"),
            })??;
            Ok(crate::subscription::spawn_plugin_stream_subscription(
                stream, observer,
            ))
        }
        #[cfg(not(feature = "bundled-plugins"))]
        {
            let _ = (logical_path, observer);
            Err(MosaicoError::NotFound {
                detail: "Mosaico module is not compiled".into(),
            })
        }
    }
}

// MARK: - Host Mounts, Snapshot & Note Action Infrastructure

#[derive(Debug, Clone, thiserror::Error, uniffi::Error)]
pub enum FfiPluginError {
    #[error("not found: {detail}")]
    NotFound { detail: String },
    #[error("conflict: {detail}")]
    Conflict { detail: String },
    #[error("capability denied: {detail}")]
    CapabilityDenied { detail: String },
    #[error("invalid config: {detail}")]
    InvalidConfig { detail: String },
    #[error("invalid action: {detail}")]
    InvalidAction { detail: String },
    #[error("provider failure: {detail}")]
    ProviderFailure { detail: String },
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiCommandOutputField {
    pub id: String,
    pub label: String,
    pub semantic_type: String,
    pub may_be_missing: bool,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiCompiledHeadlessAction {
    pub action_id: String,
    pub canonical_id: String,
    pub output_fields: Vec<FfiCommandOutputField>,
}

impl From<ExtensionError> for FfiPluginError {
    fn from(value: ExtensionError) -> Self {
        match value {
            ExtensionError::NotFound(detail) => Self::NotFound { detail },
            ExtensionError::CapabilityDenied(detail) => Self::CapabilityDenied { detail },
            ExtensionError::InvalidConfig(detail) => Self::InvalidConfig { detail },
            ExtensionError::InvalidInput(detail) | ExtensionError::InvalidAction(detail) => {
                Self::InvalidAction { detail }
            }
            ExtensionError::ProviderFailure(detail) => Self::ProviderFailure { detail },
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiPluginCapabilities {
    pub provides_paths: bool,
    pub supports_write_back: bool,
    pub provides_hooks: bool,
    pub provides_note_actions: bool,
}

impl From<ExtensionCapabilities> for FfiPluginCapabilities {
    fn from(c: ExtensionCapabilities) -> Self {
        Self {
            provides_paths: c.provides_paths,
            supports_write_back: c.supports_write_back,
            provides_hooks: c.provides_hooks,
            provides_note_actions: c.provides_note_actions,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiPluginPropertyDescriptor {
    pub plugin_id: String,
    pub key: String,
    pub label: String,
    pub property_type: FfiPropertyType,
    pub live_only: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiPluginNoteProperty {
    pub storage_path: String,
    pub plugin_id: String,
    pub key: String,
    pub label: String,
    pub value: String,
    pub property_type: FfiPropertyType,
}

/// Rust-internal parsed result of `LocalNotes::invoke_plugin_note_action_internal`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NoteActionExecutionResult {
    pub payload: serde_json::Value,
    pub did_mutate: bool,
    pub updated_properties: Vec<FfiPluginNoteProperty>,
    pub journaled: bool,
    pub delivery: Option<super::note_observation::FfiNoteObservationWatermark>,
    pub can_replay_delivery: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiPluginSyncNote {
    pub logical_path: String,
    pub storage_path: String,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiPluginSyncDelta {
    pub full_refresh: bool,
    pub changed_notes: Vec<FfiPluginSyncNote>,
    pub updated_properties: Vec<FfiPluginNoteProperty>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiPluginDescriptor {
    pub id: String,
    pub display_name: String,
    pub capabilities: FfiPluginCapabilities,
}

impl From<ExtensionDescriptor> for FfiPluginDescriptor {
    fn from(d: ExtensionDescriptor) -> Self {
        Self {
            id: d.id.to_string(),
            display_name: d.display_name.to_string(),
            capabilities: d.capabilities.into(),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiMountBinding {
    pub id: String,
    pub mount_path: Option<String>,
    pub pattern: Option<String>,
    pub plugin_id: String,
    pub options_json: String,
    #[uniffi(default = None)]
    pub source_token: Option<String>,
}

fn mount_source_token(group_id: &str, scope: &str) -> String {
    serde_json::json!([group_id, scope]).to_string()
}

/// Validates an exact mount path through the same parser as the stored binding.
#[uniffi::export]
pub fn canonical_plugin_mount_path(
    path: String,
    relative_to: Option<String>,
) -> Result<String, FfiPluginError> {
    let path = path.trim();
    let target = match relative_to {
        Some(scope) if !path.is_empty() && !path.starts_with('/') => {
            let scope =
                LogicalPath::parse(&scope).map_err(|error| FfiPluginError::InvalidConfig {
                    detail: error.to_string(),
                })?;
            format!("{}/{}", scope.as_str().trim_end_matches('/'), path)
        }
        _ => path.to_owned(),
    };
    Ok(parse_exact_mount_path(&target)?.as_str().to_string())
}

impl From<MountBinding> for FfiMountBinding {
    fn from(b: MountBinding) -> Self {
        let (mount_path, pattern) = match b.matcher {
            MountMatcher::Exact(p) => (Some(p.as_str().to_string()), None),
            MountMatcher::Pattern(pat) => (None, Some(pat)),
        };
        let options_json = b
            .options
            .to_json_string()
            .unwrap_or_else(|_| "{}".to_string());
        Self {
            id: b.id,
            mount_path,
            pattern,
            plugin_id: b.plugin_id,
            options_json,
            source_token: None,
        }
    }
}

impl TryFrom<FfiMountBinding> for MountBinding {
    type Error = FfiPluginError;

    fn try_from(b: FfiMountBinding) -> Result<Self, Self::Error> {
        let options = JsonObject::from_json_str(&b.options_json)?;
        Ok(MountBinding::validated(
            &b.id,
            &b.plugin_id,
            b.mount_path.as_deref(),
            b.pattern.as_deref(),
            options,
        )?)
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiMountPointNode {
    pub mount_id: String,
    pub logical_path: String,
    pub parent_logical_path: String,
    pub title: String,
    pub plugin_id: String,
    pub available: bool,
}

impl From<MountPointNode> for FfiMountPointNode {
    fn from(n: MountPointNode) -> Self {
        Self {
            mount_id: n.mount_id,
            logical_path: n.logical_path.as_str().to_string(),
            parent_logical_path: n.parent_logical_path.as_str().to_string(),
            title: n.title,
            plugin_id: n.plugin_id,
            available: n.available,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum FfiResolvedPath {
    Loro {
        storage_path: String,
        logical_path: String,
    },
    Plugin {
        plugin_id: String,
        mount_id: String,
        rel_path: String,
        logical_path: String,
        resource_kind: String,
    },
    UnavailablePlugin {
        plugin_id: String,
        mount_id: String,
        logical_path: String,
    },
    NotFound {
        logical_path: String,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum FfiStatusTone {
    Neutral,
    Active,
    Warning,
    Error,
}

impl From<StatusTone> for FfiStatusTone {
    fn from(t: StatusTone) -> Self {
        match t {
            StatusTone::Neutral => Self::Neutral,
            StatusTone::Active => Self::Active,
            StatusTone::Warning => Self::Warning,
            StatusTone::Error => Self::Error,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiVirtualNode {
    pub logical_path: String,
    pub rel_path: String,
    pub title: String,
    pub resource_kind: String,
    pub is_container: bool,
    pub icon: Option<String>,
    pub badge_text: Option<String>,
    pub status_tone: Option<FfiStatusTone>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiVirtualPage {
    pub nodes: Vec<FfiVirtualNode>,
    pub next_cursor: Option<String>,
}

fn snapshot_namespace_inputs_locked(
    store: &mut crate::checkpoint::CheckpointStore,
) -> Result<(Vec<WorkspacePath>, Vec<MountBinding>, String), FfiPluginError> {
    let settings_map =
        LocalNotes::path_settings_locked(store).map_err(|e| FfiPluginError::ProviderFailure {
            detail: e.to_string(),
        })?;
    let mounts = parse_group_mounts_from_map(&settings_map);
    let file_catalog = store
        .file_catalog()
        .map_err(|e| FfiPluginError::ProviderFailure {
            detail: e.to_string(),
        })?;
    let paths: Vec<WorkspacePath> = file_catalog
        .winning_claims()
        .map(|e| e.path.clone())
        .collect();
    let group_id = LocalNotes::group_id_locked(store);
    Ok((paths, mounts, group_id))
}

impl LocalNotes {
    /// Snapshots existing Loro paths + synced plugin mounts + group ID under a single
    /// brief lock, then drops the lock before any provider I/O executes.
    fn snapshot_namespace_inputs(
        &self,
    ) -> Result<(Vec<WorkspacePath>, Vec<MountBinding>, String), FfiPluginError> {
        let mut store = self
            .store_lock()
            .map_err(|e| FfiPluginError::ProviderFailure { detail: e })?;
        self.namespace_inputs_locked(&mut store)
    }

    fn namespace_inputs_locked(
        &self,
        store: &mut crate::checkpoint::CheckpointStore,
    ) -> Result<(Vec<WorkspacePath>, Vec<MountBinding>, String), FfiPluginError> {
        snapshot_namespace_inputs_locked(store)
    }

    fn check_unoccupied_mount_path(
        &self,
        store: &mut crate::checkpoint::CheckpointStore,
        path: &LogicalPath,
    ) -> Result<(), FfiPluginError> {
        let (paths, config, group) = self.namespace_inputs_locked(store)?;
        let resolver = PathResolver::new(&paths);
        let directories = Self::collect_existing_logical_dirs(&paths);
        let router = NamespaceRouter::new(&resolver, &config, self.plugin_registry(), group);
        let occupied = router.resolve(path).is_some()
            || directories
                .iter()
                .any(|directory| directory.comparison_key() == path.comparison_key());
        if occupied {
            return Err(FfiPluginError::Conflict {
                detail: "That path already exists. Choose a new path.".to_owned(),
            });
        }
        Ok(())
    }

    /// Returns synced plugin mounts paired with their source tokens.
    pub(crate) fn plugin_mounts_internal(
        &self,
    ) -> Result<Vec<(String, MountBinding)>, FfiPluginError> {
        let store = self
            .store_lock()
            .map_err(|detail| FfiPluginError::ProviderFailure { detail })?;
        let settings = Self::path_settings_locked(&store).map_err(|error| {
            FfiPluginError::ProviderFailure {
                detail: error.to_string(),
            }
        })?;
        let group = Self::group_id_locked(&store);
        let mounts = parse_group_mounts(&settings);
        Ok(mounts
            .into_values()
            .map(|(scope, binding)| (mount_source_token(&group, scope), binding))
            .collect())
    }

    /// Ensures `LocalSettingsIndex` is fresh against `SETTINGS_ROOM` and `PEOPLE_ROOM`
    /// `applied_version` (detecting remote CRDT syncs, disk reconciles, CLI writes, and scope changes)
    /// and notifies compiled plugins when any plugin's settings changed.
    pub(crate) fn ensure_local_settings_hydrated(
        &self,
    ) -> Result<(u64, BTreeMap<String, JsonObject>), FfiPluginError> {
        let (parsed, settings_ver, people_ver) = {
            let store = self
                .store_lock()
                .map_err(|detail| FfiPluginError::ProviderFailure { detail })?;
            let settings_ver = store
                .applied_version_header(crate::workspace::SETTINGS_ROOM)
                .map_err(|error| FfiPluginError::ProviderFailure {
                    detail: error.to_string(),
                })?;
            let people_ver = store
                .applied_version_header(crate::group::PEOPLE_ROOM)
                .map_err(|error| FfiPluginError::ProviderFailure {
                    detail: error.to_string(),
                })?;
            if let Some(cached) = self
                .local_settings_index()
                .snapshot_if_fresh(&settings_ver, &people_ver)
            {
                return Ok(cached);
            }
            let settings = Self::path_settings_locked(&store).map_err(|error| {
                FfiPluginError::ProviderFailure {
                    detail: error.to_string(),
                }
            })?;
            (
                parse_group_plugin_settings(&settings),
                settings_ver,
                people_ver,
            )
        };
        let (rev, changed_plugins) =
            self.local_settings_index()
                .replace_all(parsed.clone(), settings_ver, people_ver);
        for plugin_id in changed_plugins {
            self.plugin_registry().notify_plugin_settings_changed(
                &plugin_id,
                rev,
                parsed.get(&plugin_id),
            );
        }
        Ok((rev, parsed))
    }

    /// Returns parsed synced per-plugin settings objects for this group from `LocalSettingsIndex`.
    pub(crate) fn plugin_group_settings_internal(
        &self,
    ) -> Result<BTreeMap<String, JsonObject>, FfiPluginError> {
        Ok(self.ensure_local_settings_hydrated()?.1)
    }

    /// Replaces options only if the active binding still matches the caller's snapshot.
    fn update_plugin_mount_options(
        &self,
        expected: &MountBinding,
        source_token: Option<&str>,
        options: &JsonObject,
    ) -> Result<(), FfiPluginError> {
        let store_failure = |e: crate::ffi::WorkspaceError| FfiPluginError::ProviderFailure {
            detail: e.to_string(),
        };
        let missing = || FfiPluginError::NotFound {
            detail: "This mount is no longer available.".to_string(),
        };
        let conflict = || FfiPluginError::Conflict {
            detail: "This mount changed. Reopen it before saving.".to_string(),
        };
        self.mutate_settings_map(
            store_failure,
            |store| {
                let scopes = Self::path_settings_locked(store).map_err(store_failure)?;
                let scope = active_mount_scope(&scopes, &expected.id).ok_or_else(missing)?;
                let current_token = mount_source_token(&Self::group_id_locked(store), &scope);
                if source_token != Some(current_token.as_str()) {
                    return Err(conflict());
                }
                Ok(scope)
            },
            |existing| match update_mount_options_in_settings_map(existing, expected, options)? {
                MountOptionsUpdate::Applied => Ok(()),
                MountOptionsUpdate::Conflict => Err(conflict()),
                MountOptionsUpdate::Missing => Err(missing()),
            },
        )
    }

    fn collect_existing_logical_dirs(paths: &[WorkspacePath]) -> Vec<LogicalPath> {
        let resolver = PathResolver::new(paths);
        let mut dirs = BTreeSet::new();
        for p in paths {
            let lp = resolver.logical_for_storage(p);
            let mut cur = lp.parent();
            while let Some(d) = cur {
                if d.is_root() {
                    break;
                }
                if !dirs.insert(d.as_str().to_string()) {
                    break;
                }
                cur = d.parent();
            }
        }
        dirs.into_iter()
            .filter_map(|s| LogicalPath::parse(&s).ok())
            .collect()
    }
}

#[uniffi::export]
impl LocalNotes {
    pub fn compiled_plugins(&self) -> Vec<FfiPluginDescriptor> {
        self.plugin_registry()
            .descriptors()
            .into_iter()
            .map(Into::into)
            .collect()
    }

    pub fn compiled_headless_action(
        &self,
        plugin_id: String,
        action_id: String,
    ) -> Result<Option<FfiCompiledHeadlessAction>, FfiPluginError> {
        let command_id = spiti_extension_core::canonical_plugin_command_id(&plugin_id, &action_id)?;
        let descriptor = self
            .plugin_registry()
            .command_descriptors()?
            .into_iter()
            .find(|command| {
                command.id == command_id
                    && command.execution_mode
                        == spiti_extension_core::CommandExecutionMode::Headless
            });
        Ok(descriptor.map(|command| FfiCompiledHeadlessAction {
            action_id,
            canonical_id: command.id,
            output_fields: command
                .output_fields
                .into_iter()
                .map(|field| FfiCommandOutputField {
                    id: field.id,
                    label: field.label,
                    semantic_type: field.semantic_type,
                    may_be_missing: field.may_be_missing,
                })
                .collect(),
        }))
    }

    /// Returns synced plugin mounts.
    pub fn plugin_mounts(&self) -> Result<Vec<FfiMountBinding>, FfiPluginError> {
        Ok(self
            .plugin_mounts_internal()?
            .into_iter()
            .map(|(source_token, binding)| {
                let mut ffi = FfiMountBinding::from(binding);
                ffi.source_token = Some(source_token);
                ffi
            })
            .collect())
    }

    pub fn upsert_plugin_mount(&self, mount: FfiMountBinding) -> Result<(), FfiPluginError> {
        let binding = MountBinding::try_from(mount)?;
        self.mutate_root_settings_map(
            |e| FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            },
            |existing| Ok(upsert_mount_in_root_map(existing, &binding)?),
        )
    }

    /// Commits a provider-owned mount draft in the group that opened the editor.
    pub fn save_plugin_mount_options(
        &self,
        expected_group_id: String,
        plugin_id: String,
        original: Option<FfiMountBinding>,
        path: Option<String>,
        edits_json: String,
    ) -> Result<FfiMountBinding, FfiPluginError> {
        let changed_group = || FfiPluginError::Conflict {
            detail: "The active group changed. Reopen the mount editor.".to_owned(),
        };
        {
            let store = self
                .store_lock()
                .map_err(|detail| FfiPluginError::ProviderFailure { detail })?;
            if !Self::group_id_locked(&store).eq_ignore_ascii_case(&expected_group_id) {
                return Err(changed_group());
            }
        }
        let original_parsed = match original {
            Some(orig) => {
                let source_token = orig.source_token.clone();
                let binding = MountBinding::try_from(orig)?;
                Some((source_token, binding))
            }
            None => None,
        };
        let (mut source_token, mut current) = match original_parsed.as_ref() {
            Some((orig_token, orig_binding)) => {
                let (active_token, active) = self
                    .plugin_mounts_internal()?
                    .into_iter()
                    .find(|(_, mount)| mount.plugin_id == plugin_id && mount.id == orig_binding.id)
                    .ok_or_else(|| FfiPluginError::NotFound {
                        detail: "This mount is no longer available.".to_owned(),
                    })?;
                if orig_token.as_deref() != Some(active_token.as_str())
                    || active.matcher != orig_binding.matcher
                {
                    return Err(FfiPluginError::Conflict {
                        detail: "This mount changed. Reopen it before saving.".to_owned(),
                    });
                }
                (Some(active_token), active)
            }
            None => {
                let logical_path = parse_exact_mount_path(&canonical_plugin_mount_path(
                    path.unwrap_or_default(),
                    None,
                )?)?;
                let binding = MountBinding::validated(
                    &uuid::Uuid::new_v4().to_string(),
                    &plugin_id,
                    Some(logical_path.as_str()),
                    None,
                    JsonObject::empty(),
                )?;
                (None, binding)
            }
        };

        let empty_original = JsonObject::empty();
        let original_options = original_parsed
            .as_ref()
            .map_or(&empty_original, |(_, binding)| &binding.options);
        let patched_options = self.plugin_registry().patch_mount_options(
            &current.plugin_id,
            original_options,
            &current.options,
            &edits_json,
        )?;

        if original_parsed.is_some() {
            self.update_plugin_mount_options(&current, source_token.as_deref(), &patched_options)?;
        } else {
            let mut created = current.clone();
            created.options = patched_options.clone();
            let MountMatcher::Exact(logical_path) = &created.matcher else {
                return Err(FfiPluginError::InvalidConfig {
                    detail: "A new mount requires an exact path.".to_owned(),
                });
            };
            self.mutate_settings_map(
                |error| FfiPluginError::ProviderFailure {
                    detail: error.to_string(),
                },
                |store| {
                    if !Self::group_id_locked(store).eq_ignore_ascii_case(&expected_group_id) {
                        return Err(changed_group());
                    }
                    self.check_unoccupied_mount_path(store, logical_path)?;
                    Ok("/".to_owned())
                },
                |existing| Ok(upsert_mount_in_root_map(existing, &created)?),
            )?;
            source_token = Some(mount_source_token(
                &expected_group_id.to_ascii_lowercase(),
                "/",
            ));
        }
        current.options = patched_options;
        let mut ffi = FfiMountBinding::from(current);
        ffi.source_token = source_token;
        Ok(ffi)
    }

    pub fn remove_plugin_mount(&self, mount_id: String) -> Result<(), FfiPluginError> {
        self.mutate_root_settings_map(
            |e| FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            },
            |existing| {
                remove_mount_in_root_map(existing, &mount_id);
                Ok(())
            },
        )
    }

    pub fn workspace_mount_points(&self) -> Result<Vec<FfiMountPointNode>, FfiPluginError> {
        let (paths, config, group_id) = self.snapshot_namespace_inputs()?;
        let resolver = PathResolver::new(&paths);
        let dirs = Self::collect_existing_logical_dirs(&paths);
        let router = NamespaceRouter::new(&resolver, &config, self.plugin_registry(), group_id);
        Ok(router
            .workspace_mount_points(&dirs)
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn resolve_path(&self, logical_path: String) -> Result<FfiResolvedPath, FfiPluginError> {
        let lp = LogicalPath::parse(&logical_path).map_err(|_| FfiPluginError::InvalidAction {
            detail: format!("invalid logical path: {logical_path}"),
        })?;
        let (paths, config, group_id) = self.snapshot_namespace_inputs()?;
        let resolver = PathResolver::new(&paths);
        let router =
            NamespaceRouter::new(&resolver, &config, self.plugin_registry(), group_id.clone());
        match router.resolve(&lp) {
            Some(ResolvedPath::Loro {
                storage_path,
                logical_path,
            }) => Ok(FfiResolvedPath::Loro {
                storage_path: storage_path.as_str().to_string(),
                logical_path: logical_path.as_str().to_string(),
            }),
            Some(ResolvedPath::Plugin {
                plugin_id,
                mount_id,
                rel_path,
                logical_path,
                options,
                ..
            }) => {
                // Determine resource_kind lock-free via provider.stat
                let provider = self
                    .plugin_registry()
                    .virtual_mount_provider(&plugin_id)
                    .ok_or_else(|| FfiPluginError::NotFound {
                        detail: plugin_id.clone(),
                    })?;
                let ctx = spiti_extension_core::MountContext {
                    group_id,
                    mount_id: mount_id.clone(),
                    options,
                };
                let resource_kind = provider
                    .stat(&ctx, &rel_path)
                    .map(|n| n.resource_kind)
                    .unwrap_or_else(|_| format!("{plugin_id}.resource"));
                Ok(FfiResolvedPath::Plugin {
                    plugin_id,
                    mount_id,
                    rel_path,
                    logical_path: logical_path.as_str().to_string(),
                    resource_kind,
                })
            }
            Some(ResolvedPath::UnavailablePlugin {
                plugin_id,
                mount_id,
                logical_path,
            }) => Ok(FfiResolvedPath::UnavailablePlugin {
                plugin_id,
                mount_id,
                logical_path: logical_path.as_str().to_string(),
            }),
            None => Ok(FfiResolvedPath::NotFound {
                logical_path: lp.as_str().to_string(),
            }),
        }
    }

    pub fn list_virtual_children(
        &self,
        logical_path: String,
        cursor: Option<String>,
        limit: u32,
    ) -> Result<FfiVirtualPage, FfiPluginError> {
        let lp = LogicalPath::parse(&logical_path).map_err(|_| FfiPluginError::InvalidAction {
            detail: format!("invalid logical path: {logical_path}"),
        })?;
        let (paths, config, group_id) = self.snapshot_namespace_inputs()?;
        let resolver = PathResolver::new(&paths);
        let router = NamespaceRouter::new(&resolver, &config, self.plugin_registry(), group_id);
        let (provider, ctx, mount_root, rel_path) = router.resolve_provider(&lp)?;
        // Store lock is NOT held here.
        let page = provider.list_children(&ctx, &rel_path, cursor.as_deref(), limit as usize)?;
        let mut nodes = Vec::with_capacity(page.nodes.len());
        for n in page.nodes {
            let joined = NamespaceRouter::join_mount_rel_path(&mount_root, &n.rel_path)?;
            nodes.push(FfiVirtualNode {
                logical_path: joined.as_str().to_string(),
                rel_path: n.rel_path,
                title: n.title,
                resource_kind: n.resource_kind,
                is_container: n.is_container,
                icon: n.icon,
                badge_text: n.badge_text,
                status_tone: n.status_tone.map(Into::into),
            });
        }
        Ok(FfiVirtualPage {
            nodes,
            next_cursor: page.next_cursor,
        })
    }

    pub fn plugin_owned_property_descriptors(&self) -> Vec<FfiPluginPropertyDescriptor> {
        self.plugin_registry()
            .owned_property_descriptors()
            .iter()
            .map(|(plugin_id, desc)| FfiPluginPropertyDescriptor {
                plugin_id: plugin_id.clone(),
                key: crate::property_schema::normalize_property_key_str(desc.key),
                label: desc.label.to_string(),
                property_type: desc.property_type.into(),
                live_only: desc.live_only,
            })
            .collect()
    }

    /// Returns all persisted plugin-owned note properties across active notes in this group
    /// for compiled plugins, backed directly by SQLite `search_property`.
    pub fn read_all_plugin_note_properties(
        &self,
    ) -> Result<Vec<FfiPluginNoteProperty>, FfiPluginError> {
        let mut store = self
            .store_lock()
            .map_err(|e| FfiPluginError::ProviderFailure { detail: e })?;
        let indexed = store.read_all_indexed_plugin_properties().map_err(|e| {
            FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            }
        })?;
        let registry = self.plugin_registry();
        let mut out = Vec::with_capacity(indexed.len());
        for prop in indexed {
            let Some(desc) = registry.property_descriptor(&prop.plugin_id, &prop.key) else {
                continue;
            };
            out.push(FfiPluginNoteProperty {
                storage_path: prop.storage_path,
                plugin_id: prop.plugin_id,
                key: prop.key,
                label: desc.label.to_string(),
                value: prop.value,
                property_type: desc.property_type.into(),
            });
        }
        Ok(out)
    }

    /// Consuming cursor for clients that apply the index delta directly.
    /// The Apple workspace owns its cursor via `read_note_observations`.
    pub fn drain_plugin_data_changes(&self) -> Result<FfiPluginSyncDelta, FfiPluginError> {
        let mut last_seq =
            self.last_drained_plugin_seq()
                .lock()
                .map_err(|_| FfiPluginError::ProviderFailure {
                    detail: "plugin change sequence lock poisoned".to_string(),
                })?;
        let (next_seq, documents) = {
            let store = self
                .store_lock()
                .map_err(|detail| FfiPluginError::ProviderFailure { detail })?;
            let (next_seq, note_ids) = store
                .changed_plugin_notes_since(*last_seq, Some(self.origin_id()))
                .map_err(|err| FfiPluginError::ProviderFailure {
                    detail: err.to_string(),
                })?;
            let documents: Vec<String> = note_ids.into_iter().map(|id| id.to_string()).collect();
            (next_seq, documents)
        };
        let delta = if documents.is_empty() {
            FfiPluginSyncDelta {
                full_refresh: false,
                changed_notes: Vec::new(),
                updated_properties: Vec::new(),
            }
        } else {
            self.read_note_observation_properties(documents, false)?
        };
        *last_seq = next_seq;
        Ok(delta)
    }
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
struct NoteActionBinding {
    workspace: String,
    endpoint: String,
    document: uuid::Uuid,
}

#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct BoundNoteAction {
    binding: Option<NoteActionBinding>,
    #[serde(rename = "expectedDocument")]
    expected_document: Option<uuid::Uuid>,
    incarnation: Option<uuid::Uuid>,
    attempt: Option<uuid::Uuid>,
    payload: serde_json::Value,
}

fn unavailable_note() -> ExtensionError {
    ExtensionError::CapabilityDenied("the note is unavailable".into())
}

pub(super) struct NoteActionPrincipal {
    endpoint: iroh::EndpointId,
    group: String,
    workspace: String,
}

impl NoteActionPrincipal {
    pub(super) fn read(
        store: &CheckpointStore,
        endpoint: iroh::EndpointId,
    ) -> Result<Self, ExtensionError> {
        let (group, workspace) = match crate::group_mobile::GroupMobile::people(store)
            .map_err(|_| unavailable_note())?
        {
            Some(people) if people.is_active_peer(&endpoint) => {
                let group = people.group.id.to_string();
                (group.clone(), group)
            }
            None if store
                .setting("has-group-roster")
                .map_err(|_| unavailable_note())?
                .is_none() =>
            {
                (String::new(), format!("local:{}", store.author()))
            }
            _ => return Err(unavailable_note()),
        };
        Ok(Self {
            endpoint,
            group,
            workspace,
        })
    }

    pub(super) fn admitted_path(
        &self,
        store: &CheckpointStore,
        document: uuid::Uuid,
    ) -> Option<WorkspacePath> {
        store.live_claim_path(document).ok().flatten()
    }

    fn admit(
        &self,
        store: &CheckpointStore,
        document: uuid::Uuid,
    ) -> Result<(NoteActionBinding, String, String), ExtensionError> {
        let storage = self
            .admitted_path(store, document)
            .ok_or_else(unavailable_note)?;
        Ok((
            NoteActionBinding {
                workspace: self.workspace.clone(),
                endpoint: self.endpoint.to_string(),
                document,
            },
            PathResolver::canonical_logical_path(&storage)
                .as_str()
                .to_owned(),
            self.group.clone(),
        ))
    }
}

pub(super) fn document_at_path(store: &CheckpointStore, path: &str) -> Option<uuid::Uuid> {
    let path = LogicalPath::parse(path)
        .ok()?
        .storage_path_for_create()
        .ok()?;
    crate::workspace::parse_note_room_uuid(
        &store.claim_winner(&path.comparison_key()).ok().flatten()?,
    )
}

fn admit_note_action(
    store: &CheckpointStore,
    document: uuid::Uuid,
    endpoint: iroh::EndpointId,
) -> Result<(NoteActionBinding, String, String), ExtensionError> {
    NoteActionPrincipal::read(store, endpoint)?.admit(store, document)
}

impl LocalNotes {
    pub fn invoke_headless_command(
        &self,
        logical_path: &str,
        id: &str,
        payload: serde_json::Value,
        author: String,
        role: String,
        invocation_context: Option<spiti_extension_core::CommandInvocationContext>,
    ) -> Result<NoteActionExecutionResult, FfiPluginError> {
        let (plugin, action) = self
            .plugin_registry()
            .headless_command(id)
            .ok_or_else(|| ExtensionError::NotFound(format!("Headless command '{id}'")))?;
        self.invoke_plugin_note_action_internal(
            logical_path,
            plugin,
            action,
            payload,
            author,
            role,
            invocation_context,
        )
    }

    /// Rust-internal parsed variant of `invoke_plugin_note_action` taking a parsed
    /// `serde_json::Value` payload and returning a parsed `NoteActionExecutionResult`.
    #[allow(clippy::too_many_arguments)]
    pub fn invoke_plugin_note_action_internal(
        &self,
        logical_path: &str,
        plugin_id: &str,
        action_id: &str,
        payload: serde_json::Value,
        author: String,
        role: String,
        invocation_context: Option<spiti_extension_core::CommandInvocationContext>,
    ) -> Result<NoteActionExecutionResult, FfiPluginError> {
        self.execute_plugin_note_action(
            logical_path,
            plugin_id,
            action_id,
            payload,
            author,
            role,
            invocation_context,
        )
    }

    #[allow(clippy::too_many_arguments)]
    pub(crate) fn execute_plugin_note_action(
        &self,
        logical_path: &str,
        plugin_id: &str,
        action_id: &str,
        mut payload: serde_json::Value,
        author: String,
        role: String,
        invocation_context: Option<spiti_extension_core::CommandInvocationContext>,
    ) -> Result<NoteActionExecutionResult, FfiPluginError> {
        let host_request = payload
            .as_object_mut()
            .and_then(|object| object.remove("_spiti_note_action"))
            .map(serde_json::from_value::<BoundNoteAction>)
            .transpose()
            .map_err(|error| ExtensionError::InvalidAction(error.to_string()))?;
        let endpoint = self.peer_arc().endpoint_id();
        let journaled =
            host_request.is_some() || self.plugin_registry().uses_note_action_journal(plugin_id);
        let (note_id, canonical_path, group_id, binding, incarnation) = if journaled {
            let store = self.store_lock().map_err(|_| unavailable_note())?;
            let supplied = host_request
                .as_ref()
                .and_then(|request| request.binding.as_ref());
            let note_id = supplied
                .map(|binding| binding.document)
                .or_else(|| document_at_path(&store, logical_path))
                .ok_or_else(unavailable_note)?;
            let (binding, route, group) = admit_note_action(&store, note_id, endpoint)?;
            let expected_document = host_request
                .as_ref()
                .and_then(|request| request.expected_document);
            if supplied.is_some_and(|expected| *expected != binding)
                || expected_document.is_some_and(|expected| expected != note_id)
            {
                return Err(unavailable_note().into());
            }
            let binding = host_request.is_some().then_some(binding);
            (note_id, route, group, binding, Some(store.incarnation()))
        } else {
            let (note_id, route, group) =
                self.resolve_note_for_plugin_action(logical_path, true)?;
            (note_id, route, group, None, None)
        };
        let follows_document = host_request
            .as_ref()
            .is_some_and(|request| request.binding.is_some());
        let can_replay_delivery = host_request
            .as_ref()
            .is_some_and(|request| request.attempt.is_some());
        let attempt = if let Some(request) = host_request {
            payload = request.payload;
            match (request.attempt, request.incarnation, request.binding) {
                (Some(id), Some(incarnation), Some(binding)) => {
                    Some(super::note_data::NoteActionAttempt {
                        incarnation,
                        identity: serde_json::json!([binding.workspace, binding.endpoint, id])
                            .to_string(),
                        request: serde_json::json!([plugin_id, action_id, payload]),
                    })
                }
                (None, None, _) => None,
                _ => return Err(unavailable_note().into()),
            }
        } else {
            None
        };
        let commit_message = if role.eq_ignore_ascii_case("agent") && !author.trim().is_empty() {
            Some(crate::history::format_agent_session_message(&author, None))
        } else {
            None
        };
        let note_store =
            LoroNoteSidecarStore::new(self.store_mutex(), note_id, canonical_path.clone())
                .with_commit_message(commit_message)
                .with_local_origin(self.origin_id())
                .with_journal_publication(journaled)
                .with_attempt(attempt)
                .with_action_admission(plugin_id, |store| {
                    let current_endpoint = self.peer_arc().endpoint_id();
                    let (current, route, group) =
                        admit_note_action(store, note_id, current_endpoint)?;
                    if group != group_id
                        || current_endpoint != endpoint
                        || binding
                            .as_ref()
                            .is_some_and(|expected| *expected != current)
                        || (!follows_document && route != canonical_path)
                    {
                        return Err(unavailable_note());
                    }
                    Ok(())
                });
        let group_settings = self.plugin_group_settings_internal()?.remove(plugin_id);
        let ctx = NoteActionContext {
            group_id: group_id.clone(),
            logical_path: canonical_path.clone(),
            author,
            role,
            group_settings,
            invocation_context,
        };
        let action_result = self.plugin_registry().invoke_note_action(
            plugin_id,
            &ctx,
            &note_store,
            action_id,
            &payload,
        );
        let did_mutate = note_store.did_mutate();
        if did_mutate && journaled {
            // The committed attempt already appended an unsuppressed journal entry.
            // Wake the workspace before property readback or response serialization.
            self.notify_local_plugin_data_changed();
            self.nudge_sync();
        }
        let response = (|| {
            let payload = action_result?;
            let updated_properties = if did_mutate && !journaled {
                let note_room = crate::workspace::note_room(note_id);
                let mut store = self
                    .store_lock()
                    .map_err(|detail| FfiPluginError::ProviderFailure { detail })?;
                let indexed = store
                    .read_indexed_plugin_properties_for_rooms(&[note_room.as_str()], false)
                    .map_err(|e| FfiPluginError::ProviderFailure {
                        detail: e.to_string(),
                    })?;
                let registry = self.plugin_registry();
                indexed
                    .into_iter()
                    .filter_map(|prop| {
                        let desc = registry.property_descriptor(&prop.plugin_id, &prop.key)?;
                        Some(FfiPluginNoteProperty {
                            storage_path: prop.storage_path,
                            plugin_id: prop.plugin_id,
                            key: prop.key,
                            label: desc.label.to_string(),
                            value: prop.value,
                            property_type: desc.property_type.into(),
                        })
                    })
                    .collect()
            } else {
                Vec::new()
            };
            let mut delivery = None;
            let payload = if let Some(binding) = &binding {
                let mut store = self.store_lock().map_err(|_| unavailable_note())?;
                let (current, path, _) =
                    admit_note_action(&mut store, note_id, self.peer_arc().endpoint_id())?;
                if current != *binding || (!follows_document && path != canonical_path) {
                    return Err(unavailable_note().into());
                }
                delivery = Some(self.note_observation_watermark());
                serde_json::json!({
                    "binding": binding,
                    "incarnation": incarnation,
                    "path": path,
                    "result": payload,
                })
            } else {
                note_store.revalidate_action_admission()?;
                payload
            };
            Ok(NoteActionExecutionResult {
                payload,
                did_mutate,
                updated_properties,
                journaled,
                delivery,
                can_replay_delivery,
            })
        })();
        if did_mutate && !journaled {
            if response.is_err()
                && let Ok(mut store) = self.store_lock()
            {
                let _ = store.record_unsuppressed_plugin_change(note_id);
            }
            self.notify_local_plugin_data_changed();
            self.nudge_sync();
        }
        response
    }

    fn resolve_note_for_plugin_action(
        &self,
        logical_path: &str,
        _for_mutation: bool,
    ) -> Result<(uuid::Uuid, String, String), FfiPluginError> {
        let lp = LogicalPath::parse(logical_path).map_err(|_| FfiPluginError::InvalidAction {
            detail: format!("invalid logical path: {logical_path}"),
        })?;
        let mut store = self
            .store_lock()
            .map_err(|e| FfiPluginError::ProviderFailure { detail: e })?;
        let group_id = Self::group_id_locked(&store);
        let file_catalog = store
            .file_catalog()
            .map_err(|e| FfiPluginError::ProviderFailure {
                detail: e.to_string(),
            })?;
        let resolver = file_catalog.resolver();
        let storage_path =
            resolver
                .resolve_existing(&lp)
                .ok_or_else(|| FfiPluginError::NotFound {
                    detail: format!("note not found: {}", lp.as_str()),
                })?;
        let entry = file_catalog
            .winning_claim_at(&storage_path)
            .ok_or_else(|| FfiPluginError::NotFound {
                detail: format!("note catalog entry missing: {}", lp.as_str()),
            })?;
        let canonical_logical = resolver
            .logical_for_storage(&entry.path)
            .as_str()
            .to_string();
        Ok((entry.document, canonical_logical, group_id))
    }
}

#[cfg(test)]
mod mount_and_sync_tests {
    use super::*;
    use spiti_extension_core::{
        ExtensionCapabilities, ExtensionDescriptor, ExtensionError, NoteActionContext,
        NoteSidecarStore, SpitiExtension,
    };
    use std::sync::{Arc, Mutex};

    use crate::checkpoint::CheckpointStore;
    use crate::plugins::PluginRegistry;

    fn test_local_notes_with_plugins(
        plugins: Vec<Arc<dyn SpitiExtension>>,
    ) -> (tempfile::TempDir, LocalNotes) {
        let dir = tempfile::tempdir().expect("tempdir");
        let store = Arc::new(Mutex::new(
            CheckpointStore::open(&dir.path().join("notes.sqlite")).expect("open store"),
        ));
        let notes = LocalNotes::from_store(store)
            .expect("from_store")
            .with_plugin_registry(PluginRegistry::new(plugins));
        (dir, notes)
    }

    #[cfg(feature = "bundled-plugins")]
    #[test]
    fn mount_editor_owns_creation_and_rejects_repointed_bindings() {
        let (_dir, notes) = test_local_notes_with_plugins(vec![Arc::new(
            spiti_plugin_mosaico::MosaicoPlugin::new(),
        )]);
        let draft = serde_json::json!({"view": "channels", "include_stopped_sessions": false, "selections": {}}).to_string();
        let save = |original, path| {
            notes.save_plugin_mount_options(
                String::new(),
                "mosaico".to_owned(),
                original,
                path,
                draft.clone(),
            )
        };
        let created = save(None, Some("/studio".to_owned())).unwrap();
        assert_eq!(created.mount_path.as_deref(), Some("/studio"));
        assert!(created.source_token.is_some());
        assert!(matches!(
            save(None, Some("/studio".to_owned())),
            Err(FfiPluginError::Conflict { .. })
        ));
        assert_eq!(notes.plugin_mounts().unwrap().len(), 1);

        notes
            .upsert_plugin_mount(FfiMountBinding {
                mount_path: Some("/other-studio".to_owned()),
                ..created.clone()
            })
            .unwrap();
        assert!(matches!(
            save(Some(created), None),
            Err(FfiPluginError::Conflict { .. })
        ));
        assert_eq!(
            notes.plugin_mounts().unwrap()[0].mount_path.as_deref(),
            Some("/other-studio")
        );
    }

    #[test]
    fn checked_mount_edit_preserves_the_active_scope_and_unknown_fields() {
        let (_dir, notes) = test_local_notes_with_plugins(vec![]);
        let root = serde_json::json!({
            "plugins": {
                "mounts": [{"id": "shared", "plugin": "mosaico", "mount_path": "/root-agents"}]
            }
        });
        let mut nested = serde_json::json!({
            "unrelated": {"threshold": 5},
            "plugins": {
                "schema-extension": "retained",
                "mounts": [
                    {"id": "companion", "plugin": "mosaico", "mount_path": "/companion"},
                    {"id": "shared", "plugin": "mosaico", "pattern": "/projects/*/agents",
                     "options": {"include_channels": ["#alpha/news"], "future": {"version": 1}},
                     "binding-extension": {"retain": true}}
                ]
            }
        });
        notes
            .set_path_settings("/".to_string(), Some(root.to_string()))
            .unwrap();
        notes
            .set_path_settings("/projects".to_string(), Some(nested.to_string()))
            .unwrap();
        let original = notes
            .plugin_mounts()
            .unwrap()
            .into_iter()
            .find(|mount| mount.id == "shared")
            .unwrap();
        assert_eq!(original.pattern.as_deref(), Some("/projects/*/agents"));

        let next = serde_json::json!({
            "include_channels": ["#alpha/news"], "exclude_channels": ["#alpha/private"],
            "future": {"version": 1}
        });
        let original_binding = MountBinding::try_from(original.clone()).unwrap();
        let next_obj = JsonObject::from_value(next.clone()).unwrap();
        notes
            .update_plugin_mount_options(
                &original_binding,
                original.source_token.as_deref(),
                &next_obj,
            )
            .unwrap();
        nested["plugins"]["mounts"][1]["options"] = next;
        let settings = notes.path_settings().unwrap();
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&settings["/"]).unwrap(),
            root
        );
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&settings["/projects"]).unwrap(),
            nested
        );

        assert!(matches!(
            notes.update_plugin_mount_options(
                &original_binding,
                original.source_token.as_deref(),
                &JsonObject::empty(),
            ),
            Err(FfiPluginError::Conflict { .. }),
        ));
        assert_eq!(notes.path_settings().unwrap(), settings);

        let current = notes
            .plugin_mounts()
            .unwrap()
            .into_iter()
            .find(|mount| mount.id == "shared")
            .unwrap();
        let current_binding = MountBinding::try_from(current.clone()).unwrap();
        let fallback =
            serde_json::json!({"plugins": {"mounts": [nested["plugins"]["mounts"][1].clone()]}});
        notes
            .set_path_settings("/".to_string(), Some(fallback.to_string()))
            .unwrap();
        notes
            .set_path_settings("/projects".to_string(), None)
            .unwrap();
        let with_fallback = notes.path_settings().unwrap();
        assert!(matches!(
            notes.update_plugin_mount_options(
                &current_binding,
                current.source_token.as_deref(),
                &JsonObject::empty(),
            ),
            Err(FfiPluginError::Conflict { .. }),
        ));
        assert_eq!(notes.path_settings().unwrap(), with_fallback);
        notes.remove_plugin_mount("shared".to_string()).unwrap();
        let after_removal = notes.path_settings().unwrap();
        assert!(matches!(
            notes.update_plugin_mount_options(
                &original_binding,
                original.source_token.as_deref(),
                &JsonObject::empty(),
            ),
            Err(FfiPluginError::NotFound { .. }),
        ));
        assert_eq!(notes.path_settings().unwrap(), after_removal);
    }

    struct PausedProjection {
        read: std::sync::Barrier,
        resume: std::sync::Barrier,
    }

    impl SpitiExtension for PausedProjection {
        fn descriptor(&self) -> ExtensionDescriptor {
            ExtensionDescriptor {
                id: "paused-projection",
                display_name: "Paused projection",
                capabilities: ExtensionCapabilities {
                    provides_note_actions: true,
                    ..ExtensionCapabilities::default()
                },
            }
        }

        fn invoke_note_action(
            &self,
            ctx: &NoteActionContext,
            store: &dyn NoteSidecarStore,
            action_id: &str,
            _payload: &serde_json::Value,
        ) -> Result<serde_json::Value, ExtensionError> {
            if action_id == "commit" {
                store.apply_conditional_patch("paused-projection", &|_| {
                    Ok((
                        spiti_extension_core::NoteSidecarPatch {
                            upserts: vec![spiti_extension_core::SidecarEntry {
                                key: "comment".into(),
                                value_json: r#""saved""#.into(),
                            }],
                            deletes: vec![],
                        },
                        serde_json::Value::Null,
                    ))
                })?;
            }
            if ctx.logical_path == "/restricted" {
                self.read.wait();
                self.resume.wait();
            }
            Ok(serde_json::json!({"path": ctx.logical_path}))
        }
    }

    #[cfg(feature = "bundled-plugins")]
    #[test]
    fn pad_bound_receipt_replays_and_projection_resolves_only_changed_slots() {
        use serde_json::{Value, json};

        let (_dir, notes) =
            test_local_notes_with_plugins(vec![Arc::new(spiti_plugin_pad::PadPlugin)]);
        notes
            .save_note("note.md".into(), "First passage; second passage.".into())
            .unwrap();
        let invoke = |path: &str, action: &str, payload| {
            notes.invoke_plugin_note_action_internal(
                path,
                "pad",
                action,
                payload,
                "Reviewer".into(),
                "human".into(),
                None,
            )
        };
        let create = |body: &str, start, end| {
            invoke(
                "/note",
                "create",
                json!({
                    "body": body, "utf16_start": start, "utf16_end": end,
                }),
            )
            .unwrap()
            .payload["thread_id"]
                .clone()
        };
        let first = create("First", 0, 5);
        let projection = |basis: Value| {
            invoke(
                "/note",
                "review-projection",
                json!({"_spiti_note_action": {"payload": basis}}),
            )
            .unwrap()
            .payload
        };
        let initial = projection(json!({}));
        let slot_basis = |snapshot: &Value| {
            json!({
                "document": snapshot["binding"]["document"],
                "text_revision": snapshot["result"]["text_revision"],
                "anchors": snapshot["result"]["threads"].as_array().unwrap().iter().map(|thread| {
                    (thread["id"].as_str().unwrap(), thread["anchor"].clone())
                }).collect::<BTreeMap<_, _>>()
            })
        };
        assert_eq!(
            initial["result"]["placements"].as_object().unwrap().len(),
            1
        );
        let request = json!({"_spiti_note_action": {
            "binding": initial["binding"],
            "incarnation": initial["incarnation"],
            "attempt": uuid::Uuid::new_v4(),
            "payload": {"entries": [{"thread_id": first, "body": "One reply"}]}
        }});
        let committed = invoke("/note", "commit-review", request.clone()).unwrap();
        assert!(committed.did_mutate);
        let replayed = invoke("/missing", "commit-review", request.clone()).unwrap();
        assert!(!replayed.did_mutate);
        assert_eq!(committed.payload, replayed.payload);
        let mut changed_request = request.clone();
        changed_request["_spiti_note_action"]["payload"]["entries"][0]["body"] =
            json!("Another reply");
        assert!(invoke("/note", "commit-review", changed_request).is_err());
        let reply_only = projection(slot_basis(&initial));
        assert_eq!(
            reply_only["result"]["placements"]
                .as_object()
                .unwrap()
                .len(),
            0
        );
        assert_eq!(
            reply_only["result"]["threads"][0]["messages"]
                .as_array()
                .unwrap()
                .len(),
            2
        );

        let second = create("Second", 15, 21);
        let changed = projection(slot_basis(&reply_only));
        let placements = changed["result"]["placements"].as_object().unwrap();
        assert_eq!(placements.len(), 1);
        assert!(placements.contains_key(second.as_str().unwrap()));

        notes
            .save_note(
                "note.md".into(),
                "Prefix First passage; second passage.".into(),
            )
            .unwrap();
        let edited = projection(slot_basis(&changed));
        assert_eq!(edited["result"]["placements"].as_object().unwrap().len(), 2);

        let doc = uuid::Uuid::parse_str(initial["binding"]["document"].as_str().unwrap()).unwrap();
        {
            let mut store = notes.store_lock().unwrap();
            let room = crate::workspace::CATALOG_ROOM;
            let checkpoint = store.load(room).unwrap();
            let catalog = crate::workspace::Catalog::load(&checkpoint.document).unwrap();
            catalog
                .move_path(
                    &checkpoint.document,
                    doc,
                    &WorkspacePath::parse("moved.md").unwrap(),
                    None,
                )
                .unwrap();
            store.save(room, &checkpoint).unwrap();
        }
        notes
            .save_note(
                "note.md".into(),
                "Now belongs to a different document.".into(),
            )
            .unwrap();
        let recovered = invoke("/note", "commit-review", request).unwrap();
        assert_eq!(recovered.payload["path"], "/moved");
        assert_eq!(recovered.payload["result"], committed.payload["result"]);
        assert!(!recovered.did_mutate);
        let replacement = projection(json!({}));
        assert_ne!(replacement["binding"], initial["binding"]);
        assert_eq!(replacement["result"]["threads"], json!([]));
    }

    #[test]
    fn in_flight_projection_is_denied_after_note_is_deleted() {
        let plugin = Arc::new(PausedProjection {
            read: std::sync::Barrier::new(2),
            resume: std::sync::Barrier::new(2),
        });
        let (_dir, notes) = test_local_notes_with_plugins(vec![plugin.clone()]);
        notes
            .create_group("Review".into(), "Alex".into(), true)
            .unwrap();
        notes
            .save_note("restricted.md".into(), "Restricted".into())
            .unwrap();
        notes
            .save_note("allowed.md".into(), "Allowed".into())
            .unwrap();

        let read = |path| {
            notes.invoke_plugin_note_action_internal(
                path,
                "paused-projection",
                "list",
                serde_json::json!({}),
                "Alex".into(),
                "human".into(),
                None,
            )
        };
        std::thread::scope(|scope| {
            let pending = scope.spawn(|| read("/restricted"));
            plugin.read.wait();
            let deleted = notes.delete_notes_with_assets(vec!["restricted.md".into()]);
            plugin.resume.wait();
            deleted.unwrap();
            assert!(matches!(
                pending.join().unwrap(),
                Err(FfiPluginError::CapabilityDenied { ref detail }) if detail == "the note is unavailable"
            ));
        });
        let allowed = read("/allowed").unwrap();
        assert_eq!(allowed.payload, serde_json::json!({"path": "/allowed"}));
    }

    #[test]
    fn committed_note_action_withholds_result_after_access_is_revoked() {
        let plugin = Arc::new(PausedProjection {
            read: std::sync::Barrier::new(2),
            resume: std::sync::Barrier::new(2),
        });
        let (_dir, notes) = test_local_notes_with_plugins(vec![plugin.clone()]);
        notes
            .create_group("Review".into(), "Alex".into(), true)
            .unwrap();
        notes
            .save_note("restricted.md".into(), "Restricted".into())
            .unwrap();
        let (note_id, path, _) = notes
            .resolve_note_for_plugin_action("/restricted", false)
            .unwrap();
        std::thread::scope(|scope| {
            let pending = scope.spawn(|| {
                notes.invoke_plugin_note_action_internal(
                    "/restricted",
                    "paused-projection",
                    "commit",
                    serde_json::json!({}),
                    "Alex".into(),
                    "human".into(),
                    None,
                )
            });
            plugin.read.wait();
            {
                let mut store = notes.store_lock().unwrap();
                let cp = store.load(crate::group::PEOPLE_ROOM).unwrap();
                cp.document
                    .get_map("revoked_peers")
                    .insert(
                        &notes.peer_arc().endpoint_id().to_string(),
                        loro::LoroValue::from(true),
                    )
                    .unwrap();
                cp.document.commit();
                store.save(crate::group::PEOPLE_ROOM, &cp).unwrap();
            }
            plugin.resume.wait();
            assert!(matches!(
                pending.join().unwrap(),
                Err(FfiPluginError::CapabilityDenied { ref detail }) if detail == "the note is unavailable"
            ));
        });
        let store = LoroNoteSidecarStore::new(notes.store_mutex(), note_id, path);
        assert_eq!(
            store
                .read_entry("paused-projection", "comment")
                .unwrap()
                .as_deref(),
            Some(r#""saved""#)
        );
    }

    #[test]
    fn resolve_note_for_plugin_action_preserves_canonical_logical_path() {
        let (_dir, notes) = test_local_notes_with_plugins(vec![]);
        notes
            .save_note("Projects/Alpha.md".to_string(), "# Alpha\n".to_string())
            .expect("save note");
        notes
            .save_note("Projects/Beta.md".to_string(), "# Beta\n".to_string())
            .expect("save nested note");

        let (_, canonical_alpha, _) = notes
            .resolve_note_for_plugin_action("/projects/alpha", false)
            .expect("resolve case-folded note");
        assert_eq!(canonical_alpha, "/Projects/Alpha");

        let (_, canonical_beta, _) = notes
            .resolve_note_for_plugin_action("/projects/beta", false)
            .expect("resolve nested note");
        assert_eq!(canonical_beta, "/Projects/Beta");
    }

    struct PropertyTestPlugin;

    impl SpitiExtension for PropertyTestPlugin {
        fn descriptor(&self) -> ExtensionDescriptor {
            ExtensionDescriptor {
                id: "prop-test",
                display_name: "Property Test",
                capabilities: ExtensionCapabilities {
                    provides_paths: false,
                    supports_write_back: false,
                    provides_hooks: false,
                    provides_note_actions: true,
                },
            }
        }

        fn owned_property_descriptors(
            &self,
        ) -> Vec<spiti_extension_core::SidecarPropertyDescriptor> {
            vec![spiti_extension_core::SidecarPropertyDescriptor {
                key: "owner",
                label: "Owner",
                property_type: spiti_extension_core::PropertyType::Text,
                live_only: false,
            }]
        }

        fn extract_note_properties(
            &self,
            entries: &[spiti_extension_core::SidecarEntry],
        ) -> Vec<(String, String)> {
            entries
                .iter()
                .filter_map(|entry| {
                    if entry.key == "owner" {
                        serde_json::from_str::<String>(&entry.value_json)
                            .ok()
                            .map(|val| ("owner".to_string(), val))
                    } else {
                        None
                    }
                })
                .collect()
        }

        fn invoke_note_action(
            &self,
            _ctx: &NoteActionContext,
            store: &dyn NoteSidecarStore,
            action_id: &str,
            payload: &serde_json::Value,
        ) -> Result<serde_json::Value, ExtensionError> {
            let encoded = payload.to_string();
            match action_id {
                "set" => {
                    store.upsert_entry("prop-test", "owner", &encoded)?;
                    Ok(serde_json::json!({"ok": true}))
                }
                "invalid-after-write" => {
                    store.upsert_entry("prop-test", "owner", &encoded)?;
                    Err(ExtensionError::InvalidAction(
                        "post-write validation failed".to_string(),
                    ))
                }
                other => Err(ExtensionError::NotFound(other.to_string())),
            }
        }
    }

    #[test]
    fn drain_plugin_data_changes_skips_own_origin_recovers_partial_failures_and_survives_300_prose_saves()
     {
        let dir = tempfile::tempdir().unwrap();
        let state_path = dir.path().join("workspace.sqlite");
        let ui_peer = LocalNotes::open(state_path.to_string_lossy().into_owned())
            .unwrap()
            .with_plugin_registry(PluginRegistry::new(vec![Arc::new(PropertyTestPlugin)]));
        ui_peer
            .create_group("Drain test".into(), "Alex".into(), true)
            .unwrap();
        ui_peer
            .save_note("note.md".into(), "# Note\nInitial".into())
            .unwrap();

        let (_shared_store, cli_peer) =
            LocalNotes::attach_live_peer(&state_path, None).expect("attach co-hosted peer");
        let cli_peer =
            cli_peer.with_plugin_registry(PluginRegistry::new(vec![Arc::new(PropertyTestPlugin)]));

        // 1. UI peer writes plugin data -> skipped on UI peer's drain, visible on co-hosted CLI peer.
        let res = ui_peer
            .invoke_plugin_note_action_internal(
                "/note",
                "prop-test",
                "set",
                serde_json::from_str(r#""alice""#).unwrap(),
                "Alex".into(),
                "human".into(),
                None,
            )
            .unwrap();
        assert!(res.did_mutate);
        let ui_self_delta = ui_peer.drain_plugin_data_changes().unwrap();
        assert!(!ui_self_delta.full_refresh);
        assert!(ui_self_delta.changed_notes.is_empty());
        assert!(ui_self_delta.updated_properties.is_empty());

        let cli_delta = cli_peer.drain_plugin_data_changes().unwrap();
        assert!(!cli_delta.full_refresh);
        assert_eq!(
            cli_delta.changed_notes,
            vec![FfiPluginSyncNote {
                logical_path: "/note".into(),
                storage_path: "note.md".into(),
            }]
        );
        assert_eq!(cli_delta.updated_properties.len(), 1);
        assert_eq!(cli_delta.updated_properties[0].value, "alice");

        // 2. Typed ExtensionError after mutation preserves the exact error variant (NOT ProviderFailure)
        // AND records an un-suppressed entry so the same peer recovers it on drain.
        let rev_before_err = ui_peer.sync_snapshot();
        let typed_err = ui_peer
            .invoke_plugin_note_action_internal(
                "/note",
                "prop-test",
                "invalid-after-write",
                serde_json::from_str(r#""bob""#).unwrap(),
                "Alex".into(),
                "human".into(),
                None,
            )
            .unwrap_err();
        assert!(
            matches!(
                typed_err,
                FfiPluginError::InvalidAction { ref detail } if detail.contains("post-write validation failed")
            ),
            "typed error must stay InvalidAction, got: {typed_err:?}"
        );
        let rev_after_err = ui_peer.sync_snapshot();
        assert!(rev_after_err.plugin_data_revision > rev_before_err.plugin_data_revision);
        let recovery_delta = ui_peer.drain_plugin_data_changes().unwrap();
        assert!(!recovery_delta.full_refresh);
        assert_eq!(recovery_delta.changed_notes.len(), 1);
        assert_eq!(recovery_delta.updated_properties[0].value, "bob");
        let _ = cli_peer.drain_plugin_data_changes().unwrap();

        // 3. 300 prose autosaves never drop plugin changes.
        let cli_write = cli_peer
            .invoke_plugin_note_action_internal(
                "/note",
                "prop-test",
                "set",
                serde_json::from_str(r#""dave""#).unwrap(),
                "agent".into(),
                "agent".into(),
                None,
            )
            .unwrap();
        assert!(cli_write.did_mutate);
        for i in 0..300 {
            ui_peer
                .save_note("note.md".into(), format!("# Note\nAutosave {i}"))
                .unwrap();
        }
        let after_autosaves = ui_peer.drain_plugin_data_changes().unwrap();
        assert!(
            !after_autosaves.full_refresh,
            "300 prose autosaves must not drop plugin changes"
        );
        assert_eq!(
            after_autosaves.changed_notes,
            vec![FfiPluginSyncNote {
                logical_path: "/note".into(),
                storage_path: "note.md".into(),
            }]
        );
        assert_eq!(after_autosaves.updated_properties[0].value, "dave");
    }

    #[test]
    fn drain_plugin_data_changes_includes_winners_and_drafts_and_excludes_losers() {
        let dir = tempfile::tempdir().unwrap();
        let state_path = dir.path().join("drain.sqlite");
        let notes = LocalNotes::open(state_path.to_string_lossy().into_owned())
            .unwrap()
            .with_plugin_registry(PluginRegistry::new(vec![Arc::new(PropertyTestPlugin)]));
        notes
            .create_group("Drain winners".into(), "Alex".into(), true)
            .unwrap();
        notes
            .save_note("allowed/in-scope.md".into(), "# Allowed".into())
            .unwrap();
        notes
            .save_note("other/note.md".into(), "# Other".into())
            .unwrap();

        // Create an active draft in allowed/ as well as a losing published claim at allowed/in-scope.md.
        let loser_id = uuid::Uuid::max();
        let (allowed_id, other_id) = {
            let mut store = notes.store_lock().unwrap();
            let catalog_cp = store.load(crate::workspace::CATALOG_ROOM).unwrap();
            let catalog = crate::workspace::Catalog::load(&catalog_cp.document).unwrap();
            let allowed_id = catalog
                .entries()
                .find(|e| e.path.as_str() == "allowed/in-scope.md")
                .unwrap()
                .document;
            let other_id = catalog
                .entries()
                .find(|e| e.path.as_str() == "other/note.md")
                .unwrap()
                .document;
            // Insert losing claim (larger UUID than allowed_id) at the same path.
            catalog
                .insert(
                    &catalog_cp.document,
                    loser_id,
                    &WorkspacePath::parse("allowed/in-scope.md").unwrap(),
                )
                .unwrap();
            store
                .save(crate::workspace::CATALOG_ROOM, &catalog_cp)
                .unwrap();
            (allowed_id, other_id)
        };

        let _ = notes.drain_plugin_data_changes().unwrap();

        // Helper to write a foreign (local_origin: None) plugin room directly into store.
        let write_foreign_plugin = |note_id: uuid::Uuid, val: &str| {
            let mut store = notes.store_lock().unwrap();
            let room = crate::plugins::note_data::plugin_data_room(note_id);
            let cp = store.load(&room).unwrap();
            cp.document
                .get_map("plugin:prop-test")
                .insert("owner", val)
                .unwrap();
            cp.document.commit();
            store.save(&room, &cp).unwrap();
        };

        // 1. Incremental drain: write to published notes and loser claim.
        write_foreign_plugin(allowed_id, r#""in-scope-owner""#);
        write_foreign_plugin(loser_id, r#""loser-owner""#);
        write_foreign_plugin(other_id, r#""other-owner""#);

        let inc = notes.drain_plugin_data_changes().unwrap();
        assert!(!inc.full_refresh);
        let paths: BTreeSet<&str> = inc
            .changed_notes
            .iter()
            .map(|n| n.storage_path.as_str())
            .collect();
        assert_eq!(
            paths,
            BTreeSet::from(["allowed/in-scope.md", "other/note.md"])
        );
        let prop_values: BTreeSet<(&str, &str)> = inc
            .updated_properties
            .iter()
            .map(|p| (p.storage_path.as_str(), p.value.as_str()))
            .collect();
        assert_eq!(
            prop_values,
            BTreeSet::from([
                ("allowed/in-scope.md", "in-scope-owner"),
                ("other/note.md", "other-owner"),
            ])
        );

        // 2. Burst (> 256 foreign plugin writes) stays incremental without dropping changes.
        for i in 0..270 {
            let target = if i % 2 == 0 { allowed_id } else { other_id };
            write_foreign_plugin(target, &format!(r#""rev-{i}""#));
        }
        let burst = notes.drain_plugin_data_changes().unwrap();
        assert!(!burst.full_refresh);
        let burst_paths: BTreeSet<&str> = burst
            .changed_notes
            .iter()
            .map(|n| n.storage_path.as_str())
            .collect();
        assert_eq!(
            burst_paths,
            BTreeSet::from(["allowed/in-scope.md", "other/note.md"])
        );

        // 3. Explicit full_refresh readback keeps winners and excludes losers.
        let full = notes
            .read_note_observation_properties(Vec::new(), true)
            .unwrap();
        assert!(full.full_refresh);
        assert!(full.changed_notes.is_empty());
        assert!(
            full.updated_properties
                .iter()
                .any(|p| p.storage_path == "allowed/in-scope.md"),
            "full_refresh must include published note"
        );
        assert!(
            full.updated_properties
                .iter()
                .any(|p| p.storage_path == "other/note.md"),
            "full_refresh must include other published note"
        );
        assert!(
            full.updated_properties
                .iter()
                .all(|p| p.value != "loser-owner"),
            "full_refresh must exclude loser claim"
        );
    }

    #[test]
    fn drain_plugin_data_changes_records_deleted_plugin_rooms_and_moves() {
        let dir = tempfile::tempdir().unwrap();
        let state_path = dir.path().join("deleted-rooms.sqlite");
        let notes = LocalNotes::open(state_path.to_string_lossy().into_owned())
            .unwrap()
            .with_plugin_registry(PluginRegistry::new(vec![Arc::new(PropertyTestPlugin)]));
        notes
            .create_group("Deleted rooms".into(), "Alex".into(), true)
            .unwrap();
        notes
            .save_note("Notes/Old.md".into(), "# Old".into())
            .unwrap();
        notes
            .save_note("Notes/New.md".into(), "# New".into())
            .unwrap();

        let (old_id, new_id) = {
            let store = notes.store_lock().unwrap();
            let catalog_cp = store.load(crate::workspace::CATALOG_ROOM).unwrap();
            let catalog = crate::workspace::Catalog::load(&catalog_cp.document).unwrap();
            let old_id = catalog
                .entries()
                .find(|e| e.path.as_str() == "Notes/Old.md")
                .unwrap()
                .document;
            let new_id = catalog
                .entries()
                .find(|e| e.path.as_str() == "Notes/New.md")
                .unwrap()
                .document;
            (old_id, new_id)
        };

        // 1. Seed a plugin sidecar on Notes/Old.md and drain it.
        let res = notes
            .invoke_plugin_note_action_internal(
                "/Notes/Old",
                "prop-test",
                "set",
                serde_json::from_str(r#""alice""#).unwrap(),
                "Alex".into(),
                "human".into(),
                None,
            )
            .unwrap();
        assert!(res.did_mutate);
        let _ = notes.drain_plugin_data_changes().unwrap();

        // 2. Delete ONLY the plugin room via save_and_delete_rooms(&[], &[plugin_room]).
        let old_plugin_room = crate::plugins::note_data::plugin_data_room(old_id);
        {
            let mut store = notes.store_lock().unwrap();
            store
                .save_and_delete_rooms(&[], &[old_plugin_room.as_str()])
                .unwrap();
        }
        let after_delete = notes.drain_plugin_data_changes().unwrap();
        assert!(!after_delete.full_refresh);
        assert_eq!(
            after_delete.changed_notes,
            vec![FfiPluginSyncNote {
                logical_path: "/Notes/Old".into(),
                storage_path: "Notes/Old.md".into(),
            }]
        );
        assert!(
            after_delete.updated_properties.is_empty(),
            "deleting plugin room must clear its indexed properties"
        );

        // 3. Re-seed Notes/Old.md and move its plugin room to Notes/New.md via copy_plugin_data_on_move.
        notes
            .invoke_plugin_note_action_internal(
                "/Notes/Old",
                "prop-test",
                "set",
                serde_json::from_str(r#""moved-owner""#).unwrap(),
                "Alex".into(),
                "human".into(),
                None,
            )
            .unwrap();
        let _ = notes.drain_plugin_data_changes().unwrap();

        {
            let mut store = notes.store_lock().unwrap();
            let copied =
                crate::plugins::note_data::copy_plugin_data_on_move(&mut store, old_id, new_id)
                    .unwrap();
            assert!(copied);
        }
        let after_move = notes.drain_plugin_data_changes().unwrap();
        assert!(!after_move.full_refresh);
        let moved_paths: BTreeSet<&str> = after_move
            .changed_notes
            .iter()
            .map(|n| n.logical_path.as_str())
            .collect();
        assert_eq!(moved_paths, BTreeSet::from(["/Notes/Old", "/Notes/New"]));
        assert_eq!(after_move.updated_properties.len(), 1);
        assert_eq!(
            after_move.updated_properties[0].storage_path,
            "Notes/New.md"
        );
        assert_eq!(after_move.updated_properties[0].value, "moved-owner");
    }
}
