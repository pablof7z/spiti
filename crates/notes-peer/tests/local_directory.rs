use std::{fs, os::unix::fs::symlink, path::Path};

use anyhow::Result;
use notes_peer::LocalNotes;
use tempfile::tempdir;

fn blob_files_in(state_dir: &Path) -> Vec<String> {
    let blobs_dir = state_dir.join("blobs");
    let Ok(entries) = fs::read_dir(&blobs_dir) else {
        return Vec::new();
    };
    entries
        .filter_map(|entry| entry.ok())
        .map(|entry| entry.file_name().to_string_lossy().into_owned())
        .collect()
}

#[test]
fn local_directory_ignores_build_artifacts_skips_blob_copying_and_reads_assets_from_disk()
-> Result<()> {
    let tmp = tempdir()?;
    let state_dir = tmp.path().join("state");
    fs::create_dir_all(&state_dir)?;
    let state_path = state_dir.join("workspace.sqlite");

    let repo = tmp.path().join("repo");
    fs::create_dir_all(repo.join("docs"))?;
    fs::create_dir_all(repo.join("node_modules/pkg"))?;
    fs::create_dir_all(repo.join("target/debug"))?;
    fs::create_dir_all(repo.join("sub/ignored_dir"))?;

    // Out-of-root secret file + symlink inside repo
    let outside = tmp.path().join("outside-secret.md");
    fs::write(&outside, "# Secret\nDo not leak")?;
    let outside_img = tmp.path().join("outside.png");
    fs::write(&outside_img, b"\x89PNG\r\n\x1a\noutside")?;
    symlink(&outside, repo.join("escape.md"))?;
    symlink(&outside_img, repo.join("docs/escape.png"))?;

    // Root + nested .gitignore
    fs::write(repo.join(".gitignore"), "secret.md\ngenerated/\n")?;
    fs::write(repo.join("sub/.gitignore"), "ignored_dir/\n*.draft.md\n")?;

    // Tracked markdown & image
    fs::write(repo.join("README.md"), "# Repo\n![Hero](docs/hero.png)\n")?;
    fs::write(repo.join("docs/guide.md"), "# Guide\nHello world\n")?;
    fs::write(repo.join("docs/hero.png"), b"\x89PNG\r\n\x1a\nhero-bytes")?;
    fs::write(repo.join("src_code.rs"), "fn main() {}\n")?;

    // Ignored markdown & assets
    fs::write(repo.join("secret.md"), "# Secret\n")?;
    fs::create_dir_all(repo.join("generated"))?;
    fs::write(repo.join("generated/out.md"), "# Generated\n")?;
    fs::write(repo.join("node_modules/pkg/README.md"), "# Dep\n")?;
    fs::write(repo.join("node_modules/pkg/logo.png"), b"\x89PNG\r\n\x1a\n")?;
    fs::write(repo.join("target/debug/notes.md"), "# Target\n")?;
    fs::write(repo.join("sub/ignored_dir/deep.md"), "# Deep ignored\n")?;
    fs::write(repo.join("sub/wip.draft.md"), "# Draft ignored\n")?;
    fs::write(repo.join("sub/keep.md"), "# Keep\n")?;

    let local = LocalNotes::open_with_local_directory(
        state_path.to_string_lossy().into_owned(),
        repo.to_string_lossy().into_owned(),
    )?;

    // Unlinked by default
    assert_eq!(local.group_id()?, None);
    assert_eq!(local.group_name()?, None);

    // Only non-ignored markdown files are indexed (no node_modules, target, .gitignore, symlinks)
    let mut note_paths: Vec<String> = local.notes()?.into_iter().map(|n| n.path).collect();
    note_paths.sort();
    assert_eq!(
        note_paths,
        vec!["README.md", "docs/guide.md", "sub/keep.md"]
    );

    // Zero blob copies in state_dir/blobs while unlinked
    assert!(blob_files_in(&state_dir).is_empty());

    // Direct on-disk asset resolution works without copying blobs
    let hero_path = local
        .local_asset_path("docs/hero.png".to_owned())?
        .expect("direct on-disk hero.png should resolve");
    assert_eq!(
        fs::canonicalize(&hero_path)?,
        fs::canonicalize(repo.join("docs/hero.png"))?
    );
    // Out-of-root symlink and ignored assets are strictly rejected
    assert_eq!(local.local_asset_path("docs/escape.png".to_owned())?, None);
    assert_eq!(
        local.local_asset_path("node_modules/pkg/logo.png".to_owned())?,
        None
    );
    assert!(blob_files_in(&state_dir).is_empty());

    // Direct attachment listing surfaces hero.png without scanning code files
    let assets = local.list_assets()?;
    assert_eq!(assets.len(), 1);
    assert_eq!(assets[0].path, "docs/hero.png");
    assert_eq!(
        fs::canonicalize(assets[0].local_path.as_deref().unwrap())?,
        fs::canonicalize(repo.join("docs/hero.png"))?
    );

    // Editing a note + pinning it leaves ZERO .household.json or .settings.json in repo
    local.save_note("docs/guide.md".to_owned(), "# Guide\nUpdated\n".to_owned())?;
    local.set_layout_note_pinned("default".to_owned(), "docs/guide.md".to_owned(), true)?;
    assert!(!repo.join(".household.json").exists());
    assert!(!repo.join(".settings.json").exists());
    assert_eq!(
        fs::read_to_string(repo.join("docs/guide.md"))?,
        "# Guide\nUpdated\n"
    );

    // External file edit is picked up by reconcile_folder
    fs::write(repo.join("docs/guide.md"), "# Guide\nExternal edit\n")?;
    assert!(local.reconcile_folder()?);
    let guide = local
        .notes()?
        .into_iter()
        .find(|n| n.path == "docs/guide.md")
        .unwrap();
    assert_eq!(guide.markdown, "# Guide\nExternal edit\n");

    Ok(())
}

