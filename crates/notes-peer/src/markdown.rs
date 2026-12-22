use std::{
    collections::{BTreeMap, BTreeSet, HashMap},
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
use yaml_edit::{
    AsYaml, Document, ScalarType, ScalarValue, YamlValue, anchor_resolution::DocumentResolvedExt,
};

use crate::{
    ignore_rules::IgnoreStack,
    property_schema::{
        FfiPropertyType, MemberPropertyChoice, format_property_yaml_scalar_str,
        infer_property_type_str, is_system_property_key_str, normalize_property_date_str,
        normalize_property_key_str, parse_member_reference, resolve_member_property_choice,
    },
    workspace_path::{AssetPath, AttachmentKind, SETTINGS_FILE_NAME, SettingsPath, WorkspacePath},
};

pub(crate) const MAX_MARKDOWN_BYTES: usize = 8 * 1024 * 1024;

pub const SETTING_APPLY_IGNORE_RULES: &str = "apply-ignore-rules";

pub fn read_scalar_frontmatter(
    markdown: &str,
) -> (&str, Vec<crate::frontmatter::MarkdownProperty>) {
    match crate::frontmatter::Frontmatter::parse(markdown) {
        Ok(parsed) => (
            parsed.body(),
            parsed.scalar_properties().unwrap_or_default(),
        ),
        Err(_) => (markdown, Vec::new()),
    }
}

#[uniffi::export]
pub fn read_fenced_markdown_body(markdown: String, language: String) -> Option<String> {
    fenced_markdown_body(&markdown, &language)
}

pub(crate) fn fenced_markdown_body(markdown: &str, language: &str) -> Option<String> {
    let attached = format!("```{language}");
    let separated = format!("``` {language}");
    let mut lines = markdown.lines().skip_while(|line| {
        let marker = line.trim();
        marker != attached && marker != separated
    });
    lines.next()?;
    let mut body = Vec::new();
    for line in lines {
        if line.trim() == "```" {
            return Some(body.join("\n"));
        }
        body.push(line);
    }
    None
}

/// ATX heading level and text, with optional closing markers removed.
pub fn atx_heading(line: &str) -> Option<(usize, &str)> {
    let indent = line.bytes().take_while(|byte| *byte == b' ').count();
    let authored = &line[indent..];
    let level = authored.bytes().take_while(|byte| *byte == b'#').count();
    if indent >= 4 || !(1..=6).contains(&level) {
        return None;
    }
    let rest = &authored[level..];
    if !rest.is_empty() && !rest.starts_with([' ', '\t']) {
        return None;
    }
    let text = rest.trim_matches([' ', '\t']);
    let without_closing = text.trim_end_matches('#');
    if without_closing.len() < text.len()
        && (without_closing.is_empty() || without_closing.ends_with([' ', '\t']))
    {
        return Some((level, without_closing.trim_end_matches([' ', '\t'])));
    }
    Some((level, text))
}

pub struct LeadingH1<'a> {
    pub text: &'a str,
    start: usize,
    end: usize,
    body_start: usize,
}

fn is_body_line_break(character: char) -> bool {
    matches!(
        character,
        '\n' | '\r' | '\u{000b}' | '\u{000c}' | '\u{0085}' | '\u{2028}' | '\u{2029}'
    )
}

/// Locate an H1 on the first nonblank line without interpreting indented code as a title.
pub fn leading_h1(markdown: &str) -> Option<LeadingH1<'_>> {
    let mut start = 0;
    for line in markdown.split_inclusive(is_body_line_break) {
        let end = start + line.len();
        let authored = line.trim_end_matches(is_body_line_break);
        if authored.trim().is_empty() {
            start = end;
            continue;
        }
        let body_start = if line.ends_with('\r') && markdown[end..].starts_with('\n') {
            end + 1
        } else {
            end
        };
        let (level, text) = atx_heading(authored)?;
        return (level == 1).then_some(LeadingH1 {
            text,
            start,
            end: start + authored.len(),
            body_start,
        });
    }
    None
}

/// Write a leading H1, keeping existing line endings and authored body text.
pub fn write_leading_h1(markdown: &str, title: &str, replace_existing: bool) -> String {
    let heading = format!("# {}", title.trim());
    let newline = if markdown.contains("\r\n") {
        "\r\n"
    } else {
        "\n"
    };
    if replace_existing && let Some(previous) = leading_h1(markdown) {
        let suffix = if previous.end == markdown.len() {
            newline
        } else {
            ""
        };
        return format!(
            "{}{heading}{suffix}{}",
            &markdown[..previous.start],
            &markdown[previous.end..]
        );
    }

    let body = if replace_existing {
        markdown
    } else {
        markdown.trim_start_matches(is_body_line_break)
    };
    let start = body
        .split_inclusive(is_body_line_break)
        .take_while(|line| line.trim().is_empty())
        .map(str::len)
        .sum::<usize>();
    if start < body.len() {
        let suffix = if !replace_existing && !body.ends_with('\n') {
            newline
        } else {
            ""
        };
        return format!(
            "{}{heading}{newline}{newline}{}{suffix}",
            &body[..start],
            &body[start..]
        );
    }
    let separator = if body.is_empty() || body.ends_with(newline) {
        ""
    } else {
        newline
    };
    format!("{body}{separator}{heading}{newline}")
}

#[uniffi::export]
pub fn set_leading_markdown_h1(markdown: String, title: String, replace_existing: bool) -> String {
    write_leading_h1(&markdown, &title, replace_existing)
}

#[derive(uniffi::Record)]
pub struct MarkdownHeadingSpan {
    pub text: String,
    pub start_utf16: u64,
    pub end_utf16: u64,
    pub body_start_utf16: u64,
}

#[uniffi::export]
pub fn leading_markdown_h1(markdown: String) -> Option<MarkdownHeadingSpan> {
    let heading = leading_h1(&markdown)?;
    Some(MarkdownHeadingSpan {
        text: heading.text.to_owned(),
        start_utf16: markdown[..heading.start].encode_utf16().count() as u64,
        end_utf16: markdown[..heading.end].encode_utf16().count() as u64,
        body_start_utf16: markdown[..heading.body_start].encode_utf16().count() as u64,
    })
}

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
    semantic: Option<ScalarValue>,
    start_line: usize,
    start_column: usize,
    value_line: Option<usize>,
}

impl FrontmatterProperty {
    fn authored_scalar(&self) -> Option<EditorAuthoredScalar> {
        let authored = self.semantic.as_ref()?;
        let property_type = match authored.scalar_type() {
            ScalarType::String => FfiPropertyType::String,
            ScalarType::Boolean => FfiPropertyType::Boolean,
            ScalarType::Integer | ScalarType::Float => FfiPropertyType::Number,
            _ => return None,
        };
        Some(EditorAuthoredScalar {
            value: authored.value().to_owned(),
            property_type,
        })
    }

    fn semantic_text(&self) -> Option<&str> {
        self.semantic
            .as_ref()
            .filter(|value| value.scalar_type() == ScalarType::String)
            .map(ScalarValue::value)
    }

    fn semantic_scalar(&self) -> Option<String> {
        if let Some(text) = self.semantic_text() {
            return Some(text.to_owned());
        }
        self.scalar_value().or_else(|| {
            self.semantic.as_ref().map(|value| {
                if value.scalar_type() == ScalarType::Null {
                    String::new()
                } else {
                    value.value().to_owned()
                }
            })
        })
    }

    fn editable_scalar(&self) -> Option<String> {
        if self.value_line != Some(self.start_line) {
            return None;
        }
        self.scalar_value()
    }

    fn scalar_value(&self) -> Option<String> {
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
    Absent {
        header: Option<std::sync::Arc<EditorFrontmatterHeader>>,
        body: String,
    },
    Opaque,
    Parsed {
        header: std::sync::Arc<EditorFrontmatterHeader>,
        body: String,
        document_kind: Option<DocumentKind>,
        is_archived: bool,
        properties: Vec<EditorFrontmatterProperty>,
        can_edit_properties: bool,
        template: Option<NoteTemplateSource>,
    },
}

#[derive(uniffi::Object)]
pub struct EditorFrontmatterHeader {
    source: String,
    separator: String,
    can_edit_structured_properties: bool,
}

#[uniffi::export]
impl EditorFrontmatterHeader {
    pub fn can_edit_structured_properties(&self) -> bool {
        self.can_edit_structured_properties
    }

