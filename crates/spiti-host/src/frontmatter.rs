use anyhow::Result;
use notes_peer::markdown::FrontmatterSource;
use serde::Serialize;
use serde_json::Value;

pub(crate) use notes_peer::property_schema::normalize_property_key_str as normalized_key;

#[derive(Clone, Debug, Serialize)]
pub(crate) struct Property {
    pub key: String,
    pub yaml: String,
    pub value: Value,
}

pub(crate) fn project_properties(source: &FrontmatterSource<'_>) -> Result<Vec<Property>> {
    Ok(source
        .argument_properties()?
        .into_iter()
        .map(|(property, value)| Property {
            key: property.key,
            yaml: property.yaml,
            value,
        })
        .collect())
}
