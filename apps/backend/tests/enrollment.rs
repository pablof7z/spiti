use anyhow::Result;
use iroh::SecretKey;
use notes_kind2::operator::WorkspaceAuthority;
use notes_peer::membership::{Environment, Invite, VerifiedRoster, WorkspaceIdentity};
use tempfile::tempdir;
use uuid::Uuid;

fn workspace(signer: &SecretKey, id: Uuid) -> Result<WorkspaceIdentity> {
    Ok(WorkspaceIdentity {
        id,
        environment: Environment::Staging,
        authority: signer.public(),
        kind2: signer.public(),
        relay: "https://relay.example.invalid".parse()?,
    })
}

#[test]
fn fresh_enrollment_is_single_use_and_revocation_survives_restart() -> Result<()> {
    let fixture = tempdir()?;
    let state = fixture.path().join("authority.sqlite");
    let signer = SecretKey::generate();
    let recipient = SecretKey::generate().public();
    let other = SecretKey::generate().public();
    let workspace_id = Uuid::new_v4();
    let mut authority =
        WorkspaceAuthority::open(&state, workspace(&signer, workspace_id)?, signer.clone())?;
    authority.bootstrap(10)?;
    let invite = Invite {
        id: Uuid::new_v4(),
        workspace: workspace_id,
        environment: Environment::Staging,
        issuer: signer.public(),
        person: Uuid::new_v4(),
        display_name: "Synthetic household member".into(),
        issued_at: 20,
        expires_at: 100,
    }
    .sign(&signer)?;
    let enrolled = authority.redeem(&invite, recipient, 30)?;
    assert_eq!(authority.redeem(&invite, recipient, 31)?, enrolled);
    assert!(authority.redeem(&invite, other, 31).is_err());
    let revoked = authority.revoke(recipient, 32)?;
    let revoked = VerifiedRoster::verify(&revoked, &workspace(&signer, workspace_id)?, 33, 3)?;
    assert!(revoked.grant(recipient, 33).is_none());
    drop(authority);

    let mut authority =
        WorkspaceAuthority::open(&state, workspace(&signer, workspace_id)?, signer)?;
    assert!(authority.refresh(recipient, 34).is_err());
    assert!(authority.redeem(&invite, recipient, 34).is_err());
    Ok(())
}
