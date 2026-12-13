use std::{net::Ipv4Addr, time::Duration};

use anyhow::{Result, anyhow};
use bytes::Bytes;
use futures_util::{SinkExt, StreamExt};
use iroh::{
    Endpoint, RelayMode, SecretKey,
    dns::{DnsResolver, FallbackMode},
    endpoint::{Builder, RecvStream, SendStream, presets},
};
use loro_protocol::{MAX_MESSAGE_SIZE, ProtocolMessage, decode, encode};
use tokio::time::timeout;
use tokio_util::codec::{FramedRead, FramedWrite, LengthDelimitedCodec};

pub const ALPN: &[u8] = b"household/notes/loro/1";
pub const PAIRING_ALPN: &[u8] = b"household/notes/pair/1";
const FRAME_TIMEOUT: Duration = Duration::from_secs(15);

#[derive(Clone)]
pub enum PeerNetwork {
    Loopback,
    Public,
}

impl PeerNetwork {
    pub async fn bind(&self, key: SecretKey, port: u16) -> Result<Endpoint> {
        self.bind_with_alpn(key, port, ALPN).await
    }

    pub async fn bind_with_alpn(&self, key: SecretKey, port: u16, alpn: &[u8]) -> Result<Endpoint> {
        let builder = match self {
            Self::Loopback => Endpoint::builder(presets::Minimal)
                .clear_ip_transports()
                .bind_addr((Ipv4Addr::LOCALHOST, port))?
                .relay_mode(RelayMode::Disabled),
            Self::Public => public_endpoint_builder(),
        };
        Ok(builder
            .secret_key(key)
            .alpns(vec![alpn.to_vec()])
            .bind()
            .await?)
    }
}

pub(crate) fn public_endpoint_builder() -> Builder {
    // A silent system resolver can exhaust Iroh's lookup deadline before its
    // default deferred fallback gets a chance to answer.
    Endpoint::builder(presets::N0).dns_resolver(
        DnsResolver::builder()
            .with_system_defaults()
            .with_fallback_mode(FallbackMode::Eager)
            .build(),
    )
}

/// One ordered Iroh stream, carrying upstream Loro Protocol messages.
pub struct PeerStream {
    reader: FramedRead<RecvStream, LengthDelimitedCodec>,
    writer: FramedWrite<SendStream, LengthDelimitedCodec>,
}

impl PeerStream {
    pub fn new(send: SendStream, recv: RecvStream) -> Self {
        let codec = LengthDelimitedCodec::builder()
            .max_frame_length(MAX_MESSAGE_SIZE)
            .new_codec();
        Self {
            reader: FramedRead::new(recv, codec.clone()),
            writer: FramedWrite::new(send, codec),
        }
    }

    pub async fn send(&mut self, message: &ProtocolMessage) -> Result<()> {
        let payload = encode(message).map_err(|error| anyhow!(error))?;
        timeout(FRAME_TIMEOUT, self.writer.send(Bytes::from(payload))).await??;
        Ok(())
    }

    pub(crate) fn finish(&mut self) -> Result<()> {
        self.writer.get_mut().finish()?;
        Ok(())
    }

    pub async fn receive(&mut self) -> Result<Option<ProtocolMessage>> {
        let Some(payload) = timeout(FRAME_TIMEOUT, self.reader.next()).await? else {
            return Ok(None);
        };
        let message = decode(&payload?).map_err(|error| anyhow!(error))?;
        Ok(Some(message))
    }
}
