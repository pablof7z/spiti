//! Single tolerant YAML frontmatter scalar reader and surgical boolean property writer
//! shared by `search_index` and `linked_checklist` (no `yaml-edit` dependency in `notes-peer`).

use crate::{
    link_rewrite::split_verbatim_frontmatter,
    property_schema::{normalize_property_key_str, parse_property_yaml_scalar_str},
};

/// One parsed top-level frontmatter property entry with exact byte offsets in the source markdown.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct FrontmatterEntry {
    pub canonical_key: String,
    pub raw_key: String,
    pub scalar_value: Option<String>,
    /// Start byte offset (inclusive) in the original markdown string.
    pub span_start: usize,
    /// End byte offset (exclusive) in the original markdown string (covers multiline/flow continuations).
    pub span_end: usize,
}

#[derive(Clone, Debug)]
pub(crate) struct ParsedFrontmatter<'a> {
    pub has_frontmatter: bool,
    pub valid_header: bool,
    pub body: &'a str,
    pub entries: Vec<FrontmatterEntry>,
    /// Byte offset of the closing `---`/`...` line start (only meaningful when `has_frontmatter`).
    closing_line_start: usize,
    /// Line ending used in frontmatter or body (`"\r\n"` or `"\n"`).
    newline: &'static str,
}

pub(crate) fn strip_yaml_inline_comment(raw: &str) -> &str {
    let bytes = raw.as_bytes();
    let mut in_single = false;
    let mut in_double = false;
    let mut i = 0;
    while i < bytes.len() {
        let b = bytes[i];
        if in_double {
            if b == b'\\' && i + 1 < bytes.len() {
                i += 2;
                continue;
            }
            if b == b'"' {
                in_double = false;
            }
        } else if in_single {
            if b == b'\'' {
                if i + 1 < bytes.len() && bytes[i + 1] == b'\'' {
                    i += 2;
                    continue;
                }
                in_single = false;
            }
        } else if b == b'"' {
            in_double = true;
        } else if b == b'\'' {
            in_single = true;
        } else if b == b'#' && (i == 0 || bytes[i - 1] == b' ' || bytes[i - 1] == b'\t') {
            return &raw[..i];
        }
        i += 1;
    }
    raw
}

fn is_yaml_block_scalar_indicator(val: &str) -> bool {
    let mut chars = val.chars();
    let Some(first) = chars.next() else {
        return false;
    };
    if first != '|' && first != '>' {
        return false;
    }
    chars.all(|c| matches!(c, '-' | '+' | '1'..='9'))
}

/// Tracks nested YAML flow collection depth (`[...]` / `{...}`), respecting single/double quotes.
fn update_flow_depth(line: &str, depth: &mut usize) {
    let stripped = strip_yaml_inline_comment(line);
    let bytes = stripped.as_bytes();
    let mut in_single = false;
    let mut in_double = false;
    let mut i = 0;
    while i < bytes.len() {
        let b = bytes[i];
        if in_double {
            if b == b'\\' && i + 1 < bytes.len() {
                i += 2;
                continue;
            }
            if b == b'"' {
                in_double = false;
            }
        } else if in_single {
            if b == b'\'' {
                if i + 1 < bytes.len() && bytes[i + 1] == b'\'' {
                    i += 2;
                    continue;
                }
                in_single = false;
            }
        } else {
            match b {
                b'"' => in_double = true,
                b'\'' => in_single = true,
                b'[' | b'{' => *depth += 1,
                b']' | b'}' => *depth = depth.saturating_sub(1),
                _ => {}
            }
        }
        i += 1;
    }
}

/// Tracks whether a single- or double-quoted YAML scalar remains unclosed at end of line.
fn unclosed_quote_kind(val: &str) -> Option<u8> {
    let trimmed = val.trim();
    let first = *trimmed.as_bytes().first()?;
    if first != b'"' && first != b'\'' {
        return None;
    }
    let bytes = trimmed.as_bytes();
    let mut i = 1;
    while i < bytes.len() {
        if first == b'"' {
            if bytes[i] == b'\\' && i + 1 < bytes.len() {
                i += 2;
                continue;
            }
            if bytes[i] == b'"' {
                return None;
            }
        } else if bytes[i] == b'\'' {
            if i + 1 < bytes.len() && bytes[i + 1] == b'\'' {
                i += 2;
                continue;
            }
            return None;
        }
        i += 1;
    }
    Some(first)
}

