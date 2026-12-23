use super::*;
use notes_peer::nostr_identity::NostrKeypair;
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
            replace: Some(crate::outline::ReplaceSpec {
                old: old.into(),
                new: new.into(),
            }),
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
    app.set_open_note(Some(path.into()), "Reader".into(), false, None, None);
    for (old, new, human_old, human_new, conflict) in [
        ("red", "green", "boat", "ship", false),
        ("green", "white", "green", "blue", true),
    ] {
        let snapshots = || app.note_edit_snapshot(path.into()).unwrap().markdown;
        let original = snapshots();
        let position = original[..original.find(old).unwrap()]
            .encode_utf16()
            .count() as u32;
        let write = apply_tree_edit(
            &ws,
            &host,
            &lock,
            replace(old, new),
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
                            (Some(position), Some(position + old.len() as u32))
                        );
                        assert_eq!(cursor.name, "Agent A");
                        break;
                    }
                    tokio::time::sleep(std::time::Duration::from_millis(10)).await;
                }
            })
            .await
            .expect("editor received the preview");
            app.acknowledge_edit_preview(path.into(), original.clone());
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
            app.acknowledge_edit_preview(path.into(), snapshots());
        };
        let started = tokio::time::Instant::now();
        let (response, ()) = tokio::join!(write, viewer);
        assert!(started.elapsed() >= std::time::Duration::from_secs(1));
        let response = response?;
        assert_eq!(response.has_blocked(), conflict, "{response:?}");
        let current = snapshots();
        assert!(current.contains(human_new));
        if conflict {
            assert!(!current.contains(new));
            assert!(
                response.results[0]
                    .message
                    .as_deref()
                    .unwrap()
                    .contains(&current)
            );
        } else {
            assert!(current.contains(new));
        }
    }
    Ok(())
}
