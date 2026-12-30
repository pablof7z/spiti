use std::collections::{HashMap, HashSet};

use crate::{
    logical_path::{PathResolver, WorkspaceLinkTarget},
    markdown::split_verbatim_frontmatter,
    workspace_path::{AssetPath, AttachmentKind, WorkspacePath},
};

pub fn relative_posix_path(from_file: &str, to_file: &str) -> String {
    let from_dir = from_file.rsplit_once('/').map_or("", |(dir, _)| dir);
    let from_parts: Vec<&str> = from_dir.split('/').filter(|p| !p.is_empty()).collect();
    let to_parts: Vec<&str> = to_file.split('/').filter(|p| !p.is_empty()).collect();
    let mut common = 0;
    while common < from_parts.len()
        && common < to_parts.len().saturating_sub(1)
        && from_parts[common] == to_parts[common]
    {
        common += 1;
    }
    let mut out = Vec::new();
    for _ in 0..(from_parts.len() - common) {
        out.push("..");
    }
    for part in &to_parts[common..] {
        out.push(*part);
    }
    out.join("/")
}

fn is_external_or_special_target(target: &str) -> bool {
    let trimmed = target.trim();
    if trimmed.is_empty()
        || trimmed.starts_with('#')
        || trimmed.starts_with('?')
        || trimmed.starts_with("//")
    {
        return true;
    }
    if let Some(colon) = trimmed.find(':') {
        let scheme = &trimmed[..colon];
        if !scheme.is_empty()
            && scheme
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'-' | b'.'))
        {
            return true;
        }
    }
    false
}

fn split_target_suffix(raw: &str) -> (&str, &str) {
    let idx = raw.find(['#', '?']).unwrap_or(raw.len());
    (&raw[..idx], &raw[idx..])
}

/// True if `path` has an explicit file extension other than `.md` (e.g. `.png`, `.pdf`, `.webp`).
fn has_non_markdown_extension(path: &str) -> bool {
    let filename = path.rsplit('/').next().unwrap_or(path);
    if let Some((_, ext)) = filename.rsplit_once('.') {
        !ext.is_empty() && !ext.eq_ignore_ascii_case("md")
    } else {
        false
    }
}

/// Resolves a relative POSIX path from `from_file`'s parent directory, returning `None` if it
/// escapes the workspace root.
fn resolve_relative_posix(from_file: &str, raw_target: &str) -> Option<String> {
    let trimmed = raw_target.trim();
    let mut parts: Vec<&str> = if let Some(root_rel) = trimmed.strip_prefix('/') {
        let mut v = Vec::new();
        for seg in root_rel.split('/') {
            match seg {
                "" | "." => {}
                ".." => {
                    v.pop()?;
                }
                other => v.push(other),
            }
        }
        return if v.is_empty() {
            None
        } else {
            Some(v.join("/"))
        };
    } else {
        from_file
            .rsplit_once('/')
            .map(|(dir, _)| dir.split('/').filter(|s| !s.is_empty()).collect())
            .unwrap_or_default()
    };
    for seg in trimmed.split('/') {
        match seg {
            "" | "." => {}
            ".." => {
                parts.pop()?;
            }
            other => parts.push(other),
        }
    }
    if parts.is_empty() {
        None
    } else {
        Some(parts.join("/"))
    }
}

/// Splits an inline Markdown link destination `( ... )` into `(dest_part, trailing_title_part)`
/// where `trailing_title_part` preserves any leading whitespace and optional `"title"` / `'title'` /
/// `(title)`.
pub(crate) fn split_destination_and_title(raw: &str) -> (&str, &str) {
    let trimmed_start = raw.trim_start();
    if trimmed_start.starts_with('<') {
        if let Some(close) = trimmed_start.find('>') {
            let leading = raw.len() - trimmed_start.len();
            let end_of_angle = leading + close + 1;
            return (&raw[..end_of_angle], &raw[end_of_angle..]);
        }
        return (raw, "");
    }
    // Check for whitespace followed by a CommonMark title delimiter (`"`, `'`, or `(`).
    let bytes = raw.as_bytes();
    for i in 0..bytes.len() {
        if bytes[i].is_ascii_whitespace() {
            let rest = raw[i..].trim();
            if (rest.starts_with('"') && rest.ends_with('"') && rest.len() >= 2)
                || (rest.starts_with('\'') && rest.ends_with('\'') && rest.len() >= 2)
                || (rest.starts_with('(') && rest.ends_with(')') && rest.len() >= 2)
            {
                return (&raw[..i], &raw[i..]);
            }
        }
    }
    (raw, "")
}

fn strip_md_for_extensionless(rel: &str) -> String {
    if rel.len() >= 3 && rel[rel.len() - 3..].eq_ignore_ascii_case(".md") {
        rel[..rel.len() - 3].to_owned()
    } else {
        rel.to_owned()
    }
}

fn format_target(path_part: &str, suffix: &str, angle_wrapped: bool) -> String {
    let needs_angles = angle_wrapped
        || path_part
            .chars()
            .any(|c| c.is_whitespace() || c == '(' || c == ')');
    if needs_angles {
        format!("<{path_part}{suffix}>")
    } else {
        format!("{path_part}{suffix}")
    }
}

fn rewrite_resolved_note_path(
    path_part: &str,
    resolved: &WorkspacePath,
    final_target: &WorkspacePath,
    new_source: &WorkspacePath,
    pre_move_resolver: &PathResolver,
    post_move_resolver: &PathResolver,
) -> String {
    // Distinguish an explicit storage `.md` suffix (e.g. `item-2.md`) from a literal `.md`
    // logical note (e.g. `/projects/workout.md` stored at `projects/workout.md.md`).
    let pre_logical = pre_move_resolver.logical_for_storage(resolved);
    let logical_ends_with_md = pre_logical.as_str().to_ascii_lowercase().ends_with(".md");
    let explicit_storage_md = if logical_ends_with_md {
        path_part.to_ascii_lowercase().ends_with(".md.md")
    } else {
        path_part.to_ascii_lowercase().ends_with(".md")
    };

    if path_part.starts_with('/') {
        let logical = post_move_resolver.logical_for_storage(final_target);
        if explicit_storage_md {
            format!("/{}", final_target.as_str())
        } else {
            logical.as_str().to_owned()
        }
    } else {
        let rel = relative_posix_path(new_source.as_str(), final_target.as_str());
        if explicit_storage_md {
            rel
        } else {
            strip_md_for_extensionless(&rel)
        }
    }
}

