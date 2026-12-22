//! Branded path-scope types for filtered peer replication and local boundary enforcement.

use anyhow::Result;
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use unicode_casefold::UnicodeCaseFold;
use unicode_normalization::UnicodeNormalization;

use crate::{
    logical_path::{LogicalPath, PathResolver},
    workspace_path::{AssetPath, SettingsPath, WorkspacePath},
};

#[derive(Clone, Debug, Default, Eq, PartialEq)]
enum PersistedScope {
    #[default]
    Unrestricted,
    /// Non-empty, deduplicated, ancestor-pruned, sorted by `LogicalPath::comparison_key()`.
    Prefixes(Vec<LogicalPath>),
}

/// Validated peer scope persisted in `PEOPLE_ROOM` (`peer_scopes` map).
#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct PathScope(PersistedScope);

#[derive(Clone, Debug, Eq, PartialEq)]
enum IntersectedScope {
    Unrestricted,
    /// May be empty (matches nothing when two restricted peers have disjoint scopes).
    Prefixes(Vec<LogicalPath>),
}

/// Pairwise replication filter computed as `own_scope.intersect(&remote_scope)`.
/// Never serialized.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct EffectiveScope(IntersectedScope);

fn canonicalize_prefixes(mut paths: Vec<LogicalPath>) -> Vec<LogicalPath> {
    paths.sort_by(|a, b| {
        a.comparison_key()
            .cmp(&b.comparison_key())
            .then_with(|| a.as_str().cmp(b.as_str()))
    });
    let mut pruned: Vec<LogicalPath> = Vec::with_capacity(paths.len());
    for candidate in paths {
        if pruned
            .iter()
            .any(|ancestor| candidate.is_at_or_below(ancestor))
        {
            continue;
        }
        pruned.push(candidate);
    }
    pruned
}

impl PathScope {
    pub const fn unrestricted() -> Self {
        Self(PersistedScope::Unrestricted)
    }

    /// Parses and canonicalizes a list of logical path prefixes.
    ///
    /// Empty input or any entry resolving to root `"/"` yields `PathScope::unrestricted()`.
    /// Otherwise prefixes are validated, deduplicated, ancestor-pruned, and sorted by
    /// `LogicalPath::comparison_key()`.
    pub fn parse<I, S>(raw: I) -> Result<Self>
    where
        I: IntoIterator<Item = S>,
        S: AsRef<str>,
    {
        let parsed: Vec<LogicalPath> = raw
            .into_iter()
            .map(|item| LogicalPath::parse(item.as_ref()))
            .collect::<Result<_>>()?;
        if parsed.is_empty() || parsed.iter().any(LogicalPath::is_root) {
            return Ok(Self::unrestricted());
        }
        let pruned = canonicalize_prefixes(parsed);
        debug_assert!(!pruned.is_empty());
        Ok(Self(PersistedScope::Prefixes(pruned)))
    }

    pub fn is_unrestricted(&self) -> bool {
        matches!(self.0, PersistedScope::Unrestricted)
    }

    pub fn prefixes(&self) -> &[LogicalPath] {
        match &self.0 {
            PersistedScope::Unrestricted => &[],
            PersistedScope::Prefixes(prefixes) => prefixes.as_slice(),
        }
    }

    pub fn as_strings(&self) -> Vec<String> {
        self.prefixes()
            .iter()
            .map(|p| p.as_str().to_owned())
            .collect()
    }

    /// Computes the pairwise effective scope enforced between two peers.
    pub fn intersect(&self, other: &Self) -> EffectiveScope {
        match (&self.0, &other.0) {
            (PersistedScope::Unrestricted, PersistedScope::Unrestricted) => {
                EffectiveScope(IntersectedScope::Unrestricted)
            }
            (PersistedScope::Unrestricted, PersistedScope::Prefixes(b)) => {
                EffectiveScope(IntersectedScope::Prefixes(b.clone()))
            }
            (PersistedScope::Prefixes(a), PersistedScope::Unrestricted) => {
                EffectiveScope(IntersectedScope::Prefixes(a.clone()))
            }
            (PersistedScope::Prefixes(a), PersistedScope::Prefixes(b)) => {
                let mut candidates = Vec::new();
                for p in a {
                    if b.iter().any(|q| p.is_at_or_below(q)) {
                        candidates.push(p.clone());
                    }
                }
                for q in b {
                    if a.iter().any(|p| q.is_at_or_below(p)) {
                        candidates.push(q.clone());
                    }
                }
                EffectiveScope(IntersectedScope::Prefixes(canonicalize_prefixes(
                    candidates,
                )))
            }
        }
    }

