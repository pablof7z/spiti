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
    /// Copy an approved revision to another registered local workspace
    Copy {
        path: String,
        #[arg(long)]
        revision: String,
        #[arg(long)]
        operation_id: Uuid,
        #[arg(long)]
        to: PathBuf,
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
    use spiti_host::{
        local_workspaces,
        mac_ipc::{MAX_MAC_UI_REQUEST_BYTES, MacUiCommandRequest},
    };

    use super::{MAX_STDIN_BYTES, mac_app, print_json, read_text};

    let folder = args
        .folder
        .canonicalize()
        .context("resolve workspace folder")?;
    ensure!(folder.is_dir(), "workspace path is not a directory");
    let base = local_workspaces::default_workspaces_base_dir()?;
    let records = local_workspaces::load_registry(&base)?;
    let (workspace, _) = local_workspaces::find_enclosing_workspace(&records, &folder)
        .context("open this workspace in Spiti+ before editing command files")?;
    ensure!(
        workspace.group_id.is_none(),
        "shared command files are unavailable"
    );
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
        } => {
            let denied = || anyhow::anyhow!("The requested destination workspace is unavailable.");
            let to = to.canonicalize().map_err(|_| denied())?;
            ensure!(to.is_dir(), denied());
            let (destination, _) =
                local_workspaces::find_enclosing_workspace(&records, &to).ok_or_else(denied)?;
            ensure!(destination.group_id.is_none(), denied());
            json!({
                "operation": "copy",
                "path": path,
                "revision": revision,
                "operation_id": operation_id,
                "destination": destination.id,
            })
        }
        Action::Delete { path, revision } => json!({
            "operation": "delete",
            "path": path,
            "revision": revision,
        }),
    };
    params["workspace"] = json!(workspace.id);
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
    print_json(
        &response
            .result
            .context("Spiti+ returned no command file result")?,
    )
}

#[cfg(not(target_os = "macos"))]
pub(crate) async fn run(_args: CommandFileArgs) -> Result<()> {
    anyhow::bail!("local command files require the Mac workspace host")
}
