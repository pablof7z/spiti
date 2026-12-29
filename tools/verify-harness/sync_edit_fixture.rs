//! Seeds one disposable CLI group and adds its live loopback address to the
//! editor's invite. The daemon and Catalyst app exchange updates directly.

use std::{io::Read, net::SocketAddr, path::PathBuf};

use anyhow::{Context, Result, bail, ensure};
use notes_peer::{LocalNotes, group::GroupInvite};

fn main() -> Result<()> {
    let mut args = std::env::args().skip(1);
    let command = args.next().context("pass create or route")?;
    let argument = args
        .next()
        .context("pass a fixture directory or loopback address")?;
    match command.as_str() {
        "create" => create_group(PathBuf::from(argument)),
        "route" => route_invite(argument.parse()?),
        _ => bail!("expected create or route"),
    }
}

fn create_group(state: PathBuf) -> Result<()> {
    let groups = state.join("groups");
    std::fs::create_dir(&groups)?;
    let staging = state.join("fixture-bootstrap");
    std::fs::create_dir(&staging)?;
    let database = staging.join("workspace.sqlite");
    let cli = LocalNotes::open(database.to_string_lossy().into_owned())?;
    cli.create_group("Concurrent Test".into(), "CLI Agent".into(), true)?;
    let id = cli.group_id()?.context("missing group ID")?;
    let invite = cli.issue_invite("Mac Editor".into())?;
    drop(cli);
    std::fs::rename(&staging, groups.join(&id))?;
    println!("{id}");
    println!("{invite}");
    Ok(())
}

fn route_invite(address: SocketAddr) -> Result<()> {
    ensure!(
        address.ip().is_loopback() && address.port() != 0,
        "pass the daemon's loopback address"
    );
    let mut token = String::new();
    std::io::stdin().read_to_string(&mut token)?;
    let mut invite = GroupInvite::decode(token.trim())?;
    invite.loopback = Some(address);
    println!("{}", invite.encode()?);
    Ok(())
}
