pub mod blobs;
pub mod checkpoint;
pub use checkpoint::command_files::{CommandFile, CommandFileError, is_command_file_path};
pub use checkpoint::command_pins::{CommandPinCell, CommandPinValue, EffectiveCommandPin};
pub use checkpoint::{RoomChangeLog, RoomDelta};
mod ffi;
pub mod folder;
pub mod frontmatter;
pub mod group;
mod group_mobile;
pub mod history;
pub mod ignore_rules;
pub mod layouts;
pub use history::{
    NoteMetadata, USER_SAVE_COMMIT_MESSAGE, extract_note_metadata, note_created_at_ms,
    note_last_saved_ms, note_updated_at_ms,
};
pub use layouts::WorkspaceLayoutRecord;
pub mod link_rewrite;
pub mod linked_checklist;
pub mod logical_path;
pub mod markdown;
pub mod nostr_identity;
pub mod pairing;
pub mod path_scope;
#[path = "placement_vocabulary.generated.rs"]
pub mod placement_vocabulary;
pub use ffi::{
    FfiWritePathResolution, LocalNotes, LogicalPathMapping, LogicalPathResolver, PeerAssetMeta,
    PeerAttachmentKind, PeerConditionalSaveResult, PeerDevice, PeerInviteInfo, PeerNoteChange,
    PeerNoteDownload, PeerNoteEditResult, PeerNotePresence, PeerNoteWrite, PeerRoster,
    PeerWorkspaceMoveResult, PropertyReadContext, ResolvedWorkspaceLink, SearchNote,
    SearchNoteSnapshot, WorkspaceError, inspect_invite, linked_devices_at_state_path,
    read_checked_property, remove_device_at_state_path, set_checked_property,
};
pub use group_mobile::{PeerSyncPhase, PeerSyncSnapshot};
pub use pairing::{
    DevicePairingHost, GroupPairingSelection, NostrEndpointHint, NostrGroupBootstrap,
    NostrInviteInbox, NostrInviteQr, NostrLinkGroup, NostrLinkPayload, PairedGroupPreview,
    PairedGroupResult, PairingTransferResult, PendingPairingSession, is_valid_pairing_token,
    pair_with_device, push_nostr_group_invite, start_selective_pairing,
};
pub use path_scope::{EffectiveScope, PathScope};
pub mod plugins;
pub mod presence;
pub mod property_schema;
pub use property_schema::{
    FfiParsedPropertyValue, FfiPropertyType, PROPERTY_SCHEMA_ROOM, format_property_yaml_scalar,
    infer_property_type, is_plugin_computed_property_key, is_system_property_key,
    normalize_property_key, parse_property_value, property_type_from_wire, property_type_to_wire,
};
pub use spiti_plugin_api;
pub mod search_index;
mod search_types;
pub mod session;
pub mod start_page;
pub mod subscription;
pub use subscription::{RevisionObserver, StreamCloseReason, StreamSubscription};
pub mod transport;
uniffi::setup_scaffolding!();
pub mod view_definition;
pub mod workspace;
pub mod workspace_ops;
pub mod workspace_path;
pub mod workspace_url;
