mod links;
mod move_op;
mod overlay;
mod patch;
mod photo;
mod preview;
mod resolve;

use anyhow::{Result, bail};
use notes_peer::{
    LocalNotes, checkpoint::CheckpointStore, logical_path::PathResolver,
    workspace_path::WorkspacePath,
};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::{
    cli_path::{missing_note_error, resolve_existing_with_hint},
    force::{ForceFlags, ForceOption},
    outline::{NodePatch, OrderedPatches, canonical_tree_path_with_resolver},
    workspace_peer::FolderWorkspace,
    write_tx::{
        CommitOptions, EditSession, ExpandedStagedWrite, StagedWrite, commit_staged_writes,
        expand_staged_writes_with_checked_sync, publish_session_external_presence, sha256_hex,
        validate_agent_membership, validate_staged_writes,
    },
};

use links::{add_link_to_target, check_broken_links_in_overlay, note_display_title};
use move_op::stage_move;
use overlay::{PlanState, WorkspaceOverlay, build_staged_writes};
use patch::{PatchTargetContext, apply_resolved_target};
use photo::PhotoAttachment;
use preview::{
    PendingPreview, check_edit_previews, recheck_replacement_positions, wait_for_observed_previews,
};

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct TreeEditResult {
    pub path: String,
    pub status: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub change_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub candidates: Option<Vec<String>>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct TreeEditResponse {
    pub results: Vec<TreeEditResult>,
}

impl TreeEditResponse {
    pub fn has_blocked(&self) -> bool {
        self.results.iter().any(|r| {
            !matches!(
                r.status.as_str(),
                "created"
                    | "applied"
                    | "deleted"
                    | "moved"
                    | "would_create"
                    | "would_apply"
                    | "would_delete"
                    | "would_move"
            )
        })
    }
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct MovedEntry {
    pub from: String,
    pub to: String,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct MoveResponse {
    pub dry_run: bool,
    pub moved: Vec<MovedEntry>,
    pub rewritten_links: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub blocked: Vec<TreeEditResult>,
}

impl MoveResponse {
    pub fn has_blocked(&self) -> bool {
        !self.blocked.is_empty()
    }
}

enum PlanResult {
    Preview(Vec<PendingPreview>),
    Blocked(Vec<TreeEditResult>),
    DryRun(Vec<TreeEditResult>),
    Committed {
        results: Vec<TreeEditResult>,
        presence_paths: Vec<String>,
        plugin_mutations: Vec<(String, String, String, Value)>,
        has_note_or_catalog_mutations: bool,
    },
}

fn effective_baseline_session<'a>(
    baseline_session_id: Option<&'a str>,
    session: Option<&'a EditSession>,
) -> Option<&'a str> {
    baseline_session_id
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .or_else(|| session.map(|s| s.id.trim()).filter(|s| !s.is_empty()))
}

fn verify_agent_proof(session: Option<&EditSession>) -> Result<Option<String>> {
    session
        .and_then(|s| s.agent_proof.as_ref())
        .map(|proof| {
            let now_ms = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_millis() as i64)
                .unwrap_or(0);
            proof.verify(now_ms)
        })
        .transpose()
}

pub async fn attach_photo(
    workspace: &FolderWorkspace,
    peer: &LocalNotes,
    edit_lock: &tokio::sync::Mutex<()>,
    path: String,
    bytes: Vec<u8>,
    alt: &str,
    session: Option<&EditSession>,
) -> Result<TreeEditResponse> {
    let photo = PhotoAttachment::new(bytes, alt)?;
    apply_tree_changes(
        workspace,
        peer,
        edit_lock,
        OrderedPatches(vec![(path, NodePatch::default())]),
        false,
        &ForceFlags::default(),
        session,
        None,
        Some(&photo),
    )
    .await
}

