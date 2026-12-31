//! SQLite WAL candidate prefilter over `search_catalog`, `search_note`, `search_tag`,
//! `search_property`, and `search_path_prefix` (zero `LoroDoc` decodes).

use std::collections::HashSet;

use rusqlite::{Connection, params};

use crate::{
    logical_path::LogicalPath,
    markdown::DocumentKind,
    property_schema::normalize_property_key_str,
    search_types::{QueryTypeOperand, query_type_operand},
    view_engine::filter::{FilterField, FilterGroup, FilterMatchMode, FilterNode, FilterOperator},
};

pub fn normalized_path_prefix_query(raw: &str) -> String {
    let trimmed = raw.trim().trim_matches('/');
    if trimmed.is_empty() {
        return String::new();
    }
    let without_md = trimmed
        .strip_suffix(".md")
        .or_else(|| trimmed.strip_suffix(".MD"))
        .unwrap_or(trimmed)
        .trim_matches('/');
    if without_md.is_empty() {
        return String::new();
    }
    let with_slash = format!("/{without_md}");
    let key = LogicalPath::parse_identity(&with_slash)
        .map(|lp| lp.comparison_key())
        .unwrap_or_else(|_| crate::logical_path::path_comparison_key(&with_slash));
    if key == "/" { String::new() } else { key }
}

/// Returns `Some(candidate_rooms)` when selective SQLite pushdown narrowed the candidate set,
/// or `None` when the evaluator should scan all active catalog rooms.
/// Never prunes predicates referencing keys in `live_property_keys`.
pub fn plan_candidate_rooms(
    db: &Connection,
    group: &FilterGroup,
    is_todos_view: bool,
    live_property_keys: &HashSet<String>,
) -> Option<HashSet<String>> {
    if is_todos_view {
        // Todo pages can inherit properties/tags/mentions from linked checklist target notes,
        // so we restrict to pages that actually have at least one checklist item.
        return query_rooms_with_todo(db);
    }
    plan_group(db, group, live_property_keys)
}

fn query_rooms_with_todo(db: &Connection) -> Option<HashSet<String>> {
    let mut stmt = db
        .prepare_cached("SELECT room FROM search_note WHERE has_todo = 1")
        .ok()?;
    let rows = stmt.query_map([], |row| row.get::<_, String>(0)).ok()?;
    let mut out = HashSet::new();
    for r in rows {
        if let Ok(room) = r {
            out.insert(room);
        }
    }
    Some(out)
}

fn plan_group(
    db: &Connection,
    group: &FilterGroup,
    live_property_keys: &HashSet<String>,
) -> Option<HashSet<String>> {
    if group.children.is_empty() {
        return None;
    }
    match group.match_mode {
        FilterMatchMode::All => {
            let mut acc: Option<HashSet<String>> = None;
            for child in &group.children {
                if let Some(sub) = plan_node(db, child, live_property_keys) {
                    acc = match acc {
                        None => Some(sub),
                        Some(mut current) => {
                            current.retain(|room| sub.contains(room));
                            Some(current)
                        }
                    };
                    if acc.as_ref().is_some_and(HashSet::is_empty) {
                        return acc;
                    }
                }
            }
            acc
        }
        FilterMatchMode::Any => {
            let mut acc = HashSet::new();
            for child in &group.children {
                let sub = plan_node(db, child, live_property_keys)?;
                acc.extend(sub);
            }
            Some(acc)
        }
    }
}

