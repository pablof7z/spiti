import { realpathSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { parseArgs } from 'node:util';
import type { DatabaseSync } from 'node:sqlite';
import { openStore } from './db.ts';
import { approve, revoke, rotate } from './installations.ts';
import { isID } from './sync-contract.ts';

export function runOperator(db: DatabaseSync, args: string[]) {
  const [command, id] = args;
  if (command === 'approve' && args.length === 1) return approve(db);
  if (!isID(id) || args.length !== 2) throw new Error('Provide approve, rotate ID, or revoke ID');
  if (command === 'rotate') {
    const renewed = rotate(db, id.toLowerCase());
    if (renewed) return renewed;
    throw new Error('Installation not found');
  }
  if (command === 'revoke') return { revoked: revoke(db, id.toLowerCase()) };
  throw new Error('Unknown command');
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
