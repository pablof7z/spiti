use std::collections::{BTreeMap, HashSet};

use crate::property_schema::{
    FfiPropertyType, format_property_yaml_scalar_str, normalize_property_key_str,
    parse_property_yaml_scalar_str,
};
use anyhow::{Context, Result, bail, ensure};
use serde::Serialize;
use serde_json::Value;
use yaml_edit::{Document, Mapping};

#[derive(Clone, Debug, Serialize)]
pub struct Property {
    pub key: String,
    pub yaml: String,
    pub value: Value,
    #[serde(skip)]
    is_scalar: bool,
}

impl Property {
    pub fn scalar(key: String, yaml: String, value: Value) -> Self {
        Self {
            key,
            yaml,
            value,
            is_scalar: true,
        }
    }
}

#[derive(Debug)]
pub struct MarkdownProperty {
    pub key: String,
    pub value: String,
    pub yaml: String,
}

pub struct Frontmatter<'a> {
    prefix: &'a str,
    header: &'a str,
    suffix: &'a str,
    newline: &'a str,
    document: Document,
}

fn line_text(line: &str) -> &str {
    line.trim_end_matches(['\r', '\n'])
}

pub fn normalized_key(key: &str) -> String {
    normalize_property_key_str(key)
}

/// Validates and formats a clean, single-line YAML key compatible with iOS `NoteDocument`.
fn format_yaml_key(key: &str) -> Result<String> {
    let trimmed = key.trim();
    ensure!(
        !trimmed.is_empty()
            && !trimmed.contains(['\n', '\r', ':', '#', '"', '\''])
            && !trimmed.starts_with([
                '-', '?', '[', ']', '{', '}', ',', '*', '&', '!', '|', '>', '%', '@', '`'
            ]),
        "invalid frontmatter key {key:?}: must be a clean single-line YAML key"
    );
    Ok(trimmed.to_owned())
}

/// Formats a single-line scalar YAML value compatible with iOS `NoteDocument`
/// (unquoted safe strings/dates/booleans/numbers, quoted only when YAML syntax requires it).
pub fn format_yaml_scalar(value: &Value) -> Result<String> {
    match value {
        Value::Bool(b) => Ok(if *b { "true" } else { "false" }.to_owned()),
        Value::Number(n) => Ok(n.to_string()),
        Value::String(s) => format_property_yaml_scalar_str(s, FfiPropertyType::String)
            .context("frontmatter values must be single-line scalars (no newlines)"),
        Value::Null => bail!("null unsets a frontmatter property rather than writing null"),
        Value::Array(_) | Value::Object(_) => {
            bail!(
                "frontmatter properties must be single-line scalars (strings, numbers, or booleans); put tags as #tags in the note body"
            )
        }
    }
}

/// Decodes a raw YAML scalar representation into a typed JSON value.
fn decode_yaml_scalar(raw: &str) -> Value {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Value::String(String::new());
    }
    if trimmed.starts_with('"') || trimmed.starts_with('\'') {
        if let Some(decoded) = parse_property_yaml_scalar_str(trimmed) {
            return Value::String(decoded);
        }
    }
    match trimmed {
        "true" | "True" | "TRUE" => Value::Bool(true),
        "false" | "False" | "FALSE" => Value::Bool(false),
        "null" | "Null" | "NULL" | "~" => Value::Null,
        _ => {
            // Preserve ISO dates (YYYY-MM-DD) and leading-zero codes as strings.
            if !trimmed.starts_with('0') || trimmed == "0" {
                if let Ok(i) = trimmed.parse::<i64>() {
                    return Value::Number(i.into());
                }
                if trimmed.contains('.')
                    && let Ok(f) = trimmed.parse::<f64>()
                    && let Some(n) = serde_json::Number::from_f64(f)
                {
                    return Value::Number(n);
                }
            }
            Value::String(trimmed.to_owned())
        }
    }
}

