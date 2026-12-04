import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import test from 'node:test';
import { makeFixture } from './fixture.ts';
import type { ResolveReview, Write } from '../src/sync-contract.ts';

for (const submitted of ['Buy oats\nLater', 'Later']) {
  test(`persists competing text, conditionally resolves, and replays resolution (${submitted})`, async t => {
    const f = await makeFixture();
    t.after(() => f.close());
    const noteID = randomUUID();
    const write = (base: Write['base'], body: string): Write =>
      ({ kind: 'write', noteID, mutationID: randomUUID(), base, body });

    await f.send(f.a.token, write(null, 'Buy milk\nLater'));
    await f.send(f.a.token, write({ revision: 1 }, 'Buy bread\nLater'));
    const conflict = await f.send(f.b.token, write({ revision: 1 }, submitted));
    const review = conflict.value.notes[0].reviews[0];
    assert.equal(review.headText, 'Buy bread\nLater');
    assert.equal(review.submittedText, submitted);
    assert.deepEqual(conflict.value.receipt?.reviewIDs, [review.reviewID]);

    await f.restart();
    assert.deepEqual((await f.send(f.a.token)).value.notes[0].reviews, [review]);
    const resolve: ResolveReview = { kind: 'resolveReview', mutationID: randomUUID(), noteID,
      expectedRevision: 3, reviewID: review.reviewID };
    await f.send(f.a.token, write({ revision: 3 }, 'Buy bread and oats\nLater'));
    assert.equal((await f.send(f.b.token, resolve)).value.code, 'stale_review');
    const fresh = { ...resolve, mutationID: randomUUID(), expectedRevision: 4 };
    const resolution = await f.send(f.b.token, fresh);
    assert.equal(resolution.value.notes[0].body, 'Buy bread and oats\nLater');
    assert.deepEqual(resolution.value.notes[0].reviews, []);
    assert.deepEqual((await f.send(f.b.token, fresh)).value.receipt, resolution.value.receipt);
  });
}
