use std::collections::BTreeMap;

use anyhow::{Result, bail, ensure};
use notes_peer::markdown::{
    FrontmatterScalar, FrontmatterSource, is_valid_frontmatter_key_str, parse_frontmatter,
};
use notes_peer::property_schema::normalize_property_key_str;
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

/// CLI property arguments use plain keys. Authored keys retain their source spelling when edited.
fn new_property_key(key: &str) -> Result<&str> {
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

fn property_scalar(value: &Value) -> Result<FrontmatterScalar> {
    match value {
        Value::Bool(value) => Ok(FrontmatterScalar::Boolean(*value)),
        Value::Number(value) => Ok(FrontmatterScalar::Number(value.clone())),
        Value::String(value) => Ok(FrontmatterScalar::Text(value.clone())),
        Value::Null => Ok(FrontmatterScalar::Null),
        Value::Array(_) | Value::Object(_) => bail!(
            "frontmatter properties must be single-line scalars (strings, numbers, or booleans); put tags as #tags in the note body"
        ),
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
                let value = match property.value {
                    Some(FrontmatterScalar::Text(value)) => Value::String(value),
                    Some(FrontmatterScalar::Boolean(value)) => Value::Bool(value),
                    Some(FrontmatterScalar::Number(value)) => Value::Number(value),
                    Some(FrontmatterScalar::Null) => Value::Null,
                    None => Value::String(property.yaml.clone()),
                };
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
            current = parsed.change(key, (!value.is_null()).then_some(value))?;
        }
        Ok(current)
    }

    pub(crate) fn change(self, key: &str, value: Option<&Value>) -> Result<String> {
        if let Some(value) = value
            && let Err(error) = new_property_key(key)
            && !value.is_null()
        {
            let normalized = normalized_key(key);
            if !self
                .source
                .properties()?
                .iter()
                .any(|property| normalized_key(&property.key) == normalized)
            {
                return Err(error);
            }
        }
        let scalar = value.map(property_scalar).transpose()?;
        self.source.changing_property(key, scalar.as_ref())
    }
}

/// Renders a clean single-line scalar YAML frontmatter block for a new note.
pub(crate) fn render_frontmatter(properties: &BTreeMap<String, Value>) -> Result<String> {
    let properties = properties
        .iter()
        .filter(|(_, value)| !value.is_null())
        .map(|(key, value)| Ok((new_property_key(key)?, property_scalar(value)?)))
        .collect::<Result<Vec<_>>>()?;
    notes_peer::markdown::render_frontmatter(properties)
}