    pub fn display_source(&self) -> String {
        self.source.clone()
    }

    pub fn body_offset_utf16(&self) -> u64 {
        self.source.encode_utf16().count() as u64
    }

    pub fn replacing_body(&self, body: String) -> String {
        assemble_body(&self.source, &self.separator, &body)
    }
}

fn assemble_body(prefix: &str, separator: &str, body: &str) -> String {
    let separator = if body.is_empty() { "" } else { separator };
    format!("{prefix}{separator}{body}")
}

#[derive(uniffi::Record)]
pub struct EditorFrontmatterProperty {
    pub key: String,
    pub value: Option<String>,
    pub searchable_value: Option<String>,
    pub text: Option<String>,
    pub authored_scalar: Option<EditorAuthoredScalar>,
}

#[derive(uniffi::Record)]
pub struct EditorAuthoredScalar {
    pub value: String,
    pub property_type: FfiPropertyType,
}

pub enum FrontmatterScalar {
    Text(String),
    Boolean(bool),
    Number(Number),
    Null,
}

impl FrontmatterScalar {
    fn as_json(&self) -> JsonValue {
        match self {
            Self::Text(value) => JsonValue::String(value.clone()),
            Self::Number(value) => JsonValue::Number(value.clone()),
            Self::Boolean(value) => JsonValue::Bool(*value),
            Self::Null => JsonValue::Null,
        }
    }

    fn from_json_argument(value: &JsonValue) -> Result<Self> {
        match value {
            JsonValue::Bool(value) => Ok(Self::Boolean(*value)),
            JsonValue::Number(value) => Ok(Self::Number(value.clone())),
            JsonValue::String(value) => Ok(Self::Text(value.clone())),
            JsonValue::Null => Ok(Self::Null),
            JsonValue::Array(_) | JsonValue::Object(_) => bail!(
                "frontmatter properties must be single-line scalars (strings, numbers, or booleans); put tags as #tags in the note body"
            ),
        }
    }

    fn from_resolved_scalar(scalar: &ScalarValue) -> Self {
        let text = || Self::Text(scalar.value().to_owned());
        match scalar.scalar_type() {
            ScalarType::Null => Self::Null,
            ScalarType::Boolean => scalar.to_bool().map_or_else(text, Self::Boolean),
            ScalarType::Integer => scalar
                .to_i64()
                .map(Number::from)
                .or_else(|| scalar.value().parse::<u64>().ok().map(Number::from))
                .map_or_else(text, Self::Number),
            ScalarType::Float => scalar
                .to_f64()
                .and_then(Number::from_f64)
                .map_or_else(text, Self::Number),
            _ => text(),
        }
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
    pub fn body(&self) -> &'a str {
        self.body
    }

    pub fn has_frontmatter(&self) -> bool {
        !self.prefix.is_empty()
    }

    pub fn body_start(&self) -> usize {
        self.original.len() - self.body.len()
    }

    pub fn body_start_line(&self) -> usize {
        if self.has_frontmatter() {
            self.original[..self.body_start()].lines().count()
        } else {
            0
        }
    }

    /// Reassemble a body edit whose text already includes the original leading spacing.
    pub fn replacing_body_verbatim(&self, body: &str) -> String {
        let prefix = &self.original[..self.body_start()];
        let separator = if self.has_frontmatter() && !prefix.ends_with('\n') {
            self.newline
        } else {
            ""
        };
        assemble_body(prefix, separator, body)
    }

    /// Replace the body while preserving the original BOM, YAML, and header spacing.
    pub fn replacing_body(&self, body: &str) -> String {
        let (prefix, separator, _) = self.body_envelope();
        assemble_body(prefix, separator, body)
    }

    fn body_envelope(&self) -> (&'a str, &'a str, &'a str) {
        if !self.has_frontmatter() {
            return (self.bom, "", self.body);
        }
        let blank_bytes = self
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
        let body = &self.body[blank_bytes..];
        let prefix = &self.original[..self.original.len() - body.len()];
        let separator = if prefix.ends_with('\n') {
            ""
        } else {
            self.newline
        };
        (prefix, separator, body)
    }

    fn semantic_properties(&self) -> Option<Vec<FrontmatterProperty>> {
        let properties = self.properties().ok()?;
        properties
            .iter()
            .all(|property| is_valid_frontmatter_key_str(&property.key))
            .then_some(properties)
    }

    fn has_editable_layout(&self, properties: &[FrontmatterProperty]) -> bool {
        !self
            .document
            .as_mapping()
            .is_some_and(|mapping| mapping.is_flow_style())
            && properties.iter().all(|property| property.start_column == 1)
            && properties
                .windows(2)
                .all(|pair| pair[0].start_line < pair[1].start_line)
    }

    fn has_structured_editing_layout(&self, properties: &[FrontmatterProperty]) -> bool {
        self.document
            .as_mapping()
            .is_some_and(|mapping| mapping.is_flow_style())
            || self.has_editable_layout(properties)
    }

    pub fn properties(&self) -> Result<Vec<FrontmatterProperty>> {
        let Some(mapping) = self.document.as_mapping() else {
            return Ok(Vec::new());
        };
        let mut keys = BTreeSet::new();
        let anchors = std::cell::OnceCell::new();
        mapping
            .iter()
            .map(|(key, value)| {
                let key = key.as_scalar().context("frontmatter keys must be scalar")?;
                let position = key.start_position(self.yaml);
                let key = key.as_string();
                let id = normalize_property_key_str(&key);
                ensure!(
                    !id.is_empty() && keys.insert(id),
                    "frontmatter contains empty or duplicate property keys"
                );
                let yaml = value.to_string().trim().to_owned();
                let scalar = value.as_scalar();
                let resolved = match value.as_alias() {
                    Some(alias) => anchors
                        .get_or_init(|| self.document.build_anchor_registry())
                        .resolve_alias(alias)
                        .ok(),
                    None => Some(value.clone()),
                };
                let semantic = resolved
                    .filter(|node| {
                        node.as_scalar().is_some()
                            || node.as_tagged().is_some_and(|tag| tag.value().is_some())
                    })
                    .and_then(|node| {
                        let decoded = YamlValue::cast(node.as_node()?.clone()).ok()??;
                        decoded.as_scalar().cloned()
                    });
                let value_line = scalar
                    .as_ref()
                    .map(|value| value.start_position(self.yaml).line);
                let value = scalar
                    .filter(|_| {
                        !yaml.contains(['\r', '\n']) && !yaml.starts_with(['|', '>', '&', '*'])
                    })
                    .and_then(|_| {
                        semantic
                            .as_ref()
                            .map(FrontmatterScalar::from_resolved_scalar)
                    });
                Ok(FrontmatterProperty {
                    key,
                    yaml,
                    value,
                    semantic,
                    start_line: position.line,
                    start_column: position.column,
                    value_line,
                })
            })
            .collect()
    }

    /// Project editable values for property reads, with authored YAML for opaque values.
    pub fn argument_properties(&self) -> Result<Vec<(FrontmatterProperty, JsonValue)>> {
        let properties = self.properties()?;
        let mut variables = self.authored_template_variables(&properties);
        Ok(properties
            .into_iter()
            .map(|property| {
                let value = match &property.value {
                    Some(FrontmatterScalar::Number(_))
                        if property.yaml.len() > 1
                            && property.yaml.starts_with('0')
                            && property.yaml.bytes().all(|byte| byte.is_ascii_digit()) =>
                    {
                        JsonValue::String(property.yaml.clone())
                    }
                    Some(scalar) => scalar.as_json(),
                    None if is_template_variables_key_str(&property.key) => variables
                        .take()
                        .unwrap_or_else(|| JsonValue::String(property.yaml.clone())),
                    None => JsonValue::String(property.yaml.clone()),
                };
                (property, value)
            })
            .collect())
    }