fn rewrite_note_target(
    raw_target: &str,
    is_image: bool,
    old_source: &WorkspacePath,
    new_source: &WorkspacePath,
    moved_paths: &HashMap<String, WorkspacePath>,
    moved_assets: &HashMap<String, AssetPath>,
    live_assets: &HashMap<String, AssetPath>,
    pre_move_resolver: &PathResolver,
    post_move_resolver: &PathResolver,
) -> Option<String> {
    let (dest_part, title_part) = split_destination_and_title(raw_target);
    let trimmed = dest_part.trim();
    let (angle_wrapped, inner) =
        if let Some(stripped) = trimmed.strip_prefix('<').and_then(|s| s.strip_suffix('>')) {
            (true, stripped)
        } else {
            (false, trimmed)
        };
    if is_external_or_special_target(inner) {
        return None;
    }
    let (path_part, suffix) = split_target_suffix(inner);
    if path_part.is_empty() {
        return None;
    }

    let moved_self = old_source != new_source;

    if is_image {
        let resolved_asset =
            pre_move_resolver.resolve_embed_asset(path_part, old_source, live_assets)?;
        let mapped_asset = moved_assets.get(&resolved_asset.comparison_key());
        if mapped_asset.is_none() && (!moved_self || path_part.starts_with('/')) {
            return None;
        }
        let final_asset = mapped_asset.unwrap_or(&resolved_asset);
        let new_path = if path_part.starts_with('/') {
            format!("/{}", final_asset.as_str())
        } else {
            relative_posix_path(new_source.as_str(), final_asset.as_str())
        };
        if new_path == path_part {
            return None;
        }
        return Some(format!(
            "{}{title_part}",
            format_target(&new_path, suffix, angle_wrapped)
        ));
    }

    if let Some(target) =
        pre_move_resolver.resolve_workspace_link(path_part, Some(old_source), live_assets)
    {
        match target {
            WorkspaceLinkTarget::External(_) => return None,
            WorkspaceLinkTarget::Attachment { path, .. } => {
                let mapped_asset = moved_assets.get(&path.comparison_key());
                if mapped_asset.is_none() && (!moved_self || path_part.starts_with('/')) {
                    return None;
                }
                let final_asset = mapped_asset.unwrap_or(&path);
                let new_path = if path_part.starts_with('/') {
                    format!("/{}", final_asset.as_str())
                } else {
                    relative_posix_path(new_source.as_str(), final_asset.as_str())
                };
                if new_path == path_part {
                    return None;
                }
                return Some(format!(
                    "{}{title_part}",
                    format_target(&new_path, suffix, angle_wrapped)
                ));
            }
            WorkspaceLinkTarget::Note(resolved) => {
                let is_known_note = moved_paths.contains_key(&resolved.comparison_key())
                    || pre_move_resolver
                        .resolve_existing(&pre_move_resolver.logical_for_storage(&resolved))
                        .as_ref()
                        .is_some_and(|p| p.comparison_key() == resolved.comparison_key());
                if is_known_note || !has_non_markdown_extension(path_part) {
                    let mapped = moved_paths.get(&resolved.comparison_key());
                    if mapped.is_none() && !moved_self {
                        return None;
                    }
                    let final_target = mapped.unwrap_or(&resolved);
                    let new_path_part = rewrite_resolved_note_path(
                        path_part,
                        &resolved,
                        final_target,
                        new_source,
                        pre_move_resolver,
                        post_move_resolver,
                    );
                    if new_path_part == path_part {
                        return None;
                    }
                    return Some(format!(
                        "{}{title_part}",
                        format_target(&new_path_part, suffix, angle_wrapped)
                    ));
                }
            }
        }
    }

    if has_non_markdown_extension(path_part) {
        let resolved_asset = resolve_relative_posix(old_source.as_str(), path_part)?;
        let asset_key = AssetPath::parse(&resolved_asset)
            .ok()
            .map(|a| a.comparison_key());
        let mapped_asset = asset_key.as_deref().and_then(|k| moved_assets.get(k));
        if mapped_asset.is_none() && (!moved_self || path_part.starts_with('/')) {
            return None;
        }
        let final_str = mapped_asset
            .map(|a| a.as_str())
            .unwrap_or(resolved_asset.as_str());
        let new_rel = if path_part.starts_with('/') {
            format!("/{final_str}")
        } else {
            relative_posix_path(new_source.as_str(), final_str)
        };
        if new_rel == path_part {
            return None;
        }
        return Some(format!(
            "{}{title_part}",
            format_target(&new_rel, suffix, angle_wrapped)
        ));
    }

    None
}

fn rewrite_wikilink_inner(
    inner: &str,
    old_source: &WorkspacePath,
    new_source: &WorkspacePath,
    moved_paths: &HashMap<String, WorkspacePath>,
    live_assets: &HashMap<String, AssetPath>,
    pre_move_resolver: &PathResolver,
    post_move_resolver: &PathResolver,
) -> Option<String> {
    let (target_part, alias_part) = match inner.split_once('|') {
        Some((t, a)) => (t, Some(a)),
        None => (inner, None),
    };
    let trimmed = target_part.trim();
    if is_external_or_special_target(trimmed) {
        return None;
    }
    let (path_part, suffix) = split_target_suffix(trimmed);
    if path_part.is_empty() {
        return None;
    }
    let Some(WorkspaceLinkTarget::Note(resolved)) =
        pre_move_resolver.resolve_workspace_link(path_part, Some(old_source), live_assets)
    else {
        return None;
    };
    let mapped = moved_paths.get(&resolved.comparison_key());
    let moved_self = old_source != new_source;
    if mapped.is_none() && !moved_self {
        return None;
    }
    let final_target = mapped.unwrap_or(&resolved);

    let new_path_part = rewrite_resolved_note_path(
        path_part,
        &resolved,
        final_target,
        new_source,
        pre_move_resolver,
        post_move_resolver,
    );

    if new_path_part == path_part {
        return None;
    }
    match alias_part {
        Some(alias) => Some(format!("{new_path_part}{suffix}|{alias}")),
        None => Some(format!("{new_path_part}{suffix}")),
    }
}

pub(crate) fn fence_marker(line: &str) -> Option<(u8, usize)> {
    let bytes = line.as_bytes();
    let mut i = 0;
    while i < bytes.len() && i < 3 && bytes[i] == b' ' {
        i += 1;
    }
    if i >= bytes.len() {
        return None;
    }
    let ch = bytes[i];
    if ch != b'`' && ch != b'~' {
        return None;
    }
    let mut len = 0;
    while i + len < bytes.len() && bytes[i + len] == ch {
        len += 1;
    }
    if len < 3 {
        return None;
    }
    // CommonMark §4.5: backtick code fence info strings cannot contain backticks
    // (so single-line ```` ```foo``` ```` is inline code, not an opening fence).
    if ch == b'`' && bytes[i + len..].contains(&b'`') {
        return None;
    }
    Some((ch, len))
}

