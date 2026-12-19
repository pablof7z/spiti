use std::collections::{BTreeMap, BTreeSet};

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use spiti_plugin_api::PluginError;

use crate::client::strip_hash_prefix;
use crate::provider::{MosaicoCatalogDto, MosaicoViewMode};

/// Filter state shared by provider matching and both mount editors.
#[derive(Debug, Default, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct MosaicoMountFilters {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub include_workspaces: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub exclude_workspaces: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub include_channels: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub exclude_channels: Vec<String>,
}

impl MosaicoMountFilters {
    fn normalize_token(raw: &str) -> Option<String> {
        let norm = strip_hash_prefix(raw.trim()).to_ascii_lowercase();
        (!norm.is_empty()).then_some(norm)
    }

    fn effective_include_workspaces(&self) -> Vec<String> {
        self.raw_selections(Filter::IncludeWorkspaces)
            .filter_map(Self::normalize_token)
            .collect()
    }

    fn effective_exclude_workspaces(&self) -> Vec<String> {
        self.exclude_workspaces
            .iter()
            .filter_map(|ws| Self::normalize_token(ws))
            .collect()
    }

    pub(crate) fn matches_workspace_names(&self, ws_names: &[&str]) -> bool {
        let normalized: Vec<String> = ws_names
            .iter()
            .filter_map(|w| Self::normalize_token(w))
            .collect();
        let includes = self.effective_include_workspaces();
        if !includes.is_empty() && !normalized.iter().any(|w| includes.contains(w)) {
            return false;
        }
        let excludes = self.effective_exclude_workspaces();
        if !excludes.is_empty() && normalized.iter().any(|w| excludes.contains(w)) {
            return false;
        }
        true
    }

    fn channel_matches_pattern(channel_norm: &str, pattern_norm: &str) -> bool {
        channel_norm == pattern_norm
            || channel_norm
                .strip_prefix(pattern_norm)
                .is_some_and(|rest| rest.starts_with('/'))
    }

    pub(crate) fn matches_channel(&self, channel_ref: &str) -> bool {
        let Some(ch_norm) = Self::normalize_token(channel_ref) else {
            return false;
        };
        let root_ws = ch_norm.split('/').next().unwrap_or("");
        if !self.matches_workspace_names(&[root_ws]) {
            return false;
        }
        let include_channels: Vec<String> = self
            .include_channels
            .iter()
            .filter_map(|c| Self::normalize_token(c))
            .collect();
        if !include_channels.is_empty()
            && !include_channels
                .iter()
                .any(|pat| Self::channel_matches_pattern(&ch_norm, pat))
        {
            return false;
        }
        let exclude_channels: Vec<String> = self
            .exclude_channels
            .iter()
            .filter_map(|c| Self::normalize_token(c))
            .collect();
        if !exclude_channels.is_empty()
            && exclude_channels
                .iter()
                .any(|pat| Self::channel_matches_pattern(&ch_norm, pat))
        {
            return false;
        }
        true
    }

    pub(crate) fn matches_session(&self, ws_names: &[&str], channels: &[String]) -> bool {
        if !self.matches_workspace_names(ws_names) {
            return false;
        }
        let has_include_ch = self
            .include_channels
            .iter()
            .any(|c| Self::normalize_token(c).is_some());
        let has_exclude_ch = self
            .exclude_channels
            .iter()
            .any(|c| Self::normalize_token(c).is_some());
        if has_include_ch {
            return channels.iter().any(|ch| self.matches_channel(ch));
        }
        if has_exclude_ch && !channels.is_empty() {
            return channels.iter().any(|ch| self.matches_channel(ch));
        }
        true
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Filter {
    IncludeWorkspaces,
    ExcludeWorkspaces,
    IncludeChannels,
    ExcludeChannels,
}

impl Filter {
    const ALL: [Self; 4] = [
        Self::IncludeWorkspaces,
        Self::ExcludeWorkspaces,
        Self::IncludeChannels,
        Self::ExcludeChannels,
    ];

    fn option_key(self) -> &'static str {
        match self {
            Self::IncludeWorkspaces => "include_workspaces",
            Self::ExcludeWorkspaces => "exclude_workspaces",
            Self::IncludeChannels => "include_channels",
            Self::ExcludeChannels => "exclude_channels",
        }
    }

    fn opposite(self) -> Self {
        match self {
            Self::IncludeWorkspaces => Self::ExcludeWorkspaces,
            Self::ExcludeWorkspaces => Self::IncludeWorkspaces,
            Self::IncludeChannels => Self::ExcludeChannels,
            Self::ExcludeChannels => Self::IncludeChannels,
        }
    }

    fn is_workspace(self) -> bool {
        matches!(self, Self::IncludeWorkspaces | Self::ExcludeWorkspaces)
    }
}

#[derive(Deserialize)]
struct FilterEdit {
    filter: Filter,
    // A missing value clears the selected field.
    value: Option<String>,
}

#[derive(Deserialize)]
struct FilterRequest {
    filters: MosaicoMountFilters,
    #[serde(default)]
    catalog: MosaicoCatalogDto,
    edit: Option<FilterEdit>,
}

#[derive(Serialize, Deserialize)]
struct FilterRow {
    id: String,
    value: String,
    description: String,
    selected: bool,
    available: bool,
}

#[derive(Serialize, Deserialize)]
struct FilterResponse {
    selections: BTreeMap<Filter, Vec<String>>,
    rows: BTreeMap<Filter, Vec<FilterRow>>,
}

impl MosaicoMountFilters {
    fn values(&self, filter: Filter) -> &[String] {
        match filter {
            Filter::IncludeWorkspaces => &self.include_workspaces,
            Filter::ExcludeWorkspaces => &self.exclude_workspaces,
            Filter::IncludeChannels => &self.include_channels,
            Filter::ExcludeChannels => &self.exclude_channels,
        }
    }

