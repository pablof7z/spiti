use std::collections::{BTreeMap, HashSet};

use anyhow::{Context, Result, bail, ensure};
use notes_peer::markdown::{FrontmatterSource, parse_frontmatter};
use notes_peer::property_schema::{
    FfiPropertyType, format_property_yaml_scalar_str, normalize_property_key_str,
};
use serde::Serialize;
use serde_json::Value;

#[derive(Clone, Debug, Serialize)]
pub(crate) struct Property {
    pub key: String,
    pub yaml: String,
    pub value: Value,
}

pub(crate) struct Frontmatter<'a> {
    source: FrontmatterSource<'a>,
}

pub(crate) fn normalized_key(key: &str) -> String {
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
pub(crate) fn format_yaml_scalar(value: &Value) -> Result<String> {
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
fn decode_yaml_scalar(raw: &str, scalar_text: Option<String>) -> Value {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Value::String(String::new());
    }
    if trimmed.starts_with('"') || trimmed.starts_with('\'') {
        if let Some(decoded) = scalar_text {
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
    pub(crate) fn parse(text: &'a str) -> Result<Self> {
        let frontmatter = Self {
            source: parse_frontmatter(text)?,
        };
        frontmatter.source.properties()?;
        Ok(frontmatter)
    }

    pub(crate) fn body(&self) -> &'a str {
        self.source.body()
    }

    pub(crate) fn has_frontmatter(&self) -> bool {
        self.source.has_frontmatter()
    }

    pub(crate) fn properties(&self) -> Result<Vec<Property>> {
        Ok(self
            .source
            .properties()?
            .into_iter()
            .map(|property| {
                let value = decode_yaml_scalar(&property.yaml, property.scalar_text);
                Property {
                    key: property.key,
                    yaml: property.yaml,
                    value,
                }
            })
            .collect())
    }

    pub(crate) fn properties_map(&self) -> Result<BTreeMap<String, Value>> {
        let mut map = BTreeMap::new();
        for prop in self.properties()? {
            map.insert(prop.key, prop.value);
        }
        Ok(map)
    }

    pub(crate) fn apply_patches(&self, patches: &BTreeMap<String, Value>) -> Result<String> {
        let mut current = self.source.original().to_owned();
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

    pub(crate) fn change(
        &self,
        key: &str,
        value: Option<&Value>,
        existing: Option<&Property>,
    ) -> Result<String> {
        let formatted = value.map(format_yaml_scalar).transpose()?;
        let new_key = if existing.is_none() {
            format_yaml_key(key)?
        } else {
            key.to_owned()
        };
        let text = self.source.changing_property(
            &new_key,
            formatted.as_deref(),
            existing.map(|property| property.key.as_str()),
        )?;
        Frontmatter::parse(&text)?;
        Ok(text)
    }
}

/// Renders a clean single-line scalar YAML frontmatter block for a new note.
pub(crate) fn render_frontmatter(properties: &BTreeMap<String, Value>) -> Result<String> {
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