impl<'a> Frontmatter<'a> {
    pub fn parse(text: &'a str) -> Result<Self> {
        let bom = text
            .strip_prefix('\u{feff}')
            .map_or(0, |_| '\u{feff}'.len_utf8());
        let mut lines = text[bom..].split_inclusive('\n');
        let opening = lines.next().unwrap_or_default();
        let newline = if opening.ends_with("\r\n") {
            "\r\n"
        } else {
            "\n"
        };
        if line_text(opening) != "---" {
            return Ok(Self {
                prefix: &text[..bom],
                header: "",
                suffix: &text[bom..],
                newline,
                document: Document::new(),
            });
        }
        let start = bom + opening.len();
        let mut end = start;
        for line in lines {
            if matches!(line_text(line), "---" | "...") {
                let header = &text[start..end];
                let document: Document = header.parse().context("frontmatter is not valid YAML")?;
                if document.as_mapping().is_none() {
                    ensure!(
                        header.lines().all(
                            |line| line.trim().is_empty() || line.trim_start().starts_with('#')
                        ),
                        "frontmatter must contain a single mapping"
                    );
                }
                let frontmatter = Self {
                    prefix: &text[..start],
                    header,
                    suffix: &text[end..],
                    newline,
                    document,
                };
                frontmatter.properties()?;
                return Ok(frontmatter);
            }
            end += line.len();
        }
        anyhow::bail!("frontmatter has no closing fence")
    }

    pub fn body(&self) -> &'a str {
        if self.has_frontmatter() {
            // Strip closing fence line (`---` or `...`) and optional blank separator.
            if let Some(pos) = self.suffix.find('\n') {
                &self.suffix[pos + 1..]
            } else {
                ""
            }
        } else {
            self.suffix
        }
    }

    pub fn has_frontmatter(&self) -> bool {
        !self
            .prefix
            .strip_prefix('\u{feff}')
            .unwrap_or(self.prefix)
            .is_empty()
    }

    pub fn properties(&self) -> Result<Vec<Property>> {
        let Some(mapping) = self.document.as_mapping() else {
            return Ok(Vec::new());
        };
        let mut keys = HashSet::new();
        mapping
            .iter()
            .map(|(key, value)| {
                let key = key
                    .as_scalar()
                    .context("frontmatter keys must be scalar")?
                    .as_string();
                let id = normalized_key(&key);
                ensure!(
                    !id.is_empty() && keys.insert(id),
                    "frontmatter contains empty or duplicate property keys"
                );
                let yaml = value.to_string().trim().to_owned();
                let decoded = decode_yaml_scalar(&yaml);
                let is_scalar = value.as_scalar().is_some()
                    && !yaml.starts_with(['|', '>'])
                    && !yaml.contains(['\n', '\r']);
                Ok(Property {
                    key,
                    yaml,
                    value: decoded,
                    is_scalar,
                })
            })
            .collect()
    }

    pub(crate) fn scalar_properties(&self) -> Result<Vec<MarkdownProperty>> {
        Ok(self
            .properties()?
            .into_iter()
            .filter_map(|property| {
                if !property.is_scalar || property.value.is_null() {
                    return None;
                }
                let raw = parse_property_yaml_scalar_str(&property.yaml)?;
                let raw = raw.trim();
                (!raw.is_empty()).then(|| MarkdownProperty {
                    key: property.key,
                    value: raw.to_owned(),
                    yaml: property.yaml,
                })
            })
            .collect())
    }

    pub fn properties_map(&self) -> Result<BTreeMap<String, Value>> {
        let mut map = BTreeMap::new();
        for prop in self.properties()? {
            map.insert(prop.key, prop.value);
        }
        Ok(map)
    }

    pub fn apply_patches(&self, patches: &BTreeMap<String, Value>) -> Result<String> {
        let mut current = if self.has_frontmatter() {
            format!("{}{}{}", self.prefix, self.header, self.suffix)
        } else {
            format!("{}{}", self.prefix, self.suffix)
        };
        for (key, value) in patches {
            let parsed = Frontmatter::parse(&current)?;
            let existing = parsed
                .properties()?
                .into_iter()
                .find(|prop| normalized_key(&prop.key) == normalized_key(key));
            if value.is_null() {
                if let Some(existing) = existing {
                    current = parsed.change(key, None, Some(&existing))?;
                }
            } else {
                current = parsed.change(key, Some(value), existing.as_ref())?;
            }
        }
        Ok(current)
    }

    pub fn change(
        &self,
        key: &str,
        value: Option<&Value>,
        existing: Option<&Property>,
    ) -> Result<String> {
        let yaml = match (self.document.as_mapping(), existing, value) {
            (Some(mapping), Some(existing), Some(value)) => {
                let formatted = format_yaml_scalar(value)?;
                let value_doc: Document = format!("value: {formatted}\n").parse()?;
                let replacement = value_doc.get("value").context("invalid property value")?;
                mapping.set(existing.key.as_str(), replacement);
                self.document.to_string()
            }
            (Some(mapping), Some(existing), None) => {
                mapping
                    .remove(existing.key.as_str())
                    .context("property disappeared")?;
                self.document.to_string()
            }
            (_, None, Some(value)) => self.append(key, value)?,
            _ => anyhow::bail!("property does not exist"),
        };
        let text = if !self.has_frontmatter() {
            format!(
                "{}---{}{yaml}---{}{}{}",
                self.prefix, self.newline, self.newline, self.newline, self.suffix
            )
        } else if yaml.trim().is_empty() {
            // All properties removed: strip empty frontmatter block cleanly.
            let body = self.body().trim_start_matches(['\r', '\n']);
            let bom = if self.prefix.starts_with('\u{feff}') {
                "\u{feff}"
            } else {
                ""
            };
            format!("{bom}{body}")
        } else {
            let ending = if yaml.is_empty() || yaml.ends_with('\n') {
                ""
            } else {
                self.newline
            };
            // Always normalize closing fence to `---` (never `...`) for iOS NoteDocument compatibility.
            let suffix = if let Some(rest) = self.suffix.strip_prefix("...") {
                format!("---{rest}")
            } else {
                self.suffix.to_owned()
            };
            format!("{}{yaml}{ending}{suffix}", self.prefix)
        };
        Frontmatter::parse(&text)?;
        Ok(text)
    }

    fn append(&self, key: &str, value: &Value) -> Result<String> {
        let formatted = format_yaml_scalar(value)?;
        let clean_key = format_yaml_key(key)?;
        if let Some(mapping) = self.document.as_mapping().filter(Mapping::is_flow_style) {
            let parsed: Document = format!("value: {formatted}\n").parse()?;
            mapping.set(
                &clean_key,
                parsed.get("value").context("invalid property value")?,
            );
            return Ok(self.document.to_string());
        }
        Ok(format!(
            "{}{clean_key}: {formatted}{}",
            self.header, self.newline
        ))
    }
}

