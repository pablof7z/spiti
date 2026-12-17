//! Single path-resolution and mount-discovery boundary (`NamespaceRouter`).
//!
//! Resolves every `LogicalPath` against:
//! 1. Real Loro notes via `PathResolver::resolve_existing` (ALWAYS wins on exact collision).
//! 2. Synced `.settings.json` mounts (`PluginGroupConfig`).
//! 3. Compiled `PathProvider`s in `PluginRegistry` (or `UnavailablePlugin` if disabled / not compiled).

use std::collections::BTreeSet;
use std::sync::Arc;

use spiti_plugin_api::{PathProvider, PluginError, ProviderContext, validate_rel_path};

use crate::logical_path::{LogicalPath, PathResolver};
use crate::plugins::PluginRegistry;
use crate::plugins::config::{MountBinding, PluginGroupConfig};
use crate::workspace_path::WorkspacePath;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UnavailableReason {
    NotCompiled,
    DisabledInGroup,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ResolvedPath {
    Loro {
        storage_path: WorkspacePath,
        logical_path: LogicalPath,
    },
    Plugin {
        plugin_id: String,
        mount_id: String,
        mount_root: LogicalPath,
        rel_path: String,
        logical_path: LogicalPath,
        options_json: String,
    },
    UnavailablePlugin {
        plugin_id: String,
        mount_id: String,
        logical_path: LogicalPath,
        reason: UnavailableReason,
    },
}

/// Materialized mount point ready for sidebar rendering (clients never run glob matching).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MountPointNode {
    pub mount_id: String,
    pub logical_path: LogicalPath,
    pub parent_logical_path: LogicalPath,
    pub title: String,
    pub plugin_id: String,
    pub available: bool,
    pub unavailable_reason: Option<UnavailableReason>,
}

pub struct NamespaceRouter<'a> {
    resolver: &'a PathResolver,
    config: &'a PluginGroupConfig,
    registry: &'a PluginRegistry,
    group_id: String,
}

impl<'a> NamespaceRouter<'a> {
    pub fn new(
        resolver: &'a PathResolver,
        config: &'a PluginGroupConfig,
        registry: &'a PluginRegistry,
        group_id: String,
    ) -> Self {
        Self {
            resolver,
            config,
            registry,
            group_id,
        }
    }

    /// Resolves any canonical `LogicalPath` with strict Loro-wins precedence.
    pub fn resolve(&self, logical_path: &LogicalPath) -> Option<ResolvedPath> {
        // 1. Real Loro note ALWAYS wins on exact collision.
        if let Some(storage_path) = self.resolver.resolve_existing(logical_path) {
            return Some(ResolvedPath::Loro {
                storage_path: storage_path.clone(),
                logical_path: logical_path.clone(),
            });
        }

        // 2. Match synced mounts (exact > pattern, longer prefix > shorter, tie-break by id).
        let (binding, mount_root, rel_path) = self.best_mount_match(logical_path)?;

        if !self.config.is_enabled(&binding.plugin_id) {
            return Some(ResolvedPath::UnavailablePlugin {
                plugin_id: binding.plugin_id.clone(),
                mount_id: binding.id.clone(),
                logical_path: logical_path.clone(),
                reason: UnavailableReason::DisabledInGroup,
            });
        }

        if self.registry.path_provider(&binding.plugin_id).is_none() {
            return Some(ResolvedPath::UnavailablePlugin {
                plugin_id: binding.plugin_id.clone(),
                mount_id: binding.id.clone(),
                logical_path: logical_path.clone(),
                reason: UnavailableReason::NotCompiled,
            });
        }

        Some(ResolvedPath::Plugin {
            plugin_id: binding.plugin_id.clone(),
            mount_id: binding.id.clone(),
            mount_root,
            rel_path,
            logical_path: logical_path.clone(),
            options_json: binding.options_json.clone(),
        })
    }

