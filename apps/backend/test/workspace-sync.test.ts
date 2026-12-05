import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import type { AddressInfo } from 'node:net';
import { LoroDoc } from 'loro-crdt';
import { WebSocket } from 'ws';
import { openStore } from '../src/db.ts';
import { createHTTPServer } from '../src/http.ts';
import { approve } from '../src/installations.ts';
import { WorkspaceStore } from '../src/workspace-store.ts';

test('HTTP /v2/workspace/sync and WS /v2/live relay Loro deltas and external disk edits', async () => {
  const root = mkdtempSync(join(tmpdir(), 'hn-ws-http-'));
  const db = openStore(root);
  const { token } = approve(db);
  const workspace = new WorkspaceStore(join(root, 'notes'), join(root, 'loro'));
  const server = createHTTPServer(db, () => {}, workspace);

  await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve));
  const port = (server.address() as AddressInfo).port;
  const baseHTTP = `http://127.0.0.1:${port}`;
  const baseWS = `ws://127.0.0.1:${port}/v2/live`;

  try {
    // 1. Client uploads README.md and project1/budget.md via /v2/workspace/sync
    const readmeDoc = new LoroDoc();
    readmeDoc.getText('content').insert(0, 'Home\n* [project1](project1.md)\n');
    readmeDoc.commit();

    const syncRes = await fetch(`${baseHTTP}/v2/workspace/sync`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${token}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        files: [
          {
            path: 'README.md',
            version: Buffer.from(readmeDoc.version().encode()).toString('base64'),
            update: Buffer.from(readmeDoc.export({ mode: 'snapshot' })).toString('base64'),
          },
        ],
      }),
    });
    assert.equal(syncRes.status, 200);
    const body = (await syncRes.json()) as { files: Array<{ path: string; version: string; update?: string }> };
    assert.equal(body.files.length, 1);
    assert.equal(body.files[0].path, 'README.md');
    assert.equal(readFileSync(join(root, 'notes', 'README.md'), 'utf8'), 'Home\n* [project1](project1.md)\n');

    // 2. Connect WS client to /v2/live subscribed to README.md
    const ws = new WebSocket(baseWS, { headers: { Authorization: `Bearer ${token}` } });
    const received: Array<Record<string, unknown>> = [];
    await new Promise<void>((resolve, reject) => {
      ws.once('open', () => {
        ws.send(JSON.stringify({ type: 'subscribe', path: 'README.md', name: 'Pablo' }));
      });
      ws.on('message', raw => {
        const msg = JSON.parse(raw.toString()) as Record<string, unknown>;
        received.push(msg);
        if (msg.type === 'subscribed') resolve();
      });
      ws.once('error', reject);
    });

    // 3. External editor modifies README.md on disk -> WS client receives Loro delta live!
    const deltaPromise = new Promise<Record<string, unknown>>(resolve => {
      ws.on('message', raw => {
        const msg = JSON.parse(raw.toString()) as Record<string, unknown>;
        if (msg.type === 'loro' && msg.path === 'README.md') resolve(msg);
      });
    });
    writeFileSync(join(root, 'notes', 'README.md'), 'Home\n* [project1](project1.md)\n* external-item\n', 'utf8');
    workspace.reconcileFromDisk(true);
    const deltaMsg = await deltaPromise;
    assert.equal(typeof deltaMsg.update, 'string');
    readmeDoc.import(Buffer.from(deltaMsg.update as string, 'base64'));
    assert.equal(readmeDoc.getText('content').toString(), 'Home\n* [project1](project1.md)\n* external-item\n');

    ws.close();
  } finally {
    workspace.close();
    server.stopLive();
    await new Promise<void>(resolve => server.close(() => resolve()));
    db.close();
    rmSync(root, { recursive: true, force: true });
  }
});
