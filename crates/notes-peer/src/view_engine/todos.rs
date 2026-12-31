//! Markdown checklist extraction (UTF-16 body offsets, ListStructure sibling_group & parent_id),
//! household-member mention parsing, and linked-note `checked:` resolution.

use std::collections::{HashMap, HashSet};

use unicode_normalization::UnicodeNormalization;

use crate::{
    link_rewrite::inside_fenced_code,
    linked_checklist::parse_link_only_content,
    logical_path::PathResolver,
    markdown::{DocumentKind, hashtag_spans},
    property_schema::query_member_uuid,
    view_engine::schema::display_name_for_path,
    workspace_path::WorkspacePath,
};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RosterMember {
    pub id: String,
    pub canonical_uuid: String,
    pub name: String,
    pub detail: Option<String>,
    pub active: bool,
    pub hidden: bool,
}

impl RosterMember {
    pub fn choice_label(&self, all_members: &[RosterMember]) -> String {
        let duplicate_name = all_members
            .iter()
            .filter(|m| m.name.eq_ignore_ascii_case(&self.name))
            .count()
            > 1;
        if duplicate_name
            && let Some(detail) = self
                .detail
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
        {
            return format!("{} ({detail})", self.name);
        }
        self.name.clone()
    }
}

#[derive(Clone, Debug, Default)]
pub struct HandleLookup {
    exact_by_lower: HashMap<String, String>,
    normalized_by_key: HashMap<String, String>,
    unique_first_word: HashMap<String, String>,
}

impl HandleLookup {
    pub fn build(members: &[RosterMember]) -> Self {
        let mut exact_buckets: HashMap<String, Vec<String>> = HashMap::new();
        let mut norm_buckets: HashMap<String, Vec<String>> = HashMap::new();
        let mut first_buckets: HashMap<String, Vec<String>> = HashMap::new();

        for m in members {
            if !m.active || m.hidden {
                continue;
            }
            let trimmed = m.name.trim();
            if trimmed.is_empty() {
                continue;
            }
            let folded = fold_diacritics_lower(trimmed);
            exact_buckets
                .entry(folded.clone())
                .or_default()
                .push(m.canonical_uuid.clone());

            for key in normalized_handles(&folded) {
                norm_buckets
                    .entry(key)
                    .or_default()
                    .push(m.canonical_uuid.clone());
            }

            let words: Vec<&str> = folded.split_whitespace().collect();
            if words.len() > 1 && !words[0].is_empty() {
                first_buckets
                    .entry(words[0].to_owned())
                    .or_default()
                    .push(m.canonical_uuid.clone());
            }
        }

        let unique = |map: HashMap<String, Vec<String>>| -> HashMap<String, String> {
            map.into_iter()
                .filter_map(|(k, mut v)| (v.len() == 1).then(|| (k, v.remove(0))))
                .collect()
        };

        Self {
            exact_by_lower: unique(exact_buckets),
            normalized_by_key: unique(norm_buckets),
            unique_first_word: unique(first_buckets),
        }
    }

    pub fn match_handle(&self, raw: &str) -> Option<&str> {
        let folded = fold_diacritics_lower(raw);
        if folded.is_empty() {
            return None;
        }
        self.exact_by_lower
            .get(&folded)
            .or_else(|| self.normalized_by_key.get(&folded))
            .or_else(|| self.unique_first_word.get(&folded))
            .map(String::as_str)
    }

    pub fn is_empty(&self) -> bool {
        self.exact_by_lower.is_empty()
            && self.normalized_by_key.is_empty()
            && self.unique_first_word.is_empty()
    }
}

pub fn fold_diacritics_lower(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for ch in text.nfd() {
        // Strip Unicode combining marks (Mn: 0x0300..0x036F and general non-spacing marks)
        if !is_combining_mark(ch) {
            for lc in ch.to_lowercase() {
                out.push(lc);
            }
        }
    }
    out
}