    fn values_mut(&mut self, filter: Filter) -> &mut Vec<String> {
        match filter {
            Filter::IncludeWorkspaces => &mut self.include_workspaces,
            Filter::ExcludeWorkspaces => &mut self.exclude_workspaces,
            Filter::IncludeChannels => &mut self.include_channels,
            Filter::ExcludeChannels => &mut self.exclude_channels,
        }
    }

    fn raw_selections(&self, filter: Filter) -> impl Iterator<Item = &str> {
        let single_workspace = if filter == Filter::IncludeWorkspaces {
            self.workspace.as_deref()
        } else {
            None
        };
        single_workspace
            .into_iter()
            .chain(self.values(filter).iter().map(String::as_str))
    }

    fn selections(&self, filter: Filter) -> Vec<String> {
        let mut seen = BTreeSet::new();
        self.raw_selections(filter)
            .filter_map(|raw| {
                let identity = Self::normalize_token(raw)?;
                seen.insert(identity).then(|| raw.trim().to_string())
            })
            .collect()
    }

    fn replace(&mut self, filter: Filter, selections: Vec<String>) {
        if filter == Filter::IncludeWorkspaces {
            self.workspace = None;
        }
        *self.values_mut(filter) = selections;
    }

    fn apply_edit(
        &mut self,
        edit: FilterEdit,
        catalog: &MosaicoCatalogDto,
    ) -> Result<(), PluginError> {
        let Some(value) = edit.value else {
            self.replace(edit.filter, Vec::new());
            return Ok(());
        };
        let Some(id) = Self::normalize_token(&value) else {
            return Err(PluginError::InvalidAction("Invalid mount filter.".into()));
        };
        let mut chosen = self.selections(edit.filter);
        if chosen
            .iter()
            .any(|entry| Self::normalize_token(entry).as_deref() == Some(id.as_str()))
        {
            chosen.retain(|entry| Self::normalize_token(entry).as_deref() != Some(id.as_str()));
        } else {
            let Some(row) = self
                .picker_rows(edit.filter, catalog)
                .into_iter()
                .find(|row| row.available && row.id == id)
            else {
                return Err(PluginError::InvalidAction(
                    "This filter is no longer available from the relay.".into(),
                ));
            };
            chosen.push(row.value);
            let opposite = edit.filter.opposite();
            let mut other = self.selections(opposite);
            let count = other.len();
            other.retain(|entry| Self::normalize_token(entry).as_deref() != Some(id.as_str()));
            if other.len() != count {
                self.replace(opposite, other);
            }
        }
        self.replace(edit.filter, chosen);
        Ok(())
    }

