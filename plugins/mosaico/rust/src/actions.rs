//! Synced Mosaico Action definitions and logic-less prompt template engine.
//!
//! Pure Rust, zero UI or host-filesystem dependencies. Shared by interactive
//! omnibar execution, Settings preview/inspection (`query_plugin`), and
//! headless `spiti daemon` hooks (`invoke_note_action`).

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use spiti_extension_core::{CommandInvocationContext, ExtensionError};

/// One user-configured Mosaico Action stored in synced group plugin settings.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MosaicoAction {
    pub id: String,
    pub title: String,
    pub prompt: String,
    /// Optional human-readable question asked inline in the omnibar when running this action.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ask_question: Option<String>,
}

/// Synced per-group Mosaico settings (`plugins.settings.mosaico` in `.settings.json`).
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct MosaicoGroupSettings {
    #[serde(default)]
    pub actions: Vec<MosaicoAction>,
}

impl MosaicoGroupSettings {
    pub(crate) fn resolve_action(&self, selector: &str) -> Option<&MosaicoAction> {
        self.actions
            .iter()
            .find(|action| action.id.eq_ignore_ascii_case(selector))
            .or_else(|| {
                self.actions
                    .iter()
                    .find(|action| action.title.eq_ignore_ascii_case(selector))
            })
    }
}

/// One `{ask:<question>}` interactive input slot extracted from an action's prompt template.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AskPromptSpec {
    /// Deterministic argument key (`ask_0`, `ask_1`, ...).
    pub key: String,
    /// Human-readable question text inside `{ask:...}`.
    pub question: String,
}

/// Structured inspection response returned to Swift via `actions_projection_delta` and `inspect_invoked_action`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActionInspection {
    pub action: MosaicoAction,
    pub ask_prompts: Vec<AskPromptSpec>,
    pub uses_selection: bool,
}

/// Wire DTO returned by `query_plugin("actions_projection_delta", ...)`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MosaicoActionProjectionDeltaDto {
    pub revision: u64,
    pub full_snapshot: bool,
    pub actions: Vec<ActionInspection>,
}

/// Revisioned in-memory cache of inspected Mosaico actions owned by `MosaicoPlugin`.
/// On a 1-action edit, re-inspects only the modified action rather than reparsing every action.
#[derive(Debug, Default)]
pub struct MosaicoActionProjection {
    revision: u64,
    ordered_ids: Vec<String>,
    by_id: BTreeMap<String, ActionInspection>,
    #[cfg(test)]
    inspected_action_count: u64,
}

impl MosaicoActionProjection {
    pub fn apply_settings(
        &mut self,
        revision: u64,
        settings: Option<&spiti_extension_core::JsonObject>,
    ) {
        let parsed: MosaicoGroupSettings = settings
            .and_then(|obj| obj.deserialize().ok())
            .unwrap_or_default();
        let mut next_ids = Vec::with_capacity(parsed.actions.len());
        let mut next_by_id = BTreeMap::new();
        for action in parsed.actions {
            let key = action.id.to_ascii_lowercase();
            next_ids.push(key.clone());
            if let Some(existing) = self.by_id.get(&key) {
                if existing.action == action {
                    next_by_id.insert(key, existing.clone());
                    continue;
                }
            }
            #[cfg(test)]
            {
                self.inspected_action_count += 1;
            }
            next_by_id.insert(key, inspect_action(action));
        }
        self.revision = revision;
        self.ordered_ids = next_ids;
        self.by_id = next_by_id;
    }

    pub fn delta(&self, since_revision: u64) -> MosaicoActionProjectionDeltaDto {
        if since_revision != 0 && since_revision == self.revision {
            return MosaicoActionProjectionDeltaDto {
                revision: self.revision,
                full_snapshot: false,
                actions: Vec::new(),
            };
        }
        let actions = self
            .ordered_ids
            .iter()
            .filter_map(|id| self.by_id.get(id).cloned())
            .collect();
        MosaicoActionProjectionDeltaDto {
            revision: self.revision,
            full_snapshot: true,
            actions,
        }
    }

    pub fn resolve_action(&self, selector: &str) -> Option<MosaicoAction> {
        let lower = selector.to_ascii_lowercase();
        if let Some(found) = self.by_id.get(&lower) {
            return Some(found.action.clone());
        }
        self.ordered_ids
            .iter()
            .filter_map(|id| self.by_id.get(id))
            .find(|entry| entry.action.title.eq_ignore_ascii_case(selector))
            .map(|entry| entry.action.clone())
    }
}

