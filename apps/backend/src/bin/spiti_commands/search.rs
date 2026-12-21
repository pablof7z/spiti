use std::{
    collections::{HashMap, HashSet},
    io::{Read, Write, stdin},
    path::Path,
    process::{Command, Stdio},
};

use anyhow::{Context, Result, ensure};
use notes_peer::{logical_path::PathResolver, workspace_path::WorkspacePath};
use serde_json::{Value, json};
use spiti_host::{
    cli_path::sanitize_search_result, control_socket::ControlRequest, outline::DocumentOutline,
};
use uuid::Uuid;

use super::{MAX_STDIN_BYTES, print_json, read_text, rpc};
use crate::spiti_cli::{ListArgs, NoteQueryArgs, ReadArgs, SearchArgs};

pub(crate) async fn search(socket: &Path, selector: Option<&str>, args: SearchArgs) -> Result<()> {
    let (view, view_path) = match args.view.as_deref() {
        Some(path) if path == "-" || Path::new(path).is_file() => (Some(read_view(path)?), None),
        Some(path) => (None, Some(path.to_owned())),
        None => (None, None),
    };
    let evaluated = evaluate(
        socket,
        selector,
        Query {
            view,
            view_path,
            text: args.text,
            member_id: args.as_member,
            time_zone: args.time_zone,
            overlay: None,
        },
    )
    .await?;
    let mut result = evaluated.result;
    sanitize_search_result(&mut result, &evaluated.resolver);
    result["group"] = evaluated.snapshot["group"].clone();
    print_json(&result)
}

struct Query {
    view: Option<Value>,
    view_path: Option<String>,
    text: Option<String>,
    member_id: Option<Uuid>,
    time_zone: Option<String>,
    overlay: Option<Value>,
}

impl Query {
    fn notes(args: NoteQueryArgs, prefix: Option<&str>) -> Result<Self> {
        let mut rules = Vec::new();
        if let Some(prefix) = prefix {
            rules.push(json!(["path", "under", prefix]));
        }
        if let Some(member) = args.created_by {
            ensure!(!member.trim().is_empty(), "--created-by requires a member");
            rules.push(json!(["property:created_by", "=", member]));
        }
        for rule in args.rules {
            let rule = serde_json::from_str::<Value>(&rule).context("invalid --where View rule")?;
            ensure!(rule.is_array(), "--where requires a View rule array");
            rules.push(rule);
        }
        let view = args.query_file.as_deref().map(read_view).transpose()?;
        Ok(Self {
            view,
            view_path: args.view,
            text: None,
            member_id: args.as_member,
            time_zone: args.time_zone,
            overlay: Some(json!({
                "filter": {"all": rules},
                "sort": args.sort,
                "limit": args.limit,
            })),
        })
    }
}

/// Carries the captured notes alongside the evaluation so result projection never
/// reads a note at a path that may since have moved or been reused.
struct Evaluation {
    snapshot: Value,
    result: Value,
    resolver: PathResolver,
    note_ids: HashMap<String, Value>,
}

impl Evaluation {
    fn entries(&self) -> Result<&[Value]> {
        self.result["entries"]
            .as_array()
            .map(Vec::as_slice)
            .context("search evaluator did not return note entries")
    }

    fn captured_note(&self, entry: &Value) -> Result<(&Value, WorkspacePath)> {
        let raw_path = entry["path"].as_str().context("missing result path")?;
        let notes = self.snapshot["notes"]
            .as_array()
            .context("peer response did not contain note snapshots")?;
        let note = notes
            .iter()
            .find(|note| note["path"].as_str() == Some(raw_path))
            .context("ordered result did not have a captured note")?;
        Ok((note, WorkspacePath::parse(raw_path)?))
    }
}

pub(crate) async fn list_query(socket: &Path, group: Option<&str>, args: ListArgs) -> Result<()> {
    let evaluated = evaluate(
        socket,
        group,
        Query::notes(args.query, args.prefix.as_deref())?,
    )
    .await?;
    let mut notes = Vec::new();
    for entry in evaluated.entries()? {
        let (note, path) = evaluated.captured_note(entry)?;
        let logical = evaluated.resolver.logical_for_storage(&path);
        if args.json {
            notes.push(json!({
                "path": logical.as_str(),
                "created_at_ms": note["createdAtMs"],
                "updated_at_ms": note["updatedAtMs"],
            }));
        } else {
            println!("{logical}");
        }
    }
    if args.json {
        print_json(&json!({"version": 1, "group": evaluated.snapshot["group"], "notes": notes}))?;
    }
    Ok(())
}