/// Applies a path-keyed `OrderedPatches` map atomically to the workspace.
pub async fn apply_tree_edit(
    workspace: &FolderWorkspace,
    peer: &LocalNotes,
    edit_lock: &tokio::sync::Mutex<()>,
    patches: OrderedPatches,
    dry_run: bool,
    force: &ForceFlags,
    session: Option<&EditSession>,
    baseline_session_id: Option<&str>,
) -> Result<TreeEditResponse> {
    apply_tree_changes(
        workspace,
        peer,
        edit_lock,
        patches,
        dry_run,
        force,
        session,
        baseline_session_id,
        None,
    )
    .await
}

#[allow(clippy::too_many_arguments)]
async fn apply_tree_changes(
    workspace: &FolderWorkspace,
    peer: &LocalNotes,
    edit_lock: &tokio::sync::Mutex<()>,
    patches: OrderedPatches,
    dry_run: bool,
    force: &ForceFlags,
    session: Option<&EditSession>,
    baseline_session_id: Option<&str>,
    photo: Option<&PhotoAttachment>,
) -> Result<TreeEditResponse> {
    if patches.0.is_empty() {
        bail!("edit patch map cannot be empty");
    }

    let mut edit_guard = edit_lock.lock().await;
    let commit_message = session.map(EditSession::commit_message);
    let effective_baseline_session_id = effective_baseline_session(baseline_session_id, session);

    let plan = |pending: &[PendingPreview]| {
        workspace.with_checkpoint(|store, files| -> Result<PlanResult> {
            let offsets = recheck_replacement_positions(store, pending)?;
            let mut overlay = WorkspaceOverlay::load(store)?;
            let initial_resolver = overlay.path_resolver();
            let mut state = PlanState::default();

            for (raw_path, patch) in &patches.0 {
                let patch_force = force.union(&patch.force);
                let allow_broken_links = patch_force.has(ForceOption::AllowBrokenLinks);
                let snapshot_before = allow_broken_links.then(|| overlay.snapshot_current_texts());
                let target =
                    overlay.resolve_target(raw_path, patch, &patch_force, &initial_resolver);
                let ctx = PatchTargetContext {
                    raw_path,
                    patch,
                    patch_force: &patch_force,
                    initial_resolver: &initial_resolver,
                    offsets: &offsets,
                    photo,
                };
                apply_resolved_target(&mut overlay, &mut state, &ctx, target)?;
                if let Some(before) = &snapshot_before {
                    overlay.record_changed_keys_since(before, &mut state.allowed_broken_link_notes);
                }
            }

            if state.blocked.is_empty() && !state.pending_add_to.is_empty() {
                let post_edit_resolver = overlay.path_resolver();
                for (note_path, targets) in std::mem::take(&mut state.pending_add_to) {
                    let title = note_display_title(&overlay, &note_path, &post_edit_resolver);
                    for raw_parent in targets {
                        if let Err(err_result) = add_link_to_target(
                            &mut overlay,
                            &raw_parent,
                            &note_path,
                            &title,
                            &post_edit_resolver,
                        )? {
                            state.blocked.push(err_result);
                        }
                    }
                }
            }

            let final_resolver = overlay.path_resolver();
            check_session_baselines(
                store,
                &overlay,
                &initial_resolver,
                effective_baseline_session_id,
                &state.touched_for_baseline_check,
                &mut state.blocked,
            )?;

            if state.blocked.is_empty() && !force.has(ForceOption::AllowBrokenLinks) {
                check_broken_links_in_overlay(
                    &overlay,
                    &final_resolver,
                    &state.allowed_broken_link_notes,
                    &mut state.blocked,
                );
            }

            if !state.blocked.is_empty() {
                return Ok(PlanResult::Blocked(state.blocked));
            }

            let (dirty_notes, moved_assets_list) = overlay.into_sorted_dirty_notes();
            let raw_staged = build_staged_writes(&dirty_notes);
            let expanded_writes = expand_staged_writes_with_checked_sync(
                store,
                &raw_staged,
                &state.forced_checked_targets,
            )?;
            let staged: Vec<StagedWrite<'_>> = expanded_writes
                .iter()
                .map(ExpandedStagedWrite::as_staged_write)
                .collect();

            if let Some(violation) = validate_staged_writes(store, files, &staged)? {
                let resolver = if violation.is_existing {
                    &initial_resolver
                } else {
                    &final_resolver
                };
                return Ok(PlanResult::Blocked(vec![TreeEditResult {
                    path: canonical_tree_path_with_resolver(&violation.path, resolver),
                    status: "conflict".into(),
                    change_id: None,
                    message: Some(violation.message),
                    candidates: None,
                }]));
            }

            if dry_run {
                return Ok(PlanResult::DryRun(build_dry_run_results(
                    &expanded_writes,
                    &state.pending_plugin_props,
                    &initial_resolver,
                    &final_resolver,
                )));
            }

            let attachment = state
                .resolved_photo_path
                .as_ref()
                .zip(photo)
                .map(|(path, p)| (path, p.bytes.as_slice()));
            let verified_agent_npub = verify_agent_proof(session)?;
            if let Some(agent) = session.filter(|s| s.id != crate::hooks::HOOK_LOOPBACK_SESSION_ID)
            {
                if let Some(npub) = &verified_agent_npub {
                    validate_agent_membership(store, npub)?;
                }
                if let Some(outcome) =
                    check_edit_previews(store, peer, agent, &expanded_writes, pending)?
                {
                    return Ok(outcome);
                }
            }
            let committed = commit_staged_writes(
                store,
                files,
                &staged,
                &CommitOptions {
                    commit_message: commit_message.as_deref(),
                    session_id: effective_baseline_session_id,
                    attachment,
                    moved_pairs: &state.all_moved_pairs,
                    actor_npub: verified_agent_npub.as_deref(),
                },
            )?;
            let moved_assets = !moved_assets_list.is_empty();
            if moved_assets {
                notes_peer::workspace_ops::relocate_assets(store, Some(files), &moved_assets_list)?;
            }
            let has_note_or_catalog_mutations =
                !committed.is_empty() || attachment.is_some() || moved_assets;
            let presence_paths: Vec<String> = committed
                .iter()
                .filter(|w| w.status != "deleted")
                .map(|w| w.path.as_str().to_owned())
                .collect();
            let results = committed
                .into_iter()
                .map(|w| {
                    let resolver = if w.status == "deleted" {
                        &initial_resolver
                    } else {
                        &final_resolver
                    };
                    TreeEditResult {
                        path: canonical_tree_path_with_resolver(&w.path, resolver),
                        status: w.status.into(),
                        change_id: w.change_id,
                        message: None,
                        candidates: None,
                    }
                })
                .collect();
            let plugin_mutations: Vec<(String, String, String, Value)> = state
                .pending_plugin_props
                .into_iter()
                .map(|(path, plugin_id, key, val)| {
                    (
                        canonical_tree_path_with_resolver(&path, &final_resolver),
                        plugin_id,
                        key,
                        val,
                    )
                })
                .collect();
            Ok(PlanResult::Committed {
                results,
                presence_paths,
                plugin_mutations,
                has_note_or_catalog_mutations,
            })
        })
    };

    let outcome = plan(&[])?;
    let plan_outcome = if let PlanResult::Preview(pending) = outcome {
        drop(edit_guard);
        wait_for_observed_previews(peer, &pending).await;
        edit_guard = edit_lock.lock().await;
        let result = plan(&pending);
        for preview in &pending {
            peer.finish_edit_preview(&preview.lease);
        }
        result?
    } else {
        outcome
    };
    let _edit_guard = edit_guard;

    match plan_outcome {
        PlanResult::Preview(_) => unreachable!("an announced edit was already replanned"),
        PlanResult::Blocked(results) => Ok(TreeEditResponse { results }),
        PlanResult::DryRun(results) => Ok(TreeEditResponse { results }),
        PlanResult::Committed {
            mut results,
            presence_paths,
            plugin_mutations,
            has_note_or_catalog_mutations,
        } => {
            apply_post_commit_effects(
                peer,
                session,
                &mut results,
                presence_paths,
                plugin_mutations,
                has_note_or_catalog_mutations,
            )?;
            Ok(TreeEditResponse { results })
        }
    }
}

