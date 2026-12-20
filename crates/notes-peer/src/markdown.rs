use std::{
    collections::BTreeSet,
    fs::File,
    io::{Read, Write},
    path::{Path, PathBuf},
};

use anyhow::{Context, Result, bail, ensure};
use blake3::Hash;
use rustix::{
    fs::{self, Mode, OFlags, RenameFlags},
    io::Errno,
};
use serde_json::{Number, Value as JsonValue};
use unicode_normalization::UnicodeNormalization;
use uuid::Uuid;
use yaml_edit::{Document, ScalarType, YamlValue, anchor_resolution::DocumentResolvedExt};

use crate::{
    ignore_rules::IgnoreStack,
    property_schema::{
        FfiPropertyType, format_property_yaml_scalar_str, normalize_property_key_str,
    },
    workspace_path::{AssetPath, AttachmentKind, SETTINGS_FILE_NAME, SettingsPath, WorkspacePath},
};

pub(crate) const MAX_MARKDOWN_BYTES: usize = 8 * 1024 * 1024;

pub const SETTING_APPLY_IGNORE_RULES: &str = "apply-ignore-rules";

/// A Markdown header with its original source retained for lossless edits.
pub struct FrontmatterSource<'a> {
    original: &'a str,
    bom: &'a str,
    yaml: &'a str,
    prefix: &'a str,
    suffix: &'a str,
    body: &'a str,
    newline: &'a str,
    document: Document,
}

pub struct FrontmatterProperty {
    pub key: String,
    pub yaml: String,
    pub value: Option<FrontmatterScalar>,
    start_byte: usize,
    start_line: usize,
    start_column: usize,
    value_line: Option<usize>,
}

impl FrontmatterProperty {
    fn editable_scalar(&self) -> Option<String> {
        if self.value_line != Some(self.start_line) {
            return None;
        }
        match &self.value {
            Some(FrontmatterScalar::Text(value)) => Some(value.clone()),
            Some(FrontmatterScalar::Boolean(_)) | Some(FrontmatterScalar::Number(_)) => {
                Some(self.yaml.clone())
            }
            Some(FrontmatterScalar::Null) => Some(String::new()),
            None => None,
        }
    }
}

#[derive(uniffi::Enum)]
pub enum EditorFrontmatter {
    Absent,
    Opaque,
    Parsed {
        prefix: String,
        body: String,
        document_kind: DocumentKind,
        properties: Vec<EditorFrontmatterProperty>,
        layout: Option<EditorFrontmatterLayout>,
        description: Option<String>,
        short_description: Option<String>,
    },
}

#[derive(uniffi::Record)]
pub struct EditorFrontmatterLayout {
    pub opening: String,
    pub rows: Vec<EditorFrontmatterRow>,
    pub closing: String,
    pub trailing_blank_lines: String,
}

#[derive(uniffi::Record)]
pub struct EditorFrontmatterRow {
    pub source: String,
    pub property: Option<EditorFrontmatterProperty>,
}

#[derive(uniffi::Record)]
pub struct EditorFrontmatterProperty {
    pub key: String,
    pub value: Option<String>,
}

impl EditorFrontmatterLayout {
    fn with_replaced_row(
        mut self,
        replacing_key: Option<&str>,
        row: Option<&str>,
        body: &str,
    ) -> String {
        let index = replacing_key.and_then(|key| {
            self.rows.iter().position(|row| {
                row.property
                    .as_ref()
                    .is_some_and(|property| normalize_property_key_str(&property.key) == key)
            })
        });
        if let Some(text) = row {
            let newline = if self.opening.ends_with("\r\n") {
                "\r\n"
            } else {
                "\n"
            };
            let row = EditorFrontmatterRow {
                source: format!("{text}{newline}"),
                property: None,
            };
            if let Some(index) = index {
                self.rows[index] = row;
            } else {
                self.rows.push(row);
            }
        } else if let Some(index) = index {
            self.rows.remove(index);
        }
        if self.rows.is_empty() && frontmatter_opening_length(body).is_none() {
            let bom = if self.opening.starts_with('\u{feff}') {
                "\u{feff}"
            } else {
                ""
            };
            return format!("{bom}{body}");
        }
        let rows: String = self.rows.into_iter().map(|row| row.source).collect();
        let separator = if !self.closing.ends_with('\n')
            && self.trailing_blank_lines.is_empty()
            && !body.is_empty()
        {
            if self.opening.ends_with("\r\n") {
                "\r\n"
            } else {
                "\n"
            }
        } else {
            ""
        };
        format!(
            "{}{rows}{}{separator}{}{body}",
            self.opening, self.closing, self.trailing_blank_lines
        )
    }
}

pub enum FrontmatterScalar {
    Text(String),
    Boolean(bool),
    Number(Number),
    Null,
}

impl FrontmatterScalar {
    fn decode(raw: &str, decoded: String) -> Self {
        if raw.starts_with(['"', '\'']) {
            return Self::Text(decoded);
        }
        if raw.eq_ignore_ascii_case("null") || raw == "~" {
            return Self::Null;
        }
        if raw.eq_ignore_ascii_case("true") {
            return Self::Boolean(true);
        }
        if raw.eq_ignore_ascii_case("false") {
            return Self::Boolean(false);
        }
        // Keep ISO dates and leading-zero codes as text.
        if !raw.starts_with('0') || raw == "0" {
            if let Ok(value) = raw.parse::<i64>() {
                return Self::Number(value.into());
            }
            if raw.contains('.')
                && let Ok(value) = raw.parse::<f64>()
                && let Some(number) = Number::from_f64(value)
            {
                return Self::Number(number);
            }
        }
        Self::Text(decoded)
    }

    fn encoded(&self) -> Result<String> {
        match self {
            Self::Text(text) => format_property_yaml_scalar_str(text, FfiPropertyType::String)
                .context("frontmatter values must be single-line scalars (no newlines)"),
            Self::Boolean(value) => Ok(value.to_string()),
            Self::Number(value) => Ok(value.to_string()),
            Self::Null => bail!("null unsets a frontmatter property rather than writing null"),
        }
    }
}

fn format_key(key: &str) -> Result<&str> {
    let trimmed = key.trim();
    ensure!(
        is_valid_frontmatter_key_str(trimmed)
            && !trimmed.contains([':', '#', '"', '\''])
            && !trimmed.starts_with([
                '-', '?', '[', ']', '{', '}', ',', '*', '&', '!', '|', '>', '%', '@', '`'
            ]),
        "invalid frontmatter key {key:?}: must be a clean single-line YAML key"
    );
    Ok(trimmed)
}

#[uniffi::export]
pub fn is_valid_frontmatter_key(key: String) -> bool {
    is_valid_frontmatter_key_str(&key)
}

