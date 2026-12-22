use anyhow::Result;
use iroh::SecretKey;
use loro::LoroDoc;
use notes_peer::{
    LocalNotes, PeerNoteWrite,
    checkpoint::CheckpointStore,
    group::{self, PEOPLE_ROOM, People},
    history::{extract_note_changes, extract_note_changes_with_limit, note_last_saved_ms},
    workspace::{CATALOG_ROOM, Catalog},
};
use tempfile::tempdir;

#[tokio::test]
async fn synced_edits_attribute_each_change_to_its_household_member_and_support_restore()
-> Result<()> {
    let fixture = tempdir()?;
    let open =
        |name: &str| LocalNotes::open(fixture.path().join(name).to_string_lossy().into_owned());

    let alex = open("alex.sqlite")?;
    alex.create_group("Household".into(), "Alex".into(), true)?;
    alex.synchronize().await?;
    alex.save_note("README.md".into(), "# Home\n- [ ] Buy milk".into())?;

    let casey_invite = alex.issue_invite("Casey".into())?;
    let casey = open("casey.sqlite")?;
    casey.enroll(casey_invite, true).await?;
    casey.synchronize().await?;

    casey.save_note(
        "README.md".into(),
        "# Home\n- [ ] Buy milk\n- [ ] Call plumber".into(),
    )?;
    casey.synchronize().await?;
    alex.synchronize().await?;

    let alex_changes = alex.note_changes("README.md".into())?;
    assert_eq!(alex_changes.len(), 2);
    assert_eq!(alex_changes[0].author_name.as_deref(), Some("Casey"));
    assert!(alex_changes[0].author_id.is_some());
    assert!(!alex_changes[0].is_local_device);
    assert!(!alex_changes[0].is_restore);
    assert_eq!(alex_changes[0].added_lines, 1);
    assert_eq!(alex_changes[0].removed_lines, 0);
    assert_eq!(
        alex_changes[0].previous_markdown.as_deref(),
        Some("# Home\n- [ ] Buy milk")
    );
    assert_eq!(
        alex_changes[0].markdown,
        "# Home\n- [ ] Buy milk\n- [ ] Call plumber"
    );
    assert!(alex_changes[0].timestamp_ms > 0);

    assert_eq!(alex_changes[1].author_name.as_deref(), Some("Alex"));
    assert!(alex_changes[1].is_local_device);
    assert_eq!(alex_changes[1].previous_markdown, None);
    assert_eq!(alex_changes[1].added_lines, 2);

    // Folder peer edits should be attributed to Folder sync.
    let folder_invite = alex.issue_folder_invite()?;
    let folder = open("folder.sqlite")?;
    folder.enroll(folder_invite, true).await?;
    folder.synchronize().await?;
    folder.save_note("README.md".into(), "# Home\n- [x] Buy milk".into())?;
    folder.synchronize().await?;
    alex.synchronize().await?;

    let after_folder = alex.note_changes("README.md".into())?;
    assert_eq!(after_folder.len(), 3);
    assert_eq!(after_folder[0].author_name.as_deref(), Some("Folder sync"));
    assert!(after_folder[0].is_folder_sync);
    assert_eq!(after_folder[0].author_id, None);

    // Restoring Alex's original version rolls forward as a distinct restore commit.
    alex.restore_note("README.md".into(), alex_changes[1].markdown.clone())?;
    let after_restore = alex.note_changes("README.md".into())?;
    assert_eq!(after_restore.len(), 4);
    assert!(after_restore[0].is_restore);
    assert_eq!(after_restore[0].author_name.as_deref(), Some("Alex"));
    assert_eq!(after_restore[0].markdown, "# Home\n- [ ] Buy milk");
    assert_eq!(
        after_restore[0].previous_markdown.as_deref(),
        Some("# Home\n- [x] Buy milk")
    );

    alex.pause().await;
    casey.pause().await;
    folder.pause().await;
    Ok(())
}