fn plan_node(
    db: &Connection,
    node: &FilterNode,
    live_property_keys: &HashSet<String>,
) -> Option<HashSet<String>> {
    match node {
        FilterNode::Group(g) => plan_group(db, g, live_property_keys),
        FilterNode::Rule(rule) => match &rule.field {
            FilterField::Tags => match rule.op {
                FilterOperator::Equals | FilterOperator::InList => {
                    let tags: Vec<String> = rule
                        .value
                        .list_values()
                        .into_iter()
                        .map(|t| {
                            t.trim_matches(|c: char| c == '#' || c.is_whitespace())
                                .to_lowercase()
                        })
                        .filter(|t| !t.is_empty())
                        .collect();
                    if tags.is_empty() {
                        return None;
                    }
                    query_rooms_by_tags(db, &tags)
                }
                FilterOperator::Exists => query_rooms_with_any_tag(db),
                _ => None,
            },
            FilterField::Path => match rule.op {
                FilterOperator::StartsWith | FilterOperator::Equals | FilterOperator::InList => {
                    let prefixes: Vec<String> = rule
                        .value
                        .trimmed_list_values()
                        .into_iter()
                        .map(normalized_path_prefix_query)
                        .collect();
                    if prefixes.is_empty() || prefixes.iter().any(String::is_empty) {
                        return None;
                    }
                    query_rooms_by_path_prefixes(db, &prefixes)
                }
                _ => None,
            },
            FilterField::Type => match rule.op {
                FilterOperator::Equals | FilterOperator::InList => {
                    let operands: Vec<QueryTypeOperand> = rule
                        .value
                        .trimmed_list_values()
                        .into_iter()
                        .map(query_type_operand)
                        .collect();
                    if operands.is_empty() {
                        return None;
                    }
                    // Only push down when every operand is a simple SQLite-indexed kind or todo.
                    let mut out = HashSet::new();
                    for op in operands {
                        match op {
                            QueryTypeOperand::Todo => {
                                out.extend(query_rooms_with_todo(db)?);
                            }
                            QueryTypeOperand::Document { kind } => {
                                out.extend(query_rooms_by_document_kind(db, kind)?);
                            }
                            QueryTypeOperand::Calendar | QueryTypeOperand::Custom => {
                                return None;
                            }
                        }
                    }
                    Some(out)
                }
                _ => None,
            },
            FilterField::Property(key) => {
                let norm_key = normalize_property_key_str(key);
                if norm_key.is_empty()
                    || live_property_keys.contains(&norm_key)
                    || crate::property_schema::is_observed_metadata_key(&norm_key)
                {
                    return None;
                }
                match rule.op {
                    FilterOperator::Exists => query_rooms_with_property_key(db, &norm_key),
                    _ => None,
                }
            }
            _ => None,
        },
    }
}

fn query_rooms_by_tags(db: &Connection, tags: &[String]) -> Option<HashSet<String>> {
    let mut stmt = db
        .prepare_cached("SELECT room FROM search_tag WHERE tag_lower = ?1")
        .ok()?;
    let mut out = HashSet::new();
    for tag in tags {
        let rows = stmt
            .query_map(params![tag], |row| row.get::<_, String>(0))
            .ok()?;
        for r in rows {
            if let Ok(room) = r {
                out.insert(room);
            }
        }
    }
    Some(out)
}

fn query_rooms_with_any_tag(db: &Connection) -> Option<HashSet<String>> {
    let mut stmt = db
        .prepare_cached("SELECT DISTINCT room FROM search_tag")
        .ok()?;
    let rows = stmt.query_map([], |row| row.get::<_, String>(0)).ok()?;
    let mut out = HashSet::new();
    for r in rows {
        if let Ok(room) = r {
            out.insert(room);
        }
    }
    Some(out)
}

fn query_rooms_by_path_prefixes(db: &Connection, prefixes: &[String]) -> Option<HashSet<String>> {
    let mut stmt = db
        .prepare_cached("SELECT room FROM search_path_prefix WHERE prefix_lower = ?1")
        .ok()?;
    let mut out = HashSet::new();
    for prefix in prefixes {
        let rows = stmt
            .query_map(params![prefix], |row| row.get::<_, String>(0))
            .ok()?;
        for r in rows {
            if let Ok(room) = r {
                out.insert(room);
            }
        }
    }
    // Also include notes whose logical path itself equals the prefix (companion_dir matches prefix_lower,
    // which is already indexed in search_path_prefix, so this is complete for companion dirs).
    Some(out)
}

fn query_rooms_by_document_kind(db: &Connection, kind: DocumentKind) -> Option<HashSet<String>> {
    let mut out = HashSet::new();
    if kind == DocumentKind::Note {
        let mut stmt = db
            .prepare_cached(
                "SELECT room FROM search_note WHERE document_kind IN ('note', 'uncertain')",
            )
            .ok()?;
        let rows = stmt.query_map([], |row| row.get::<_, String>(0)).ok()?;
        for r in rows {
            if let Ok(room) = r {
                out.insert(room);
            }
        }
    } else {
        let mut stmt = db
            .prepare_cached("SELECT room FROM search_note WHERE document_kind = ?1")
            .ok()?;
        let rows = stmt
            .query_map(params![kind.as_str()], |row| row.get::<_, String>(0))
            .ok()?;
        for r in rows {
            if let Ok(room) = r {
                out.insert(room);
            }
        }
    }
    Some(out)
}

fn query_rooms_with_property_key(db: &Connection, key_lower: &str) -> Option<HashSet<String>> {
    let mut stmt = db
        .prepare_cached("SELECT DISTINCT room FROM search_property WHERE key_lower = ?1")
        .ok()?;
    let rows = stmt
        .query_map(params![key_lower], |row| row.get::<_, String>(0))
        .ok()?;
    let mut out = HashSet::new();
    for r in rows {
        if let Ok(room) = r {
            out.insert(room);
        }
    }
    Some(out)
}