fn closes_quote_on_line(line: &str, quote: u8) -> bool {
    let bytes = line.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if quote == b'"' {
            if bytes[i] == b'\\' && i + 1 < bytes.len() {
                i += 2;
                continue;
            }
            if bytes[i] == b'"' {
                return true;
            }
        } else if bytes[i] == b'\'' {
            if i + 1 < bytes.len() && bytes[i + 1] == b'\'' {
                i += 2;
                continue;
            }
            return true;
        }
        i += 1;
    }
    false
}

fn unquote_yaml_key(raw_k: &str) -> Option<String> {
    let trimmed = raw_k.trim();
    if trimmed.is_empty() {
        return None;
    }
    if (trimmed.starts_with('"') && trimmed.ends_with('"') && trimmed.len() >= 2)
        || (trimmed.starts_with('\'') && trimmed.ends_with('\'') && trimmed.len() >= 2)
    {
        let decoded = parse_property_yaml_scalar_str(trimmed)?;
        let clean = decoded.trim();
        return (!clean.is_empty()).then(|| clean.to_owned());
    }
    Some(trimmed.to_owned())
}

pub(crate) fn unquote_scalar(raw: &str) -> Option<String> {
    let stripped = strip_yaml_inline_comment(raw);
    let decoded = parse_property_yaml_scalar_str(stripped)?;
    let clean = decoded.trim();
    if clean.is_empty() {
        None
    } else {
        Some(clean.to_owned())
    }
}

/// Splits `raw_key: raw_value` at the first unquoted `:` followed by whitespace or end-of-line.
fn split_yaml_mapping_line(trimmed: &str) -> Option<(&str, &str)> {
    let bytes = trimmed.as_bytes();
    let mut in_single = false;
    let mut in_double = false;
    let mut i = 0;
    while i < bytes.len() {
        let b = bytes[i];
        if in_double {
            if b == b'\\' && i + 1 < bytes.len() {
                i += 2;
                continue;
            }
            if b == b'"' {
                in_double = false;
            }
        } else if in_single {
            if b == b'\'' {
                if i + 1 < bytes.len() && bytes[i + 1] == b'\'' {
                    i += 2;
                    continue;
                }
                in_single = false;
            }
        } else if b == b'"' {
            in_double = true;
        } else if b == b'\'' {
            in_single = true;
        } else if b == b':' && (i + 1 == bytes.len() || matches!(bytes[i + 1], b' ' | b'\t')) {
            return Some((&trimmed[..i], &trimmed[i + 1..]));
        }
        i += 1;
    }
    None
}

fn detect_newline(text: &str) -> &'static str {
    if text.contains("\r\n") { "\r\n" } else { "\n" }
}

