use std::{
    collections::BTreeSet,
    env,
    fmt::Write as _,
    io::{Write, stdout},
    path::{Path, PathBuf},
};

use anyhow::{Context, Result};
use serde::Serialize;
use spiti_host::{
    config::ResolvedConfig,
    control_socket::ControlRequest,
    local_workspaces,
    mac_ipc::MacUiCommandRequest,
    open_resolver::{
        KnownWorkspaceRoot, OpenResolveInput, ResolvedOpenTarget, needs_default_workspace_probe,
        resolve_open_target,
    },
};
use uuid::Uuid;

use super::{
    mac_app::{ResponseWait, send_app_command},
    resolve_group, rpc,
};
use crate::spiti_cli::OpenArgs;

#[derive(Debug, Serialize)]
struct NavigateParams<'a> {
    #[serde(skip_serializing_if = "Option::is_none")]
    group: Option<String>,
    path: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    disposition: Option<&'static str>,
    activate: bool,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct OpenFolderParams<'a> {
    folder: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    path: Option<&'a str>,
    create_if_missing: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    disposition: Option<&'static str>,
    activate: bool,
}

#[derive(Debug, Serialize)]
struct OpenUriParams<'a> {
    uri: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    disposition: Option<&'static str>,
    activate: bool,
}

pub(crate) async fn open(
    socket: &Path,
    explicit_flag: Option<&str>,
    env_selector: Option<&str>,
    args: OpenArgs,
) -> Result<()> {
    let cwd = env::current_dir().context("could not determine current working directory")?;
    let home_dir = env::var_os("HOME")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from);
    let known_roots = collect_known_workspace_roots();

    let needs_default_probe = needs_default_workspace_probe(&args.path, &cwd, explicit_flag);

    let (default_group_id, default_logical_paths) = if needs_default_probe {
        probe_default_workspace_paths(socket, env_selector).await
    } else {
        (None, BTreeSet::new())
    };

    let resolved = resolve_open_target(
        &OpenResolveInput {
            raw_target: &args.path,
            cwd: &cwd,
            home_dir: home_dir.as_deref(),
            explicit_workspace_flag: explicit_flag,
            env_workspace: env_selector,
            known_roots: &known_roots,
            has_default_workspace: default_group_id.is_some(),
        },
        |candidate| default_logical_paths.contains(candidate.as_str()),
    )?;

    let disposition = disposition_query_value(&args);

    match resolved {
        ResolvedOpenTarget::WorkspacePath {
            group_id,
            selector,
            logical_path,
        } => {
            let (resolved_group_id, resolved_group_label) = match group_id.or(default_group_id) {
                Some(id) if selector.is_none() && !args.print_url => (Some(id), None),
                Some(id) if selector.is_none() => {
                    let id_str = id.hyphenated().to_string();
                    match resolve_group(socket, Some(&id_str)).await {
                        Ok((resolved_id, label)) => (Some(resolved_id), Some(label)),
                        Err(err) => return Err(err),
                    }
                }
                _ => match resolve_group(socket, selector.as_deref()).await {
                    Ok((id, label)) => (Some(id), Some(label)),
                    // Allow `spiti open /` without -w when daemon is stopped (Mac app navigates active workspace).
                    Err(_)
                        if explicit_flag.is_none()
                            && logical_path.as_str() == "/"
                            && !args.print_url =>
                    {
                        (None, None)
                    }
                    Err(err) => return Err(err),
                },
            };

            if args.print_url {
                let label = resolved_group_label.context(
                    "could not resolve workspace name for --print-url; pass -w <workspace> or start `spiti headless`",
                )?;
                let url = build_open_url(&label, logical_path.as_str(), disposition);
                writeln!(stdout().lock(), "{url}")?;
                return Ok(());
            }

            let request = MacUiCommandRequest {
                command: "navigate".to_owned(),
                params: Some(NavigateParams {
                    group: resolved_group_id.map(|id| id.hyphenated().to_string()),
                    path: logical_path.as_str(),
                    disposition,
                    activate: !args.background,
                }),
            };
            let _ =
                send_app_command(&request, args.background, "open", ResponseWait::Deadline).await?;
            Ok(())
        }
        ResolvedOpenTarget::LocalDirectory {
            canonical_dir,
            relative_path,
            create_if_missing,
        } => {
            let folder_str = canonical_dir.to_string_lossy().into_owned();
            if args.print_url {
                let url = build_open_folder_url(
                    &folder_str,
                    relative_path.as_deref(),
                    create_if_missing,
                    disposition,
                );
                writeln!(stdout().lock(), "{url}")?;
                return Ok(());
            }

            let request = MacUiCommandRequest {
                command: "open-folder".to_owned(),
                params: Some(OpenFolderParams {
                    folder: &folder_str,
                    path: relative_path.as_deref(),
                    create_if_missing,
                    disposition,
                    activate: !args.background,
                }),
            };
            let _ =
                send_app_command(&request, args.background, "open", ResponseWait::Deadline).await?;
            Ok(())
        }
        ResolvedOpenTarget::Uri { uri } => {
            if args.print_url {
                let printed = format_uri_for_print(&uri, disposition);
                writeln!(stdout().lock(), "{printed}")?;
                return Ok(());
            }

            let request = MacUiCommandRequest {
                command: "open-uri".to_owned(),
                params: Some(OpenUriParams {
                    uri: &uri,
                    disposition,
                    activate: !args.background,
                }),
            };
            let _ =
                send_app_command(&request, args.background, "open", ResponseWait::Deadline).await?;
            Ok(())
        }
    }
}