fn is_valid_frontmatter_key_str(key: &str) -> bool {
    !normalize_property_key_str(key).is_empty()
        && !key.contains([
            '\0', '\n', '\r', '\u{000b}', '\u{000c}', '\u{0085}', '\u{2028}', '\u{2029}',
        ])
}

impl<'a> FrontmatterSource<'a> {
    pub fn original(&self) -> &'a str {
        self.original
    }

    pub fn body(&self) -> &'a str {
        self.body
    }

    pub fn has_frontmatter(&self) -> bool {
        !self.prefix.is_empty()
    }

    fn semantic_properties(&self) -> Option<Vec<FrontmatterProperty>> {
        let properties = self.properties().ok()?;
        properties
            .iter()
            .all(|property| is_valid_frontmatter_key_str(&property.key))
            .then_some(properties)
    }

    fn editable_layout(
        &self,
        properties: &[FrontmatterProperty],
        closing: &str,
        trailing_blank_lines: &str,
    ) -> Option<EditorFrontmatterLayout> {
        if self
            .document
            .as_mapping()
            .is_some_and(|mapping| mapping.is_flow_style())
        {
            return None;
        }
        let mut previous_line = 0;
        for property in properties {
            if property.start_column != 1 || property.start_line <= previous_line {
                return None;
            }
            previous_line = property.start_line;
        }
        let mut rows = Vec::new();
        let mut cursor = 0;
        for (index, property) in properties.iter().enumerate() {
            let start = property.start_byte;
            if cursor < start {
                rows.push(EditorFrontmatterRow {
                    source: self.yaml[cursor..start].to_owned(),
                    property: None,
                });
            }
            let next = properties
                .get(index + 1)
                .map_or(self.yaml.len(), |property| property.start_byte);
            let source = &self.yaml[start..next];
            let block_scalar = property.yaml.starts_with(['|', '>']);
            let end = if block_scalar {
                source.len()
            } else {
                source
                    .split_inclusive('\n')
                    .scan(0, |offset, line| {
                        *offset += line.len();
                        Some((*offset, line))
                    })
                    .filter(|(_, line)| {
                        let text = line.trim();
                        !text.is_empty() && !text.starts_with('#')
                    })
                    .last()
                    .map_or(source.len(), |(end, _)| end)
            };
            rows.push(EditorFrontmatterRow {
                source: source[..end].to_owned(),
                property: Some(editor_property(property)),
            });
            cursor = start + end;
        }
        if cursor < self.yaml.len() {
            rows.push(EditorFrontmatterRow {
                source: self.yaml[cursor..].to_owned(),
                property: None,
            });
        }
        Some(EditorFrontmatterLayout {
            opening: format!("{}{}", self.bom, self.prefix),
            rows,
            closing: closing.to_owned(),
            trailing_blank_lines: trailing_blank_lines.to_owned(),
        })
    }

    pub fn properties(&self) -> Result<Vec<FrontmatterProperty>> {
        let Some(mapping) = self.document.as_mapping() else {
            return Ok(Vec::new());
        };
        let mut keys = BTreeSet::new();
        mapping
            .iter()
            .map(|(key, value)| {
                let key = key.as_scalar().context("frontmatter keys must be scalar")?;
                let position = key.start_position(self.yaml);
                let key_start = key.byte_range().start as usize;
                let key = key.as_string();
                let id = normalize_property_key_str(&key);
                ensure!(
                    !id.is_empty() && keys.insert(id),
                    "frontmatter contains empty or duplicate property keys"
                );
                let yaml = value.to_string().trim().to_owned();
                let scalar = value.as_scalar();
                let value_line = scalar
                    .as_ref()
                    .map(|value| value.start_position(self.yaml).line);
                let value = scalar
                    .filter(|_| {
                        !yaml.contains(['\r', '\n']) && !yaml.starts_with(['|', '>', '&', '*'])
                    })
                    .map(|scalar| FrontmatterScalar::decode(&yaml, scalar.as_string()));
                Ok(FrontmatterProperty {
                    key,
                    yaml,
                    value,
                    start_byte: key_start,
                    start_line: position.line,
                    start_column: position.column,
                    value_line,
                })
            })
            .collect()
    }

    /// Replace or remove an existing property, or append a new scalar row.
    pub fn changing_property(
        &self,
        key: &str,
        value: Option<&FrontmatterScalar>,
    ) -> Result<String> {
        let normalized = normalize_property_key_str(key);
        let existing = self
            .properties()?
            .into_iter()
            .find(|property| normalize_property_key_str(&property.key) == normalized);
        let existing_key = existing.as_ref().map(|property| property.key.as_str());
        let formatted_scalar = value.map(FrontmatterScalar::encoded).transpose()?;
        let key = if existing_key.is_none() && value.is_some() {
            format_key(key)?
        } else {
            key
        };
        let mapping = self.document.as_mapping();
        let yaml = if let Some(value) = formatted_scalar {
            let update_key = existing_key.or_else(|| {
                mapping
                    .as_ref()
                    .filter(|mapping| mapping.is_flow_style())
                    .map(|_| key)
            });
            if let Some(update_key) = update_key {
                let mapping = mapping.context("frontmatter mapping disappeared")?;
                let scalar: Document = format!("value: {value}\n").parse()?;
                let replacement = scalar.get("value").context("invalid property value")?;
                mapping.set(update_key, replacement);
                self.document.to_string()
            } else {
                format!("{}{key}: {value}{}", self.yaml, self.newline)
            }
        } else {
            let Some(key) = existing_key else {
                return Ok(self.original.to_owned());
            };
            mapping
                .context("frontmatter mapping disappeared")?
                .remove(key)
                .context("property disappeared")?;
            self.document.to_string()
        };
        let result = self.replacing_yaml(&yaml);
        parse_frontmatter(&result)?.properties()?;
        Ok(result)
    }

    fn replacing_yaml(&self, yaml: &str) -> String {
        if !self.has_frontmatter() {
            let newline = self.newline;
            return format!(
                "{}---{newline}{yaml}---{newline}{newline}{}",
                self.bom, self.body
            );
        }
        if yaml.trim().is_empty()
            && !self
                .body
                .trim_start_matches(['\r', '\n'])
                .starts_with("---")
        {
            return format!("{}{}", self.bom, self.body.trim_start_matches(['\r', '\n']));
        }
        let ending = if yaml.is_empty() || yaml.ends_with('\n') {
            ""
        } else {
            self.newline
        };
        format!("{}{}{yaml}{ending}{}", self.bom, self.prefix, self.suffix)
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, uniffi::Enum)]
pub enum DocumentKind {
    #[default]
    Note,
    Contact,
    View,
    Template,
    Uncertain,
}

impl DocumentKind {
    fn from_type(value: &str) -> Self {
        Self::from_token(&value.trim().to_ascii_lowercase()).unwrap_or_default()
    }