pub(crate) fn parse_frontmatter<'a>(markdown: &'a str) -> ParsedFrontmatter<'a> {
    let (frontmatter, body) = split_verbatim_frontmatter(markdown);
    let newline = detect_newline(if !frontmatter.is_empty() {
        frontmatter
    } else {
        markdown
    });
    if frontmatter.is_empty() {
        return ParsedFrontmatter {
            has_frontmatter: false,
            valid_header: true,
            body: markdown,
            entries: Vec::new(),
            closing_line_start: 0,
            newline,
        };
    }

    let bom_len = if frontmatter.starts_with('\u{feff}') {
        '\u{feff}'.len_utf8()
    } else {
        0
    };
    let after_bom = &frontmatter[bom_len..];
    let opening_len = after_bom
        .find('\n')
        .map(|i| i + 1)
        .unwrap_or(after_bom.len());
    let mut cursor = bom_len + opening_len;
    let mut closing_line_start = frontmatter.len();

    let mut entries: Vec<FrontmatterEntry> = Vec::new();
    let mut valid_header = true;
    let mut flow_depth: usize = 0;
    let mut open_quote: Option<u8> = None;
    let mut in_multiline_block = false;
    let mut current_entry_idx: Option<usize> = None;

    for line in frontmatter[cursor..].split_inclusive('\n') {
        let line_start = cursor;
        let line_end = cursor + line.len();
        let trimmed = line.trim_end_matches(['\r', '\n']);

        if flow_depth == 0 && open_quote.is_none() && (trimmed == "---" || trimmed == "...") {
            closing_line_start = line_start;
            break;
        }

        if let Some(quote) = open_quote {
            if let Some(idx) = current_entry_idx {
                entries[idx].span_end = line_end;
                entries[idx].scalar_value = None;
            }
            if closes_quote_on_line(trimmed, quote) {
                open_quote = None;
            }
            cursor = line_end;
            continue;
        }

        if flow_depth > 0 {
            if let Some(idx) = current_entry_idx {
                entries[idx].span_end = line_end;
                entries[idx].scalar_value = None;
            }
            update_flow_depth(trimmed, &mut flow_depth);
            if flow_depth == 0 {
                in_multiline_block = false;
            }
            cursor = line_end;
            continue;
        }

        if trimmed.trim().is_empty() {
            if in_multiline_block && let Some(idx) = current_entry_idx {
                entries[idx].span_end = line_end;
            }
            cursor = line_end;
            continue;
        }

        if trimmed.trim_start().starts_with('#') {
            cursor = line_end;
            continue;
        }

        // Indented continuation line (block scalar, nested map/list, or multiline plain scalar).
        if trimmed.starts_with(' ') || trimmed.starts_with('\t') {
            if let Some(idx) = current_entry_idx {
                entries[idx].span_end = line_end;
                entries[idx].scalar_value = None;
                cursor = line_end;
                continue;
            }
            valid_header = false;
            break;
        }

        if trimmed.starts_with('-') {
            if in_multiline_block && let Some(idx) = current_entry_idx {
                entries[idx].span_end = line_end;
                entries[idx].scalar_value = None;
                cursor = line_end;
                continue;
            }
            valid_header = false;
            break;
        }

        in_multiline_block = false;

        let Some((raw_k, raw_v)) = split_yaml_mapping_line(trimmed) else {
            valid_header = false;
            break;
        };
        let Some(unquoted_k) = unquote_yaml_key(raw_k) else {
            valid_header = false;
            break;
        };
        let canonical_key = normalize_property_key_str(&unquoted_k);
        if canonical_key.is_empty() {
            valid_header = false;
            break;
        }

        let val_no_comment = strip_yaml_inline_comment(raw_v).trim();
        let is_empty_or_block =
            val_no_comment.is_empty() || is_yaml_block_scalar_indicator(val_no_comment);
        let quote_unclosed = if !is_empty_or_block {
            unclosed_quote_kind(val_no_comment)
        } else {
            None
        };
        let mut initial_flow_depth = 0usize;
        if !is_empty_or_block
            && quote_unclosed.is_none()
            && (val_no_comment.starts_with('[') || val_no_comment.starts_with('{'))
        {
            update_flow_depth(val_no_comment, &mut initial_flow_depth);
        }

        let scalar_value =
            if is_empty_or_block || quote_unclosed.is_some() || initial_flow_depth > 0 {
                None
            } else {
                unquote_scalar(raw_v)
            };

        entries.push(FrontmatterEntry {
            canonical_key,
            raw_key: unquoted_k,
            scalar_value,
            span_start: line_start,
            span_end: line_end,
        });
        current_entry_idx = Some(entries.len() - 1);

        if is_empty_or_block {
            in_multiline_block = true;
        } else if let Some(q) = quote_unclosed {
            open_quote = Some(q);
        } else if initial_flow_depth > 0 {
            flow_depth = initial_flow_depth;
            in_multiline_block = true;
        }

        cursor = line_end;
    }

    if !valid_header {
        return ParsedFrontmatter {
            has_frontmatter: true,
            valid_header: false,
            body,
            entries: Vec::new(),
            closing_line_start,
            newline,
        };
    }

    ParsedFrontmatter {
        has_frontmatter: true,
        valid_header: true,
        body,
        entries,
        closing_line_start,
        newline,
    }
}

