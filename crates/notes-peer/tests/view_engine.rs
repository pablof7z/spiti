//! Comprehensive Rust ViewEngine parity, fixture, and invariant tests.

use std::collections::{HashMap, HashSet};

use anyhow::Result;
use chrono::TimeZone;
use chrono_tz::Tz;
use notes_peer::{
    LocalNotes,
    logical_path::{LogicalPath, PathResolver},
    property_schema::{
        FfiPropertyType, PropertyObservation, PropertyProvider, infer_property_type_str,
        normalize_property_key_str, query_member_uuid,
    },
    view_engine::{
        self, EvalNoteInput, EvalWorkspace, EvalWorkspaceConfig, FfiKanbanChildNotesMode,
        FfiLiveNoteProperties, FfiRetainedCalendarItem, FfiRetainedTodo, FfiSortClause,
        FfiSortDirection, FfiSortKey, FfiSortSpec, FfiSortableItem, FfiStickyRetentionInput,
        FfiViewEvalOptions, FfiViewPresentation, NotePresenceData, RosterMember, ViewEngineError,
        filter::{
            DateFilterPreset, FilterDateValue, FilterField, FilterGroup, FilterMatchMode,
            FilterNode, FilterOperator, FilterRule, FilterValue, RelativeDateWindow,
            RelativeWindowDirection, parse_filter_group_json, prepare_filter,
            serialize_filter_group_json,
        },
        kanban::{KanbanBoardConfig, KanbanColumn, KanbanColumnColor, KanbanColumnWriteAction},
        schema::{ViewDocument, ViewPresentation, parse_block_payload_json, parse_view_document},
        sort::{SortSpec, parse_sort_spec_json},
    },
    workspace_path::WorkspacePath,
};
use serde_json::json;
use tempfile::tempdir;

const TODOS_FIXTURE_JSON: &str =
    include_str!("../../../tests/fixtures/views/todos-views-cases.json");
const CONTACTS_FIXTURE_JSON: &str =
    include_str!("../../../tests/fixtures/views/contacts-cases.json");
const FILE_BACKED_KANBAN_MD: &str =
    include_str!("../../../tests/fixtures/views/file-backed-kanban.md");

#[test]
fn view_edit_preserves_the_authored_fence_and_unknown_options() -> Result<()> {
    let path = "Work.md";
    let original = concat!(
        "---\n",
        "type: view\n",
        "custom: preserve\n",
        "---\n",
        "# Work\n\n",
        "Notes above the fence.\n\n",
        "```spiti-view\n",
        r#"{"viewAs":"notes","sort":{"by":["-property:priority","title"],"limit":3},"unknown":{"enabled":true}}"#,
        "\n```\n\n",
        "Notes below the fence.\n",
    );
    let mut view = parse_view_document(path, original, false)?;
    assert_eq!(view.sort.clauses.len(), 2);
    assert_eq!(view.sort.limit, Some(3));
    assert!(parse_view_document(path, original, true).is_err());

    view.title = "Renamed".to_owned();
    let renamed = view_engine::schema::serialize_view_document(&view, Some(original))?;
    assert_eq!(renamed, original.replace("# Work", "# Renamed"));

    view.show_unread_indicator = !view.show_unread_indicator;
    let updated = view_engine::schema::serialize_view_document(&view, Some(&renamed))?;
    let block =
        notes_peer::markdown::read_fenced_markdown_body(updated.clone(), "spiti-view".to_owned())
            .unwrap();
    let payload: serde_json::Value = serde_json::from_str(&block)?;
    assert_eq!(payload["unknown"], json!({"enabled": true}));
    assert_eq!(
        payload["sort"],
        json!({"by": ["-property:priority", "title"], "limit": 3})
    );
    assert_eq!(
        payload["showUnreadIndicator"],
        json!(view.show_unread_indicator)
    );
    assert!(updated.contains("custom: preserve"));
    assert!(updated.contains("Notes above the fence."));
    assert!(updated.ends_with("Notes below the fence.\n"));
    Ok(())
}

