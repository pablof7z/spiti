use notes_peer::logical_path::{LogicalPath, PathResolver, ResolvedWrite};
use notes_peer::workspace_path::WorkspacePath;

fn wp(s: &str) -> WorkspacePath {
    WorkspacePath::parse(s).unwrap()
}

fn lp(s: &str) -> LogicalPath {
    LogicalPath::parse(s).unwrap()
}

#[test]
fn relative_scope_joins_logical_components() {
    let host = lp("/projects/spiti/overview");
    let base = host.parent().unwrap();
    assert_eq!(
        base.resolve_relative("./work"),
        Some(lp("/projects/spiti/work"))
    );
    assert_eq!(
        base.resolve_relative("../next.md"),
        Some(lp("/projects/next.md"))
    );
    assert_eq!(
        base.resolve_relative("./folder name"),
        Some(lp("/projects/spiti/folder name"))
    );
    assert_eq!(lp("/").resolve_relative("./"), Some(lp("/")));
    assert_eq!(lp("/").resolve_relative("../work"), None);
    assert_eq!(base.resolve_relative("./hidden/../../../../work"), None);
}

#[test]
fn logical_path_parsing_and_create_targets() {
    assert_eq!(lp("/").as_str(), "/");
    assert_eq!(lp("///").as_str(), "/");
    assert_eq!(lp("path1").as_str(), "/path1");
    assert_eq!(lp("/path1/").as_str(), "/path1");
    assert_eq!(lp("/path1/path2").as_str(), "/path1/path2");
    assert_eq!(lp("/projects/workout.md").as_str(), "/projects/workout.md");

    assert!(lp("/projects/workout.md").ends_with_md_extension());
    assert!(lp("/projects/workout.MD").ends_with_md_extension());
    assert!(!lp("/projects/workout").ends_with_md_extension());
    assert!(!lp("/").ends_with_md_extension());

    assert!(lp("/").storage_path_for_create().is_err());
    assert_eq!(
        lp("/path1").storage_path_for_create().unwrap(),
        wp("path1.md")
    );
    assert_eq!(
        lp("/path1/path2").storage_path_for_create().unwrap(),
        wp("path1/path2.md")
    );
    assert_eq!(
        lp("/projects/workout.md")
            .storage_path_for_create()
            .unwrap(),
        wp("projects/workout.md.md")
    );

    assert!(LogicalPath::parse("").is_err());
    assert!(LogicalPath::parse("   ").is_err());
    assert!(LogicalPath::parse(".household.json").is_err());
}

#[test]
fn subtree_membership_uses_casefolded_path_segments() {
    let ancestor = lp("/projects/Straße");
    assert!(ancestor.is_at_or_below(&ancestor));
    assert!(lp("/Projects/STRASSE/child").is_at_or_below(&ancestor));
    assert!(lp("/projects/strasse/a/b/grandchild").is_at_or_below(&ancestor));
    assert!(!lp("/projects/strasse-other").is_at_or_below(&ancestor));
    assert!(!lp("/projects/other").is_at_or_below(&ancestor));
    assert!(!lp("/projects").is_at_or_below(&ancestor));

    let root = LogicalPath::root();
    assert!(root.is_at_or_below(&root));
    assert!(lp("/anything/here").is_at_or_below(&root));
}