    pub fn matches_logical(&self, path: &LogicalPath) -> bool {
        match &self.0 {
            PersistedScope::Unrestricted => true,
            PersistedScope::Prefixes(prefixes) => {
                prefixes.iter().any(|prefix| path.is_at_or_below(prefix))
            }
        }
    }

    pub fn matches_workspace_path(&self, path: &WorkspacePath, resolver: &PathResolver) -> bool {
        match &self.0 {
            PersistedScope::Unrestricted => true,
            PersistedScope::Prefixes(_) => {
                self.matches_logical(&resolver.logical_for_storage(path))
            }
        }
    }

    pub fn matches_asset_path(&self, path: &AssetPath) -> bool {
        match &self.0 {
            PersistedScope::Unrestricted => true,
            PersistedScope::Prefixes(prefixes) => {
                prefixes.iter().any(|prefix| path.is_at_or_below(prefix))
            }
        }
    }

    pub fn matches_settings_path(&self, path: &SettingsPath) -> bool {
        match &self.0 {
            PersistedScope::Unrestricted => true,
            PersistedScope::Prefixes(prefixes) => {
                prefixes.iter().any(|prefix| path.is_at_or_below(prefix))
            }
        }
    }

    /// Whether a validated mount pattern (e.g. `"/projects/*/agents"` or `"/secret/*"`)
    /// can match any logical path covered by this scope.
    pub fn matches_mount_pattern(&self, pattern: &str) -> bool {
        let PersistedScope::Prefixes(prefixes) = &self.0 else {
            return true;
        };
        let folded_pattern: String = pattern
            .trim()
            .trim_start_matches('/')
            .case_fold()
            .nfc()
            .collect();
        let pat_segs: Vec<&str> = folded_pattern
            .split('/')
            .filter(|seg| !seg.is_empty())
            .collect();
        if pat_segs.is_empty() {
            return false;
        }
        prefixes.iter().any(|prefix| {
            let folded_prefix = prefix.comparison_key();
            let prefix_segs = folded_prefix
                .trim_start_matches('/')
                .split('/')
                .filter(|seg| !seg.is_empty());
            pat_segs
                .iter()
                .zip(prefix_segs)
                .all(|(pat_seg, prefix_seg)| *pat_seg == "*" || *pat_seg == prefix_seg)
        })
    }
}

impl Serialize for PathScope {
    fn serialize<S: Serializer>(&self, serializer: S) -> std::result::Result<S::Ok, S::Error> {
        let raw: Vec<&str> = self.prefixes().iter().map(LogicalPath::as_str).collect();
        raw.serialize(serializer)
    }
}

impl<'de> Deserialize<'de> for PathScope {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> std::result::Result<Self, D::Error> {
        let raw = Vec::<String>::deserialize(deserializer)?;
        Self::parse(raw).map_err(serde::de::Error::custom)
    }
}

impl EffectiveScope {
    pub const fn unrestricted() -> Self {
        Self(IntersectedScope::Unrestricted)
    }

    pub fn is_unrestricted(&self) -> bool {
        matches!(self.0, IntersectedScope::Unrestricted)
    }

    pub fn is_empty(&self) -> bool {
        matches!(&self.0, IntersectedScope::Prefixes(prefixes) if prefixes.is_empty())
    }

    pub fn prefixes(&self) -> &[LogicalPath] {
        match &self.0 {
            IntersectedScope::Unrestricted => &[],
            IntersectedScope::Prefixes(prefixes) => prefixes.as_slice(),
        }
    }

    pub fn matches_logical(&self, path: &LogicalPath) -> bool {
        match &self.0 {
            IntersectedScope::Unrestricted => true,
            IntersectedScope::Prefixes(prefixes) => {
                prefixes.iter().any(|prefix| path.is_at_or_below(prefix))
            }
        }
    }

    pub fn matches_workspace_path(&self, path: &WorkspacePath, resolver: &PathResolver) -> bool {
        match &self.0 {
            IntersectedScope::Unrestricted => true,
            IntersectedScope::Prefixes(_) => {
                self.matches_logical(&resolver.logical_for_storage(path))
            }
        }
    }

    pub fn matches_asset_path(&self, path: &AssetPath) -> bool {
        match &self.0 {
            IntersectedScope::Unrestricted => true,
            IntersectedScope::Prefixes(prefixes) => {
                prefixes.iter().any(|prefix| path.is_at_or_below(prefix))
            }
        }
    }

