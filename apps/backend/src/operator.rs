use std::{collections::BTreeMap, path::Path};

use anyhow::{Context, Result, ensure};
use iroh::{EndpointId, SecretKey};
use notes_peer::membership::{
    DeviceGrant, Invite, Person, Roster, VerifiedRoster, WorkspaceIdentity,
};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};

const ROSTER_LIFETIME: u64 = 24 * 60 * 60;

pub struct WorkspaceAuthority {
    db: Connection,
    workspace: WorkspaceIdentity,
    signing_key: SecretKey,
}

impl WorkspaceAuthority {
    pub fn open(path: &Path, workspace: WorkspaceIdentity, signing_key: SecretKey) -> Result<Self> {
        ensure!(
            workspace.authority == signing_key.public(),
            "authority key does not match the workspace"
        );
        let db = Connection::open(path)?;
        db.execute_batch(
            "PRAGMA journal_mode = WAL;
             PRAGMA synchronous = FULL;
             CREATE TABLE IF NOT EXISTS authority_roster (
                 singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                 roster BLOB NOT NULL
             ) STRICT;
             CREATE TABLE IF NOT EXISTS redeemed_invite (
                 id TEXT PRIMARY KEY NOT NULL,
                 endpoint TEXT NOT NULL
             ) STRICT;",
        )?;
        Ok(Self {
            db,
            workspace,
            signing_key,
        })
    }

    pub fn bootstrap(&mut self, now: u64) -> Result<Vec<u8>> {
        let roster = Roster {
            workspace: self.workspace.id,
            environment: self.workspace.environment,
            sequence: 1,
            issued_at: now,
            expires_at: now
                .checked_add(ROSTER_LIFETIME)
                .context("invalid roster timestamp")?,
            people: BTreeMap::new(),
            devices: vec![DeviceGrant {
                endpoint: self.workspace.kind2,
                person: None,
                can_invite: true,
            }],
        };
        let signed = roster.sign(&self.signing_key)?;
        self.db.execute(
            "INSERT INTO authority_roster VALUES (1, ?)",
            [serde_json::to_vec(&roster)?],
        )?;
        Ok(signed)
    }

    pub fn redeem(&mut self, invite: &[u8], recipient: EndpointId, now: u64) -> Result<Vec<u8>> {
        let transaction = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let mut roster = load_roster(&transaction, &self.workspace)?;
        let signed = roster.sign(&self.signing_key)?;
        let proof = VerifiedRoster::verify(&signed, &self.workspace, now, roster.sequence)?;
        let invite = Invite::verify(invite, &self.workspace, &proof, now)?;
        let key = invite.id.to_string();
        let recipient_id = recipient.to_string();
        let previous: Option<String> = transaction
            .query_row(
                "SELECT endpoint FROM redeemed_invite WHERE id = ?",
                [&key],
                |row| row.get(0),
            )
            .optional()?;
        if let Some(previous) = previous {
            ensure!(previous == recipient_id, "invite was already redeemed");
            ensure!(
                proof.grant(recipient, now).is_some(),
                "recipient is no longer approved"
            );
            return Ok(signed);
        }
        ensure!(
            !roster
                .devices
                .iter()
                .any(|grant| grant.endpoint == recipient),
            "this endpoint is already enrolled"
        );
        roster.people.entry(invite.person).or_insert(Person {
            display_name: invite.display_name,
            detail: None,
        });
        roster.devices.push(DeviceGrant {
            endpoint: recipient,
            person: Some(invite.person),
            can_invite: true,
        });
        let signed = advance_roster(&transaction, &self.signing_key, &mut roster, now)?;
        transaction.execute(
            "INSERT INTO redeemed_invite VALUES (?, ?)",
            params![key, recipient_id],
        )?;
        transaction.commit()?;
        Ok(signed)
    }

    pub fn refresh(&mut self, endpoint: EndpointId, now: u64) -> Result<Vec<u8>> {
        let transaction = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let mut roster = load_roster(&transaction, &self.workspace)?;
        ensure!(
            roster
                .devices
                .iter()
                .any(|grant| grant.endpoint == endpoint),
            "endpoint is not approved"
        );
        let signed = if roster.expires_at <= now {
            advance_roster(&transaction, &self.signing_key, &mut roster, now)?
        } else {
            roster.sign(&self.signing_key)?
        };
        transaction.commit()?;
        Ok(signed)
    }

    pub fn issue(
        &mut self,
        endpoint_key: &SecretKey,
        display_name: String,
        now: u64,
    ) -> Result<Vec<u8>> {
        let proof = self.refresh(self.workspace.kind2, now)?;
        let roster = VerifiedRoster::verify(&proof, &self.workspace, now, 1)?;
        Invite::issue(&self.workspace, &roster, endpoint_key, display_name, now)
    }

    pub fn publish_people(&mut self, input: &str, now: u64) -> Result<()> {
        let people = crate::people::parse(input)?;
        let transaction = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let mut roster = load_roster(&transaction, &self.workspace)?;
        if people
            .iter()
            .any(|(id, person)| roster.people.get(id) != Some(person))
        {
            roster.people.extend(people);
            advance_roster(&transaction, &self.signing_key, &mut roster, now)?;
        }
        transaction.commit()?;
        Ok(())
    }

    pub fn revoke(&mut self, endpoint: EndpointId, now: u64) -> Result<Vec<u8>> {
        ensure!(
            endpoint != self.workspace.kind2,
            "cannot revoke the workspace authority"
        );
        let transaction = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let mut roster = load_roster(&transaction, &self.workspace)?;
        roster.devices.retain(|grant| grant.endpoint != endpoint);
        let signed = advance_roster(&transaction, &self.signing_key, &mut roster, now)?;
        transaction.commit()?;
        Ok(signed)
    }
}

fn load_roster(db: &Connection, workspace: &WorkspaceIdentity) -> Result<Roster> {
    let bytes: Vec<u8> = db.query_row(
        "SELECT roster FROM authority_roster WHERE singleton = 1",
        [],
        |row| row.get(0),
    )?;
    let roster: Roster = serde_json::from_slice(&bytes)?;
    ensure!(
        roster.workspace == workspace.id && roster.environment == workspace.environment,
        "authority state belongs to another workspace"
    );
    Ok(roster)
}

fn advance_roster(
    db: &Connection,
    signing_key: &SecretKey,
    roster: &mut Roster,
    now: u64,
) -> Result<Vec<u8>> {
    ensure!(now >= roster.issued_at, "authority clock moved backwards");
    roster.sequence = roster
        .sequence
        .checked_add(1)
        .context("roster sequence exhausted")?;
    roster.issued_at = now;
    roster.expires_at = now
        .checked_add(ROSTER_LIFETIME)
        .context("invalid roster timestamp")?;
    let signed = roster.sign(signing_key)?;
    db.execute(
        "UPDATE authority_roster SET roster = ? WHERE singleton = 1",
        [serde_json::to_vec(&roster)?],
    )?;
    Ok(signed)
}
