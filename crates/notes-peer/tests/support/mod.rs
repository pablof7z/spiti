use std::{
    collections::BTreeMap,
    time::{SystemTime, UNIX_EPOCH},
};

use anyhow::Result;
use iroh::{Endpoint, RelayMode, SecretKey, endpoint::presets};
use notes_peer::{
    membership::{DeviceGrant, Environment, Person, Roster, VerifiedRoster, WorkspaceIdentity},
    transport::ALPN,
};
use uuid::Uuid;

pub async fn endpoint(key: SecretKey, relay: RelayMode) -> Result<Endpoint> {
    let mut builder = Endpoint::builder(presets::Minimal)
        .clear_ip_transports()
        .alpns(vec![ALPN.to_vec()])
        .secret_key(key);
    if matches!(relay, RelayMode::Disabled) {
        builder = builder.bind_addr((std::net::Ipv4Addr::LOCALHOST, 0))?;
    } else {
        // The upstream fixture uses a temporary self-signed loopback relay.
        builder = builder.ca_tls_config(iroh_relay::tls::CaTlsConfig::insecure_skip_verify());
    }
    Ok(builder.relay_mode(relay).bind().await?)
}

pub fn roster(
    kind2: &SecretKey,
    phone: &SecretKey,
    relay: iroh::RelayUrl,
) -> Result<(WorkspaceIdentity, VerifiedRoster)> {
    let workspace = WorkspaceIdentity {
        id: Uuid::new_v4(),
        environment: Environment::Staging,
        kind2: kind2.public(),
        authority: kind2.public(),
        relay: Some(relay),
    };
    let now = SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs();
    let person = Uuid::new_v4();
    let roster = Roster {
        workspace: workspace.id,
        environment: workspace.environment,
        sequence: 1,
        issued_at: now,
        expires_at: now + 60,
        people: BTreeMap::from([(
            person,
            Person {
                display_name: "Synthetic household member".to_owned(),
                detail: None,
            },
        )]),
        devices: vec![
            DeviceGrant {
                endpoint: kind2.public(),
                person: None,
                can_invite: true,
            },
            DeviceGrant {
                endpoint: phone.public(),
                person: Some(person),
                can_invite: true,
            },
        ],
    };
    let signed = roster.sign(kind2)?;
    let verified = VerifiedRoster::verify(&signed, &workspace, now, 1)?;
    Ok((workspace, verified))
}