fn is_combining_mark(ch: char) -> bool {
    matches!(
        ch as u32,
        0x0300..=0x036F | 0x1AB0..=0x1AFF | 0x1DC0..=0x1DFF | 0x20D0..=0x20FF | 0xFE20..=0xFE2F
    )
}

fn normalized_handles(folded: &str) -> Vec<String> {
    let words: Vec<&str> = folded.split_whitespace().collect();
    if words.len() <= 1 {
        return vec![folded.to_owned()];
    }
    vec![
        words.join("-"),
        words.join("_"),
        words.join("."),
        words.concat(),
    ]
}

/// Extracts canonical member UUIDs mentioned in `text` (structured `[@Label](household-member:...)`
/// and plain `@handle`), skipping inline code spans, bare URLs, markdown links, and wikilinks.
pub fn extract_mentioned_member_ids(text: &str, lookup: &HandleLookup) -> Vec<String> {
    if !text.contains('@') {
        return Vec::new();
    }
    let code_ranges = inline_code_byte_ranges(text);
    let url_ranges = bare_url_byte_ranges(text);
    let in_base_excluded = |start: usize, end: usize| -> bool {
        code_ranges.iter().any(|&(s, e)| start < e && end > s)
            || url_ranges.iter().any(|&(s, e)| start < e && end > s)
    };

    let mut ids = Vec::new();
    let mut seen = HashSet::new();
    let mut structured_ranges: Vec<(usize, usize)> = Vec::new();

    // 1. Structured mentions: `[@Label](household-member:<id>)`
    let bytes = text.as_bytes();
    let mut i = 0;
    while i + 2 < bytes.len() {
        if bytes[i] == b'[' && bytes[i + 1] == b'@' {
            if let Some(close_bracket) = text[i + 2..].find("](household-member:") {
                let label = &text[i + 2..i + 2 + close_bracket];
                if !label.is_empty() && !label.contains(['[', ']', '\r', '\n']) {
                    let id_start = i + 2 + close_bracket + "](household-member:".len();
                    if let Some(close_paren) = text[id_start..].find(')') {
                        let raw_id = &text[id_start..id_start + close_paren];
                        let full_end = id_start + close_paren + 1;
                        if !in_base_excluded(i, full_end)
                            && let Some(uuid) = query_member_uuid(raw_id.to_owned())
                        {
                            structured_ranges.push((i, full_end));
                            if seen.insert(uuid.clone()) {
                                ids.push(uuid);
                            }
                            i = full_end;
                            continue;
                        }
                    }
                }
            }
        }
        i += 1;
    }

    // 2. Plain `@handle` mentions
    if !lookup.is_empty() {
        let link_ranges = markdown_and_wikilink_byte_ranges(text);
        let in_plain_excluded = |start: usize, end: usize| -> bool {
            in_base_excluded(start, end)
                || structured_ranges.iter().any(|&(s, e)| start < e && end > s)
                || link_ranges.iter().any(|&(s, e)| start < e && end > s)
        };

        for (at_idx, _) in text.match_indices('@') {
            if at_idx > 0 {
                let prev = text[..at_idx].chars().next_back().unwrap();
                if !is_mention_prefix_delimiter(prev) {
                    continue;
                }
            }
            let after_at = &text[at_idx + 1..];
            let mut end_rel = 0;
            for (rel, ch) in after_at.char_indices() {
                if rel == 0 {
                    if !ch.is_alphanumeric() {
                        break;
                    }
                    end_rel = rel + ch.len_utf8();
                } else if ch.is_alphanumeric() || matches!(ch, '_' | '.' | '-') {
                    end_rel = rel + ch.len_utf8();
                } else {
                    break;
                }
            }
            if end_rel == 0 {
                continue;
            }
            let mut handle = &after_at[..end_rel];
            if let Some(pos) = handle.find("--") {
                handle = &handle[..pos];
            }
            handle = handle.trim_end_matches(|c: char| {
                matches!(
                    c,
                    '.' | ','
                        | ':'
                        | ';'
                        | '?'
                        | '!'
                        | ')'
                        | ']'
                        | '}'
                        | '-'
                        | '_'
                        | '*'
                        | '~'
                        | '"'
                        | '\''
                        | '”'
                        | '’'
                )
            });
            if handle.is_empty() {
                continue;
            }
            let full_end = at_idx + 1 + handle.len();
            if in_plain_excluded(at_idx, full_end) {
                continue;
            }
            if let Some(uuid) = lookup.match_handle(handle)
                && seen.insert(uuid.to_owned())
            {
                ids.push(uuid.to_owned());
            }
        }
    }

    ids
}

