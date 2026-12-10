import assert from 'node:assert/strict';
import { chmodSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { generateKeyPairSync, sign } from 'node:crypto';
import type { AddressInfo } from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { createAgentHttpServer, type AuditLogEntry } from '../src/api.ts';
import { canonicalSigningPayload, sha256Hex } from '../src/auth.ts';
import type { AgentConfig } from '../src/config.ts';
import type { PeerControlClient } from '../src/peer-client.ts';
import { PiSessionManager } from '../src/pi-manager.ts';
import { AgentStore } from '../src/store.ts';

const mockPiScript = new URL('./mock-pi-rpc.ts', import.meta.url).pathname;
const groupA = '550e8400-e293-41d4-a716-446655440000';
const groupB = '660e8400-e293-41d4-a716-446655440000';

function makePeer() {
  const { publicKey, privateKey } = generateKeyPairSync('ed25519');
  const spki = publicKey.export({ format: 'der', type: 'spki' });
  return { endpointId: spki.subarray(spki.length - 32).toString('hex'), privateKey };
}

test('HTTP REST + SSE streaming, Last-Event-ID replay, idempotency, pause, isolation, and private logs', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'spiti-api-test-'));
  const piBin = join(dir, 'mock-pi.sh');
  writeFileSync(piBin, `#!/bin/sh\nexec "${process.execPath}" "${mockPiScript}" "$@"\n`, { mode: 0o755 });
  chmodSync(piBin, 0o755);

  const store = new AgentStore(join(dir, 'agent.sqlite'));
  const config: AgentConfig = {
    listenHost: '127.0.0.1',
    listenPort: 0,
    stateDbPath: join(dir, 'agent.sqlite'),
    piBin,
    spitiBin: 'spiti',
    idleTimeoutMs: 60_000,
    groups: [
      { groupId: groupA, name: 'Home', peerSocket: join(dir, 'a.sock'), markdownDir: join(dir, 'md-a'), sessionsDir: join(dir, 'sess-a') },
      { groupId: groupB, name: 'Travel', peerSocket: join(dir, 'b.sock'), markdownDir: join(dir, 'md-b'), sessionsDir: join(dir, 'sess-b') },
    ],
  };

  const pablo = makePeer();
  let pabloAuthorized = true;
  const peerClient: PeerControlClient = {
    async verifyPeer(sock, ep) {
      if (!pabloAuthorized || ep !== pablo.endpointId) return { authorized: false };
      const gid = sock.endsWith('a.sock') ? groupA : groupB;
      return { authorized: true, group_id: gid, member_id: 'member-pablo', member_name: 'Pablo' };
    },
    async health() { return { ok: true }; },
  };

  const logs: AuditLogEntry[] = [];
  const pi = new PiSessionManager(store, { piBin, spitiBin: 'spiti', idleTimeoutMs: 60_000 });
  const server = createAgentHttpServer({
    config,
    store,
    peerClient,
    pi,
    log: (entry) => logs.push(entry),
  });

  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', () => resolve()));
  const port = (server.address() as AddressInfo).port;
  const base = `http://127.0.0.1:${port}`;

  async function authedFetch(method: string, path: string, bodyObj?: unknown, groupId = groupA, extraHeaders: Record<string, string> = {}) {
    const rawBody = bodyObj !== undefined ? Buffer.from(JSON.stringify(bodyObj)) : Buffer.alloc(0);
    const ts = String(Math.floor(Date.now() / 1000));
    const payload = canonicalSigningPayload({
      method,
      pathAndQuery: path,
      groupId,
      timestamp: ts,
      bodySha256: sha256Hex(rawBody),
    });
    const sig = sign(null, payload, pablo.privateKey).toString('base64url');
    return fetch(`${base}${path}`, {
      method,
      headers: {
        'x-spiti-group': groupId,
        'x-spiti-endpoint': pablo.endpointId,
        'x-spiti-timestamp': ts,
        'x-spiti-signature': sig,
        ...(bodyObj !== undefined ? { 'content-type': 'application/json' } : {}),
        ...extraHeaders,
      },
      body: bodyObj !== undefined ? rawBody : undefined,
    });
  }

  try {
    // Health probe works without auth.
    const health = await fetch(`${base}/healthz`);
    assert.equal(health.status, 200);

    // Create a session in Group A.
    const createdRes = await authedFetch('POST', `/v1/groups/${groupA}/sessions`, {});
    assert.equal(createdRes.status, 201);
    const session = await createdRes.json() as { id: string; title: string };

    // Group B cannot see Group A's session (strict multi-group isolation).
    const crossGroup = await authedFetch('GET', `/v1/groups/${groupB}/sessions/${session.id}`, undefined, groupB);
    assert.equal(crossGroup.status, 404);

    // Send a prompt with idempotency key.
    const secretPrompt = 'SECRET_HOUSEHOLD_NOTE_CONTENT EDIT_NOTE';
    const send1 = await authedFetch('POST', `/v1/groups/${groupA}/sessions/${session.id}/messages`, {
      client_message_id: 'msg-1',
      text: secretPrompt,
    });
    assert.equal(send1.status, 202);
    const body1 = await send1.json() as { turn_id: string; deduplicated: boolean };
    assert.equal(body1.deduplicated, false);

    // Duplicate retry returns 200 deduplicated without spawning a second turn.
    const sendDup = await authedFetch('POST', `/v1/groups/${groupA}/sessions/${session.id}/messages`, {
      client_message_id: 'msg-1',
      text: secretPrompt,
    });
    assert.equal(sendDup.status, 200);
    const bodyDup = await sendDup.json() as { turn_id: string; deduplicated: boolean };
    assert.equal(bodyDup.deduplicated, true);
    assert.equal(bodyDup.turn_id, body1.turn_id);

    // Wait briefly for mock Pi to finish and verify SSE replay from seq 0 and Last-Event-ID.
    await new Promise((r) => setTimeout(r, 250));
    const ac = new AbortController();
    const sseRes = await fetch(`${base}/v1/groups/${groupA}/sessions/${session.id}/stream`, {
      headers: (() => {
        const ts = String(Math.floor(Date.now() / 1000));
        const p = `/v1/groups/${groupA}/sessions/${session.id}/stream`;
        const sig = sign(null, canonicalSigningPayload({
          method: 'GET',
          pathAndQuery: p,
          groupId: groupA,
          timestamp: ts,
          bodySha256: sha256Hex(Buffer.alloc(0)),
        }), pablo.privateKey).toString('base64url');
        return {
          'x-spiti-group': groupA,
          'x-spiti-endpoint': pablo.endpointId,
          'x-spiti-timestamp': ts,
          'x-spiti-signature': sig,
          'last-event-id': '1',
        };
      })(),
      signal: ac.signal,
    });
    assert.equal(sseRes.status, 200);
    const reader = sseRes.body!.getReader();
    const { value } = await reader.read();
    ac.abort();
    const chunkText = new TextDecoder().decode(value);
    assert.ok(chunkText.includes('event: note_link'));
    assert.ok(chunkText.includes('event: turn_completed'));

    // Pause blocks new messages with 423.
    store.setPaused(groupA, true, 'operator');
    const pausedRes = await authedFetch('POST', `/v1/groups/${groupA}/sessions/${session.id}/messages`, {
      client_message_id: 'msg-2',
      text: 'Should be paused',
    });
    assert.equal(pausedRes.status, 423);
    store.setPaused(groupA, false, 'operator');

    // Unlink revocation denies immediately with 403.
    pabloAuthorized = false;
    const revokedRes = await authedFetch('GET', `/v1/groups/${groupA}/sessions`);
    assert.equal(revokedRes.status, 403);

    // Diagnostic logs must NEVER contain prompt bodies or signatures.
    const serializedLogs = JSON.stringify(logs);
    assert.ok(!serializedLogs.includes('SECRET_HOUSEHOLD_NOTE_CONTENT'));
  } finally {
    pi.shutdownAll();
    server.close();
    store.close();
    rmSync(dir, { recursive: true, force: true });
  }
});
