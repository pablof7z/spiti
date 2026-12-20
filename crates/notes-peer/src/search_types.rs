//! The shared Type criterion vocabulary for search planners.

use crate::markdown::DocumentKind;

#[derive(Clone, Copy, uniffi::Enum)]
pub enum QueryTypeOperand {
    Todo,
    Calendar,
    Document { kind: DocumentKind },
    Custom,
}

const ITEM_QUERY_ALIASES: &[(&str, QueryTypeOperand)] = &[
    ("todo", QueryTypeOperand::Todo),
    ("todos", QueryTypeOperand::Todo),
    ("calendar", QueryTypeOperand::Calendar),
    ("event", QueryTypeOperand::Calendar),
    ("events", QueryTypeOperand::Calendar),
];

pub(crate) fn query_type_operand(value: &str) -> QueryTypeOperand {
    let normalized = value.trim().to_ascii_lowercase();
    let token = normalized.strip_suffix('s').unwrap_or(&normalized);
    if let Some(kind) = DocumentKind::from_token(token) {
        return QueryTypeOperand::Document { kind };
    }
    ITEM_QUERY_ALIASES
        .iter()
        .find_map(|&(alias, operand)| (normalized == alias).then_some(operand))
        .unwrap_or(QueryTypeOperand::Custom)
}

#[uniffi::export]
pub fn classify_query_type(value: String) -> QueryTypeOperand {
    query_type_operand(&value)
}