fn format_uri_for_print(uri: &str, disposition: Option<&str>) -> String {
    match disposition {
        Some(disp) => notes_peer::workspace_url::apply_spiti_uri_disposition(uri, disp),
        None => uri.to_owned(),
    }
}

fn collect_known_workspace_roots() -> Vec<KnownWorkspaceRoot> {
    let mut roots = Vec::new();
    // 1. Daemon-managed synced group markdown roots (~/spiti/groups/<uuid>/markdown).
    if let Ok(cfg) = ResolvedConfig::load(None, None, None)
        && let Ok(entries) = std::fs::read_dir(&cfg.groups_dir)
    {
        for entry in entries.flatten() {
            let name = entry.file_name();
            let Some(name_str) = name.to_str() else {
                continue;
            };
            let Ok(group_id) = Uuid::parse_str(name_str) else {
                continue;
            };
            let md_dir = entry.path().join("markdown");
            if let Ok(canonical) = std::fs::canonicalize(&md_dir)
                && canonical.is_dir()
            {
                roots.push(KnownWorkspaceRoot {
                    canonical_root: canonical,
                    synced_group_id: Some(group_id),
                });
            }
        }
    }
    // 2. Registered local directory workspaces (~/.spiti/workspaces.json).
    if let Ok(base_dir) = local_workspaces::default_workspaces_base_dir()
        && let Ok(records) = local_workspaces::load_registry(&base_dir)
    {
        for record in records {
            let canonical = std::fs::canonicalize(&record.root_path)
                .unwrap_or_else(|_| PathBuf::from(&record.root_path));
            let synced_group_id = record
                .group_id
                .as_deref()
                .and_then(|raw| Uuid::parse_str(raw).ok());
            roots.push(KnownWorkspaceRoot {
                canonical_root: canonical,
                synced_group_id,
            });
        }
    }
    roots
}

async fn probe_default_workspace_paths(
    socket: &Path,
    env_selector: Option<&str>,
) -> (Option<Uuid>, BTreeSet<String>) {
    let Ok((group_id, _)) = resolve_group(socket, env_selector).await else {
        return (None, BTreeSet::new());
    };
    let mut prefixes = BTreeSet::new();
    let req = ControlRequest::List {
        group: Some(group_id.hyphenated().to_string()),
        prefix: None,
    };
    if let Ok(value) = rpc(socket, &req).await
        && let Some(notes) = value.get("notes").and_then(|v| v.as_array())
    {
        for note in notes {
            let Some(raw) = note
                .get("path")
                .or_else(|| note.get("logical_path"))
                .and_then(|v| v.as_str())
            else {
                continue;
            };
            let normalized = raw
                .strip_suffix(".md")
                .or_else(|| raw.strip_suffix(".MD"))
                .unwrap_or(raw);
            let clean = if normalized.starts_with('/') {
                normalized.to_owned()
            } else {
                format!("/{normalized}")
            };
            let segments: Vec<&str> = clean
                .trim_start_matches('/')
                .split('/')
                .filter(|s| !s.is_empty())
                .collect();
            for len in 1..=segments.len() {
                prefixes.insert(format!("/{}", segments[..len].join("/")));
            }
        }
    }
    (Some(group_id), prefixes)
}

