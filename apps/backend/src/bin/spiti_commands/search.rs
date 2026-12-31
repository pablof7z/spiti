use std::{
    io::{Read, stdin},
    path::Path,
};

use anyhow::{Context, Result, ensure};
use notes_peer::view_engine::{NoteQueryOverlay, SearchEvaluateRequest};
use serde_json::{Value, json};
use spiti_host::{
    control_socket::ControlRequest,
    search_engine::{QueryRead, SearchEvaluateResponse},
};

use super::{MAX_STDIN_BYTES, print_json, read_text, rpc_typed};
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
            include_note_payload: false,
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
    overlay: Option<NoteQueryOverlay>,
    include_note_payload: bool,
}

impl Query {
    fn notes(args: NoteQueryArgs, prefix: Option<&str>, include_view_notes: bool) -> Result<Self> {
        let mut rules = Vec::new();
        if let Some(prefix) = prefix {
            rules.push(json!(["path", "in", [prefix]]));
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
        let limit = args
            .limit
            .map(|l| u32::try_from(l).context("Sort limit must be greater than 0."))
            .transpose()?;
        Ok(Self {
            view,
            view_path: args.view,
            text: None,
            member_id: args.as_member,
            time_zone: args.time_zone,
            overlay: Some(NoteQueryOverlay {
                include_view_notes,
                filter: json!({"all": rules}),
                sort: args.sort,
                limit,
            }),
            include_note_payload: true,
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
    let notes = evaluated.list();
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
    let evaluated = evaluate(socket, group, Query::notes(args.query, None, false)?).await?;
    match evaluated.read(args.json)? {
        QueryRead::Json(note) => print_json(&note)?,
        QueryRead::Markdown(text) => print!("{text}"),
    }
    Ok(())
}

async fn evaluate(
    socket: &Path,
    group: Option<&str>,
    query: Query,
) -> Result<SearchEvaluateResponse> {
    ensure!(
        query.view.is_some()
            || query.view_path.is_some()
            || query.overlay.is_some()
            || query.text.as_deref().is_some_and(|t| !t.trim().is_empty()),
        "supply --view FILE_OR_PATH or non-empty --text TEXT"
    );

    let member_id_override = match query.member_id {
        Some(id) => Some(id),
        None => match std::env::var("AGENT_NSEC") {
            Ok(raw) if !raw.trim().is_empty() => {
                let key = notes_peer::nostr_identity::NostrKeypair::from_nsec(&raw)
                    .map_err(|_| anyhow::anyhow!("invalid AGENT_NSEC"))?;
                Some(key.npub())
            }
            _ => None,
        },
    };

    rpc_typed(
        socket,
        &ControlRequest::SearchEvaluate {
            group: group.map(str::to_owned),
            request: SearchEvaluateRequest {
                view_json: query.view,
                view_path: query.view_path,
                extra_text: query.text,
                member_id_override,
                time_zone: query.time_zone,
                note_query: query.overlay,
                include_note_payload: query.include_note_payload,
                now_ms: None,
            },
        },
    )
    .await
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
