use std::{net::Ipv4Addr, time::Duration};

use anyhow::{Result, anyhow, ensure};
use bytes::Bytes;
use futures_util::{SinkExt, StreamExt};
use iroh::{
    Endpoint, EndpointAddr, EndpointId, RelayMode, RelayUrl, SecretKey,
    endpoint::{RecvStream, SendStream, presets},
};
use loro_protocol::{MAX_MESSAGE_SIZE, ProtocolMessage, decode, encode};
use tokio::time::timeout;
use tokio_util::codec::{FramedRead, FramedWrite, LengthDelimitedCodec};

pub const ALPN: &[u8] = b"household/notes/loro/1";
const FRAME_TIMEOUT: Duration = Duration::from_secs(15);
const MAX_ROOM_ID_LENGTH: usize = 128;
const DOC_UPDATE_TAG: u8 = 0x03;

#[derive(Clone)]
pub enum PeerNetwork {
    Loopback,
    Public,
    Relay(RelayUrl),
}

impl PeerNetwork {
    pub async fn bind(&self, key: SecretKey, port: u16) -> Result<Endpoint> {
        let builder = match self {
            Self::Loopback => Endpoint::builder(presets::Minimal)
                .secret_key(key)
                .alpns(vec![ALPN.to_vec()])
                .clear_ip_transports()
                .bind_addr((Ipv4Addr::LOCALHOST, port))?
                .relay_mode(RelayMode::Disabled),
            Self::Public => Endpoint::builder(presets::N0)
                .secret_key(key)
                .alpns(vec![ALPN.to_vec()])
                .relay_mode(RelayMode::Default),
            Self::Relay(url) => Endpoint::builder(presets::Minimal)
                .secret_key(key)
                .alpns(vec![ALPN.to_vec()])
                .relay_mode(RelayMode::custom([url.clone()])),
        };
        Ok(builder.bind().await?)
    }

    pub fn route(&self, peer: EndpointId) -> Option<EndpointAddr> {
        match self {
            Self::Loopback => None,
            Self::Public => Some(EndpointAddr::new(peer)),
            Self::Relay(relay) => Some(EndpointAddr::new(peer).with_relay_url(relay.clone())),
        }
    }
}

/// Validates Loro Protocol v1 frame bounds before delegating to `loro_protocol::decode`,
/// rejecting oversized `DocUpdate` element counts that would otherwise cause unbounded
/// `Vec::with_capacity` allocations in `loro-protocol 0.3.0`.
pub fn decode_bounded(payload: &[u8]) -> Result<ProtocolMessage> {
    ensure!(
        payload.len() <= MAX_MESSAGE_SIZE,
        "protocol frame exceeds maximum size"
    );
    let mut offset = 0usize;
    // 4-byte CRDT magic
    ensure!(payload.len() >= 4, "frame truncated before CRDT magic");
    offset += 4;
    // var_bytes room_id
    let room_len = read_uleb128(payload, &mut offset)?;
    ensure!(
        room_len <= MAX_ROOM_ID_LENGTH as u64,
        "room ID exceeds maximum length"
    );
    let room_len = usize::try_from(room_len).map_err(|_| anyhow!("room ID length overflow"))?;
    offset = offset
        .checked_add(room_len)
        .filter(|&end| end < payload.len())
        .ok_or_else(|| anyhow!("frame truncated in room ID"))?;
    let tag = payload[offset];
    offset += 1;
    if tag == DOC_UPDATE_TAG {
        let count = read_uleb128(payload, &mut offset)?;
        let remaining = payload.len().saturating_sub(offset);
        // Each update takes at least 1 byte for its length prefix, plus the 8-byte batch ID trailer.
        ensure!(
            remaining >= 8 && count <= (remaining - 8) as u64,
            "DocUpdate count exceeds remaining frame bytes"
        );
    }
    decode(payload).map_err(|error| anyhow!(error))
}

fn read_uleb128(buf: &[u8], offset: &mut usize) -> Result<u64> {
    let mut result: u64 = 0;
    let mut shift: u32 = 0;
    loop {
        ensure!(*offset < buf.len(), "truncated uleb128");
        let byte = buf[*offset];
        *offset += 1;
        result |= u64::from(byte & 0x7f) << shift;
        if (byte & 0x80) == 0 {
            return Ok(result);
        }
        shift += 7;
        ensure!(shift <= 63, "uleb128 overflow");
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

    pub async fn receive(&mut self) -> Result<Option<ProtocolMessage>> {
        let Some(payload) = timeout(FRAME_TIMEOUT, self.reader.next()).await? else {
            return Ok(None);
        };
        let message = decode_bounded(&payload?)?;
        Ok(Some(message))
    }
}
