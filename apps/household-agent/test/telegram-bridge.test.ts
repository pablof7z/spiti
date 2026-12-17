import assert from 'node:assert/strict';
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import type { GroupConfig, TelegramConfig } from '../src/config.ts';
import { PiSessionManager } from '../src/pi-manager.ts';
import { AgentStore } from '../src/store.ts';
import { TelegramBridge, type TelegramTransport } from '../src/telegram.ts';

const mockPiScript = new URL('./mock-pi-rpc.ts', import.meta.url).pathname;

test('TelegramBridge routes DM, @mention, reply continuation, /new, Brain dump, voice STT, quiet group, pause, and zero legacy tasks.md', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'spiti-tg-test-'));
  const piBin = join(dir, 'mock-pi.sh');
  writeFileSync(piBin, `#!/bin/sh\nexec "${process.execPath}" "${mockPiScript}" "$@"\n`, { mode: 0o755 });
  chmodSync(piBin, 0o755);

  const store = new AgentStore(join(dir, 'agent.sqlite'));
  const group: GroupConfig = {
    groupId: '550e8400-e293-41d4-a716-446655440000',
    name: 'Home',
    peerSocket: join(dir, 'peer.sock'),
    markdownDir: join(dir, 'md'),
    sessionsDir: join(dir, 'sessions'),
  };
  const tgConfig: TelegramConfig = {
    botId: 999,
    botUsername: 'transparent_agent_bot',
    botToken: 'test-token',
    webhookSecret: 'secret-token-value-1234567890123456',
    householdGroupChatId: -1005780982225,
    brainDumpChatId: -5350689487,
    groceryChatIds: [-1006056286750, -4609526642],
    users: [
      { telegramUserId: 101, memberId: 'member-pablo', groupId: group.groupId, isOperator: true },
      { telegramUserId: 102, memberId: 'member-marina', groupId: group.groupId, isOperator: false },
      { telegramUserId: 103, memberId: 'member-eleni', groupId: group.groupId, isOperator: false, captureChatIds: [-1006056286750] },
    ],
  };

  const sent: Array<{ chatId: number; text: string; replyTo?: number; messageId: number }> = [];
  let nextMsgId = 5000;
  const transport: TelegramTransport = {
    async sendMessage(chatId, text, replyTo) {
      const message_id = ++nextMsgId;
      sent.push({ chatId, text, replyTo, messageId: message_id });
      return { message_id };
    },
    async downloadPhoto() { return Buffer.from('fake-jpeg-bytes'); },
    async downloadVoice() {
      return Buffer.from('fake-ogg-bytes');
    },
  };

  const pi = new PiSessionManager(store, { piBin, spitiBin: 'spiti', idleTimeoutMs: 60_000 });
  const bridge = new TelegramBridge({
    config: tgConfig,
    groups: [group],
    store,
    pi,
    transport,
    transcribe: async () => 'EDIT_NOTE add milk to groceries',
  });

  try {
    // 1. Ordinary group conversation stays completely silent.
    await bridge.handleUpdate({
      update_id: 1,
      message: {
        message_id: 10,
        date: 1765280000,
        chat: { id: -1005780982225, type: 'supergroup' },
        from: { id: 101, is_bot: false },
        text: 'What are we having for dinner tonight?',
      },
    });
    assert.equal(sent.length, 0);

    // 2. Unauthorized user is dropped silently.
    await bridge.handleUpdate({
      update_id: 2,
      message: {
        message_id: 11,
        date: 1765280001,
        chat: { id: 777, type: 'private' },
        from: { id: 777, is_bot: false },
        text: 'Hello stranger',
      },
    });
    assert.equal(sent.length, 0);

    // 3. Explicit @mention in Household Mgmt creates a session and replies with updated Spiti+ doc path.
    await bridge.handleUpdate({
      update_id: 3,
      message: {
        message_id: 12,
        date: 1765280002,
        chat: { id: -1005780982225, type: 'supergroup' },
        from: { id: 101, is_bot: false },
        text: '@transparent_agent_bot EDIT_NOTE compare kitchen tiles',
      },
    });
    assert.equal(sent.length, 1);
    assert.ok(sent[0].text.includes('Updated projects/kitchen.md'));
    const sessionsAfterMention = store.listSessions(group.groupId, 'member-pablo');
    assert.equal(sessionsAfterMention.length, 1);
    assert.ok(sessionsAfterMention[0].source_channels.includes('telegram'));

    // 4. Reply to that bot message continues the EXACT same Pi session.
    await bridge.handleUpdate({
      update_id: 4,
      message: {
        message_id: 13,
        date: 1765280003,
        chat: { id: -1005780982225, type: 'supergroup' },
        from: { id: 101, is_bot: false },
        text: 'Add pricing too',
        reply_to_message: { message_id: sent[0].messageId },
      },
    });
    assert.equal(sent.length, 1);
    assert.equal(store.listSessions(group.groupId, 'member-pablo').length, 1);
    assert.equal(store.lookupTelegramRoute(-1005780982225, 13)?.sessionId, sessionsAfterMention[0].id);

    // 5. Duplicate webhook delivery is idempotent (no extra reply).
    await bridge.handleUpdate({
      update_id: 4,
      message: {
        message_id: 13,
        date: 1765280003,
        chat: { id: -1005780982225, type: 'supergroup' },
        from: { id: 101, is_bot: false },
        text: 'Add pricing too',
        reply_to_message: { message_id: sent[0].messageId },
      },
    });
    assert.equal(sent.length, 1);

    // 6. Voice note in Brain dump transcribes and routes into Spiti+ (never legacy tasks.md).
    await bridge.handleUpdate({
      update_id: 5,
      message: {
        message_id: 14,
        date: 1765280004,
        chat: { id: -5350689487, type: 'group' },
        from: { id: 102, is_bot: false },
        voice: { file_id: 'voice-1', duration: 8 },
      },
    });
    assert.equal(sent.length, 2);
    assert.ok(sent[1].text.includes('Updated projects/kitchen.md'));
    assert.equal(store.listSessions(group.groupId, 'member-marina').length, 1);
    assert.equal(existsSync(join(dir, 'tasks.md')), false);

    // 7. /new creates a second distinct session for Pablo.
    await bridge.handleUpdate({
      update_id: 6,
      message: {
        message_id: 15,
        date: 1765280005,
        chat: { id: 101, type: 'private' },
        from: { id: 101, is_bot: false },
        text: '/new Plan summer trip to Crete',
      },
    });
    assert.equal(store.listSessions(group.groupId, 'member-pablo').length, 2);

    // 8. Operator /pause blocks subsequent requests; non-operator /resume is ignored; operator /resume restores.
    await bridge.handleUpdate({
      update_id: 7,
      message: {
        message_id: 16,
        date: 1765280006,
        chat: { id: 101, type: 'private' },
        from: { id: 101, is_bot: false },
        text: '/pause',
      },
    });
    assert.equal(store.getServiceState(group.groupId).paused, true);

    await bridge.handleUpdate({
      update_id: 8,
      message: {
        message_id: 17,
        date: 1765280007,
        chat: { id: 102, type: 'private' },
        from: { id: 102, is_bot: false },
        text: '/resume',
      },
    });
    assert.equal(store.getServiceState(group.groupId).paused, true);

    await bridge.handleUpdate({
      update_id: 9,
      message: {
        message_id: 18,
        date: 1765280008,
        chat: { id: 101, type: 'private' },
        from: { id: 101, is_bot: false },
        text: 'Are you paused?',
      },
    });
    assert.ok(sent.at(-1)?.text.toLowerCase().includes('paused'));

    // Resume and verify grocery chat routes without @mention and instructs groceries.md update.
    await bridge.handleUpdate({
      update_id: 10,
      message: {
        message_id: 19,
        date: 1765280009,
        chat: { id: 101, type: 'private' },
        from: { id: 101, is_bot: false },
        text: '/resume',
      },
    });
    const sentBeforeGrocery = sent.length;
    await bridge.handleUpdate({
      update_id: 11,
      message: {
        message_id: 20,
        date: 1765280010,
        chat: { id: -1006056286750, type: 'supergroup' },
        from: { id: 102, is_bot: false },
        text: 'Olive oil',
      },
    });
    assert.equal(sent.length, sentBeforeGrocery);
    assert.ok(store.lookupTelegramRoute(-1006056286750, 20));

    // The deployed inbox bridge never sends group errors or raw model output.
    tgConfig.inbox = { url: 'https://test.invalid/telegram/inbox', token: 'test-worker' };
    const sentBeforeGroupChecks = sent.length;
    const groupMessage = {
      date: 1765280011,
      chat: { id: -1005780982225, type: 'supergroup' },
      from: { id: 101, is_bot: false },
    };
    await bridge.handleBatch([{ update_id: 21, message: {
      ...groupMessage, message_id: 21, text: '@transparent_agent_bot ERROR: tool unavailable',
    } }]);
    await bridge.handleBatch([{ update_id: 22, message: {
      ...groupMessage, message_id: 22, text: '@transparent_agent_bot',
      voice: { file_id: 'too-long', duration: 301 },
    } }]);
    store.setPaused(group.groupId, true, 'test');
    await bridge.handleBatch([{ update_id: 23, message: {
      ...groupMessage, message_id: 23, text: '@transparent_agent_bot please update the list',
    } }]);
    assert.equal(sent.length, sentBeforeGroupChecks);
    store.setPaused(group.groupId, false, 'test');
    await bridge.handleBatch([{ update_id: 24, message: {
      ...groupMessage, message_id: 24, text: '@transparent_agent_bot EDIT_NOTE compare kitchen tiles',
    } }]);
    assert.equal(sent.at(-1)?.text, 'Updated projects/kitchen.md');

    tgConfig.groceryTopicIds = [1];
    const shoppingMessage = {
      date: 1765280012,
      chat: { id: -1006056286750, type: 'supergroup' },
      from: { id: 103, is_bot: false },
    };
    const sentBeforeCapture = sent.length;
    await bridge.handleBatch([{ update_id: 25, message: {
      ...shoppingMessage, message_id: 25, caption: 'EDIT_NOTE two cans of milk',
    } }]);
    await bridge.handleBatch([{ update_id: 26, message: {
      ...shoppingMessage, message_id: 26, is_topic_message: true, message_thread_id: 5,
      text: '@transparent_agent_bot EDIT_NOTE preserve the shed options',
    } }]);
    await bridge.handleBatch([{ update_id: 27, message: {
      ...shoppingMessage, message_id: 27, chat: { id: 103, type: 'private' }, text: 'Not enabled for DMs',
    } }]);
    const captures = store.listSessions(group.groupId, 'member-eleni');
    assert.equal(captures.length, 2);
    const prompts = captures.map((capture) => readFileSync(capture.pi_session_path, 'utf8'));
    assert.ok(prompts.some((prompt) => prompt.includes('two cans of milk') && prompt.includes('existing /home/groceries note')));
    assert.ok(prompts.some((prompt) => prompt.includes('shed options') && prompt.includes('non-grocery shopping topic')));
    assert.equal(sent.length, sentBeforeCapture);
  } finally {
    pi.shutdownAll();
    store.close();
    rmSync(dir, { recursive: true, force: true });
  }
});