#[test]
fn view_edit_clears_an_optional_setting_without_removing_authored_defaults() -> Result<()> {
    let path = "Work.md";
    let original = concat!(
        "---\ntype: view\n---\n# Work\n\n```spiti-view\n",
        r#"{"notesLayout":"list","rowProperties":["status"],"foreign":[1,2]}"#,
        "\n```\n",
    );
    let mut view = parse_view_document(path, original, false)?;
    assert_eq!(view.row_properties, Some(vec!["status".to_owned()]));
    view.row_properties = None;
    let updated = view_engine::schema::serialize_view_document(&view, Some(original))?;
    let block =
        notes_peer::markdown::read_fenced_markdown_body(updated, "spiti-view".to_owned()).unwrap();
    let payload: serde_json::Value = serde_json::from_str(&block)?;
    assert_eq!(payload, json!({"notesLayout": "list", "foreign": [1, 2]}));
    Ok(())
}

fn build_fixture_workspace(
    notes_map: &[(&str, &str)],
    property_types: HashMap<String, FfiPropertyType>,
    roster: Vec<RosterMember>,
    current_member_uuid: Option<String>,
    presence: HashMap<String, NotePresenceData>,
    now_ms: i64,
    tz: Tz,
) -> EvalWorkspace {
    let paths: Vec<WorkspacePath> = notes_map
        .iter()
        .map(|(p, _)| WorkspacePath::parse_normalized(p).unwrap())
        .collect();
    let resolver = PathResolver::new(&paths);

    let mut notes = Vec::with_capacity(notes_map.len());
    for (idx, (path, md)) in notes_map.iter().enumerate() {
        let (_, props) = notes_peer::markdown::read_scalar_frontmatter(md);
        let mut resolved_properties = HashMap::new();
        for prop in &props {
            let norm = normalize_property_key_str(&prop.key);
            let pt = property_types
                .get(&norm)
                .copied()
                .unwrap_or_else(|| infer_property_type_str(&prop.value));
            resolved_properties.insert(
                norm,
                PropertyObservation {
                    raw: prop.value.clone(),
                    property_type: pt,
                    provider: PropertyProvider::Authored,
                },
            );
        }
        notes.push(EvalNoteInput {
            storage_path: (*path).to_owned(),
            markdown: (*md).to_owned(),
            created_at_ms: Some(1_700_000_000_000 + (idx as i64) * 1000),
            updated_at_ms: now_ms,
            resolved_properties,
            is_archived: false,
        });
    }

    let current_member_names: HashSet<String> = roster
        .iter()
        .filter(|m| current_member_uuid.as_deref() == Some(m.canonical_uuid.as_str()))
        .map(|m| m.name.trim().to_lowercase())
        .collect();

    EvalWorkspace::build(
        notes,
        EvalWorkspaceConfig {
            resolver,
            roster,
            current_member_uuid,
            current_member_names,
            property_types,
            unavailable_property_keys: HashSet::new(),
            presence_by_lower_path: presence,
            live_properties: HashMap::new(),
            available_live_property_keys: HashSet::new(),
            unseen_paths_lower: HashSet::new(),
            hidden_path_prefixes: Vec::new(),
            include_hidden: true,
            include_view_notes: false,
            excluding_host_path_lower: None,
            candidate_path: None,
            sticky_retention: None,
            uses_sort: true,
            tz,
            now_ms,
        },
    )
}

#[test]
fn relative_path_binding_precedes_candidate_selection() -> Result<()> {
    let ws = build_fixture_workspace(
        &[
            ("projects/spiti/work.md", "# Work"),
            ("projects/spiti/work/next.md", "# Next"),
            ("projects/spiti/workshop.md", "# Workshop"),
        ],
        HashMap::new(),
        Vec::new(),
        None,
        HashMap::new(),
        1_750_000_000_000,
        Tz::UTC,
    );
    let raw_filter = FilterGroup {
        id: "root".into(),
        match_mode: FilterMatchMode::All,
        children: vec![FilterNode::Group(FilterGroup {
            id: "inner".into(),
            match_mode: FilterMatchMode::All,
            children: vec![FilterNode::Rule(FilterRule {
                id: "r1".into(),
                field: FilterField::Path,
                op: FilterOperator::StartsWith,
                value: FilterValue::Str("./work".into()),
            })],
        })],
    };

    assert!(prepare_filter(&raw_filter, None).is_err());

    let dir = LogicalPath::parse("/projects/spiti")?;
    let bound = prepare_filter(&raw_filter, Some(&dir))?;
    let view = ViewDocument {
        id: "work".into(),
        title: "Work".into(),
        icon: None,
        extends_path: None,
        filter: bound,
        sort: SortSpec::default_recent(),
        view_as: ViewPresentation::Notes,
        notes_layout: view_engine::schema::NotesViewLayout::List,
        todo_layout: view_engine::schema::TodoViewLayout::Nested,
        calendar_layout: view_engine::schema::CalendarViewLayout::Month,
        kanban_config: None,
        show_matching_count: true,
        show_unread_indicator: false,
        row_properties: None,
    };
    let res = ws.evaluate(&view, "", None);
    assert_eq!(res.matching_note_paths, vec!["projects/spiti/work/next.md"]);
    Ok(())
}

