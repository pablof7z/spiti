//! Owns the loopback route for both disposable peers for the length of the run.
//! The real CLI daemon and Catalyst process use distinct invite identities.

use std::{io::Read, path::PathBuf};

use anyhow::{Context, Result};
use notes_peer::LocalNotes;

#[tokio::main]
async fn main() -> Result<()> {
    let directory = PathBuf::from(
        std::env::args_os()
            .nth(1)
            .context("pass a fixture directory")?,
    );
    std::fs::create_dir(&directory)?;
    let database = directory.join("workspace.sqlite");
    let founder = LocalNotes::open(database.to_string_lossy().into_owned())?;
    founder.create_group("Concurrent Test".into(), "Fixture host".into(), true)?;
    founder.start_sync().await?;
    println!("{}", founder.group_id()?.context("missing group ID")?);
    println!("{}", founder.issue_invite("CLI Agent".into())?);
    println!("{}", founder.issue_invite("Mac Editor".into())?);
    tokio::task::spawn_blocking(|| std::io::stdin().read_to_end(&mut Vec::new())).await??;
    founder.pause().await;
    Ok(())
}
