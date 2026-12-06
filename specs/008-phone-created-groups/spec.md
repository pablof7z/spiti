# Phone-created groups

This spec supersedes the enrollment and peer-ownership decisions in feature 007. All peers exchange the same Loro Protocol rooms over Iroh. The replicated people file at `.household.json` determines who belongs to the group.

## Settings

- An unlinked iPhone can create a group or join a group by scanning an invite QR code. Pasting an invite link also works.
- Create asks for the group name and the person's display name. It starts an empty shared workspace with the creator as its first member.
- A linked iPhone can invite someone or unlink. Unlink stops that phone's sync and retains a private copy of its local notes. Creating or joining another group opens a separate workspace.
- Notes remain readable and editable without a network connection. Joining needs a reachable peer that has received the invitation's membership change.

## Invitations and peers

Creating an invite adds the recipient's name and a newly generated Iroh public key to the people file. The QR code delivers the corresponding private key and existing peer addresses. Anyone with the invite can act as that peer, so share it directly with its intended recipient. Only the public key appears in the shared file.

The recipient connects to an ordinary peer using its invited key. Once another peer receives the people file, it can accept the connection when the issuer is offline. The same membership file and room rules apply to a folder peer. Kind2 can keep a folder available by running `notes-kind2 join` and `notes-kind2 serve` as a regular group member.

## Verification

- Create an empty group on an unlinked phone. Create an invite and see the newly added person and public key in the group file.
- Open the invite against another enrolled peer while the issuer is offline. Verify receipt of the membership file and Markdown and that an unknown Iroh key cannot read either.
- Unlink a phone with notes, reopen offline, then create or join another group. Confirm the former group's notes stayed in the private workspace.
