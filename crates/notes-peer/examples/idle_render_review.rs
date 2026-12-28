use std::{future, path::PathBuf, time::Duration};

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
    notes.create_group("Idle render review".into(), "Alex".into(), true)?;
    notes.save_note(
        "README.md".into(),
        "# Household Home\n\n[Linked note](3.md)\n".into(),
    )?;
    notes.save_note(
        "3.md".into(),
        "# Linked note\n\nOpens directly from README.\n".into(),
    )?;
    notes.save_note(
        "contacts/maria-garcia.md".into(),
        "---\ntype: contact\n---\n# Maria Garcia\n".into(),
    )?;
    notes.start_presence().await?;
    let invite = notes.issue_invite("Casey".into())?;
    let pending_invite = dir.join("invite.tmp");
    let invite_url = notes_peer::workspace_url::format_spiti_url(
        notes_peer::workspace_url::FfiSpitiUrl::Capability {
            link: notes_peer::workspace_url::FfiSpitiCapabilityLink::GroupInvite { token: invite },
        },
    )
    .context("format invite URL")?;
    std::fs::write(&pending_invite, invite_url)?;
    std::fs::rename(pending_invite, dir.join("invite"))?;

    let edit = dir.join("edit");
    while !edit.try_exists()? {
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    notes.save_note(
        "3.md".into(),
        "# Linked note\n\nOpens directly from README.\n\nThe peer updated this note.\n".into(),
    )?;
    future::pending().await
}
