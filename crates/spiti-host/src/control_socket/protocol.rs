use notes_peer::{presence::PresenceActivity, workspace_path::AttachmentKind};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::{
    force::ForceOption, guarded_edit::GuardedRequest, outline::OrderedPatches,
    write_tx::EditSession,
};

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
    Guarded {
        group_id: Uuid,
        request: GuardedRequest,
    },
    SearchSnapshot {
        #[serde(default)]
        group: Option<String>,
        #[serde(default)]
        view_path: Option<String>,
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
        #[serde(default)]
        depth: Option<u32>,
        #[serde(default)]
        session_id: Option<String>,
        #[serde(default = "default_true")]
        structured: bool,
    },
    TreeEdit {
        #[serde(default)]
        group: Option<String>,
        patches: OrderedPatches,
        #[serde(default)]
        dry_run: bool,
        #[serde(default)]
        force: Vec<ForceOption>,
        #[serde(default)]
        session: Option<EditSession>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        baseline_session_id: Option<String>,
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
        dry_run: bool,
        #[serde(default)]
        force: Vec<ForceOption>,
        #[serde(default)]
        session: Option<EditSession>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        baseline_session_id: Option<String>,
    },
    PluginAction {
        #[serde(default)]
        group: Option<String>,
        plugin_id: String,
        action: String,
        path: String,
        #[serde(default)]
        payload_json: String,
        #[serde(default)]
        author: String,
        #[serde(default)]
        role: String,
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
pub struct NoteListItem {
    pub path: String,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub created_by: Option<String>,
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
