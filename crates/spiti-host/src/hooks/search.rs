use std::{
    io::{Read, Write},
    path::Path,
    process::{Command, Stdio},
    thread,
    time::{Duration, Instant},
};

use anyhow::{Context, Result, bail};
use iroh::EndpointId;
use notes_peer::{
    checkpoint::CheckpointStore,
    frontmatter::normalized_key,
    logical_path::LogicalPath,
    view_definition::{ViewDefinition, capture_view_definitions},
    workspace::CatalogEntry,
    workspace_path::WorkspacePath,
};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::{
    cli_path::{missing_note_error, resolve_existing_with_hint},
    config::{HookConfig, HookEvent, validate_hooks},
    daemon::GroupManager,
    search_engine::{
        SearchEngineNote, SearchEngineRequest, SearchRoster, engine_presence,
        resolve_search_engine_path,
    },
};

use super::{
    context::{build_note_context_from_store, note_attachment_kinds},
    journal::{MAX_ERROR_SNIPPET_BYTES, truncate_utf8},
    matcher::{EditOrigin, HOOK_LOOPBACK_SESSION_ID, HookPayload, NoteEventContext, evaluate_hook},
};

const SEARCH_ENGINE_TIMEOUT: Duration = Duration::from_secs(10);
const MAX_SEARCH_STDOUT_BYTES: usize = 4 * 1024 * 1024;
const MAX_SEARCH_STDERR_BYTES: usize = 8 * 1024;

pub struct HookSearchScope {
    pub(super) catalog_mappings: Vec<notes_peer::LogicalPathMapping>,
    pub(super) view_path: Option<String>,
    pub(super) view_definitions: Vec<ViewDefinition>,
    pub(super) target_archived: bool,
}

impl HookSearchScope {
    pub fn is_archived(&self) -> bool {
        self.target_archived
    }
}

/// Hook path routing and admission from one file catalog generation.
pub struct HookSearchCatalog {
    generation: u64,
    pub(super) files: notes_peer::checkpoint::FileCatalog,
}

impl HookSearchCatalog {
    pub fn load(store: &mut CheckpointStore) -> Result<Self> {
        Ok(Self {
            generation: store.change_log().current_seq(),
            files: store.file_catalog()?,
        })
    }

    pub(super) fn cached<'a>(
        cache: &'a mut Option<Self>,
        store: &mut CheckpointStore,
    ) -> Result<&'a Self> {
        let generation = store.change_log().current_seq();
        if cache
            .as_ref()
            .is_none_or(|catalog| catalog.generation != generation)
        {
            *cache = Some(Self::load(store)?);
        }
        Ok(cache.as_ref().expect("catalog was just loaded or reused"))
    }

    pub fn resolve_note_with_hint(
        &self,
        raw: &str,
    ) -> Result<(LogicalPath, Option<&CatalogEntry>, Option<LogicalPath>)> {
        let resolver = self.files.resolver();
        let (logical, storage, hint) = resolve_existing_with_hint(raw, resolver)?;
        let winner = storage.and_then(|path| self.files.winning_claim_at(&path));
        let hint = hint.filter(|path| {
            resolver
                .resolve_existing(path)
                .is_some_and(|resolved| !self.files.is_archived(&resolved))
        });
        Ok((logical, winner, hint))
    }

    pub(super) fn logical_path(&self, path: &str) -> Option<String> {
        let storage = WorkspacePath::parse_normalized(path).ok()?;
        Some(
            self.files
                .resolver()
                .logical_for_storage(&storage)
                .as_str()
                .to_owned(),
        )
    }

    pub fn scope(
        &self,
        store: &CheckpointStore,
        view_path: Option<&str>,
        target_path: &str,
        deleted_body: Option<&str>,
    ) -> Result<HookSearchScope> {
        let archived = self
            .files
            .is_archived_with_previous_content(&WorkspacePath::parse(target_path)?, deleted_body);
        Self::make_search_scope(store, &self.files, view_path, archived)
    }

    pub fn populate_attachment_kinds(&self, store: &CheckpointStore, ctx: &mut NoteEventContext) {
        if let Some(body) = ctx.body.as_deref() {
            ctx.attachment_kinds =
                note_attachment_kinds(store, self.files.resolver(), &ctx.path, body);
        }
    }

    pub(super) fn make_search_scope(
        store: &CheckpointStore,
        catalog: &notes_peer::checkpoint::FileCatalog,
        view_path: Option<&str>,
        target_archived: bool,
    ) -> Result<HookSearchScope> {
        let view_definitions = if target_archived {
            Vec::new()
        } else {
            view_path
                .map(|path| {
                    capture_view_definitions(path, |definition| {
                        store.read_view_definition(catalog, definition)
                    })
                })
                .transpose()?
                .unwrap_or_default()
        };
        Ok(HookSearchScope {
            catalog_mappings: catalog
                .active_paths()
                .map(|path| notes_peer::LogicalPathMapping::from_path(catalog.resolver(), path))
                .collect(),
            view_path: view_definitions.first().map(|view| view.path.clone()),
            view_definitions,
            target_archived,
        })
    }
}