fn check_session_baselines(
    store: &CheckpointStore,
    overlay: &WorkspaceOverlay,
    initial_resolver: &PathResolver,
    effective_baseline_session_id: Option<&str>,
    touched: &[(WorkspacePath, &'static str, bool)],
    blocked: &mut Vec<TreeEditResult>,
) -> Result<()> {
    for (note_path, op_kind, skip_read_check) in touched {
        if *skip_read_check {
            continue;
        }
        let display_note = canonical_tree_path_with_resolver(note_path, initial_resolver);
        let original_text = overlay
            .original_text(&note_path.comparison_key())
            .unwrap_or("");
        let current_hash = sha256_hex(original_text);
        let baseline = match effective_baseline_session_id {
            Some(sid) => store.load_session_baseline(sid, &note_path.comparison_key())?,
            None => None,
        };
        match baseline {
            Some(recorded) if recorded == current_hash => {}
            Some(_) => {
                blocked.push(TreeEditResult {
                    path: display_note.clone(),
                    status: "conflict".into(),
                    change_id: None,
                    message: Some(format!(
                        "note changed since last read; run `spiti read {display_note}` before {op_kind}"
                    )),
                    candidates: None,
                });
            }
            None => {
                let msg = if effective_baseline_session_id.is_some() {
                    format!(
                        "whole-note {op_kind} requires a prior `spiti read {display_note}` in this session (or pass --force skip-read-check)"
                    )
                } else {
                    format!(
                        "whole-note {op_kind} requires a session identity (`SPITI_SESSION_ID` or a supported agent/terminal session) and a prior `spiti read {display_note}` (or pass --force skip-read-check)"
                    )
                };
                blocked.push(TreeEditResult {
                    path: display_note,
                    status: "conflict".into(),
                    change_id: None,
                    message: Some(msg),
                    candidates: None,
                });
            }
        }
    }
    Ok(())
}

fn build_dry_run_results(
    expanded_writes: &[ExpandedStagedWrite],
    pending_plugin_props: &[(WorkspacePath, String, String, Value)],
    initial_resolver: &PathResolver,
    final_resolver: &PathResolver,
) -> Vec<TreeEditResult> {
    let mut results: Vec<TreeEditResult> = expanded_writes
        .iter()
        .map(|n| {
            let (status, display) = match (&n.original, &n.current) {
                (None, Some(_)) => (
                    "would_create",
                    canonical_tree_path_with_resolver(&n.path, final_resolver),
                ),
                (Some(_), Some(_)) => (
                    "would_apply",
                    canonical_tree_path_with_resolver(&n.path, final_resolver),
                ),
                (Some(_), None) => (
                    "would_delete",
                    canonical_tree_path_with_resolver(&n.path, initial_resolver),
                ),
                (None, None) => (
                    "would_apply",
                    canonical_tree_path_with_resolver(&n.path, final_resolver),
                ),
            };
            TreeEditResult {
                path: display,
                status: status.into(),
                change_id: None,
                message: None,
                candidates: None,
            }
        })
        .collect();
    for (path, _, _, _) in pending_plugin_props {
        let display = canonical_tree_path_with_resolver(path, final_resolver);
        if !results.iter().any(|r| r.path == display) {
            results.push(TreeEditResult {
                path: display,
                status: "would_apply".into(),
                change_id: None,
                message: None,
                candidates: None,
            });
        }
    }
    results
}

fn apply_post_commit_effects(
    peer: &LocalNotes,
    session: Option<&EditSession>,
    results: &mut Vec<TreeEditResult>,
    presence_paths: Vec<String>,
    plugin_mutations: Vec<(String, String, String, Value)>,
    has_note_or_catalog_mutations: bool,
) -> Result<()> {
    if !plugin_mutations.is_empty() {
        let author = session
            .map(|s| s.id.clone())
            .unwrap_or_else(|| "cli".to_string());
        let role = if session.is_some() { "agent" } else { "human" }.to_string();
        for (display_path, plugin_id, key, val) in plugin_mutations {
            let payload_json = serde_json::json!({ "key": key, "value": val }).to_string();
            peer.invoke_plugin_note_action(
                display_path.clone(),
                plugin_id,
                "set_property".to_string(),
                payload_json,
                author.clone(),
                role.clone(),
                None,
            )
            .map_err(|e| anyhow::anyhow!("{e}"))?;
            if !results.iter().any(|r| r.path == display_path) {
                results.push(TreeEditResult {
                    path: display_path,
                    status: "applied".into(),
                    change_id: None,
                    message: None,
                    candidates: None,
                });
            }
        }
    }
    for p in presence_paths {
        publish_session_external_presence(peer, &p, session);
    }
    if has_note_or_catalog_mutations {
        peer.notify_local_data_changed();
        peer.nudge_sync();
    }
    Ok(())
}

/// Moves a note (and any companion-directory children) atomically, rewriting incoming links
/// across the workspace.
#[allow(clippy::too_many_arguments)]
pub async fn apply_move(
    workspace: &FolderWorkspace,
    peer: &LocalNotes,
    edit_lock: &tokio::sync::Mutex<()>,
    from_raw: &str,
    to_raw: &str,
    dry_run: bool,
    force: &ForceFlags,
    session: Option<&EditSession>,
    baseline_session_id: Option<&str>,
) -> Result<MoveResponse> {
    let _edit_guard = edit_lock.lock().await;
    let commit_message = session.map(EditSession::commit_message);
    let effective_baseline_session_id = effective_baseline_session(baseline_session_id, session);

    let outcome =
        workspace.with_checkpoint(|store, files| -> Result<(MoveResponse, Option<String>)> {
            let mut overlay = WorkspaceOverlay::load(store)?;
            let initial_resolver = overlay.path_resolver();

            let src_storage = match resolve_existing_with_hint(from_raw, &initial_resolver) {
                Ok((_, Some(storage), _)) if overlay.get_text(&storage).is_some() => storage,
                Ok((logical, _, hint)) => {
                    let msg = missing_note_error(&logical, hint.as_ref());
                    return Ok((
                        MoveResponse {
                            dry_run,
                            moved: Vec::new(),
                            rewritten_links: Vec::new(),
                            blocked: vec![TreeEditResult {
                                path: logical.as_str().to_owned(),
                                status: "not_found".into(),
                                change_id: None,
                                message: Some(msg),
                                candidates: None,
                            }],
                        },
                        None,
                    ));
                }
                Err(err) => {
                    return Ok((
                        MoveResponse {
                            dry_run,
                            moved: Vec::new(),
                            rewritten_links: Vec::new(),
                            blocked: vec![TreeEditResult {
                                path: from_raw.trim().to_owned(),
                                status: "not_found".into(),
                                change_id: None,
                                message: Some(err.to_string()),
                                candidates: None,
                            }],
                        },
                        None,
                    ));
                }
            };

            let staged_outcome = match stage_move(&mut overlay, &src_storage, to_raw, force)? {
                Ok(outcome) => outcome,
                Err(blocked) => {
                    return Ok((
                        MoveResponse {
                            dry_run,
                            moved: Vec::new(),
                            rewritten_links: Vec::new(),
                            blocked: vec![blocked],
                        },
                        None,
                    ));
                }
            };

            let final_resolver = overlay.path_resolver();
            let moved_entries: Vec<MovedEntry> = staged_outcome
                .moved_pairs
                .iter()
                .map(|(old_p, new_p)| MovedEntry {
                    from: canonical_tree_path_with_resolver(old_p, &initial_resolver),
                    to: canonical_tree_path_with_resolver(new_p, &final_resolver),
                })
                .collect();
            let rewritten_links: Vec<String> = staged_outcome
                .rewritten_notes
                .iter()
                .map(|p| canonical_tree_path_with_resolver(p, &final_resolver))
                .collect();

            let (dirty_notes, moved_assets_list) = overlay.into_sorted_dirty_notes();
            let staged = build_staged_writes(&dirty_notes);

            if let Some(violation) = validate_staged_writes(store, files, &staged)? {
                let resolver = if violation.is_existing {
                    &initial_resolver
                } else {
                    &final_resolver
                };
                return Ok((
                    MoveResponse {
                        dry_run,
                        moved: Vec::new(),
                        rewritten_links: Vec::new(),
                        blocked: vec![TreeEditResult {
                            path: canonical_tree_path_with_resolver(&violation.path, resolver),
                            status: "conflict".into(),
                            change_id: None,
                            message: Some(violation.message),
                            candidates: None,
                        }],
                    },
                    None,
                ));
            }

            if dry_run {
                return Ok((
                    MoveResponse {
                        dry_run: true,
                        moved: moved_entries,
                        rewritten_links,
                        blocked: Vec::new(),
                    },
                    None,
                ));
            }

            let verified_agent_npub = verify_agent_proof(session)?;
            let _ = commit_staged_writes(
                store,
                files,
                &staged,
                &CommitOptions {
                    commit_message: commit_message.as_deref(),
                    session_id: effective_baseline_session_id,
                    moved_pairs: &staged_outcome.moved_pairs,
                    actor_npub: verified_agent_npub.as_deref(),
                    ..Default::default()
                },
            )?;
            notes_peer::workspace_ops::relocate_assets(store, Some(files), &moved_assets_list)?;
            let primary = staged_outcome
                .moved_pairs
                .first()
                .map(|(_, new_p)| new_p.as_str().to_owned());
            Ok((
                MoveResponse {
                    dry_run: false,
                    moved: moved_entries,
                    rewritten_links,
                    blocked: Vec::new(),
                },
                primary,
            ))
        })?;

    let (response, primary_path) = outcome;
    if !dry_run && !response.has_blocked() {
        if let Some(p) = primary_path {
            publish_session_external_presence(peer, &p, session);
        }
        peer.notify_local_data_changed();
        peer.nudge_sync();
    }
    Ok(response)
}

#[cfg(test)]
mod preview_tests;

#[cfg(test)]
mod nostr_agent_tests {
    use super::*;
    use crate::outline::ContentInput;
    use notes_peer::nostr_identity::{NostrKeypair, SignedAgentProof};
    use std::sync::Arc;
    use tempfile::tempdir;

    #[tokio::test]
    async fn agent_cli_edits_and_filtered_list_attribute_distinctly_from_host_user() -> Result<()> {
        let dir = tempdir()?;
        let state = dir.path().join("workspace.sqlite");
        let notes_dir = dir.path().join("markdown");
        std::fs::create_dir_all(&notes_dir)?;

        let pablo_kp = NostrKeypair::generate();
        let agent_a_kp = NostrKeypair::generate();

        let mac_app = notes_peer::LocalNotes::open(state.to_string_lossy().into_owned())?;
        mac_app.create_group_with_nostr("Throwaway", "Pablo", &pablo_kp.nsec(), true)?;
        mac_app.add_nostr_member(&agent_a_kp.npub(), "Agent A", None, true)?;
        let (shared_store, live_peer) =
            notes_peer::LocalNotes::attach_live_peer(&state, None).expect("attach live peer");

        let ws = Arc::new(FolderWorkspace::from_shared_store(
            shared_store,
            &state,
            &notes_dir,
        )?);
        let peer = Arc::new(live_peer);
        let edit_lock = Arc::new(tokio::sync::Mutex::new(()));

        // 1. Human (Pablo) creates a note via spiti-host (no AGENT_NSEC)
        let pablo_patches = OrderedPatches(vec![(
            "/pablo-note".into(),
            NodePatch {
                content: Some(ContentInput::Markdown("# Pablo Note\nhello\n".into())),
                ..Default::default()
            },
        )]);
        apply_tree_edit(
            &ws,
            &peer,
            &edit_lock,
            pablo_patches,
            false,
            &Default::default(),
            None,
            None,
        )
        .await?;

        tokio::time::sleep(std::time::Duration::from_millis(15)).await;

        // 2. Agent A creates a newer note via spiti-host with SignedAgentProof
        let now_ms = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0);
        let agent_session = EditSession {
            id: "agent:a".into(),
            title: Some("Agent A".into()),
            agent_proof: Some(SignedAgentProof::sign(&agent_a_kp, now_ms)),
            actor: None,
        };
        let agent_patches = OrderedPatches(vec![(
            "/agent-note".into(),
            NodePatch {
                content: Some(ContentInput::Markdown(
                    "# Agent Note\nfrom agent A\n".into(),
                )),
                ..Default::default()
            },
        )]);
        apply_tree_edit(
            &ws,
            &peer,
            &edit_lock,
            agent_patches,
            false,
            &Default::default(),
            Some(&agent_session),
            None,
        )
        .await?;

        let all_notes = mac_app.notes()?;
        let pablo_note = all_notes
            .iter()
            .find(|n| n.path == "pablo-note.md")
            .expect("pablo-note");
        let agent_note = all_notes
            .iter()
            .find(|n| n.path == "agent-note.md")
            .expect("agent-note");
        assert_eq!(
            pablo_note.created_by_id.as_deref(),
            Some(pablo_kp.npub().as_str())
        );
        assert_eq!(
            agent_note.created_by_id.as_deref(),
            Some(agent_a_kp.npub().as_str())
        );
        assert_eq!(
            agent_note.updated_by_id.as_deref(),
            Some(agent_a_kp.npub().as_str())
        );
        assert_eq!(agent_note.updated_by_name.as_deref(), Some("Agent A"));
        assert!(
            !agent_note.remote_version.is_empty(),
            "Agent A edit must NOT be suppressed as Pablo's own edit"
        );

        let snapshot = mac_app.notes_for_search_request(None)?;
        let pablo_id = pablo_kp.npub();
        assert_eq!(
            snapshot
                .roster
                .as_ref()
                .and_then(|roster| roster.current_member_id.as_deref()),
            Some(pablo_id.as_str())
        );
        for (path, expected) in [
            ("pablo-note.md", pablo_id),
            ("agent-note.md", agent_a_kp.npub()),
        ] {
            let note = snapshot
                .notes
                .iter()
                .find(|note| note.path == path)
                .expect("search note");
            let creator = notes_peer::property_schema::parse_member_reference(
                &note.properties["created_by"].raw,
            )
            .expect("canonical creator observation");
            assert_eq!(creator.0, expected);
        }

        // 4. `spiti mv` preserves UUID and original `created_by`
        let orig_agent_uuid = agent_note.note_id.clone();
        apply_move(
            &ws,
            &peer,
            &edit_lock,
            "/agent-note",
            "/archive/agent-note",
            false,
            &Default::default(),
            None,
            None,
        )
        .await?;
        let moved = mac_app
            .notes()?
            .into_iter()
            .find(|n| n.path == "archive/agent-note.md")
            .expect("moved agent note");
        assert_eq!(moved.note_id, orig_agent_uuid);
        assert_eq!(
            moved.created_by_id.as_deref(),
            Some(agent_a_kp.npub().as_str())
        );

        Ok(())
    }
}