    pub(crate) fn from_token(token: &str) -> Option<Self> {
        match token {
            "note" => Some(Self::Note),
            "contact" => Some(Self::Contact),
            "view" => Some(Self::View),
            "template" => Some(Self::Template),
            _ => None,
        }
    }

    pub(crate) fn excludes_from_content(self) -> bool {
        matches!(self, Self::View | Self::Template)
    }

    pub(crate) fn as_str(&self) -> &'static str {
        match self {
            Self::Note => "note",
            Self::Contact => "contact",
            Self::View => "view",
            Self::Template => "template",
            Self::Uncertain => "uncertain",
        }
    }
}

#[derive(Clone, Copy, uniffi::Enum)]
pub enum QueryTypeOperand {
    Todo,
    Calendar,
    Document { kind: DocumentKind },
    Custom,
}

const QUERY_TYPE_ALIASES: &[(&str, QueryTypeOperand)] = &[
    (
        "note",
        QueryTypeOperand::Document {
            kind: DocumentKind::Note,
        },
    ),
    (
        "notes",
        QueryTypeOperand::Document {
            kind: DocumentKind::Note,
        },
    ),
    (
        "contact",
        QueryTypeOperand::Document {
            kind: DocumentKind::Contact,
        },
    ),
    (
        "contacts",
        QueryTypeOperand::Document {
            kind: DocumentKind::Contact,
        },
    ),
    (
        "view",
        QueryTypeOperand::Document {
            kind: DocumentKind::View,
        },
    ),
    (
        "views",
        QueryTypeOperand::Document {
            kind: DocumentKind::View,
        },
    ),
    (
        "template",
        QueryTypeOperand::Document {
            kind: DocumentKind::Template,
        },
    ),
    (
        "templates",
        QueryTypeOperand::Document {
            kind: DocumentKind::Template,
        },
    ),
    ("todo", QueryTypeOperand::Todo),
    ("todos", QueryTypeOperand::Todo),
    ("calendar", QueryTypeOperand::Calendar),
    ("event", QueryTypeOperand::Calendar),
    ("events", QueryTypeOperand::Calendar),
];

pub(crate) fn query_type_operand(value: &str) -> QueryTypeOperand {
    let value = value.trim();
    QUERY_TYPE_ALIASES
        .iter()
        .find_map(|(alias, operand)| value.eq_ignore_ascii_case(alias).then_some(*operand))
        .unwrap_or(QueryTypeOperand::Custom)
}

#[uniffi::export]
pub fn query_type_aliases() -> std::collections::HashMap<String, QueryTypeOperand> {
    QUERY_TYPE_ALIASES
        .iter()
        .map(|(alias, operand)| (alias.to_string(), *operand))
        .collect()
}

#[uniffi::export]
pub fn excluded_content_document_kinds() -> Vec<DocumentKind> {
    [
        DocumentKind::Note,
        DocumentKind::Contact,
        DocumentKind::View,
        DocumentKind::Template,
    ]
    .into_iter()
    .filter(|kind| kind.excludes_from_content())
    .collect()
}

fn editable_document_kind(properties: &[FrontmatterProperty]) -> DocumentKind {
    let type_property = properties
        .iter()
        .find(|property| normalize_property_key_str(&property.key) == "type");
    match type_property {
        Some(property) => property
            .editable_scalar()
            .map_or(DocumentKind::Uncertain, |value| {
                DocumentKind::from_type(&value)
            }),
        None => DocumentKind::Note,
    }
}

pub(crate) struct FrontmatterMetadata<'a> {
    pub(crate) kind: DocumentKind,
    pub(crate) body: &'a str,
    pub(crate) properties: Vec<(String, String)>,
}

/// Classify content when the block has unambiguous single-row keys, and preserve
/// uncertain documents for the query evaluator when this parser cannot project it.
pub(crate) fn frontmatter_metadata(markdown: &str) -> FrontmatterMetadata<'_> {
    let uncertain = || FrontmatterMetadata {
        kind: DocumentKind::Uncertain,
        body: markdown,
        properties: Vec::new(),
    };
    let Ok(header) = parse_frontmatter(markdown) else {
        return if split_verbatim_frontmatter(markdown).0.is_empty() {
            FrontmatterMetadata {
                kind: DocumentKind::Note,
                body: markdown,
                properties: Vec::new(),
            }
        } else {
            uncertain()
        };
    };
    let Some(properties) = header.semantic_properties() else {
        return uncertain();
    };
    let kind = editable_document_kind(&properties);
    let mut scalars = Vec::new();
    for property in properties {
        let key = normalize_property_key_str(&property.key);
        let Some(value) = property.editable_scalar() else {
            continue;
        };
        let trimmed = value.trim();
        if trimmed.is_empty() {
            continue;
        }
        scalars.push((key, trimmed.to_owned()));
    }
    FrontmatterMetadata {
        kind,
        body: header.body(),
        properties: scalars,
    }
}

/// Render the typed properties of a new note with the standard initial separator.
pub fn render_frontmatter<'a>(
    properties: impl IntoIterator<Item = (&'a str, FrontmatterScalar)>,
) -> Result<String> {
    let mut keys = BTreeSet::new();
    let mut yaml = String::new();
    for (key, value) in properties {
        let key = format_key(key)?;
        ensure!(
            keys.insert(normalize_property_key_str(key)),
            "duplicate frontmatter property key {key:?} (keys are case-insensitive)"
        );
        yaml.push_str(&format!("{key}: {}\n", value.encoded()?));
    }
    if yaml.is_empty() {
        return Ok(yaml);
    }
    let rendered = parse_frontmatter("")?.replacing_yaml(&yaml);
    parse_frontmatter(&rendered)?.properties()?;
    Ok(rendered)
}

struct FrontmatterBounds {
    yaml_start: usize,
    yaml_end: usize,
    body_start: usize,
}

fn frontmatter_opening_length(markdown: &str) -> Option<usize> {
    let source = markdown.strip_prefix('\u{feff}').unwrap_or(markdown);
    let opening = source.split_inclusive('\n').next()?;
    (opening.trim_end_matches(['\r', '\n']) == "---")
        .then_some(markdown.len() - source.len() + opening.len())
}

fn frontmatter_bounds(markdown: &str) -> Result<Option<FrontmatterBounds>> {
    let Some(yaml_start) = frontmatter_opening_length(markdown) else {
        return Ok(None);
    };
    let mut yaml_end = yaml_start;
    for line in markdown[yaml_start..].split_inclusive('\n') {
        if matches!(line.trim_end_matches(['\r', '\n']), "---" | "...") {
            return Ok(Some(FrontmatterBounds {
                yaml_start,
                yaml_end,
                body_start: yaml_end + line.len(),
            }));
        }
        yaml_end += line.len();
    }
    bail!("frontmatter has no closing fence")
}

