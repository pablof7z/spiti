use std::{
    env,
    io::{Read, Write, stdin},
    path::Path,
    process::{Command, Stdio},
};

use anyhow::{Context, Result, bail, ensure};
use notes_peer::{logical_path::PathResolver, workspace_path::WorkspacePath};
use serde_json::Value;
use spiti::{
    cli_path::{missing_note_error, resolve_existing_with_hint, sanitize_search_result},
    control_socket::ControlRequest,
};
use uuid::Uuid;

use super::{MAX_STDIN_BYTES, print_json, read_text, resolve_group, rpc};
use crate::spiti_cli::SearchArgs;

pub(crate) async fn search(socket: &Path, selector: Option<&str>, args: SearchArgs) -> Result<()> {
    let mut view = None;
    let mut view_path = None;
    if let Some(raw) = args.view.as_deref() {
        if raw != "-" && !Path::new(raw).is_file() {
            view_path = Some(raw.to_string());
        } else {
            view = Some(read_view(raw)?);
        }
    }
    let text = args.text;
    let member_id = args.as_member;
    let time_zone = args.time_zone;

    ensure!(
        view.is_some()
            || view_path.is_some()
            || text.as_deref().is_some_and(|t| !t.trim().is_empty()),
        "supply --view FILE_OR_PATH or non-empty --text TEXT"
    );

    let engine = env::current_exe()?.with_file_name("spiti-search-engine");
    ensure!(
        engine.is_file(),
        "search evaluator is missing beside spiti; build it with apps/backend/scripts/build-search-engine.sh"
    );
    let (group_id, group_label) = resolve_group(socket, selector).await?;
    let mut snapshot = rpc(
        socket,
        &ControlRequest::SearchSnapshot {
            group_id,
            view: if view_path.is_none() {
                view.clone()
            } else {
                None
            },
            member_id: member_id.map(|id| id.to_string()),
        },
    )
    .await?;
    ensure!(
        snapshot
            .get("group_id")
            .and_then(Value::as_str)
            .and_then(|id| Uuid::parse_str(id).ok())
            == Some(group_id),
        "peer response used an unexpected search group"
    );
    let snapshot_paths: Vec<WorkspacePath> = snapshot
        .get("notes")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|note| note.get("path").and_then(Value::as_str))
        .filter_map(|path| WorkspacePath::parse(path).ok())
        .collect();
    let resolver = PathResolver::new(&snapshot_paths);
    let resolved_view_path = if let Some(raw_vp) = view_path.as_deref() {
        let (logical, existing, hint) = resolve_existing_with_hint(raw_vp, &resolver)
            .with_context(|| {
                format!("could not open view file or resolve workspace note '{raw_vp}'")
            })?;
        let Some(resolved) = existing else {
            bail!("{}", missing_note_error(&logical, hint.as_ref()));
        };
        Some(resolved.as_str().to_owned())
    } else {
        None
    };
    snapshot["view"] = view.unwrap_or(Value::Null);
    snapshot["viewPath"] = serde_json::to_value(resolved_view_path)?;
    snapshot["extraText"] = serde_json::to_value(text.as_deref())?;
    snapshot["timeZone"] = serde_json::to_value(time_zone.as_deref())?;
    if let Some(member_id) = member_id {
        snapshot["memberId"] = member_id.to_string().into();
    }

    let mut child = Command::new(engine)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::inherit())
        .spawn()
        .context("start Spiti search evaluator")?;
    let mut input = child.stdin.take().context("open search evaluator input")?;
    let write = serde_json::to_writer(&mut input, &snapshot)
        .and_then(|_| input.flush().map_err(serde_json::Error::io));
    drop(input);
    let output = child.wait_with_output()?;
    ensure!(output.status.success(), "Spiti search evaluator failed");
    write.context("send query to search evaluator")?;
    let mut result: Value =
        serde_json::from_slice(&output.stdout).context("invalid data from search evaluator")?;
    sanitize_search_result(&mut result, &resolver);
    result["group"] = group_label.into();
    print_json(&result)
}

fn read_view(path: &str) -> Result<Value> {
    let text = if path == "-" {
        let mut text = String::new();
        stdin()
            .take(MAX_STDIN_BYTES + 1)
            .read_to_string(&mut text)?;
        ensure!(
            text.len() as u64 <= MAX_STDIN_BYTES,
            "search view exceeds 4 MiB"
        );
        text
    } else {
        read_text(Path::new(path), MAX_STDIN_BYTES)?
    };
    let view: Value = serde_json::from_str(&text).context("invalid search query JSON")?;
    ensure!(view.is_object(), "view must be a JSON object");
    Ok(view)
}
