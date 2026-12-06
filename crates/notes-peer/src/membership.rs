use std::collections::{BTreeMap, BTreeSet};

use anyhow::{Context, Result, ensure};
use coset::{
    CborSerializable, CoseSign1, CoseSign1Builder, HeaderBuilder, RegisteredLabelWithPrivate, iana,
};
use iroh::{EndpointId, PublicKey, RelayUrl, SecretKey, Signature};
use loro::{LoroDoc, LoroValue, ValueOrContainer};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

const INVITE_PURPOSE: &[u8] = b"household/notes/invite/1";
const MAX_INVITE_BYTES: usize = 4096;
const INVITE_LIFETIME: u64 = 15 * 60;
const ROSTER_PURPOSE: &[u8] = b"household/notes/roster/1";
const MAX_ROSTER_BYTES: usize = 32 * 1024;
const ROSTER_LIFETIME: u64 = 24 * 60 * 60;
pub const MEMBERSHIP_ROOM: &str = "membership";

#[derive(Clone, Copy, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Environment {
    Staging,
    Production,
}

#[derive(Clone, Deserialize, Eq, PartialEq, Serialize)]
pub struct WorkspaceIdentity {
    pub id: Uuid,
    pub environment: Environment,
    pub kind2: EndpointId,
    pub authority: PublicKey,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub relay: Option<RelayUrl>,
}

#[derive(Clone, Deserialize, Eq, PartialEq, Serialize)]
pub struct Person {
    pub display_name: String,
    pub detail: Option<String>,
}

#[derive(Clone, Deserialize, Serialize)]
pub struct DeviceGrant {
    pub endpoint: EndpointId,
    pub person: Option<Uuid>,
    pub can_invite: bool,
}

#[derive(Clone, Deserialize, Serialize)]
pub struct Roster {
    pub workspace: Uuid,
    pub environment: Environment,
    pub sequence: u64,
    pub issued_at: u64,
    pub expires_at: u64,
    pub people: BTreeMap<Uuid, Person>,
    pub devices: Vec<DeviceGrant>,
}

pub struct VerifiedRoster {
    kind2: EndpointId,
    roster: Roster,
    proof: Vec<u8>,
}

impl Roster {
    pub fn sign(&self, authority: &SecretKey) -> Result<Vec<u8>> {
        let proof = sign_payload(self, ROSTER_PURPOSE, authority)?;
        ensure!(
            proof.len() <= MAX_ROSTER_BYTES,
            "roster exceeds the join limit"
        );
        Ok(proof)
    }
}

impl VerifiedRoster {
    pub fn verify(
        proof: &[u8],
        workspace: &WorkspaceIdentity,
        now: u64,
        minimum_sequence: u64,
    ) -> Result<Self> {
        let roster = signed_roster(proof, workspace)?;
        ensure!(
            roster.issued_at <= now
                && roster.expires_at > now
                && roster.expires_at - roster.issued_at <= ROSTER_LIFETIME
                && roster.sequence >= minimum_sequence,
            "roster is expired or has an invalid sequence"
        );
        let mut endpoints = BTreeSet::new();
        for grant in &roster.devices {
            ensure!(
                endpoints.insert(grant.endpoint),
                "duplicate endpoint in roster"
            );
            if let Some(person) = grant.person {
                ensure!(
                    roster.people.contains_key(&person),
                    "roster member is unknown"
                );
            } else {
                ensure!(
                    grant.endpoint == workspace.kind2,
                    "missing household member"
                );
            }
        }
        ensure!(endpoints.contains(&workspace.kind2), "roster omits Kind2");
        Ok(Self {
            kind2: workspace.kind2,
            roster,
            proof: proof.to_vec(),
        })
    }

    pub fn grant(&self, endpoint: EndpointId, now: u64) -> Option<&DeviceGrant> {
        if now >= self.roster.expires_at {
            return None;
        }
        self.roster
            .devices
            .iter()
            .find(|grant| grant.endpoint == endpoint)
    }

    pub fn endpoints(&self) -> impl Iterator<Item = EndpointId> + '_ {
        self.roster.devices.iter().map(|grant| grant.endpoint)
    }

    pub fn kind2(&self) -> EndpointId {
        self.kind2
    }

    pub fn proof(&self) -> &[u8] {
        &self.proof
    }

    pub fn sequence(&self) -> u64 {
        self.roster.sequence
    }

    pub fn expires_at(&self) -> u64 {
        self.roster.expires_at
    }
}

pub fn roster_sequence(proof: &[u8], workspace: &WorkspaceIdentity) -> Result<u64> {
    Ok(signed_roster(proof, workspace)?.sequence)
}

pub(crate) fn signed_roster(proof: &[u8], workspace: &WorkspaceIdentity) -> Result<Roster> {
    ensure!(
        proof.len() <= MAX_ROSTER_BYTES,
        "roster exceeds the join limit"
    );
    let signed = read_signed(proof)?;
    verify_payload(&signed, ROSTER_PURPOSE, workspace.authority)?;
    let payload = signed.payload.as_ref().context("missing roster payload")?;
    let roster: Roster = serde_json::from_slice(payload)?;
    ensure!(
        roster.workspace == workspace.id && roster.environment == workspace.environment,
        "roster belongs to another workspace"
    );
    Ok(roster)
}

