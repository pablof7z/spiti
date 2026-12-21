use std::fs;
use std::path::Path;

use anyhow::{Context, Result, anyhow, bail, ensure};
use bech32::{Bech32, Hrp};
use iroh::EndpointId;
use secp256k1::{Keypair, SecretKey, XOnlyPublicKey, schnorr};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

pub const JOIN_AUTH_DOMAIN: &str = "spiti-nostr-join-auth-v1";
pub const AGENT_PROOF_DOMAIN: &str = "spiti-nostr-agent-proof-v1";
pub const MAX_AUTH_SKEW_MS: i64 = 10 * 60 * 1000;

/// Nostr secp256k1 keypair used as the universal human/agent identity (`nsec`/`npub`).
#[derive(Clone, Debug)]
pub struct NostrKeypair {
    secret: SecretKey,
    keypair: Keypair,
    xonly: XOnlyPublicKey,
}

impl NostrKeypair {
    /// Generates a fresh random Nostr keypair.
    pub fn generate() -> Self {
        loop {
            let mut bytes = [0u8; 32];
            bytes[..16].copy_from_slice(Uuid::new_v4().as_bytes());
            bytes[16..].copy_from_slice(Uuid::new_v4().as_bytes());
            if let Ok(secret) = SecretKey::from_secret_bytes(bytes) {
                let keypair = Keypair::from_secret_key(&secret);
                let (xonly, _) = keypair.x_only_public_key();
                return Self {
                    secret,
                    keypair,
                    xonly,
                };
            }
        }
    }

    /// Parses a Bech32 `nsec1...` (or 64-char hex) secret key.
    pub fn from_nsec(raw: &str) -> Result<Self> {
        let trimmed = raw.trim();
        let bytes: [u8; 32] = if trimmed.starts_with("nsec1") || trimmed.starts_with("NSEC1") {
            let (hrp, data) = bech32::decode(trimmed).context("invalid nsec bech32")?;
            ensure!(
                hrp.as_str().eq_ignore_ascii_case("nsec"),
                "expected nsec prefix, got {}",
                hrp
            );
            data.try_into()
                .map_err(|_| anyhow!("nsec payload must be 32 bytes"))?
        } else if trimmed.len() == 64 && trimmed.bytes().all(|b| b.is_ascii_hexdigit()) {
            decode_hex_32(trimmed)?
        } else {
            bail!("invalid nsec format (expected nsec1... or 64-char hex)");
        };
        let secret = SecretKey::from_secret_bytes(bytes).context("invalid secp256k1 secret key")?;
        let keypair = Keypair::from_secret_key(&secret);
        let (xonly, _) = keypair.x_only_public_key();
        Ok(Self {
            secret,
            keypair,
            xonly,
        })
    }

    /// Returns the Bech32 `nsec1...` encoding.
    pub fn nsec(&self) -> String {
        let hrp = Hrp::parse_unchecked("nsec");
        bech32::encode::<Bech32>(hrp, &self.secret.to_secret_bytes())
            .expect("valid 32-byte nsec bech32 encoding")
    }

    /// Returns the canonical lowercase Bech32 `npub1...` encoding.
    pub fn npub(&self) -> String {
        let hrp = Hrp::parse_unchecked("npub");
        bech32::encode::<Bech32>(hrp, &self.xonly.to_byte_array())
            .expect("valid 32-byte npub bech32 encoding")
    }

    /// Returns the 64-char lowercase hex x-only public key.
    pub fn pubkey_hex(&self) -> String {
        encode_hex(&self.xonly.to_byte_array())
    }

    /// Signs a domain-separated payload using BIP-340 Schnorr.
    pub fn sign_bytes(&self, domain: &str, payload: &[u8]) -> [u8; 64] {
        let digest = domain_digest(domain, payload);
        let mut aux = [0u8; 32];
        aux[..16].copy_from_slice(Uuid::new_v4().as_bytes());
        aux[16..].copy_from_slice(Uuid::new_v4().as_bytes());
        let sig = schnorr::sign_with_aux_rand(&digest, &self.keypair, &aux);
        *sig.as_ref()
    }
}

/// Loads a plain-text `nsec` from `path`, or generates and persists a new one if absent.
pub fn load_or_create_nsec(path: &Path) -> Result<NostrKeypair> {
    if path.exists() {
        let raw = fs::read_to_string(path)
            .with_context(|| format!("could not read nsec file {}", path.display()))?;
        return NostrKeypair::from_nsec(&raw);
    }
    let kp = NostrKeypair::generate();
    save_nsec(path, &kp)?;
    Ok(kp)
}

/// Persists `nsec` in plain text atomically at `path`.
pub fn save_nsec(path: &Path, keypair: &NostrKeypair) -> Result<()> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)?;
    }
    let tmp = path.with_extension("nsec.tmp");
    fs::write(&tmp, format!("{}\n", keypair.nsec()))
        .with_context(|| format!("could not write temporary nsec file {}", tmp.display()))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(&tmp, fs::Permissions::from_mode(0o600));
    }
    fs::rename(&tmp, path)
        .with_context(|| format!("could not persist nsec file {}", path.display()))?;
    Ok(())
}