pub(crate) fn inside_fenced_code(line: &str, open: &mut Option<(u8, usize)>) -> bool {
    if let Some((kind, size)) = *open {
        if let Some((closing, count)) = fence_marker(line)
            && closing == kind
            && count >= size
            && line.trim().bytes().all(|byte| byte == kind)
        {
            *open = None;
        }
        true
    } else {
        *open = fence_marker(line);
        open.is_some()
    }
}

/// Finds where to insert a standalone image, or returns None when it is already visible.
pub fn image_insertion_offset(markdown: &str, target: &str) -> Option<usize> {
    let (frontmatter, body) = split_verbatim_frontmatter(markdown);
    let mut open = None;
    let mut opening_offset = None;
    let mut offset = frontmatter.len();
    let suffix = format!("]({target})");
    for raw in body.split_inclusive('\n') {
        let line = raw.trim_end_matches(['\r', '\n']);
        let was_open = open.is_some();
        if inside_fenced_code(line, &mut open) {
            if !was_open {
                opening_offset = Some(offset);
            } else if open.is_none() {
                opening_offset = None;
            }
        } else if let Some(alt) = line
            .trim()
            .strip_prefix("![")
            .and_then(|line| line.strip_suffix(&suffix))
            && !alt.contains(['[', ']'])
        {
            return None;
        }
        offset += raw.len();
    }
    Some(opening_offset.unwrap_or(markdown.len()))
}

/// Finds the matching closing `]` for an opening `[` at `open_idx`, handling balanced nested
/// brackets (such as linked images `[![alt](img.png)](target)`) and inline code spans.
fn find_matching_bracket(line: &str, open_idx: usize) -> Option<usize> {
    let bytes = line.as_bytes();
    let mut depth = 0usize;
    let mut i = open_idx;
    while i < bytes.len() {
        match bytes[i] {
            b'\\' if i + 1 < bytes.len() => {
                if let Some(ch) = line[i + 1..].chars().next() {
                    i += 1 + ch.len_utf8();
                } else {
                    i += 1;
                }
            }
            b'`' => {
                let mut ticks = 0;
                while i < bytes.len() && bytes[i] == b'`' {
                    ticks += 1;
                    i += 1;
                }
                while i < bytes.len() {
                    if bytes[i] == b'`' {
                        let mut close = 0;
                        while i < bytes.len() && bytes[i] == b'`' {
                            close += 1;
                            i += 1;
                        }
                        if close == ticks {
                            break;
                        }
                    } else {
                        i += 1;
                    }
                }
            }
            b'[' => {
                depth += 1;
                i += 1;
            }
            b']' => {
                depth = depth.saturating_sub(1);
                if depth == 0 {
                    return Some(i);
                }
                i += 1;
            }
            b'\n' | b'\r' => return None,
            _ => i += 1,
        }
    }
    None
}

/// Finds the matching closing `)` for an inline Markdown link destination starting at `open_paren`,
/// handling `<angle-wrapped>` targets, balanced parentheses (e.g. `notes (2026).md`), and quoted
/// optional titles.
fn find_matching_paren(line: &str, open_paren: usize) -> Option<usize> {
    let bytes = line.as_bytes();
    let mut i = open_paren + 1;
    let mut paren_depth = 1usize;
    let mut in_angle = false;
    let mut in_quote: Option<u8> = None;

    while i < bytes.len() {
        let b = bytes[i];
        if b == b'\\' && i + 1 < bytes.len() {
            if let Some(ch) = line[i + 1..].chars().next() {
                i += 1 + ch.len_utf8();
            } else {
                i += 1;
            }
            continue;
        }
        if let Some(q) = in_quote {
            if b == q {
                in_quote = None;
            }
            i += 1;
            continue;
        }
        if in_angle {
            if b == b'>' {
                in_angle = false;
            }
            i += 1;
            continue;
        }
        match b {
            b'<' if i == open_paren + 1
                || bytes[open_paren + 1..i]
                    .iter()
                    .all(|c| c.is_ascii_whitespace()) =>
            {
                in_angle = true;
            }
            b'"' | b'\'' => in_quote = Some(b),
            b'(' => paren_depth += 1,
            b')' => {
                paren_depth -= 1;
                if paren_depth == 0 {
                    return Some(i);
                }
            }
            b'\n' | b'\r' => return None,
            _ => {}
        }
        i += 1;
    }
    None
}

fn is_bare_file_link(label: &str, suffix: Option<&u8>) -> bool {
    !label.contains(['[', ']'])
        && label.to_ascii_lowercase().ends_with(".md")
        && !matches!(suffix, Some(b'(' | b'[' | b':'))
}