pub fn roster_proof(document: &LoroDoc) -> Result<Option<Vec<u8>>> {
    match document.get_map("membership").get("roster") {
        Some(ValueOrContainer::Value(LoroValue::Binary(bytes))) => {
            Ok(Some(bytes.as_slice().to_vec()))
        }
        None => Ok(None),
        _ => anyhow::bail!("invalid roster record"),
    }
}

pub fn set_roster_proof(document: &LoroDoc, proof: &[u8]) -> Result<()> {
    if roster_proof(document)?.as_deref() != Some(proof) {
        document
            .get_map("membership")
            .insert("roster", LoroValue::from(proof))?;
        document.commit();
    }
    Ok(())
}

#[derive(Clone, Deserialize, Serialize)]
pub struct Invite {
    pub id: Uuid,
    pub workspace: Uuid,
    pub environment: Environment,
    pub issuer: EndpointId,
    pub person: Uuid,
    pub display_name: String,
    pub issued_at: u64,
    pub expires_at: u64,
}

impl Invite {
    pub fn issue(
        workspace: &WorkspaceIdentity,
        roster: &VerifiedRoster,
        issuer: &SecretKey,
        display_name: String,
        now: u64,
    ) -> Result<Vec<u8>> {
        let invite = Self {
            id: Uuid::new_v4(),
            workspace: workspace.id,
            environment: workspace.environment,
            issuer: issuer.public(),
            person: Uuid::new_v4(),
            display_name,
            issued_at: now,
            expires_at: now
                .checked_add(INVITE_LIFETIME)
                .context("invalid invite timestamp")?
                .min(roster.expires_at()),
        }
        .sign(issuer)?;
        Self::verify(&invite, workspace, roster, now)?;
        Ok(invite)
    }

    pub fn sign(&self, issuer: &SecretKey) -> Result<Vec<u8>> {
        ensure!(
            self.issuer == issuer.public(),
            "invite issuer does not match the signing key"
        );
        let signed = sign_payload(self, INVITE_PURPOSE, issuer)?;
        ensure!(
            signed.len() <= MAX_INVITE_BYTES,
            "invite exceeds its maximum size"
        );
        Ok(signed)
    }

    pub fn verify(
        proof: &[u8],
        workspace: &WorkspaceIdentity,
        roster: &VerifiedRoster,
        now: u64,
    ) -> Result<Self> {
        ensure!(
            proof.len() <= MAX_INVITE_BYTES,
            "invite exceeds its maximum size"
        );
        let signed = read_signed(proof)?;
        let payload = signed.payload.as_ref().context("missing invite payload")?;
        let invite: Self = serde_json::from_slice(payload)?;
        verify_payload(&signed, INVITE_PURPOSE, invite.issuer)?;
        ensure!(
            invite.workspace == workspace.id
                && invite.environment == workspace.environment
                && roster.roster.workspace == workspace.id
                && roster.roster.environment == workspace.environment,
            "invite belongs to another workspace"
        );
        ensure!(
            invite.issued_at <= now
                && invite.expires_at > now
                && invite.expires_at - invite.issued_at <= INVITE_LIFETIME
                && invite.expires_at <= roster.roster.expires_at,
            "invite has an invalid validity interval"
        );
        ensure!(
            roster
                .grant(invite.issuer, now)
                .is_some_and(|grant| grant.can_invite),
            "invite issuer is no longer authorized"
        );
        ensure!(
            !invite.display_name.trim().is_empty()
                && invite.display_name.len() <= 120
                && !invite.display_name.chars().any(char::is_control),
            "invalid invite display name"
        );
        Ok(invite)
    }
}

fn sign_payload(
    payload: &impl Serialize,
    purpose: &[u8],
    authority: &SecretKey,
) -> Result<Vec<u8>> {
    Ok(CoseSign1Builder::new()
        .protected(
            HeaderBuilder::new()
                .algorithm(iana::Algorithm::Ed25519)
                .build(),
        )
        .payload(serde_json::to_vec(payload)?)
        .create_signature(purpose, |data| authority.sign(data).to_bytes().to_vec())
        .build()
        .to_vec()?)
}

fn read_signed(proof: &[u8]) -> Result<CoseSign1> {
    let signed = CoseSign1::from_slice(proof)?;
    ensure!(
        signed.protected.header.alg
            == Some(RegisteredLabelWithPrivate::Assigned(
                iana::Algorithm::Ed25519
            )),
        "unexpected signature algorithm"
    );
    Ok(signed)
}

fn verify_payload(signed: &CoseSign1, purpose: &[u8], signer: PublicKey) -> Result<()> {
    signed.verify_signature(purpose, |signature, data| {
        let signature = Signature::try_from(signature)?;
        signer.verify(data, &signature)?;
        Ok::<_, anyhow::Error>(())
    })
}
