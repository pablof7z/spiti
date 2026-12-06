use std::{
    collections::BTreeSet,
    env, fs,
    io::Write,
    net::{Ipv4Addr, SocketAddr},
    os::unix::fs::DirBuilderExt,
    path::{Path, PathBuf},
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use anyhow::{Context, Result, bail, ensure};
use iroh::{Endpoint, EndpointId, RelayMode, SecretKey, endpoint::presets};
use loro_protocol::Permission;
use notes_kind2::{operator::WorkspaceAuthority, workspace_peer::Kind2Workspace};
use notes_peer::{
    checkpoint::RoomStore,
    membership::{
        Environment, MEMBERSHIP_ROOM, VerifiedRoster, WorkspaceIdentity, set_roster_proof,
    },
    session::receive_room_with,
    transport::ALPN,
};
use tokio::time::timeout;
use uuid::Uuid;

const USAGE: &str = "Usage:
  notes-kind2 bootstrap STATE
  notes-kind2 invite STATE DISPLAY_NAME OUTPUT
  notes-kind2 revoke STATE ENDPOINT
  notes-kind2 serve-local STATE MARKDOWN PORT TRUSTED_FIXTURE_ENDPOINT...";

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<()> {
    let args: Vec<_> = env::args().skip(1).collect();
    match args.as_slice() {
        [command, state] if command == "bootstrap" => bootstrap(Path::new(state)),
        [command, state, name, output] if command == "invite" => {
            let (_, endpoint, mut authority) = open_authority(Path::new(state))?;
            let invite = authority.issue(&endpoint, name.clone(), now()?)?;
            write_new(Path::new(output), &invite)
        }
        [command, state, endpoint] if command == "revoke" => {
            let (_, _, mut authority) = open_authority(Path::new(state))?;
            authority.revoke(endpoint.parse()?, now()?)?;
            Ok(())
        }
        [command, state, notes, port, fixture_endpoints @ ..] if command == "serve-local" => {
            let fixtures = fixture_endpoints
                .iter()
                .map(|id| id.parse())
                .collect::<Result<BTreeSet<EndpointId>, _>>()?;
            ensure!(
                !fixtures.is_empty(),
                "at least one trusted fixture endpoint is required"
            );
            serve(Path::new(state), Path::new(notes), port.parse()?, fixtures).await
        }
        _ => bail!("{USAGE}"),
    }
}

fn bootstrap(state: &Path) -> Result<()> {
    fs::DirBuilder::new().mode(0o700).create(state)?;
    let endpoint = SecretKey::generate();
    let authority = SecretKey::generate();
    let identity = WorkspaceIdentity {
        id: Uuid::new_v4(),
        environment: Environment::Staging,
        kind2: endpoint.public(),
        authority: authority.public(),
        relay: "https://relay.example.invalid".parse()?,
    };
    write_new(&state.join("endpoint.key"), &endpoint.to_bytes())?;
    write_new(&state.join("authority.key"), &authority.to_bytes())?;
    write_new(
        &state.join("workspace.json"),
        &serde_json::to_vec_pretty(&identity)?,
    )?;
    WorkspaceAuthority::open(&state.join("authority.sqlite"), identity, authority)?
        .bootstrap(now()?)?;
    Ok(())
}

fn open_authority(state: &Path) -> Result<(WorkspaceIdentity, SecretKey, WorkspaceAuthority)> {
    let identity: WorkspaceIdentity =
        serde_json::from_slice(&fs::read(state.join("workspace.json"))?)?;
    let endpoint = read_key(state.join("endpoint.key"))?;
    ensure!(
        endpoint.public() == identity.kind2,
        "wrong workspace endpoint key"
    );
    let authority = WorkspaceAuthority::open(
        &state.join("authority.sqlite"),
        identity.clone(),
        read_key(state.join("authority.key"))?,
    )?;
    Ok((identity, endpoint, authority))
}

async fn serve(
    state: &Path,
    notes: &Path,
    port: u16,
    fixtures: BTreeSet<EndpointId>,
) -> Result<()> {
    let (identity, secret, mut authority) = open_authority(state)?;
    let mut store = Kind2Workspace::open(&state.join("workspace.sqlite"), notes)?;
    let endpoint = Endpoint::builder(presets::Minimal)
        .clear_ip_transports()
        .bind_addr((Ipv4Addr::LOCALHOST, port))?
        .relay_mode(RelayMode::Disabled)
        .alpns(vec![ALPN.to_vec()])
        .secret_key(secret)
        .bind()
        .await?;
    let address = endpoint.addr();
    let bound = address
        .ip_addrs()
        .find(|address| matches!(address, SocketAddr::V4(_)))
        .context("missing loopback address")?;
    println!("{bound}");
    let shutdown = tokio::signal::ctrl_c();
    tokio::pin!(shutdown);
    loop {
        let Some(incoming) = (tokio::select! {
            incoming = endpoint.accept() => incoming,
            _ = &mut shutdown => break,
        }) else {
            break;
        };
        let Ok(Ok(connection)) = timeout(Duration::from_secs(5), incoming).await else {
            continue;
        };
        let remote = connection.remote_id();
        if !fixtures.contains(&remote) {
            connection.close(0u32.into(), b"trusted local fixture required");
            continue;
        }
        loop {
            let result = tokio::select! {
                result = receive_room_with(&connection, &mut store, |store, room, auth| {
                    let timestamp = now()?;
                    if room == MEMBERSHIP_ROOM {
                        let proof = if auth.is_empty() {
                            authority.refresh(remote, timestamp)?
                        } else {
                            authority.redeem(auth, remote, timestamp)?
                        };
                        let checkpoint = store.load_room(room)?;
                        set_roster_proof(&checkpoint.document, &proof)?;
                        store.persist_room(room, &checkpoint)?;
                        return Ok(Some(Permission::Read));
                    }
                    let proof = authority.refresh(remote, timestamp)?;
                    let current = VerifiedRoster::verify(&proof, &identity, timestamp, 1)?;
                    let roster = VerifiedRoster::verify(auth, &identity, timestamp, current.sequence())?;
                    Ok((roster.grant(remote, timestamp).is_some() && store.serves(room)?)
                       .then_some(Permission::Write))
                }) => result,
                _ = &mut shutdown => {
                    endpoint.close().await;
                    return Ok(());
                },
            };
            if result.is_err() {
                connection.close(0u32.into(), b"room session ended");
                break;
            }
        }
    }
    endpoint.close().await;
    Ok(())
}

fn read_key(path: PathBuf) -> Result<SecretKey> {
    let bytes = fs::read(path)?;
    let bytes = bytes
        .try_into()
        .map_err(|_| anyhow::anyhow!("invalid key length"))?;
    Ok(SecretKey::from_bytes(&bytes))
}

fn write_new(path: &Path, contents: &[u8]) -> Result<()> {
    use std::os::unix::fs::OpenOptionsExt;
    let mut file = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(path)?;
    file.write_all(contents)?;
    file.sync_all()?;
    Ok(())
}

fn now() -> Result<u64> {
    Ok(SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs())
}