    /// Resolves a virtual path directly to `(Arc<dyn PathProvider>, ProviderContext, mount_root, rel_path)`
    /// so callers can drop any store mutex before executing provider I/O.
    pub fn resolve_provider(
        &self,
        logical_path: &LogicalPath,
    ) -> Result<(Arc<dyn PathProvider>, ProviderContext, LogicalPath, String), PluginError> {
        match self.resolve(logical_path) {
            Some(ResolvedPath::Plugin {
                plugin_id,
                mount_id,
                mount_root,
                rel_path,
                options_json,
                ..
            }) => {
                let provider = self
                    .registry
                    .path_provider(&plugin_id)
                    .ok_or_else(|| PluginError::NotFound(format!("plugin {plugin_id}")))?;
                let ctx = ProviderContext {
                    group_id: self.group_id.clone(),
                    mount_id,
                    options_json,
                };
                Ok((provider, ctx, mount_root, rel_path))
            }
            Some(ResolvedPath::UnavailablePlugin {
                plugin_id, reason, ..
            }) => Err(PluginError::CapabilityDenied(match reason {
                UnavailableReason::NotCompiled => {
                    format!("Plugin `{plugin_id}` is not compiled on this device")
                }
                UnavailableReason::DisabledInGroup => {
                    format!("Plugin `{plugin_id}` is disabled in this group")
                }
            })),
            _ => Err(PluginError::NotFound(logical_path.as_str().to_string())),
        }
    }

    /// Materializes concrete mount points for the workspace sidebar (expanding pattern mounts
    /// against existing Loro directory prefixes so Swift/Kotlin never run glob matching).
    pub fn workspace_mount_points(
        &self,
        existing_logical_dirs: &[LogicalPath],
    ) -> Vec<MountPointNode> {
        let mut seen = BTreeSet::new();
        let mut out = Vec::new();

        for binding in &self.config.mounts {
            let roots: Vec<LogicalPath> = if let Some(mp) = &binding.mount_path {
                vec![mp.clone()]
            } else if let Some(pat) = &binding.pattern {
                expand_pattern_mounts(pat, existing_logical_dirs)
            } else {
                Vec::new()
            };

            let enabled = self.config.is_enabled(&binding.plugin_id);
            let compiled = self.registry.path_provider(&binding.plugin_id).is_some();
            let (available, unavailable_reason) = match (enabled, compiled) {
                (true, true) => (true, None),
                (false, _) => (false, Some(UnavailableReason::DisabledInGroup)),
                (true, false) => (false, Some(UnavailableReason::NotCompiled)),
            };

            for mount_root in roots {
                if !seen.insert(mount_root.as_str().to_string()) {
                    continue;
                }
                let parent = mount_root.parent().unwrap_or_else(LogicalPath::root);
                let title = mount_root
                    .leaf()
                    .unwrap_or(binding.plugin_id.as_str())
                    .to_string();
                out.push(MountPointNode {
                    mount_id: binding.id.clone(),
                    logical_path: mount_root,
                    parent_logical_path: parent,
                    title,
                    plugin_id: binding.plugin_id.clone(),
                    available,
                    unavailable_reason,
                });
            }
        }
        out
    }

    /// Validates a provider-returned `rel_path` and joins it safely under `mount_root`.
    pub fn join_mount_rel_path(
        mount_root: &LogicalPath,
        rel_path: &str,
    ) -> Result<LogicalPath, PluginError> {
        let clean = validate_rel_path(rel_path)?;
        if clean.is_empty() {
            return Ok(mount_root.clone());
        }
        let joined = format!("{}/{clean}", mount_root.as_str().trim_end_matches('/'));
        LogicalPath::parse(&joined)
            .map_err(|_| PluginError::InvalidAction(format!("invalid virtual path: {joined}")))
    }