#[test]
fn coalesces_rapid_same_peer_edits_and_preserves_distinct_sessions() -> Result<()> {
    let doc = LoroDoc::new();
    doc.set_peer_id(42)?;
    doc.set_record_timestamp(true);
    doc.set_change_merge_interval(30);

    // Three keystrokes 1 second apart -> 1 coalesced version.
    doc.get_text("content").update("H", Default::default())?;
    doc.set_next_commit_timestamp(1_700_000_000);
    doc.commit();

    doc.get_text("content").update("He", Default::default())?;
    doc.set_next_commit_timestamp(1_700_000_001);
    doc.commit();

    doc.get_text("content")
        .update("Hello", Default::default())?;
    doc.set_next_commit_timestamp(1_700_000_002);
    doc.commit();

    // Two minutes later -> separate version.
    doc.get_text("content")
        .update("Hello\nWorld", Default::default())?;
    doc.set_next_commit_timestamp(1_700_000_120);
    doc.commit();

    // Restore 2 seconds later -> never coalesced.
    doc.get_text("content")
        .update("Hello", Default::default())?;
    doc.set_next_commit_timestamp(1_700_000_122);
    doc.set_next_commit_message("restore");
    doc.commit();

    let endpoint = SecretKey::generate().public();
    let changes = extract_note_changes(&doc, 42, endpoint, None)?;
    assert_eq!(changes.len(), 3);
    assert!(changes[0].is_restore);
    assert_eq!(changes[0].markdown, "Hello");
    assert_eq!(
        changes[0].previous_markdown.as_deref(),
        Some("Hello\nWorld")
    );
    assert_eq!(changes[0].added_lines, 0);
    assert_eq!(changes[0].removed_lines, 1);

    assert!(!changes[1].is_restore);
    assert_eq!(changes[1].markdown, "Hello\nWorld");
    assert_eq!(changes[1].previous_markdown.as_deref(), Some("Hello"));
    assert_eq!(changes[1].added_lines, 1);
    assert_eq!(changes[1].removed_lines, 0);

    assert_eq!(changes[2].markdown, "Hello");
    assert_eq!(changes[2].previous_markdown, None);
    assert_eq!(changes[2].added_lines, 1);
    Ok(())
}

#[test]
fn existing_peer_without_loro_peer_id_backfills_on_register() -> Result<()> {
    let fixture = tempdir()?;
    let mut store = CheckpointStore::open(&fixture.path().join("legacy.sqlite"))?;
    let endpoint = SecretKey::generate().public();
    group::create(&mut store, "Home", endpoint, "Pablo")?;

    // Simulate a legacy peer record without loro_peer_id.
    let checkpoint = store.load(PEOPLE_ROOM)?;
    let people = People::load(&checkpoint.document)?;
    let mut legacy_peer = people.peers[&endpoint].clone();
    assert_eq!(legacy_peer.loro_peer_id, Some(store.author()));
    legacy_peer.loro_peer_id = None;
    People::put_peer(&checkpoint.document, &legacy_peer)?;
    store.save(PEOPLE_ROOM, &checkpoint)?;

    let before = People::load(&store.load(PEOPLE_ROOM)?.document)?;
    assert_eq!(before.peers[&endpoint].loro_peer_id, None);
    assert!(before.author_for_peer_id(store.author()).is_none());

    assert!(group::register_peer_author(&mut store, endpoint)?);
    assert!(!group::register_peer_author(&mut store, endpoint)?);

    let after = People::load(&store.load(PEOPLE_ROOM)?.document)?;
    assert_eq!(after.peers[&endpoint].loro_peer_id, Some(store.author()));
    let author = after.author_for_peer_id(store.author());
    assert!(matches!(
        author,
        Some(group::PeerAuthor::Person(person)) if person.name == "Pablo"
    ));
    Ok(())
}