    pub fn argument_properties_map(&self) -> Result<BTreeMap<String, JsonValue>> {
        Ok(self
            .argument_properties()?
            .into_iter()
            .map(|(property, value)| (property.key, value))
            .collect())
    }

    /// Replace or remove an existing property, or append a new scalar row.
    pub fn changing_property(self, key: &str, value: Option<&FrontmatterScalar>) -> Result<String> {
        let properties = self.properties()?;
        let existing = property_matching(&properties, key);
        let key = if existing.is_none() && value.is_some() {
            plain_property_argument_key(key)?
        } else {
            key
        };
        let scalar = value.map(FrontmatterScalar::encoded).transpose()?;
        self.changing_encoded_property(key.trim(), existing, None, scalar.as_deref(), true)
    }

    fn changing_encoded_property(
        self,
        key: &str,
        existing: Option<&FrontmatterProperty>,
        rename_to: Option<&str>,
        value: Option<&str>,
        blank_after_new_header: bool,
    ) -> Result<String> {
        let key = rename_to
            .or(existing.map(|property| property.key.as_str()))
            .unwrap_or(key);
        ensure!(
            is_valid_frontmatter_key_str(key),
            "invalid frontmatter key {key:?}"
        );
        let mapping = self.document.as_mapping();
        let yaml = match (value, existing) {
            (Some(value), Some(existing)) => {
                let mapping = mapping.context("frontmatter mapping disappeared")?;
                if existing.key != key {
                    ensure!(
                        mapping.rename_key(existing.key.as_str(), key),
                        "property could not be renamed"
                    );
                }
                let decoded: Document = format!("value: {value}\n").parse()?;
                mapping.set(key, decoded.get("value").context("invalid property value")?);
                self.document.to_string()
            }
            (Some(value), None) => {
                if let Some(mapping) = mapping.filter(|mapping| mapping.is_flow_style()) {
                    let decoded: Document = format!("value: {value}\n").parse()?;
                    mapping.set(key, decoded.get("value").context("invalid property value")?);
                    self.document.to_string()
                } else {
                    let key = encode_key(key)?;
                    format!("{}{key}: {value}{}", self.yaml, self.newline)
                }
            }
            (None, Some(existing)) => {
                mapping
                    .context("frontmatter mapping disappeared")?
                    .remove(existing.key.as_str())
                    .context("property disappeared")?;
                self.document.to_string()
            }
            (None, None) => return Ok(self.original.to_owned()),
        };
        let result = self.replacing_yaml(&yaml, blank_after_new_header);
        parse_frontmatter(&result)?.properties()?;
        Ok(result)
    }

    fn replacing_yaml(&self, yaml: &str, blank_after_new_header: bool) -> String {
        if !self.has_frontmatter() {
            let newline = self.newline;
            let separator = if blank_after_new_header { newline } else { "" };
            return format!(
                "{}---{newline}{yaml}---{newline}{separator}{}",
                self.bom, self.body
            );
        }
        if matches!(yaml.trim(), "" | "{}")
            && frontmatter_opening_length(self.body.trim_start_matches(['\r', '\n'])).is_none()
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

fn property_matching<'a>(
    properties: &'a [FrontmatterProperty],
    key: &str,
) -> Option<&'a FrontmatterProperty> {
    let normalized = normalize_property_key_str(key);
    properties
        .iter()
        .find(|property| normalize_property_key_str(&property.key) == normalized)
}

/// Scalar property arguments create plain keys. Existing authored keys keep their source spelling.
fn plain_property_argument_key(key: &str) -> Result<&str> {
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

fn encode_key(key: &str) -> Result<String> {
    ensure!(
        is_valid_frontmatter_key_str(key),
        "invalid frontmatter key {key:?}"
    );
    let word = |character: char| {
        character.is_alphanumeric()
            || character == '_'
            || unicode_normalization::char::is_combining_mark(character)
    };
    let mut characters = key.chars();
    if key.trim() == key
        && characters.next().is_some_and(word)
        && characters.all(|character| word(character) || matches!(character, ' ' | '.' | '-'))
    {
        return Ok(key.to_owned());
    }
    Ok(serde_json::to_string(key)?)
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, uniffi::Enum)]
pub enum DocumentKind {
    #[default]
    Note,
    Contact,
    View,
    Template,
}

const DOCUMENT_KINDS: &[(DocumentKind, &str)] = &[
    (DocumentKind::Note, "note"),
    (DocumentKind::Contact, "contact"),
    (DocumentKind::View, "view"),
    (DocumentKind::Template, "template"),
];

impl DocumentKind {
    pub(crate) fn from_token(token: &str) -> Option<Self> {
        DOCUMENT_KINDS
            .iter()
            .find_map(|&(kind, name)| (token == name).then_some(kind))
    }

    fn from_type(value: &str) -> Self {
        Self::from_token(&value.trim().to_ascii_lowercase()).unwrap_or_default()
    }

    pub(crate) fn as_str(&self) -> &'static str {
        DOCUMENT_KINDS
            .iter()
            .find_map(|&(kind, token)| (kind == *self).then_some(token))
            .expect("document kinds have canonical tokens")
    }
}

#[uniffi::export]
pub fn document_kind_tokens() -> std::collections::HashMap<String, DocumentKind> {
    DOCUMENT_KINDS
        .iter()
        .map(|&(kind, token)| (token.to_owned(), kind))
        .collect()
}

fn semantic_document_kind(properties: &[FrontmatterProperty]) -> Option<DocumentKind> {
    let Some(property) = property_matching(properties, "type") else {
        return Some(DocumentKind::Note);
    };
    if let Some(text) = property.semantic_text() {
        return Some(DocumentKind::from_type(text));
    }
    (property.semantic.is_some() || property.value.is_some()).then_some(DocumentKind::Note)
}

fn semantic_archive_flag(properties: &[FrontmatterProperty]) -> bool {
    property_matching(properties, "archived")
        .and_then(FrontmatterProperty::semantic_scalar)
        .is_some_and(|value| value.trim().eq_ignore_ascii_case("true"))
}

pub(crate) struct FrontmatterMetadata<'a> {
    pub(crate) kind: Option<DocumentKind>,
    pub(crate) is_archived: bool,
    pub(crate) body: &'a str,
    pub(crate) properties: Vec<(String, String)>,
}