/// Parses a Bech32 `npub1...` (or 64-char hex) public key.
pub fn parse_npub(raw: &str) -> Result<XOnlyPublicKey> {
    let trimmed = raw.trim();
    let bytes: [u8; 32] = if trimmed.starts_with("npub1") || trimmed.starts_with("NPUB1") {
        let (hrp, data) = bech32::decode(trimmed).context("invalid npub bech32")?;
        ensure!(
            hrp.as_str().eq_ignore_ascii_case("npub"),
            "expected npub prefix, got {}",
            hrp
        );
        data.try_into()
            .map_err(|_| anyhow!("npub payload must be 32 bytes"))?
    } else if trimmed.len() == 64 && trimmed.bytes().all(|b| b.is_ascii_hexdigit()) {
        decode_hex_32(trimmed)?
    } else {
        bail!("invalid npub format");
    };
    XOnlyPublicKey::from_byte_array(bytes).context("invalid secp256k1 x-only public key")
}

/// Normalizes a valid `npub1...` (or 64-char hex) public key into canonical lowercase `npub1...`.
pub fn normalize_npub(raw: &str) -> Option<String> {
    let pk = parse_npub(raw).ok()?;
    let hrp = Hrp::parse_unchecked("npub");
    bech32::encode::<Bech32>(hrp, &pk.to_byte_array()).ok()
}

/// Returns `true` if `raw` is a valid Bech32 `npub1...` public key.
pub fn is_valid_npub(raw: &str) -> bool {
    let trimmed = raw.trim();
    (trimmed.starts_with("npub1") || trimmed.starts_with("NPUB1")) && parse_npub(trimmed).is_ok()
}

/// Verifies a BIP-340 Schnorr signature over a domain-separated payload.
pub fn verify_bytes(npub: &str, domain: &str, payload: &[u8], sig_bytes: &[u8; 64]) -> Result<()> {
    let pk = parse_npub(npub)?;
    let sig = schnorr::Signature::from_byte_array(*sig_bytes);
    let digest = domain_digest(domain, payload);
    schnorr::verify(&sig, &digest, &pk).context("invalid nostr schnorr signature")
}

/// Signed `JoinRequest.auth` envelope binding `(group_id, endpoint_id, loro_peer_id, npub)`
/// so a newly linked device or newly invited member can authenticate on `ALPN` before its
/// `EndpointId` is in `PEOPLE_ROOM`.
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct SignedJoinAuth {
    pub group_id: Uuid,
    pub npub: String,
    pub endpoint_id: EndpointId,
    pub loro_peer_id: u64,
    pub timestamp_ms: i64,
    pub sig_hex: String,
}

impl SignedJoinAuth {
    pub fn sign(
        keypair: &NostrKeypair,
        group_id: Uuid,
        endpoint_id: EndpointId,
        loro_peer_id: u64,
        timestamp_ms: i64,
    ) -> Self {
        let npub = keypair.npub();
        let payload =
            Self::canonical_payload(group_id, &npub, endpoint_id, loro_peer_id, timestamp_ms);
        let sig = keypair.sign_bytes(JOIN_AUTH_DOMAIN, &payload);
        Self {
            group_id,
            npub,
            endpoint_id,
            loro_peer_id,
            timestamp_ms,
            sig_hex: encode_hex(&sig),
        }
    }

    pub fn verify(&self, expected_group_id: Uuid, expected_endpoint: EndpointId) -> Result<()> {
        ensure!(
            self.group_id == expected_group_id,
            "signed join auth group mismatch"
        );
        ensure!(
            self.endpoint_id == expected_endpoint,
            "signed join auth endpoint mismatch"
        );
        let sig_bytes = decode_hex_64(&self.sig_hex)?;
        let payload = Self::canonical_payload(
            self.group_id,
            &self.npub,
            self.endpoint_id,
            self.loro_peer_id,
            self.timestamp_ms,
        );
        verify_bytes(&self.npub, JOIN_AUTH_DOMAIN, &payload, &sig_bytes)
    }

    pub fn encode(&self) -> Result<Vec<u8>> {
        let mut out = b"spiti-auth-v2:".to_vec();
        serde_json::to_writer(&mut out, self)?;
        Ok(out)
    }

    pub fn decode(raw: &[u8]) -> Option<Result<Self>> {
        let rest = raw.strip_prefix(b"spiti-auth-v2:")?;
        Some(serde_json::from_slice(rest).context("invalid signed join auth payload"))
    }

    fn canonical_payload(
        group_id: Uuid,
        npub: &str,
        endpoint_id: EndpointId,
        loro_peer_id: u64,
        timestamp_ms: i64,
    ) -> Vec<u8> {
        format!("{group_id}|{npub}|{endpoint_id}|{loro_peer_id}|{timestamp_ms}").into_bytes()
    }
}

