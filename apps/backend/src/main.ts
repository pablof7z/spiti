import { join } from 'node:path';
import { parseArgs } from 'node:util';
import { openStore } from './db.ts';
import { createHTTPServer } from './http.ts';
import { WorkspaceStore } from './workspace-store.ts';

const { values } = parseArgs({ options: {
  'state-dir': { type: 'string' },
  'notes-dir': { type: 'string' },
  listen: { type: 'string', default: '127.0.0.1:18761' },
} });
const port = Number(values.listen.match(/^127\.0\.0\.1:(\d{1,5})$/)?.[1]);
if (!values['state-dir'] || !Number.isInteger(port) || port < 1 || port > 65535) {
  throw new Error('Provide --state-dir and a loopback --listen address');
}
const db = openStore(values['state-dir']);
const notesDir = values['notes-dir'] ?? join(values['state-dir'], 'notes');
const sidecarDir = join(values['state-dir'], 'loro');
const workspace = new WorkspaceStore(notesDir, sidecarDir);
workspace.migrateLegacySQLiteNotes(db);
workspace.startWatching();

const server = createHTTPServer(db, undefined, workspace);
server.listen(port, '127.0.0.1', () =>
  console.log(JSON.stringify({ category: 'listening', port, notesDir })),
);
process.once('SIGTERM', () => {
  workspace.close();
  server.stopLive();
  server.close(() => db.close());
});
