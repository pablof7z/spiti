use notes_peer::{presence::PresenceActivity, workspace_path::AttachmentKind};
use serde::{Deserialize, Serialize};

use crate::{cli_session::EditSession, note_edit::ApplyBatch};

fn default_true() -> bool {
    true
}

pub(super) const MAX_RPC_LINE_BYTES: usize = 5 * 1024 * 1024;

#[derive(Debug, Deserialize, Serialize)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum ControlRequest {
    Health {
        #[serde(default)]
        group: Option<String>,
    },
    ListGroups,
    ListCommands,
    ReloadGroup {
        group_id: String,
    },
    RemoveGroup {
        group_id: String,
    },
    SearchEvaluate {
        #[serde(default)]
        group: Option<String>,
        request: notes_peer::view_engine::SearchEvaluateRequest,
    },
    VerifyPeer {
        endpoint_id: String,
        #[serde(default)]
        group: Option<String>,
    },
    List {
        #[serde(default)]
        group: Option<String>,
        #[serde(default)]
        prefix: Option<String>,
    },
    Read {
        #[serde(default)]
        group: Option<String>,
        path: String,
        #[serde(default = "default_true")]
        structured: bool,
    },
    Edit {
        #[serde(default)]
        group: Option<String>,
        patches: ApplyBatch,
        #[serde(default)]
        session: Option<EditSession>,
    },
    Attach {
        group: Option<String>,
        path: String,
        image_base64: String,
        alt: String,
        session: Option<EditSession>,
    },
    Attachments {
        #[serde(default)]
        group: Option<String>,
        path: String,
        #[serde(default)]
        kind: Option<AttachmentKind>,
        #[serde(default)]
        materialize: bool,
    },
    Move {
        #[serde(default)]
        group: Option<String>,
        from: String,
        to: String,
        #[serde(default)]
        session: Option<EditSession>,
    },
    RunCommand {
        #[serde(default)]
        group: Option<String>,
        id: String,
        path: Option<String>,
        #[serde(default)]
        allow_prompt: bool,
        #[serde(default)]
        payload: serde_json::Value,
        #[serde(default)]
        author: String,
        #[serde(default)]
        role: String,
    },
    UiCommand {
        command: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        params: Option<serde_json::Value>,
    },
    PresenceSet {
        #[serde(default)]
        group: Option<String>,
        path: String,
        system: String,
        id: String,
        name: String,
        activity: PresenceActivity,
        #[serde(default = "default_presence_ttl_secs")]
        ttl_secs: u64,
    },
    PresenceClear {
        #[serde(default)]
        group: Option<String>,
        path: String,
        system: String,
        id: String,
    },
    PresenceList {
        #[serde(default)]
        group: Option<String>,
    },
    Watch {
        #[serde(default)]
        group: Option<String>,
        path: String,
        #[serde(default = "default_true")]
        ignore_agent_edits: bool,
        #[serde(default)]
        timeout_secs: Option<u64>,
    },
    Doctor {
        #[serde(default)]
        group: Option<String>,
        #[serde(default)]
        fix: bool,
        #[serde(default)]
        prune_orphans: bool,
    },
}

fn default_presence_ttl_secs() -> u64 {
    15
}

#[derive(Debug, Serialize)]
#[serde(untagged)]
pub enum ControlResponse {
    Ok {
        ok: bool,
        #[serde(flatten)]
        body: serde_json::Value,
    },
    Error {
        ok: bool,
        error: String,
        message: String,
    },
}
