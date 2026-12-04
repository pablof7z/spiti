import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { symlinkSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { makeFixture } from './fixture.ts';
import { runOperator } from '../src/operator.ts';
import type { Write } from '../src/sync-contract.ts';

test('rotates installation credentials and applies authorization before receipt replay', async t => {
  const f = await makeFixture();
  t.after(() => f.close());
  assert.notEqual(f.a.token, f.b.token);
  const write: Write = { kind: 'write', mutationID: randomUUID(), noteID: randomUUID(),
    base: null, body: 'Private fixture' };
  const saved = await f.send(f.a.token, write);
  assert.equal(saved.status, 200);
  assert.equal((await f.send(undefined, write)).status, 401);
  assert.deepEqual((await f.send('x'.repeat(43), write)).value, { code: 'approval_required' });

  assert.deepEqual(runOperator(f.db, ['revoke', f.a.installationID]), { revoked: true });
  assert.deepEqual((await f.send(f.a.token, write)).value, { code: 'approval_required' });
  assert.equal((await f.send(f.a.token)).status, 401);
  const renewed = runOperator(f.db, ['rotate', f.a.installationID]);
  assert.ok('token' in renewed);
  assert.equal(renewed.installationID, f.a.installationID);
  assert.notEqual(renewed.token, f.a.token);
  assert.deepEqual((await f.send(renewed.token, write)).value.receipt, saved.value.receipt);
  const stored = JSON.stringify(f.db.prepare('SELECT * FROM installation').all());
  assert.equal(stored.includes(renewed.token), false);
});

test('operator runs from the deployed current-release symlink', async t => {
  const f = await makeFixture();
  t.after(() => f.close());
  const release = join(f.directory, 'current');
  symlinkSync(fileURLToPath(new URL('../', import.meta.url)), release, 'dir');
  const result = spawnSync(process.execPath, [
    join(release, 'src/operator.ts'), '--state-dir', f.directory, 'approve',
  ], { encoding: 'utf8' });
  assert.equal(result.status, 0);
  const approved = JSON.parse(result.stdout) as { token: string };
  assert.equal((await f.send(approved.token)).status, 200);
});

test('operator bootstraps a named invite with an approved credential in its fragment', async t => {
  const f = await makeFixture();
  t.after(() => f.close());
  const issued = runOperator(f.db, ['invite', '  María  ']);
  assert.ok('link' in issued && typeof issued.link === 'string');
  const url = new URL(issued.link);
  assert.equal(url.origin + url.pathname, 'https://notes-staging.f7z.io/invite');
  assert.equal(url.search, '');
  const payload = JSON.parse(Buffer.from(url.hash.slice(4), 'base64url').toString('utf8'));
  assert.equal(payload.name, 'María');
  assert.equal((await f.send(payload.credential)).status, 200);
});
