import { realpathSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { parseArgs } from 'node:util';
import type { DatabaseSync } from 'node:sqlite';
import { openStore } from './db.ts';
import { approve, revoke, rotate } from './installations.ts';
import { addMember, approveForMember, listMembers, retireMember, updateMember } from './household-members.ts';
import { isID } from './sync-contract.ts';

export function runOperator(db: DatabaseSync, args: string[]) {
  const [command, id, name, detail] = args;
  if (command === 'approve' && args.length === 1) return approve(db);
  if (command === 'members' && args.length === 1) return { members: listMembers(db) };
  if (command === 'member-add' && (args.length === 2 || args.length === 3)) {
    return addMember(db, id, name);
  }
  if (command === 'member-update' && isID(id) && (args.length === 3 || args.length === 4)) {
    return updateMember(db, id.toLowerCase(), name, detail);
  }
  if (command === 'member-retire' && isID(id) && args.length === 2) {
    return retireMember(db, id.toLowerCase());
  }
  if (command === 'invite-member' && isID(id) && args.length === 2) {
    return inviteLink(approveForMember(db, id.toLowerCase()));
  }
  if (command === 'invite' && args.length === 2) {
    const name = id.trim();
    if (!name || Buffer.byteLength(name) > 240) throw new Error('Provide a recipient name');
    return inviteLink({ ...approve(db), name });
  }
  if (!isID(id) || args.length !== 2) {
    throw new Error('Provide approve, invite NAME, rotate ID, revoke ID, members, member-add NAME [DETAIL], '
      + 'member-update ID NAME [DETAIL], member-retire ID, or invite-member ID');
  }
  if (command === 'rotate') {
    const renewed = rotate(db, id.toLowerCase());
    if (renewed) return renewed;
    throw new Error('Installation not found or linked household member is retired');
  }
  if (command === 'revoke') return { revoked: revoke(db, id.toLowerCase()) };
  throw new Error('Unknown command');
}

function inviteLink({ installationID, token, name }: { installationID: string; token: string; name: string }) {
  const link = new URL('https://notes-staging.f7z.io/invite');
  link.hash = 'v1.' + Buffer.from(JSON.stringify({ name, credential: token })).toString('base64url');
  return { installationID, link: link.href };
}

if (process.argv[1] && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href) {
  const { values, positionals } = parseArgs({ options: { 'state-dir': { type: 'string' } }, allowPositionals: true });
  const directory = values['state-dir'];
  if (!directory) throw new Error('Provide --state-dir');
  const db = openStore(directory);
  try {
    console.log(JSON.stringify(runOperator(db, positionals)));
  } finally {
    db.close();
  }
}
