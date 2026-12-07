import assert from 'node:assert/strict';
import { readFileSync, renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { test } from 'node:test';
import { fingerprint } from '../src/config.ts';
import { TaskStore, workerLock } from '../src/task-store.ts';
import { body, fixture } from './fixture.ts';

test('changed or missing task record preserves work and produces no success reply', async t => {
  const f = fixture(); t.after(f.close);
  await f.send(1, '/resume@fixturebot');
  await f.send(2, `/capture@fixturebot ${body}`);
  const first = f.store.status().proposals[0].id;
  const manual = '# Household tasks\n- [ ] Keep this manual edit\n';
  writeFileSync(f.path, manual);
  await f.send(3, `/confirm@fixturebot ${first}`);
  assert.equal(f.store.proposal(first)?.state, 'conflicted');
  assert.equal(readFileSync(f.path, 'utf8'), manual);
  await f.send(4, `/capture@fixturebot ${body}`);
  const second = f.store.status().proposals[0].id;
  renameSync(f.path, join(f.directory, 'backup.md'));
  await f.send(5, `/confirm@fixturebot ${second}`);
  assert.equal(f.store.proposal(second)?.state, 'failed');
  assert.doesNotMatch(f.outputs.join('\n'), /Saved task/);
});

test('save survives an ambiguous delivery and explicit replay cannot recreate a manually removed task', async t => {
  const f = fixture(text => text.startsWith('Saved task') ? 'unknown' : 'acknowledged'); t.after(f.close);
  await f.send(1, '/resume@fixturebot');
  await f.send(2, `/capture@fixturebot ${body}`);
  const { id } = f.store.status().proposals[0];
  await f.send(3, `/confirm@fixturebot ${id}`);
  assert.equal(f.store.status().proposals[0].resultDelivery, 'unknown');
  assert.match(readFileSync(f.path, 'utf8'), new RegExp(id));
  f.store.pause();
  writeFileSync(f.path, '# Household tasks\n- [ ] Other task\n');
  f.store.resume(0);
  await f.send(3, `/confirm@fixturebot ${id}`);
  await f.send(4, `/confirm@fixturebot ${id}`);
  await f.send(2, `/capture@fixturebot ${body}`);
  assert.equal(f.store.proposal(id)?.state, 'applied');
  assert.equal(readFileSync(f.path, 'utf8'), '# Household tasks\n- [ ] Other task\n');
});

for (const scenario of ['applied', 'failed', 'uncertain'] as const) {
  test(`restart resolves a persisted write intent as ${scenario} without a second write`, async t => {
    const f = fixture(); t.after(f.close);
    await f.send(1, '/resume@fixturebot');
    await f.send(2, `/capture@fixturebot ${body}`);
    const { id } = f.store.status().proposals[0];
    const before = readFileSync(f.path, 'utf8');
    const after = `${before}- [ ] Refill the jug <!-- household-task:${id} -->\n`;
    const proposal = f.store.proposal(id)!;
    const db = new DatabaseSync(join(f.directory, 'pilot.sqlite'));
    db.prepare('UPDATE proposals SET body=? WHERE id=?').run(JSON.stringify({
      ...proposal, state: 'applying', intent: { beforeDigest: fingerprint(before), afterDigest: fingerprint(after), operationId: id },
    }), id);
    db.close();
    const actual = scenario === 'applied' ? after : scenario === 'failed' ? before : `${before}- [ ] Another edit\n`;
    writeFileSync(f.path, actual);
    const restarted = new TaskStore(f.config);
    try {
      restarted.reconcile();
      assert.equal(restarted.proposal(id)?.state, scenario);
      assert.equal(readFileSync(f.path, 'utf8'), actual);
      if (scenario === 'uncertain') {
        assert.equal(restarted.state().paused, true);
        assert.equal(restarted.resume(0), false);
        restarted.closeUncertain(id);
        assert.equal(restarted.proposal(id)?.state, 'uncertain_closed');
        assert.equal(restarted.resume(0), true);
      }
    } finally { restarted.close(); }
  });
}

test('separate SQLite lock excludes another worker and is released on close', t => {
  const f = fixture(); t.after(f.close);
  const release = workerLock(f.directory);
  try { assert.throws(() => workerLock(f.directory), /worker_already_running/); }
  finally { release(); }
  workerLock(f.directory)();
});
