use std::{
    env,
    fs::{self, File},
    io::{Write, stdout},
    os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt},
    path::PathBuf,
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use notes_peer::{LocalNotes, group::label};
use tokio::{
    signal::unix::{SignalKind, signal},
    time::timeout,
};

const USAGE: &str = "Usage:
  spiti group create GROUP --display-name CREATOR
  spiti group invite GROUP --name RECIPIENT
  spiti group serve GROUP

Create prints the group ID. Invite prints a private Spiti+ join link.
Run serve to keep the group reachable while recipients join.
Set SPITI_STATE_DIR to use a different local state directory.";

#[tokio::main(flavor = "current_thread")]
async fn main() {
    if let Err(error) = run().await {
        eprintln!("spiti: {error:#}");
        std::process::exit(1);
    }
}

async fn run() -> Result<()> {
    let args = env::args_os()
        .skip(1)
        .map(|arg| arg.into_string().ok().context("arguments must be UTF-8"))
        .collect::<Result<Vec<_>>>()?;
    let help = |arg: &String| matches!(arg.as_str(), "--help" | "-h");
    let show_help = match args.as_slice() {
        [] => true,
        [arg] => help(arg),
        [group, arg] => group == "group" && help(arg),
        [group, action, arg] => {
            group == "group"
                && matches!(action.as_str(), "create" | "invite" | "serve")
                && help(arg)
        }
        _ => false,
    };
    if show_help {
        println!("{USAGE}");
        return Ok(());
    }

    match args.as_slice() {
        [group, action, name, flag, creator]
            if group == "group" && action == "create" && flag == "--display-name" =>
        {
            let name = label(name).context("check the group name")?;
            let creator = label(creator).context("check the creator display name")?;
            let (peer, _lock) = open_group(name, true)?;
            if peer.group_id()?.is_none() {
                peer.create_group(name.to_owned(), creator.to_owned(), false)
                    .with_context(|| format!("could not create group {name:?}"))?;
            }
            let id = peer.group_id()?.context("group ID was not recorded")?;
            writeln!(stdout().lock(), "{id}")?;
        }
        [group, action, name, flag, recipient]
            if group == "group" && action == "invite" && flag == "--name" =>
        {
            let name = label(name).context("check the group name")?;
            let recipient = label(recipient).context("check the recipient name")?;
            let (peer, _lock) = open_group(name, false)?;
            let token = peer
                .issue_named_invite_once(recipient)
                .with_context(|| format!("could not invite to group {name:?}"))?;
            writeln!(stdout().lock(), "https://notes.f7z.io/invite#peer.{token}")?;
        }
        [group, action, name] if group == "group" && action == "serve" => {
            let name = label(name).context("check the group name")?;
            let (peer, _lock) = open_group(name, false)?;
            serve(&peer, name).await?;
        }
        _ => bail!("{USAGE}"),
    }
    Ok(())
}

fn open_group(name: &str, create: bool) -> Result<(LocalNotes, File)> {
    let directory = state_dir()?.join(blake3::hash(name.as_bytes()).to_hex().as_str());
    let database = directory.join("workspace.sqlite");
    if create {
        fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(&directory)
            .with_context(|| format!("could not create storage for group {name:?}"))?;
    } else {
        ensure!(
            database.is_file(),
            "group {name:?} does not exist; run spiti group create"
        );
    }

    let metadata = fs::symlink_metadata(&directory)?;
    ensure!(
        metadata.is_dir() && metadata.permissions().mode() & 0o077 == 0,
        "group storage must be a private directory: {}",
        directory.display()
    );
    let lock = fs::OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .open(directory.join("workspace.lock"))?;
    match lock.try_lock() {
        Ok(()) => {}
        Err(std::fs::TryLockError::WouldBlock) => {
            bail!(
                "group {name:?} is in use; stop its host or wait for the other command to finish"
            );
        }
        Err(std::fs::TryLockError::Error(error)) => {
            return Err(error).context("lock group storage");
        }
    }

    let path = database
        .to_str()
        .context("the group storage path must be UTF-8")?;
    let peer = LocalNotes::open(path.to_owned())?;
    if !create {
        ensure!(
            peer.group_id()?.is_some(),
            "group {name:?} was not created; run spiti group create"
        );
    }
    Ok((peer, lock))
}

fn state_dir() -> Result<PathBuf> {
    if let Some(path) = env::var_os("SPITI_STATE_DIR") {
        ensure!(!path.is_empty(), "SPITI_STATE_DIR is empty");
        return Ok(path.into());
    }
    let home = PathBuf::from(env::var_os("HOME").context("set HOME or SPITI_STATE_DIR")?);
    Ok(if cfg!(target_os = "macos") {
        home.join("Library/Application Support/Spiti CLI")
    } else {
        home.join(".local/share/spiti")
    })
}

async fn serve(peer: &LocalNotes, name: &str) -> Result<()> {
    let mut interrupt = signal(SignalKind::interrupt())?;
    let mut terminate = signal(SignalKind::terminate())?;
    let shutdown = async {
        tokio::select! {
            _ = interrupt.recv() => {}
            _ = terminate.recv() => {}
        }
    };
    tokio::pin!(shutdown);
    tokio::select! {
        result = timeout(Duration::from_secs(30), peer.wait_for_relay()) => {
            result.context("relay connection timed out; check the network and retry")??;
            eprintln!("Relay connected. Serving {name:?}.");
            shutdown.await;
        }
        _ = &mut shutdown => {}
    }
    peer.pause().await;
    Ok(())
}