#[test]
fn promoting_local_directory_to_sync_preserves_edits_and_keeps_ignored_and_symlinks_out()
-> Result<()> {
    let tmp = tempdir()?;
    let state_dir = tmp.path().join("state");
    fs::create_dir_all(&state_dir)?;
    let state_path = state_dir.join("workspace.sqlite");

    let repo = tmp.path().join("repo");
    fs::create_dir_all(repo.join("docs"))?;
    fs::create_dir_all(repo.join("node_modules/pkg"))?;
    let outside = tmp.path().join("outside-secret.md");
    fs::write(&outside, "# Secret")?;
    symlink(&outside, repo.join("escape.md"))?;

    fs::write(repo.join(".gitignore"), "ignored.md\nignored.png\n")?;
    fs::write(repo.join("README.md"), "# Repo\nInitial\n")?;
    fs::write(repo.join("docs/hero.png"), b"\x89PNG\r\n\x1a\nhero-bytes")?;
    fs::write(repo.join("ignored.md"), "# Ignored\n")?;
    fs::write(repo.join("ignored.png"), b"\x89PNG\r\n\x1a\nignored")?;
    fs::write(repo.join("node_modules/pkg/dep.md"), "# Dep\n")?;

    let local = LocalNotes::open_with_local_directory(
        state_path.to_string_lossy().into_owned(),
        repo.to_string_lossy().into_owned(),
    )?;
    local.save_note("README.md".to_owned(), "# Repo\nLocal edit\n".to_owned())?;
    assert!(blob_files_in(&state_dir).is_empty());

    // Promote in place to a synced workspace
    local.create_group("Repo Sync".to_owned(), "Pablo".to_owned(), true)?;
    let group_id = local.group_id()?.expect("promoted workspace has group_id");
    assert_eq!(local.group_name()?.as_deref(), Some("Repo Sync"));

    // Reconcile after promotion ingests non-ignored assets while keeping ignored & symlinks out
    local.reconcile_folder()?;
    assert!(!blob_files_in(&state_dir).is_empty());

    let mut note_paths: Vec<String> = local.notes()?.into_iter().map(|n| n.path).collect();
    note_paths.sort();
    assert_eq!(note_paths, vec!["README.md"]);
    assert_eq!(local.notes()?[0].markdown, "# Repo\nLocal edit\n");

    let asset_paths: Vec<String> = local.list_assets()?.into_iter().map(|a| a.path).collect();
    assert!(asset_paths.contains(&"docs/hero.png".to_owned()));
    assert!(!asset_paths.contains(&"ignored.png".to_owned()));

    // Full reopen via open_with_folder preserves apply-ignore-rules and group identity
    drop(local);
    let reopened = LocalNotes::open_with_folder(
        state_path.to_string_lossy().into_owned(),
        repo.to_string_lossy().into_owned(),
    )?;
    assert_eq!(reopened.group_id()?, Some(group_id));
    let reopened_notes: Vec<String> = reopened.notes()?.into_iter().map(|n| n.path).collect();
    assert_eq!(reopened_notes, vec!["README.md"]);

    Ok(())
}