pub(crate) fn mutate_actions_settings(
    mutation_id: &str,
    params_json: &str,
    current: Option<&spiti_extension_core::JsonObject>,
) -> Result<Option<spiti_extension_core::JsonObject>, ExtensionError> {
    let mut settings: MosaicoGroupSettings = current
        .and_then(|obj| obj.deserialize().ok())
        .unwrap_or_default();

    match mutation_id {
        "upsert_action" => {
            let action: MosaicoAction = serde_json::from_str(params_json).map_err(|e| {
                ExtensionError::InvalidAction(format!("invalid upsert_action params: {e}"))
            })?;
            if let Some(slot) = settings
                .actions
                .iter_mut()
                .find(|a| a.id.eq_ignore_ascii_case(&action.id))
            {
                *slot = action;
            } else {
                settings.actions.push(action);
            }
        }
        "rename_action" => {
            #[derive(Deserialize)]
            struct RenameParams {
                old_id: String,
                action: MosaicoAction,
            }
            let params: RenameParams = serde_json::from_str(params_json).map_err(|e| {
                ExtensionError::InvalidAction(format!("invalid rename_action params: {e}"))
            })?;
            if let Some(idx) = settings
                .actions
                .iter()
                .position(|a| a.id.eq_ignore_ascii_case(&params.old_id))
            {
                settings.actions[idx] = params.action;
            } else {
                settings.actions.push(params.action);
            }
        }
        "delete_action" => {
            #[derive(Deserialize)]
            struct DeleteParams {
                id: String,
            }
            let params: DeleteParams = serde_json::from_str(params_json).map_err(|e| {
                ExtensionError::InvalidAction(format!("invalid delete_action params: {e}"))
            })?;
            settings
                .actions
                .retain(|a| !a.id.eq_ignore_ascii_case(&params.id));
        }
        other => {
            return Err(ExtensionError::NotFound(format!(
                "unsupported Mosaico settings mutation: {other}"
            )));
        }
    }

    let value = serde_json::to_value(&settings)
        .map_err(|e| ExtensionError::ProviderFailure(e.to_string()))?;
    let obj = spiti_extension_core::JsonObject::from_value(value)
        .map_err(|e| ExtensionError::ProviderFailure(e.to_string()))?;
    Ok(Some(obj))
}

/// Context used to render a Mosaico Action prompt template.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct ActionRenderContext {
    pub path: String,
    #[serde(default)]
    pub group: String,
    #[serde(default)]
    pub selection: Option<String>,
    #[serde(default)]
    pub selection_offset: Option<usize>,
    /// Typed ambient invocation context (`Editor` or `HookEvent`).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub invocation_context: Option<CommandInvocationContext>,
    /// Values for `{ask:...}` slots keyed either by `ask_0` / `ask_1` or by exact question text.
    #[serde(default)]
    pub inputs: BTreeMap<String, String>,
}

impl ActionRenderContext {
    /// Returns the canonical `CommandInvocationContext` for this render request,
    /// constructing `Editor` context from `selection`/`selection_offset` when omitted.
    pub fn resolved_invocation_context(&self) -> CommandInvocationContext {
        if let Some(ctx) = &self.invocation_context {
            return ctx.clone();
        }
        CommandInvocationContext::Editor {
            selection: self.selection.clone(),
            cursor_offset: self.selection_offset,
        }
    }
}

/// Extracts all `{ask:<question>}` slots in template order.
pub fn extract_ask_prompts(template: &str) -> Vec<AskPromptSpec> {
    let mut prompts = Vec::new();
    let mut rest = template;
    while let Some(start) = rest.find("{ask:") {
        let after_prefix = &rest[start + 5..];
        let Some(rel_end) = after_prefix.find('}') else {
            break;
        };
        let question = after_prefix[..rel_end].trim();
        if !question.is_empty() {
            let key = format!("ask_{}", prompts.len());
            prompts.push(AskPromptSpec {
                key,
                question: question.to_string(),
            });
        }
        rest = &after_prefix[rel_end + 1..];
    }
    prompts
}

