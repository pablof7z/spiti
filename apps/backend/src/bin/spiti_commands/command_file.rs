use std::path::PathBuf;

use anyhow::Result;
use clap::{Args, Subcommand};
use uuid::Uuid;

#[derive(Debug, Args)]
pub(crate) struct CommandFileArgs {
    /// A registered local workspace directory or one of its descendants
    #[arg(long)]
    folder: PathBuf,
    #[command(subcommand)]
    action: Action,
}

#[derive(Debug, Subcommand)]
enum Action {
    /// List command file paths
    List,
    /// Read a command file and its revision
    Read { path: String },
    /// Create a command from a JSON body file
    Create {
        /// Reuse this operation ID when retrying the same creation
        #[arg(long)]
        operation_id: Uuid,
        body: PathBuf,
    },
    /// Replace a command using its read revision and a JSON document file
    Replace {
        path: String,
        #[arg(long)]
        revision: String,
        document: PathBuf,
    },
    /// Copy an approved revision to registered local workspaces
    Copy {
        path: String,
        #[arg(long)]
        revision: String,
        #[arg(long)]
        operation_id: Uuid,
        /// Destination workspace directory. Repeat for multiple destinations.
        #[arg(long, required = true)]
        to: Vec<PathBuf>,
        /// Approved JSON object mapping each --to argument to its public input keys
        /// and destination note paths, e.g. {"./Studio":{"0.uri":"/Projects/Trip"}}.
        #[arg(long)]
        binding_review: Option<PathBuf>,
    },
    /// Delete a command using its read revision
    Delete {
        path: String,
        #[arg(long)]
        revision: String,
    },
}

#[cfg(target_os = "macos")]
pub(crate) async fn run(args: CommandFileArgs) -> Result<()> {
    use anyhow::{Context, ensure};
    use serde_json::json;
    use spiti_host::local_workspaces;

    use super::{MAX_STDIN_BYTES, print_json, read_text};

    let base = local_workspaces::default_workspaces_base_dir()?;
    let records = local_workspaces::load_registry(&base)?;
    let workspace = resolve_registered_folder(&args.folder, &records)?;
    let mut params = match args.action {
        Action::List => json!({"operation": "list"}),
        Action::Read { path } => json!({"operation": "read", "path": path}),
        Action::Create { operation_id, body } => json!({
            "operation": "create",
            "operation_id": operation_id,
            "document": read_text(&body, MAX_STDIN_BYTES)?,
        }),
        Action::Replace {
            path,
            revision,
            document,
        } => json!({
            "operation": "replace",
            "path": path,
            "revision": revision,
            "document": read_text(&document, MAX_STDIN_BYTES)?,
        }),
        Action::Copy {
            path,
            revision,
            operation_id,
            to,
            binding_review,
        } => {
            let reviews: std::collections::BTreeMap<
                PathBuf,
                std::collections::BTreeMap<String, String>,
            > = match binding_review {
                None => Default::default(),
                Some(file) => serde_json::from_str(&read_text(&file, MAX_STDIN_BYTES)?)
                    .context("read approved destination bindings")?,
            };
            ensure!(
                reviews.keys().all(|target| to.contains(target)),
                "Binding review contains a destination missing from --to."
            );
            let multiple = to.len() > 1;
            let mut outcomes = Vec::new();
            let mut all_copied = true;
            for target in to {
                let destination = target.canonicalize().ok().filter(|path| path.is_dir());
                let destination = destination
                    .as_deref()
                    .and_then(|path| local_workspaces::find_enclosing_workspace(&records, path))
                    .map(|(record, _)| record)
                    .filter(|record| record.group_id.is_none());
                let result = if let Some(destination) = destination {
                    send_request(json!({
                        "operation": "copy",
                        "workspace": workspace.id,
                        "path": path,
                        "revision": revision,
                        "operation_id": operation_id,
                        "destination": destination.id,
                        "reviewed_note_paths": reviews.get(&target),
                    }))
                    .await
                } else {
                    Err(anyhow::anyhow!(
                        "The requested destination workspace is unavailable."
                    ))
                };
                if !multiple {
                    return print_json(&result?);
                }
                let destination = target.to_string_lossy();
                match result {
                    Ok(receipt) => {
                        outcomes.push(json!({"destination": destination, "receipt": receipt}));
                    }
                    Err(error) => {
                        all_copied = false;
                        outcomes.push(json!({
                            "destination": destination,
                            "error": error.to_string(),
                        }));
                    }
                }
            }
            print_json(&outcomes)?;
            ensure!(all_copied, "One or more command copies did not complete.");
            return Ok(());
        }
        Action::Delete { path, revision } => json!({
            "operation": "delete",
            "path": path,
            "revision": revision,
        }),
    };
    params["workspace"] = json!(workspace.id);
    print_json(&send_request(params).await?)
}

#[cfg(target_os = "macos")]
pub(super) fn resolve_registered_folder<'a>(
    folder: &std::path::Path,
    records: &'a [spiti_host::local_workspaces::LocalWorkspaceRecord],
) -> Result<&'a spiti_host::local_workspaces::LocalWorkspaceRecord> {
    use anyhow::{Context, ensure};

    let folder = folder.canonicalize().context("resolve workspace folder")?;
    ensure!(folder.is_dir(), "workspace path is not a directory");
    let (workspace, _) = spiti_host::local_workspaces::find_enclosing_workspace(records, &folder)
        .context("open this workspace in Spiti+ before using saved commands")?;
    ensure!(
        workspace.group_id.is_none(),
        "shared command files are unavailable"
    );
    Ok(workspace)
}

#[cfg(target_os = "macos")]
async fn send_request(params: serde_json::Value) -> Result<serde_json::Value> {
    use anyhow::{Context, ensure};
    use spiti_host::mac_ipc::{MAX_MAC_UI_REQUEST_BYTES, MacUiCommandRequest};

    use super::mac_app;

    let request = MacUiCommandRequest {
        command: "command-file".into(),
        params: Some(params),
    };
    ensure!(
        serde_json::to_vec(&request)?.len() < MAX_MAC_UI_REQUEST_BYTES,
        "command file request exceeds the Mac workspace host limit"
    );
    let response = mac_app::send_app_command(
        &request,
        true,
        "command-file",
        mac_app::ResponseWait::UntilComplete,
    )
    .await?;
    response
        .result
        .context("Spiti+ returned no command file result")
}

#[cfg(not(target_os = "macos"))]
pub(crate) async fn run(_args: CommandFileArgs) -> Result<()> {
    anyhow::bail!("local command files require the Mac workspace host")
}
