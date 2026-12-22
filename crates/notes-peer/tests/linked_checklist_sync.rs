use anyhow::Result;
use notes_peer::{LocalNotes, read_checked_property, set_checked_property};
use tempfile::tempdir;

#[test]
fn target_checked_property_fans_out_to_active_and_archived_backlinks_and_preserves_control()
-> Result<()> {
    let tmp = tempdir()?;
    let db = tmp.path().join("state.sqlite");
    let folder = tmp.path().join("notes");
    std::fs::create_dir_all(&folder)?;

    let local = LocalNotes::open_with_folder(
        db.to_string_lossy().into_owned(),
        folder.to_string_lossy().into_owned(),
    )?;
    local.create_group("Home".into(), "Pablo".into(), true)?;

    local.save_note("hello.md".into(), "# Hello\n".into())?;
    local.save_note(
        "path1.md".into(),
        "# Path 1\n\n- [ ] [[/hello]]\n- [ ] Buy milk\n".into(),
    )?;
    local.save_note(
        "path2.md".into(),
        "# Path 2\n\n+ [ ] [Hello](/hello.md)\n".into(),
    )?;
    local.save_note(
        "archived-ref.md".into(),
        "---\narchived: true\n---\n\n# Archived\n\n- [ ] [hello.md]\n".into(),
    )?;

    // Mark /hello as checked: true -> fans out to path1, path2, and archived-ref.
    let updated_hello = set_checked_property("# Hello\n".into(), true);
    let backlinks = local.save_note("hello.md".into(), updated_hello)?;
    let backlink_paths: Vec<&str> = backlinks.iter().map(|w| w.path.as_str()).collect();
    assert!(backlink_paths.contains(&"path1.md"));
    assert!(backlink_paths.contains(&"path2.md"));
    assert!(backlink_paths.contains(&"archived-ref.md"));

    assert_eq!(
        std::fs::read_to_string(folder.join("path1.md"))?,
        "# Path 1\n\n- [x] [[/hello]]\n- [ ] Buy milk\n"
    );
    assert_eq!(
        std::fs::read_to_string(folder.join("path2.md"))?,
        "# Path 2\n\n+ [x] [Hello](/hello.md)\n"
    );
    assert_eq!(
        std::fs::read_to_string(folder.join("archived-ref.md"))?,
        "---\narchived: true\n---\n\n# Archived\n\n- [x] [hello.md]\n"
    );

    // Reopen from archived referrer on disk while also editing nearby prose.
    std::fs::write(
        folder.join("archived-ref.md"),
        "---\narchived: true\n---\n\n# Archived\n\nNearby prose kept.\n\n- [ ] [hello.md]\n",
    )?;
    assert!(local.reconcile_folder()?);

    let hello_disk = std::fs::read_to_string(folder.join("hello.md"))?;
    assert_eq!(read_checked_property(hello_disk), Some(false));
    assert_eq!(
        std::fs::read_to_string(folder.join("path1.md"))?,
        "# Path 1\n\n- [ ] [[/hello]]\n- [ ] Buy milk\n"
    );
    assert_eq!(
        std::fs::read_to_string(folder.join("path2.md"))?,
        "# Path 2\n\n+ [ ] [Hello](/hello.md)\n"
    );
    assert!(
        std::fs::read_to_string(folder.join("archived-ref.md"))?.contains("Nearby prose kept.")
    );

    // Repeated reconciliation produces zero further writes (idempotent).
    assert!(!local.reconcile_folder()?);

    // External disk flip on path1 ([ ] -> [x]) updates /hello and fans out to path2 & archived-ref.
    std::fs::write(
        folder.join("path1.md"),
        "# Path 1\n\n- [x] [[/hello]]\n- [ ] Buy milk\n",
    )?;
    assert!(local.reconcile_folder()?);
    assert_eq!(
        read_checked_property(std::fs::read_to_string(folder.join("hello.md"))?),
        Some(true)
    );
    assert_eq!(
        std::fs::read_to_string(folder.join("path2.md"))?,
        "# Path 2\n\n+ [x] [Hello](/hello.md)\n"
    );
    assert_eq!(
        std::fs::read_to_string(folder.join("archived-ref.md"))?,
        "---\narchived: true\n---\n\n# Archived\n\nNearby prose kept.\n\n- [x] [hello.md]\n"
    );

    // Editing unrelated prose in a file with a stale marker does NOT flip /hello.
    std::fs::write(
        folder.join("path2.md"),
        "# Path 2\n\nUnrelated note.\n\n+ [x] [Hello](/hello.md)\n",
    )?;
    assert!(local.reconcile_folder()?);
    assert_eq!(
        read_checked_property(std::fs::read_to_string(folder.join("hello.md"))?),
        Some(true)
    );
    assert!(!local.reconcile_folder()?);

    // Removing `checked: true` from /hello (e.g. undo back to no frontmatter) unchecks backlinks.
    local.save_note("hello.md".into(), "# Hello\n".into())?;
    assert_eq!(
        std::fs::read_to_string(folder.join("path1.md"))?,
        "# Path 1\n\n- [ ] [[/hello]]\n- [ ] Buy milk\n"
    );
    assert_eq!(
        std::fs::read_to_string(folder.join("archived-ref.md"))?,
        "---\narchived: true\n---\n\n# Archived\n\nNearby prose kept.\n\n- [ ] [hello.md]\n"
    );

    Ok(())
}