#[test]
fn agent_session_attribution_separates_distinct_sessions_and_signs_auth() -> Result<()> {
    let fixture = tempdir()?;
    let peer = LocalNotes::open(
        fixture
            .path()
            .join("agent.sqlite")
            .to_string_lossy()
            .into_owned(),
    )?;
    peer.create_group("Home".into(), "Agent".into(), true)?;

    // Ed25519 signature generated by LocalNotes verifies against its EndpointId.
    let endpoint: iroh::EndpointId = peer.endpoint_id().parse()?;
    let payload = b"spiti-agent-v1\nGET\n/v1/groups/test/sessions\n1765280000\n";
    let sig_bytes = peer.sign_agent_auth(payload.to_vec());
    assert_eq!(sig_bytes.len(), 64);
    let sig = iroh::Signature::from_bytes(&sig_bytes.try_into().expect("64-byte signature"));
    endpoint.verify(payload, &sig)?;
    assert!(endpoint.verify(b"tampered", &sig).is_err());

    // Two rapid edits from two distinct agent sessions on the same peer MUST NOT coalesce.
    peer.save_note_with_agent_session(
        "projects/kitchen.md".into(),
        "# Kitchen\n- Porcelain tiles\n".into(),
        "sess-111".into(),
        Some("Kitchen tile research".into()),
    )?;
    peer.save_note_with_agent_session(
        "projects/kitchen.md".into(),
        "# Kitchen\n- Porcelain tiles\n- Schedule electrician\n".into(),
        "sess-222".into(),
        Some("Electrician follow-up".into()),
    )?;

    let changes = peer.note_changes("projects/kitchen.md".into())?;
    assert_eq!(changes.len(), 2);
    assert_eq!(changes[0].agent_session_id.as_deref(), Some("sess-222"));
    assert_eq!(
        changes[0].agent_session_title.as_deref(),
        Some("Electrician follow-up")
    );
    assert_eq!(changes[1].agent_session_id.as_deref(), Some("sess-111"));
    assert_eq!(
        changes[1].agent_session_title.as_deref(),
        Some("Kitchen tile research")
    );

    // Restore works non-destructively after agent edits.
    peer.restore_note("projects/kitchen.md".into(), changes[1].markdown.clone())?;
    let after_restore = peer.note_changes("projects/kitchen.md".into())?;
    assert_eq!(after_restore.len(), 3);
    assert!(after_restore[0].is_restore);
    assert_eq!(after_restore[0].agent_session_id, None);
    assert_eq!(after_restore[0].markdown, "# Kitchen\n- Porcelain tiles\n");
    Ok(())
}

#[test]
fn conditional_editor_write_preserves_a_newer_note() -> Result<()> {
    let fixture = tempdir()?;
    let db_path = fixture.path().join("draft.sqlite");
    let peer = LocalNotes::open(db_path.to_string_lossy().into_owned())?;
    peer.create_group("Home".into(), "Pablo".into(), true)?;
    let path = "projects/plan.md";
    let original = "# Plan\n\nOriginal\n";
    let newer = "# Plan\n\nNewer copy\n";
    let draft = "# Plan\n\nLocal draft\n";
    peer.save_note(path.into(), original.into())?;
    peer.save_note(path.into(), newer.into())?;

    assert!(
        !peer
            .save_note_if_unchanged(path.into(), original.into(), draft.into())?
            .saved
    );
    assert!(
        !peer
            .save_note_if_unchanged("missing.md".into(), "".into(), draft.into())?
            .saved
    );
    assert_eq!(peer.notes()?[0].markdown, newer);
    assert!(
        peer.save_note_if_unchanged(path.into(), newer.into(), draft.into())?
            .saved
    );
    assert_eq!(peer.notes()?[0].markdown, draft);
    assert!(
        !peer
            .create_note_if_absent("Projects/PLAN.md".into(), newer.into())?
            .saved
    );
    assert!(
        peer.create_note_if_absent("projects/next.md".into(), newer.into())?
            .saved
    );
    assert_eq!(peer.notes()?.len(), 2);
    Ok(())
}

#[test]
fn conditional_deletion_preserves_a_newer_note() -> Result<()> {
    let fixture = tempdir()?;
    let db_path = fixture.path().join("guarded-delete.sqlite");
    let peer = LocalNotes::open(db_path.to_string_lossy().into_owned())?;
    peer.create_group("Home".into(), "Pablo".into(), true)?;
    let path = "views/work.md";
    let latest = "# Updated view\n";
    peer.save_note(path.into(), latest.into())?;

    assert!(!peer.delete_note_if_unchanged(path.into(), "# Previous view\n".into())?);
    assert!(!peer.delete_note_if_unchanged("Views/work.md".into(), latest.into())?);
    assert_eq!(peer.notes()?[0].markdown, latest);
    assert!(peer.delete_note_if_unchanged(path.into(), latest.into())?);
    assert!(peer.notes()?.is_empty());
    Ok(())
}