fn is_mention_prefix_delimiter(ch: char) -> bool {
    ch.is_whitespace()
        || matches!(
            ch,
            '(' | '['
                | '{'
                | ','
                | ':'
                | ';'
                | '—'
                | '–'
                | '-'
                | '*'
                | '_'
                | '~'
                | '"'
                | '\''
                | '“'
                | '‘'
                | '/'
        )
}

fn inline_code_byte_ranges(text: &str) -> Vec<(usize, usize)> {
    let bytes = text.as_bytes();
    let len = bytes.len();
    let mut ranges = Vec::new();
    let mut i = 0;
    while i < len {
        if bytes[i] != b'`' {
            i += 1;
            continue;
        }
        let open_start = i;
        while i < len && bytes[i] == b'`' {
            i += 1;
        }
        let tick_count = i - open_start;
        let mut j = i;
        let mut close_end = None;
        while j < len {
            if bytes[j] == b'\n' && j + 1 < len && bytes[j + 1] == b'\n' {
                break;
            }
            if bytes[j] == b'`' {
                let close_start = j;
                while j < len && bytes[j] == b'`' {
                    j += 1;
                }
                if j - close_start == tick_count {
                    close_end = Some(j);
                    break;
                }
            } else {
                j += 1;
            }
        }
        if let Some(end) = close_end {
            ranges.push((open_start, end));
            i = end;
        }
    }
    ranges
}

fn bare_url_byte_ranges(text: &str) -> Vec<(usize, usize)> {
    let mut ranges = Vec::new();
    let lower = text.to_ascii_lowercase();
    let mut search_from = 0;
    while let Some(pos) = lower[search_from..].find("http") {
        let start = search_from + pos;
        let rest = &lower[start..];
        if rest.starts_with("http://") || rest.starts_with("https://") {
            let end_rel = text[start..]
                .find(char::is_whitespace)
                .unwrap_or(text.len() - start);
            ranges.push((start, start + end_rel));
            search_from = start + end_rel;
        } else {
            search_from = start + 4;
        }
    }
    ranges
}

fn markdown_and_wikilink_byte_ranges(text: &str) -> Vec<(usize, usize)> {
    let mut ranges = Vec::new();
    let bytes = text.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'[' {
            if i + 1 < bytes.len() && bytes[i + 1] == b'[' {
                if let Some(end) = text[i + 2..].find("]]") {
                    let inner = &text[i + 2..i + 2 + end];
                    if !inner.contains(['\r', '\n']) {
                        ranges.push((i, i + 2 + end + 2));
                        i = i + 2 + end + 2;
                        continue;
                    }
                }
            } else if i == 0 || bytes[i - 1] != b'!' {
                if let Some(mid) = text[i + 1..].find("](") {
                    let label = &text[i + 1..i + 1 + mid];
                    if !label.is_empty() && !label.contains(['[', ']', '\r', '\n']) {
                        let dest_start = i + 1 + mid + 2;
                        if let Some(close) = text[dest_start..].find(')') {
                            let dest = &text[dest_start..dest_start + close];
                            if !dest.contains(['\r', '\n']) {
                                ranges.push((i, dest_start + close + 1));
                                i = dest_start + close + 1;
                                continue;
                            }
                        }
                    }
                }
            }
        }
        i += 1;
    }
    ranges
}

