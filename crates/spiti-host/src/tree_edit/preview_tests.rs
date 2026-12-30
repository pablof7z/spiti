use std::collections::BTreeMap;

use super::*;
use crate::outline::ContentInput;
use notes_peer::{
    nostr_identity::NostrKeypair,
    workspace::{CATALOG_ROOM, Catalog},
};
use tempfile::tempdir;

#[tokio::test]
async fn observed_agent_replacement_selects_then_rechecks_the_passage() -> Result<()> {
    let dir = tempdir()?;
    let state = dir.path().join("workspace.sqlite");
    let markdown = dir.path().join("markdown");
    std::fs::create_dir_all(&markdown)?;
    let app = LocalNotes::open(state.to_string_lossy().into_owned())?;
    app.create_group_with_nostr(
        "Preview test",
        "Reader",
        &NostrKeypair::generate().nsec(),
        true,
    )?;
    let (store, host) = LocalNotes::attach_live_peer(&state, None).unwrap();
    let ws = FolderWorkspace::from_shared_store(store, &state, &markdown)?;
    let lock = tokio::sync::Mutex::new(());
    let force = ForceFlags::default();
    let agent = EditSession {
        id: "agent-a".into(),
        title: Some("Agent A".into()),
        actor: None,
        agent_proof: None,
    };
    let path = "test.md";
    let patch = |patch| OrderedPatches(vec![("/test".into(), patch)]);
    let replace = |old: &str, new: &str| {
        patch(NodePatch {
            replace: vec![crate::outline::ReplaceSpec {
                old: old.into(),
                new: new.into(),
            }],
            ..Default::default()
        })
    };
    let created = apply_tree_edit(
        &ws,
        &host,
        &lock,
        patch(NodePatch {
            content: Some(ContentInput::Markdown("# Test\n🍋 red boat\n".into())),
            ..Default::default()
        }),
        false,
        &force,
        None,
        None,
    )
    .await?;
    assert!(!created.has_blocked());
    let boat_ids = || {
        ws.with_checkpoint(|store, _| {
            let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
            let claims = catalog.claims();
            let entry = &claims[&WorkspacePath::parse(path)?.comparison_key()][0];
            let room = store.load(&format!("note/{}", entry.document))?;
            let text = room.document.get_text("content");
            let markdown = text.to_string();
            let start = markdown[..markdown.find("boat").unwrap()].chars().count();
            Ok((start..start + 4)
                .map(|pos| {
                    text.get_cursor(pos, Default::default())
                        .unwrap()
                        .id
                        .unwrap()
                })
                .collect::<Vec<_>>())
        })
    };
    let original_ids = boat_ids()?;
    let note_id = app
        .notes()?
        .into_iter()
        .find(|n| n.path == path)
        .map(|n| n.note_id)
        .expect("missing test note");
    app.set_open_note(Some(note_id.clone()), "Reader".into(), false, None, None);
    for (title, old, new, human_old, human_new, conflict) in [
        ("Test", "red", "green", "🍋", "red 🍋", false),
        ("Demo", "green", "white", "green", "blue", true),
    ] {
        let snapshots = || app.note_edit_snapshot(path.into()).unwrap().markdown;
        let original = snapshots();
        let body = crate::write_tx::editor_body(&original);
        let position = body[..body.find(old).unwrap()].encode_utf16().count() as u32;
        let write = apply_tree_edit(
            &ws,
            &host,
            &lock,
            patch(NodePatch {
                properties: BTreeMap::from([("stage".into(), Value::String(title.into()))]),
                replace: vec![
                    crate::outline::ReplaceSpec {
                        old: title.into(),
                        new: if conflict { "Next" } else { "Demo" }.into(),
                    },
                    crate::outline::ReplaceSpec {
                        old: old.into(),
                        new: new.into(),
                    },
                ],
                ..Default::default()
            }),
            false,
            &force,
            Some(&agent),
            None,
        );
        let viewer = async {
            tokio::time::timeout(std::time::Duration::from_secs(3), async {
                loop {
                    if let Some(cursor) = app
                        .collaborators()
                        .into_iter()
                        .find(|c| c.selection_start.is_some())
                    {
                        assert_eq!(
                            (cursor.selection_start, cursor.selection_end),
                            (Some(2), Some(6))
                        );
                        assert_eq!(cursor.edit_targets.len(), 2);
                        assert_eq!(cursor.edit_targets[1].start, position);
                        assert_eq!(cursor.edit_targets[1].end, position + old.len() as u32);
                        assert_eq!(cursor.name, "Agent A");
                        break;
                    }
                    tokio::time::sleep(std::time::Duration::from_millis(10)).await;
                }
            })
            .await
            .expect("editor received the preview");
            app.acknowledge_edit_preview(note_id.clone(), original.clone());
            tokio::time::sleep(std::time::Duration::from_millis(100)).await;
            assert_eq!(snapshots(), original);
            let human = apply_tree_edit(
                &ws,
                &host,
                &lock,
                replace(human_old, human_new),
                false,
                &force,
                None,
                None,
            )
            .await
            .unwrap();
            assert!(!human.has_blocked(), "{human:?}");
            app.acknowledge_edit_preview(note_id.clone(), snapshots());
        };
        let started = tokio::time::Instant::now();
        let (response, ()) = tokio::join!(write, viewer);
        let elapsed = started.elapsed();
        assert!(
            elapsed >= std::time::Duration::from_secs(1),
            "elapsed={elapsed:?}"
        );
        assert!(
            elapsed < std::time::Duration::from_millis(1800),
            "preview ack should wake wait_for_observed_previews immediately without hitting 1s timeout; elapsed={elapsed:?}"
        );
        let response = response?;
        assert_eq!(response.has_blocked(), conflict, "{response:?}");
        let current = snapshots();
        assert!(current.contains(human_new));
        if conflict {
            assert!(!current.contains(new));
            assert!(current.contains("# Demo"));
            assert!(
                response.results[0]
                    .message
                    .as_deref()
                    .unwrap()
                    .contains(&current)
            );
        } else {
            assert!(current.contains("red 🍋 green boat"), "{current}");
            assert!(current.contains("stage:"));
            assert_eq!(boat_ids()?, original_ids);
            let changes = app.note_changes(path.into())?;
            let committed = changes
                .iter()
                .find(|c| c.actor_handle.as_deref() == Some("Agent A"))
                .expect("committed edit carries the agent attribution");
            assert_eq!(committed.edit_targets.len(), 2);
            assert_eq!(committed.edit_targets[0].start, 2);
            assert_eq!(committed.edit_targets[1].start, position + 4);
            assert_eq!(committed.edit_targets[1].inserted, new.len() as u32);
        }
    }
    Ok(())
}