    pub fn matches_settings_path(&self, path: &SettingsPath) -> bool {
        match &self.0 {
            IntersectedScope::Unrestricted => true,
            IntersectedScope::Prefixes(prefixes) => {
                prefixes.iter().any(|prefix| path.is_at_or_below(prefix))
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_normalizes_deduplicates_prunes_and_sorts() {
        assert!(
            PathScope::parse::<[&str; 0], _>([])
                .unwrap()
                .is_unrestricted()
        );
        assert!(PathScope::parse(["/"]).unwrap().is_unrestricted());
        assert!(
            PathScope::parse(["/journal", "///"])
                .unwrap()
                .is_unrestricted()
        );
        assert!(PathScope::parse([""]).is_err());
        assert!(PathScope::parse(["/", ""]).is_err());

        let scope = PathScope::parse([
            "/work/alpha",
            "journal/2026/12",
            "/Journal",
            "/journal/",
            "/work",
        ])
        .unwrap();
        assert!(!scope.is_unrestricted());
        assert_eq!(scope.as_strings(), vec!["/Journal", "/work"]);

        // Lossless JSON round-trip for restricted and unrestricted scopes.
        let json = serde_json::to_string(&scope).unwrap();
        assert_eq!(json, r#"["/Journal","/work"]"#);
        assert_eq!(serde_json::from_str::<PathScope>(&json).unwrap(), scope);

        let unres = PathScope::unrestricted();
        let unres_json = serde_json::to_string(&unres).unwrap();
        assert_eq!(unres_json, "[]");
        assert_eq!(
            serde_json::from_str::<PathScope>(&unres_json).unwrap(),
            unres
        );
    }

    #[test]
    fn case_folding_and_sibling_prefix_exclusion() {
        let scope = PathScope::parse(["/journal", "/caf\u{00e9}"]).unwrap();

        assert!(scope.matches_logical(&LogicalPath::parse("/journal").unwrap()));
        assert!(scope.matches_logical(&LogicalPath::parse("/Journal/2026-12-21").unwrap()));
        assert!(scope.matches_logical(&LogicalPath::parse("/CAF\u{00c9}/menu").unwrap()));
        // NFD input is NFC-normalized on parse.
        assert!(scope.matches_logical(&LogicalPath::parse("/cafe\u{0301}/beans").unwrap()));

        // Sibling prefixes must never match.
        assert!(!scope.matches_logical(&LogicalPath::parse("/journal-old").unwrap()));
        assert!(!scope.matches_logical(&LogicalPath::parse("/journal-old/2026-12-21").unwrap()));
        assert!(!scope.matches_logical(&LogicalPath::parse("/").unwrap()));
    }

    #[test]
    fn asset_path_supports_239_byte_filenames_and_excludes_siblings() {
        let scope = PathScope::parse(["/journal"]).unwrap();
        // 239-byte filename fails `LogicalPath::parse` (which adds ".md" > 240 bytes),
        // but must work through `AssetPath::is_at_or_below`.
        let long_name = format!("{}.jpg", "a".repeat(235));
        assert_eq!(long_name.len(), 239);
        let in_scope = AssetPath::parse(&format!("Journal/2026-12-21/{long_name}")).unwrap();
        let sibling = AssetPath::parse(&format!("journal-old/{long_name}")).unwrap();
        let root_asset = AssetPath::parse(&long_name).unwrap();

        assert!(scope.matches_asset_path(&in_scope));
        assert!(!scope.matches_asset_path(&sibling));
        assert!(!scope.matches_asset_path(&root_asset));
        assert!(PathScope::unrestricted().matches_asset_path(&root_asset));
    }

    #[test]
    fn settings_path_matches_nested_and_excludes_root_when_restricted() {
        let scope = PathScope::parse(["/journal"]).unwrap();
        let root_settings = SettingsPath::parse(".settings.json").unwrap();
        let journal_settings = SettingsPath::parse("Journal/.settings.json").unwrap();
        let nested_settings = SettingsPath::parse("journal/2026/.settings.json").unwrap();
        let sibling_settings = SettingsPath::parse("journal-old/.settings.json").unwrap();

        assert!(!scope.matches_settings_path(&root_settings));
        assert!(scope.matches_settings_path(&journal_settings));
        assert!(scope.matches_settings_path(&nested_settings));
        assert!(!scope.matches_settings_path(&sibling_settings));
        assert!(PathScope::unrestricted().matches_settings_path(&root_settings));
    }

    #[test]
    fn workspace_path_handles_coexisting_dir_md_and_readme_md() {
        let dir_md = WorkspacePath::parse("dir.md").unwrap();
        let dir_readme = WorkspacePath::parse("dir/README.md").unwrap();
        let dir_child = WorkspacePath::parse("dir/child.md").unwrap();
        let sibling_md = WorkspacePath::parse("dir-other.md").unwrap();

        // Coexisting `dir.md` (/dir) and `dir/README.md` (/dir/README).
        let coexisting = PathResolver::new([&dir_md, &dir_readme, &dir_child, &sibling_md]);
        let under_dir = PathScope::parse(["/dir"]).unwrap();
        assert!(under_dir.matches_workspace_path(&dir_md, &coexisting));
        assert!(under_dir.matches_workspace_path(&dir_readme, &coexisting));
        assert!(under_dir.matches_workspace_path(&dir_child, &coexisting));
        assert!(!under_dir.matches_workspace_path(&sibling_md, &coexisting));

        let only_readme = PathScope::parse(["/dir/README"]).unwrap();
        assert!(!only_readme.matches_workspace_path(&dir_md, &coexisting));
        assert!(only_readme.matches_workspace_path(&dir_readme, &coexisting));
        assert!(!only_readme.matches_workspace_path(&dir_child, &coexisting));

        // Solo `dir/README.md` backs `/dir`, not `/dir/README`.
        let solo = PathResolver::new([&dir_readme]);
        assert!(under_dir.matches_workspace_path(&dir_readme, &solo));
        assert!(!only_readme.matches_workspace_path(&dir_readme, &solo));
    }

    #[test]
    fn intersect_handles_unrestricted_overlapping_and_disjoint_scopes() {
        let unres = PathScope::unrestricted();
        let a = PathScope::parse(["/journal", "/work/alpha"]).unwrap();
        let b = PathScope::parse(["/Journal/2026", "/work"]).unwrap();
        let disjoint = PathScope::parse(["/personal"]).unwrap();

        assert!(unres.intersect(&unres).is_unrestricted());
        assert_eq!(unres.intersect(&a).prefixes(), a.prefixes());
        assert_eq!(a.intersect(&unres).prefixes(), a.prefixes());

        let overlap = a.intersect(&b);
        assert!(!overlap.is_unrestricted());
        assert!(!overlap.is_empty());
        assert_eq!(
            overlap
                .prefixes()
                .iter()
                .map(LogicalPath::as_str)
                .collect::<Vec<_>>(),
            vec!["/Journal/2026", "/work/alpha"]
        );
        assert!(overlap.matches_logical(&LogicalPath::parse("/journal/2026/entry").unwrap()));
        assert!(!overlap.matches_logical(&LogicalPath::parse("/journal/2025/entry").unwrap()));
        assert!(overlap.matches_logical(&LogicalPath::parse("/work/alpha/spec").unwrap()));
        assert!(!overlap.matches_logical(&LogicalPath::parse("/work/beta/spec").unwrap()));

        let empty = a.intersect(&disjoint);
        assert!(!empty.is_unrestricted());
        assert!(empty.is_empty());
        assert!(!empty.matches_logical(&LogicalPath::parse("/journal").unwrap()));
        assert!(!empty.matches_logical(&LogicalPath::parse("/personal").unwrap()));
        assert!(!empty.matches_asset_path(&AssetPath::parse("journal/a.jpg").unwrap()));
        assert!(
            !empty.matches_settings_path(&SettingsPath::parse("journal/.settings.json").unwrap())
        );
    }

    #[test]
    fn mount_pattern_matching_filters_disjoint_static_prefixes() {
        let journal = PathScope::parse(["/journal"]).unwrap();
        assert!(journal.matches_mount_pattern("/journal/*"));
        assert!(journal.matches_mount_pattern("/Journal/2026/*"));
        assert!(journal.matches_mount_pattern("/*/agents"));
        assert!(!journal.matches_mount_pattern("/secret/*"));
        assert!(!journal.matches_mount_pattern("/journal-old/*"));
        assert!(!journal.matches_mount_pattern("/projects/*/agents"));

        let nested = PathScope::parse(["/projects/spiti"]).unwrap();
        assert!(nested.matches_mount_pattern("/projects/*/agents"));
        assert!(nested.matches_mount_pattern("/projects/spiti/*"));
        assert!(nested.matches_mount_pattern("/projects/*"));
        assert!(!nested.matches_mount_pattern("/projects/other/*"));
        assert!(!nested.matches_mount_pattern("/*/other"));

        let deep = PathScope::parse(["/projects/spiti/notes"]).unwrap();
        assert!(!deep.matches_mount_pattern("/projects/*/agents"));
        assert!(deep.matches_mount_pattern("/projects/*/notes"));

        let unicode = PathScope::parse(["/cafe\u{0301}"]).unwrap();
        assert!(unicode.matches_mount_pattern("/CAF\u{00c9}/*"));

        assert!(PathScope::unrestricted().matches_mount_pattern("/secret/*"));
    }
}