#[test]
fn linked_note_delete_rechecks_references_before_committing_both_changes() -> Result<()> {
    let fixture = tempdir()?;
    let peer = LocalNotes::open(
        fixture
            .path()
            .join("linked-delete.sqlite")
            .to_string_lossy()
            .into_owned(),
    )?;
    peer.create_group("Home".into(), "Pablo".into(), true)?;
    let source = "topics/hub.md";
    let target = "topics/shared note.md";
    let target_text = "# Shared note\n\nKeep this body.\n";
    let source_text = "# Hub\n\n- [[shared note|Shared]]\n";
    let updated = "# Hub\n";
    let other = "notes/other.md";
    peer.save_note(source.into(), source_text.into())?;
    peer.save_note(target.into(), target_text.into())?;
    let source_base = peer.note_edit_snapshot(source.into())?;
    let target_base = peer.note_edit_snapshot(target.into())?;
    let eligible = || -> Result<bool> {
        Ok(peer
            .solely_linked_notes(source.into())?
            .iter()
            .any(|path| path == target))
    };
    let confirm = |source_base: &_, target_base: &_, replacement: &str| {
        peer.delete_linked_note(
            source.into(),
            Clone::clone(source_base),
            replacement.into(),
            target.into(),
            Clone::clone(target_base),
        )
    };
    assert!(eligible()?);

    for other_text in [
        "# Other\n\n- [[../topics/shared note|Another link]]\n",
        "# Other\n\nSee [this note](../topics/shared%20note.md#details) in prose.\n",
        "---\narchived: true\n---\n# Archived\n\n- [../topics/shared note.md]\n",
        "# Reference\n\n[Read the note][shared]\n\n[shared]: <../topics/shared note.md>\n",
        "# Multiline\n\n[Read the note](\n../topics/shared%20note.md\n)\n",
        "# Heading with `\n- [Another](../topics/shared%20note.md) `\n",
    ] {
        peer.save_note(other.into(), other_text.into())?;
        assert!(!eligible()?);
        assert!(!confirm(&source_base, &target_base, updated)?);
        let notes = peer.local_editor_snapshot()?.notes;
        for (path, markdown) in [
            (source, source_text),
            (target, target_text),
            (other, other_text),
        ] {
            assert!(
                notes
                    .iter()
                    .any(|note| note.path == path && note.markdown == markdown)
            );
        }
    }

    assert!(
        peer.delete_note_if_unchanged(
            other.into(),
            peer.local_editor_snapshot()?
                .notes
                .into_iter()
                .find(|note| note.path == other)
                .unwrap()
                .markdown
        )?
    );
    let repeat = "# Hub\n\n- [[shared note|Shared]]\n\nSee [[shared note]] again.\n";
    peer.save_note(source.into(), repeat.into())?;
    assert!(!eligible()?);
    let repeated_base = peer.note_edit_snapshot(source.into())?;
    assert!(!confirm(&repeated_base, &target_base, updated)?);
    assert!(!confirm(&source_base, &target_base, updated)?);
    peer.save_note(source.into(), source_text.into())?;

    assert!(!confirm(&source_base, &target_base, source_text)?);
    assert!(peer.delete_note_if_unchanged(target.into(), target_text.into())?);
    peer.save_note(target.into(), target_text.into())?;
    assert!(!confirm(&source_base, &target_base, updated)?);
    assert_eq!(peer.notes()?.len(), 2);

    let new_target = peer.note_edit_snapshot(target.into())?;
    assert!(confirm(&source_base, &new_target, updated)?);
    let notes = peer.notes()?;
    assert_eq!(notes.len(), 1);
    assert_eq!(notes[0].path, source);
    assert_eq!(notes[0].markdown, updated);
    Ok(())
}

