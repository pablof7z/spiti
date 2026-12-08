import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createAssistantMessageEventStream } from '@earendil-works/pi-ai';
import type { AssistantMessage } from '@earendil-works/pi-ai';
import { parseProposal, piProposer } from '../src/propose.ts';

test('Pi proposals are closed, bounded and single-line', () => {
  assert.deepEqual(parseProposal('{"kind":"propose","summary":"Clean the filter"}'), { kind: 'propose', summary: 'Clean the filter' });
  assert.deepEqual(parseProposal('{"kind":"clarify","reason":"missing_summary"}'), { kind: 'clarify', reason: 'missing_summary' });
  for (const value of [
    { kind: 'propose', summary: '- [ ] Another task' }, { kind: 'propose', summary: 'a\nb' },
    { kind: 'propose', summary: 'a'.repeat(161) }, { kind: 'propose', summary: 'Task', path: '/prod' },
    { kind: 'clarify', reason: 'arbitrary text' }, { kind: 'propose', summary: 'Task', owner: null },
  ]) assert.throws(() => parseProposal(JSON.stringify(value)), /invalid_model_output/);
});


test('Pi receives voice provenance and the transcript as structured data', async () => {
  let calls = 0;
  const propose = piProposer('openai', 'gpt-4o-mini', 'offline-test-key', (model, context, options) => {
    calls += 1;
    assert.equal(model.id, 'gpt-4o-mini');
    assert.equal(options?.cacheRetention, 'none');
    assert.equal(context.tools?.length ?? 0, 0);
    const messages = context.messages;
    assert.deepEqual(messages.map(message => message.role).filter(role => role !== 'system'), ['user']);
    for (const message of messages) {
      if (message.role === 'system') assert.deepEqual(message.toolsAdded ?? [], []);
    }
    assert.match(JSON.stringify(messages), /Refill the jug/);
    assert.match(JSON.stringify(messages), /telegram_voice_stt/);
    assert.doesNotMatch(JSON.stringify(messages), /offline-test-key/);
    const empty = { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0 };
    const answer: AssistantMessage = {
      role: 'assistant', content: [{ type: 'text', text: '{"kind":"propose","summary":"Refill the jug"}' }],
      api: model.api, provider: model.provider, model: model.id, stopReason: 'stop', timestamp: Date.now(),
      usage: { ...empty, totalTokens: 0, cost: empty },
    };
    const stream = createAssistantMessageEventStream();
    stream.push({ type: 'start', partial: { ...answer, content: [] } });
    stream.push({ type: 'done', reason: 'stop', message: answer });
    stream.end(answer);
    return stream;
  });
  assert.deepEqual(await propose({ text: 'Please add a task: Refill the jug.', source: 'telegram_voice_stt' }),
    { kind: 'propose', summary: 'Refill the jug' });
  assert.equal(calls, 1);
});