/// Signed proof passed by an agent CLI caller (`AGENT_NSEC`) over `ControlSocketServer`
/// so `spiti-host` attributes edits to the verified agent `npub`.
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct SignedAgentProof {
    pub npub: String,
    pub timestamp_ms: i64,
    pub nonce: String,
    pub sig_hex: String,
}

impl SignedAgentProof {
    pub fn sign(keypair: &NostrKeypair, timestamp_ms: i64) -> Self {
        let npub = keypair.npub();
        let nonce = Uuid::new_v4().to_string();
        let payload = Self::canonical_payload(&npub, timestamp_ms, &nonce);
        let sig = keypair.sign_bytes(AGENT_PROOF_DOMAIN, &payload);
        Self {
            npub,
            timestamp_ms,
            nonce,
            sig_hex: encode_hex(&sig),
        }
    }

    pub fn verify(&self, now_ms: i64) -> Result<String> {
        let skew = (now_ms - self.timestamp_ms).abs();
        ensure!(
            skew <= MAX_AUTH_SKEW_MS,
            "agent proof timestamp outside allowed window"
        );
        let canonical = normalize_npub(&self.npub).context("invalid agent npub")?;
        let sig_bytes = decode_hex_64(&self.sig_hex)?;
        let payload = Self::canonical_payload(&canonical, self.timestamp_ms, &self.nonce);
        verify_bytes(&canonical, AGENT_PROOF_DOMAIN, &payload, &sig_bytes)?;
        Ok(canonical)
    }

    fn canonical_payload(npub: &str, timestamp_ms: i64, nonce: &str) -> Vec<u8> {
        format!("{npub}|{timestamp_ms}|{nonce}").into_bytes()
    }
}

fn domain_digest(domain: &str, payload: &[u8]) -> [u8; 32] {
    let mut hasher = blake3::Hasher::new();
    hasher.update(domain.as_bytes());
    hasher.update(&[0u8]);
    hasher.update(payload);
    *hasher.finalize().as_bytes()
}

fn encode_hex(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for &b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0x0f) as usize] as char);
    }
    out
}

fn decode_hex_n<const N: usize>(hex: &str) -> Result<[u8; N]> {
    ensure!(
        hex.len() == N * 2,
        "expected {} hex chars, got {}",
        N * 2,
        hex.len()
    );
    let mut out = [0u8; N];
    let bytes = hex.as_bytes();
    for i in 0..N {
        let hi = hex_nibble(bytes[i * 2])?;
        let lo = hex_nibble(bytes[i * 2 + 1])?;
        out[i] = (hi << 4) | lo;
    }
    Ok(out)
}

fn decode_hex_32(hex: &str) -> Result<[u8; 32]> {
    decode_hex_n::<32>(hex)
}

fn decode_hex_64(hex: &str) -> Result<[u8; 64]> {
    decode_hex_n::<64>(hex)
}

fn hex_nibble(byte: u8) -> Result<u8> {
    match byte {
        b'0'..=b'9' => Ok(byte - b'0'),
        b'a'..=b'f' => Ok(byte - b'a' + 10),
        b'A'..=b'F' => Ok(byte - b'A' + 10),
        _ => bail!("invalid hex digit"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use iroh::SecretKey as IrohSecretKey;
    use tempfile::tempdir;

    #[test]
    fn keypair_roundtrip_and_plain_text_persistence() -> Result<()> {
        let dir = tempdir()?;
        let path = dir.path().join("identity.nsec");
        let kp1 = load_or_create_nsec(&path)?;
        assert!(kp1.nsec().starts_with("nsec1"));
        assert!(kp1.npub().starts_with("npub1"));
        assert!(is_valid_npub(&kp1.npub()));

        let kp2 = load_or_create_nsec(&path)?;
        assert_eq!(kp1.nsec(), kp2.nsec());
        assert_eq!(kp1.npub(), kp2.npub());

        let from_str = NostrKeypair::from_nsec(&kp1.nsec())?;
        assert_eq!(from_str.npub(), kp1.npub());
        Ok(())
    }

    #[test]
    fn signed_join_auth_and_agent_proof_verify_and_reject_tampering() -> Result<()> {
        let kp = NostrKeypair::generate();
        let group_id = Uuid::new_v4();
        let endpoint = IrohSecretKey::generate().public();
        let auth = SignedJoinAuth::sign(&kp, group_id, endpoint, 4242, 1_700_000_000_000);
        let encoded = auth.encode()?;
        let decoded = SignedJoinAuth::decode(&encoded).expect("v2 prefix")?;
        decoded.verify(group_id, endpoint)?;

        let wrong_ep = IrohSecretKey::generate().public();
        assert!(decoded.verify(group_id, wrong_ep).is_err());

        let proof = SignedAgentProof::sign(&kp, 1_700_000_000_000);
        assert_eq!(proof.verify(1_700_000_005_000)?, kp.npub());
        assert!(proof.verify(1_700_099_999_000).is_err());
        Ok(())
    }
}