fn hook_query(hook: &HookConfig) -> Option<Value> {
    let mut clauses: Vec<_> = hook.where_clause.iter().cloned().collect();
    clauses.extend(hook.frontmatter.iter().map(|(key, value)| {
        let field = format!("property:{}", normalized_key(key));
        if value == "*" {
            serde_json::json!([field, "exists"])
        } else {
            serde_json::json!([field, "=", value])
        }
    }));
    if clauses.is_empty() {
        return None;
    }
    let filter = if clauses.len() == 1 {
        clauses.pop().expect("single hook query clause")
    } else {
        serde_json::json!({"all": clauses})
    };
    Some(serde_json::json!({
        "viewAs": hook.view_as.as_deref().unwrap_or("notes"),
        "where": filter,
    }))
}

fn build_search_engine_payload<'a>(
    hook: &'a HookConfig,
    ctx: &'a NoteEventContext,
    roster: &SearchRoster,
    scope: &'a HookSearchScope,
) -> SearchEngineRequest<'a> {
    let member_id = hook
        .as_member
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .or_else(|| roster.current_member_id.clone());
    let note = SearchEngineNote {
        path: ctx.path.clone(),
        markdown: ctx.body.clone().unwrap_or_default(),
        created_at_ms: ctx.note_metadata.created_at_ms,
        updated_at_ms: ctx.note_metadata.updated_at_ms,
        properties: ctx.properties.clone(),
    };
    SearchEngineRequest {
        group_id: ctx.group_id.to_string(),
        member_id,
        members: roster.members.clone(),
        presence: ctx.presence.clone().map(|note| vec![engine_presence(note)]),
        property_types: roster.property_types.clone(),
        unavailable_property_keys: ctx.unavailable_property_keys.clone(),
        match_only: Some(true),
        match_path: Some(ctx.path.clone()),
        notes: std::iter::once(note)
            .chain(
                ctx.related_notes
                    .iter()
                    .cloned()
                    .map(SearchEngineNote::from),
            )
            .filter(|note| {
                !scope
                    .view_definitions
                    .iter()
                    .any(|definition| definition.path == note.path)
            })
            .collect(),
        catalog_mappings: ctx
            .catalog_mappings_at_deletion
            .as_deref()
            .unwrap_or(&scope.catalog_mappings),
        view_definitions: &scope.view_definitions,
        view: hook_query(hook),
        view_path: scope.view_path.clone(),
        time_zone: hook.time_zone.as_deref(),
        now_ms: ctx.timestamp_ms,
    }
}

/// Evaluates a hook's `where` / `view_path` query against `ctx` by invoking
/// `spiti-search-engine` with threaded stdin, chunked stdout/stderr draining,
/// and a hard 10-second timeout.
pub async fn evaluate_search_query(
    hook: &HookConfig,
    ctx: &NoteEventContext,
    roster: &SearchRoster,
    scope: HookSearchScope,
) -> Result<bool> {
    let engine = resolve_search_engine_path()?;
    evaluate_search_query_with_engine(&engine, hook, ctx, roster, scope).await
}

