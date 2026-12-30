use std::{path::PathBuf, time::Duration};

use anyhow::{Context, Result};
use notes_peer::LocalNotes;

#[tokio::main]
async fn main() -> Result<()> {
    let dir = PathBuf::from(
        std::env::args_os()
            .nth(1)
            .context("provide a fresh fixture directory")?,
    );
    std::fs::create_dir(&dir)?;
    let notes = LocalNotes::open(dir.join("notes.sqlite").to_string_lossy().into_owned())?;
    notes.create_group("Presence review".into(), "Alex".into(), true)?;
    notes.save_note(
        "home.md".into(),
        "Presence review\nPick up oranges and a loaf of bread.\n".into(),
    )?;
    let home_id = notes
        .notes()?
        .into_iter()
        .find(|n| n.path == "home.md")
        .map(|n| n.note_id)
        .context("missing home.md")?;
    notes.start_presence().await?;
    notes.set_open_note(
        Some(home_id),
        "Alex".into(),
        true,
        Some(11),
        Some(11),
    );
    let invite = notes.issue_invite("Casey".into())?;
    let invite_url = notes_peer::workspace_url::format_spiti_url(
        notes_peer::workspace_url::FfiSpitiUrl::Capability {
            link: notes_peer::workspace_url::FfiSpitiCapabilityLink::GroupInvite { token: invite },
        },
    )
    .context("format invite URL")?;
    std::fs::write(dir.join("invite"), invite_url)?;
    tokio::time::timeout(Duration::from_secs(180), async {
        while !dir.join("leave").exists() {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .context("UI review did not signal departure")?;
    notes.set_open_note(None, String::new(), false, None, None);
    tokio::time::sleep(Duration::from_secs(4)).await;
    notes.pause().await;
    Ok(())
}