#[test]
fn companion_creation_requires_the_original_parent_and_an_unused_child_path() -> Result<()> {
    let fixture = tempdir()?;
    let peer = LocalNotes::open(
        fixture
            .path()
            .join("linked.sqlite")
            .to_string_lossy()
            .into_owned(),
    )?;
    peer.create_group("Home".into(), "Pablo".into(), true)?;
    let parent = "projects/plan.md";
    let base = "# Plan\n";
    let with_child = "# Plan\n\n- [[plan/rocks.md]]\n";
    let child = "projects/plan/rocks.md";
    let child_body = "# Rocks\n";
    let create = |expected: &str, path: &str| {
        peer.create_linked_note_if_unchanged(
            PeerNoteWrite {
                path: parent.into(),
                markdown: with_child.into(),
            },
            expected.into(),
            PeerNoteWrite {
                path: path.into(),
                markdown: child_body.into(),
            },
        )
    };
    peer.save_note(parent.into(), base.into())?;
    assert!(!create("# Stale draft\n", child)?.saved);
    assert!(!create(base, "Projects/PLAN.md")?.saved);
    assert_eq!(peer.notes()?.len(), 1);
    assert_eq!(peer.notes()?[0].markdown, base);
    assert!(create(base, child)?.saved);
    assert!(!create(with_child, child)?.saved);
    let notes = peer.notes()?;
    assert_eq!(notes.len(), 2);
    assert!(
        notes
            .iter()
            .any(|note| note.path == parent && note.markdown == with_child)
    );
    assert!(
        notes
            .iter()
            .any(|note| note.path == child && note.markdown == child_body)
    );
    Ok(())
}

#[test]
fn mark_note_saved_advances_monotonically_without_spurious_history_entries() -> Result<()> {
    let fixture = tempdir()?;
    let db_path = fixture.path().join("saved.sqlite");
    let peer = LocalNotes::open(db_path.to_string_lossy().into_owned())?;
    peer.create_group("Home".into(), "Pablo".into(), true)?;

    peer.save_note("projects/plan.md".into(), "# Plan\n- Step 1\n".into())?;

    // Missing note returns an error.
    assert!(peer.mark_note_saved("projects/missing.md".into()).is_err());

    let read_saved_and_content = || -> Result<(Option<i64>, String, LoroDoc)> {
        let store = CheckpointStore::open(&db_path)?;
        let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        let entry = catalog
            .entries()
            .find(|e| e.path.as_str() == "projects/plan.md")
            .expect("note in catalog");
        let cp = store.load(&format!("note/{}", entry.document))?;
        let saved = note_last_saved_ms(&cp.document);
        let content = cp.document.get_text("content").to_string();
        Ok((saved, content, cp.document))
    };

    let (before_saved, before_content, _) = read_saved_and_content()?;
    assert_eq!(before_saved, None);
    assert_eq!(before_content, "# Plan\n- Step 1\n");

    // Two rapid back-to-back saves within the same millisecond must advance strictly monotonically.
    peer.mark_note_saved("projects/plan.md".into())?;
    let (first_saved, first_content, _) = read_saved_and_content()?;
    let first_ts = first_saved.expect("last_saved_ms set after first mark_note_saved");
    assert!(first_ts > 0);
    assert_eq!(first_content, "# Plan\n- Step 1\n");

    peer.mark_note_saved("projects/plan.md".into())?;
    let (second_saved, second_content, doc) = read_saved_and_content()?;
    let second_ts = second_saved.expect("last_saved_ms set after second mark_note_saved");
    assert!(
        second_ts > first_ts,
        "expected monotonic last_saved_ms: {second_ts} > {first_ts}"
    );
    assert_eq!(second_content, "# Plan\n- Step 1\n");

    // History extraction must NOT create a spurious empty entry for mark_note_saved.
    let endpoint: iroh::EndpointId = peer.endpoint_id().parse()?;
    let store = CheckpointStore::open(&db_path)?;
    let changes = extract_note_changes_with_limit(&doc, store.author(), endpoint, None, 10)?;
    assert_eq!(changes.len(), 1);
    assert_eq!(changes[0].markdown, "# Plan\n- Step 1\n");
    Ok(())
}