/// Keep fenced source byte-for-byte, even when its YAML is opaque.
pub(crate) fn split_verbatim_frontmatter(markdown: &str) -> (&str, &str) {
    match frontmatter_bounds(markdown) {
        Ok(Some(bounds)) => markdown.split_at(bounds.body_start),
        _ => ("", markdown),
    }
}

pub fn parse_frontmatter(markdown: &str) -> Result<FrontmatterSource<'_>> {
    let source = markdown.strip_prefix('\u{feff}').unwrap_or(markdown);
    let bom = &markdown[..markdown.len() - source.len()];
    let newline = if source
        .split_inclusive('\n')
        .next()
        .is_some_and(|line| line.ends_with("\r\n"))
    {
        "\r\n"
    } else {
        "\n"
    };
    let Some(bounds) = frontmatter_bounds(markdown)? else {
        return Ok(FrontmatterSource {
            original: markdown,
            bom,
            prefix: "",
            yaml: "",
            suffix: "",
            body: source,
            newline,
            document: Document::new(),
        });
    };
    let yaml = &markdown[bounds.yaml_start..bounds.yaml_end];
    let document = if yaml
        .lines()
        .all(|line| line.trim().is_empty() || line.trim_start().starts_with('#'))
    {
        Document::new()
    } else {
        let document: Document = yaml.parse().context("frontmatter is not valid YAML")?;
        ensure!(
            document.as_mapping().is_some(),
            "frontmatter must contain a single mapping"
        );
        document
    };
    Ok(FrontmatterSource {
        original: markdown,
        bom,
        prefix: &markdown[bom.len()..bounds.yaml_start],
        yaml,
        suffix: &markdown[bounds.yaml_end..],
        body: &markdown[bounds.body_start..],
        newline,
        document,
    })
}

fn editor_property(property: &FrontmatterProperty) -> EditorFrontmatterProperty {
    EditorFrontmatterProperty {
        key: property.key.clone(),
        value: property.editable_scalar(),
    }
}

fn yaml_json(value: YamlValue) -> Option<JsonValue> {
    match value {
        YamlValue::Scalar(scalar) => match scalar.scalar_type() {
            ScalarType::String => Some(JsonValue::String(scalar.value().to_owned())),
            ScalarType::Boolean => scalar.to_bool().map(JsonValue::Bool),
            ScalarType::Integer => scalar.to_i64().map(|value| JsonValue::Number(value.into())),
            ScalarType::Float => scalar
                .to_f64()
                .and_then(Number::from_f64)
                .map(JsonValue::Number),
            ScalarType::Null => Some(JsonValue::Null),
            _ => None,
        },
        YamlValue::Sequence(items) => Some(JsonValue::Array(
            items
                .into_iter()
                .map(|item| yaml_json(item).unwrap_or(JsonValue::Null))
                .collect(),
        )),
        YamlValue::Mapping(fields) => Some(JsonValue::Object(
            fields
                .into_iter()
                .filter_map(|(key, value)| Some((key, yaml_json(value)?)))
                .collect(),
        )),
        _ => None,
    }
}

/// Resolve a structured property on demand without passing YAML source across the native bridge.
#[uniffi::export]
pub fn editor_frontmatter_value(markdown: String, key: String) -> Option<String> {
    let header = parse_frontmatter(&markdown).ok()?;
    let normalized = normalize_property_key_str(&key);
    let property = header
        .semantic_properties()?
        .into_iter()
        .find(|property| normalize_property_key_str(&property.key) == normalized)?;
    let value = header.document.get_resolved(property.key.as_str()).ok()??;
    serde_json::to_string(&yaml_json(value)?).ok()
}

/// Parse a Markdown note for native editing using the same metadata as search.
#[uniffi::export]
pub fn editor_frontmatter(markdown: String) -> EditorFrontmatter {
    let Ok(header) = parse_frontmatter(&markdown) else {
        return EditorFrontmatter::Opaque;
    };
    if !header.has_frontmatter() {
        return EditorFrontmatter::Absent;
    }
    let Some(properties) = header.semantic_properties() else {
        return EditorFrontmatter::Opaque;
    };
    let blank_bytes = header
        .body
        .split_inclusive('\n')
        .take_while(|line| {
            line.ends_with('\n')
                && line
                    .trim_end_matches(['\r', '\n'])
                    .trim_matches([' ', '\t'])
                    .is_empty()
        })
        .map(str::len)
        .sum::<usize>();
    let (trailing_blank_lines, body) = header.body.split_at(blank_bytes);
    let closing = &header.suffix[..header.suffix.len() - header.body.len()];
    let layout = header.editable_layout(&properties, closing, trailing_blank_lines);
    let text = |key| match header.document.get_resolved(key).ok().flatten() {
        Some(YamlValue::Scalar(scalar))
            if scalar.scalar_type() == ScalarType::String && !scalar.value().trim().is_empty() =>
        {
            Some(scalar.value().to_owned())
        }
        _ => None,
    };
    let description = header
        .yaml
        .contains("description")
        .then(|| text("description"))
        .flatten();
    let short_description = header
        .yaml
        .contains("short-description")
        .then(|| text("short-description"))
        .flatten();
    EditorFrontmatter::Parsed {
        prefix: markdown[..markdown.len() - body.len()].to_owned(),
        body: body.to_owned(),
        document_kind: editable_document_kind(&properties),
        properties: properties.iter().map(editor_property).collect(),
        layout,
        description,
        short_description,
    }
}

/// Apply an already formatted scalar row through the same lossless layout projected to editors.
#[uniffi::export]
pub fn editor_replace_frontmatter_row(
    markdown: String,
    replacing_key: Option<String>,
    row: Option<String>,
) -> Option<String> {
    let (layout, body) = match editor_frontmatter(markdown.clone()) {
        EditorFrontmatter::Absent if row.is_some() => {
            let (opening, body) = if let Some(body) = markdown.strip_prefix('\u{feff}') {
                ("\u{feff}---\n", body.to_owned())
            } else {
                ("---\n", markdown)
            };
            let layout = EditorFrontmatterLayout {
                opening: opening.to_owned(),
                rows: Vec::new(),
                closing: "---\n".to_owned(),
                trailing_blank_lines: String::new(),
            };
            (layout, body)
        }
        EditorFrontmatter::Absent => return Some(markdown),
        EditorFrontmatter::Parsed {
            body,
            layout: Some(layout),
            ..
        } => (layout, body),
        EditorFrontmatter::Parsed { layout: None, .. } | EditorFrontmatter::Opaque => return None,
    };
    Some(layout.with_replaced_row(replacing_key.as_deref(), row.as_deref(), &body))
}