// MARK: - Todo Extraction

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ExtractedTodoItem {
    pub id: String,
    pub page_path: String,
    pub line_location: u32,
    pub occurrence_index: u32,
    pub indent_level: u32,
    pub raw_line_text: String,
    pub raw_content: String,
    pub display_text: String,
    pub effective_tags: HashSet<String>,
    pub effective_mentioned_member_ids: HashSet<String>,
    pub is_checked: bool,
    pub parent_id: Option<String>,
    pub sibling_group: String,
    pub link_target: Option<String>,
    pub linked_note_title: Option<String>,
    pub linked_note_path: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ExtractedTodoPageGroup {
    pub page_path: String,
    pub logical_path: String,
    pub title: String,
    pub icon: Option<String>,
    pub document_kind: DocumentKind,
    pub directory_label: Option<String>,
    pub updated_at_ms: i64,
    pub frontmatter_properties: HashMap<String, String>,
    pub items: Vec<ExtractedTodoItem>,
    pub completed_items: Vec<ExtractedTodoItem>,
}

impl ExtractedTodoPageGroup {
    pub fn all_items_sorted(&self) -> Vec<&ExtractedTodoItem> {
        let mut all: Vec<&ExtractedTodoItem> = self
            .items
            .iter()
            .chain(self.completed_items.iter())
            .collect();
        all.sort_by_key(|item| item.line_location);
        all
    }
}

pub struct TodoExtractionNote<'a> {
    pub storage_path: &'a str,
    pub logical_path: &'a str,
    pub title: &'a str,
    pub icon: Option<&'a str>,
    pub document_kind: DocumentKind,
    pub directory_label: Option<&'a str>,
    pub updated_at_ms: i64,
    pub body: &'a str,
    pub frontmatter_properties: &'a HashMap<String, String>,
}

struct ParsedBodyLine<'a> {
    utf16_offset: u32,
    raw_line: &'a str,
    is_list_item: bool,
    checklist: Option<(bool, u32, &'a str)>,
}

