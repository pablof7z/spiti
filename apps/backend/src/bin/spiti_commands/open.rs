use std::{
    collections::BTreeSet,
    env,
    io::{Write, stdout},
    path::{Path, PathBuf},
};

use anyhow::{Context, Result, bail};
use notes_peer::{
    placement_vocabulary::{
        DISPOSITION_PARAM_ID, OpenDisposition, SPLIT_SIZE_PARAM_ID, SplitPaneSize,
    },
    workspace_url::{
        FfiSpitiFolderDeepLink, FfiSpitiNoteDeepLink, FfiSpitiUrl, FfiWorkspaceAddress,
        apply_spiti_uri_placement, format_spiti_url, workspace_address_for_group_id,
    },
};
use spiti_host::{
    config::ResolvedConfig,
    control_socket::ControlRequest,
    local_workspaces,
    mac_ipc::{MacUiCommandRequest, MacUiRunParams},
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

    let disposition = resolve_disposition(&args);
    let split_size = match args.split_size.as_deref() {
        Some(raw) => {
            if !disposition.is_some_and(OpenDisposition::is_split) {
                bail!("--split-size requires --split");
            }
            let parsed = SplitPaneSize::parse(raw)
                .with_context(|| format!("invalid --split-size '{raw}'"))?;
            Some(parsed.wire_value())
        }
        None => None,
    };

    let canonical_uri = match resolved {
        ResolvedOpenTarget::WorkspacePath {
            group_id,
            selector,
            logical_path,
        } => {
            let resolved_group_id = match group_id.or(default_group_id) {
                Some(id) if selector.is_none() => Some(id),
                _ => match resolve_group(socket, selector.as_deref()).await {
                    Ok((id, _)) => Some(id),
                    // Allow `spiti open /` without -w when daemon is stopped (Mac app navigates active workspace).
                    Err(_)
                        if explicit_flag.is_none()
                            && logical_path.as_str() == "/"
                            && !args.print_url =>
                    {
                        None
                    }
                    Err(err) => return Err(err),
                },
            };

            if args.print_url && resolved_group_id.is_none() {
                bail!(
                    "could not resolve workspace for --print-url; pass -w <workspace> or start `spiti headless`"
                );
            }

            let workspace_address = match resolved_group_id {
                Some(id) => FfiWorkspaceAddress::Opaque {
                    host: workspace_address_for_group_id(id.hyphenated().to_string())
                        .context("could not derive workspace address")?,
                },
                None => FfiWorkspaceAddress::DefaultLocal,
            };
            format_spiti_url(FfiSpitiUrl::Note {
                link: FfiSpitiNoteDeepLink {
                    workspace_address,
                    path: logical_path.as_str().to_owned(),
                    item_id: None,
                    disposition: disposition.map(|d| d.wire_value().to_owned()),
                    split_size: split_size.clone(),
                },
            })
            .context("could not format canonical spiti:// note URL")?
        }
        ResolvedOpenTarget::LocalDirectory {
            canonical_dir,
            relative_path,
            create_if_missing,
        } => {
            let folder_str = canonical_dir.to_string_lossy().into_owned();
            format_spiti_url(FfiSpitiUrl::Folder {
                link: FfiSpitiFolderDeepLink {
                    folder_path: folder_str,
                    relative_path,
                    create_if_missing,
                    disposition: disposition.map(|d| d.wire_value().to_owned()),
                    split_size: split_size.clone(),
                },
            })
            .context("could not format canonical spiti:// folder URL")?
        }
        ResolvedOpenTarget::Uri { uri } => {
            format_uri_for_print(&uri, disposition, split_size.as_deref())?
        }
    };

    if args.print_url {
        writeln!(stdout().lock(), "{canonical_uri}")?;
        return Ok(());
    }

    let request = build_open_run_request(
        &canonical_uri,
        disposition,
        split_size.as_deref(),
        !args.background,
    );
    let _ = send_app_command(&request, args.background, "open", ResponseWait::Deadline).await?;
    Ok(())
}

pub(crate) fn build_open_run_request(
    uri: &str,
    disposition: Option<OpenDisposition>,
    split_size: Option<&str>,
    activate: bool,
) -> MacUiCommandRequest<MacUiRunParams> {
    let mut arguments = serde_json::Map::new();
    arguments.insert("uri".to_owned(), serde_json::Value::String(uri.to_owned()));
    if let Some(disp) = disposition {
        arguments.insert(
            DISPOSITION_PARAM_ID.to_owned(),
            serde_json::Value::String(disp.wire_value().to_owned()),
        );
    }
    if let Some(size) = split_size {
        arguments.insert(
            SPLIT_SIZE_PARAM_ID.to_owned(),
            serde_json::Value::String(size.to_owned()),
        );
    }
    MacUiCommandRequest {
        command: "run".to_owned(),
        params: Some(MacUiRunParams {
            id: "workspace.open-uri".to_owned(),
            activate,
            path: None,
            // Canonical spiti:// URI is the sole destination; omit workspace_address.
            workspace_address: None,
            invocation_context: None,
            arguments,
        }),
    }
}