/// Renders a clean single-line scalar YAML frontmatter block for a new note.
pub fn render_frontmatter(properties: &BTreeMap<String, Value>) -> Result<String> {
    let mut lines = Vec::new();
    let mut seen_keys = std::collections::HashSet::new();
    for (key, value) in properties {
        if value.is_null() {
            continue;
        }
        let k = format_yaml_key(key)?;
        let norm = normalized_key(&k);
        ensure!(
            seen_keys.insert(norm),
            "duplicate frontmatter property key {k:?} (keys are case-insensitive)"
        );
        let v = format_yaml_scalar(value)?;
        lines.push(format!("{k}: {v}"));
    }
    if lines.is_empty() {
        return Ok(String::new());
    }
    let rendered = format!("---\n{}\n---\n\n", lines.join("\n"));
    Frontmatter::parse(&rendered).context("rendered frontmatter is not valid YAML")?;
    Ok(rendered)
}

/// Sets one boolean in the shared Markdown property document.
pub fn set_boolean_property(markdown: &str, key: &str, value: bool) -> String {
    let patch = BTreeMap::from([(key.to_owned(), Value::Bool(value))]);
    Frontmatter::parse(markdown)
        .and_then(|document| document.apply_patches(&patch))
        .unwrap_or_else(|_| markdown.to_owned())
}

/// Sets one string scalar in the shared Markdown property document.
pub fn set_scalar_property(markdown: &str, key: &str, value: &str) -> String {
    let patch = BTreeMap::from([(key.to_owned(), Value::String(value.to_owned()))]);
    Frontmatter::parse(markdown)
        .and_then(|document| document.apply_patches(&patch))
        .unwrap_or_else(|_| markdown.to_owned())
}

/// Removes one property key from the shared Markdown property document.
pub fn remove_property(markdown: &str, key: &str) -> String {
    let patch = BTreeMap::from([(key.to_owned(), Value::Null)]);
    Frontmatter::parse(markdown)
        .and_then(|document| document.apply_patches(&patch))
        .unwrap_or_else(|_| markdown.to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn checked_property_preserves_bom_and_crlf() {
        let original = "\u{feff}---\r\ntitle: Hello\r\nchecked: |\r\n  true\r\nstatus: open\r\n---\r\n# Hello\r\n";
        let updated = set_boolean_property(original, "checked", false);
        assert_eq!(
            updated,
            "\u{feff}---\r\ntitle: Hello\r\nchecked: false\r\nstatus: open\r\n---\r\n# Hello\r\n"
        );
    }
}