/// Inspects an action's template without rendering it.
pub fn inspect_action(action: MosaicoAction) -> ActionInspection {
    let mut ask_prompts = extract_ask_prompts(&action.prompt);
    if ask_prompts.is_empty() {
        ask_prompts.extend(standalone_ask(&action));
    }
    ActionInspection {
        action,
        ask_prompts,
        uses_selection: true,
    }
}

pub(crate) fn inspect_invoked_action(
    action: MosaicoAction,
    has_selection: bool,
) -> Result<ActionInspection, ExtensionError> {
    let mut template = eval_selection_sections(&action.prompt, has_selection)?;
    if template.total_asks == 0 {
        template.asks.extend(standalone_ask(&action));
    }
    Ok(ActionInspection {
        action,
        ask_prompts: template.asks,
        uses_selection: true,
    })
}

fn standalone_ask(action: &MosaicoAction) -> Option<AskPromptSpec> {
    let question = action.ask_question.as_deref()?.trim();
    (!question.is_empty()).then(|| AskPromptSpec {
        key: "ask_0".to_owned(),
        question: question.to_owned(),
    })
}

fn push_multiline_context_field(lines: &mut Vec<String>, label: &str, value: &str) {
    let normalized = value.replace('\r', "");
    if normalized.contains('\n') {
        lines.push(format!("  {label}:"));
        for line in normalized.lines() {
            lines.push(format!("    {line}"));
        }
    } else {
        lines.push(format!("  {label}: {normalized}"));
    }
}

/// Formats the ambient `<spiti-context>` envelope automatically attached to every
/// dispatched Mosaico Action message, branching solely on `CommandInvocationContext`.
pub fn format_spiti_context_envelope(ctx: &ActionRenderContext) -> String {
    let mut lines: Vec<String> = Vec::new();
    match ctx.resolved_invocation_context() {
        CommandInvocationContext::Editor {
            selection,
            cursor_offset,
        } => {
            let path = ctx.path.trim();
            if !path.is_empty() {
                lines.push(format!("  Current path: {path}"));
            }
            if let Some(offset) = cursor_offset {
                lines.push(format!("  Cursor position: {offset}"));
            }
            if let Some(sel) = selection
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
            {
                push_multiline_context_field(&mut lines, "Selected text", sel);
            }
        }
        CommandInvocationContext::HookEvent {
            event,
            hook_id,
            group,
            path,
            author,
            added_lines,
            removed_lines,
            frontmatter,
            body,
            diff,
        } => {
            if let Some(ev) = event.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
                lines.push(format!("  Event: {ev}"));
            }
            if let Some(hid) = hook_id.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
                lines.push(format!("  Hook: {hid}"));
            }
            if let Some(p) = path.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
                lines.push(format!("  Path: {p}"));
            }
            if let Some(g) = group.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
                lines.push(format!("  Space: {g}"));
            }
            if let Some(a) = author.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
                lines.push(format!("  Author: {a}"));
            }
            if added_lines.is_some() || removed_lines.is_some() {
                lines.push(format!(
                    "  Line changes: +{} -{}",
                    added_lines.unwrap_or(0),
                    removed_lines.unwrap_or(0)
                ));
            }
            if !frontmatter.is_empty() {
                lines.push("  Frontmatter:".to_string());
                for (k, v) in &frontmatter {
                    let rendered = match v {
                        serde_json::Value::String(s) => s.clone(),
                        other => other.to_string(),
                    };
                    lines.push(format!("    {k}: {rendered}"));
                }
            }
            if let Some(d) = diff.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
                push_multiline_context_field(&mut lines, "Diff", d);
            }
            if let Some(b) = body.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
                push_multiline_context_field(&mut lines, "Body", b);
            }
        }
    }
    if lines.is_empty() {
        return String::new();
    }
    format!("<spiti-context>\n{}\n</spiti-context>", lines.join("\n"))
}

