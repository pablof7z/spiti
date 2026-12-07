use std::{net::Ipv4Addr, time::Duration};

use anyhow::{Result, anyhow};
use bytes::Bytes;
use futures_util::{SinkExt, StreamExt};
use iroh::{
    Endpoint, RelayMode, SecretKey,
    endpoint::{RecvStream, SendStream, presets},
};
use loro_protocol::{MAX_MESSAGE_SIZE, ProtocolMessage, decode, encode};
use tokio::time::timeout;
use tokio_util::codec::{FramedRead, FramedWrite, LengthDelimitedCodec};

pub const ALPN: &[u8] = b"household/notes/loro/1";
const FRAME_TIMEOUT: Duration = Duration::from_secs(15);

#[derive(Clone)]
pub enum PeerNetwork {
    Loopback,
    Public,
}

impl PeerNetwork {
    pub async fn bind(&self, key: SecretKey, port: u16) -> Result<Endpoint> {
        let builder = match self {
            Self::Loopback => Endpoint::builder(presets::Minimal)
                .clear_ip_transports()
                .bind_addr((Ipv4Addr::LOCALHOST, port))?
                .relay_mode(RelayMode::Disabled),
            Self::Public => Endpoint::builder(presets::N0),
        };
        Ok(builder
            .secret_key(key)
            .alpns(vec![ALPN.to_vec()])
            .bind()
            .await?)
    }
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
