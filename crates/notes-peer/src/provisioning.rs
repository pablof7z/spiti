use std::net::{Ipv4Addr, SocketAddrV4};

use anyhow::{Result, ensure};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use iroh::EndpointAddr;
use serde::{Deserialize, Serialize};

use crate::{membership::WorkspaceIdentity, transport::PeerNetwork};

const MAX_TOKEN_LENGTH: usize = 2048;

#[derive(Clone, Deserialize, Eq, PartialEq, Serialize)]
pub struct Provisioning {
    pub workspace: WorkspaceIdentity,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub loopback_port: Option<u16>,
}

impl Provisioning {
    pub fn network(&self) -> PeerNetwork {
        if self.loopback_port.is_some() {
            PeerNetwork::Loopback
        } else if let Some(relay) = &self.workspace.relay {
            PeerNetwork::Relay(relay.clone())
        } else {
            PeerNetwork::Public
        }
    }

    pub fn kind2_addr(&self) -> Result<EndpointAddr> {
        let address = EndpointAddr::new(self.workspace.kind2);
        match self.loopback_port {
            Some(port) if port != 0 => {
                Ok(address.with_ip_addr(SocketAddrV4::new(Ipv4Addr::LOCALHOST, port).into()))
            }
            None => self
                .network()
                .route(self.workspace.kind2)
                .ok_or_else(|| anyhow::anyhow!("missing Kind2 route")),
            _ => anyhow::bail!("invalid loopback port"),
        }
    }
}

#[derive(Deserialize, Serialize)]
struct Envelope {
    #[serde(flatten)]
    destination: Provisioning,
    invite: String,
}

pub fn encode_invite(destination: Provisioning, proof: &[u8]) -> Result<String> {
    let envelope = Envelope {
        destination,
        invite: URL_SAFE_NO_PAD.encode(proof),
    };
    let token = URL_SAFE_NO_PAD.encode(serde_json::to_vec(&envelope)?);
    ensure!(
        token.len() <= MAX_TOKEN_LENGTH,
        "invite link exceeds maximum size"
    );
    Ok(token)
}

pub fn decode_invite(token: &str) -> Result<(Provisioning, Vec<u8>)> {
    ensure!(
        token.len() <= MAX_TOKEN_LENGTH,
        "invite link exceeds maximum size"
    );
    let envelope: Envelope = serde_json::from_slice(&URL_SAFE_NO_PAD.decode(token)?)?;
    let invite = URL_SAFE_NO_PAD.decode(envelope.invite)?;
    ensure!(!invite.is_empty(), "missing signed invite");
    Ok((envelope.destination, invite))
}