/// Renders a configured `MosaicoAction`, automatically prepending the ambient `<spiti-context>`
/// envelope (current path, cursor position when known, and selected text when present) and
/// appending the user's answer to `ask_question` when configured.
pub fn render_action(
    action: &MosaicoAction,
    ctx: &ActionRenderContext,
) -> Result<String, ExtensionError> {
    let mut body = render_action_prompt(&action.prompt, ctx)?;

    // If the action declares a top-level `ask_question` (and didn't already embed `{ask:...}`),
    // require and append the user's answer cleanly.
    if extract_ask_prompts(&action.prompt).is_empty()
        && let Some(q) = action
            .ask_question
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
    {
        let answer = ctx
            .inputs
            .get("ask_0")
            .or_else(|| ctx.inputs.get(q))
            .map(String::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .ok_or_else(|| {
                ExtensionError::InvalidAction(format!(
                    "missing required input `ask_0` (`{q}`) for action prompt"
                ))
            })?;
        if !body.is_empty() {
            body.push_str("\n\n");
        }
        body.push_str(answer);
    }

    let envelope = format_spiti_context_envelope(ctx);
    if envelope.is_empty() {
        Ok(body)
    } else if body.is_empty() {
        Ok(envelope)
    } else {
        Ok(format!("{envelope}\n\n{body}"))
    }
}

/// Renders a Mosaico Action prompt template with Mustache conditional sections
/// (`{{#selection}}...{{/selection}}` and `{{^selection}}...{{/selection}}`),
/// dynamic placeholders (`{path}`, `{group}`, `{selection}`, `{selection_offset}`),
/// and required `{ask:...}` inputs.
///
/// Uses a unified section parser (rejecting unclosed/nested/stray section tags),
/// stable template-wide `{ask:...}` indexing (matching `extract_ask_prompts`),
/// and a single-pass substitution scanner so user-provided text can never trigger
/// double-substitution or template injection.
pub fn render_action_prompt(
    template: &str,
    ctx: &ActionRenderContext,
) -> Result<String, ExtensionError> {
    let selection = ctx
        .selection
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty());
    let has_selection = selection.is_some();

    // 1. Evaluate Mustache logic-less conditional sections in a single pass while
    //    preserving stable template-wide `ask_N` indices across stripped sections.
    let section_evaluated = eval_selection_sections(template, has_selection)?.text;

    // 2. Single-pass placeholder substitution (no re-scanning of substituted values).
    let selection_display = selection.map(|s| s.replace('\r', "")).unwrap_or_default();
    let offset_display = ctx
        .selection_offset
        .map(|o| o.to_string())
        .unwrap_or_default();
    let path_display = ctx.path.trim();
    let group_display = ctx.group.trim();

    let mut out = String::with_capacity(section_evaluated.len() + 64);
    let mut rest = section_evaluated.as_str();

    while let Some(brace_idx) = rest.find('{') {
        out.push_str(&rest[..brace_idx]);
        let candidate = &rest[brace_idx..];

        if let Some(after) = candidate.strip_prefix("{path}") {
            out.push_str(path_display);
            rest = after;
        } else if let Some(after) = candidate.strip_prefix("{group}") {
            out.push_str(group_display);
            rest = after;
        } else if let Some(after) = candidate.strip_prefix("{selection}") {
            out.push_str(&selection_display);
            rest = after;
        } else if let Some(after) = candidate.strip_prefix("{selection_offset}") {
            out.push_str(&offset_display);
            rest = after;
        } else if let Some(after_prefix) = candidate.strip_prefix("{ask:") {
            let Some(end) = after_prefix.find('}') else {
                return Err(ExtensionError::InvalidAction(
                    "unclosed `{ask:...}` placeholder in action prompt".to_string(),
                ));
            };
            let raw_inner = &after_prefix[..end];
            // Check for internal stable index prefix `N:` emitted by `eval_selection_sections`.
            let (ask_index_opt, question) = if let Some((idx_str, q)) = raw_inner.split_once('\x1F')
            {
                (idx_str.parse::<usize>().ok(), q.trim())
            } else {
                (None, raw_inner.trim())
            };
            if question.is_empty() {
                // Keep empty `{ask:}` literal to stay consistent with `extract_ask_prompts`.
                out.push_str(&candidate[..5 + end + 1]);
                rest = &after_prefix[end + 1..];
            } else {
                let ask_index = ask_index_opt.unwrap_or(0);
                let key = format!("ask_{ask_index}");
                let value = ctx
                    .inputs
                    .get(&key)
                    .or_else(|| ctx.inputs.get(question))
                    .map(String::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .ok_or_else(|| {
                        ExtensionError::InvalidAction(format!(
                            "missing required input `{key}` (`{question}`) for action prompt"
                        ))
                    })?;
                out.push_str(value);
                rest = &after_prefix[end + 1..];
            }
        } else {
            out.push('{');
            rest = &candidate[1..];
        }
    }
    out.push_str(rest);

    Ok(collapse_excess_blank_lines(&out).trim().to_string())
}

struct EvaluatedTemplate {
    text: String,
    asks: Vec<AskPromptSpec>,
    total_asks: usize,
}

/// Evaluates `{{#selection}}...{{/selection}}` and `{{^selection}}...{{/selection}}` in a single
/// left-to-right pass, rejecting unclosed, nested, or stray tags, while tagging each non-empty
/// `{ask:...}` with its stable template-wide index so stripped sections never shift indices.
fn eval_selection_sections(
    input: &str,
    has_selection: bool,
) -> Result<EvaluatedTemplate, ExtensionError> {
    const POS_OPEN: &str = "{{#selection}}";
    const NEG_OPEN: &str = "{{^selection}}";
    const CLOSE: &str = "{{/selection}}";

    let mut evaluated = EvaluatedTemplate {
        text: String::with_capacity(input.len() + 32),
        asks: Vec::new(),
        total_asks: 0,
    };
    let mut rest = input;

    fn annotate_asks(
        segment: &str,
        keep: bool,
        evaluated: &mut EvaluatedTemplate,
    ) -> Result<(), ExtensionError> {
        let mut cursor = segment;
        while let Some(start) = cursor.find("{ask:") {
            if keep {
                evaluated.text.push_str(&cursor[..start]);
            }
            let after_prefix = &cursor[start + 5..];
            let Some(end) = after_prefix.find('}') else {
                return Err(ExtensionError::InvalidAction(
                    "unclosed `{ask:...}` placeholder in action prompt".to_string(),
                ));
            };
            let question = after_prefix[..end].trim();
            if question.is_empty() {
                if keep {
                    evaluated.text.push_str(&cursor[start..start + 5 + end + 1]);
                }
            } else {
                let idx = evaluated.total_asks;
                evaluated.total_asks += 1;
                if keep {
                    evaluated
                        .text
                        .push_str(&format!("{{ask:{idx}\x1F{question}}}"));
                    evaluated.asks.push(AskPromptSpec {
                        key: format!("ask_{idx}"),
                        question: question.to_owned(),
                    });
                }
            }
            cursor = &after_prefix[end + 1..];
        }
        if keep {
            evaluated.text.push_str(cursor);
        }
        Ok(())
    }

    loop {
        let next_pos = rest.find(POS_OPEN);
        let next_neg = rest.find(NEG_OPEN);
        let next_close = rest.find(CLOSE);

        let earliest = [
            next_pos.map(|i| (i, 0u8)),
            next_neg.map(|i| (i, 1u8)),
            next_close.map(|i| (i, 2u8)),
        ]
        .into_iter()
        .flatten()
        .min_by_key(|(i, _)| *i);

        let Some((idx, kind)) = earliest else {
            annotate_asks(rest, true, &mut evaluated)?;
            break;
        };

        annotate_asks(&rest[..idx], true, &mut evaluated)?;

        if kind == 2 {
            return Err(ExtensionError::InvalidAction(
                "unexpected closing tag `{{/selection}}` without matching opening tag".to_string(),
            ));
        }

        let (open_tag, keep) = if kind == 0 {
            (POS_OPEN, has_selection)
        } else {
            (NEG_OPEN, !has_selection)
        };
        let after_open = &rest[idx + open_tag.len()..];
        let Some(close_idx) = after_open.find(CLOSE) else {
            return Err(ExtensionError::InvalidAction(format!(
                "unclosed conditional section `{open_tag}` (missing `{CLOSE}`)"
            )));
        };
        let inner = &after_open[..close_idx];
        if inner.contains(POS_OPEN) || inner.contains(NEG_OPEN) {
            return Err(ExtensionError::InvalidAction(format!(
                "unclosed or nested conditional section inside `{open_tag}`"
            )));
        }

        let trimmed_start = inner.strip_prefix('\n').unwrap_or(inner);
        let trimmed_inner = trimmed_start.strip_suffix('\n').unwrap_or(trimmed_start);
        annotate_asks(trimmed_inner, keep, &mut evaluated)?;

        let after_close = &after_open[close_idx + CLOSE.len()..];
        rest = if !keep {
            after_close.strip_prefix('\n').unwrap_or(after_close)
        } else {
            after_close
        };
    }

    Ok(evaluated)
}

fn collapse_excess_blank_lines(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut consecutive_newlines = 0usize;
    for ch in input.chars() {
        if ch == '\n' {
            consecutive_newlines += 1;
            if consecutive_newlines <= 2 {
                out.push(ch);
            }
        } else {
            consecutive_newlines = 0;
            out.push(ch);
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn conditional_selection_omits_block_cleanly_when_empty() {
        let tpl = "Read {path} and expand related concepts.\n{{#selection}}\n\nSelected text (offset={selection_offset}):\n> {selection}\n{{/selection}}";
        let without = render_action_prompt(
            tpl,
            &ActionRenderContext {
                path: "/projects/locks".into(),
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(without, "Read /projects/locks and expand related concepts.");

        let with = render_action_prompt(
            tpl,
            &ActionRenderContext {
                path: "/projects/locks".into(),
                selection: Some("Hello world".into()),
                selection_offset: Some(15),
                ..Default::default()
            },
        )
        .unwrap();
        assert!(with.contains("Selected text (offset=15):"));
        assert!(with.contains("> Hello world"));
    }

    #[test]
    fn ask_prompt_extraction_and_fail_fast_when_missing() {
        let tpl = "Read {path}, the user wants: {ask:What do you want the agent to do with this?}";
        let specs = extract_ask_prompts(tpl);
        assert_eq!(specs.len(), 1);
        assert_eq!(specs[0].key, "ask_0");
        assert_eq!(
            specs[0].question,
            "What do you want the agent to do with this?"
        );

        // Missing input fails fast (critical for headless hooks)
        let err = render_action_prompt(
            tpl,
            &ActionRenderContext {
                path: "/a/b".into(),
                ..Default::default()
            },
        )
        .unwrap_err();
        assert!(err.to_string().contains("missing required input"));

        // Supplying ask_0 succeeds
        let mut inputs = BTreeMap::new();
        inputs.insert("ask_0".into(), "is this true?".into());
        let ok = render_action_prompt(
            tpl,
            &ActionRenderContext {
                path: "/a/b".into(),
                inputs,
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(ok, "Read /a/b, the user wants: is this true?");
    }

    #[test]
    fn inverted_selection_section_renders_only_when_no_selection() {
        let tpl = "Read {path}.{{^selection}} Review the whole note.{{/selection}}";
        let no_sel = render_action_prompt(
            tpl,
            &ActionRenderContext {
                path: "/x".into(),
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(no_sel, "Read /x. Review the whole note.");

        let with_sel = render_action_prompt(
            tpl,
            &ActionRenderContext {
                path: "/x".into(),
                selection: Some("abc".into()),
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(with_sel, "Read /x.");
    }

    #[test]
    fn extract_ask_prompts_handles_multibyte_utf8_without_panicking() {
        let tpl = "Read {path} — ¿qué quieres hacer? 🤔 {ask:¿Es cierto…?} and {ask:Next step}";
        let asks = extract_ask_prompts(tpl);
        assert_eq!(asks.len(), 2);
        assert_eq!(asks[0].key, "ask_0");
        assert_eq!(asks[0].question, "¿Es cierto…?");
        assert_eq!(asks[1].key, "ask_1");
        assert_eq!(asks[1].question, "Next step");
    }

    #[test]
    fn eval_section_strips_leading_newline_even_without_trailing_newline() {
        let tpl = "Intro\n{{#selection}}\n> {selection}{{/selection}}";
        let rendered = render_action_prompt(
            tpl,
            &ActionRenderContext {
                path: "/x".into(),
                selection: Some("hello".into()),
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(rendered, "Intro\n> hello");
    }

    #[test]
    fn single_pass_rendering_prevents_placeholder_injection_from_ask_and_selection() {
        let mut inputs = BTreeMap::new();
        inputs.insert(
            "ask_0".into(),
            "literal {path} and {selection} and {group}".into(),
        );
        let tpl = "Path={path} Ask={ask:Question} Sel={selection}";
        let rendered = render_action_prompt(
            tpl,
            &ActionRenderContext {
                path: "/notes/secret".into(),
                group: "personal".into(),
                selection: Some("sel with {path}".into()),
                inputs,
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(
            rendered,
            "Path=/notes/secret Ask=literal {path} and {selection} and {group} Sel=sel with {path}"
        );
    }

    #[test]
    fn conditional_ask_indices_stay_stable_and_unclosed_sections_error() {
        let tpl = "{{#selection}}Sel: {ask:About selection}{{/selection}}{{^selection}}Whole: {ask:About whole}{{/selection}}";
        let asks = extract_ask_prompts(tpl);
        assert_eq!(asks.len(), 2);
        assert_eq!(asks[0].key, "ask_0");
        assert_eq!(asks[1].key, "ask_1");

        let mut inputs = BTreeMap::new();
        inputs.insert("ask_0".into(), "answer-for-selection".into());
        inputs.insert("ask_1".into(), "answer-for-whole".into());
        let no_sel = render_action_prompt(
            tpl,
            &ActionRenderContext {
                path: "/p".into(),
                inputs,
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(no_sel, "Whole: answer-for-whole");

        // Unclosed `{{#selection}}` followed by valid `{{^selection}}...{{/selection}}` must error.
        let malformed = "{{#selection}}oops {{^selection}}neg{{/selection}}";
        assert!(render_action_prompt(malformed, &ActionRenderContext::default()).is_err());

        // Empty `{ask:}` stays literal and does not shift subsequent `ask_0`.
        let empty_ask_tpl = "Keep {ask:} and {ask:Real}";
        assert_eq!(extract_ask_prompts(empty_ask_tpl).len(), 1);
        let mut inputs2 = BTreeMap::new();
        inputs2.insert("ask_0".into(), "ok".into());
        let res = render_action_prompt(
            empty_ask_tpl,
            &ActionRenderContext {
                inputs: inputs2,
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(res, "Keep {ask:} and ok");
    }

    #[test]
    fn invoked_schema_and_renderer_keep_the_active_branchs_original_keys() {
        let action = MosaicoAction {
            id: "review".into(), title: "Review".into(), ask_question: Some("Fallback".into()),
            prompt: "{{#selection}}Quote: {ask:Quote label}{{/selection}}{{^selection}}Summary: {ask:Summary}{{/selection}}".into(),
        };
        for (selection, key, question, rendered) in [
            (None, "ask_1", "Summary", "Summary: answer"),
            (
                Some("quoted text".to_owned()),
                "ask_0",
                "Quote label",
                "Quote: answer",
            ),
        ] {
            let schema = inspect_invoked_action(action.clone(), selection.is_some()).unwrap();
            assert_eq!(
                schema.ask_prompts,
                [AskPromptSpec {
                    key: key.into(),
                    question: question.into()
                }]
            );
            let mut context = ActionRenderContext {
                selection,
                ..Default::default()
            };
            let error = render_action_prompt(&action.prompt, &context).unwrap_err();
            assert!(error.to_string().contains(key));
            context.inputs.insert(key.into(), "answer".into());
            assert_eq!(
                render_action_prompt(&action.prompt, &context).unwrap(),
                rendered
            );
        }
    }

    #[test]
    fn render_action_auto_injects_spiti_context_envelope_and_optional_ask_question() {
        let action = MosaicoAction {
            id: "expand".into(),
            title: "Expand".into(),
            prompt: "Expand related concepts, adding subpages with links.".into(),
            ask_question: None,
        };
        let without_sel = render_action(
            &action,
            &ActionRenderContext {
                path: "/notes/idea".into(),
                selection_offset: Some(42),
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(
            without_sel,
            "<spiti-context>\n  Current path: /notes/idea\n  Cursor position: 42\n</spiti-context>\n\nExpand related concepts, adding subpages with links."
        );

        let with_sel = render_action(
            &action,
            &ActionRenderContext {
                path: "/notes/idea".into(),
                selection: Some("Hello world".into()),
                selection_offset: Some(15),
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(
            with_sel,
            "<spiti-context>\n  Current path: /notes/idea\n  Cursor position: 15\n  Selected text: Hello world\n</spiti-context>\n\nExpand related concepts, adding subpages with links."
        );

        let ask_action = MosaicoAction {
            id: "check".into(),
            title: "Check".into(),
            prompt: "Fact-check this note.".into(),
            ask_question: Some("What do you want the agent to check?".into()),
        };
        let inspected = inspect_action(ask_action.clone());
        assert_eq!(inspected.ask_prompts.len(), 1);
        assert_eq!(inspected.ask_prompts[0].key, "ask_0");
        let mut inputs = BTreeMap::new();
        inputs.insert("ask_0".into(), "Is this claim accurate?".into());
        let with_ask = render_action(
            &ask_action,
            &ActionRenderContext {
                path: "/notes/idea".into(),
                inputs,
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(
            with_ask,
            "<spiti-context>\n  Current path: /notes/idea\n</spiti-context>\n\nFact-check this note.\n\nIs this claim accurate?"
        );
    }

    #[test]
    fn render_action_formats_hook_event_context_envelope_with_only_selected_fields() {
        let action = MosaicoAction {
            id: "review".into(),
            title: "Review".into(),
            prompt: "Review this change.".into(),
            ask_question: None,
        };
        let created_ctx = ActionRenderContext {
            path: "/notes/new-spec".into(),
            group: "personal".into(),
            invocation_context: Some(CommandInvocationContext::HookEvent {
                event: Some("note.created".into()),
                hook_id: Some("on-create".into()),
                group: None,
                path: Some("/notes/new-spec".into()),
                author: None,
                added_lines: None,
                removed_lines: None,
                frontmatter: BTreeMap::new(),
                body: None,
                diff: None,
            }),
            ..Default::default()
        };
        let rendered_created = render_action(&action, &created_ctx).unwrap();
        assert_eq!(
            rendered_created,
            "<spiti-context>\n  Event: note.created\n  Hook: on-create\n  Path: /notes/new-spec\n</spiti-context>\n\nReview this change."
        );

        let updated_ctx = ActionRenderContext {
            path: "/notes/new-spec".into(),
            group: "personal".into(),
            invocation_context: Some(CommandInvocationContext::HookEvent {
                event: Some("note.updated".into()),
                hook_id: Some("on-update".into()),
                group: Some("personal".into()),
                path: Some("/notes/new-spec".into()),
                author: Some("Pablo".into()),
                added_lines: Some(2),
                removed_lines: Some(1),
                frontmatter: BTreeMap::from([(
                    "status".into(),
                    serde_json::Value::String("in-progress".into()),
                )]),
                body: None,
                diff: Some("@@ -1,1 +1,2 @@\n-old\n+new".into()),
            }),
            ..Default::default()
        };
        let rendered_updated = render_action(&action, &updated_ctx).unwrap();
        assert!(rendered_updated.contains("  Event: note.updated"));
        assert!(rendered_updated.contains("  Space: personal"));
        assert!(rendered_updated.contains("  Author: Pablo"));
        assert!(rendered_updated.contains("  Line changes: +2 -1"));
        assert!(rendered_updated.contains("    status: in-progress"));
        assert!(rendered_updated.contains("  Diff:\n    @@ -1,1 +1,2 @@\n    -old\n    +new"));
        assert!(!rendered_updated.contains("Body:"));
    }

    #[test]
    fn action_projection_re_inspects_only_modified_action_on_single_edit() {
        let mut projection = MosaicoActionProjection::default();
        let initial = spiti_extension_core::JsonObject::from_json_str(
            r#"{"actions":[
                {"id":"a1","title":"One","prompt":"Review {path}"},
                {"id":"a2","title":"Two","prompt":"Fix {ask:what?}"},
                {"id":"a3","title":"Three","prompt":"Summarize {path}"}
            ]}"#,
        )
        .unwrap();
        projection.apply_settings(1, Some(&initial));
        assert_eq!(projection.inspected_action_count, 3);
        assert_eq!(projection.delta(0).actions.len(), 3);
        assert!(!projection.delta(1).full_snapshot);

        // Editing only a2 via upsert_action must inspect only a2 (+1, total 4).
        let updated = mutate_actions_settings(
            "upsert_action",
            r#"{"id":"a2","title":"Two v2","prompt":"Fix {ask:which bug?}"}"#,
            Some(&initial),
        )
        .unwrap();
        projection.apply_settings(2, updated.as_ref());
        assert_eq!(projection.inspected_action_count, 4);
        assert_eq!(projection.resolve_action("a2").unwrap().title, "Two v2");

        // Deleting a3 leaves a1 and a2 intact with 0 extra inspections.
        let after_delete =
            mutate_actions_settings("delete_action", r#"{"id":"a3"}"#, updated.as_ref()).unwrap();
        projection.apply_settings(3, after_delete.as_ref());
        assert_eq!(projection.inspected_action_count, 4);
        assert_eq!(projection.delta(0).actions.len(), 2);
    }
}
