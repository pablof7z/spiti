import { mkdtempSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fingerprint, parseConfiguration } from '../src/config.ts';
import { TaskStore } from '../src/task-store.ts';
import { Capture } from '../src/capture.ts';
import type { AgentInput } from '../src/propose.ts';
import type { Propose } from '../src/propose.ts';
import type { Delivery, Update, Voice } from '../src/telegram.ts';

export const body = 'Refill the guest-room water jug';
export const now = 1_800_000_000;

export function fixture(delivery: (text: string) => Delivery = () => 'acknowledged', transcript = '') {
  const directory = mkdtempSync(join(realpathSync(tmpdir()), 'household-pilot-'));
  const path = join(directory, 'tasks.md');
  writeFileSync(path, '# Household tasks\n', { mode: 0o600 });
  const config = parseConfiguration({
    directory, chatId: -1000000035100, botId: 1000000, botUsername: 'fixturebot',
    requesters: [10], confirmers: [10], operators: [10], provider: 'ollama', model: 'test-model',
    approvedFingerprints: [fingerprint(body), fingerprint('Something unclear')],
  });
  const store = new TaskStore(config);
  const outputs: string[] = [];
  const modelInputs: AgentInput[] = [];
  const voiceInputs: Voice[] = [];
  const propose: Propose = async input => {
    modelInputs.push(input);
    const { text } = input;
    if (text === 'The jug is on the shelf.') return { kind: 'ignore' };
    return text === body ? { kind: 'propose', summary: text, owner: 'Sam' } : { kind: 'clarify', reason: 'ambiguous_details' };
  };
  const transcribe = async (voice: Voice) => {
    voiceInputs.push(voice);
    return transcript;
  };
  const bot = new Capture(config, store, propose, async text => { outputs.push(text); return delivery(text); }, transcribe, () => now);
  const brainDumpId = -5550001250;
  const brainDumpOutputs: string[] = [];
  const brainDump = new Capture(config, store, propose, async text => {
    brainDumpOutputs.push(text);
    return delivery(text);
  }, transcribe, () => now, brainDumpId);
  const update = (id: number, text: string, changes: Partial<NonNullable<Update['message']>> = {}): Update => ({
    update_id: id, message: {
      message_id: id, date: text.startsWith('/resume') ? now : now + 1, chat: { id: config.chatId, type: 'supergroup' },
      from: { id: 10, is_bot: false }, text,
      entities: text.startsWith('/') ? [{ type: 'bot_command', offset: 0, length: text.split(' ')[0].length }] : [], ...changes,
    },
  });
  const send = (id: number, text: string, changes?: Partial<NonNullable<Update['message']>>) => bot.handle(update(id, text, changes));
  const sendBrainDump = (id: number, text: string, changes?: Partial<NonNullable<Update['message']>>) =>
    brainDump.handle(update(id, text, { chat: { id: brainDumpId, type: 'group' }, ...changes }));
  return {
    directory, path, config, store, bot, outputs, modelInputs, voiceInputs, update, send, brainDumpOutputs, sendBrainDump,
    close: () => { store.close(); rmSync(directory, { recursive: true, force: true }); },
  };
}