#[tokio::test]
async fn promoted_local_directory_syncs_notes_and_attachments_to_second_client_and_excludes_ignored_and_symlinks()
-> Result<()> {
    use std::time::Duration;

    let tmp = tempdir()?;
    let alex_state = tmp.path().join("alex-state/workspace.sqlite");
    fs::create_dir_all(alex_state.parent().unwrap())?;
    let alex_repo = tmp.path().join("alex-repo");
    fs::create_dir_all(alex_repo.join("docs"))?;
    fs::create_dir_all(alex_repo.join("node_modules/pkg"))?;

    let outside_note = tmp.path().join("outside.md");
    fs::write(&outside_note, "# Outside Secret\n")?;
    symlink(&outside_note, alex_repo.join("escape.md"))?;

    let outside_asset = tmp.path().join("outside.png");
    fs::write(&outside_asset, b"\x89PNG\r\n\x1a\noutside-secret")?;
    symlink(&outside_asset, alex_repo.join("docs/escape.png"))?;

    fs::write(alex_repo.join(".gitignore"), "secret.md\nsecret.png\n")?;
    fs::write(alex_repo.join("README.md"), "# Local Repo\nInitial\n")?;
    fs::write(
        alex_repo.join("docs/hero.png"),
        b"\x89PNG\r\n\x1a\nreal-hero",
    )?;
    fs::write(alex_repo.join("secret.md"), "# Secret\n")?;
    fs::write(alex_repo.join("secret.png"), b"\x89PNG\r\n\x1a\nsecret")?;
    fs::write(alex_repo.join("node_modules/pkg/dep.md"), "# Dep\n")?;

    // Start as unlinked local directory and make a pending local edit before promotion
    let alex = LocalNotes::open_with_local_directory(
        alex_state.to_string_lossy().into_owned(),
        alex_repo.to_string_lossy().into_owned(),
    )?;
    alex.save_note(
        "README.md".into(),
        "# Local Repo\nEdited locally before sync\n".into(),
    )?;

    // Simulate interrupted promotion (create_group runs, then process restarts before reconcile/sync)
    alex.create_group("Shared Repo".into(), "Alex".into(), true)?;
    let promoted_group_id = alex.group_id()?.expect("group id after create_group");
    drop(alex);

    // Retry / resume after restart: same state + root, idempotent reopen + reconcile
    let alex = LocalNotes::open_with_local_directory(
        alex_state.to_string_lossy().into_owned(),
        alex_repo.to_string_lossy().into_owned(),
    )?;
    assert_eq!(alex.group_id()?, Some(promoted_group_id));
    alex.start_sync().await?;

    let invite = alex.issue_invite("Casey".into())?;
    let casey_state = tmp.path().join("casey-state/workspace.sqlite");
    fs::create_dir_all(casey_state.parent().unwrap())?;
    let casey_folder = tmp.path().join("casey-notes");
    let casey = LocalNotes::open_with_folder(
        casey_state.to_string_lossy().into_owned(),
        casey_folder.to_string_lossy().into_owned(),
    )?;
    casey.enroll(invite, true).await?;
    casey.start_sync().await?;

    let deadline = tokio::time::Instant::now() + Duration::from_secs(10);
    loop {
        let has_note = casey.notes()?.iter().any(|n| {
            n.path == "README.md" && n.markdown == "# Local Repo\nEdited locally before sync\n"
        });
        let has_asset = casey.local_asset_path("docs/hero.png".into())?.is_some();
        if has_note && has_asset {
            break;
        }
        assert!(
            tokio::time::Instant::now() < deadline,
            "timed out waiting for promoted note + attachment on second client"
        );
        tokio::time::sleep(Duration::from_millis(50)).await;
    }

    // Verify exact attachment content arrived on second client
    let casey_hero = casey
        .local_asset_path("docs/hero.png".into())?
        .expect("hero.png on Casey");
    assert_eq!(fs::read(casey_hero)?, b"\x89PNG\r\n\x1a\nreal-hero");

    // Verify ignored notes, ignored assets, node_modules, and out-of-root symlinks stay ABSENT
    let casey_notes: Vec<String> = casey.notes()?.into_iter().map(|n| n.path).collect();
    assert_eq!(casey_notes, vec!["README.md"]);
    let casey_assets: Vec<String> = casey.list_assets()?.into_iter().map(|a| a.path).collect();
    assert_eq!(casey_assets, vec!["docs/hero.png"]);

    Ok(())
}
