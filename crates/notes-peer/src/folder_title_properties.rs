use std::collections::{HashMap, HashSet};

use serde_json::Value;

use crate::{property_schema::normalize_property_key_str, workspace_path::SettingsPath};

pub(crate) const TITLE_PROPERTIES: &str = "title_properties";

pub(crate) fn normalized_keys<'a>(keys: impl IntoIterator<Item = &'a str>) -> Vec<String> {
    let mut seen = HashSet::new();
    keys.into_iter()
        .map(normalize_property_key_str)
        .filter(|key| !key.is_empty() && seen.insert(key.clone()))
        .collect()
}

/// Canonical comparison key for the logical folder scope in a settings snapshot.
#[uniffi::export]
pub fn folder_settings_scope_key(scope_path: String) -> Option<String> {
    SettingsPath::from_exact_scope_path(&scope_path)
        .ok()
        .map(|path| path.scope_comparison_key())
}

/// Decodes only directory-level rules from the already loaded settings snapshot.
#[uniffi::export]
pub fn folder_title_property_rules(
    settings: HashMap<String, String>,
) -> HashMap<String, Vec<String>> {
    settings
        .into_iter()
        .filter_map(|(scope, json)| {
            let value: Value = serde_json::from_str(&json).ok()?;
            let items = value.get(TITLE_PROPERTIES)?.as_array()?;
            let keys = items
                .iter()
                .map(Value::as_str)
                .collect::<Option<Vec<_>>>()?;
            Some((folder_settings_scope_key(scope)?, normalized_keys(keys)))
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn title_rule_scope_retains_portable_filename_whitespace() {
        let rules = folder_title_property_rules(HashMap::from([
            (
                "/work/plain".into(),
                r#"{"title_properties":["phase"]}"#.into(),
            ),
            (
                "/work/plain\u{00a0}".into(),
                r#"{"title_properties":["status"]}"#.into(),
            ),
        ]));
        assert_eq!(rules.get("/work/plain"), Some(&vec!["phase".into()]));
        assert_eq!(
            rules.get("/work/plain\u{00a0}"),
            Some(&vec!["status".into()])
        );
    }

    #[test]
    fn title_rules_preserve_order_explicit_empty_and_canonical_folder_identity() {
        let rules = folder_title_property_rules(HashMap::from([
            (
                "/Projects/Straße".into(),
                r#"{"title_properties":[" Phase ","status","PHASE",""],"children":{"work":{"title_properties":["wrong"]}}}"#.into(),
            ),
            ("/Projects/Straße/Off".into(), r#"{"title_properties":[]}"#.into()),
            ("/Projects/Straße/Invalid".into(), r#"{"title_properties":[false]}"#.into()),
            ("/Elsewhere".into(), r#"{"children":{"work":{"title_properties":["wrong"]}}}"#.into()),
        ]));
        assert_eq!(
            rules.get(&folder_settings_scope_key("/projects/STRASSE".into()).unwrap()),
            Some(&vec!["phase".into(), "status".into()])
        );
        assert_eq!(rules.get("/projects/strasse/off"), Some(&vec![]));
        assert_eq!(rules.len(), 2);
    }
}