    fn best_mount_match(
        &self,
        target: &LogicalPath,
    ) -> Option<(&'a MountBinding, LogicalPath, String)> {
        let mut best: Option<(bool, usize, &str, &'a MountBinding, LogicalPath, String)> = None;

        for binding in &self.config.mounts {
            let matched = if let Some(mp) = &binding.mount_path {
                match_exact_prefix(mp, target).map(|rel| (true, mp.as_str().len(), mp.clone(), rel))
            } else if let Some(pat) = &binding.pattern {
                match_pattern_prefix(pat, target)
                    .map(|(root, rel)| (false, root.as_str().len(), root, rel))
            } else {
                None
            };

            if let Some((is_exact, prefix_len, root, rel)) = matched {
                let candidate_key = (is_exact, prefix_len, binding.id.as_str());
                let replace = match &best {
                    None => true,
                    Some((b_exact, b_len, b_id, _, _, _)) => {
                        (
                            candidate_key.0,
                            candidate_key.1,
                            std::cmp::Reverse(candidate_key.2),
                        ) > (*b_exact, *b_len, std::cmp::Reverse(*b_id))
                    }
                };
                if replace {
                    best = Some((
                        is_exact,
                        prefix_len,
                        binding.id.as_str(),
                        binding,
                        root,
                        rel,
                    ));
                }
            }
        }

        best.map(|(_, _, _, binding, root, rel)| (binding, root, rel))
    }
}

fn match_exact_prefix(mount_root: &LogicalPath, target: &LogicalPath) -> Option<String> {
    let root = mount_root.as_str();
    let t = target.as_str();
    if t == root {
        return Some(String::new());
    }
    let rest = t.strip_prefix(root)?.strip_prefix('/')?;
    Some(rest.to_string())
}

fn match_pattern_prefix(pattern: &str, target: &LogicalPath) -> Option<(LogicalPath, String)> {
    let pat_segs: Vec<&str> = pattern.trim_start_matches('/').split('/').collect();
    let target_segs: Vec<&str> = target.as_str().trim_start_matches('/').split('/').collect();
    if target_segs.len() < pat_segs.len() {
        return None;
    }
    for (p, t) in pat_segs.iter().zip(target_segs.iter()) {
        if *p != "*" && *p != *t {
            return None;
        }
    }
    let root_str = format!("/{}", target_segs[..pat_segs.len()].join("/"));
    let root = LogicalPath::parse(&root_str).ok()?;
    let rel = target_segs[pat_segs.len()..].join("/");
    Some((root, rel))
}

fn expand_pattern_mounts(pattern: &str, existing_dirs: &[LogicalPath]) -> Vec<LogicalPath> {
    let pat_segs: Vec<&str> = pattern.trim_start_matches('/').split('/').collect();
    if pat_segs.len() < 2 {
        return Vec::new();
    }
    let parent_pat = &pat_segs[..pat_segs.len() - 1];
    let leaf_seg = pat_segs[pat_segs.len() - 1];
    if leaf_seg == "*" {
        return Vec::new();
    }

    let mut out = Vec::new();
    for dir in existing_dirs {
        let dir_segs: Vec<&str> = dir.as_str().trim_start_matches('/').split('/').collect();
        if dir_segs.len() != parent_pat.len() {
            continue;
        }
        if parent_pat
            .iter()
            .zip(dir_segs.iter())
            .all(|(p, d)| *p == "*" || *p == *d)
        {
            let full = format!("{}/{leaf_seg}", dir.as_str().trim_end_matches('/'));
            if let Ok(lp) = LogicalPath::parse(&full) {
                out.push(lp);
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use spiti_plugin_echo_test::EchoTestPlugin;

    #[test]
    fn loro_note_wins_over_virtual_mount_and_uncompiled_degrades_cleanly() {
        let existing = vec![WorkspacePath::parse("virtual/echo.md").unwrap()];
        let resolver = PathResolver::new(&existing);
        let cfg = PluginGroupConfig {
            enabled: vec!["echo-test".to_string(), "missing-plugin".to_string()],
            mounts: vec![
                MountBinding {
                    id: "m-echo".to_string(),
                    mount_path: Some(LogicalPath::parse("/virtual/echo").unwrap()),
                    pattern: None,
                    plugin_id: "echo-test".to_string(),
                    options_json: "{}".to_string(),
                },
                MountBinding {
                    id: "m-missing".to_string(),
                    mount_path: Some(LogicalPath::parse("/virtual/other").unwrap()),
                    pattern: None,
                    plugin_id: "missing-plugin".to_string(),
                    options_json: "{}".to_string(),
                },
            ],
        };
        let registry = PluginRegistry::new(vec![Arc::new(EchoTestPlugin::new())]);
        let router = NamespaceRouter::new(&resolver, &cfg, &registry, "g1".to_string());

        // Exact collision: Loro wins
        let exact = router.resolve(&LogicalPath::parse("/virtual/echo").unwrap());
        assert!(matches!(exact, Some(ResolvedPath::Loro { .. })));

        // Subpath under mount: resolves to echo-test
        let child = router.resolve(&LogicalPath::parse("/virtual/echo/item-1").unwrap());
        assert!(matches!(
            child,
            Some(ResolvedPath::Plugin { ref plugin_id, ref rel_path, .. })
                if plugin_id == "echo-test" && rel_path == "item-1"
        ));

        // Uncompiled plugin: UnavailablePlugin(NotCompiled)
        let missing = router.resolve(&LogicalPath::parse("/virtual/other/x").unwrap());
        assert!(matches!(
            missing,
            Some(ResolvedPath::UnavailablePlugin {
                reason: UnavailableReason::NotCompiled,
                ..
            })
        ));
    }
}