pub(crate) async fn read_query(socket: &Path, group: Option<&str>, args: ReadArgs) -> Result<()> {
    ensure!(
        args.path.is_none(),
        "use either a note path or query options"
    );
    ensure!(args.depth.is_none(), "--depth requires an exact note path");
    let evaluated = evaluate(socket, group, Query::notes(args.query, None)?).await?;
    let entries = evaluated.entries()?;
    ensure!(!entries.is_empty(), "no notes match the query");
    ensure!(
        entries.len() == 1,
        "query matches multiple notes; narrow it or use --limit 1"
    );
    let (note, path) = evaluated.captured_note(&entries[0])?;
    let text = note["text"]
        .as_str()
        .context("captured note has no Markdown")?;
    if args.json {
        let active: HashSet<_> = evaluated.snapshot["catalogPaths"]
            .as_array()
            .context("missing active paths from the note snapshot")?
            .iter()
            .filter_map(Value::as_str)
            .collect();
        let text_by_path: HashMap<_, _> = evaluated.snapshot["notes"]
            .as_array()
            .context("missing files from the note snapshot")?
            .iter()
            .filter_map(|row| Some((row["path"].as_str()?, row["text"].as_str()?)))
            .collect();
        let mut result =
            DocumentOutline::parse_with_resolver(&path, text, Some(&evaluated.resolver))?
                .to_read_json(
                    0,
                    &evaluated.resolver,
                    &|path| active.contains(path.as_str()),
                    &|path| {
                        Ok(text_by_path
                            .get(path.as_str())
                            .map(|text| (*text).to_owned()))
                    },
                )?;
        let captured_properties = note["properties"]
            .as_object()
            .context("missing note properties")?;
        let registry = notes_peer::plugins::PluginRegistry::compiled();
        if let Some(fields) = result.as_object_mut() {
            fields.retain(|key, _| registry.property_owner(key).is_none());
            for (key, value) in captured_properties {
                if registry.property_owner(key).is_some() {
                    fields.insert(key.clone(), value.clone());
                }
            }
            let note_id = evaluated
                .note_ids
                .get(path.as_str())
                .context("missing captured note identity")?;
            fields.insert("note_id".into(), note_id.clone());
            fields.insert("created_at_ms".into(), note["createdAtMs"].clone());
            fields.insert("updated_at_ms".into(), note["updatedAtMs"].clone());
        }
        print_json(&result)?;
    } else {
        print!("{text}");
    }
    Ok(())
}

async fn evaluate(socket: &Path, group: Option<&str>, query: Query) -> Result<Evaluation> {
    ensure!(
        query.view.is_some()
            || query.view_path.is_some()
            || query.overlay.is_some()
            || query.text.as_deref().is_some_and(|t| !t.trim().is_empty()),
        "supply --view FILE_OR_PATH or non-empty --text TEXT"
    );

    let engine = spiti_host::search_engine::resolve_search_engine_path()?;
    let mut snapshot = rpc(
        socket,
        &ControlRequest::SearchSnapshot {
            group: group.map(str::to_owned),
            view_path: query.view_path.clone(),
            // Narrowing the candidate set before adding the overlay or resolving
            // an inherited View can exclude otherwise eligible notes.
            view: if query.view_path.is_none() && query.overlay.is_none() {
                query.view.clone()
            } else {
                None
            },
            member_id: query.member_id.map(|id| id.to_string()),
        },
    )
    .await?;
    let mappings: Vec<notes_peer::LogicalPathMapping> =
        serde_json::from_value(snapshot["catalogMappings"].clone())
            .context("peer search snapshot is missing canonical path mappings")?;
    let paths = mappings
        .into_iter()
        .map(notes_peer::LogicalPathMapping::into_path_info)
        .collect::<Result<Vec<_>>>()?;
    let resolver = PathResolver::from_resolved_paths(paths);
    let note_ids = snapshot["notes"]
        .as_array_mut()
        .context("missing files from the note snapshot")?
        .iter_mut()
        .filter_map(|row| {
            let row = row.as_object_mut()?;
            let path = row.get("path")?.as_str()?.to_owned();
            let id = row.remove("noteId")?;
            Some((path, id))
        })
        .collect();
    snapshot["view"] = query.view.unwrap_or(Value::Null);
    snapshot["extraText"] = serde_json::to_value(query.text)?;
    snapshot["timeZone"] = serde_json::to_value(query.time_zone)?;
    snapshot["noteQuery"] = query.overlay.unwrap_or(Value::Null);
    if let Some(member_id) = query.member_id {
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
    Ok(Evaluation {
        snapshot,
        resolver,
        note_ids,
        result: serde_json::from_slice(&output.stdout)
            .context("invalid data from search evaluator")?,
    })
}

fn read_view(path: &str) -> Result<Value> {
    let text = if path == "-" {
        let mut text = String::new();
        stdin()
            .take(MAX_STDIN_BYTES + 1)
            .read_to_string(&mut text)
            .context("read view JSON from stdin")?;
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
