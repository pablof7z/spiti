pub(crate) mod context;
pub(crate) mod journal;
pub(crate) mod matcher;
pub(crate) mod plugin_subscribers;
pub(crate) mod runner;
pub(crate) mod search;
pub(crate) mod state_diff;
mod subprocess;
pub(crate) mod watcher;

#[cfg(test)]
mod tests;

pub use context::build_note_context_from_store;
pub use journal::{
    HOOK_ERRORS_FILENAME, HookErrorEntry, HookErrorStore, HookLogEntry, append_hook_log,
    hook_errors_path_for_log, read_hook_log,
};
pub use matcher::{
    EditOrigin, HOOK_LOOPBACK_SESSION_ID, HookPayload, MatchDecision, NoteEventContext,
    build_hook_invocation_context, evaluate_hook, glob_matches, group_matches,
    render_hook_arguments, unified_line_diff,
};
pub use runner::{HookExecutionResult, MAX_CONCURRENT_HOOKS, execute_hook};
pub use search::{
    HookSearchCatalog, HookSearchScope, HookTestMatchOutcome, evaluate_search_query,
    evaluate_search_query_with_engine, test_hook_match,
};
pub use watcher::{
    spawn_group_hook_watcher, spawn_group_hook_watcher_live,
    spawn_group_hook_watcher_with_error_store,
};