#[test]
fn date_presets_and_editable_windows_keep_identical_matches_after_encoding() -> Result<()> {
    let now_dt = Tz::UTC.with_ymd_and_hms(2026, 12, 14, 12, 0, 0).unwrap();
    let now_ms = now_dt.timestamp_millis();
    let ws = build_fixture_workspace(
        &[
            (
                "before.md",
                "---\nInspection day: 2026-12-06\n---\n# Before",
            ),
            (
                "past-edge.md",
                "---\nInspection day: 2026-12-07\n---\n# Past edge",
            ),
            ("today.md", "---\nInspection day: 2026-12-14\n---\n# Today"),
            (
                "next-edge.md",
                "---\nInspection day: 2026-12-21\n---\n# Next edge",
            ),
            ("after.md", "---\nInspection day: 2026-12-22\n---\n# After"),
            ("missing.md", "# No inspection day"),
        ],
        HashMap::new(),
        Vec::new(),
        None,
        HashMap::new(),
        now_ms,
        Tz::UTC,
    );

    for preset in [
        DateFilterPreset::Overdue,
        DateFilterPreset::Today,
        DateFilterPreset::Next7Days,
        DateFilterPreset::Past7Days,
        DateFilterPreset::HasDate,
    ] {
        for op in [FilterOperator::Equals, FilterOperator::NotEquals] {
            let group = FilterGroup {
                id: "where".into(),
                match_mode: FilterMatchMode::All,
                children: vec![FilterNode::Rule(FilterRule {
                    id: "r1".into(),
                    field: FilterField::Property("Inspection day".into()),
                    op,
                    value: FilterValue::Date(FilterDateValue::Preset(preset)),
                })],
            };
            let encoded = serialize_filter_group_json(&group)?;
            let decoded_strict = parse_filter_group_json(&encoded, true, "where")?;
            let view_a = ViewDocument::materialize(
                view_engine::BlockPayload {
                    filter: Some(group),
                    ..Default::default()
                },
                "a".into(),
                "A".into(),
                None,
            );
            let view_b = ViewDocument::materialize(
                view_engine::BlockPayload {
                    filter: Some(decoded_strict),
                    ..Default::default()
                },
                "b".into(),
                "B".into(),
                None,
            );
            assert_eq!(
                ws.evaluate(&view_a, "", None).matching_note_paths,
                ws.evaluate(&view_b, "", None).matching_note_paths,
                "preset={preset:?} op={op:?}"
            );
        }
    }

    // Editable window round-trip in lenient mode vs strict mode
    let win = RelativeDateWindow {
        direction: RelativeWindowDirection::Past,
        days: 7,
    };
    let win_group = FilterGroup {
        id: "where".into(),
        match_mode: FilterMatchMode::All,
        children: vec![FilterNode::Rule(FilterRule {
            id: "w".into(),
            field: FilterField::Property("Inspection day".into()),
            op: FilterOperator::Equals,
            value: FilterValue::Date(FilterDateValue::Window(win)),
        })],
    };
    let encoded = serialize_filter_group_json(&win_group)?;
    let strict_decoded = parse_filter_group_json(&encoded, true, "where")?;
    let lenient_decoded = parse_filter_group_json(&encoded, false, "where")?;
    assert_eq!(lenient_decoded.children.len(), 1);
    match &lenient_decoded.children[0] {
        FilterNode::Rule(r) => assert_eq!(r.value, FilterValue::Date(FilterDateValue::Window(win))),
        _ => panic!("expected editable window rule in lenient mode"),
    }
    let view_strict = ViewDocument::materialize(
        view_engine::BlockPayload {
            filter: Some(strict_decoded),
            ..Default::default()
        },
        "s".into(),
        "S".into(),
        None,
    );
    let view_win = ViewDocument::materialize(
        view_engine::BlockPayload {
            filter: Some(win_group),
            ..Default::default()
        },
        "w".into(),
        "W".into(),
        None,
    );
    assert_eq!(
        ws.evaluate(&view_strict, "", None).matching_note_paths,
        ws.evaluate(&view_win, "", None).matching_note_paths
    );
    Ok(())
}