/// Surgically sets a boolean frontmatter property (`key: true|false`), preserving verbatim
/// frontmatter/body bytes, leading UTF-8 BOM, and `\r\n` vs `\n` line endings.
/// Replaces the entire span of any existing matching key (including multiline/flow values).
pub fn set_boolean_property(markdown: &str, key: &str, value: bool) -> String {
    let canonical_target = normalize_property_key_str(key);
    let parsed = parse_frontmatter(markdown);
    let nl = parsed.newline;
    let formatted_line = format!(
        "{}: {}{}",
        key.trim(),
        if value { "true" } else { "false" },
        nl
    );

    if parsed.has_frontmatter && parsed.valid_header {
        let matching: Vec<&FrontmatterEntry> = parsed
            .entries
            .iter()
            .filter(|e| e.canonical_key == canonical_target)
            .collect();
        if !matching.is_empty() {
            // Replace first matching span and drop any duplicate occurrences of the same key.
            let mut out = String::with_capacity(markdown.len() + formatted_line.len());
            let mut pos = 0usize;
            for (idx, entry) in matching.iter().enumerate() {
                out.push_str(&markdown[pos..entry.span_start]);
                if idx == 0 {
                    out.push_str(&formatted_line);
                }
                pos = entry.span_end;
            }
            out.push_str(&markdown[pos..]);
            return out;
        }
        // Insert right before the closing `---`/`...` delimiter.
        let mut out = String::with_capacity(markdown.len() + formatted_line.len());
        out.push_str(&markdown[..parsed.closing_line_start]);
        if !out.ends_with('\n') {
            out.push_str(nl);
        }
        out.push_str(&formatted_line);
        out.push_str(&markdown[parsed.closing_line_start..]);
        return out;
    }

    // No frontmatter (or unparseable opaque frontmatter): prepend clean frontmatter after any BOM.
    let (bom, rest) = if let Some(stripped) = markdown.strip_prefix('\u{feff}') {
        ("\u{feff}", stripped)
    } else {
        ("", markdown)
    };
    let mut out = String::with_capacity(markdown.len() + formatted_line.len() + 16);
    out.push_str(bom);
    out.push_str("---");
    out.push_str(nl);
    out.push_str(&formatted_line);
    out.push_str("---");
    out.push_str(nl);
    if !rest.is_empty() && !rest.starts_with('\n') && !rest.starts_with("\r\n") {
        out.push_str(nl);
    }
    out.push_str(rest);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_single_and_double_quoted_keys_and_dotdotdot_delimiter() {
        let md = "---\n'checked': true\n\"status\": open\n...\n# Hello\n";
        let parsed = parse_frontmatter(md);
        assert!(parsed.has_frontmatter && parsed.valid_header);
        assert_eq!(parsed.body, "# Hello\n");
        let checked = parsed
            .entries
            .iter()
            .find(|e| e.canonical_key == "checked")
            .unwrap();
        assert_eq!(checked.scalar_value.as_deref(), Some("true"));
    }

    #[test]
    fn tracks_nested_flow_collections_and_multiline_scalars() {
        let md = "---\nmeta: {\n  nested: { a: 1 }\n}\ndesc: \"line one\n  line two\"\nplain: first\n  second\nchecked: true\n---\n# Hello\n";
        let parsed = parse_frontmatter(md);
        assert!(parsed.valid_header);
        let checked = parsed
            .entries
            .iter()
            .find(|e| e.canonical_key == "checked")
            .unwrap();
        assert_eq!(checked.scalar_value.as_deref(), Some("true"));
    }

    #[test]
    fn set_boolean_property_replaces_multiline_span_and_preserves_bom_and_crlf() {
        let md = "\u{feff}---\r\ntitle: Hello\r\nchecked: |\r\n  true\r\nstatus: open\r\n---\r\n# Hello\r\n";
        let updated = set_boolean_property(md, "checked", false);
        assert_eq!(
            updated,
            "\u{feff}---\r\ntitle: Hello\r\nchecked: false\r\nstatus: open\r\n---\r\n# Hello\r\n"
        );
    }

    #[test]
    fn set_boolean_property_prepends_frontmatter_after_bom() {
        let md = "\u{feff}# Hello\r\nBody\r\n";
        let updated = set_boolean_property(md, "checked", true);
        assert_eq!(
            updated,
            "\u{feff}---\r\nchecked: true\r\n---\r\n\r\n# Hello\r\nBody\r\n"
        );
    }
}