/// Project document metadata and keep uncertain documents in the query candidate set.
pub(crate) fn frontmatter_metadata(markdown: &str) -> FrontmatterMetadata<'_> {
    let uncertain = || FrontmatterMetadata {
        kind: None,
        is_archived: false,
        body: markdown,
        properties: Vec::new(),
    };
    let Ok(header) = parse_frontmatter(markdown) else {
        return if split_verbatim_frontmatter(markdown).0.is_empty() {
            FrontmatterMetadata {
                kind: Some(DocumentKind::Note),
                is_archived: false,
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
    let kind = semantic_document_kind(&properties);
    let is_archived = semantic_archive_flag(&properties);
    let mut scalars = Vec::new();
    for property in properties {
        let key = normalize_property_key_str(&property.key);
        let Some(value) = property.semantic_scalar() else {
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
        is_archived,
        body: header.body(),
        properties: scalars,
    }
}

/// Render the typed properties of a new note with the standard initial separator.
pub fn render_frontmatter(properties: &BTreeMap<String, JsonValue>) -> Result<String> {
    let mut keys = BTreeSet::new();
    for (key, _) in properties.iter().filter(|(_, value)| !value.is_null()) {
        let key = plain_property_argument_key(key)?;
        ensure!(
            keys.insert(normalize_property_key_str(key)),
            "duplicate frontmatter property key {key:?} (keys are case-insensitive)"
        );
    }
    parse_frontmatter("")?.changing_argument_properties(properties)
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

/// Parse a header and reject malformed or duplicate property keys before returning it.
pub fn parse_validated_frontmatter(markdown: &str) -> Result<FrontmatterSource<'_>> {
    let frontmatter = parse_frontmatter(markdown)?;
    frontmatter.properties()?;
    Ok(frontmatter)
}

/// A body-only argument cannot begin with a frontmatter fence unless a header already protects a thematic break.
pub fn body_argument_has_frontmatter(markdown: &str, allow_thematic_break: bool) -> bool {
    let trimmed = markdown
        .strip_prefix('\u{feff}')
        .unwrap_or(markdown)
        .trim_start();
    let mut lines = trimmed.lines();
    if lines.next() != Some("---") {
        return false;
    }
    if !allow_thematic_break {
        return true;
    }
    let mut saw_content = false;
    for line in lines {
        if matches!(line, "---" | "...") && saw_content {
            return true;
        }
        if line.trim().is_empty() && !saw_content {
            return false;
        }
        if let Some((key, _)) = line.split_once(':')
            && !key.trim().is_empty()
            && !key.contains(' ')
        {
            return true;
        }
        saw_content |= !line.trim().is_empty();
    }
    false
}

fn editor_property(property: &FrontmatterProperty) -> EditorFrontmatterProperty {
    EditorFrontmatterProperty {
        key: property.key.clone(),
        value: property.editable_scalar(),
        searchable_value: property.semantic_scalar(),
        text: property.semantic_text().map(str::to_owned),
        authored_scalar: property.authored_scalar(),
    }
}

fn yaml_json(value: YamlValue) -> Option<JsonValue> {
    match value {
        YamlValue::Scalar(scalar) => {
            Some(FrontmatterScalar::from_resolved_scalar(&scalar).as_json())
        }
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

const TEMPLATE_VARIABLES_KEY: &str = "vars";

enum ArgumentProperty {
    Scalar(FrontmatterScalar),
    Variables(Vec<TemplateVariableDefinition>),
}

fn parse_argument_property(key: &str, value: &JsonValue) -> Result<ArgumentProperty> {
    if is_template_variables_key_str(key) && value.is_array() {
        return parse_template_variables(value, true).map(ArgumentProperty::Variables);
    }
    FrontmatterScalar::from_json_argument(value).map(ArgumentProperty::Scalar)
}

/// Validate the property argument before the caller opens a note.
pub fn validate_property_argument(key: &str, value: &JsonValue) -> Result<()> {
    parse_argument_property(key, value).map(drop)
}

fn is_template_variables_key_str(key: &str) -> bool {
    normalize_property_key_str(key) == TEMPLATE_VARIABLES_KEY
}

#[uniffi::export]
pub fn reserves_template_variables_key(kind: DocumentKind, key: String) -> bool {
    reserves_template_variables_key_str(kind, &key)
}

fn reserves_template_variables_key_str(kind: DocumentKind, key: &str) -> bool {
    kind == DocumentKind::Template && is_template_variables_key_str(key)
}

fn variable_identifier(name: &str) -> Option<String> {
    let name = name.trim();
    let valid = !name.is_empty()
        && name.chars().all(|character| {
            character.is_alphanumeric()
                || unicode_normalization::char::is_combining_mark(character)
                || matches!(character, '_' | '-')
        });
    valid.then(|| name.to_lowercase().nfc().collect())
}

#[uniffi::export]
pub fn template_variable_identifier(name: String) -> Option<String> {
    variable_identifier(&name)
}

#[derive(uniffi::Record)]
pub struct TemplateBindings {
    pub anchor_title: String,
    pub anchor_slug: String,
    pub user_name: String,
    pub unix_seconds: i64,
    pub utc_offset_seconds: i32,
    pub variables: HashMap<String, String>,
}

struct TemplateValues {
    built_ins: HashMap<&'static str, String>,
    variables: HashMap<String, String>,
}

impl From<TemplateBindings> for TemplateValues {
    fn from(bindings: TemplateBindings) -> Self {
        use time::{OffsetDateTime, UtcOffset};

        let utc = OffsetDateTime::from_unix_timestamp(bindings.unix_seconds)
            .unwrap_or(OffsetDateTime::UNIX_EPOCH);
        let offset =
            UtcOffset::from_whole_seconds(bindings.utc_offset_seconds).unwrap_or(UtcOffset::UTC);
        let local = utc.checked_to_offset(offset).unwrap_or(utc);
        let date = |instant: OffsetDateTime| {
            format!(
                "{:04}-{:02}-{:02}",
                instant.year(),
                u8::from(instant.month()),
                instant.day()
            )
        };
        let datetime = format!(
            "{}T{:02}:{:02}:{:02}Z",
            date(utc),
            utc.hour(),
            utc.minute(),
            utc.second()
        );
        let variables = bindings
            .variables
            .into_iter()
            .filter_map(|(name, value)| Some((variable_identifier(&name)?, value)))
            .collect();
        Self {
            built_ins: HashMap::from([
                ("date", date(local)),
                ("datetime", datetime),
                ("parent", bindings.anchor_title),
                ("parent_slug", bindings.anchor_slug),
                ("user", bindings.user_name),
            ]),
            variables,
        }
    }
}

impl TemplateValues {
    fn substitute(&self, source: &str, user_reference: Option<&str>) -> String {
        let mut remaining = source;
        let mut rendered = String::new();
        while let Some(open) = remaining.find("{{") {
            rendered.push_str(&remaining[..open]);
            let candidate = &remaining[open + 2..];
            let close = candidate.find(['{', '}', '\r', '\n']);
            let Some(close) = close.filter(|close| candidate[*close..].starts_with("}}")) else {
                rendered.push('{');
                remaining = &remaining[open + 1..];
                continue;
            };
            let end = open + 2 + close + 2;
            let replacement = variable_identifier(&candidate[..close]).and_then(|id| {
                if let Some(value) = self.variables.get(&id) {
                    return Some(value.as_str());
                }
                if id == "user"
                    && open == 0
                    && end == source.len()
                    && rendered.is_empty()
                    && let Some(reference) = user_reference
                {
                    return Some(reference);
                }
                self.built_ins.get(id.as_str()).map(String::as_str)
            });
            rendered.push_str(replacement.unwrap_or(&remaining[open..end]));
            remaining = &remaining[end..];
        }
        rendered.push_str(remaining);
        rendered
    }

    fn render_body(&self, body: &str) -> (String, String) {
        if let Some(heading) = leading_h1(body) {
            let title = self.substitute(heading.text, None).trim().to_owned();
            return (title, self.substitute(&body[heading.body_start..], None));
        }
        (String::new(), self.substitute(body, None))
    }
}

#[uniffi::export]
pub fn substitute_template_text(
    source: String,
    bindings: TemplateBindings,
    user_reference: Option<String>,
) -> String {
    TemplateValues::from(bindings).substitute(&source, user_reference.as_deref())
}

#[derive(uniffi::Record)]
pub struct RenderedTemplateDraft {
    pub title: String,
    pub markdown: String,
    pub slug: String,
}

#[derive(uniffi::Record)]
pub struct TemplateDraftRequest {
    pub template: Option<NoteTemplateSource>,
    pub inline_body: Option<String>,
    pub title_override: Option<String>,
    pub action_title: Option<String>,
    pub fallback_name: String,
    pub properties: Vec<TemplateDraftProperty>,
}

#[uniffi::export]
pub fn render_template_draft(
    request: TemplateDraftRequest,
    bindings: TemplateBindings,
    property_context: TemplatePropertyContext,
) -> RenderedTemplateDraft {
    let bindings = TemplateValues::from(bindings);
    let template_body = request
        .template
        .as_ref()
        .map(|template| template.body.as_str())
        .unwrap_or("");
    let (mut heading, mut body) = bindings.render_body(template_body);
    if body.trim().is_empty()
        && let Some(inline) = request.inline_body
    {
        let (inline_heading, inline_body) = bindings.render_body(&inline);
        if heading.is_empty() {
            heading = inline_heading;
        }
        body = inline_body;
    }
    let action_title = request
        .action_title
        .map(|title| bindings.substitute(&title, None));
    let title = [
        request.title_override.as_deref(),
        action_title.as_deref(),
        Some(&heading),
    ]
    .into_iter()
    .flatten()
    .map(str::trim)
    .find(|title| !title.is_empty())
    .unwrap_or_default()
    .lines()
    .map(str::trim)
    .collect::<Vec<_>>()
    .join(" ");
    let template_backed = request.template.is_some();
    let mut properties = request
        .template
        .map(|template| template.properties)
        .unwrap_or_default();
    properties.extend(request.properties);
    let markdown = apply_template_draft_properties(
        write_leading_h1(&body, &title, false),
        properties,
        &bindings,
        property_context,
        template_backed,
    );
    let slug = crate::workspace_path::preferred_note_slug(&title, &request.fallback_name);
    RenderedTemplateDraft {
        title,
        markdown,
        slug,
    }
}

#[uniffi::export]
pub fn template_anchor_title(
    leaf: String,
    owner_markdown: Option<String>,
    workspace_name: Option<String>,
) -> String {
    let title = if leaf.is_empty() {
        workspace_name.as_deref().map(str::trim).unwrap_or("")
    } else {
        owner_markdown
            .as_deref()
            .and_then(|markdown| leading_h1(split_verbatim_frontmatter(markdown).1))
            .map(|heading| heading.text)
            .filter(|title| !title.is_empty())
            .unwrap_or(&leaf)
    };
    if title.is_empty() {
        "Home".to_owned()
    } else {
        title.to_owned()
    }
}

#[uniffi::export]
pub fn quick_action_fallback_name(name: String) -> String {
    let name = name.trim();
    if let Some((verb, rest)) = name.split_once(char::is_whitespace)
        && ["new", "add", "create"]
            .iter()
            .any(|prefix| verb.eq_ignore_ascii_case(prefix))
    {
        return rest.trim().to_owned();
    }
    name.to_owned()
}

#[derive(uniffi::Record)]
pub struct NoteTemplateSource {
    pub body: String,
    pub variables: Vec<TemplateVariableDefinition>,
    pub properties: Vec<TemplateDraftProperty>,
}

#[derive(uniffi::Record)]
pub struct TemplateDraftProperty {
    pub key: String,
    pub value: String,
    pub authored_type: Option<FfiPropertyType>,
}

#[derive(Default, uniffi::Record)]
pub struct PropertyInputContext {
    pub registry: HashMap<String, String>,
    pub members: Vec<MemberPropertyChoice>,
    pub known_member_references: Vec<String>,
    pub month_first: bool,
}

#[derive(Default, uniffi::Record)]
pub struct TemplatePropertyContext {
    pub input: PropertyInputContext,
    pub current_member_reference: Option<String>,
}

impl PropertyInputContext {
    fn resolve_type(&self, key: &str, value: &str) -> FfiPropertyType {
        self.registered_type(key)
            .unwrap_or_else(|| infer_property_type_str(value))
    }

    fn registered_type(&self, key: &str) -> Option<FfiPropertyType> {
        self.registry
            .get(&normalize_property_key_str(key))
            .and_then(|wire| FfiPropertyType::from_wire(wire))
    }

    fn encode(
        &self,
        value: &str,
        property_type: FfiPropertyType,
    ) -> std::result::Result<String, EditorPropertyError> {
        let normalized = match property_type {
            FfiPropertyType::EntityMember => self.resolve_member_value(value),
            FfiPropertyType::Date => normalize_property_date_str(value, self.month_first)
                .unwrap_or_else(|| value.to_owned()),
            _ => value.to_owned(),
        };
        encode_editor_scalar(&normalized, property_type)
    }

    fn resolve_member_value(&self, candidate: &str) -> String {
        if let Some((id, _)) = parse_member_reference(candidate) {
            return self
                .known_member_references
                .iter()
                .find(|reference| {
                    parse_member_reference(reference).is_some_and(|(known, _)| id == known)
                })
                .cloned()
                .unwrap_or_else(|| candidate.to_owned());
        }
        resolve_member_property_choice(candidate, &self.members)
            .unwrap_or(candidate)
            .to_owned()
    }
}

#[uniffi::export]
pub fn accepts_template_draft_property(key: String, template_backed: bool) -> bool {
    accepts_draft_property(&key, template_backed)
}

fn accepts_draft_property(key: &str, template_backed: bool) -> bool {
    if !is_valid_frontmatter_key_str(key) {
        return false;
    }
    let key = normalize_property_key_str(key);
    !(template_backed && is_template_variables_key_str(&key))
        && (key == "icon" || !is_system_property_key_str(&key))
}

fn apply_template_draft_properties(
    mut markdown: String,
    properties: Vec<TemplateDraftProperty>,
    bindings: &TemplateValues,
    context: TemplatePropertyContext,
    template_backed: bool,
) -> String {
    for property in properties {
        let key = property.key.trim();
        if !accepts_draft_property(key, template_backed) {
            continue;
        }
        let rendered = bindings.substitute(&property.value, None);
        let value = if property.authored_type.is_some() {
            rendered.as_str()
        } else {
            rendered.trim()
        };
        let authored_type = property.authored_type.filter(|kind| {
            !(*kind == FfiPropertyType::String
                && context.input.registered_type(key) == Some(FfiPropertyType::EntityMember))
        });
        let property_type = if matches!(normalize_property_key_str(key).as_str(), "type" | "icon") {
            FfiPropertyType::String
        } else {
            authored_type.unwrap_or_else(|| context.input.resolve_type(key, value))
        };
        let encoded = if value.is_empty() && property.authored_type.is_none() {
            Ok(None)
        } else if let Some(authored_type) = authored_type {
            encode_authored_scalar(value, authored_type).map(Some)
        } else {
            let member_value;
            let value = if property_type == FfiPropertyType::EntityMember {
                member_value = bindings.substitute(
                    property.value.trim(),
                    context.current_member_reference.as_deref(),
                );
                member_value.as_str()
            } else {
                value
            };
            context.input.encode(value, property_type).map(Some)
        };
        if let Ok(encoded) = encoded
            && let Ok(updated) = replace_editor_scalar(
                &markdown,
                key,
                ScalarWrite::Upsert,
                encoded.as_deref(),
                false,
            )
        {
            markdown = updated;
        }
    }
    markdown
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct TemplateVariableDefinition {
    pub name: String,
    pub label: Option<String>,
    pub default_value: Option<String>,
}

impl TemplateVariableDefinition {
    fn from_yaml(value: &JsonValue) -> Option<Self> {
        if let Some(name) = value.as_str() {
            return Some(Self {
                name: name.to_owned(),
                label: None,
                default_value: None,
            });
        }
        let fields = value.as_object()?;
        let name = fields.get("name")?.as_str()?.to_owned();
        let label = match fields.get("label") {
            None | Some(JsonValue::Null) => None,
            Some(JsonValue::String(text)) => Some(text.clone()),
            _ => return None,
        };
        let default_value = match fields.get("default") {
            None | Some(JsonValue::Null) => None,
            Some(JsonValue::String(text)) => Some(text.clone()),
            Some(value @ (JsonValue::Bool(_) | JsonValue::Number(_))) => Some(value.to_string()),
            _ => return None,
        };
        Some(Self {
            name,
            label,
            default_value,
        })
    }

    fn as_yaml(&self) -> JsonValue {
        if self.label.is_none() && self.default_value.is_none() {
            return JsonValue::String(self.name.clone());
        }
        let mut fields = serde_json::Map::new();
        fields.insert("name".into(), JsonValue::String(self.name.clone()));
        if let Some(label) = &self.label {
            fields.insert("label".into(), JsonValue::String(label.clone()));
        }
        if let Some(default) = &self.default_value {
            fields.insert("default".into(), JsonValue::String(default.clone()));
        }
        JsonValue::Object(fields)
    }
}

fn clean_template_variables(
    variables: impl IntoIterator<Item = TemplateVariableDefinition>,
) -> Vec<TemplateVariableDefinition> {
    let clean_text = |text: String| {
        let trimmed = text.trim();
        (!trimmed.is_empty()).then(|| trimmed.to_owned())
    };
    let mut seen = BTreeSet::new();
    variables
        .into_iter()
        .filter_map(|variable| {
            let name = variable.name.trim();
            if !seen.insert(variable_identifier(name)?) {
                return None;
            }
            Some(TemplateVariableDefinition {
                name: name.to_owned(),
                label: variable.label.and_then(clean_text),
                default_value: variable.default_value.and_then(clean_text),
            })
        })
        .collect()
}

fn parse_template_variables(
    value: &JsonValue,
    strict: bool,
) -> Result<Vec<TemplateVariableDefinition>> {
    let items = value
        .as_array()
        .context("template vars must be a YAML list")?;
    if strict {
        ensure!(
            items
                .iter()
                .all(|item| item.as_object().is_none_or(|fields| {
                    fields
                        .keys()
                        .all(|key| matches!(key.as_str(), "name" | "label" | "default"))
                })),
            "template variable mappings accept only name, label, and default"
        );
    }
    let variables = clean_template_variables(
        items
            .iter()
            .filter_map(TemplateVariableDefinition::from_yaml),
    );
    ensure!(
        !strict || variables.len() == items.len(),
        "template vars must have unique nonempty names containing letters, numbers, underscores, or hyphens"
    );
    Ok(variables)
}

/// Parse a Markdown note for native editing using the same metadata as search.
#[uniffi::export]
pub fn editor_frontmatter(markdown: String) -> EditorFrontmatter {
    let Ok(header) = parse_frontmatter(&markdown) else {
        return EditorFrontmatter::Opaque;
    };
    let (prefix, separator, body) = header.body_envelope();
    if !header.has_frontmatter() {
        return EditorFrontmatter::Absent {
            header: (!prefix.is_empty()).then(|| {
                std::sync::Arc::new(EditorFrontmatterHeader {
                    source: prefix.to_owned(),
                    separator: separator.to_owned(),
                    can_edit_structured_properties: true,
                })
            }),
            body: if prefix.is_empty() {
                markdown
            } else {
                body.to_owned()
            },
        };
    }
    let Some(properties) = header.semantic_properties() else {
        return EditorFrontmatter::Opaque;
    };
    EditorFrontmatter::Parsed {
        header: std::sync::Arc::new(EditorFrontmatterHeader {
            source: prefix.to_owned(),
            separator: separator.to_owned(),
            can_edit_structured_properties: header.has_structured_editing_layout(&properties),
        }),
        body: body.to_owned(),
        document_kind: semantic_document_kind(&properties),
        is_archived: semantic_archive_flag(&properties),
        properties: properties.iter().map(editor_property).collect(),
        can_edit_properties: header.has_editable_layout(&properties),
        template: note_template_source(&header, body, &properties),
    }
}

fn note_template_source(
    header: &FrontmatterSource<'_>,
    body: &str,
    properties: &[FrontmatterProperty],
) -> Option<NoteTemplateSource> {
    if semantic_document_kind(properties) != Some(DocumentKind::Template) {
        return None;
    }
    let variables = header.template_variables(properties);
    let target_type = property_matching(properties, "note_type")
        .and_then(FrontmatterProperty::authored_scalar)
        .map(|scalar| scalar.value);
    let icon = property_matching(properties, "icon")
        .and_then(FrontmatterProperty::semantic_scalar)
        .map(|value| value.trim().to_owned())
        .filter(|value| !value.is_empty());
    let mut draft_properties = Vec::new();
    if let Some(value) = &target_type {
        draft_properties.push(TemplateDraftProperty {
            key: "type".to_owned(),
            value: value.clone(),
            authored_type: None,
        });
    }
    if let Some(value) = icon {
        draft_properties.push(TemplateDraftProperty {
            key: "icon".to_owned(),
            value,
            authored_type: None,
        });
    }
    for property in properties {
        let key = normalize_property_key_str(&property.key);
        if matches!(key.as_str(), "type" | "note_type" | "icon")
            || !accepts_draft_property(&key, true)
        {
            continue;
        }
        if let Some(scalar) = property.authored_scalar() {
            draft_properties.push(TemplateDraftProperty {
                key: property.key.clone(),
                value: scalar.value,
                authored_type: Some(scalar.property_type),
            });
        }
    }
    Some(NoteTemplateSource {
        body: body.to_owned(),
        variables,
        properties: draft_properties,
    })
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum EditorPropertyError {
    #[error("frontmatter cannot be edited")]
    Unavailable,
    #[error("property already exists")]
    DuplicateKey,
    #[error("property does not exist")]
    MissingProperty,
    #[error("property value cannot be edited as a scalar")]
    UnsupportedProperty,
    #[error("this property requires the template variable editor")]
    ReservedProperty,
}

enum ScalarWrite<'a> {
    Insert,
    Replace(&'a str),
    Upsert,
}

#[uniffi::export]
pub fn editor_set_typed_frontmatter(
    markdown: String,
    key: String,
    replacing_key: Option<String>,
    value: Option<String>,
    context: PropertyInputContext,
) -> std::result::Result<String, EditorPropertyError> {
    let encoded = value
        .as_deref()
        .map(|value| context.encode(value, context.resolve_type(&key, value)))
        .transpose()?;
    let replacing_key = replacing_key
        .as_deref()
        .or_else(|| value.is_none().then_some(key.as_str()));
    replace_editor_scalar(
        &markdown,
        &key,
        replacing_key.map_or(ScalarWrite::Insert, ScalarWrite::Replace),
        encoded.as_deref(),
        false,
    )
}

/// Update a scalar property using the same lossless writer as the CLI.
#[uniffi::export]
pub fn editor_set_scalar_frontmatter(
    markdown: String,
    key: String,
    replacing_key: Option<String>,
    value: Option<String>,
    property_type: FfiPropertyType,
    allows_structured_replacement: bool,
) -> std::result::Result<String, EditorPropertyError> {
    let encoded = value
        .map(|value| encode_editor_scalar(&value, property_type))
        .transpose()?;
    replace_editor_scalar(
        &markdown,
        &key,
        replacing_key
            .as_deref()
            .map_or(ScalarWrite::Insert, ScalarWrite::Replace),
        encoded.as_deref(),
        allows_structured_replacement,
    )
}

fn encode_authored_scalar(
    value: &str,
    property_type: FfiPropertyType,
) -> std::result::Result<String, EditorPropertyError> {
    match property_type {
        FfiPropertyType::Number | FfiPropertyType::Boolean => {
            if value.contains(['\n', '\r']) {
                return Err(EditorPropertyError::UnsupportedProperty);
            }
            let yaml: Document = format!("value: {value}\n")
                .parse()
                .map_err(|_| EditorPropertyError::UnsupportedProperty)?;
            let decoded = yaml
                .get_resolved("value")
                .map_err(|_| EditorPropertyError::UnsupportedProperty)?;
            let Some(YamlValue::Scalar(scalar)) = decoded else {
                return Err(EditorPropertyError::UnsupportedProperty);
            };
            if !matches!(
                (property_type, scalar.scalar_type()),
                (FfiPropertyType::Boolean, ScalarType::Boolean)
                    | (
                        FfiPropertyType::Number,
                        ScalarType::Integer | ScalarType::Float
                    )
            ) {
                return Err(EditorPropertyError::UnsupportedProperty);
            }
            Ok(scalar.value().to_owned())
        }
        other => encode_editor_scalar(value, other),
    }
}

fn encode_editor_scalar(
    value: &str,
    property_type: FfiPropertyType,
) -> std::result::Result<String, EditorPropertyError> {
    format_property_yaml_scalar_str(value, property_type)
        .map_or_else(|| serde_json::to_string(value), Ok)
        .map_err(|_| EditorPropertyError::Unavailable)
}

fn template_variables_property(properties: &[FrontmatterProperty], key: &str) -> bool {
    semantic_document_kind(properties)
        .is_some_and(|kind| reserves_template_variables_key_str(kind, key))
}

fn replace_editor_scalar(
    markdown: &str,
    key: &str,
    write: ScalarWrite<'_>,
    encoded: Option<&str>,
    allows_structured_replacement: bool,
) -> std::result::Result<String, EditorPropertyError> {
    let header = parse_frontmatter(markdown).map_err(|_| EditorPropertyError::Unavailable)?;
    let properties = header
        .semantic_properties()
        .ok_or(EditorPropertyError::Unavailable)?;
    if !header.has_editable_layout(&properties) {
        return Err(EditorPropertyError::Unavailable);
    }
    if template_variables_property(&properties, key)
        || matches!(write, ScalarWrite::Replace(key) if template_variables_property(&properties, key))
    {
        return Err(EditorPropertyError::ReservedProperty);
    }
    let matching = property_matching(&properties, key);
    let (existing, new_key) = match write {
        ScalarWrite::Insert => (None, None),
        ScalarWrite::Replace(old_key) => {
            let existing = property_matching(&properties, old_key)
                .ok_or(EditorPropertyError::MissingProperty)?;
            (Some(existing), Some(key))
        }
        ScalarWrite::Upsert => (matching, None),
    };
    if existing.is_some_and(|property| property.editable_scalar().is_none())
        && !allows_structured_replacement
    {
        return Err(EditorPropertyError::UnsupportedProperty);
    }
    if matching
        .is_some_and(|property| !existing.is_some_and(|existing| existing.key == property.key))
    {
        return Err(EditorPropertyError::DuplicateKey);
    }
    header
        .changing_encoded_property(key, existing, new_key, encoded, false)
        .map_err(|_| EditorPropertyError::Unavailable)
}

impl FrontmatterSource<'_> {
    fn template_variables(
        &self,
        properties: &[FrontmatterProperty],
    ) -> Vec<TemplateVariableDefinition> {
        self.authored_template_variables(properties)
            .and_then(|value| parse_template_variables(&value, false).ok())
            .unwrap_or_default()
    }

    fn authored_template_variables(&self, properties: &[FrontmatterProperty]) -> Option<JsonValue> {
        if semantic_document_kind(properties) != Some(DocumentKind::Template) {
            return None;
        }
        let property = property_matching(properties, TEMPLATE_VARIABLES_KEY)?;
        let resolved = self.document.get_resolved(property.key.as_str()).ok()??;
        let value = yaml_json(resolved)?;
        value.is_array().then_some(value)
    }

    fn changing_template_variables(
        self,
        variables: &[TemplateVariableDefinition],
    ) -> Result<String> {
        let properties = self
            .semantic_properties()
            .context("template frontmatter is unavailable")?;
        ensure!(
            semantic_document_kind(&properties) == Some(DocumentKind::Template),
            "vars can only be written as a list on a template note"
        );
        ensure!(
            self.has_structured_editing_layout(&properties),
            "template frontmatter layout cannot be edited"
        );
        let existing = property_matching(&properties, TEMPLATE_VARIABLES_KEY);
        let encoded = (!variables.is_empty()).then(|| {
            JsonValue::Array(
                variables
                    .iter()
                    .map(TemplateVariableDefinition::as_yaml)
                    .collect(),
            )
            .to_string()
        });
        self.changing_encoded_property(
            TEMPLATE_VARIABLES_KEY,
            existing,
            None,
            encoded.as_deref(),
            false,
        )
    }

    pub fn changing_argument_property(
        self,
        key: &str,
        value: Option<&JsonValue>,
    ) -> Result<String> {
        let argument = value
            .map(|value| parse_argument_property(key, value))
            .transpose()?;
        let scalar = match argument {
            Some(ArgumentProperty::Variables(variables)) => {
                return self.changing_template_variables(&variables);
            }
            Some(ArgumentProperty::Scalar(scalar)) => Some(scalar),
            None => None,
        };
        if is_template_variables_key_str(key)
            && self
                .semantic_properties()
                .is_some_and(|properties| template_variables_property(&properties, key))
        {
            ensure!(scalar.is_none(), "template vars must be a YAML list");
            return self.changing_template_variables(&[]);
        }
        self.changing_property(key, scalar.as_ref())
    }

    pub fn changing_argument_properties(
        &self,
        properties: &BTreeMap<String, JsonValue>,
    ) -> Result<String> {
        let mut current = self.original.to_owned();
        // Variable lists depend on the document kind after scalar changes.
        let (variables, scalars): (Vec<_>, Vec<_>) = properties
            .iter()
            .partition(|(key, _)| is_template_variables_key_str(key));
        for (key, value) in scalars.into_iter().chain(variables) {
            current = parse_frontmatter(&current)?
                .changing_argument_property(key, (!value.is_null()).then_some(value))?;
        }
        Ok(current)
    }
}

#[uniffi::export]
pub fn write_template_variables(
    markdown: String,
    variables: Vec<TemplateVariableDefinition>,
) -> Option<String> {
    let header = parse_frontmatter(&markdown).ok()?;
    let count = variables.len();
    let variables = clean_template_variables(variables);
    if variables.len() != count {
        return None;
    }
    header.changing_template_variables(&variables).ok()
}

fn is_hashtag_trailing_punct(c: char) -> bool {
    matches!(c, '.' | ',' | ';' | ':' | '!' | '?')
}

fn excluded_hashtag_ranges(chars: &[char]) -> Vec<(usize, usize)> {
    let len = chars.len();
    let mut ranges = Vec::new();

    // Inline code spans: `[^`\r\n]+`
    let mut i = 0;
    while i < len {
        if chars[i] == '`' {
            let mut j = i + 1;
            while j < len && chars[j] != '`' && chars[j] != '\r' && chars[j] != '\n' {
                j += 1;
            }
            if j < len && chars[j] == '`' && j > i + 1 {
                ranges.push((i, j + 1));
                i = j + 1;
                continue;
            }
        }
        i += 1;
    }

    // Markdown link destinations: ]([^)\r\n]+)
    let mut i = 0;
    while i + 2 < len {
        if chars[i] == ']' && chars[i + 1] == '(' {
            let mut j = i + 2;
            while j < len && chars[j] != ')' && chars[j] != '\r' && chars[j] != '\n' {
                j += 1;
            }
            if j < len && chars[j] == ')' && j > i + 2 {
                ranges.push((i, j + 1));
                i = j + 1;
                continue;
            }
        }
        i += 1;
    }

    // Bare URLs: https?://\S+ (ASCII case-insensitive)
    let mut i = 0;
    while i + 7 < len {
        let prefix_len = if chars[i..].len() >= 8
            && chars[i].eq_ignore_ascii_case(&'h')
            && chars[i + 1].eq_ignore_ascii_case(&'t')
            && chars[i + 2].eq_ignore_ascii_case(&'t')
            && chars[i + 3].eq_ignore_ascii_case(&'p')
            && chars[i + 4].eq_ignore_ascii_case(&'s')
            && chars[i + 5] == ':'
            && chars[i + 6] == '/'
            && chars[i + 7] == '/'
        {
            Some(8)
        } else if chars[i].eq_ignore_ascii_case(&'h')
            && chars[i + 1].eq_ignore_ascii_case(&'t')
            && chars[i + 2].eq_ignore_ascii_case(&'t')
            && chars[i + 3].eq_ignore_ascii_case(&'p')
            && chars[i + 4] == ':'
            && chars[i + 5] == '/'
            && chars[i + 6] == '/'
        {
            Some(7)
        } else {
            None
        };
        if let Some(plen) = prefix_len {
            let mut j = i + plen;
            while j < len && !chars[j].is_whitespace() {
                j += 1;
            }
            if j > i + plen {
                ranges.push((i, j));
                i = j;
                continue;
            }
        }
        i += 1;
    }

    ranges
}

#[derive(uniffi::Record)]
pub struct NoteHashtagSpan {
    pub utf16_start: u64,
    pub utf16_length: u64,
    pub tag: String,
}

#[uniffi::export]
pub fn note_hashtag_spans(body: String) -> Vec<NoteHashtagSpan> {
    hashtag_spans(&body)
}

pub(crate) fn hashtag_spans(body: &str) -> Vec<NoteHashtagSpan> {
    if !body.contains('#') {
        return Vec::new();
    }
    let chars: Vec<char> = body.chars().collect();
    let mut offsets = Vec::with_capacity(chars.len() + 1);
    offsets.push(0u64);
    for c in &chars {
        offsets.push(offsets.last().copied().unwrap_or_default() + c.len_utf16() as u64);
    }
    let len = chars.len();
    let excluded = excluded_hashtag_ranges(&chars);
    let mut ordered = Vec::new();
    let mut i = 0;
    while i < len {
        if chars[i] == '#' {
            let valid_before = i == 0
                || chars[i - 1].is_whitespace()
                || matches!(chars[i - 1], '(' | '[' | '{' | ',' | ':' | ';');
            if valid_before && i + 1 < len && chars[i + 1].is_alphanumeric() {
                let mut end = i + 1;
                while end < len && !chars[end].is_whitespace() {
                    end += 1;
                }
                let mut tag_end = end;
                while tag_end > i + 1 && is_hashtag_trailing_punct(chars[tag_end - 1]) {
                    tag_end -= 1;
                }
                if i > 0 {
                    let close = match chars[i - 1] {
                        '(' => Some(')'),
                        '[' => Some(']'),
                        '{' => Some('}'),
                        _ => None,
                    };
                    if let Some(c) = close
                        && tag_end > i + 1
                        && chars[tag_end - 1] == c
                    {
                        tag_end -= 1;
                        while tag_end > i + 1 && is_hashtag_trailing_punct(chars[tag_end - 1]) {
                            tag_end -= 1;
                        }
                    }
                }
                if tag_end > i + 1
                    && chars[i + 1..tag_end].iter().any(|c| c.is_alphabetic())
                    && !excluded.iter().any(|&(s, e)| s < tag_end && i < e)
                {
                    let tag: String = chars[i + 1..tag_end]
                        .iter()
                        .collect::<String>()
                        .to_lowercase();
                    ordered.push(NoteHashtagSpan {
                        utf16_start: offsets[i],
                        utf16_length: offsets[tag_end] - offsets[i],
                        tag,
                    });
                }
                i = end;
                continue;
            }
        }
        i += 1;
    }
    ordered
}

#[cfg(test)]
mod frontmatter_tests {
    use super::*;

    #[test]
    fn shared_draft_renderer_expands_builtin_tokens_once() {
        let draft = render_template_draft(
            TemplateDraftRequest {
                template: None,
                inline_body: Some("Report by {{user}}.".to_owned()),
                title_override: None,
                action_title: Some("{{parent}}: {{ DATE }}".to_owned()),
                fallback_name: "Report".to_owned(),
                properties: Vec::new(),
            },
            TemplateBindings {
                anchor_title: "Spiti".to_owned(),
                anchor_slug: "spiti".to_owned(),
                user_name: "Ada {{date}}".to_owned(),
                unix_seconds: 1_797_379_260,
                utc_offset_seconds: -18_000,
                variables: HashMap::new(),
            },
            TemplatePropertyContext::default(),
        );
        assert_eq!(draft.title, "Spiti: 2026-12-15");
        assert_eq!(
            draft.markdown,
            "# Spiti: 2026-12-15\n\nReport by Ada {{date}}.\n"
        );
    }

    #[test]
    fn shared_draft_properties_use_registered_types_and_the_exact_current_member() {
        let current = "[@Ada](household-member:00000000-0000-0000-0000-000000000001)";
        let properties = [
            ("type", "meeting"),
            ("archived", "true"),
            ("date", "{{datetime}}"),
            ("owner", "{{user}}"),
            ("empty", ""),
        ]
        .into_iter()
        .map(|(key, value)| TemplateDraftProperty {
            key: key.to_owned(),
            value: value.to_owned(),
            authored_type: None,
        })
        .collect();
        let rendered = apply_template_draft_properties(
            "# Planning\n\nAgenda.\n".to_owned(),
            properties,
            &TemplateValues::from(TemplateBindings {
                anchor_title: "Home".to_owned(),
                anchor_slug: String::new(),
                user_name: "Ada".to_owned(),
                unix_seconds: 1_797_379_260,
                utc_offset_seconds: 0,
                variables: HashMap::new(),
            }),
            TemplatePropertyContext {
                input: PropertyInputContext {
                    registry: HashMap::from([
                        ("date".to_owned(), "date".to_owned()),
                        ("owner".to_owned(), "entity:member".to_owned()),
                    ]),
                    members: Vec::new(),
                    known_member_references: vec![current.to_owned()],
                    month_first: true,
                },
                current_member_reference: Some(current.to_owned()),
            },
            false,
        );
        let header = parse_frontmatter(&rendered).unwrap();
        let properties = header.properties().unwrap();
        assert_eq!(header.body(), "# Planning\n\nAgenda.\n");
        assert_eq!(
            property_matching(&properties, "type")
                .unwrap()
                .semantic_text(),
            Some("meeting")
        );
        assert_eq!(
            property_matching(&properties, "date")
                .unwrap()
                .semantic_text(),
            Some("2026-12-16")
        );
        assert_eq!(
            property_matching(&properties, "owner")
                .unwrap()
                .semantic_text(),
            Some(current)
        );
        assert!(property_matching(&properties, "archived").is_none());
        assert!(property_matching(&properties, "empty").is_none());
    }

    #[test]
    fn h1_text_preserves_indented_code_and_unseparated_hashes() {
        assert_eq!(atx_heading("   #\tTitle ###"), Some((1, "Title")));
        assert_eq!(atx_heading("# Title#"), Some((1, "Title#")));
        assert_eq!(atx_heading("# ###"), Some((1, "")));
        assert_eq!(atx_heading("    # Example"), None);
        assert_eq!(atx_heading("\t# Example"), None);
    }

    #[test]
    fn alias_uses_the_same_scalar_for_type_classification_and_property_reads() {
        let source = "---\nkind: &kind template\ntype: *kind\n---\n# Body\n";
        assert_eq!(
            frontmatter_metadata(source).kind,
            Some(DocumentKind::Template)
        );
        let header = parse_frontmatter(source).unwrap();
        let properties = header.semantic_properties().unwrap();
        assert_eq!(
            property_matching(&properties, "type")
                .unwrap()
                .semantic_text(),
            Some("template")
        );
    }

    #[test]
    fn updating_property_keeps_the_authored_key_spelling() {
        let source = "---\nStatus: old\n---\n# Body\n";
        let updated = parse_frontmatter(source)
            .unwrap()
            .changing_property("STATUS", Some(&FrontmatterScalar::Text("new".into())))
            .unwrap();
        assert_eq!(updated, source.replace("Status: old", "Status: new"));
    }

    #[test]
    fn native_and_search_share_the_authored_archive_flag() {
        let archived_template = "---\ntype: template\narchived: |-\n  true\n---\n# Archived\n";
        assert!(frontmatter_metadata(archived_template).is_archived);
        assert!(matches!(
            editor_frontmatter(archived_template.to_owned()),
            EditorFrontmatter::Parsed {
                is_archived: true,
                document_kind: Some(DocumentKind::Template),
                ..
            }
        ));
    }

    #[test]
    fn typed_frontmatter_edits_keep_bom_and_unrelated_yaml() {
        let source = "\u{feff}---\r\nstatus: old\r\n# Keep with vars\r\nvars: [topic, owner]\r\n...\r\n# Body\r\n";
        let updated = editor_set_scalar_frontmatter(
            source.to_owned(),
            "status".to_owned(),
            Some("status".to_owned()),
            Some("[draft]".to_owned()),
            FfiPropertyType::String,
            false,
        )
        .expect("update a scalar property");
        assert_eq!(
            updated,
            source.replace("status: old", "status: \"[draft]\"")
        );
        let metadata = frontmatter_metadata(&updated);
        assert!(
            metadata
                .properties
                .contains(&("status".to_owned(), "[draft]".to_owned()))
        );
        assert_eq!(metadata.body, "# Body\r\n");
    }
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
