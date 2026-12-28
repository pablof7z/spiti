use std::{
    io::{Read, Write},
    path::PathBuf,
    process::{Command, Stdio},
    sync::Arc,
    thread,
    time::{Duration, Instant},
};

use notes_peer::{LocalNotes, spiti_plugin_api::parse_canonical_plugin_command_id};

use crate::{
    change_attribution::now_epoch_ms,
    config::{HookAction, HookConfig},
    mac_ipc::{
        DUPLICATE_COMMAND_OWNER_REASON, MacUiCommandBridge, MacUiRunParams,
        dispatch_ui_run_command, list_ui_commands, merge_command_catalogs,
    },
};

use super::{
    journal::{HookLogEntry, MAX_ERROR_SNIPPET_BYTES, append_hook_log, truncate_utf8},
    matcher::{
        HOOK_LOOPBACK_SESSION_ID, HookPayload, build_hook_invocation_context,
        render_hook_arguments, scalar_value_string,
    },
};

pub const MAX_CONCURRENT_HOOKS: usize = 4;

#[derive(Clone, Debug)]
pub struct HookExecutionResult {
    pub entry: HookLogEntry,
}

fn sanitize_env_key(key: &str) -> String {
    let mut out = String::with_capacity(key.len());
    for ch in key.chars() {
        if ch.is_ascii_alphanumeric() {
            out.push(ch.to_ascii_uppercase());
        } else {
            out.push('_');
        }
    }
    out
}

#[cfg(any(target_os = "macos", target_abi = "macabi", test))]
pub(super) fn enrich_hook_path(current_path: Option<&str>, home: Option<&str>) -> String {
    let mut parts: Vec<String> = current_path
        .unwrap_or("")
        .split(':')
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect();
    let mut extras: Vec<String> = vec![
        "/opt/homebrew/bin".to_owned(),
        "/opt/homebrew/sbin".to_owned(),
        "/usr/local/bin".to_owned(),
    ];
    if let Some(h) = home.filter(|h| !h.is_empty()) {
        extras.push(format!("{h}/.local/bin"));
        extras.push(format!("{h}/.cargo/bin"));
    }
    for extra in extras {
        if !parts.iter().any(|p| p == &extra) {
            parts.push(extra);
        }
    }
    parts.join(":")
}

fn build_hook_env(payload: &HookPayload) -> Vec<(String, String)> {
    let author = payload.author_name.as_deref().unwrap_or("").to_owned();
    let mut vars = vec![
        ("SPITI_HOOK_ID".to_owned(), payload.hook_id.clone()),
        ("SPITI_HOOK_LOOPBACK".to_owned(), "1".to_owned()),
        ("SPITI_EVENT".to_owned(), payload.event.as_str().to_owned()),
        ("SPITI_GROUP".to_owned(), payload.group.clone()),
        ("SPITI_NOTE_PATH".to_owned(), payload.path.clone()),
        ("SPITI_NOTE_FILE".to_owned(), payload.file_path.clone()),
        ("SPITI_AUTHOR".to_owned(), author),
        (
            "SPITI_CONTENT_SHA256".to_owned(),
            payload.content_sha256.clone().unwrap_or_default(),
        ),
    ];
    #[cfg(any(target_os = "macos", target_abi = "macabi"))]
    {
        let current_path = std::env::var("PATH").ok();
        let home = std::env::var("HOME").ok();
        let enriched = enrich_hook_path(current_path.as_deref(), home.as_deref());
        if !enriched.is_empty() {
            vars.push(("PATH".to_owned(), enriched));
        }
    }
    for (k, v) in &payload.frontmatter {
        let sanitized = sanitize_env_key(k);
        if !sanitized.is_empty() {
            vars.push((format!("SPITI_FM_{sanitized}"), scalar_value_string(v)));
        }
    }
    vars
}

fn resolve_compiled_headless_plugin_action(command_id: &str) -> Option<(String, String)> {
    let (plugin_id, action_id) = parse_canonical_plugin_command_id(command_id)?;
    let registry = notes_peer::plugins::PluginRegistry::from_compiled();
    if registry.owns_headless_command(command_id) {
        Some((plugin_id.to_owned(), action_id.to_owned()))
    } else {
        None
    }
}

