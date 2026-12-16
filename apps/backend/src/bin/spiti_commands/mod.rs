mod search;
pub(crate) use search::search;

use std::{
    fs::File,
    io::{Read, Write, stdout},
    path::Path,
    time::Duration,
};

use anyhow::{Context, Result, ensure};
use serde::Deserialize;
use serde_json::Value;
use spiti::{
    control_socket::ControlRequest,
    force::ForceOption,
    guarded_edit::{BatchEntry, GuardedRequest, PropertyAction},
};
use tokio::time::timeout;
use uuid::Uuid;

use super::{
    MAX_STDIN_BYTES, env_session, send_rpc,
    spiti_cli::{PropertiesCommand, PropertyWriteArgs},
};

#[derive(Deserialize)]
struct Group {
    id: Uuid,
    name: String,
    #[serde(default)]
    slug: Option<String>,
}

#[derive(Deserialize)]
struct Groups {
    groups: Vec<Group>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Manifest {
    version: u32,
    edits: Vec<ManifestEntry>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ManifestEntry {
    path: String,
    file: String,
    base_sha256: Option<String>,
}

async fn rpc(socket: &Path, request: &ControlRequest) -> Result<Value> {
    timeout(Duration::from_secs(45), send_rpc(socket, request))
        .await
        .context("peer response timed out; read the affected notes before retrying")?
}

pub(super) async fn guarded_manifest(
    socket: &Path,
    selector: &str,
    manifest_path: &Path,
    dry_run: bool,
    force: Vec<ForceOption>,
) -> Result<()> {
    let request = build_batch_request(manifest_path, dry_run, force)?;
    send_guarded(socket, selector, request).await
}

pub(super) async fn guarded_properties(
    socket: &Path,
    selector: &str,
    action: PropertiesCommand,
) -> Result<()> {
    let request = build_properties_request(action)?;
    send_guarded(socket, selector, request).await
}

async fn send_guarded(socket: &Path, selector: &str, request: GuardedRequest) -> Result<()> {
    let group_id = resolve_group(socket, selector).await?;
    let request = ControlRequest::Guarded { group_id, request };
    ensure!(
        serde_json::to_vec(&request)?.len() as u64 <= MAX_STDIN_BYTES,
        "guarded request exceeds 4 MiB"
    );
    let response = rpc(socket, &request).await?;
    ensure!(
        response
            .get("group_id")
            .and_then(Value::as_str)
            .and_then(|id| Uuid::parse_str(id).ok())
            == Some(group_id),
        "peer response used an unexpected group ID"
    );
    print_json(&response)?;
    let blocked = |item: &Value| {
        !matches!(
            item["status"].as_str(),
            Some(
                "would_create"
                    | "would_replace"
                    | "created"
                    | "replaced"
                    | "already_current"
                    | "read"
                    | "updated"
                    | "deleted"
            )
        )
    };
    let failed = response["results"]
        .as_array()
        .map_or_else(|| blocked(&response), |results| results.iter().any(blocked));
    if failed {
        std::process::exit(3);
    }
    Ok(())
}

async fn resolve_group(socket: &Path, selector: &str) -> Result<Uuid> {
    let id = match Uuid::parse_str(selector) {
        Ok(id) => id,
        Err(_) => {
            let groups: Groups =
                serde_json::from_value(rpc(socket, &ControlRequest::ListGroups).await?)?;
            let mut matching = groups
                .groups
                .iter()
                .filter(|group| group.name == selector || group.slug.as_deref() == Some(selector));
            let id = matching
                .next()
                .with_context(|| format!("no group {selector:?} on this socket; run spiti groups"))?
                .id;
            ensure!(
                matching.next().is_none(),
                "group {selector:?} is ambiguous; use the UUID"
            );
            id
        }
    };
    Ok(id)
}

fn print_json(response: &Value) -> Result<()> {
    writeln!(
        stdout().lock(),
        "{}",
        serde_json::to_string_pretty(response)?
    )?;
    Ok(())
}

fn read_text(path: &Path, limit: u64) -> Result<String> {
    let mut text = String::new();
    File::open(path)
        .with_context(|| format!("open {}", path.display()))?
        .take(limit + 1)
        .read_to_string(&mut text)
        .with_context(|| format!("read {}", path.display()))?;
    ensure!(text.len() as u64 <= limit, "content exceeds request limit");
    Ok(text)
}

fn build_batch_request(
    path: &Path,
    dry_run: bool,
    force: Vec<ForceOption>,
) -> Result<GuardedRequest> {
    let manifest: Manifest = serde_json::from_str(&read_text(path, MAX_STDIN_BYTES)?)
        .context("invalid edit manifest JSON")?;
    ensure!(
        manifest.version == 1,
        "unsupported manifest version {}",
        manifest.version
    );
    let parent = path.parent().context("manifest needs a file name")?;
    let mut remaining = MAX_STDIN_BYTES;
    let entries = manifest
        .edits
        .into_iter()
        .map(|edit| {
            let text = read_text(&parent.join(edit.file), remaining)?;
            remaining -= text.len() as u64;
            Ok(BatchEntry {
                path: edit.path,
                text,
                base_sha256: edit.base_sha256,
            })
        })
        .collect::<Result<Vec<_>>>()?;
    Ok(GuardedRequest::Batch {
        version: manifest.version,
        entries,
        dry_run,
        force,
        session: env_session(),
    })
}

fn parse_property_write_value(args: &PropertyWriteArgs) -> Result<Value> {
    if let Some(raw) = &args.value {
        Ok(Value::String(raw.clone()))
    } else if let Some(raw_json) = &args.value_json {
        serde_json::from_str(raw_json).context("invalid property JSON")
    } else {
        anyhow::bail!("specify --value or --value-json")
    }
}

fn build_properties_request(action: PropertiesCommand) -> Result<GuardedRequest> {
    let (path, operation) = match action {
        PropertiesCommand::List { path } => (path, PropertyAction::List),
        PropertiesCommand::Get { path, key } => (path, PropertyAction::Get { key }),
        PropertiesCommand::Create(args) => {
            let value = parse_property_write_value(&args)?;
            (
                args.path,
                PropertyAction::Create {
                    key: args.key,
                    value,
                    base_sha256: args.base_sha256,
                },
            )
        }
        PropertiesCommand::Update(args) => {
            let value = parse_property_write_value(&args)?;
            (
                args.path,
                PropertyAction::Update {
                    key: args.key,
                    value,
                    base_sha256: args.base_sha256,
                },
            )
        }
        PropertiesCommand::Delete {
            path,
            key,
            base_sha256,
        } => (path, PropertyAction::Delete { key, base_sha256 }),
    };
    Ok(GuardedRequest::Properties {
        path,
        operation,
        session: env_session(),
    })
}