fn disposition_query_value(args: &OpenArgs) -> Option<&'static str> {
    if args.new_window {
        Some("new-window")
    } else if args.new_tab {
        Some("new-tab")
    } else if args.background_tab {
        Some("background-tab")
    } else {
        args.split.map(|dir| dir.query_value())
    }
}

pub(crate) fn build_open_url(
    group_label: &str,
    logical_path: &str,
    disposition: Option<&str>,
) -> String {
    let encoded_path = percent_encode_query_value(logical_path);
    let normalized_path = if encoded_path.starts_with('/') {
        encoded_path
    } else {
        format!("/{encoded_path}")
    };
    let mut url = format!("spiti://{group_label}{normalized_path}");
    if let Some(disposition) = disposition {
        let _ = write!(url, "?disposition={disposition}");
    }
    url
}

pub(crate) fn build_open_folder_url(
    folder_path: &str,
    relative_path: Option<&str>,
    create_if_missing: bool,
    disposition: Option<&str>,
) -> String {
    let mut url = format!(
        "spiti://folder?path={}",
        percent_encode_query_value(folder_path)
    );
    if let Some(file) = relative_path {
        let _ = write!(url, "&file={}", percent_encode_query_value(file));
    }
    if create_if_missing {
        url.push_str("&create=1");
    }
    if let Some(disposition) = disposition {
        let _ = write!(url, "&disposition={disposition}");
    }
    url
}

fn percent_encode_query_value(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    for byte in raw.bytes() {
        let is_unreserved =
            byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~' | b'/');
        if is_unreserved {
            out.push(byte as char);
        } else {
            let _ = write!(out, "%{byte:02X}");
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use clap::Parser;

    use super::*;
    use crate::spiti_cli::{Cli, Command, OpenSplitDirection};

    #[test]
    fn builds_canonical_logical_path_url() {
        assert_eq!(
            build_open_url("personal", "/projects/spiti", None),
            "spiti://personal/projects/spiti"
        );
        assert_eq!(
            build_open_url("personal", "/", Some("new-window")),
            "spiti://personal/?disposition=new-window"
        );
        assert_eq!(
            build_open_url("family-notes", "/notes/my doc & more", Some("split-right")),
            "spiti://family-notes/notes/my%20doc%20%26%20more?disposition=split-right"
        );
    }

    #[test]
    fn formats_uri_for_print_with_and_without_disposition() {
        assert_eq!(
            format_uri_for_print("spiti://personal/projects/spiti", Some("new-tab")),
            "spiti://personal/projects/spiti?disposition=new-tab"
        );
        assert_eq!(
            format_uri_for_print(
                "spiti://personal/projects/spiti?disposition=split-left&item=abc#top",
                Some("new-window")
            ),
            "spiti://personal/projects/spiti?item=abc&disposition=new-window#top"
        );
        assert_eq!(
            format_uri_for_print("spiti://invite#secret", Some("new-tab")),
            "spiti://invite#secret"
        );
        assert_eq!(
            format_uri_for_print("spiti://pair#pair.token", Some("new-tab")),
            "spiti://pair#pair.token"
        );
        assert_eq!(
            format_uri_for_print("https://example.com/docs", Some("new-tab")),
            "https://example.com/docs"
        );
        assert_eq!(
            format_uri_for_print("https://example.com/docs", None),
            "https://example.com/docs"
        );
    }

    #[test]
    fn cli_parses_open_with_uri_and_flags() {
        let parsed = Cli::try_parse_from([
            "spiti",
            "open",
            "https://example.com/docs?q=1",
            "--split=right",
            "--print-url",
        ])
        .unwrap();
        let Some(Command::Open(args)) = parsed.command else {
            panic!("expected open subcommand");
        };
        assert_eq!(args.path, "https://example.com/docs?q=1");
        assert_eq!(args.split, Some(OpenSplitDirection::Right));
        assert!(args.print_url);
    }
}