/// Encode a structured property as YAML and edit its complete source span.
#[uniffi::export]
pub fn editor_set_structured_frontmatter(
    markdown: String,
    key: String,
    json: Option<String>,
) -> Option<String> {
    let replacing_key = normalize_property_key_str(&key);
    let row = match json {
        Some(json) => {
            let key = format_key(&key).ok()?;
            // JSON flow collections and scalars are YAML values, with strings escaped by the JSON codec.
            let value: JsonValue = serde_json::from_str(&json).ok()?;
            Some(format!("{key}: {value}"))
        }
        None => None,
    };
    editor_replace_frontmatter_row(markdown, Some(replacing_key), row)
}

pub struct MarkdownRoot {
    directory: File,
    root_path: PathBuf,
    use_ignore_rules: bool,
    global_ignore_override: Option<PathBuf>,
}

#[derive(Debug, Default)]
pub struct WorkspaceDiskListing {
    pub notes: BTreeSet<String>,
    pub assets: BTreeSet<String>,
    pub settings: BTreeSet<String>,
}

pub enum ProjectionOutcome {
    Complete,
    ExternalEdit,
    /// An editor saved between validation and the atomic replacement. Its
    /// previous content remains at this hidden sibling for reconciliation.
    DisplacedExternalEdit {
        sibling: String,
    },
}

impl MarkdownRoot {
    pub fn open(path: &Path) -> Result<Self> {
        Self::open_with_options(path, false, None)
    }

    /// Opens an arbitrary local directory with layered `~/.spiti/ignore` and `.gitignore` filtering.
    pub fn open_local_directory(path: &Path) -> Result<Self> {
        Self::open_with_options(path, true, None)
    }

    pub fn open_with_options(
        path: &Path,
        use_ignore_rules: bool,
        global_ignore_override: Option<PathBuf>,
    ) -> Result<Self> {
        let canonical = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
        let directory = fs::open(&canonical, directory_flags(), Mode::empty())?;
        Ok(Self {
            directory: directory.into(),
            root_path: canonical,
            use_ignore_rules,
            global_ignore_override,
        })
    }

    pub fn open_for_store(path: &Path, store: &crate::checkpoint::CheckpointStore) -> Result<Self> {
        let use_ignore = store.setting(SETTING_APPLY_IGNORE_RULES)?.as_deref() == Some(b"1");
        Self::open_with_options(path, use_ignore, None)
    }

    pub fn root_path(&self) -> &Path {
        &self.root_path
    }

    pub fn uses_ignore_rules(&self) -> bool {
        self.use_ignore_rules
    }

    fn make_ignore_stack(&self) -> Option<IgnoreStack> {
        self.use_ignore_rules
            .then(|| IgnoreStack::from_global(self.global_ignore_override.as_deref()))
    }

    /// Resolves an on-disk asset path strictly inside `self.directory` without following symlinks
    /// and respecting ignore rules when enabled. Never copies bytes into `LocalBlobStore`.
    pub fn resolve_direct_asset_path(&self, path: &AssetPath) -> Result<Option<(PathBuf, u64)>> {
        let mut ignore = self.make_ignore_stack();
        if let Some(stack) = ignore.as_mut() {
            stack.push_dir_gitignore(&self.directory, "");
        }
        let segments: Vec<&str> = path.as_str().split('/').collect();
        let mut current: Option<File> = None;
        let mut rel_prefix = String::new();
        for (idx, segment) in segments.iter().enumerate() {
            let dir = current.as_ref().unwrap_or(&self.directory);
            let rel = format!("{rel_prefix}{segment}");
            let is_last = idx + 1 == segments.len();
            if let Some(stack) = ignore.as_ref()
                && stack.is_ignored(&rel, !is_last)
            {
                return Ok(None);
            }
            if is_last {
                match fs::statat(dir, *segment, fs::AtFlags::SYMLINK_NOFOLLOW) {
                    Ok(stat)
                        if fs::FileType::from_raw_mode(stat.st_mode)
                            == fs::FileType::RegularFile =>
                    {
                        return Ok(Some((
                            self.root_path.join(path.as_str()),
                            stat.st_size as u64,
                        )));
                    }
                    Ok(_) | Err(Errno::NOENT | Errno::LOOP | Errno::NOTDIR | Errno::ACCESS) => {
                        return Ok(None);
                    }
                    Err(error) => return Err(error.into()),
                }
            } else {
                match fs::openat(dir, *segment, directory_flags(), Mode::empty()) {
                    Ok(fd) => {
                        let next_dir = File::from(fd);
                        rel_prefix = format!("{rel}/");
                        if let Some(stack) = ignore.as_mut() {
                            stack.push_dir_gitignore(&next_dir, &rel_prefix);
                        }
                        current = Some(next_dir);
                    }
                    Err(Errno::NOENT | Errno::LOOP | Errno::NOTDIR | Errno::ACCESS) => {
                        return Ok(None);
                    }
                    Err(error) => return Err(error.into()),
                }
            }
        }
        Ok(None)
    }

    /// Lists non-ignored media/document attachment assets directly from disk (no blob copying).
    pub fn list_direct_attachment_assets(&self) -> Result<Vec<(AssetPath, PathBuf, u64)>> {
        let mut ignore = self.make_ignore_stack();
        let mut out = Vec::new();
        walk_workspace_files(
            &self.directory,
            "",
            false,
            ignore.as_mut(),
            &mut |path, _| {
                let Ok(asset) = AssetPath::parse(&path) else {
                    return;
                };
                if !is_direct_attachment_candidate(&asset) {
                    return;
                }
                let full_path = self.root_path.join(asset.as_str());
                let byte_len = std::fs::symlink_metadata(&full_path)
                    .ok()
                    .filter(|meta| meta.file_type().is_file())
                    .map(|meta| meta.len())
                    .unwrap_or(0);
                out.push((asset, full_path, byte_len));
            },
        )?;
        Ok(out)
    }

    /// Returns true if a `.settings.json` file already exists at `path` on disk.
    pub fn settings_file_exists(&self, path: &SettingsPath) -> bool {
        match self.parent_str(path.as_str(), false) {
            Ok((parent, name)) => matches!(
                fs::statat(&parent, name, fs::AtFlags::SYMLINK_NOFOLLOW),
                Ok(stat) if fs::FileType::from_raw_mode(stat.st_mode) == fs::FileType::RegularFile
            ),
            Err(_) => false,
        }
    }

    pub fn folder_identity(&self) -> Result<String> {
        let stat = fs::fstat(&self.directory)?;
        Ok(format!("{}:{}", stat.st_dev, stat.st_ino))
    }

    pub fn validate_writable_note(&self, path: &WorkspacePath, markdown: &str) -> Result<()> {
        ensure!(
            markdown.len() <= MAX_MARKDOWN_BYTES,
            "Markdown exceeds the workspace limit"
        );
        self.validate_writable_path(path.as_str())
    }

    pub fn validate_writable_asset_path(&self, path: &AssetPath) -> Result<()> {
        self.validate_writable_path(path.as_str())
    }

