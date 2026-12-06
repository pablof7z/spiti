use std::collections::BTreeMap;

use anyhow::Result;
use iroh::SecretKey;
use notes_peer::membership::{
    DeviceGrant, Environment, Person, Roster, VerifiedRoster, WorkspaceIdentity,
};
use uuid::Uuid;

#[test]
fn roster_proofs_are_bound_to_authority_workspace_sequence_and_expiry() -> Result<()> {
    let signer = SecretKey::generate();
    let phone = SecretKey::generate().public();
    let outsider = SecretKey::generate();
    let person = Uuid::new_v4();
    let mut workspace = WorkspaceIdentity {
        id: Uuid::new_v4(),
        environment: Environment::Staging,
        authority: signer.public(),
        kind2: signer.public(),
        relay: "https://relay.example.invalid".parse()?,
    };
    let roster = Roster {
        workspace: workspace.id,
        environment: workspace.environment,
        sequence: 3,
        issued_at: 20,
        expires_at: 80,
        people: BTreeMap::from([(
            person,
            Person {
                display_name: "Synthetic household member".into(),
                detail: None,
            },
        )]),
        devices: vec![
            DeviceGrant {
                endpoint: workspace.kind2,
                person: None,
                can_invite: true,
            },
            DeviceGrant {
                endpoint: phone,
                person: Some(person),
                can_invite: true,
            },
        ],
    };
    let signed = roster.sign(&signer)?;
    let verified = VerifiedRoster::verify(&signed, &workspace, 30, 3)?;
    assert!(verified.grant(phone, 30).is_some());
    assert!(verified.grant(outsider.public(), 30).is_none());
    assert!(verified.grant(phone, 80).is_none());
    assert!(VerifiedRoster::verify(&signed, &workspace, 80, 3).is_err());
    assert!(VerifiedRoster::verify(&signed, &workspace, 30, 4).is_err());
    assert!(VerifiedRoster::verify(&roster.sign(&outsider)?, &workspace, 30, 3).is_err());
    workspace.environment = Environment::Production;
    assert!(VerifiedRoster::verify(&signed, &workspace, 30, 3).is_err());
    Ok(())
}
