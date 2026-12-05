import { once } from 'node:events';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import type { AddressInfo } from 'node:net';
import { openStore } from '../src/db.ts';
import { approve } from '../src/installations.ts';
import { createHTTPServer } from '../src/http.ts';
import type { Exchange } from '../src/sync-contract.ts';

export async function makeFixture(log: (event: object) => void = () => {}) {
  const directory = mkdtempSync(join(tmpdir(), 'household-notes-'));
  let db = openStore(directory);
  const a = approve(db);
  const b = approve(db);
  let server = createHTTPServer(db, log);
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const stop = async () => {
    server.stopLive();
    await new Promise<void>((resolve, reject) => server.close(error => error ? reject(error) : resolve()));
    db.close();
  };
  return {
    a, b, directory,
    get liveURL() { return `ws://127.0.0.1:${(server.address() as AddressInfo).port}/v1/live`; },
    get db() { return db; },
    async send(token?: string, mutation?: unknown, liveWriteID?: string) {
      const port = (server.address() as AddressInfo).port;
      const response = await fetch(`http://127.0.0.1:${port}/v1/sync`, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          ...(token ? { Authorization: `Bearer ${token}` } : {}),
          ...(liveWriteID ? { 'X-Notes-Live-Write': liveWriteID } : {}),
        },
        body: JSON.stringify(mutation === undefined ? {} : { mutation }),
      });
      return { status: response.status, cache: response.headers.get('cache-control'),
        value: await response.json() as Exchange & { code?: string } };
    },
    async invite(token?: string) {
      const port = (server.address() as AddressInfo).port;
      const response = await fetch(`http://127.0.0.1:${port}/v1/invites`, {
        method: 'POST',
        headers: token ? { Authorization: `Bearer ${token}` } : {},
      });
      return { status: response.status, cache: response.headers.get('cache-control'),
        value: await response.json() as { token?: string; code?: string } };
    },
    async restart() {
      await stop();
      db = openStore(directory);
      server = createHTTPServer(db, log);
      server.listen(0, '127.0.0.1');
      await once(server, 'listening');
    },
    async close() {
      await stop();
      rmSync(directory, { recursive: true, force: true });
    },
  };
}