    fn picker_rows(&self, filter: Filter, catalog: &MosaicoCatalogDto) -> Vec<FilterRow> {
        let available: Vec<(&str, &str)> = if filter.is_workspace() {
            catalog
                .workspaces
                .iter()
                .map(|name| (name.as_str(), ""))
                .collect()
        } else {
            catalog
                .channels
                .iter()
                .filter(|channel| self.matches_workspace_names(&[&channel.workspace]))
                .map(|channel| (channel.path.as_str(), channel.about.as_str()))
                .collect()
        };
        let selections = self.selections(filter);
        let selected_ids: BTreeSet<_> = selections
            .iter()
            .filter_map(|entry| Self::normalize_token(entry))
            .collect();
        let mut seen = BTreeSet::new();
        let mut rows = Vec::new();
        for (value, description, available) in available
            .into_iter()
            .map(|(value, description)| (value, description, true))
            .chain(selections.iter().map(|value| (value.as_str(), "", false)))
        {
            let Some(id) = Self::normalize_token(value) else {
                continue;
            };
            if seen.insert(id.clone()) {
                rows.push(FilterRow {
                    selected: selected_ids.contains(&id),
                    id,
                    value: value.to_string(),
                    description: description.to_string(),
                    available,
                });
            }
        }
        rows
    }
}

pub(crate) fn edit_mount_filters(params_json: &str) -> Result<Vec<u8>, PluginError> {
    let mut request: FilterRequest = serde_json::from_str(params_json).map_err(|error| {
        PluginError::InvalidAction(format!("invalid mount_filters params: {error}"))
    })?;
    if let Some(edit) = request.edit {
        request.filters.apply_edit(edit, &request.catalog)?;
    }
    let response = FilterResponse {
        selections: Filter::ALL
            .into_iter()
            .map(|filter| (filter, request.filters.selections(filter)))
            .collect(),
        rows: Filter::ALL
            .into_iter()
            .map(|filter| {
                (
                    filter,
                    request.filters.picker_rows(filter, &request.catalog),
                )
            })
            .collect(),
    };
    serde_json::to_vec(&response).map_err(|error| PluginError::ProviderFailure(error.to_string()))
}

#[derive(Deserialize)]
struct MountOptionDraft {
    view: MosaicoViewMode,
    include_stopped_sessions: bool,
    selections: BTreeMap<Filter, Vec<String>>,
}

#[derive(Deserialize)]
struct MountOptionPatch {
    original: Map<String, Value>,
    current: Map<String, Value>,
    draft: MountOptionDraft,
}

impl MountOptionPatch {
    fn apply(self) -> Result<Map<String, Value>, PluginError> {
        let MountOptionPatch {
            original,
            current,
            draft,
        } = self;
        let mut patched = current.clone();
        let base_view = original
            .get("view")
            .and_then(|value| serde_json::from_value(value.clone()).ok())
            .unwrap_or_default();
        let base_include_stopped = original
            .get("include_stopped_sessions")
            .and_then(Value::as_bool)
            .unwrap_or_default();
        let original_filters: MosaicoMountFilters =
            serde_json::from_value(Value::Object(original.clone())).map_err(|error| {
                PluginError::InvalidConfig(format!("invalid original mount filters: {error}"))
            })?;
        let ensure_unchanged = |key| {
            if current.get(key) == original.get(key) {
                Ok(())
            } else {
                Err(PluginError::InvalidAction(
                    "This mount changed. Reopen it before saving.".into(),
                ))
            }
        };

        if draft.view != base_view {
            ensure_unchanged("view")?;
            patched.insert(
                "view".into(),
                serde_json::to_value(draft.view)
                    .map_err(|error| PluginError::ProviderFailure(error.to_string()))?,
            );
        }
        if draft.include_stopped_sessions != base_include_stopped {
            let key = "include_stopped_sessions";
            ensure_unchanged(key)?;
            patched.insert(key.into(), Value::Bool(draft.include_stopped_sessions));
        }
        for (filter, choices) in draft.selections {
            if original_filters.selections(filter) == choices {
                continue;
            }

            // The picker can move a selection across the pair. A subsequent change on either
            // side may alter that conflict decision, so re-open the editor if that pair changed.
            let key = filter.option_key();
            ensure_unchanged(key)?;
            ensure_unchanged(filter.opposite().option_key())?;
            if filter.is_workspace() {
                ensure_unchanged("workspace")?;
            }
            if choices.is_empty() {
                patched.remove(key);
            } else {
                patched.insert(
                    key.into(),
                    Value::Array(choices.into_iter().map(Value::String).collect()),
                );
            }
            if filter == Filter::IncludeWorkspaces {
                patched.remove("workspace");
            }
        }
        Ok(patched)
    }
}

/// Applies only editor-owned changes to the latest raw options, preserving the provider payload.
pub(crate) fn patch_mount_options(params_json: &str) -> Result<Vec<u8>, PluginError> {
    let patch: MountOptionPatch = serde_json::from_str(params_json).map_err(|error| {
        PluginError::InvalidAction(format!("invalid mount options patch: {error}"))
    })?;
    let patched = patch.apply()?;
    serde_json::to_vec(&patched).map_err(|error| PluginError::ProviderFailure(error.to_string()))
}

#[cfg(test)]
mod tests {
    use serde_json::json;
    use spiti_plugin_api::SpitiRustPlugin;

    use super::*;
    use crate::MosaicoPlugin;

