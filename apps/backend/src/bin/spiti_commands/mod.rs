mod mac_app;
mod open;
mod run;
mod search;
pub(crate) use open::open;
pub(crate) use run::run_app_command;
pub(crate) use search::{list_query, read_query, search};

use std::{
    fs::File,
    io::{Read, Write, stdout},
    path::Path,
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use serde::Deserialize;
use serde_json::Value;
use spiti_host::{
    control_socket::ControlRequest,
    guarded_edit::{GuardedRequest, PropertyAction},
};
use tokio::time::timeout;
use uuid::Uuid;

use super::{MAX_STDIN_BYTES, env_session, send_rpc, spiti_cli::PropCommand};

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

async fn rpc(socket: &Path, request: &ControlRequest) -> Result<Value> {
    timeout(Duration::from_secs(45), send_rpc(socket, request))
        .await
        .context("peer response timed out; read the affected notes before retrying")?
}

pub(super) async fn guarded_properties(
    socket: &Path,
    selector: Option<&str>,
    action: PropCommand,
) -> Result<()> {
    let request = build_properties_request(action);
    send_guarded(socket, selector, request).await
}

async fn send_guarded(
    socket: &Path,
    selector: Option<&str>,
    request: GuardedRequest,
) -> Result<()> {
    let (group_id, group_label) = resolve_group(socket, selector).await?;
    let request = ControlRequest::Guarded { group_id, request };
    ensure!(
        serde_json::to_vec(&request)?.len() as u64 <= MAX_STDIN_BYTES,
        "guarded request exceeds 4 MiB"
    );
    let response = rpc(socket, &request).await?;
    ensure!(
        response.get("group").and_then(Value::as_str) == Some(group_label.as_str()),
        "peer response used an unexpected group"
    );
    print_json(&response)?;
    let blocked = |item: &Value| {
        !matches!(
            item["status"].as_str(),
            Some("created" | "already_current" | "read" | "updated" | "deleted")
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

fn group_display_label(group: &Group) -> String {
    if let Some(slug) = group.slug.as_deref().filter(|s| !s.is_empty()) {
        return slug.to_owned();
    }
    let slug = spiti_host::config::slugify_group_name(&group.name);
    if !slug.is_empty() {
        return slug;
    }
    group.id.to_string()
}

fn group_selector_id(selector: &str) -> Option<Uuid> {
    Uuid::parse_str(selector.trim()).ok()
}

pub(super) async fn resolve_group(socket: &Path, selector: Option<&str>) -> Result<(Uuid, String)> {
    let groups: Groups = serde_json::from_value(rpc(socket, &ControlRequest::ListGroups).await?)?;
    if let Some(sel) = selector.map(str::trim).filter(|s| !s.is_empty()) {
        if let Some(id) = group_selector_id(sel) {
            let label = groups
                .groups
                .iter()
                .find(|g| g.id == id)
                .map(group_display_label)
                .unwrap_or_else(|| id.to_string());
            return Ok((id, label));
        }
        let mut matching = groups.groups.iter().filter(|group| {
            group.name.eq_ignore_ascii_case(sel) || group.slug.as_deref() == Some(sel)
        });
        let matched = matching
            .next()
            .with_context(|| format!("no group {sel:?} on this socket; run 'spiti group list'"))?;
        ensure!(
            matching.next().is_none(),
            "group {sel:?} is ambiguous; run 'spiti group list' to see disambiguated slugs"
        );
        return Ok((matched.id, group_display_label(matched)));
    }

    match groups.groups.as_slice() {
        [] => bail!("no groups are joined yet; run 'spiti group join <invite>' first"),
        [only] => Ok((only.id, group_display_label(only))),
        many => {
            let mut available: Vec<String> = many.iter().map(group_display_label).collect();
            available.sort();
            bail!(
                "multiple groups are active; pass --group <GROUP> or set SPITI_GROUP. Available: {}",
                available.join(", ")
            );
        }
    }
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

fn build_properties_request(action: PropCommand) -> GuardedRequest {
    let (path, operation) = match action {
        PropCommand::List(args) => (args.path, PropertyAction::List),
        PropCommand::Get(args) => (args.path, PropertyAction::Get { key: args.key }),
        PropCommand::Set(args) => {
            let value = match (args.value, args.value_json) {
                (Some(text), None) => Value::String(text),
                (None, Some(val)) => val,
                _ => unreachable!("clap enforces mutually exclusive --value / --value-json"),
            };
            (
                args.path,
                PropertyAction::Set {
                    key: args.key,
                    value,
                    base_sha256: args.base_sha256,
                },
            )
        }
        PropCommand::Rm(args) => (
            args.path,
            PropertyAction::Delete {
                key: args.key,
                base_sha256: args.base_sha256,
            },
        ),
    };
    GuardedRequest::Properties {
        path,
        operation,
        session: env_session(),
    }
}
