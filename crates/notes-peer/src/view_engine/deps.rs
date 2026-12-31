//! Live-property and presence dependency extraction for scoped UI invalidation.

use std::collections::BTreeSet;

use crate::{
    logical_path::path_comparison_key,
    property_schema::normalize_property_key_str,
    view_engine::{
        filter::{
            FilterField, FilterGroup, FilterMatchMode, FilterNode, FilterOperator, FilterValue,
        },
        schema::{ViewDocument, ViewPresentation},
        sort::SortKey,
    },
};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ViewLiveDependency {
    pub referenced_property_keys: Vec<String>,
    pub depends_on_presence_info: bool,
    pub path_scope_prefixes: Option<Vec<String>>,
}

pub fn extract_view_live_dependencies(view: &ViewDocument) -> ViewLiveDependency {
    let mut keys = BTreeSet::new();
    let mut depends_on_presence = false;

    fn visit_filter(
        group: &FilterGroup,
        keys: &mut BTreeSet<String>,
        depends_on_presence: &mut bool,
    ) {
        for node in &group.children {
            match node {
                FilterNode::Rule(rule) => match &rule.field {
                    FilterField::Property(key) => {
                        let norm = normalize_property_key_str(key);
                        if !norm.is_empty() {
                            keys.insert(norm);
                        }
                    }
                    FilterField::Presence | FilterField::LastPresence => {
                        *depends_on_presence = true;
                    }
                    _ => {}
                },
                FilterNode::Group(nested) => visit_filter(nested, keys, depends_on_presence),
            }
        }
    }

    visit_filter(&view.filter, &mut keys, &mut depends_on_presence);

    for clause in &view.sort.clauses {
        match &clause.key {
            SortKey::Property(key) => {
                let norm = normalize_property_key_str(key);
                if !norm.is_empty() {
                    keys.insert(norm);
                }
            }
            SortKey::LastPresence => {
                depends_on_presence = true;
            }
            _ => {}
        }
    }

    if view.view_as == ViewPresentation::Kanban {
        let config = view.effective_kanban_config();
        for column in &config.columns {
            visit_filter(&column.filter, &mut keys, &mut depends_on_presence);
            if let Some(child_key) = &column.child_property_key {
                let norm = normalize_property_key_str(child_key);
                if !norm.is_empty() {
                    keys.insert(norm);
                }
            }
        }
    }

    if let Some(row_props) = &view.row_properties {
        for raw in row_props {
            if raw == "status" {
                keys.insert("status".to_owned());
            } else if let Some(custom) = raw.strip_prefix("property:") {
                let norm = normalize_property_key_str(custom);
                if !norm.is_empty() {
                    keys.insert(norm);
                }
            }
        }
    }

    let path_scope_prefixes = if view.view_as == ViewPresentation::Todos {
        None
    } else {
        extract_path_scope_prefixes(&view.filter)
    };

    ViewLiveDependency {
        referenced_property_keys: keys.into_iter().collect(),
        depends_on_presence_info: depends_on_presence,
        path_scope_prefixes,
    }
}

fn extract_path_scope_prefixes(group: &FilterGroup) -> Option<Vec<String>> {
    if group.match_mode != FilterMatchMode::All {
        return None;
    }
    let mut narrowest: Option<Vec<String>> = None;
    for node in &group.children {
        let FilterNode::Rule(rule) = node else {
            continue;
        };
        if rule.field != FilterField::Path {
            continue;
        }
        if !matches!(
            rule.op,
            FilterOperator::StartsWith | FilterOperator::InList | FilterOperator::Equals
        ) {
            continue;
        }
        let raw_values: Vec<&str> = match &rule.value {
            FilterValue::Str(s) => vec![s.as_str()],
            FilterValue::StringList(list) => list.iter().map(String::as_str).collect(),
            FilterValue::BoundedPaths(b) => b.paths.iter().map(String::as_str).collect(),
            _ => continue,
        };
        if raw_values.is_empty() {
            continue;
        }
        let mut normalized = BTreeSet::new();
        let mut all_absolute = true;
        for raw in raw_values {
            let trimmed = raw.trim();
            if !trimmed.starts_with('/') {
                all_absolute = false;
                break;
            }
            let key = path_comparison_key(trimmed);
            if !key.is_empty() {
                normalized.insert(key);
            }
        }
        if all_absolute && !normalized.is_empty() {
            let unique: Vec<String> = normalized.into_iter().collect();
            if narrowest
                .as_ref()
                .is_none_or(|prev| unique.len() < prev.len())
            {
                narrowest = Some(unique);
            }
        }
    }
    narrowest
}