pub fn extract_todo_page_group(
    note: &TodoExtractionNote<'_>,
    handle_lookup: &HandleLookup,
) -> Option<ExtractedTodoPageGroup> {
    let mut lines = Vec::new();
    let mut open_fence = None;
    let mut utf16_offset: u32 = 0;

    let mut non_checklist_tags: HashSet<String> = HashSet::new();
    let mut non_checklist_mentions: HashSet<String> = HashSet::new();

    for raw in note.body.split_inclusive('\n') {
        let line = raw.trim_end_matches(['\r', '\n']);
        let line_utf16_start = utf16_offset;
        utf16_offset = utf16_offset.saturating_add(raw.encode_utf16().count() as u32);

        if inside_fenced_code(line, &mut open_fence) {
            continue;
        }

        let checklist = parse_checklist_line(line);
        let is_list_item = checklist.is_some() || is_plain_list_item(line);

        if checklist.is_none() {
            for span in hashtag_spans(line) {
                non_checklist_tags.insert(span.tag);
            }
            for id in extract_mentioned_member_ids(line, handle_lookup) {
                non_checklist_mentions.insert(id);
            }
        }

        lines.push(ParsedBodyLine {
            utf16_offset: line_utf16_start,
            raw_line: line,
            is_list_item,
            checklist,
        });
    }

    // Build ListStructure matching MarkdownBlocks.ListStructure
    let mut parents: HashMap<usize, usize> = HashMap::new();
    let mut runs: HashMap<usize, i64> = HashMap::new();
    let mut columns: HashMap<usize, usize> = HashMap::new();
    let mut stack: Vec<usize> = Vec::new();
    let mut run: i64 = 0;

    for (idx, line) in lines.iter().enumerate() {
        let indent_chars = line
            .raw_line
            .bytes()
            .take_while(|&b| b == b' ' || b == b'\t')
            .count();
        if indent_chars == line.raw_line.len() {
            continue;
        }
        let col: usize = line.raw_line[..indent_chars]
            .bytes()
            .map(|b| if b == b'\t' { 2 } else { 1 })
            .sum();
        while let Some(&last) = stack.last() {
            if col <= columns.get(&last).copied().unwrap_or(0) {
                stack.pop();
            } else {
                break;
            }
        }
        if !line.is_list_item && stack.is_empty() {
            run += 1;
        }
        if line.is_list_item {
            if let Some(&p) = stack.last() {
                parents.insert(idx, p);
            }
            runs.insert(idx, run);
            columns.insert(idx, col);
            stack.push(idx);
        }
    }

    let mut known_checklists: HashMap<usize, String> = HashMap::new();
    let mut items = Vec::new();
    let mut completed_items = Vec::new();

    for (idx, line) in lines.iter().enumerate() {
        let Some((checked, indent_level, raw_content)) = line.checklist else {
            continue;
        };
        let link_parsed = parse_link_only_content(raw_content);
        let link_target = link_parsed.map(|(target, _)| target.to_owned());
        let display_source = match link_parsed {
            Some((_, Some(label))) => label.to_owned(),
            Some((target, None)) => display_name_for_path(target),
            None => raw_content.to_owned(),
        };
        let display_text = clean_todo_display_text(&display_source);
        if display_text.is_empty() {
            continue;
        }

        let mut effective_tags = non_checklist_tags.clone();
        for span in hashtag_spans(raw_content) {
            effective_tags.insert(span.tag);
        }
        let mut effective_mentions = non_checklist_mentions.clone();
        for id in extract_mentioned_member_ids(raw_content, handle_lookup) {
            effective_mentions.insert(id);
        }

        let id = format!("{}#{}", note.storage_path, line.utf16_offset);
        let mut parent = parents.get(&idx).copied();
        while let Some(ancestor) = parent {
            if known_checklists.contains_key(&ancestor) {
                break;
            }
            parent = parents.get(&ancestor).copied();
        }
        let parent_id = parent.and_then(|p| known_checklists.get(&p).cloned());
        known_checklists.insert(idx, id.clone());

        let r = runs.get(&idx).copied().unwrap_or(0);
        let p_num = parents.get(&idx).map(|&p| p as i64).unwrap_or(-1);
        let c = columns.get(&idx).copied().unwrap_or(0);
        let sibling_group = format!("{r}:{p_num}:{c}");

        let occurrence_index = if checked {
            completed_items.len() as u32
        } else {
            items.len() as u32
        };

        let item = ExtractedTodoItem {
            id,
            page_path: note.storage_path.to_owned(),
            line_location: line.utf16_offset,
            occurrence_index,
            indent_level,
            raw_line_text: line.raw_line.to_owned(),
            raw_content: raw_content.to_owned(),
            display_text,
            effective_tags,
            effective_mentioned_member_ids: effective_mentions,
            is_checked: checked,
            parent_id,
            sibling_group,
            link_target,
            linked_note_title: None,
            linked_note_path: None,
        };
        if checked {
            completed_items.push(item);
        } else {
            items.push(item);
        }
    }

    if items.is_empty() && completed_items.is_empty() {
        return None;
    }

    Some(ExtractedTodoPageGroup {
        page_path: note.storage_path.to_owned(),
        logical_path: note.logical_path.to_owned(),
        title: note.title.to_owned(),
        icon: note.icon.map(str::to_owned),
        document_kind: note.document_kind,
        directory_label: note.directory_label.map(str::to_owned),
        updated_at_ms: note.updated_at_ms,
        frontmatter_properties: note.frontmatter_properties.clone(),
        items,
        completed_items,
    })
}

