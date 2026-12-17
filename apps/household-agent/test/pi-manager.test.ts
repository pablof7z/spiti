import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import type { GroupConfig } from '../src/config.ts';
import { PiSessionManager, readPiTranscript, sessionFilePath } from '../src/pi-manager.ts';
import { AgentStore } from '../src/store.ts';

const mockPiScript = new URL('./mock-pi-rpc.ts', import.meta.url).pathname;

// Wrapper script so `spawn(piBin, args)` invokes node on mock-pi-rpc.ts.
import { chmodSync, writeFileSync } from 'node:fs';

function createMockPiBin(dir: string): string {
  const wrapper = join(dir, 'mock-pi.sh');
  writeFileSync(wrapper, `#!/bin/sh\nexec "${process.execPath}" "${mockPiScript}" "$@"\n`, { mode: 0o755 });
  chmodSync(wrapper, 0o755);
  return wrapper;
}

test('PiSessionManager streams strict-LF JSONL, detects spiti edit note links, and supports abort', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'spiti-pi-test-'));
  try {
    const store = new AgentStore(join(dir, 'agent.sqlite'));
    const group: GroupConfig = {
      groupId: '550e8400-e293-41d4-a716-446655440000',
      name: 'Home',
      peerSocket: join(dir, 'peer.sock'),
      markdownDir: join(dir, 'md'),
      sessionsDir: join(dir, 'sessions'),
    };
    const pi = new PiSessionManager(store, {
      piBin: createMockPiBin(dir),
      spitiBin: 'spiti',
      idleTimeoutMs: 60_000,
    });

    const session = store.createSession({
      id: 'sess-1',
      groupId: group.groupId,
      ownerMemberId: 'member-pablo',
      title: 'Kitchen research',
      piSessionPath: sessionFilePath(group, 'sess-1'),
      sourceChannel: 'app',
    });

    const seenEvents: string[] = [];
    const unsub = pi.subscribe(session.id, (evt) => seenEvents.push(evt.event_type));

    store.createTurn({ id: 't1', sessionId: session.id, clientMessageId: 'cm-1', source: 'app' });
    const result = await pi.runTurn({
      session,
      group,
      turnId: 't1',
      message: 'Please EDIT_NOTE kitchen',
    });

    assert.equal(result.status, 'completed');
    assert.deepEqual(result.editedPaths, ['projects/kitchen.md']);
    assert.ok(result.assistantText.includes('Echo[sess-1/home]'));
    assert.ok(!result.assistantText.includes(group.groupId));
    assert.ok(seenEvents.includes('text_delta'));
    assert.ok(seenEvents.includes('note_link'));
    assert.ok(seenEvents.includes('turn_completed'));

    // Transcript persisted to Pi JSONL file and readable.
    const transcript = readPiTranscript(session.pi_session_path);
    assert.equal(transcript.length, 2);
    assert.equal(transcript[0].role, 'user');
    assert.equal(transcript[1].role, 'assistant');

    // Abort in-flight slow turn cleanly.
    store.createTurn({ id: 't2', sessionId: session.id, clientMessageId: 'cm-2', source: 'app' });
    const slowPromise = pi.runTurn({
      session,
      group,
      turnId: 't2',
      message: 'SLOW_STREAM test',
    });
    await new Promise((r) => setTimeout(r, 80));
    const stoppedId = await pi.stopTurn(session.id);
    assert.equal(stoppedId, 't2');
    const slowResult = await slowPromise;
    assert.equal(slowResult.status, 'stopped');

    unsub();
    pi.shutdownAll();
    store.close();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('readPiTranscript extracts created/applied/deleted paths and normalizes leading slashes', () => {
  const dir = mkdtempSync(join(tmpdir(), 'spiti-pi-transcript-'));
  try {
    const file = join(dir, 'sess.jsonl');
    const payload = {
      ok: true,
      results: [
        { path: '/groceries.md', status: 'applied' },
        { path: 'groceries/buy-olive-oil/identify-distributors.md', status: 'created' },
        { path: 'groceries/buy-cheese.md', status: 'deleted' },
      ],
    };
    writeFileSync(
      file,
      [
        JSON.stringify({ id: 'u1', role: 'user', content: 'Update groceries' }),
        JSON.stringify({
          id: 't1',
          role: 'toolResult',
          toolName: 'bash',
          content: [{ type: 'text', text: JSON.stringify(payload) }],
        }),
        JSON.stringify({ id: 'a1', role: 'assistant', content: 'Updated groceries.' }),
      ].join('\n'),
    );
    const items = readPiTranscript(file);
    assert.equal(items.length, 2);
    assert.deepEqual(items[1].edited_paths, [
      'groceries.md',
      'groceries/buy-olive-oil/identify-distributors.md',
      'groceries/buy-cheese.md',
    ]);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
