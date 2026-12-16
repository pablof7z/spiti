mod search;
pub(crate) use search::{USAGE as SEARCH_USAGE, search};

use std::{
    fs::File,
    io::{Read, Write, stdout},
    path::Path,
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use serde::Deserialize;
use serde_json::Value;
use spiti::{
    control_socket::ControlRequest,
    guarded_edit::{BatchEntry, GuardedRequest, PropertyAction},
};
use tokio::time::timeout;
use uuid::Uuid;

use super::{MAX_STDIN_BYTES, env_session, send_rpc};

pub(super) const PROPERTY_USAGE: &str = "Usage:
  spiti --group NAME_OR_UUID properties list PATH
  spiti --group NAME_OR_UUID properties get PATH KEY
  spiti --group NAME_OR_UUID properties create PATH KEY (--value TEXT | --value-json JSON) --base-sha256 HEX
  spiti --group NAME_OR_UUID properties update PATH KEY (--value TEXT | --value-json JSON) --base-sha256 HEX
  spiti --group NAME_OR_UUID properties delete PATH KEY --base-sha256 HEX";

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

pub(super) async fn groups(socket: &Path, args: &[String]) -> Result<()> {
    ensure!(
        args.is_empty() || args == ["--json"],
        "usage: spiti groups [--json]"
    );
    let response = rpc(socket, &ControlRequest::ListGroups).await?;
    if args == ["--json"] {
        print_json(&response)?;
    } else {
        for group in serde_json::from_value::<Groups>(response)?.groups {
            println!("{}\t{}", group.id, group.name);
        }
    }
    Ok(())
}

pub(super) async fn guarded(
    socket: &Path,
    selector: &str,
    command: &str,
    args: &[String],
) -> Result<()> {
    let request = match command {
        "edit" => batch(args)?,
        "properties" => properties(args)?,
        _ => unreachable!("only guarded commands call this function"),
    };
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

fn batch(args: &[String]) -> Result<GuardedRequest> {
    let mut manifest_path: Option<&Path> = None;
    let mut dry_run = false;
    let mut force = Vec::new();
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--manifest" => {
                let raw = args.get(i + 1).context("--manifest requires a FILE")?;
                manifest_path = Some(Path::new(raw));
                i += 2;
            }
            "--dry-run" => {
                dry_run = true;
                i += 1;
            }
            arg if arg == "--force" || arg.starts_with("--force=") => {
                force.extend(spiti::force::consume_cli_force_arg(args, &mut i)?);
            }
            _ => bail!(
                "usage: spiti --group NAME_OR_UUID edit --manifest FILE [--dry-run] [--force OPTION]"
            ),
        }
    }
    let path = manifest_path.context(
        "usage: spiti --group NAME_OR_UUID edit --manifest FILE [--dry-run] [--force OPTION]",
    )?;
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

fn properties(args: &[String]) -> Result<GuardedRequest> {
    let (path, operation) = match args {
        [action, path] if action == "list" => (path, PropertyAction::List),
        [action, path, key] if action == "get" => (path, PropertyAction::Get { key: key.clone() }),
        [action, path, key, flag, base] if action == "delete" && flag == "--base-sha256" => (
            path,
            PropertyAction::Delete {
                key: key.clone(),
                base_sha256: base.clone(),
            },
        ),
        [action, path, key, opts @ ..] if matches!(action.as_str(), "create" | "update") => {
            let mut value = None;
            let mut base_sha256 = None;
            let mut options = opts.chunks_exact(2);
            for pair in &mut options {
                match pair[0].as_str() {
                    "--value" if value.is_none() => value = Some(Value::String(pair[1].clone())),
                    "--value-json" if value.is_none() => {
                        value =
                            Some(serde_json::from_str(&pair[1]).context("invalid property JSON")?)
                    }
                    "--base-sha256" if base_sha256.is_none() => base_sha256 = Some(pair[1].clone()),
                    _ => bail!("{PROPERTY_USAGE}"),
                }
            }
            ensure!(options.remainder().is_empty(), "{PROPERTY_USAGE}");
            let value = value.context("specify --value or --value-json")?;
            let base_sha256 =
                base_sha256.context("specify --base-sha256 (see properties list PATH)")?;
            let key = key.clone();
            let operation = if action == "create" {
                PropertyAction::Create {
                    key,
                    value,
                    base_sha256,
                }
            } else {
                PropertyAction::Update {
                    key,
                    value,
                    base_sha256,
                }
            };
            (path, operation)
        }
        _ => bail!("{PROPERTY_USAGE}"),
    };
    Ok(GuardedRequest::Properties {
        path: path.clone(),
        operation,
        session: env_session(),
    })
}