#[test]
fn solo_readme_maps_to_parent_and_bijection_holds() {
    let existing = vec![wp("README.md"), wp("path1/README.md"), wp("path1/child.md")];
    let resolver = PathResolver::new(&existing);

    assert_eq!(
        resolver.logical_for_storage(&wp("README.md")),
        lp("/README")
    );
    assert_eq!(
        resolver.logical_for_storage(&wp("path1/README.md")),
        lp("/path1")
    );
    assert_eq!(
        resolver.logical_for_storage(&wp("path1/child.md")),
        lp("/path1/child")
    );

    assert!(!resolver.is_folder_readme(&wp("README.md")));
    assert!(resolver.is_folder_readme(&wp("path1/README.md")));
    assert!(!resolver.is_folder_readme(&wp("path1/child.md")));
    assert_eq!(
        resolver.companion_dir_for_storage(&wp("path1/README.md")),
        "path1"
    );

    // Bijection: /path1 resolves to path1/README.md, root README.md is an ordinary peer /README,
    // and "/" is the forest namespace (not a note).
    assert_eq!(resolver.resolve_existing(&lp("/")), None);
    assert_eq!(
        resolver.resolve_existing(&lp("/README")),
        Some(wp("README.md"))
    );
    assert_eq!(
        resolver.resolve_existing(&lp("/path1")),
        Some(wp("path1/README.md"))
    );
    assert_eq!(resolver.resolve_existing(&lp("/path1/README")), None);

    // Hints for missing .md / README paths.
    assert_eq!(
        resolver.suggest_hint_for_missing(&lp("/path1/README.md")),
        Some(lp("/path1"))
    );
    assert_eq!(
        resolver.suggest_hint_for_missing(&lp("/path1/README")),
        Some(lp("/path1"))
    );
    assert_eq!(
        resolver.suggest_hint_for_missing(&lp("/README.md")),
        Some(lp("/README"))
    );
    assert_eq!(
        resolver.suggest_hint_for_missing(&lp("/path1/child.md")),
        Some(lp("/path1/child"))
    );

    // Writing to /path1/README when solo path1/README.md backs /path1 fails clearly.
    let err = resolver
        .resolve_for_write(&lp("/path1/README"))
        .unwrap_err()
        .to_string();
    assert!(err.contains("/path1"), "unexpected error: {err}");
}

#[test]
fn coexisting_path1_and_path1_readme_disambiguate_cleanly() {
    let existing = vec![
        wp("README.md"),
        wp("path1.md"),
        wp("path1/README.md"),
        wp("path1/README/nested.md"),
        wp("path1/child.md"),
    ];
    let resolver = PathResolver::new(&existing);

    assert_eq!(resolver.logical_for_storage(&wp("path1.md")), lp("/path1"));
    assert_eq!(
        resolver.logical_for_storage(&wp("path1/README.md")),
        lp("/path1/README")
    );
    assert_eq!(
        resolver.logical_for_storage(&wp("path1/README/nested.md")),
        lp("/path1/README/nested")
    );

    assert!(!resolver.is_folder_readme(&wp("path1.md")));
    assert!(!resolver.is_folder_readme(&wp("path1/README.md")));
    assert_eq!(resolver.companion_dir_for_storage(&wp("path1.md")), "path1");
    assert_eq!(
        resolver.companion_dir_for_storage(&wp("path1/README.md")),
        "path1/README"
    );

    assert_eq!(
        resolver.resolve_existing(&lp("/path1")),
        Some(wp("path1.md"))
    );
    assert_eq!(
        resolver.resolve_existing(&lp("/path1/README")),
        Some(wp("path1/README.md"))
    );

    // Hint for /path1/README.md points to /path1/README (NOT /path1).
    assert_eq!(
        resolver.suggest_hint_for_missing(&lp("/path1/README.md")),
        Some(lp("/path1/README"))
    );
    assert_eq!(
        resolver.suggest_hint_for_missing(&lp("/path1.md")),
        Some(lp("/path1"))
    );
}

#[test]
fn create_always_uses_direct_md_even_when_dir_has_children() {
    let existing = vec![wp("projects/child.md")];
    let resolver = PathResolver::new(&existing);

    assert_eq!(
        resolver.resolve_for_write(&lp("/projects")).unwrap(),
        ResolvedWrite::Create(wp("projects.md"))
    );
    assert_eq!(
        resolver.resolve_for_write(&lp("/projects/sub")).unwrap(),
        ResolvedWrite::Create(wp("projects/sub.md"))
    );
}