fn parse_checklist_line(line: &str) -> Option<(bool, u32, &str)> {
    let indent_len = line
        .bytes()
        .take_while(|&b| b == b' ' || b == b'\t')
        .count();
    let indent_cols: usize = line[..indent_len]
        .bytes()
        .map(|b| if b == b'\t' { 2 } else { 1 })
        .sum();
    let trimmed = &line[indent_len..];
    let rest = trimmed
        .strip_prefix("- [")
        .or_else(|| trimmed.strip_prefix("* ["))
        .or_else(|| trimmed.strip_prefix("+ ["))?;
    let (checked, content) = if let Some(after) = rest.strip_prefix(" ] ") {
        (false, after)
    } else if rest == " ]" {
        (false, "")
    } else if let Some(after) = rest
        .strip_prefix("x] ")
        .or_else(|| rest.strip_prefix("X] "))
    {
        (true, after)
    } else if rest == "x]" || rest == "X]" {
        (true, "")
    } else {
        return None;
    };
    Some((checked, (indent_cols / 2) as u32, content))
}

fn is_plain_list_item(line: &str) -> bool {
    let trimmed = line.trim_start_matches([' ', '\t']);
    if trimmed.starts_with("- ") || trimmed.starts_with("* ") || trimmed.starts_with("+ ") {
        return true;
    }
    let digits = trimmed.bytes().take_while(|b| b.is_ascii_digit()).count();
    if digits > 0 {
        let rest = &trimmed[digits..];
        if rest.starts_with(". ") || rest.starts_with(") ") {
            return true;
        }
    }
    false
}

pub fn clean_todo_display_text(raw: &str) -> String {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    let mut out = String::with_capacity(trimmed.len());
    let mut chars = trimmed.chars().peekable();
    while let Some(ch) = chars.next() {
        if ch == '[' {
            let rest: String = chars.clone().collect();
            if let Some(after_open) = rest.strip_prefix('[')
                && let Some(end) = after_open.find("]]")
            {
                let inner = &after_open[..end];
                let label = inner
                    .split_once('|')
                    .map(|(_, alias)| alias.trim())
                    .unwrap_or_else(|| inner.split('#').next().unwrap_or(inner).trim());
                out.push_str(label);
                for _ in 0..=end + 2 {
                    chars.next();
                }
                continue;
            }
            if let Some(mid) = rest.find("](") {
                let label = &rest[..mid];
                if !label.contains(['[', ']', '\r', '\n']) {
                    let after_mid = &rest[mid + 2..];
                    if let Some(close) = after_mid.find(')') {
                        out.push_str(label);
                        for _ in 0..mid + 2 + close + 1 {
                            chars.next();
                        }
                        continue;
                    }
                }
            }
        }
        out.push(ch);
    }
    // Collapse runs of whitespace
    let collapsed: Vec<&str> = out.split_whitespace().collect();
    collapsed.join(" ")
}

/// Resolves link-only checklist items' `is_checked`, `linked_note_path`, and `linked_note_title`
/// from target notes' canonical `checked` frontmatter property.
pub fn resolve_linked_checklists(
    groups: &mut [ExtractedTodoPageGroup],
    resolver: &PathResolver,
    linked_checked_by_lower_path: &HashMap<String, (Option<bool>, String)>,
) {
    for group in groups.iter_mut() {
        let Ok(host_wp) = WorkspacePath::parse_normalized(&group.page_path) else {
            continue;
        };
        let mut all: Vec<ExtractedTodoItem> = group
            .items
            .drain(..)
            .chain(group.completed_items.drain(..))
            .collect();
        all.sort_by_key(|item| item.line_location);

        for mut item in all {
            if let Some(target) = item.link_target.as_deref()
                && let Some(resolved_wp) = resolver.resolve_note_link(target, &host_wp)
            {
                let target_lower = resolved_wp.as_str().to_lowercase();
                if let Some((checked_opt, title)) = linked_checked_by_lower_path.get(&target_lower)
                {
                    item.linked_note_path = Some(resolved_wp.as_str().to_owned());
                    item.linked_note_title = Some(title.clone());
                    if let Some(linked_checked) = *checked_opt {
                        item.is_checked = linked_checked;
                    }
                }
            }
            if item.is_checked {
                group.completed_items.push(item);
            } else {
                group.items.push(item);
            }
        }
    }
}
