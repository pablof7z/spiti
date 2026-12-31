//! Single path-resolution and mount-discovery boundary (`NamespaceRouter`).
//!
//! Resolves every `LogicalPath` against:
//! 1. Real Loro notes via `PathResolver::resolve_existing` (ALWAYS wins on exact collision).
//! 2. Synced `.settings.json` mounts (`Vec<MountBinding>`).
//! 3. Compiled `PathProvider`s in `PluginRegistry` (or `UnavailablePlugin` if not compiled on this device).

use std::collections::BTreeSet;
use std::sync::Arc;

use spiti_plugin_api::{JsonObject, PathProvider, PluginError, ProviderContext, validate_rel_path};

use crate::logical_path::{LogicalPath, PathResolver};
use crate::plugins::PluginRegistry;
use crate::plugins::config::{MountBinding, MountMatcher};
use crate::workspace_path::WorkspacePath;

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
        options: JsonObject,
    },
    UnavailablePlugin {
        plugin_id: String,
        mount_id: String,
        logical_path: LogicalPath,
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
}

pub struct NamespaceRouter<'a> {
    resolver: &'a PathResolver,
    mounts: &'a [MountBinding],
    registry: &'a PluginRegistry,
    group_id: String,
}

impl<'a> NamespaceRouter<'a> {
    pub fn new(
        resolver: &'a PathResolver,
        mounts: &'a [MountBinding],
        registry: &'a PluginRegistry,
        group_id: String,
    ) -> Self {
        Self {
            resolver,
            mounts,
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

        if self.registry.path_provider(&binding.plugin_id).is_none() {
            return Some(ResolvedPath::UnavailablePlugin {
                plugin_id: binding.plugin_id.clone(),
                mount_id: binding.id.clone(),
                logical_path: logical_path.clone(),
            });
        }

        Some(ResolvedPath::Plugin {
            plugin_id: binding.plugin_id.clone(),
            mount_id: binding.id.clone(),
            mount_root,
            rel_path,
            logical_path: logical_path.clone(),
            options: binding.options.clone(),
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
                options,
                ..
            }) => {
                let provider = self
                    .registry
                    .path_provider(&plugin_id)
                    .ok_or_else(|| PluginError::NotFound(format!("plugin {plugin_id}")))?;
                let ctx = ProviderContext {
                    group_id: self.group_id.clone(),
                    mount_id,
                    options,
                };
                Ok((provider, ctx, mount_root, rel_path))
            }
            Some(ResolvedPath::UnavailablePlugin { plugin_id, .. }) => {
                Err(PluginError::CapabilityDenied(format!(
                    "Plugin `{plugin_id}` is not compiled on this device"
                )))
            }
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

        for binding in self.mounts {
            let roots: Vec<LogicalPath> = match &binding.matcher {
                MountMatcher::Exact(mp) => vec![mp.clone()],
                MountMatcher::Pattern(pat) => expand_pattern_mounts(pat, existing_logical_dirs),
            };

            let available = self.registry.path_provider(&binding.plugin_id).is_some();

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

        for binding in self.mounts {
            let matched = match &binding.matcher {
                MountMatcher::Exact(mp) => match_exact_prefix(mp, target)
                    .map(|rel| (true, mp.as_str().len(), mp.clone(), rel)),
                MountMatcher::Pattern(pat) => match_pattern_prefix(pat, target)
                    .map(|(root, rel)| (false, root.as_str().len(), root, rel)),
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
    if target.is_root() {
        return None;
    }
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
    use spiti_plugin_api::{
        ArtifactPayload, PathProvider, PluginCapabilities, PluginDescriptor, PluginError,
        PluginRevisionStream, ProviderAction, ProviderActionResult, ProviderContext,
        SpitiRustPlugin, VirtualNode, VirtualPage,
    };

    struct StubVirtualProvider;

    impl PathProvider for StubVirtualProvider {
        fn provider_id(&self) -> &'static str {
            "stub-virtual"
        }

        fn list_children(
            &self,
            _ctx: &ProviderContext,
            _rel_path: &str,
            _cursor: Option<&str>,
            _limit: usize,
        ) -> Result<VirtualPage, PluginError> {
            Ok(VirtualPage {
                nodes: Vec::new(),
                next_cursor: None,
            })
        }

        fn stat(&self, _ctx: &ProviderContext, rel_path: &str) -> Result<VirtualNode, PluginError> {
            Ok(VirtualNode {
                rel_path: rel_path.to_string(),
                title: rel_path.to_string(),
                is_container: false,
                resource_kind: "stub.item".to_string(),
                icon: None,
                badge_text: None,
                status_tone: None,
            })
        }

        fn read(
            &self,
            _ctx: &ProviderContext,
            _rel_path: &str,
        ) -> Result<ArtifactPayload, PluginError> {
            Err(PluginError::NotFound("stub".to_string()))
        }

        fn open_stream(
            &self,
            _ctx: &ProviderContext,
            _rel_path: &str,
        ) -> Result<Box<dyn PluginRevisionStream>, PluginError> {
            Err(PluginError::NotFound("stub".to_string()))
        }

        fn invoke(
            &self,
            _ctx: &ProviderContext,
            _rel_path: &str,
            _action: ProviderAction,
        ) -> Result<ProviderActionResult, PluginError> {
            Err(PluginError::NotFound("stub".to_string()))
        }
    }

    struct StubVirtualPlugin;

    impl SpitiRustPlugin for StubVirtualPlugin {
        fn descriptor(&self) -> PluginDescriptor {
            PluginDescriptor {
                id: "stub-virtual",
                display_name: "Stub Virtual",
                capabilities: PluginCapabilities {
                    provides_paths: true,
                    ..Default::default()
                },
            }
        }

        fn path_provider(&self) -> Option<Arc<dyn PathProvider>> {
            Some(Arc::new(StubVirtualProvider))
        }
    }

    #[test]
    fn loro_note_wins_over_virtual_mount_and_uncompiled_degrades_cleanly() {
        let existing = vec![WorkspacePath::parse("virtual/stub.md").unwrap()];
        let resolver = PathResolver::new(&existing);
        let mounts = vec![
            MountBinding {
                id: "m-stub".to_string(),
                matcher: MountMatcher::Exact(LogicalPath::parse("/virtual/stub").unwrap()),
                plugin_id: "stub-virtual".to_string(),
                options: JsonObject::empty(),
            },
            MountBinding {
                id: "m-missing".to_string(),
                matcher: MountMatcher::Exact(LogicalPath::parse("/virtual/other").unwrap()),
                plugin_id: "missing-plugin".to_string(),
                options: JsonObject::empty(),
            },
        ];
        let registry = PluginRegistry::new(vec![Arc::new(StubVirtualPlugin)]);
        let router = NamespaceRouter::new(&resolver, &mounts, &registry, "g1".to_string());

        // Exact collision: Loro wins
        let exact = router.resolve(&LogicalPath::parse("/virtual/stub").unwrap());
        assert!(matches!(exact, Some(ResolvedPath::Loro { .. })));

        // Subpath under mount: resolves to stub-virtual
        let child = router.resolve(&LogicalPath::parse("/virtual/stub/item-1").unwrap());
        assert!(matches!(
            child,
            Some(ResolvedPath::Plugin { ref plugin_id, ref rel_path, .. })
                if plugin_id == "stub-virtual" && rel_path == "item-1"
        ));

        // Uncompiled plugin: UnavailablePlugin
        let missing = router.resolve(&LogicalPath::parse("/virtual/other/x").unwrap());
        assert!(matches!(
            missing,
            Some(ResolvedPath::UnavailablePlugin { .. })
        ));
    }
}