#[test]
fn markdown_link_resolution_supports_storage_and_logical_targets() {
    let existing = vec![
        wp("README.md"),
        wp("solo/README.md"),
        wp("both.md"),
        wp("both/README.md"),
        wp("projects/workout.md.md"),
    ];
    let resolver = PathResolver::new(&existing);
    let root = wp("README.md");

    let empty_assets = std::collections::HashMap::new();
    let resolve_note = |raw: &str, from: &WorkspacePath| -> Option<WorkspacePath> {
        match resolver.resolve_workspace_link(raw, Some(from), &empty_assets) {
            Some(notes_peer::logical_path::WorkspaceLinkTarget::Note(wp)) => Some(wp),
            _ => None,
        }
    };

    // Portable on-disk .md links
    assert_eq!(
        resolve_note("solo/README.md", &root),
        Some(wp("solo/README.md"))
    );
    assert_eq!(
        resolve_note("both/README.md", &root),
        Some(wp("both/README.md"))
    );
    // Extensionless logical links
    assert_eq!(resolve_note("/solo", &root), Some(wp("solo/README.md")));
    assert_eq!(resolve_note("/both", &root), Some(wp("both.md")));
    assert_eq!(
        resolve_note("/both/README", &root),
        Some(wp("both/README.md"))
    );
    // Literal .md note
    assert_eq!(
        resolve_note("/projects/workout.md", &root),
        Some(wp("projects/workout.md.md"))
    );
    // Non-existent target creates direct .md
    assert_eq!(resolve_note("/fresh/", &root), Some(wp("fresh.md")));
}

#[test]
fn absolute_uri_scheme_contract_matches_workspace_resolution() {
    let source = wp("README.md");
    let resolver = PathResolver::new(std::slice::from_ref(&source));
    let fixture: serde_json::Value = serde_json::from_str(include_str!(
        "../../../tests/fixtures/views/workspace-path-and-tree-cases.json"
    ))
    .unwrap();
    for case in fixture["uriSchemeCases"].as_array().unwrap() {
        let input = case["input"].as_str().unwrap();
        let absolute = case["absolute"].as_bool().unwrap();
        assert_eq!(
            notes_peer::logical_path::is_external_url(input),
            absolute,
            "{input}"
        );
        let resolved = resolver.resolve_workspace_link(input, Some(&source), &Default::default());
        assert_eq!(
            matches!(
                resolved,
                Some(notes_peer::logical_path::WorkspaceLinkTarget::External(_))
            ),
            absolute,
            "{input}"
        );
    }
}

#[test]
fn absolute_uris_must_be_openable_before_mobile_dispatch() {
    use notes_peer::workspace_url::workspace_link_openable_uri;

    for target in [
        "https://example.org/a",
        "tts29://transport-first",
        "tts29:///triple-42",
        "tel:5551234",
        "other-app://sample",
        "https://bücher.de/café",
    ] {
        assert_eq!(
            workspace_link_openable_uri(format!(" {target} ")).as_deref(),
            Some(target)
        );
    }
    for target in [
        "https://",
        "http:example.org",
        "https:///example.org",
        "https://example.org/%zz",
        "other-app://sample/%zz",
        "other-app://bad%zz/path",
        "other-app://sample/%",
        "notes/plan.md",
        "about:blank",
        "data:text/plain,test",
        "file:///test",
        "javascript:test",
        "household-member:8080",
        "other-app://a b",
    ] {
        assert!(
            workspace_link_openable_uri(target.to_owned()).is_none(),
            "{target}"
        );
    }
}

#[test]
fn absolute_links_resolve_externally_with_or_without_a_source_note() {
    let source = wp("README.md");
    let resolver = PathResolver::new(std::slice::from_ref(&source));
    for target in [
        "tts29://transport-first",
        "tts29:///transport-first",
        "custom-plugin://item/42",
        "spiti://personal/books",
        "mailto:test@example.com",
    ] {
        for source in [None, Some(&source)] {
            assert_eq!(
                resolver.resolve_workspace_link(target, source, &Default::default()),
                Some(notes_peer::logical_path::WorkspaceLinkTarget::External(
                    target.to_owned()
                )),
                "expected {target} to resolve externally"
            );
        }
    }

    assert!(!notes_peer::logical_path::is_external_url("dir/a:b.md"));
    assert!(!notes_peer::logical_path::is_external_url("2026:notes"));
    assert!(!notes_peer::logical_path::is_external_url("books"));
}