fn rewrite_inline_line(
    line: &str,
    old_source: &WorkspacePath,
    new_source: &WorkspacePath,
    moved_paths: &HashMap<String, WorkspacePath>,
    moved_assets: &HashMap<String, AssetPath>,
    live_assets: &HashMap<String, AssetPath>,
    pre_move_resolver: &PathResolver,
    post_move_resolver: &PathResolver,
) -> String {
    let bytes = line.as_bytes();
    let mut out = String::with_capacity(line.len());
    let mut i = 0;

    while i < bytes.len() {
        // Skip inline code spans (`...`, ``...``, etc.).
        if bytes[i] == b'`' {
            let start = i;
            let mut ticks = 0;
            while i < bytes.len() && bytes[i] == b'`' {
                ticks += 1;
                i += 1;
            }
            let mut found_close = None;
            let mut j = i;
            while j < bytes.len() {
                if bytes[j] == b'`' {
                    let mut close_ticks = 0;
                    while j < bytes.len() && bytes[j] == b'`' {
                        close_ticks += 1;
                        j += 1;
                    }
                    if close_ticks == ticks {
                        found_close = Some(j);
                        break;
                    }
                } else {
                    j += 1;
                }
            }
            if let Some(end) = found_close {
                out.push_str(&line[start..end]);
                i = end;
            } else {
                out.push_str(&line[start..i]);
            }
            continue;
        }

        // Preserve wikilink image/file embeds `![[target]]` verbatim without rewriting.
        if i + 2 < bytes.len() && bytes[i] == b'!' && bytes[i + 1] == b'[' && bytes[i + 2] == b'[' {
            if let Some(rel_close) = line[i + 3..].find("]]") {
                let inner = &line[i + 3..i + 3 + rel_close];
                if !inner.contains('\n') && !inner.contains('\r') && !inner.contains('[') {
                    out.push_str(&line[i..i + 3 + rel_close + 2]);
                    i += 3 + rel_close + 2;
                    continue;
                }
            }
        }

        // Wikilink: [[target]] or [[target|alias]]
        if i + 1 < bytes.len() && bytes[i] == b'[' && bytes[i + 1] == b'[' {
            if let Some(rel_close) = line[i + 2..].find("]]") {
                let inner = &line[i + 2..i + 2 + rel_close];
                if !inner.contains('\n') && !inner.contains('\r') && !inner.contains('[') {
                    if let Some(rewritten) = rewrite_wikilink_inner(
                        inner,
                        old_source,
                        new_source,
                        moved_paths,
                        live_assets,
                        pre_move_resolver,
                        post_move_resolver,
                    ) {
                        out.push_str("[[");
                        out.push_str(&rewritten);
                        out.push_str("]]");
                    } else {
                        out.push_str(&line[i..i + 2 + rel_close + 2]);
                    }
                    i += 2 + rel_close + 2;
                    continue;
                }
            }
        }

        // Standard Markdown link/image: ![alt](target) or [label](target), or bare [file.md]
        let is_image = i + 1 < bytes.len() && bytes[i] == b'!' && bytes[i + 1] == b'[';
        if is_image || bytes[i] == b'[' {
            let bracket_start = if is_image { i + 1 } else { i };
            if let Some(close_bracket) = find_matching_bracket(line, bracket_start) {
                let label = &line[bracket_start + 1..close_bracket];
                if close_bracket + 1 < bytes.len() && bytes[close_bracket + 1] == b'(' {
                    if let Some(close_paren) = find_matching_paren(line, close_bracket + 1) {
                        let target = &line[close_bracket + 2..close_paren];
                        // Recursively rewrite inner label when it contains nested brackets
                        // (e.g. linked image `[![alt](img.png)](note.md)`).
                        let rewritten_label = if label.contains('[') {
                            rewrite_inline_line(
                                label,
                                old_source,
                                new_source,
                                moved_paths,
                                moved_assets,
                                live_assets,
                                pre_move_resolver,
                                post_move_resolver,
                            )
                        } else {
                            label.to_owned()
                        };
                        let rewritten_target = rewrite_note_target(
                            target,
                            is_image,
                            old_source,
                            new_source,
                            moved_paths,
                            moved_assets,
                            live_assets,
                            pre_move_resolver,
                            post_move_resolver,
                        );
                        if rewritten_target.is_some() || rewritten_label != label {
                            if is_image {
                                out.push('!');
                            }
                            out.push('[');
                            out.push_str(&rewritten_label);
                            out.push_str("](");
                            out.push_str(rewritten_target.as_deref().unwrap_or(target));
                            out.push(')');
                        } else {
                            out.push_str(&line[i..=close_paren]);
                        }
                        i = close_paren + 1;
                        continue;
                    }
                } else if !is_image && is_bare_file_link(label, bytes.get(close_bracket + 1)) {
                    // Bare title-less file link: [path/to/file.md] (skip `[ref.md]: url`)
                    if let Some(rewritten) = rewrite_note_target(
                        label,
                        false,
                        old_source,
                        new_source,
                        moved_paths,
                        moved_assets,
                        live_assets,
                        pre_move_resolver,
                        post_move_resolver,
                    ) {
                        out.push('[');
                        out.push_str(&rewritten);
                        out.push(']');
                        i = close_bracket + 1;
                        continue;
                    }
                }
            }
        }

        let ch = line[i..].chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }

    out
}