    fn validate_writable_path(&self, raw: &str) -> Result<()> {
        let (directories, name) = raw.rsplit_once('/').unwrap_or(("", raw));
        let mut current = self.directory.try_clone()?;
        for component in directories
            .split('/')
            .filter(|component| !component.is_empty())
        {
            match fs::openat(&current, component, directory_flags(), Mode::empty()) {
                Ok(next) => current = next.into(),
                Err(Errno::NOENT) => return Ok(()),
                Err(error) => return Err(error.into()),
            }
        }
        match fs::statat(&current, name, fs::AtFlags::SYMLINK_NOFOLLOW) {
            Ok(stat) => {
                ensure!(
                    fs::FileType::from_raw_mode(stat.st_mode) == fs::FileType::RegularFile,
                    "workspace entry is not a regular file"
                );
                Ok(())
            }
            Err(Errno::NOENT) => Ok(()),
            Err(error) => Err(error.into()),
        }
    }

    pub fn read(&self, path: &WorkspacePath) -> Result<Option<String>> {
        match self.parent(path, false) {
            Ok((parent, name)) => read_file(&parent, name),
            Err(error) if error.downcast_ref::<Errno>() == Some(&Errno::NOENT) => Ok(None),
            Err(error) => Err(error),
        }
    }

    pub fn people_file(&self) -> Result<Option<String>> {
        read_file(&self.directory, ".household.json")
    }

    pub fn displaced(&self, path: &WorkspacePath, job: Uuid) -> Result<Option<String>> {
        let (parent, _) = self.parent(path, false)?;
        read_file(&parent, &staged_name(job))
    }

    pub fn remove_displaced(&self, path: &WorkspacePath, job: Uuid, expected: Hash) -> Result<()> {
        let (parent, _) = self.parent(path, false)?;
        let name = staged_name(job);
        if fingerprint(&parent, &name)? == Some(expected) {
            fs::unlinkat(&parent, &name, fs::AtFlags::empty())?;
        }
        Ok(())
    }

    /// Removes a projected file if it is missing or still matches the last projected fingerprint.
    pub fn remove_if_unmodified(&self, path: &WorkspacePath, expected: Hash) -> Result<bool> {
        let (parent, name) = match self.parent(path, false) {
            Ok(parts) => parts,
            Err(error) if error.downcast_ref::<Errno>() == Some(&Errno::NOENT) => return Ok(true),
            Err(error) => return Err(error),
        };
        match fingerprint(&parent, name)? {
            None => Ok(true),
            Some(current) if current == expected => {
                match fs::unlinkat(&parent, name, fs::AtFlags::empty()) {
                    Ok(()) | Err(Errno::NOENT) => Ok(true),
                    Err(error) => Err(error.into()),
                }
            }
            Some(_) => Ok(false),
        }
    }

    /// Returns `true` only if `path` exists on disk with the exact NFC-normalized
    /// segment casing (not merely via case-insensitive filesystem lookup on APFS).
    pub fn has_exact_casing(&self, path: &WorkspacePath) -> Result<bool> {
        let mut current: Option<File> = None;
        let segments: Vec<&str> = path.as_str().split('/').collect();
        for (idx, segment) in segments.iter().enumerate() {
            let dir = current.as_ref().unwrap_or(&self.directory);
            let mut exact_name: Option<String> = None;
            for entry in fs::Dir::read_from(dir)? {
                let entry = entry?;
                let Ok(name) = entry.file_name().to_str() else {
                    continue;
                };
                let normalized: String = name.nfc().collect();
                if normalized == *segment {
                    exact_name = Some(name.to_owned());
                    break;
                }
            }
            let Some(found_name) = exact_name else {
                return Ok(false);
            };
            if idx + 1 < segments.len() {
                match fs::openat(dir, &found_name, directory_flags(), Mode::empty()) {
                    Ok(fd) => current = Some(File::from(fd)),
                    Err(Errno::NOENT | Errno::LOOP | Errno::NOTDIR) => return Ok(false),
                    Err(error) => return Err(error.into()),
                }
            }
        }
        Ok(true)
    }

    pub fn list_all(&self) -> Result<WorkspaceDiskListing> {
        self.list_all_with_options(true)
    }

    pub fn list_all_with_options(&self, include_assets: bool) -> Result<WorkspaceDiskListing> {
        let mut listing = WorkspaceDiskListing::default();
        let mut ignore = self.make_ignore_stack();
        walk_workspace_files(
            &self.directory,
            "",
            true,
            ignore.as_mut(),
            &mut |path, is_settings_file| {
                if is_settings_file {
                    if SettingsPath::parse(&path).is_ok() {
                        listing.settings.insert(path);
                    }
                } else if WorkspacePath::parse(&path).is_ok() {
                    listing.notes.insert(path);
                } else if include_assets && AssetPath::parse(&path).is_ok() {
                    listing.assets.insert(path);
                }
            },
        )?;
        Ok(listing)
    }

    pub fn list(&self) -> Result<BTreeSet<String>> {
        let mut paths = BTreeSet::new();
        let mut ignore = self.make_ignore_stack();
        walk_workspace_files(
            &self.directory,
            "",
            false,
            ignore.as_mut(),
            &mut |path, _| {
                if WorkspacePath::parse(&path).is_ok() {
                    paths.insert(path);
                }
            },
        )?;
        Ok(paths)
    }

    pub fn list_assets(&self) -> Result<BTreeSet<String>> {
        let mut paths = BTreeSet::new();
        let mut ignore = self.make_ignore_stack();
        walk_workspace_files(
            &self.directory,
            "",
            false,
            ignore.as_mut(),
            &mut |path, _| {
                if AssetPath::parse(&path).is_ok() {
                    paths.insert(path);
                }
            },
        )?;
        Ok(paths)
    }

    pub fn list_settings(&self) -> Result<BTreeSet<String>> {
        let mut paths = BTreeSet::new();
        let mut ignore = self.make_ignore_stack();
        walk_workspace_files(
            &self.directory,
            "",
            true,
            ignore.as_mut(),
            &mut |path, is_settings_file| {
                if is_settings_file && SettingsPath::parse(&path).is_ok() {
                    paths.insert(path);
                }
            },
        )?;
        Ok(paths)
    }

    pub fn read_settings(&self, path: &SettingsPath) -> Result<Option<String>> {
        match self.parent_str(path.as_str(), false) {
            Ok((parent, name)) => read_file(&parent, name),
            Err(error) if error.downcast_ref::<Errno>() == Some(&Errno::NOENT) => Ok(None),
            Err(error) => Err(error),
        }
    }

    pub fn project_settings(
        &self,
        id: Uuid,
        path: &SettingsPath,
        expected: Option<Hash>,
        text: &str,
    ) -> Result<ProjectionOutcome> {
        let (parent, name) = self.parent_str(path.as_str(), true)?;
        project_file(&parent, name, id, expected, text)
    }

