use std::collections::BTreeMap;

use anyhow::{Result, bail};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::force::ForceOption;

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct ReplaceSpec {
    pub old: String,
    pub new: String,
}

// Established JSON patches use an object for a single replacement.
fn read_replacements<'de, D: serde::Deserializer<'de>>(d: D) -> Result<Vec<ReplaceSpec>, D::Error> {
    #[derive(Deserialize)]
    #[serde(untagged)]
    enum Input {
        Single(ReplaceSpec),
        Batch(Vec<ReplaceSpec>),
    }
    Ok(match Option::<Input>::deserialize(d)? {
        Some(Input::Single(one)) => vec![one],
        Some(Input::Batch(many)) => many,
        None => Vec::new(),
    })
}

fn write_replacements<S: serde::Serializer>(
    replacements: &[ReplaceSpec],
    serializer: S,
) -> Result<S::Ok, S::Error> {
    match replacements {
        [one] => one.serialize(serializer),
        many => many.serialize(serializer),
    }
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(untagged)]
pub enum ContentInput {
    Markdown(String),
    Blocks(Vec<ContentBlockInput>),
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(untagged)]
pub enum ContentBlockInput {
    Markdown(String),
    List(ListBlockInput),
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct ListBlockInput {
    #[serde(default)]
    pub checkboxes: Option<String>,
    #[serde(default)]
    pub bullets: Option<String>,
    #[serde(default)]
    pub items: Vec<ItemInput>,
}

impl ListBlockInput {
    pub fn kind_and_title(&self) -> Result<(ListKind, &str)> {
        match (&self.checkboxes, &self.bullets) {
            (Some(title), None) => Ok((ListKind::Checkboxes, title.as_str())),
            (None, Some(title)) => Ok((ListKind::Bullets, title.as_str())),
            _ => bail!("list block must specify exactly one of \"checkboxes\" or \"bullets\""),
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ListKind {
    Checkboxes,
    Bullets,
}

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct ItemSpec {
    pub title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub checked: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub content: Option<ContentInput>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub properties: BTreeMap<String, Value>,
}

impl ItemSpec {
    pub(super) fn requires_child_file(&self) -> bool {
        self.content.is_some() || self.properties.values().any(|v| !v.is_null())
    }
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(untagged)]
pub enum ItemInput {
    Plain(String),
    Detailed(ItemSpec),
}

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct NodePatch {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub checked: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub content: Option<ContentInput>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub add: Option<Vec<ItemInput>>,
    #[serde(
        default,
        deserialize_with = "read_replacements",
        serialize_with = "write_replacements",
        skip_serializing_if = "Vec::is_empty"
    )]
    pub replace: Vec<ReplaceSpec>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub delete: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub move_to: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub add_to: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub force: Vec<ForceOption>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub properties: BTreeMap<String, Value>,
}

impl NodePatch {
    /// True if this patch carries properties or content that require an Option A child file.
    pub fn requires_child_file(&self) -> bool {
        self.content.is_some()
            || self.add.is_some()
            || !self.replace.is_empty()
            || self.properties.values().any(|v| !v.is_null())
    }

    /// True if this patch intends to create a new note when no section or item matched under
    /// an ancestor note.
    pub fn can_create_note(&self) -> bool {
        self.delete != Some(true)
            && self.move_to.is_none()
            && self.checked.is_none()
            && self.replace.is_empty()
            && self.add.is_none()
            && (self.content.is_some() || !self.properties.is_empty())
    }
}

/// Preserves JSON key order for `{ "<tree-path>": <NodePatch> }` maps without extra crates.
#[derive(Clone, Debug, Default)]
pub struct OrderedPatches(pub Vec<(String, NodePatch)>);

impl<'de> Deserialize<'de> for OrderedPatches {
    fn deserialize<D>(deserializer: D) -> std::result::Result<Self, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        struct Visitor;
        impl<'de> serde::de::Visitor<'de> for Visitor {
            type Value = OrderedPatches;
            fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.write_str("a JSON object mapping tree paths to patch objects")
            }
            fn visit_map<A>(self, mut map: A) -> std::result::Result<Self::Value, A::Error>
            where
                A: serde::de::MapAccess<'de>,
            {
                let mut entries = Vec::new();
                while let Some((key, value)) = map.next_entry::<String, NodePatch>()? {
                    entries.push((key, value));
                }
                Ok(OrderedPatches(entries))
            }
        }
        deserializer.deserialize_map(Visitor)
    }
}

impl Serialize for OrderedPatches {
    fn serialize<S>(&self, serializer: S) -> std::result::Result<S::Ok, S::Error>
    where
        S: serde::Serializer,
    {
        use serde::ser::SerializeMap;
        let mut map = serializer.serialize_map(Some(self.0.len()))?;
        for (k, v) in &self.0 {
            map.serialize_entry(k, v)?;
        }
        map.end()
    }
}
