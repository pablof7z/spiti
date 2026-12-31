//! Typed UniFFI clients (`PadStore`, `MosaicoClient`) and CAS module-settings helpers
//! exported on `LocalNotes` inside the single `NotesPeer` UniFFI module.
//!
//! All `#[derive(uniffi::Error)]` enums strictly use `detail: String` (never `message`).

use std::collections::{BTreeMap, HashMap};
use std::sync::Arc;

use serde::{Deserialize, Serialize};
use spiti_extension_core::ExtensionError;
use spiti_plugin_api::JsonObject;

use crate::ffi::LocalNotes;
use crate::plugins::config::{
    parse_group_plugin_settings, set_plugin_settings_in_root_map, validate_plugin_id,
};
use crate::plugins::ffi::{FfiMountBinding, FfiPluginError};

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
            ExtensionError::InvalidInput(detail) => Self::InvalidInput { detail },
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
            let resource = self.peer.read_virtual_resource(logical_path)?;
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
            let resource = self.peer.read_virtual_resource(logical_path)?;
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
            let resource = self.peer.read_virtual_resource(logical_path)?;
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
            let result = self.peer.invoke_virtual_action(
                logical_path,
                "send_to_session".into(),
                payload_json,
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
            let result = self.peer.invoke_virtual_action(
                logical_path,
                "answer_question".into(),
                payload_json,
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
            let result = self.peer.invoke_virtual_action(
                logical_path,
                "send_to_session".into(),
                payload_json,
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
            let result = self.peer.invoke_virtual_action(
                logical_path,
                "answer_question".into(),
                payload_json,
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
        let result = self.peer.invoke_plugin_note_action(
            logical_path,
            "mosaico".into(),
            action_id,
            payload_json,
            String::new(),
            "human".into(),
            invocation_context_json,
        )?;
        Ok(result.payload_json)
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
        self.peer
            .mutate_plugin_settings("mosaico".into(), mutation_id.into(), params_json)?;
        Ok(())
    }

    pub fn delete_action(&self, id: String) -> Result<(), MosaicoError> {
        let params_json = serde_json::json!({ "id": id }).to_string();
        self.peer
            .mutate_plugin_settings("mosaico".into(), "delete_action".into(), params_json)?;
        Ok(())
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
        Ok(self
            .peer
            .subscribe_virtual_stream(logical_path, observer)
            .await?)
    }
}