    #[test]
    fn option_patch_preserves_unedited_current_fields_and_clears_the_single_workspace() {
        let request = json!({
            "original": {
                "view": "channels",
                "workspace": "Home",
                "include_workspaces": ["work"],
                "include_channels": ["#home/offline"],
                "future": {"enabled": true},
            },
            "current": {
                "view": "channels",
                "workspace": "Home",
                "include_workspaces": ["work"],
                "include_channels": ["#home/offline", "#work/offline"],
                "future": {"enabled": false},
                "relay": "wss://new-relay.example",
            },
            "draft": {
                "view": "channels",
                "include_stopped_sessions": false,
                "selections": {"include_workspaces": [], "include_channels": ["#home/offline"]}
            }
        });
        let result = patch_mount_options(&request.to_string()).unwrap();
        let options: Value = serde_json::from_slice(&result).unwrap();
        assert_eq!(
            options,
            json!({
                "view": "channels",
                "include_channels": ["#home/offline", "#work/offline"],
                "future": {"enabled": false},
                "relay": "wss://new-relay.example",
            })
        );
    }

    #[test]
    fn option_patch_rejects_changes_to_either_side_of_a_modified_filter_pair() {
        let mut request = json!({
            "original": {"include_channels": ["#home/news"]},
            "current": {"include_channels": ["#home/releases"]},
            "draft": {
                "view": "all",
                "include_stopped_sessions": false,
                "selections": {"include_channels": ["#home/news", "#home/private"]}
            }
        });
        for current in [
            json!({"include_channels": ["#home/releases"]}),
            json!({"include_channels": ["#home/news"], "exclude_channels": ["#HOME/private"]}),
        ] {
            request["current"] = current;
            assert!(matches!(
                patch_mount_options(&request.to_string()),
                Err(PluginError::InvalidAction(detail)) if detail.contains("mount changed")
            ));
        }
    }

    #[test]
    fn local_picker_uses_the_same_workspace_identity_and_scope_as_mount_matching() {
        let request = json!({
            "filters": {
                "workspace": " #Alpha ",
                "include_workspaces": ["alpha"],
                "exclude_workspaces": [" BETA "],
                "include_channels": ["#alpha/news", "#beta/offline"]
            },
            "catalog": {
                "workspaces": ["alpha", "ALPHA", "beta"],
                "channels": [
                    {"path": "#alpha/news", "workspace": "#ALPHA", "about": "Alpha"},
                    {"path": "#beta/news", "workspace": "beta"}
                ]
            }
        });
        let plugin = MosaicoPlugin::new();
        // No mount, group enablement, configured identity, or relay is required.
        let bytes = plugin
            .query_plugin("mount_filters", &request.to_string())
            .unwrap();
        let response: FilterResponse = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(response.selections[&Filter::IncludeWorkspaces], ["#Alpha"]);
        let channels = &response.rows[&Filter::IncludeChannels];
        assert_eq!(channels.len(), 2);
        assert!(channels[0].available && channels[0].selected);
        assert_eq!(channels[0].id, "alpha/news");
        assert!(!channels[1].available && channels[1].selected);
        assert_eq!(channels[1].value, "#beta/offline");

        let mounted: MosaicoMountFilters =
            serde_json::from_value(request["filters"].clone()).unwrap();
        assert!(mounted.matches_channel("#ALPHA/NEWS"));
        assert!(!mounted.matches_channel("#BETA/NEWS"));
    }

    #[test]
    fn toggling_removes_opposing_matches_and_can_remove_uncataloged_selections() {
        let mut request = json!({
            "filters": {
                "exclude_workspaces": ["#ALPHA"],
                "exclude_channels": ["#ALPHA/private"]
            },
            "catalog": {
                "workspaces": ["alpha"],
                "channels": [{"path": "#alpha/news", "workspace": "alpha"}]
            },
            "edit": {"filter": "include_workspaces", "value": " #ALPHA "}
        });
        let response: FilterResponse =
            serde_json::from_slice(&edit_mount_filters(&request.to_string()).unwrap()).unwrap();
        assert_eq!(response.selections[&Filter::IncludeWorkspaces], ["alpha"]);
        assert!(response.selections[&Filter::ExcludeWorkspaces].is_empty());
        assert_eq!(response.rows[&Filter::IncludeChannels][0].id, "alpha/news");

        request["catalog"] = json!({});
        request["filters"] = serde_json::to_value(response.selections).unwrap();
        request["edit"] = json!({"filter":"exclude_channels","value":"alpha/PRIVATE"});
        let response: FilterResponse =
            serde_json::from_slice(&edit_mount_filters(&request.to_string()).unwrap()).unwrap();
        assert!(response.selections[&Filter::ExcludeChannels].is_empty());
    }
}