fn format_uri_for_print(
    uri: &str,
    disposition: Option<OpenDisposition>,
    split_size: Option<&str>,
) -> Result<String> {
    match disposition {
        Some(disp) => {
            apply_spiti_uri_placement(uri, disp, split_size.and_then(SplitPaneSize::parse))
                .map_err(anyhow::Error::msg)
        }
        None => Ok(uri.to_owned()),
    }
}

fn collect_known_workspace_roots() -> Vec<KnownWorkspaceRoot> {
    let mut roots = Vec::new();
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

fn resolve_disposition(args: &OpenArgs) -> Option<OpenDisposition> {
    if args.new_window {
        Some(OpenDisposition::NewWindow)
    } else if args.new_tab {
        Some(OpenDisposition::NewTab)
    } else if args.background_tab {
        Some(OpenDisposition::BackgroundTab)
    } else {
        args.split
            .map(crate::spiti_cli::OpenSplitDirection::disposition)
    }
}

#[cfg(test)]
mod tests {
    use clap::Parser;

    use super::*;
    use crate::spiti_cli::{Cli, Command, OpenSplitDirection};

    #[test]
    fn builds_run_rpc_for_split_with_size() {
        let group_id = Uuid::parse_str("11111111-2222-3333-4444-555555555555").unwrap();
        let addr = workspace_address_for_group_id(group_id.hyphenated().to_string()).unwrap();
        let uri = format_spiti_url(FfiSpitiUrl::Note {
            link: FfiSpitiNoteDeepLink {
                workspace_address: FfiWorkspaceAddress::Opaque { host: addr.clone() },
                path: "/projects/spiti".to_owned(),
                item_id: None,
                disposition: Some("split-right".to_owned()),
                split_size: Some("33%".to_owned()),
            },
        })
        .unwrap();
        assert_eq!(
            uri,
            format!("spiti://{addr}/projects/spiti?disposition=split-right&split-size=33%25")
        );
        let req =
            build_open_run_request(&uri, Some(OpenDisposition::SplitRight), Some("33%"), true);
        assert_eq!(req.command, "run");
        let params = req.params.unwrap();
        assert_eq!(params.id, "workspace.open-uri");
        assert!(params.workspace_address.is_none());
        assert_eq!(params.arguments["uri"], uri);
        assert_eq!(params.arguments["disposition"], "split-right");
        assert_eq!(params.arguments["split-size"], "33%");
    }

    #[test]
    fn formats_uri_for_print_with_and_without_placement() {
        let group_id = Uuid::parse_str("11111111-2222-3333-4444-555555555555").unwrap();
        let addr = workspace_address_for_group_id(group_id.hyphenated().to_string()).unwrap();
        let base = format!("spiti://{addr}/projects/spiti");
        assert_eq!(
            format_uri_for_print(&base, Some(OpenDisposition::NewTab), None).unwrap(),
            format!("spiti://{addr}/projects/spiti?disposition=new-tab")
        );
        assert_eq!(
            format_uri_for_print(&base, Some(OpenDisposition::SplitRight), Some("33%")).unwrap(),
            format!("spiti://{addr}/projects/spiti?disposition=split-right&split-size=33%25")
        );
        assert_eq!(
            format_uri_for_print(
                "https://example.com/docs",
                Some(OpenDisposition::NewTab),
                None
            )
            .unwrap(),
            "https://example.com/docs"
        );
    }

    #[test]
    fn cli_parses_open_with_split_and_split_size() {
        let parsed = Cli::try_parse_from([
            "spiti",
            "open",
            "https://example.com/docs?q=1",
            "--split=right",
            "--split-size=33%",
            "--print-url",
        ])
        .unwrap();
        let Some(Command::Open(args)) = parsed.command else {
            panic!("expected open subcommand");
        };
        assert_eq!(args.path, "https://example.com/docs?q=1");
        assert_eq!(args.split, Some(OpenSplitDirection::Right));
        assert_eq!(args.split_size.as_deref(), Some("33%"));
        assert!(args.print_url);
    }
}
