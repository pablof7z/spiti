use std::{
    env, fs,
    io::{Read, Write, read_to_string},
    os::unix::fs::{DirBuilderExt, OpenOptionsExt},
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use notes_kind2::{control_socket::ControlSocketServer, workspace_peer::FolderWorkspace};
use notes_peer::{LocalNotes, group::GroupInvite};
use tokio::time::interval;

const USAGE: &str = "Usage:
  notes-kind2 join STATE
  notes-kind2 invite STATE OUTPUT [DISPLAY_NAME]
  notes-kind2 serve STATE MARKDOWN [--control-socket SOCKET]
  notes-kind2 sync-once STATE MARKDOWN

Pass the invite link or token to join on standard input.";

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<()> {
    let args: Vec<_> = env::args().skip(1).collect();
    match args.as_slice() {
        [command, state] if command == "join" => {
            let input = read_to_string(std::io::stdin().lock().take(4096))?;
            let invite = input.trim();
            let token = invite
                .split_once("#peer.")
                .map_or(invite, |(_, token)| token);
            GroupInvite::decode(token)?;
            fs::DirBuilder::new()
                .mode(0o700)
                .recursive(true)
                .create(state)?;
            open(state)?.enroll(token.to_owned(), false).await?;
            Ok(())
        }
        [command, state, output, name @ ..] if command == "invite" && name.len() <= 1 => {
            let peer = open(state)?;
            let mut file = fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600)
                .open(output)?;
            let token = if let Some(name) = name.first() {
                peer.issue_invite(name.clone())?
            } else {
                peer.issue_folder_invite()?
            };
            file.write_all(token.as_bytes())?;
            file.sync_all()?;
            Ok(())
        }
        [command, state, notes, rest @ ..]
            if command == "serve" || command == "sync" || command == "sync-once" =>
        {
            let control_socket: Option<PathBuf> = match rest {
                [] => None,
                [flag, socket] if flag == "--control-socket" && command != "sync-once" => {
                    Some(PathBuf::from(socket))
                }
                _ => bail!("{USAGE}"),
            };

            let root = Path::new(notes);
            let state = Path::new(state);
            ensure!(state.is_dir(), "join a group before serving");
            let folder = Arc::new(FolderWorkspace::open(&state.join("workspace.sqlite"), root)?);
            let peer = Arc::new(folder.peer()?);
            ensure!(peer.group_name()?.is_some(), "join a group before serving");

            if command == "sync-once" {
                folder.reconcile_files()?;
                peer.synchronize().await?;
                folder.reconcile_files()?;
                peer.pause().await;
                return Ok(());
            }

            let _control_task = if let Some(socket_path) = control_socket {
                let server =
                    ControlSocketServer::bind(&socket_path, folder.clone(), peer.clone())?;
                let _ = peer.start_presence().await;
                Some(tokio::spawn(async move {
                    if let Err(err) = server.run().await {
                        eprintln!("Control socket stopped: {err:#}");
                    }
                }))
            } else {
                None
            };

            let mut poll = interval(Duration::from_secs(2));
            let shutdown = tokio::signal::ctrl_c();
            tokio::pin!(shutdown);
            let mut last_error = None;
            loop {
                tokio::select! {
                    _ = poll.tick() => {}
                    result = &mut shutdown => {
                        peer.pause().await;
                        return result.context("listen for shutdown");
                    }
                }
                if let Err(error) = folder.reconcile_files() {
                    eprintln!("Folder reconciliation deferred: {error:#}");
                }
                let sync = tokio::select! {
                    sync = peer.synchronize() => sync,
                    result = &mut shutdown => {
                        drop(peer);
                        return result.context("listen for shutdown");
                    }
                };
                let error = sync.err().map(|error| error.to_string());
                if error != last_error
                    && let Some(error) = &error
                {
                    eprintln!("Sync deferred: {error}");
                }
                last_error = error;
            }
        }
        _ => bail!("{USAGE}"),
    }
}

fn open(state: &str) -> Result<LocalNotes> {
    Ok(LocalNotes::open(
        Path::new(state)
            .join("workspace.sqlite")
            .to_string_lossy()
            .into_owned(),
    )?)
}
