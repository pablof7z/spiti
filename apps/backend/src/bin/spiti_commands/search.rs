use std::{
    io::{Read, Write, stdin},
    path::Path,
    process::{Command, Stdio},
};

use anyhow::{Context, Result, ensure};
use serde_json::{Value, json};
use spiti_host::{
    control_socket::ControlRequest,
    search_engine::{EvaluatedSearch, QueryRead},
};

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
    print_json(&evaluated.into_search_result())
}

struct Query {
    view: Option<Value>,
    view_path: Option<String>,
    text: Option<String>,
    member_id: Option<String>,
    time_zone: Option<String>,
    overlay: Option<Value>,
}

impl Query {
    fn notes(args: NoteQueryArgs, prefix: Option<&str>, include_view_notes: bool) -> Result<Self> {
        let mut rules = Vec::new();
        if let Some(prefix) = prefix {
            rules.push(json!(["path", "under", prefix]));
        }
        let mut member_id = args.as_member;
        if let Some(member) = args.created_by {
            ensure!(!member.trim().is_empty(), "--created-by requires a member");
            if member.eq_ignore_ascii_case("me")
                && member_id.is_none()
                && let Ok(nsec) = std::env::var("AGENT_NSEC")
                && !nsec.trim().is_empty()
            {
                let key = notes_peer::nostr_identity::NostrKeypair::from_nsec(&nsec)
                    .map_err(|error| anyhow::anyhow!("invalid AGENT_NSEC: {error}"))?;
                member_id = Some(key.npub());
            }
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
            member_id,
            time_zone: args.time_zone,
            overlay: Some(json!({
                "filter": {"all": rules},
                "sort": args.sort,
                "limit": args.limit,
                "includeViewNotes": include_view_notes,
            })),
        })
    }
}

pub(crate) async fn list_query(socket: &Path, group: Option<&str>, args: ListArgs) -> Result<()> {
    let evaluated = evaluate(
        socket,
        group,
        Query::notes(args.query, args.prefix.as_deref(), true)?,
    )
    .await?;
    let notes = evaluated.list()?;
    if args.json {
        print_json(&json!({"version": 1, "group": evaluated.group, "notes": notes}))?;
    } else {
        for note in notes {
            println!("{}", note.path);
        }
    }
    Ok(())
}

pub(crate) async fn read_query(socket: &Path, group: Option<&str>, args: ReadArgs) -> Result<()> {
    ensure!(
        args.path.is_none(),
        "use either a note path or query options"
    );
    ensure!(args.depth.is_none(), "--depth requires an exact note path");
    let evaluated = evaluate(socket, group, Query::notes(args.query, None, false)?).await?;
    match evaluated.read(args.json)? {
        QueryRead::Json(note) => print_json(&note)?,
        QueryRead::Markdown(text) => print!("{text}"),
    }
    Ok(())
}

async fn evaluate(socket: &Path, group: Option<&str>, query: Query) -> Result<EvaluatedSearch> {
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
        },
    )
    .await?;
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
    let result =
        serde_json::from_slice(&output.stdout).context("invalid data from search evaluator")?;
    EvaluatedSearch::from_snapshot(&snapshot, result)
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
