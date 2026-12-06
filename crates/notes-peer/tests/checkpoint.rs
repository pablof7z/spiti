use anyhow::Result;
use loro::{ExportMode, LoroDoc};
use notes_peer::checkpoint::CheckpointStore;
use tempfile::tempdir;

#[test]
fn restores_changes_waiting_on_an_earlier_update() -> Result<()> {
    let directory = tempdir()?;
    let path = directory.path().join("checkpoint.sqlite");
    let mut store = CheckpointStore::open(&path)?;
    let before = store.load("note")?;

    let sender = LoroDoc::new();
    let text = sender.get_text("content");
    text.insert(0, "Oat ")?;
    sender.commit();
    let first = sender.export(ExportMode::Snapshot)?;
    let first_version = sender.oplog_vv();
    text.insert(4, "milk")?;
    sender.commit();
    let second = sender.export(ExportMode::updates(&first_version))?;

    assert!(before.document.import(&second)?.pending.is_some());
    store.save("note", &before)?;
    drop(store);

    let store = CheckpointStore::open(&path)?;
    let after = store.load("note")?;
    assert!(after.document.export_pending_updates()?.is_some());
    after.document.import(&first)?;
    assert_eq!(after.document.get_text("content").to_string(), "Oat milk");
    assert!(after.document.export_pending_updates()?.is_none());
    Ok(())
}