async fn check_headless_hook_owner(
    bridge: &dyn MacUiCommandBridge,
    command_id: &str,
) -> Result<(), String> {
    let daemon = notes_peer::plugins::PluginRegistry::from_compiled()
        .command_descriptors()
        .map_err(|error| error.to_string())?;
    let ui = list_ui_commands(bridge).await?;
    let (_, collisions) = merge_command_catalogs(
        daemon
            .into_iter()
            .chain(ui)
            .filter(|command| command.id == command_id),
    );
    if collisions.contains(command_id) {
        return Err(DUPLICATE_COMMAND_OWNER_REASON.to_owned());
    }
    Ok(())
}

/// Executes a configured hook (either a shell-free command or a unified app/plugin command)
/// and records a privacy-safe JSONL log entry.
pub async fn execute_hook(
    hook: HookConfig,
    payload: HookPayload,
    log_path: Option<PathBuf>,
    peer: Option<Arc<LocalNotes>>,
    ui_bridge: Option<Arc<dyn MacUiCommandBridge>>,
) -> HookExecutionResult {
    let timeout_dur = Duration::from_secs(hook.timeout_secs.max(1));
    let started_ms = now_epoch_ms();
    let group_label = payload.group.clone();
    let hook_id = hook.id.clone();
    let event = payload.event;
    let note_path = payload.path.clone();

    if let HookAction::AppCommand(app_cmd) = hook.action.clone() {
        let rendered_args = render_hook_arguments(&app_cmd.arguments, &payload);
        let invocation_ctx = build_hook_invocation_context(&hook, &app_cmd, &payload);
        let normalized_command_id = app_cmd.command_id.trim().to_ascii_lowercase();

        let owner_check_started = Instant::now();
        let headless = resolve_compiled_headless_plugin_action(&normalized_command_id);
        let owner_error = match (&headless, &ui_bridge) {
            (Some(_), Some(bridge)) => match tokio::time::timeout(
                timeout_dur,
                check_headless_hook_owner(bridge.as_ref(), &normalized_command_id),
            )
            .await
            {
                Ok(result) => result.err(),
                Err(_) => Some("Timed out checking command ownership with the Mac app.".to_owned()),
            },
            _ => None,
        };
        let entry = if let Some(error) = owner_error {
            HookLogEntry {
                timestamp_ms: started_ms,
                hook_id,
                event,
                group: group_label,
                path: note_path,
                status: "unavailable".to_owned(),
                exit_code: None,
                duration_ms: owner_check_started.elapsed().as_millis() as u64,
                error: Some(truncate_utf8(&error, MAX_ERROR_SNIPPET_BYTES)),
            }
        } else if let Some((plugin_id, action_id)) = headless {
            let timeout_hook_id = hook_id.clone();
            let timeout_group_label = group_label.clone();
            let timeout_note_path = note_path.clone();
            let join = tokio::task::spawn_blocking(move || {
                let start = Instant::now();
                let Some(peer) = peer else {
                    return HookLogEntry {
                        timestamp_ms: started_ms,
                        hook_id,
                        event,
                        group: group_label,
                        path: note_path,
                        status: "plugin_error".to_owned(),
                        exit_code: None,
                        duration_ms: start.elapsed().as_millis() as u64,
                        error: Some(
                            "app_command plugin hook requires an attached LocalNotes peer".into(),
                        ),
                    };
                };
                let args_json = match serde_json::to_string(&rendered_args) {
                    Ok(s) => s,
                    Err(err) => {
                        return HookLogEntry {
                            timestamp_ms: started_ms,
                            hook_id,
                            event,
                            group: group_label,
                            path: note_path,
                            status: "plugin_error".to_owned(),
                            exit_code: None,
                            duration_ms: start.elapsed().as_millis() as u64,
                            error: Some(format!("serialize app_command arguments: {err}")),
                        };
                    }
                };
                match peer.invoke_plugin_note_action_with_context(
                    note_path.clone(),
                    plugin_id,
                    action_id,
                    args_json,
                    HOOK_LOOPBACK_SESSION_ID.to_owned(),
                    "agent".to_owned(),
                    Some(invocation_ctx),
                ) {
                    Ok(res) if res.ok => HookLogEntry {
                        timestamp_ms: started_ms,
                        hook_id,
                        event,
                        group: group_label,
                        path: note_path,
                        status: "ok".to_owned(),
                        exit_code: Some(0),
                        duration_ms: start.elapsed().as_millis() as u64,
                        error: None,
                    },
                    Ok(res) => HookLogEntry {
                        timestamp_ms: started_ms,
                        hook_id,
                        event,
                        group: group_label,
                        path: note_path,
                        status: "plugin_error".to_owned(),
                        exit_code: Some(1),
                        duration_ms: start.elapsed().as_millis() as u64,
                        error: Some(truncate_utf8(&res.payload_json, MAX_ERROR_SNIPPET_BYTES)),
                    },
                    Err(err) => HookLogEntry {
                        timestamp_ms: started_ms,
                        hook_id,
                        event,
                        group: group_label,
                        path: note_path,
                        status: "plugin_error".to_owned(),
                        exit_code: None,
                        duration_ms: start.elapsed().as_millis() as u64,
                        error: Some(truncate_utf8(&err.to_string(), MAX_ERROR_SNIPPET_BYTES)),
                    },
                }
            });

            match tokio::time::timeout(timeout_dur, join).await {
                Ok(Ok(e)) => e,
                Ok(Err(err)) => HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id: timeout_hook_id,
                    event,
                    group: timeout_group_label,
                    path: timeout_note_path,
                    status: "plugin_error".to_owned(),
                    exit_code: None,
                    duration_ms: 0,
                    error: Some(format!("plugin hook worker panicked: {err}")),
                },
                Err(_) => HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id: timeout_hook_id,
                    event,
                    group: timeout_group_label,
                    path: timeout_note_path,
                    status: "timeout".to_owned(),
                    exit_code: None,
                    duration_ms: timeout_dur.as_millis() as u64,
                    error: Some(format!(
                        "plugin hook timed out after {}s",
                        timeout_dur.as_secs()
                    )),
                },
            }
        } else {
            let start = Instant::now();
            let (Some(bridge), Some(workspace_group_id)) = (&ui_bridge, payload.workspace_group_id)
            else {
                let entry = HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "unavailable".to_owned(),
                    exit_code: None,
                    duration_ms: start.elapsed().as_millis() as u64,
                    error: Some(if ui_bridge.is_none() {
                        format!(
                            "UI command '{normalized_command_id}' requires an active Spiti+.app UI host"
                        )
                    } else {
                        "The hook's workspace could not be identified.".to_owned()
                    }),
                };
                if let Some(ref path) = log_path
                    && let Err(err) = append_hook_log(path, &entry)
                {
                    eprintln!("Failed to write hook log {}: {err:#}", path.display());
                }
                return HookExecutionResult { entry };
            };
            let rendered_arg_values: serde_json::Map<String, serde_json::Value> = rendered_args
                .into_iter()
                .map(|(k, v)| (k, serde_json::Value::String(v)))
                .collect();
            let params = MacUiRunParams {
                id: normalized_command_id.clone(),
                activate: app_cmd.activate,
                path: Some(note_path.clone()),
                workspace_address: notes_peer::workspace_url::workspace_address_for_group_id(
                    workspace_group_id.hyphenated().to_string(),
                ),
                invocation_context: Some(invocation_ctx),
                arguments: rendered_arg_values,
            };
            match tokio::time::timeout(
                timeout_dur,
                dispatch_ui_run_command(bridge.as_ref(), params),
            )
            .await
            {
                Ok(Ok(resp)) if resp.ok => HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "ok".to_owned(),
                    exit_code: Some(0),
                    duration_ms: start.elapsed().as_millis() as u64,
                    error: None,
                },
                Ok(Ok(resp)) if resp.unavailable => HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "unavailable".to_owned(),
                    exit_code: None,
                    duration_ms: start.elapsed().as_millis() as u64,
                    error: resp
                        .error
                        .map(|e| truncate_utf8(&e, MAX_ERROR_SNIPPET_BYTES)),
                },
                Ok(Ok(resp)) => HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "ui_error".to_owned(),
                    exit_code: Some(1),
                    duration_ms: start.elapsed().as_millis() as u64,
                    error: resp
                        .error
                        .map(|e| truncate_utf8(&e, MAX_ERROR_SNIPPET_BYTES)),
                },
                Ok(Err(err)) => HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "ui_error".to_owned(),
                    exit_code: None,
                    duration_ms: start.elapsed().as_millis() as u64,
                    error: Some(truncate_utf8(&err, MAX_ERROR_SNIPPET_BYTES)),
                },
                Err(_) => HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "timeout".to_owned(),
                    exit_code: None,
                    duration_ms: timeout_dur.as_millis() as u64,
                    error: Some(format!(
                        "UI command hook timed out after {}s",
                        timeout_dur.as_secs()
                    )),
                },
            }
        };

        if let Some(ref path) = log_path
            && let Err(err) = append_hook_log(path, &entry)
        {
            eprintln!("Failed to write hook log {}: {err:#}", path.display());
        }
        return HookExecutionResult { entry };
    }

    let panic_hook_id = hook_id.clone();
    let panic_group_label = group_label.clone();
    let panic_note_path = note_path.clone();
    let blocking_result = tokio::task::spawn_blocking(move || {
        let start = Instant::now();
        let command_args = match &hook.action {
            HookAction::Command(cmd) => cmd.clone(),
            HookAction::AppCommand(_) => unreachable!("handled above"),
        };

        let json_bytes = match serde_json::to_vec(&payload) {
            Ok(bytes) => bytes,
            Err(err) => {
                return HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "spawn_error".to_owned(),
                    exit_code: None,
                    duration_ms: start.elapsed().as_millis() as u64,
                    error: Some(format!("serialize payload: {err}")),
                };
            }
        };

        let mut cmd = Command::new(&command_args[0]);
        cmd.args(&command_args[1..])
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::piped());
        for (k, v) in build_hook_env(&payload) {
            cmd.env(k, v);
        }

        let mut child = match cmd.spawn() {
            Ok(c) => c,
            Err(err) => {
                return HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "spawn_error".to_owned(),
                    exit_code: None,
                    duration_ms: start.elapsed().as_millis() as u64,
                    error: Some(truncate_utf8(&err.to_string(), MAX_ERROR_SNIPPET_BYTES)),
                };
            }
        };

        const MAX_STDERR_CAPTURE_BYTES: usize = 8 * 1024;
        let stderr_handle = child.stderr.take().map(|mut stderr| {
            thread::spawn(move || {
                let mut captured = Vec::new();
                let mut chunk = [0u8; 4096];
                loop {
                    match stderr.read(&mut chunk) {
                        Ok(0) => break,
                        Ok(n) => {
                            let remaining = MAX_STDERR_CAPTURE_BYTES.saturating_sub(captured.len());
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
                let _ = stdin.write_all(&json_bytes);
                let _ = stdin.flush();
            });
        }

        let deadline = start + timeout_dur;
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

        let stderr_text = if !timed_out && exit_status.is_some() {
            stderr_handle
                .and_then(|h| h.join().ok())
                .unwrap_or_default()
        } else {
            String::new()
        };
        let duration_ms = start.elapsed().as_millis() as u64;

        if timed_out {
            HookLogEntry {
                timestamp_ms: started_ms,
                hook_id,
                event,
                group: group_label,
                path: note_path,
                status: "timeout".to_owned(),
                exit_code: None,
                duration_ms,
                error: Some(format!("hook timed out after {}s", timeout_dur.as_secs())),
            }
        } else if let Some(status) = exit_status {
            let code = status.code();
            if status.success() {
                HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "ok".to_owned(),
                    exit_code: code,
                    duration_ms,
                    error: None,
                }
            } else {
                let err = if stderr_text.is_empty() {
                    format!("exited with status {}", code.unwrap_or(-1))
                } else {
                    truncate_utf8(&stderr_text, MAX_ERROR_SNIPPET_BYTES)
                };
                HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "failed".to_owned(),
                    exit_code: code,
                    duration_ms,
                    error: Some(err),
                }
            }
        } else {
            HookLogEntry {
                timestamp_ms: started_ms,
                hook_id,
                event,
                group: group_label,
                path: note_path,
                status: "failed".to_owned(),
                exit_code: None,
                duration_ms,
                error: Some("failed waiting for hook child process".to_owned()),
            }
        }
    })
    .await;

    let entry = match blocking_result {
        Ok(e) => e,
        Err(err) => HookLogEntry {
            timestamp_ms: started_ms,
            hook_id: panic_hook_id,
            event,
            group: panic_group_label,
            path: panic_note_path,
            status: "failed".to_owned(),
            exit_code: None,
            duration_ms: 0,
            error: Some(format!("hook worker panicked: {err}")),
        },
    };

    if let Some(ref path) = log_path
        && let Err(err) = append_hook_log(path, &entry)
    {
        eprintln!("Failed to write hook log {}: {err:#}", path.display());
    }

    HookExecutionResult { entry }
}