/// Rewrites note and relative asset links in `markdown` when notes in `moved_paths`
/// and/or companion-directory assets in `moved_assets` are moved (and/or when this note
/// itself moved from `old_source` to `new_source`).
/// Skips YAML frontmatter, fenced code blocks, and inline code spans.
pub fn rewrite_links_for_move(
    markdown: &str,
    old_source: &WorkspacePath,
    new_source: &WorkspacePath,
    moved_paths: &HashMap<String, WorkspacePath>,
    moved_assets: &HashMap<String, AssetPath>,
    live_assets: &HashMap<String, AssetPath>,
    pre_move_resolver: &PathResolver,
    post_move_resolver: &PathResolver,
) -> String {
    let (frontmatter, body) = split_verbatim_frontmatter(markdown);
    let mut out = String::with_capacity(markdown.len());
    out.push_str(frontmatter);

    let mut open_fence: Option<(u8, usize)> = None;
    let mut offset = 0;
    while offset < body.len() {
        let line_end = body[offset..]
            .find('\n')
            .map(|idx| offset + idx + 1)
            .unwrap_or(body.len());
        let raw_line = &body[offset..line_end];
        let trimmed_eol = raw_line.trim_end_matches(['\r', '\n']);
        let eol = &raw_line[trimmed_eol.len()..];

        if inside_fenced_code(trimmed_eol, &mut open_fence) {
            out.push_str(raw_line);
        } else {
            let rewritten = rewrite_inline_line(
                trimmed_eol,
                old_source,
                new_source,
                moved_paths,
                moved_assets,
                live_assets,
                pre_move_resolver,
                post_move_resolver,
            );
            out.push_str(&rewritten);
            out.push_str(eol);
        }

        offset = line_end;
    }

    out
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ExtractedLinkKind {
    Wikilink,
    Markdown,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ExtractedLink {
    pub kind: ExtractedLinkKind,
    /// Exact raw link syntax as written (e.g. `[[foo/bar|Bar]]` or `[Bar](foo/bar.md)`).
    pub raw_syntax: String,
    /// Normalized path portion of the target (angle brackets, optional title, `#fragment`,
    /// `?query`, and wikilink `|alias` stripped).
    pub target_path: String,
    /// Optional display label / alias if provided.
    pub label: Option<String>,
}

fn extract_internal_links_in_line(
    line: &str,
    out: &mut Vec<ExtractedLink>,
    include_bare_file_links: bool,
) {
    let bytes = line.as_bytes();
    let mut i = 0;

    while i < bytes.len() {
        // Respect backslash escapes so `\[foo](bar)`, `\``, or `\—` advances on a UTF-8 char boundary.
        if bytes[i] == b'\\' && i + 1 < bytes.len() {
            if let Some(ch) = line[i + 1..].chars().next() {
                i += 1 + ch.len_utf8();
            } else {
                i += 1;
            }
            continue;
        }

        // Skip inline code spans (`...`, ``...``, etc.).
        if bytes[i] == b'`' {
            let mut ticks = 0;
            while i < bytes.len() && bytes[i] == b'`' {
                ticks += 1;
                i += 1;
            }
            let mut found_close = None;
            let mut j = i;
            while j < bytes.len() {
                if bytes[j] == b'`' {
                    let mut close_ticks = 0;
                    while j < bytes.len() && bytes[j] == b'`' {
                        close_ticks += 1;
                        j += 1;
                    }
                    if close_ticks == ticks {
                        found_close = Some(j);
                        break;
                    }
                } else {
                    j += 1;
                }
            }
            if let Some(end) = found_close {
                i = end;
            }
            continue;
        }

        // Skip wikilink image/file embeds `![[target]]` completely.
        if i + 2 < bytes.len() && bytes[i] == b'!' && bytes[i + 1] == b'[' && bytes[i + 2] == b'[' {
            if let Some(rel_close) = line[i + 3..].find("]]") {
                let inner = &line[i + 3..i + 3 + rel_close];
                if !inner.contains('\n') && !inner.contains('\r') && !inner.contains('[') {
                    i += 3 + rel_close + 2;
                    continue;
                }
            }
        }

        // Wikilink: [[target]] or [[target|alias]]
        if i + 1 < bytes.len() && bytes[i] == b'[' && bytes[i + 1] == b'[' {
            if let Some(rel_close) = line[i + 2..].find("]]") {
                let inner = &line[i + 2..i + 2 + rel_close];
                if !inner.contains('\n') && !inner.contains('\r') && !inner.contains('[') {
                    let (target_part, alias_part) = match inner.split_once('|') {
                        Some((t, a)) => (t, Some(a)),
                        None => (inner, None),
                    };
                    let trimmed = target_part.trim();
                    if !is_external_or_special_target(trimmed) {
                        let (path_part, _) = split_target_suffix(trimmed);
                        let path_part = path_part.trim();
                        if !path_part.is_empty() {
                            out.push(ExtractedLink {
                                kind: ExtractedLinkKind::Wikilink,
                                raw_syntax: line[i..i + 2 + rel_close + 2].to_owned(),
                                target_path: path_part.to_owned(),
                                label: alias_part
                                    .map(str::trim)
                                    .filter(|s| !s.is_empty())
                                    .map(ToOwned::to_owned),
                            });
                        }
                    }
                    i += 2 + rel_close + 2;
                    continue;
                }
            }
        }

        // Skip image embeds `![alt](target)` completely.
        let is_image = i + 1 < bytes.len() && bytes[i] == b'!' && bytes[i + 1] == b'[';
        if is_image || bytes[i] == b'[' {
            let bracket_start = if is_image { i + 1 } else { i };
            if let Some(close_bracket) = find_matching_bracket(line, bracket_start)
                && close_bracket + 1 < bytes.len()
                && bytes[close_bracket + 1] == b'('
                && let Some(close_paren) = find_matching_paren(line, close_bracket + 1)
            {
                if !is_image {
                    let label = &line[bracket_start + 1..close_bracket];
                    let raw_target = &line[close_bracket + 2..close_paren];
                    let (dest_part, _) = split_destination_and_title(raw_target);
                    let trimmed = dest_part.trim();
                    let inner = trimmed
                        .strip_prefix('<')
                        .and_then(|s| s.strip_suffix('>'))
                        .unwrap_or(trimmed);
                    if !is_external_or_special_target(inner) {
                        let (path_part, _) = split_target_suffix(inner);
                        let path_part = path_part.trim();
                        if !path_part.is_empty() {
                            out.push(ExtractedLink {
                                kind: ExtractedLinkKind::Markdown,
                                raw_syntax: line[i..=close_paren].to_owned(),
                                target_path: path_part.to_owned(),
                                label: Some(label.trim())
                                    .filter(|s| !s.is_empty())
                                    .map(ToOwned::to_owned),
                            });
                        }
                    }
                }
                i = close_paren + 1;
                continue;
            }
            if include_bare_file_links
                && !is_image
                && let Some(close) = find_matching_bracket(line, bracket_start)
            {
                let target = &line[bracket_start + 1..close];
                if is_bare_file_link(target, bytes.get(close + 1))
                    && !is_external_or_special_target(target)
                {
                    out.push(ExtractedLink {
                        kind: ExtractedLinkKind::Markdown,
                        raw_syntax: line[i..=close].to_owned(),
                        target_path: target.to_owned(),
                        label: None,
                    });
                    i = close + 1;
                    continue;
                }
            }
        }

        let ch = line[i..].chars().next().unwrap();
        i += ch.len_utf8();
    }
}

/// Extracts all internal wikilinks (`[[target]]`, `[[target|alias]]`) and Markdown links
/// (`[label](target)`) from the body of `markdown`, skipping YAML frontmatter, fenced code
/// blocks, inline code spans, image embeds (`![...]`), external URI schemes, and `#fragment`-only
/// links.
pub fn extract_internal_links(markdown: &str) -> Vec<ExtractedLink> {
    let (_, body) = split_verbatim_frontmatter(markdown);
    let mut out = Vec::new();
    let mut open_fence = None;
    for line in body.lines() {
        if !inside_fenced_code(line, &mut open_fence) {
            extract_internal_links_in_line(line, &mut out, false);
        }
    }
    out
}

pub(crate) fn note_reference_targets(markdown: &str) -> Vec<String> {
    let (_, body) = split_verbatim_frontmatter(markdown);
    let mut open_fence = None;
    let mut paragraph = String::new();
    let mut targets = Vec::new();
    for line in body.lines().chain(std::iter::once("")) {
        if inside_fenced_code(line, &mut open_fence) || line.trim().is_empty() {
            if !paragraph.is_empty() {
                targets.extend(paragraph_link_targets(&paragraph));
                paragraph.clear();
            }
        } else {
            // Container markers are not part of a continued Markdown link destination.
            paragraph.push_str(line.trim_start_matches(|c: char| c.is_whitespace() || c == '>'));
            paragraph.push('\n');
        }
    }
    targets
}

fn paragraph_link_targets(paragraph: &str) -> Vec<String> {
    let mut single_line_links = Vec::new();
    for line in paragraph.lines() {
        extract_internal_links_in_line(line, &mut single_line_links, true);
    }
    let mut targets = reference_link_targets(paragraph);
    if paragraph.lines().nth(1).is_some() && paragraph.contains("](") {
        // Read continued destinations without letting backticks in separate blocks
        // hide any references recognized by the line scanner.
        let mut flattened_links = Vec::new();
        extract_internal_links_in_line(&paragraph.replace('\n', " "), &mut flattened_links, true);
        let mut seen = std::collections::HashMap::new();
        for link in &single_line_links {
            *seen.entry(link.raw_syntax.as_str()).or_insert(0_u32) += 1;
        }
        for link in flattened_links {
            if let Some(count) = seen
                .get_mut(link.raw_syntax.as_str())
                .filter(|count| **count > 0)
            {
                *count -= 1;
            } else {
                targets.push(link.target_path);
            }
        }
    }
    targets.extend(single_line_links.into_iter().map(|link| link.target_path));
    targets
}

/// Include reference definitions when deciding whether it is safe to delete a target.
fn reference_link_targets(paragraph: &str) -> Vec<String> {
    let mut lines = paragraph.lines().peekable();
    let mut targets = Vec::new();
    while let Some(line) = lines.next() {
        if !line.starts_with('[') {
            continue;
        }
        let Some(end) = find_matching_bracket(line, 0) else {
            continue;
        };
        let Some(raw) = line[end + 1..].strip_prefix(':') else {
            continue;
        };
        let raw = if raw.trim().is_empty() {
            lines.peek().copied().unwrap_or_default()
        } else {
            raw
        };
        let (destination, _) = split_destination_and_title(raw.trim());
        let target = destination
            .trim()
            .trim_start_matches('<')
            .trim_end_matches('>');
        if !is_external_or_special_target(target) && !target.is_empty() {
            targets.push(target.to_owned());
        }
    }
    targets
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ReferencedAsset {
    pub label: String,
    pub target: String,
    pub markdown: String,
    pub asset_path: AssetPath,
    pub kind: AttachmentKind,
    pub is_embed: bool,
}

/// Returns all workspace assets referenced in the Markdown body of `markdown`
/// (via either `![label](target)` or `[label](target)`), skipping YAML
/// frontmatter, fenced code blocks, inline code spans, and external URLs.
pub fn referenced_assets_in_body(
    markdown: &str,
    from_source: &WorkspacePath,
    resolver: &PathResolver,
    live_assets: &HashMap<String, AssetPath>,
) -> Vec<ReferencedAsset> {
    let (_, body) = split_verbatim_frontmatter(markdown);
    let mut refs = Vec::new();
    let mut open_fence: Option<(u8, usize)> = None;
    for raw_line in body.lines() {
        let line = raw_line.trim_end_matches('\r');
        if inside_fenced_code(line, &mut open_fence) {
            continue;
        }
        collect_asset_refs_in_line(line, from_source, resolver, live_assets, &mut refs);
    }
    refs
}

/// Returns the comparison keys of all live workspace assets referenced in the Markdown
/// body of `markdown` (via either `![label](target)` or `[label](target)`), skipping
/// YAML frontmatter, fenced code blocks, and inline code spans.
pub fn referenced_asset_keys_in_body(
    markdown: &str,
    from_source: &WorkspacePath,
    resolver: &PathResolver,
    live_assets: &HashMap<String, AssetPath>,
) -> HashSet<String> {
    referenced_assets_in_body(markdown, from_source, resolver, live_assets)
        .into_iter()
        .map(|asset| asset.asset_path.comparison_key())
        .collect()
}

fn collect_asset_refs_in_line(
    line: &str,
    from_source: &WorkspacePath,
    resolver: &PathResolver,
    live_assets: &HashMap<String, AssetPath>,
    out: &mut Vec<ReferencedAsset>,
) {
    let bytes = line.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        // Respect backslash escapes so `\![Not](a.m4a)`, `\``, or `\—` advances on a UTF-8 char boundary.
        if bytes[i] == b'\\' && i + 1 < bytes.len() {
            if let Some(ch) = line[i + 1..].chars().next() {
                i += 1 + ch.len_utf8();
            } else {
                i += 1;
            }
            continue;
        }
        if bytes[i] == b'`' {
            let mut ticks = 0;
            while i < bytes.len() && bytes[i] == b'`' {
                ticks += 1;
                i += 1;
            }
            let mut j = i;
            let mut found = None;
            while j < bytes.len() {
                if bytes[j] == b'`' {
                    let mut close_ticks = 0;
                    while j < bytes.len() && bytes[j] == b'`' {
                        close_ticks += 1;
                        j += 1;
                    }
                    if close_ticks == ticks {
                        found = Some(j);
                        break;
                    }
                } else {
                    j += 1;
                }
            }
            if let Some(end) = found {
                i = end;
            }
            continue;
        }
        let is_image = i + 1 < bytes.len() && bytes[i] == b'!' && bytes[i + 1] == b'[';
        if is_image || bytes[i] == b'[' {
            let bracket_start = if is_image { i + 1 } else { i };
            if let Some(close_bracket) = find_matching_bracket(line, bracket_start)
                && close_bracket + 1 < bytes.len()
                && bytes[close_bracket + 1] == b'('
                && let Some(close_paren) = find_matching_paren(line, close_bracket + 1)
            {
                let label = &line[bracket_start + 1..close_bracket];
                if label.contains('[') {
                    collect_asset_refs_in_line(label, from_source, resolver, live_assets, out);
                }
                let raw_target = &line[close_bracket + 2..close_paren];
                let (dest_part, _) = split_destination_and_title(raw_target);
                let trimmed = dest_part.trim();
                let inner = trimmed
                    .strip_prefix('<')
                    .and_then(|s| s.strip_suffix('>'))
                    .unwrap_or(trimmed);
                let (path_part, _) = split_target_suffix(inner);
                if !path_part.is_empty() && !is_external_or_special_target(path_part) {
                    let resolved = if is_image {
                        if path_part.ends_with('/') {
                            None
                        } else {
                            resolver
                                .resolve_embed_asset(path_part, from_source, live_assets)
                                .filter(|path| {
                                    live_assets.contains_key(&path.comparison_key())
                                        || !matches!(
                                            resolver.resolve_workspace_link(
                                                path_part,
                                                Some(from_source),
                                                live_assets,
                                            ),
                                            Some(WorkspaceLinkTarget::Note(resolved_note))
                                                if resolver
                                                    .resolve_existing(
                                                        &resolver.logical_for_storage(&resolved_note),
                                                    )
                                                    .as_ref()
                                                    .is_some_and(|existing| {
                                                        existing.comparison_key()
                                                            == resolved_note.comparison_key()
                                                    })
                                                    || !has_non_markdown_extension(path_part)
                                        )
                                })
                                .map(|path| (path.kind(), path))
                        }
                    } else if let Some(WorkspaceLinkTarget::Attachment { kind, path }) =
                        resolver.resolve_workspace_link(path_part, Some(from_source), live_assets)
                    {
                        Some((kind, path))
                    } else {
                        None
                    };
                    if let Some((kind, asset_path)) = resolved {
                        out.push(ReferencedAsset {
                            label: label.to_owned(),
                            target: path_part.to_owned(),
                            markdown: line[i..=close_paren].to_owned(),
                            asset_path,
                            kind,
                            is_embed: is_image,
                        });
                    }
                }
                i = close_paren + 1;
                continue;
            }
        }
        let ch = line[i..].chars().next().unwrap();
        i += ch.len_utf8();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn wp(s: &str) -> WorkspacePath {
        WorkspacePath::parse(s).unwrap()
    }

    #[test]
    fn locates_standalone_images_outside_fences() {
        let path = "../assets/photo.png";
        let image = format!("![Label]({path})");
        let text = format!("# Item\n\n```markdown\n{image}\n```\n");
        assert_eq!(image_insertion_offset(&text, path), Some(text.len()));
        let open_fence = format!("# Item\n\n```markdown\n{image}\n");
        assert_eq!(
            image_insertion_offset(&open_fence, path),
            open_fence.find("```")
        );
        assert_eq!(
            image_insertion_offset(&format!("{text}\n{image}\n"), path),
            None
        );
    }

    #[test]
    fn rewrites_markdown_wikilink_and_bare_links_across_directories() {
        let src = wp("projects/spiti/work/item-2.md");
        let dst = wp("projects/spiti/ideas/templates.md");
        let work = wp("projects/spiti/work/index.md");
        let other = wp("projects/spiti/notes.md");

        let pre = PathResolver::new([&src, &work, &other]);
        let post = PathResolver::new([&dst, &work, &other]);
        let mut moved = HashMap::new();
        moved.insert(src.comparison_key(), dst.clone());

        let md = "---\nlink: item-2.md\n---\n# Work\n\n- [Templates](item-2.md)\n- [Templates#sec](item-2.md#sec)\n- [[item-2|T]]\n- [item-2.md]\n- `code [Templates](item-2.md)`\n```md\n[Templates](item-2.md)\n```\n";
        let empty_assets = HashMap::new();
        let got = rewrite_links_for_move(
            md,
            &work,
            &work,
            &moved,
            &empty_assets,
            &empty_assets,
            &pre,
            &post,
        );
        assert!(got.starts_with("---\nlink: item-2.md\n---\n"));
        assert!(got.contains("- [Templates](../ideas/templates.md)\n"));
        assert!(got.contains("- [Templates#sec](../ideas/templates.md#sec)\n"));
        assert!(got.contains("- [[../ideas/templates|T]]\n"));
        assert!(got.contains("- [../ideas/templates.md]\n"));
        assert!(got.contains("- `code [Templates](item-2.md)`\n"));
        assert!(got.contains("```md\n[Templates](item-2.md)\n```\n"));
    }

    #[test]
    fn rewrites_relative_asset_and_sibling_links_inside_moved_note() {
        let src = wp("projects/spiti/work/item-2.md");
        let dst = wp("projects/spiti/ideas/sub/templates.md");
        let sibling = wp("projects/spiti/work/other.md");

        let pre = PathResolver::new([&src, &sibling]);
        let post = PathResolver::new([&dst, &sibling]);
        let mut moved = HashMap::new();
        moved.insert(src.comparison_key(), dst.clone());

        let md = "# Templates\n\n![shot](img.png)\nSee [other](other.md) and [site](https://example.com).\n";
        let empty_assets = HashMap::new();
        let got = rewrite_links_for_move(
            md,
            &src,
            &dst,
            &moved,
            &empty_assets,
            &empty_assets,
            &pre,
            &post,
        );
        assert!(got.contains("![shot](../../work/img.png)\n"));
        assert!(
            got.contains("See [other](../../work/other.md) and [site](https://example.com).\n")
        );
    }

    #[test]
    fn rewrites_root_relative_logical_links() {
        let src = wp("projects/spiti/work/item-2.md");
        let dst = wp("projects/spiti/ideas/templates.md");
        let other = wp("inbox/note.md");

        let pre = PathResolver::new([&src, &other]);
        let post = PathResolver::new([&dst, &other]);
        let mut moved = HashMap::new();
        moved.insert(src.comparison_key(), dst.clone());

        let md = "See [t](/projects/spiti/work/item-2) and [[/projects/spiti/work/item-2]].\n";
        let empty_assets = HashMap::new();
        let got = rewrite_links_for_move(
            md,
            &other,
            &other,
            &moved,
            &empty_assets,
            &empty_assets,
            &pre,
            &post,
        );
        assert_eq!(
            got,
            "See [t](/projects/spiti/ideas/templates) and [[/projects/spiti/ideas/templates]].\n"
        );
    }

    #[test]
    fn handles_dotted_note_names_parens_titles_nested_images_inline_triple_ticks_and_ref_defs() {
        let dotted = wp("projects/v1.0.md");
        let dotted_dst = wp("archive/v1.0.md");
        let paren_note = wp("projects/notes (2026).md");
        let paren_dst = wp("archive/notes (2026).md");
        let coexisting_flat = wp("projects/spiti.md");
        let coexisting_index = wp("projects/spiti/index.md");
        let index = wp("projects/index.md");
        let index_dst = wp("inbox/index.md");

        let pre = PathResolver::new([
            &dotted,
            &paren_note,
            &coexisting_flat,
            &coexisting_index,
            &index,
        ]);
        let post = PathResolver::new([
            &dotted_dst,
            &paren_dst,
            &coexisting_flat,
            &coexisting_index,
            &index_dst,
        ]);
        let mut moved = HashMap::new();
        moved.insert(dotted.comparison_key(), dotted_dst.clone());
        moved.insert(paren_note.comparison_key(), paren_dst.clone());
        moved.insert(index.comparison_key(), index_dst.clone());

        let md = concat!(
            "```foo``` and [Release](v1.0) and [Root](/projects/v1.0)\n",
            "Paren: [N](notes (2026).md \"2026 Notes\")\n",
            "Nested: [![img](pic.png)](v1.0)\n",
            "Coexisting: [Index](spiti/index)\n",
            "[v1.0.md]: https://example.com\n",
        );
        let empty_assets = HashMap::new();
        let got = rewrite_links_for_move(
            md,
            &index,
            &index_dst,
            &moved,
            &empty_assets,
            &empty_assets,
            &pre,
            &post,
        );
        assert!(
            got.contains("```foo``` and [Release](../archive/v1.0) and [Root](/archive/v1.0)\n"),
            "dotted note or triple-backtick inline code failed: {got}"
        );
        assert!(
            got.contains("Paren: [N](<../archive/notes (2026).md> \"2026 Notes\")\n"),
            "parens or title failed: {got}"
        );
        assert!(
            got.contains("Nested: [![img](../projects/pic.png)](../archive/v1.0)\n"),
            "nested linked image failed: {got}"
        );
        assert!(
            got.contains("Coexisting: [Index](../projects/spiti/index)\n"),
            "coexisting nested note hijacked: {got}"
        );
        assert!(
            got.contains("[v1.0.md]: https://example.com\n"),
            "reference link definition corrupted: {got}"
        );
    }

    #[test]
    fn referenced_assets_skips_frontmatter_fences_inline_code_and_external_urls() {
        let note = wp("notes/daily.md");
        let resolver = PathResolver::new([&note]);
        let audio = AssetPath::parse("notes/voice memo (1).m4a").unwrap();
        let pdf = AssetPath::parse("notes/transcript.pdf").unwrap();
        let mut live_assets = HashMap::new();
        live_assets.insert(audio.comparison_key(), audio.clone());
        live_assets.insert(pdf.comparison_key(), pdf.clone());

        let md = concat!(
            "---\n",
            "cover: ![Frontmatter](notes/ignored.png)\n",
            "---\n",
            "# Daily\n",
            "![Remote](https://example.com/remote.m4a)\n",
            "`![Inline](notes/inline.m4a)`\n",
            "```md\n",
            "![Fenced](notes/fenced.m4a)\n",
            "```\n",
            "~~~\n",
            "![Tilde](notes/tilde.m4a)\n",
            "~~~\n",
            "![Voice memo](<voice memo (1).m4a>)\n",
            "[Transcript](transcript.pdf)\n",
        );

        let refs = referenced_assets_in_body(md, &note, &resolver, &live_assets);
        assert_eq!(
            refs,
            vec![
                ReferencedAsset {
                    label: "Voice memo".to_owned(),
                    target: "voice memo (1).m4a".to_owned(),
                    markdown: "![Voice memo](<voice memo (1).m4a>)".to_owned(),
                    asset_path: audio.clone(),
                    kind: AttachmentKind::Audio,
                    is_embed: true,
                },
                ReferencedAsset {
                    label: "Transcript".to_owned(),
                    target: "transcript.pdf".to_owned(),
                    markdown: "[Transcript](transcript.pdf)".to_owned(),
                    asset_path: pdf.clone(),
                    kind: AttachmentKind::File,
                    is_embed: false,
                },
            ]
        );
        let keys = referenced_asset_keys_in_body(md, &note, &resolver, &live_assets);
        assert_eq!(
            keys,
            HashSet::from([audio.comparison_key(), pdf.comparison_key()])
        );
    }

    #[test]
    fn referenced_assets_collects_linked_images_and_nested_brackets() {
        let note = wp("notes/daily.md");
        let resolver = PathResolver::new([&note]);
        let img = AssetPath::parse("notes/img.png").unwrap();
        let pdf = AssetPath::parse("notes/transcript.pdf").unwrap();
        let mut live_assets = HashMap::new();
        live_assets.insert(img.comparison_key(), img.clone());
        live_assets.insert(pdf.comparison_key(), pdf.clone());

        let md = concat!(
            "[![alt](img.png)](https://example.com)\n",
            "[![alt](img.png)](transcript.pdf)\n",
        );

        let refs = referenced_assets_in_body(md, &note, &resolver, &live_assets);
        assert_eq!(
            refs,
            vec![
                ReferencedAsset {
                    label: "alt".to_owned(),
                    target: "img.png".to_owned(),
                    markdown: "![alt](img.png)".to_owned(),
                    asset_path: img.clone(),
                    kind: AttachmentKind::Image,
                    is_embed: true,
                },
                ReferencedAsset {
                    label: "alt".to_owned(),
                    target: "img.png".to_owned(),
                    markdown: "![alt](img.png)".to_owned(),
                    asset_path: img,
                    kind: AttachmentKind::Image,
                    is_embed: true,
                },
                ReferencedAsset {
                    label: "![alt](img.png)".to_owned(),
                    target: "transcript.pdf".to_owned(),
                    markdown: "[![alt](img.png)](transcript.pdf)".to_owned(),
                    asset_path: pdf,
                    kind: AttachmentKind::File,
                    is_embed: false,
                },
            ]
        );
    }

    #[test]
    fn referenced_assets_respects_backslash_escapes() {
        let note = wp("notes/daily.md");
        let resolver = PathResolver::new([&note]);
        let audio = AssetPath::parse("notes/a.m4a").unwrap();
        let mut live_assets = HashMap::new();
        live_assets.insert(audio.comparison_key(), audio.clone());

        let md = concat!(
            "\\![Not](missing.m4a)\n",
            "\\[Not](a.m4a)\n",
            "!\\[Not](a.m4a)\n",
            "\\` ![Real](a.m4a)\n",
        );

        let refs = referenced_assets_in_body(md, &note, &resolver, &live_assets);
        assert_eq!(
            refs,
            vec![ReferencedAsset {
                label: "Real".to_owned(),
                target: "a.m4a".to_owned(),
                markdown: "![Real](a.m4a)".to_owned(),
                asset_path: audio,
                kind: AttachmentKind::Audio,
                is_embed: true,
            }]
        );
    }

    #[test]
    fn referenced_assets_skips_protocol_relative_trailing_slash_and_note_embeds() {
        let note = wp("notes/daily.md");
        let existing_note = wp("notes/existing.md");
        let dotted_note = wp("notes/v1.0.md");
        let resolver = PathResolver::new([&note, &existing_note, &dotted_note]);
        let live_extensionless = AssetPath::parse("notes/LICENSE").unwrap();
        let mut live_assets = HashMap::new();
        live_assets.insert(
            live_extensionless.comparison_key(),
            live_extensionless.clone(),
        );

        let md = concat!(
            "![CDN](//cdn.example.com/a.png)\n",
            "![Folder](assets/)\n",
            "![Existing](existing)\n",
            "![Dotted](v1.0)\n",
            "![MissingNote](no-such-note)\n",
            "![Unsynced](voice/memo.m4a)\n",
            "![License](LICENSE)\n",
        );

        let refs = referenced_assets_in_body(md, &note, &resolver, &live_assets);
        assert_eq!(
            refs,
            vec![
                ReferencedAsset {
                    label: "Unsynced".to_owned(),
                    target: "voice/memo.m4a".to_owned(),
                    markdown: "![Unsynced](voice/memo.m4a)".to_owned(),
                    asset_path: AssetPath::parse("notes/voice/memo.m4a").unwrap(),
                    kind: AttachmentKind::Audio,
                    is_embed: true,
                },
                ReferencedAsset {
                    label: "License".to_owned(),
                    target: "LICENSE".to_owned(),
                    markdown: "![License](LICENSE)".to_owned(),
                    asset_path: live_extensionless,
                    kind: AttachmentKind::File,
                    is_embed: true,
                },
            ]
        );
    }

    #[test]
    fn rewrite_preserves_wikilink_embeds_verbatim() {
        let old_src = wp("notes/a.md");
        let new_src = wp("notes/a.md");
        let old_target = wp("notes/b.md");
        let new_target = wp("archive/b.md");
        let moved = HashMap::from([(old_target.comparison_key(), new_target.clone())]);
        let pre = PathResolver::new(&[old_src.clone(), old_target.clone()]);
        let post = PathResolver::new(&[new_src.clone(), new_target.clone()]);
        let moved_assets = HashMap::new();
        let live_assets = HashMap::new();

        let body = "Before ![[photo.png]] and [[b]] after";
        let rewritten = rewrite_links_for_move(
            body,
            &old_src,
            &new_src,
            &moved,
            &moved_assets,
            &live_assets,
            &pre,
            &post,
        );
        assert_eq!(
            rewritten,
            "Before ![[photo.png]] and [[../archive/b]] after"
        );
    }
}