#[test]
fn old_relative_strings_read_leniently_and_reject_in_strict_mode() -> Result<()> {
    let raw = json!({
        "all": [
            ["created_at", ">=", "today-12"],
            ["property:Inspection day", "<=", "today+30"]
        ]
    });
    assert!(parse_filter_group_json(&raw, true, "where").is_err());
    let lenient = parse_filter_group_json(&raw, false, "where")?;
    let serialized = serialize_filter_group_json(&lenient)?;
    let text = serde_json::to_string(&serialized)?;
    assert!(text.contains(r#"[12,"days","ago"]"#), "{text}");
    assert!(text.contains(r#"[30,"days","in the future"]"#), "{text}");
    assert!(parse_filter_group_json(&serialized, true, "where").is_ok());
    Ok(())
}

#[test]
fn canonical_mentions_nostr_member_and_property_separation() -> Result<()> {
    let npub = "npub10xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqpkge6d";
    let uuid = query_member_uuid(npub.to_owned()).unwrap();
    let roster = vec![RosterMember {
        id: npub.to_owned(),
        canonical_uuid: uuid.clone(),
        name: "Pablo".to_owned(),
        detail: None,
        active: true,
        hidden: false,
    }];
    let ws = build_fixture_workspace(
        &[
            ("plain.md", "# Plain\nhello, @Pablo"),
            (
                "structured.md",
                &format!("# Structured\n[@Pablo](household-member:{npub})"),
            ),
            (
                "review.md",
                &format!(
                    "---\nReviewer: \"[@Pablo](household-member:{npub})\"\n---\n# Reviewer only"
                ),
            ),
            ("email.md", "# Email\npablo@example.com"),
        ],
        HashMap::new(),
        roster,
        Some(uuid),
        HashMap::new(),
        1_750_000_000_000,
        Tz::UTC,
    );

    for operand in ["current_user", "me", npub] {
        let payload = parse_block_payload_json(
            &json!({"viewAs": "notes", "where": ["mentions", "=", operand]}),
            true,
            false,
        )?;
        let view = view_engine::execution_query_from_payload(payload)?;
        assert_eq!(
            ws.evaluate(&view, "", None).matching_note_paths,
            vec!["plain.md", "structured.md"],
            "operand={operand}"
        );
    }

    let reviewer_payload = parse_block_payload_json(
        &json!({"viewAs": "notes", "where": ["property:Reviewer", "in", ["current_user"]]}),
        true,
        false,
    )?;
    let reviewer_view = view_engine::execution_query_from_payload(reviewer_payload)?;
    assert_eq!(
        ws.evaluate(&reviewer_view, "", None).matching_note_paths,
        vec!["review.md"]
    );
    Ok(())
}

#[test]
fn todo_linked_properties_case_folding_and_utf16_offsets() -> Result<()> {
    let ws = build_fixture_workspace(
        &[
            (
                "inherited.md",
                "---\nstate: pending\ntype: board\n---\n# Inherited\n- [ ] [Ready](ready.md)\n- [ ] Inherits pending\n",
            ),
            (
                "mixed.md",
                "# Mixed 😀\n- [ ] [Pending](pending.md)\n- [ ] [Ready](ready.md)\n- [ ] No state\n",
            ),
            (
                "street.md",
                "---\nState: Straße\ntype: Straße\n---\n# Street\n",
            ),
            (
                "pending.md",
                "---\nstate: pending\ntype: board\n---\n# Pending\n",
            ),
            (
                "ready.md",
                "---\nstate: ready\ntype: task\nchecked: true\n---\n# Ready\n",
            ),
        ],
        HashMap::from([("state".into(), FfiPropertyType::String)]),
        Vec::new(),
        None,
        HashMap::new(),
        1_750_000_000_000,
        Tz::UTC,
    );

    // Linked property inheritance in Todos view: `state = ready` matches items linking to ready.md
    let payload = parse_block_payload_json(
        &json!({"viewAs": "todos", "where": ["property:state", "=", "ready"]}),
        true,
        false,
    )?;
    let view = view_engine::execution_query_from_payload(payload)?;
    let res = ws.evaluate(&view, "", None);
    assert_eq!(res.matching_note_paths, vec!["inherited.md", "mixed.md"]);
    assert_eq!(res.matching_count, 2);
    // Linked `checked: true` on ready.md must override `[ ]` in mixed.md!
    let mixed_group = res
        .todo_groups
        .iter()
        .find(|g| g.page_path == "mixed.md")
        .unwrap();
    let ready_item = &mixed_group.items[0];
    assert!(ready_item.is_checked, "linked checked: true must propagate");
    // Verify UTF-16 offset: "# Mixed 😀\n" is 11 UTF-16 code units (emoji is 2 code units).
    // "- [ ] [Pending](pending.md)\n" is 28 UTF-16 code units -> second item starts at 39!
    assert_eq!(ready_item.line_location, 11 + 28);
    assert!(!ready_item.sibling_group.is_empty());

    // Case-folding: `Straße` == `strasse`
    let street_payload = parse_block_payload_json(
        &json!({"viewAs": "notes", "where": ["property:state", "=", "strasse"]}),
        true,
        false,
    )?;
    let street_view = view_engine::execution_query_from_payload(street_payload)?;
    assert_eq!(
        ws.evaluate(&street_view, "", None).matching_note_paths,
        vec!["street.md"]
    );
    Ok(())
}

#[test]
fn canonical_sort_rejects_misspelled_keys_and_presence_filters_work() -> Result<()> {
    assert!(parse_sort_spec_json(&json!({"by": "-createdAt", "limt": 1}), true).is_err());

    let now_ms = 1_800_000_000_000;
    let presence = HashMap::from([
        (
            "active.md".into(),
            NotePresenceData {
                active_count: 1,
                last_seen_ms: now_ms,
            },
        ),
        (
            "recent.md".into(),
            NotePresenceData {
                active_count: 0,
                last_seen_ms: now_ms - 180_000,
            },
        ),
        (
            "stale.md".into(),
            NotePresenceData {
                active_count: 0,
                last_seen_ms: now_ms - 900_000,
            },
        ),
    ]);
    let ws = build_fixture_workspace(
        &[
            ("active.md", "# Active"),
            ("recent.md", "# Recent"),
            ("stale.md", "# Stale"),
            ("never.md", "# Never"),
        ],
        HashMap::new(),
        Vec::new(),
        None,
        presence,
        now_ms,
        Tz::UTC,
    );

    let active_view = view_engine::execution_query_from_payload(parse_block_payload_json(
        &json!({"viewAs": "notes", "where": ["presence", "exists"]}),
        true,
        false,
    )?)?;
    assert_eq!(
        ws.evaluate(&active_view, "", None).matching_note_paths,
        vec!["active.md"]
    );

    let recent_view = view_engine::execution_query_from_payload(parse_block_payload_json(
        &json!({"viewAs": "notes", "where": ["last_presence", ">=", [5, "minutes", "ago"]]}),
        true,
        false,
    )?)?;
    assert_eq!(
        ws.evaluate(&recent_view, "", None).matching_note_paths,
        vec!["active.md", "recent.md"]
    );
    Ok(())
}

#[test]
fn fixtures_todos_contacts_and_file_backed_kanban_parity() -> Result<()> {
    // 1. todos-views-cases.json
    let todos_fixture: serde_json::Value = serde_json::from_str(TODOS_FIXTURE_JSON)?;
    let notes_arr = todos_fixture["notes"].as_array().unwrap();
    let pairs: Vec<(&str, &str)> = notes_arr
        .iter()
        .map(|n| (n["path"].as_str().unwrap(), n["content"].as_str().unwrap()))
        .collect();
    let ws = build_fixture_workspace(
        &pairs,
        HashMap::new(),
        Vec::new(),
        None,
        HashMap::new(),
        1_765_612_800_000,
        Tz::UTC,
    );
    let open_todos_view = view_engine::execution_query_from_payload(parse_block_payload_json(
        &json!({"viewAs": "todos", "where": ["status", "=", "open"], "sort": "title"}),
        true,
        false,
    )?)?;
    let res = ws.evaluate(&open_todos_view, "", None);
    assert_eq!(
        res.matching_count,
        todos_fixture["expectedTotalOpenCount"].as_u64().unwrap() as u32
    );

    // 2. contacts-cases.json
    let contacts_fixture: serde_json::Value = serde_json::from_str(CONTACTS_FIXTURE_JSON)?;
    let extract = &contacts_fixture["extractRecordNote"];
    let c_ws = build_fixture_workspace(
        &[(
            extract["path"].as_str().unwrap(),
            extract["content"].as_str().unwrap(),
        )],
        HashMap::new(),
        Vec::new(),
        None,
        HashMap::new(),
        1_765_612_800_000,
        Tz::UTC,
    );
    let contacts_view = view_engine::execution_query_from_payload(parse_block_payload_json(
        &json!({"viewAs": "contacts"}),
        true,
        false,
    )?)?;
    let c_res = c_ws.evaluate(&contacts_view, "", None);
    assert_eq!(c_res.entries.len(), 1);
    assert_eq!(
        c_res.entries[0]
            .frontmatter_properties
            .get("phone")
            .map(String::as_str),
        extract["expected"]["phone"].as_str()
    );
    assert_eq!(
        c_res.entries[0]
            .frontmatter_properties
            .get("email")
            .map(String::as_str),
        extract["expected"]["email"].as_str()
    );

    // 3. file-backed-kanban.md (contains unknown `extensionData`, so strict rejects & lenient opens)
    assert!(parse_view_document("views/projects.md", FILE_BACKED_KANBAN_MD, true).is_err());
    let lenient = parse_view_document("views/projects.md", FILE_BACKED_KANBAN_MD, false)?;
    assert_eq!(lenient.title, "Projects");
    Ok(())
}

#[test]
fn kanban_invisible_parent_fizzy_defaults_write_actions_and_dnf_validation() -> Result<()> {
    let ws = build_fixture_workspace(
        &[
            ("projects/parent.md", "---\nstatus: hidden\n---\n# Parent"),
            (
                "projects/parent/child.md",
                "---\nstatus: done\nphase: ship\n---\n# Child",
            ),
        ],
        HashMap::new(),
        Vec::new(),
        None,
        HashMap::new(),
        1_750_000_000_000,
        Tz::UTC,
    );

    // No fallback column: invisible parent (`status: hidden`) must NOT swallow visible child (`status: done`)!
    let done_col = KanbanColumn {
        id: "done".into(),
        title: "Done".into(),
        color: KanbanColumnColor::Green,
        starts_folded: false,
        is_fallback: false,
        filter: FilterGroup {
            id: "f".into(),
            match_mode: FilterMatchMode::All,
            children: vec![FilterNode::Rule(FilterRule {
                id: "r".into(),
                field: FilterField::Property("status".into()),
                op: FilterOperator::Equals,
                value: FilterValue::Str("done".into()),
            })],
        },
        child_property_key: Some("phase".into()),
    };
    let view = ViewDocument {
        id: "board".into(),
        title: "Board".into(),
        icon: None,
        extends_path: None,
        filter: FilterGroup::default(),
        sort: SortSpec::default_title(),
        view_as: ViewPresentation::Kanban,
        notes_layout: view_engine::schema::NotesViewLayout::List,
        todo_layout: view_engine::schema::TodoViewLayout::Nested,
        calendar_layout: view_engine::schema::CalendarViewLayout::Month,
        kanban_config: Some(KanbanBoardConfig {
            columns: vec![done_col.clone()],
            child_notes: view_engine::kanban::KanbanChildNotesMode::Grouped,
            open_target: "current".into(),
        }),
        show_matching_count: true,
        show_unread_indicator: false,
        row_properties: None,
    };
    let res = ws.evaluate(&view, "", None);
    let board = res.kanban_board.unwrap();
    assert_eq!(board.total_visible_count, 1);
    assert_eq!(
        board.buckets[0].cards[0].entry.storage_path,
        "projects/parent/child.md"
    );
    assert!(board.buckets[0].column.is_some());

    // Write actions
    let actions = view_engine::kanban::extract_kanban_write_actions(&done_col);
    assert_eq!(
        actions,
        vec![KanbanColumnWriteAction::SetProperty {
            key: "status".into(),
            value: "done".into(),
        }]
    );

    // DNF validation detects unreachable column
    let conflicting_filter = FilterGroup {
        id: "v".into(),
        match_mode: FilterMatchMode::All,
        children: vec![FilterNode::Rule(FilterRule {
            id: "r".into(),
            field: FilterField::Property("status".into()),
            op: FilterOperator::Equals,
            value: FilterValue::Str("planning".into()),
        })],
    };
    let issues = view_engine::kanban::validate_kanban_columns(&[done_col], &conflicting_filter);
    assert!(issues.contains_key("done"), "expected unreachable issue");
    Ok(())
}

#[test]
fn pure_sort_items_natural_collation_and_nulls_last() {
    let items = vec![
        FfiSortableItem {
            title: "Item 10".into(),
            canonical_path: "b.md".into(),
            created_at_ms: None,
            updated_at_ms: Some(100),
            last_presence_ms: None,
            matching_count: None,
            resolved_properties: HashMap::new(),
            member_display_names: HashMap::new(),
        },
        FfiSortableItem {
            title: "Item 2".into(),
            canonical_path: "a.md".into(),
            created_at_ms: None,
            updated_at_ms: None,
            last_presence_ms: None,
            matching_count: None,
            resolved_properties: HashMap::new(),
            member_display_names: HashMap::new(),
        },
    ];
    let by_title = view_engine::sort_items(
        items.clone(),
        FfiSortSpec {
            clauses: vec![FfiSortClause {
                key: FfiSortKey::Title,
                direction: FfiSortDirection::Asc,
            }],
            limit: None,
        },
    );
    assert_eq!(by_title, vec![1, 0], "Item 2 < Item 10");

    // NULLS LAST regardless of direction
    let by_updated_asc = view_engine::sort_items(
        items,
        FfiSortSpec {
            clauses: vec![FfiSortClause {
                key: FfiSortKey::UpdatedAt,
                direction: FfiSortDirection::Asc,
            }],
            limit: None,
        },
    );
    assert_eq!(by_updated_asc, vec![0, 1], "missing updated_at sorts last");
}

#[test]
fn local_notes_ffi_methods_extends_errors_live_props_and_sticky_retention() -> Result<()> {
    let dir = tempdir()?;
    let db = dir.path().join("workspace.sqlite");
    let local = LocalNotes::open(db.to_string_lossy().into_owned())?;

    local.save_note(
        "alpha.md".into(),
        "---\nstatus: open\ndue: 2026-12-20\n---\n# Alpha\n- [ ] First task\n".into(),
    )?;
    local.save_note(
        "beta.md".into(),
        "---\nstatus: closed\n---\n# Beta\n".into(),
    )?;
    local.save_note(
        "views/base.md".into(),
        "---\ntype: view\n---\n# Base\n\n```spiti-view\n{\"where\":[\"property:status\",\"=\",\"open\"]}\n```\n".into(),
    )?;
    local.save_note(
        "views/child.md".into(),
        "---\ntype: view\n---\n# Child\n\n```spiti-view\n{\"extends\":\"./base\"}\n```\n".into(),
    )?;
    local.save_note(
        "views/grandchild.md".into(),
        "---\ntype: view\n---\n# Grandchild\n\n```spiti-view\n{\"extends\":\"./child\"}\n```\n"
            .into(),
    )?;
    local.save_note(
        "views/broken-extends.md".into(),
        "---\ntype: view\n---\n# Broken\n\n```spiti-view\n{\"extends\":\"./does-not-exist\"}\n```\n".into(),
    )?;

    // 1. evaluate_view_at_path resolves 1-level extends
    let resolved = local.evaluate_view_at_path(
        "/views/child".into(),
        FfiViewEvalOptions {
            uses_sort: true,
            ..Default::default()
        },
    )?;
    assert_eq!(resolved.base_view_path.as_deref(), Some("views/base.md"));
    assert_eq!(resolved.result.matching_note_paths, vec!["alpha.md"]);

    // 2. ChainedBase error
    let chained = local.evaluate_view_at_path(
        "/views/grandchild".into(),
        FfiViewEvalOptions {
            uses_sort: true,
            ..Default::default()
        },
    );
    assert!(matches!(chained, Err(ViewEngineError::ChainedBase { .. })));

    // 3. MissingBase error
    let missing = local.evaluate_view_at_path(
        "/views/broken-extends".into(),
        FfiViewEvalOptions {
            uses_sort: true,
            ..Default::default()
        },
    );
    assert!(matches!(missing, Err(ViewEngineError::MissingBase { .. })));

    // 4. Live property overlay + available_live_property_keys
    let live_view = view_engine::parse_inline_view_block(
        r#"{"viewAs":"notes","where":["property:mosaico:unanswered-questions","=","true"]}"#.into(),
        true,
    )?;
    let live_eval = local.evaluate_view(
        live_view,
        FfiViewEvalOptions {
            available_live_property_keys: vec!["mosaico:unanswered-questions".into()],
            live_properties: vec![FfiLiveNoteProperties {
                storage_path: "beta.md".into(),
                properties: HashMap::from([(
                    "mosaico:unanswered-questions".into(),
                    PropertyObservation {
                        raw: "true".into(),
                        property_type: FfiPropertyType::Boolean,
                        provider: PropertyProvider::Plugin,
                    },
                )]),
            }],
            uses_sort: true,
            ..Default::default()
        },
    )?;
    assert_eq!(live_eval.matching_note_paths, vec!["beta.md"]);

    // 5. Sticky retention retains beta.md as non-matching when previously seen
    let open_view = view_engine::parse_inline_view_block(
        r#"{"viewAs":"notes","where":["property:status","=","open"]}"#.into(),
        true,
    )?;
    let sticky_eval = local.evaluate_view(
        open_view,
        FfiViewEvalOptions {
            sticky_retention: Some(FfiStickyRetentionInput {
                retained_entry_paths: vec!["alpha.md".into(), "beta.md".into()],
                retained_todos: Vec::<FfiRetainedTodo>::new(),
                last_page_todo_signatures: HashMap::new(),
                retained_calendar_items: Vec::<FfiRetainedCalendarItem>::new(),
            }),
            uses_sort: true,
            ..Default::default()
        },
    )?;
    assert_eq!(sticky_eval.entries.len(), 2);
    assert_eq!(sticky_eval.non_matching_entry_paths, vec!["beta.md"]);

    // 6. list_views returns all 4 file-backed views
    let views = local.list_views()?;
    assert_eq!(views.len(), 4);
    assert_eq!(views[0].view_as, FfiViewPresentation::Notes);
    let _ = FfiKanbanChildNotesMode::Grouped;
    Ok(())
}

#[test]
fn todo_line_location_matches_editor_frontmatter_body_after_blank_lines() -> Result<()> {
    let md = "---\nstatus: active\n---\n\n# Tasks\n- [ ] Item\n";
    let editor_body = match notes_peer::markdown::editor_frontmatter(md.to_owned()) {
        notes_peer::markdown::EditorFrontmatter::Parsed { body, .. } => body,
        _ => panic!("expected Parsed editor_frontmatter"),
    };
    let expected_byte_offset = editor_body
        .find("- [ ] Item")
        .expect("checklist line in editor_frontmatter body");
    let expected_utf16_offset = editor_body[..expected_byte_offset].encode_utf16().count() as u32;

    let ws = build_fixture_workspace(
        &[("tasks.md", md)],
        HashMap::new(),
        Vec::new(),
        None,
        HashMap::new(),
        1_750_000_000_000,
        Tz::UTC,
    );
    let view = view_engine::execution_query_from_payload(parse_block_payload_json(
        &json!({"viewAs": "todos"}),
        true,
        false,
    )?)?;
    let res = ws.evaluate(&view, "", None);
    assert_eq!(res.todo_groups.len(), 1);
    let item = &res.todo_groups[0].items[0];
    assert_eq!(item.line_location, expected_utf16_offset);
    assert_eq!(item.id, format!("tasks.md#{expected_utf16_offset}"));
    Ok(())
}

#[test]
fn planner_type_note_pushdown_includes_uncertain_document_kind() -> Result<()> {
    let dir = tempdir()?;
    let db = dir.path().join("workspace.sqlite");
    let local = LocalNotes::open(db.to_string_lossy().into_owned())?;

    local.save_note("plain.md".into(), "# Plain Note\n".into())?;
    local.save_note(
        "uncertain.md".into(),
        "---\n: broken: [yaml\n---\n# Uncertain Note\n".into(),
    )?;
    local.save_note(
        "contact.md".into(),
        "---\ntype: contact\n---\n# Contact\n".into(),
    )?;

    // Verify `uncertain.md` is genuinely indexed as `document_kind = 'uncertain'` in SQLite.
    let conn = rusqlite::Connection::open(&db)?;
    let kind: String = conn.query_row(
        "SELECT document_kind FROM search_note WHERE path = 'uncertain.md'",
        [],
        |row| row.get(0),
    )?;
    assert_eq!(kind, "uncertain");

    let view = view_engine::parse_inline_view_block(
        r#"{"viewAs":"notes","where":["type","=","note"]}"#.into(),
        true,
    )?;
    let ffi_res = local.evaluate_view(
        view,
        FfiViewEvalOptions {
            uses_sort: true,
            ..Default::default()
        },
    )?;
    assert_eq!(
        ffi_res.matching_note_paths,
        vec!["plain.md", "uncertain.md"]
    );

    let host_res = local.evaluate_search_request(view_engine::SearchEvaluateRequest {
        view_json: Some(json!({"viewAs": "notes", "where": ["type", "=", "note"]})),
        ..Default::default()
    })?;
    assert_eq!(
        host_res.evaluation.matching_note_paths,
        vec!["plain.md", "uncertain.md"]
    );
    Ok(())
}
