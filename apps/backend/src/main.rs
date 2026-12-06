use std::{
    collections::BTreeSet,
    env, fs,
    io::Write,
    os::unix::fs::DirBuilderExt,
    path::{Path, PathBuf},
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use anyhow::{Context, Result, bail, ensure};
use iroh::{Endpoint, EndpointAddr, EndpointId, RelayUrl, SecretKey};
use loro_protocol::Permission;
use notes_kind2::{operator::WorkspaceAuthority, workspace_peer::Kind2Workspace};
use notes_peer::{
    LocalNotes,
    checkpoint::RoomStore,
    membership::{
        Environment, MEMBERSHIP_ROOM, VerifiedRoster, WorkspaceIdentity, roster_proof,
        set_roster_proof,
    },
    provisioning::{Provisioning, decode_invite, encode_invite},
    session::{exchange_room, receive_room_with, request_membership},
    transport::{ALPN, PeerNetwork},
    workspace::{CATALOG_ROOM, Catalog},
};
use tokio::time::{interval, timeout};
use uuid::Uuid;

const USAGE: &str = "Usage:
  notes-kind2 bootstrap STATE [RELAY]
  notes-kind2 invite STATE DISPLAY_NAME OUTPUT [LOCAL_PORT]
  notes-kind2 fixture-id PHONE_DATABASE
  notes-kind2 peer-id STATE
  notes-kind2 revoke STATE ENDPOINT
  notes-kind2 serve STATE MARKDOWN
  notes-kind2 serve-local STATE MARKDOWN PORT TRUSTED_FIXTURE_ENDPOINT...
  notes-kind2 join STATE INVITE_OR_FILE
  notes-kind2 sync STATE MARKDOWN
  notes-kind2 sync-once STATE MARKDOWN";

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<()> {
    let args: Vec<_> = env::args().skip(1).collect();
    match args.as_slice() {
        [command, state, rest @ ..] if command == "bootstrap" && rest.len() <= 1 => {
            let relay = rest
                .first()
                .map(|url| url.parse::<RelayUrl>())
                .transpose()?;
            bootstrap(Path::new(state), relay)
        }
        [command, state, name, output, rest @ ..] if command == "invite" && rest.len() <= 1 => {
            let (workspace, endpoint, mut authority) = open_authority(Path::new(state))?;
            let loopback_port = rest.first().map(|port| port.parse::<u16>()).transpose()?;
            ensure!(loopback_port != Some(0), "invalid local port");
            let proof = authority.issue(&endpoint, name.clone(), now()?)?;
            let invite = encode_invite(
                Provisioning {
                    workspace,
                    loopback_port,
                },
                &proof,
            )?;
            write_new(Path::new(output), invite.as_bytes())
        }
        [command, path] if command == "fixture-id" => {
            println!("{}", LocalNotes::open(path.clone())?.endpoint_id());
            Ok(())
        }
        [command, state] if command == "peer-id" => {
            let secret = ensure_peer_key(Path::new(state))?;
            println!("{}", secret.public());
            Ok(())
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
            serve(
                Path::new(state),
                Path::new(notes),
                Some((port.parse()?, fixtures)),
            )
            .await
        }
        [command, state, notes] if command == "serve" => {
            serve(Path::new(state), Path::new(notes), None).await
        }
        [command, state, invite_input] if command == "join" => {
            join_folder_peer(Path::new(state), invite_input).await
        }
        [command, state, notes] if command == "sync" => {
            sync_folder_peer(Path::new(state), Path::new(notes), false).await
        }
        [command, state, notes] if command == "sync-once" => {
            sync_folder_peer(Path::new(state), Path::new(notes), true).await
        }
        _ => bail!("{USAGE}"),
    }
}

fn bootstrap(state: &Path, relay: Option<RelayUrl>) -> Result<()> {
    fs::DirBuilder::new().mode(0o700).create(state)?;
    let endpoint = SecretKey::generate();
    let authority = SecretKey::generate();
    let identity = WorkspaceIdentity {
        id: Uuid::new_v4(),
        environment: Environment::Staging,
        kind2: endpoint.public(),
        authority: authority.public(),
        relay,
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
    local_fixture: Option<(u16, BTreeSet<EndpointId>)>,
) -> Result<()> {
    fs::create_dir_all(notes)?;
    let (identity, secret, mut authority) = open_authority(state)?;
    let mut store = Kind2Workspace::open(&state.join("workspace.sqlite"), notes)?;
    reconcile(&mut store, &mut authority);
    let endpoint = if let Some((port, _)) = &local_fixture {
        let endpoint = PeerNetwork::Loopback.bind(secret, *port).await?;
        let address = endpoint.addr();
        let bound = address
            .ip_addrs()
            .find(|address| address.ip().is_loopback())
            .context("missing loopback address")?;
        println!("{bound}");
        endpoint
    } else {
        let network = identity
            .relay
            .as_ref()
            .map_or(PeerNetwork::Public, |url| PeerNetwork::Relay(url.clone()));
        let endpoint = network.bind(secret, 0).await?;
        let _ = timeout(Duration::from_secs(5), endpoint.online()).await;
        eprintln!("Kind2 peer listening as {}", endpoint.id());
        endpoint
    };
    let mut maintenance = interval(Duration::from_secs(2));
    let shutdown = tokio::signal::ctrl_c();
    tokio::pin!(shutdown);
    loop {
        let Some(incoming) = (tokio::select! {
            incoming = endpoint.accept() => incoming,
            _ = maintenance.tick() => {
                reconcile(&mut store, &mut authority);
                continue;
            },
            _ = &mut shutdown => break,
        }) else {
            break;
        };
        let Ok(Ok(connection)) = timeout(Duration::from_secs(10), incoming).await else {
            continue;
        };
        let remote = connection.remote_id();
        if local_fixture
            .as_ref()
            .is_some_and(|(_, fixtures)| !fixtures.contains(&remote))
        {
            connection.close(0u32.into(), b"trusted local fixture required");
            continue;
        }
        loop {
            let result = tokio::select! {
                result = receive_room_with(&connection, &mut store, |store, room, auth| {
                    let timestamp = now()?;
                    if room == MEMBERSHIP_ROOM {
                        reconcile(&mut *store, &mut authority);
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

// MARK: - Desktop / Mac Markdown Folder Peer

fn ensure_peer_key(state: &Path) -> Result<SecretKey> {
    if !state.exists() {
        fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(state)?;
    }
    let key_path = state.join("endpoint.key");
    if key_path.exists() {
        return read_key(key_path);
    }
    let secret = SecretKey::generate();
    write_new(&key_path, &secret.to_bytes())?;
    Ok(secret)
}

fn extract_invite_token(input: &str) -> Result<String> {
    let raw = if Path::new(input).is_file() {
        fs::read_to_string(input)?
    } else {
        input.to_owned()
    };
    let trimmed = raw.trim();
    if let Some((_, fragment)) = trimmed.split_once("#peer.") {
        return Ok(fragment.trim().to_owned());
    }
    if let Some(stripped) = trimmed.strip_prefix("peer.") {
        return Ok(stripped.trim().to_owned());
    }
    Ok(trimmed.to_owned())
}

async fn join_folder_peer(state: &Path, invite_input: &str) -> Result<()> {
    let token = extract_invite_token(invite_input)?;
    let (destination, invite) = decode_invite(&token)?;
    let secret = ensure_peer_key(state)?;
    let endpoint_id = secret.public();
    let scratch_notes = state.join(".join-empty");
    fs::create_dir_all(&scratch_notes)?;
    let mut store = Kind2Workspace::open(&state.join("workspace.sqlite"), &scratch_notes)?;

    let endpoint = destination.network().bind(secret, 0).await?;
    if destination.loopback_port.is_none() {
        let _ = timeout(Duration::from_secs(5), endpoint.online()).await;
    }
    let address = destination.kind2_addr()?;
    let connection = dial_peer(&endpoint, address).await?;
    request_membership(
        &connection,
        &destination.workspace,
        endpoint_id,
        &invite,
        &mut store,
    )
    .await?;
    drop(connection);
    endpoint.close().await;
    let _ = fs::remove_dir(&scratch_notes);

    write_overwrite(
        &state.join("provisioning.json"),
        &serde_json::to_vec_pretty(&destination)?,
    )?;
    eprintln!("Enrolled folder peer {endpoint_id}");
    Ok(())
}

async fn sync_folder_peer(state: &Path, notes: &Path, once: bool) -> Result<()> {
    fs::create_dir_all(notes)?;
    let destination: Provisioning =
        serde_json::from_slice(&fs::read(state.join("provisioning.json"))?)?;
    let secret = read_key(state.join("endpoint.key"))?;
    let own_id = secret.public();
    let mut store = Kind2Workspace::open(&state.join("workspace.sqlite"), notes)?;
    let endpoint = destination.network().bind(secret, 0).await?;
    if destination.loopback_port.is_none() {
        let _ = timeout(Duration::from_secs(5), endpoint.online()).await;
    }
    eprintln!("Folder peer {own_id} syncing {}", notes.display());

    if once {
        let result = sync_folder_cycle(&endpoint, own_id, &destination, &mut store).await;
        endpoint.close().await;
        return result;
    }

    let _ = sync_folder_cycle(&endpoint, own_id, &destination, &mut store).await;
    let mut ticker = interval(Duration::from_secs(2));
    let shutdown = tokio::signal::ctrl_c();
    tokio::pin!(shutdown);
    loop {
        tokio::select! {
            _ = ticker.tick() => {
                if let Err(error) = sync_folder_cycle(&endpoint, own_id, &destination, &mut store).await {
                    eprintln!("Folder peer sync waiting: {error}");
                }
            }
            incoming = endpoint.accept() => {
                let Some(incoming) = incoming else { break };
                let Ok(Ok(connection)) = timeout(Duration::from_secs(10), incoming).await else {
                    continue;
                };
                let _ = serve_folder_peer_connection(&connection, own_id, &destination, &mut store).await;
                connection.close(0u32.into(), b"room session ended");
            }
            _ = &mut shutdown => break,
        }
    }
    endpoint.close().await;
    Ok(())
}

async fn sync_folder_cycle(
    endpoint: &Endpoint,
    own_id: EndpointId,
    destination: &Provisioning,
    store: &mut Kind2Workspace,
) -> Result<()> {
    if store.reconcile_files().is_err() {
        eprintln!("Local Markdown scan deferred");
    }
    let kind2_result = sync_with_kind2(endpoint, own_id, destination, store).await;
    if let Ok(roster) = load_verified_roster(store, destination)
        && roster.grant(own_id, now()?).is_some()
    {
        for peer in roster.endpoints() {
            if peer == destination.workspace.kind2 || peer == own_id {
                continue;
            }
            if let Some(address) = destination.network().route(peer)
                && let Ok(connection) = dial_peer(endpoint, address).await
            {
                let _ = exchange_all_rooms(&connection, &roster, store).await;
                connection.close(0u32.into(), b"sync complete");
            }
        }
    }
    kind2_result
}

async fn sync_with_kind2(
    endpoint: &Endpoint,
    own_id: EndpointId,
    destination: &Provisioning,
    store: &mut Kind2Workspace,
) -> Result<()> {
    let address = destination.kind2_addr()?;
    let connection = dial_peer(endpoint, address).await?;
    let roster = request_membership(&connection, &destination.workspace, own_id, &[], store).await?;
    exchange_all_rooms(&connection, &roster, store).await?;
    connection.close(0u32.into(), b"sync complete");
    Ok(())
}

async fn exchange_all_rooms(
    connection: &iroh::endpoint::Connection,
    roster: &VerifiedRoster,
    store: &mut Kind2Workspace,
) -> Result<()> {
    exchange_room(connection, CATALOG_ROOM, roster, store).await?;
    let catalog = Catalog::load(&store.load_room(CATALOG_ROOM)?.document)?;
    for entry in catalog.entries() {
        exchange_room(
            connection,
            &format!("note/{}", entry.document),
            roster,
            store,
        )
        .await?;
    }
    Ok(())
}

async fn serve_folder_peer_connection(
    connection: &iroh::endpoint::Connection,
    own_id: EndpointId,
    destination: &Provisioning,
    store: &mut Kind2Workspace,
) -> Result<()> {
    let remote = connection.remote_id();
    let timestamp = now()?;
    let current = load_verified_roster(store, destination)?;
    ensure!(
        current.grant(own_id, timestamp).is_some() && current.grant(remote, timestamp).is_some(),
        "unapproved peer"
    );
    loop {
        let result = receive_room_with(connection, store, |store, room, auth| {
            let timestamp = now()?;
            let current = load_verified_roster(store, destination)?;
            let incoming =
                VerifiedRoster::verify(auth, &destination.workspace, timestamp, current.sequence())?;
            if incoming.sequence() > current.sequence() {
                let checkpoint = store.load_room(MEMBERSHIP_ROOM)?;
                set_roster_proof(&checkpoint.document, auth)?;
                store.persist_room(MEMBERSHIP_ROOM, &checkpoint)?;
            }
            let allowed = incoming.grant(own_id, timestamp).is_some()
                && incoming.grant(remote, timestamp).is_some()
                && store.serves(room)?;
            Ok(allowed.then_some(Permission::Write))
        })
        .await;
        if result.is_err() {
            break;
        }
    }
    Ok(())
}

fn load_verified_roster(
    store: &mut Kind2Workspace,
    destination: &Provisioning,
) -> Result<VerifiedRoster> {
    let checkpoint = store.load_room(MEMBERSHIP_ROOM)?;
    let proof = roster_proof(&checkpoint.document)?.context("missing signed roster")?;
    VerifiedRoster::verify(&proof, &destination.workspace, now()?, 1)
}

async fn dial_peer(endpoint: &Endpoint, address: EndpointAddr) -> Result<iroh::endpoint::Connection> {
    Ok(timeout(Duration::from_secs(12), endpoint.connect(address, ALPN)).await??)
}

fn reconcile(store: &mut Kind2Workspace, authority: &mut WorkspaceAuthority) {
    if store.reconcile_files().is_err() {
        eprintln!("Markdown scan deferred");
    }
    let people = store.people_file().and_then(|contents| {
        if let Some(contents) = contents {
            authority.publish_people(&contents, now()?)?;
        }
        Ok(())
    });
    if people.is_err() {
        eprintln!("People metadata update deferred");
    }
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

fn write_overwrite(path: &Path, contents: &[u8]) -> Result<()> {
    use std::os::unix::fs::OpenOptionsExt;
    let mut file = fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(path)?;
    file.write_all(contents)?;
    file.sync_all()?;
    Ok(())
}

fn now() -> Result<u64> {
    Ok(SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs())
}
