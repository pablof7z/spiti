use std::collections::BTreeMap;

use anyhow::Result;
use notes_peer::markdown::{FrontmatterSource, parse_frontmatter};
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

    pub(crate) fn replacing_body(&self, body: &str) -> String {
        self.source.replacing_body(body)
    }

    pub(crate) fn properties(&self) -> Result<Vec<Property>> {
        Ok(self
            .source
            .argument_properties()?
            .into_iter()
            .map(|(property, value)| Property {
                key: property.key,
                yaml: property.yaml,
                value,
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
        self.source.changing_argument_properties(patches)
    }

    pub(crate) fn change(self, key: &str, value: Option<&Value>) -> Result<String> {
        self.source.changing_argument_property(key, value)
    }
}