#[test]
fn contentless_directory_ancestors_create_zero_files_and_merge_conflict_free() {
    let existing = vec![
        wp("projects/spiti/Product/Docs/CLI.md"),
        wp("projects/spiti/Product/Specs/API.md"),
    ];
    let resolver = PathResolver::new(&existing);

    // Neither Product nor Docs nor Specs has a materialized file in the catalog.
    assert_eq!(
        resolver.resolve_existing(&lp("/projects/spiti/Product/Docs/CLI")),
        Some(wp("projects/spiti/Product/Docs/CLI.md"))
    );
    assert_eq!(
        resolver.resolve_existing(&lp("/projects/spiti/Product/Specs/API")),
        Some(wp("projects/spiti/Product/Specs/API.md"))
    );
    assert_eq!(
        resolver.resolve_existing(&lp("/projects/spiti/Product")),
        None
    );
    assert_eq!(
        resolver.resolve_existing(&lp("/projects/spiti/Product/Docs")),
        None
    );

    // Materializing any content-less ancestor later resolves to canonical `<path>.md` (never README.md).
    assert_eq!(
        resolver
            .resolve_for_write(&lp("/projects/spiti/Product"))
            .unwrap(),
        ResolvedWrite::Create(wp("projects/spiti/Product.md"))
    );
    assert_eq!(
        resolver
            .resolve_for_write(&lp("/projects/spiti/Product/Docs"))
            .unwrap(),
        ResolvedWrite::Create(wp("projects/spiti/Product/Docs.md"))
    );
}

#[test]
fn resolve_for_write_returns_typed_storage_collision_and_ffi_enum() {
    use notes_peer::logical_path::ResolveWriteError;
    use notes_peer::{FfiWritePathResolution, LogicalPathResolver};

    let paths = vec![wp("projects/README.md")];
    let resolver = PathResolver::new(&paths);

    // Solo projects/README.md owns /projects; targeting /projects/README collides.
    let err = resolver
        .resolve_for_write(&lp("/projects/README"))
        .unwrap_err();
    match err {
        ResolveWriteError::StorageCollision {
            occupied_storage_path,
            owner_logical_path,
            detail,
        } => {
            assert_eq!(occupied_storage_path, "projects/README.md");
            assert_eq!(owner_logical_path, "/projects");
            assert!(detail.contains("/projects"));
        }
        other => panic!("expected StorageCollision, got {other:?}"),
    }

    // FFI resolver works even on an empty workspace and maps all 4 cases cleanly.
    let empty_ffi = LogicalPathResolver::new(vec![], vec![]);
    assert_eq!(
        empty_ffi.resolve_for_write("/notes/first".to_owned()),
        FfiWritePathResolution::Create {
            storage_path: "notes/first.md".to_owned()
        }
    );
    assert!(matches!(
        empty_ffi.resolve_for_write("   ".to_owned()),
        FfiWritePathResolution::InvalidPath { .. }
    ));

    let ffi = LogicalPathResolver::new(vec!["projects/README.md".to_owned()], vec![]);
    assert_eq!(
        ffi.resolve_for_write("/projects".to_owned()),
        FfiWritePathResolution::Existing {
            storage_path: "projects/README.md".to_owned()
        }
    );
    assert!(matches!(
        ffi.resolve_for_write("/projects/README".to_owned()),
        FfiWritePathResolution::StorageCollision {
            occupied_storage_path,
            owner_logical_path,
            ..
        } if occupied_storage_path == "projects/README.md" && owner_logical_path == "/projects"
    ));
}