pub async fn evaluate_search_query_with_engine(
    engine_path: &Path,
    hook: &HookConfig,
    ctx: &NoteEventContext,
    roster: &SearchRoster,
    scope: HookSearchScope,
) -> Result<bool> {
    if scope.target_archived {
        return Ok(false);
    }
    let payload = build_search_engine_payload(hook, ctx, roster, &scope);
    let input_bytes =
        serde_json::to_vec(&payload).context("serialize spiti-search-engine payload")?;
    let engine = engine_path.to_path_buf();
    let target_path = ctx.path.clone();

    tokio::task::spawn_blocking(move || {
        let start = Instant::now();
        let mut child = Command::new(&engine)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .with_context(|| format!("spawn spiti-search-engine at {}", engine.display()))?;

        let stdout_handle = child.stdout.take().map(|mut stdout| {
            thread::spawn(move || {
                let mut captured = Vec::new();
                let mut chunk = [0u8; 4096];
                loop {
                    match stdout.read(&mut chunk) {
                        Ok(0) => break,
                        Ok(n) => {
                            let remaining = MAX_SEARCH_STDOUT_BYTES.saturating_sub(captured.len());
                            if remaining > 0 {
                                captured.extend_from_slice(&chunk[..n.min(remaining)]);
                            }
                        }
                        Err(err) if err.kind() == std::io::ErrorKind::Interrupted => continue,
                        Err(_) => break,
                    }
                }
                captured
            })
        });

        let stderr_handle = child.stderr.take().map(|mut stderr| {
            thread::spawn(move || {
                let mut captured = Vec::new();
                let mut chunk = [0u8; 4096];
                loop {
                    match stderr.read(&mut chunk) {
                        Ok(0) => break,
                        Ok(n) => {
                            let remaining = MAX_SEARCH_STDERR_BYTES.saturating_sub(captured.len());
                            if remaining > 0 {
                                captured.extend_from_slice(&chunk[..n.min(remaining)]);
                            }
                        }
                        Err(err) if err.kind() == std::io::ErrorKind::Interrupted => continue,
                        Err(_) => break,
                    }
                }
                String::from_utf8_lossy(&captured).trim().to_owned()
            })
        });

        if let Some(mut stdin) = child.stdin.take() {
            thread::spawn(move || {
                let _ = stdin.write_all(&input_bytes);
                let _ = stdin.flush();
            });
        }

        let deadline = start + SEARCH_ENGINE_TIMEOUT;
        let mut timed_out = false;
        let exit_status = loop {
            match child.try_wait() {
                Ok(Some(status)) => break Some(status),
                Ok(None) => {
                    if Instant::now() >= deadline {
                        timed_out = true;
                        let _ = child.kill();
                        let _ = child.wait();
                        break None;
                    }
                    thread::sleep(Duration::from_millis(20));
                }
                Err(_) => {
                    let _ = child.kill();
                    let _ = child.wait();
                    break None;
                }
            }
        };

        if timed_out {
            bail!(
                "spiti-search-engine timed out after {}s",
                SEARCH_ENGINE_TIMEOUT.as_secs()
            );
        }

        let Some(status) = exit_status else {
            bail!("failed waiting for spiti-search-engine");
        };

        let stdout_bytes = stdout_handle
            .and_then(|h| h.join().ok())
            .unwrap_or_default();
        let stderr_text = stderr_handle
            .and_then(|h| h.join().ok())
            .unwrap_or_default();

        if !status.success() {
            let detail = if stderr_text.is_empty() {
                format!("exited with status {}", status.code().unwrap_or(-1))
            } else {
                truncate_utf8(&stderr_text, MAX_ERROR_SNIPPET_BYTES)
            };
            bail!("spiti-search-engine failed: {detail}");
        }

        let result: Value = serde_json::from_slice(&stdout_bytes)
            .context("invalid JSON from spiti-search-engine")?;
        let matching_paths = result
            .get("matchingNotePaths")
            .and_then(Value::as_array)
            .context("spiti-search-engine response missing matchingNotePaths")?;
        Ok(matching_paths.iter().any(|p| {
            p.as_str()
                .is_some_and(|s| s.eq_ignore_ascii_case(&target_path))
        }))
    })
    .await
    .context("spiti-search-engine worker task failed")?
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct HookTestMatchOutcome {
    pub matched: bool,
    pub reason: String,
    pub payload: HookPayload,
}

/// Evaluates an unsaved draft hook against a live note in `manager` without
/// launching any hook command or plugin action.
pub async fn test_hook_match(
    manager: &GroupManager,
    hook: HookConfig,
    group: Option<&str>,
    path: &str,
    event: HookEvent,
    origin: Option<&str>,
) -> Result<HookTestMatchOutcome> {
    validate_hooks(std::slice::from_ref(&hook))?;
    let entry = manager.resolve(group).await?;
    let group_id = entry.group_id;
    let group_name = entry.name.read().await.clone();
    let markdown_dir = entry.markdown_dir.clone();
    let workspace = entry.workspace.clone();
    let peer = entry.peer.clone();
    let local_endpoint: EndpointId = peer.endpoint_id().parse()?;

    let hook_for_build = hook.clone();
    let path_for_build = path.to_owned();
    let origin_for_build = origin.map(str::to_owned);
    let (ctx, scope, archived) = tokio::task::spawn_blocking(move || {
        workspace.with_checkpoint(|store, _| {
            let catalog = HookSearchCatalog::load(store)?;
            let (logical, existing, hint) = catalog.resolve_note_with_hint(&path_for_build)?;
            let Some(claim) = existing else {
                bail!("{}", missing_note_error(&logical, hint.as_ref()));
            };
            let storage_path = claim.path.as_str().to_owned();
            let mut ctx = build_note_context_from_store(
                &peer,
                store,
                &catalog,
                group_id,
                group_name,
                &markdown_dir,
                local_endpoint,
                claim.document,
                storage_path.clone(),
                event,
                false,
            )?;
            if hook_for_build.enabled && !hook_for_build.attachment_kinds.is_empty() {
                catalog.populate_attachment_kinds(store, &mut ctx);
            }
            if let Some(raw_origin) = origin_for_build.as_deref() {
                match raw_origin.trim().to_ascii_lowercase().as_str() {
                    "human_ui" | "human" => {
                        ctx.edit_origin = EditOrigin::HumanUi;
                        ctx.is_local_device = true;
                        ctx.agent_session_id = None;
                    }
                    "remote" => {
                        ctx.edit_origin = EditOrigin::Remote;
                        ctx.is_local_device = false;
                        ctx.agent_session_id = None;
                    }
                    "cli_agent" | "agent" => {
                        ctx.edit_origin = EditOrigin::CliAgent;
                        ctx.is_local_device = true;
                        ctx.agent_session_id = Some("test-agent".to_owned());
                    }
                    "hook_loopback" | "loopback" => {
                        ctx.edit_origin = EditOrigin::HookLoopback;
                        ctx.is_local_device = true;
                        ctx.agent_session_id = Some(HOOK_LOOPBACK_SESSION_ID.to_owned());
                    }
                    _ => {}
                }
            }
            let scope = catalog.scope(
                store,
                hook_for_build.view_path.as_deref(),
                &storage_path,
                None,
            )?;
            let archived = scope.is_archived();
            let query = if !archived && hook_for_build.has_search_query() {
                Some((scope, ctx.search_roster.clone()))
            } else {
                None
            };
            Ok((ctx, query, archived))
        })
    })
    .await
    .context("hook test-match worker task failed")??;

    let payload = HookPayload::from_context(&hook, &ctx);
    let fast = evaluate_hook(&hook, &ctx);
    if archived || !fast.matched {
        return Ok(HookTestMatchOutcome {
            matched: false,
            reason: if archived {
                "note is archived".to_owned()
            } else {
                fast.reason.unwrap_or_else(|| "did not match".to_owned())
            },
            payload,
        });
    }

    if let Some((scope, roster)) = scope {
        let matched = evaluate_search_query(&hook, &ctx, &roster, scope).await?;
        Ok(HookTestMatchOutcome {
            matched,
            reason: if matched {
                "matched fast filters and View/where query".to_owned()
            } else {
                "note did not match hook where/view_path query".to_owned()
            },
            payload,
        })
    } else {
        Ok(HookTestMatchOutcome {
            matched: true,
            reason: "matched hook filters".to_owned(),
            payload,
        })
    }
}
