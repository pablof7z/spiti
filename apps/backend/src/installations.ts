import { createHash, randomBytes, randomUUID } from 'node:crypto';
import type { DatabaseSync } from 'node:sqlite';

export const tokenDigest = (token: string) => createHash('sha256').update(token).digest('hex');
const newToken = () => randomBytes(32).toString('base64url');

const memberMayAccess = `NOT EXISTS (
  SELECT 1 FROM installation_member AS link JOIN household_member AS member ON member.id = link.member_id
  WHERE link.installation_id = installation.id AND member.active = 0
)`;

export function approve(db: DatabaseSync) {
  const installationID = randomUUID();
  const token = newToken();
  db.prepare('INSERT INTO installation (id, token_digest) VALUES (?, ?)').run(installationID, tokenDigest(token));
  return { installationID, token };
}

export function rotate(db: DatabaseSync, installationID: string) {
  const token = newToken();
  const result = db.prepare(`UPDATE installation SET token_digest = ?, revoked_at = NULL
    WHERE id = ? AND ` + memberMayAccess)
    .run(tokenDigest(token), installationID);
  return result.changes ? { installationID, token } : undefined;
}

export function revoke(db: DatabaseSync, installationID: string): boolean {
  return Boolean(db.prepare('UPDATE installation SET revoked_at = ? WHERE id = ?')
    .run(new Date().toISOString(), installationID).changes);
}

export function approvedInstallation(db: DatabaseSync, token: string): string | undefined {
  return approvedInstallationByDigest(db, tokenDigest(token));
}

export function approvedInstallationByDigest(db: DatabaseSync, digest: string): string | undefined {
  const row = db.prepare(`SELECT id FROM installation
    WHERE token_digest = ? AND revoked_at IS NULL AND ` + memberMayAccess)
    .get(digest);
  return row?.id as string | undefined;
}