    pub fn remove_settings_if_unmodified(
        &self,
        path: &SettingsPath,
        expected: Hash,
    ) -> Result<bool> {
        let (parent, name) = match self.parent_str(path.as_str(), false) {
            Ok(parts) => parts,
            Err(error) if error.downcast_ref::<Errno>() == Some(&Errno::NOENT) => return Ok(true),
            Err(error) => return Err(error),
        };
        match fingerprint(&parent, name)? {
            None => Ok(true),
            Some(current) if current == expected => {
                match fs::unlinkat(&parent, name, fs::AtFlags::empty()) {
                    Ok(()) | Err(Errno::NOENT) => Ok(true),
                    Err(error) => Err(error.into()),
                }
            }
            Some(_) => Ok(false),
        }
    }

    pub fn open_asset(&self, path: &AssetPath) -> Result<Option<File>> {
        match self.parent_str(path.as_str(), false) {
            Ok((parent, name)) => open_regular_file(&parent, name),
            Err(error) if error.downcast_ref::<Errno>() == Some(&Errno::NOENT) => Ok(None),
            Err(error) => Err(error),
        }
    }

    pub fn fingerprint_asset(&self, path: &AssetPath) -> Result<Option<(Hash, u64)>> {
        match self.parent_str(path.as_str(), false) {
            Ok((parent, name)) => stream_fingerprint(&parent, name),
            Err(error) if error.downcast_ref::<Errno>() == Some(&Errno::NOENT) => Ok(None),
            Err(error) => Err(error),
        }
    }

    pub fn project_asset_from_file(
        &self,
        id: Uuid,
        path: &AssetPath,
        expected: Option<Hash>,
        source_file: &Path,
        desired: Hash,
    ) -> Result<ProjectionOutcome> {
        let (parent, name) = self.parent_str(path.as_str(), true)?;
        let sibling = staged_name(id);
        let current = stream_fingerprint(&parent, name)?.map(|(h, _)| h);
        let displaced = stream_fingerprint(&parent, &sibling)?.map(|(h, _)| h);

        if current == Some(desired) {
            if displaced.is_none() {
                return Ok(ProjectionOutcome::Complete);
            }
            return finish_projection(&parent, sibling, displaced, expected, desired);
        }
        if current != expected {
            return Ok(ProjectionOutcome::ExternalEdit);
        }
        if displaced.is_some() && displaced != Some(desired) {
            return Ok(ProjectionOutcome::DisplacedExternalEdit { sibling });
        }
        if displaced.is_none() {
            let mut src = File::open(source_file)?;
            let fd = fs::openat(
                &parent,
                &sibling,
                OFlags::WRONLY | OFlags::CREATE | OFlags::EXCL | OFlags::NOFOLLOW | OFlags::CLOEXEC,
                Mode::RUSR | Mode::WUSR,
            )?;
            let mut staged = File::from(fd);
            std::io::copy(&mut src, &mut staged)?;
        }

        let flags = if expected.is_some() {
            RenameFlags::EXCHANGE
        } else {
            RenameFlags::NOREPLACE
        };
        match fs::renameat_with(&parent, &sibling, &parent, name, flags) {
            Ok(()) => {}
            Err(Errno::EXIST | Errno::NOENT) => return Ok(ProjectionOutcome::ExternalEdit),
            Err(error) => return Err(error.into()),
        }
        let displaced = stream_fingerprint(&parent, &sibling)?.map(|(h, _)| h);
        finish_projection(&parent, sibling, displaced, expected, desired)
    }

    pub fn remove_asset_if_unmodified(&self, path: &AssetPath, expected: Hash) -> Result<bool> {
        let (parent, name) = match self.parent_str(path.as_str(), false) {
            Ok(parts) => parts,
            Err(error) if error.downcast_ref::<Errno>() == Some(&Errno::NOENT) => return Ok(true),
            Err(error) => return Err(error),
        };
        match stream_fingerprint(&parent, name)?.map(|(h, _)| h) {
            None => Ok(true),
            Some(current) if current == expected => {
                match fs::unlinkat(&parent, name, fs::AtFlags::empty()) {
                    Ok(()) | Err(Errno::NOENT) => Ok(true),
                    Err(error) => Err(error.into()),
                }
            }
            Some(_) => Ok(false),
        }
    }

    /// The caller records a stable job ID and previous fingerprint before
    /// attempting projection. Retrying that job after a restart is safe.
    pub fn project(
        &self,
        id: Uuid,
        path: &WorkspacePath,
        expected: Option<Hash>,
        markdown: &str,
    ) -> Result<ProjectionOutcome> {
        let (parent, name) = self.parent(path, true)?;
        project_file(&parent, name, id, expected, markdown)
    }

    pub fn project_people(
        &self,
        id: Uuid,
        expected: Option<Hash>,
        text: &str,
    ) -> Result<ProjectionOutcome> {
        project_file(&self.directory, ".household.json", id, expected, text)
    }

    fn parent<'a>(&self, path: &'a WorkspacePath, create: bool) -> Result<(File, &'a str)> {
        self.parent_str(path.as_str(), create)
    }

    fn parent_str<'a>(&self, raw: &'a str, create: bool) -> Result<(File, &'a str)> {
        let (directories, name) = raw.rsplit_once('/').unwrap_or(("", raw));
        let mut current = self.directory.try_clone()?;
        for component in directories
            .split('/')
            .filter(|component| !component.is_empty())
        {
            let next = match fs::openat(&current, component, directory_flags(), Mode::empty()) {
                Ok(next) => next,
                Err(Errno::NOENT) if create => {
                    match fs::mkdirat(&current, component, Mode::RUSR | Mode::WUSR | Mode::XUSR) {
                        Ok(()) | Err(Errno::EXIST) => {}
                        Err(error) => return Err(error.into()),
                    }
                    fs::openat(&current, component, directory_flags(), Mode::empty())?
                }
                Err(error) => return Err(error.into()),
            };
            current = next.into();
        }
        Ok((current, name))
    }
}

fn project_file(
    parent: &File,
    name: &str,
    id: Uuid,
    expected: Option<Hash>,
    markdown: &str,
) -> Result<ProjectionOutcome> {
    let bytes = markdown.as_bytes();
    ensure!(
        bytes.len() <= MAX_MARKDOWN_BYTES,
        "file exceeds the workspace limit"
    );
    let sibling = staged_name(id);
    let desired = blake3::hash(bytes);
    let current = fingerprint(parent, name)?;
    let displaced = fingerprint(parent, &sibling)?;

    if current == Some(desired) {
        if displaced.is_none() {
            return Ok(ProjectionOutcome::Complete);
        }
        return finish_projection(parent, sibling, displaced, expected, desired);
    }
    if current != expected {
        return Ok(ProjectionOutcome::ExternalEdit);
    }
    if displaced.is_some() && displaced != Some(desired) {
        return Ok(ProjectionOutcome::DisplacedExternalEdit { sibling });
    }
    if displaced.is_none() {
        let fd = fs::openat(
            parent,
            &sibling,
            OFlags::WRONLY | OFlags::CREATE | OFlags::EXCL | OFlags::NOFOLLOW | OFlags::CLOEXEC,
            Mode::RUSR | Mode::WUSR,
        )?;
        let mut staged = File::from(fd);
        staged.write_all(bytes)?;
    }

    let flags = if expected.is_some() {
        RenameFlags::EXCHANGE
    } else {
        RenameFlags::NOREPLACE
    };
    match fs::renameat_with(parent, &sibling, parent, name, flags) {
        Ok(()) => {}
        Err(Errno::EXIST | Errno::NOENT) => return Ok(ProjectionOutcome::ExternalEdit),
        Err(error) => return Err(error.into()),
    }
    let displaced = fingerprint(parent, &sibling)?;
    finish_projection(parent, sibling, displaced, expected, desired)
}

fn staged_name(id: Uuid) -> String {
    format!(".household-write-{id}")
}

fn is_direct_attachment_candidate(asset: &AssetPath) -> bool {
    if asset.kind() != AttachmentKind::File {
        return true;
    }
    let leaf = asset
        .as_str()
        .rsplit_once('/')
        .map_or(asset.as_str(), |(_, l)| l);
    let Some((_, ext)) = leaf.rsplit_once('.') else {
        return false;
    };
    matches!(
        ext.to_ascii_lowercase().as_str(),
        "pdf" | "svg" | "mp4" | "mov" | "webm"
    )
}

fn walk_workspace_files<F: FnMut(String, bool)>(
    directory: &File,
    prefix: &str,
    include_settings: bool,
    mut ignore: Option<&mut IgnoreStack>,
    on_file: &mut F,
) -> Result<()> {
    let ignore_checkpoint = ignore
        .as_deref_mut()
        .map(|stack| stack.push_dir_gitignore(directory, prefix));
    let result = (|| -> Result<()> {
        for entry in fs::Dir::read_from(directory)? {
            let entry = entry?;
            let Ok(name) = entry.file_name().to_str() else {
                continue;
            };
            let normalized: String = name.nfc().collect();
            let is_settings_file = normalized == SETTINGS_FILE_NAME;
            if normalized.starts_with('.') && !(include_settings && is_settings_file) {
                continue;
            }
            let path = format!("{prefix}{normalized}");
            if path.len() > 1024 {
                continue;
            }
            let file_type = match entry.file_type() {
                fs::FileType::Unknown => {
                    match fs::statat(directory, name, fs::AtFlags::SYMLINK_NOFOLLOW) {
                        Ok(stat) => fs::FileType::from_raw_mode(stat.st_mode),
                        Err(Errno::NOENT | Errno::ACCESS) => continue,
                        Err(error) => return Err(error.into()),
                    }
                }
                known => known,
            };
            match file_type {
                fs::FileType::Directory if !normalized.starts_with('.') => {
                    if let Some(stack) = ignore.as_deref()
                        && stack.is_ignored(&path, true)
                    {
                        continue;
                    }
                    match fs::openat(directory, name, directory_flags(), Mode::empty()) {
                        Ok(fd) => walk_workspace_files(
                            &File::from(fd),
                            &format!("{path}/"),
                            include_settings,
                            ignore.as_deref_mut(),
                            on_file,
                        )?,
                        Err(Errno::NOENT | Errno::LOOP | Errno::NOTDIR | Errno::ACCESS) => continue,
                        Err(error) => return Err(error.into()),
                    }
                }
                fs::FileType::RegularFile => {
                    if !is_settings_file
                        && let Some(stack) = ignore.as_deref()
                        && stack.is_ignored(&path, false)
                    {
                        continue;
                    }
                    on_file(path, is_settings_file);
                }
                _ => {}
            }
        }
        Ok(())
    })();
    if let (Some(stack), Some(checkpoint)) = (ignore, ignore_checkpoint) {
        stack.pop_to(checkpoint);
    }
    result
}

fn directory_flags() -> OFlags {
    OFlags::RDONLY | OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC
}

fn read_file(directory: &File, name: &str) -> Result<Option<String>> {
    let fd = match fs::openat(
        directory,
        name,
        OFlags::RDONLY | OFlags::NONBLOCK | OFlags::NOFOLLOW | OFlags::CLOEXEC,
        Mode::empty(),
    ) {
        Ok(fd) => fd,
        Err(Errno::NOENT) => return Ok(None),
        Err(error) => return Err(error.into()),
    };
    let file = File::from(fd);
    ensure!(
        file.metadata()?.is_file(),
        "workspace entry is not a regular file"
    );
    let mut markdown = String::new();
    file.take((MAX_MARKDOWN_BYTES + 1) as u64)
        .read_to_string(&mut markdown)?;
    ensure!(
        markdown.len() <= MAX_MARKDOWN_BYTES,
        "Markdown exceeds the workspace limit"
    );
    Ok(Some(markdown))
}

fn open_regular_file(directory: &File, name: &str) -> Result<Option<File>> {
    let fd = match fs::openat(
        directory,
        name,
        OFlags::RDONLY | OFlags::NONBLOCK | OFlags::NOFOLLOW | OFlags::CLOEXEC,
        Mode::empty(),
    ) {
        Ok(fd) => fd,
        Err(Errno::NOENT) => return Ok(None),
        Err(error) => return Err(error.into()),
    };
    let file = File::from(fd);
    ensure!(
        file.metadata()?.is_file(),
        "workspace entry is not a regular file"
    );
    Ok(Some(file))
}

fn stream_fingerprint(directory: &File, name: &str) -> Result<Option<(Hash, u64)>> {
    let Some(mut file) = open_regular_file(directory, name)? else {
        return Ok(None);
    };
    let mut hasher = blake3::Hasher::new();
    let mut buf = [0u8; 64 * 1024];
    let mut total = 0u64;
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
        total += n as u64;
    }
    Ok(Some((hasher.finalize(), total)))
}

fn fingerprint(directory: &File, name: &str) -> Result<Option<Hash>> {
    Ok(read_file(directory, name)?.map(|markdown| blake3::hash(markdown.as_bytes())))
}

fn finish_projection(
    parent: &File,
    sibling: String,
    displaced: Option<Hash>,
    expected: Option<Hash>,
    desired: Hash,
) -> Result<ProjectionOutcome> {
    if let Some(displaced) = displaced {
        if Some(displaced) != expected && displaced != desired {
            return Ok(ProjectionOutcome::DisplacedExternalEdit { sibling });
        }
        fs::unlinkat(parent, &sibling, fs::AtFlags::empty())?;
    }
    Ok(ProjectionOutcome::Complete)
}
