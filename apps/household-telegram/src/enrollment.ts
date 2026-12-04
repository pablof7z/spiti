import { fingerprint, parseConfiguration } from './config.ts';
import type { Configuration } from './config.ts';
import type { Update } from './telegram.ts';

export type Enrollment = {
  botId: number; botUsername: string; owner: string; provider: string; model: string; directory: string;
};

export function enroll(update: Update, setup: Enrollment): Configuration | undefined {
  const message = update.message;
  if (!message || message.chat?.type !== 'supergroup' || message.chat.title !== 'Household Mgmt Staging' ||
    message.chat.is_forum !== true || message.is_topic_message !== true ||
    message.sender_chat !== undefined || !message.from || message.from.is_bot !== false ||
    message.from.username?.toLowerCase() !== setup.owner || !Number.isSafeInteger(message.from.id) ||
    !Number.isSafeInteger(message.message_thread_id) || (message.message_thread_id ?? 0) < 2) return;
  const expected = `/setup@${setup.botUsername}`;
  if (message.text?.trim().toLowerCase() !== expected || !Array.isArray(message.entities) ||
    !message.entities.some(entity => entity?.type === 'bot_command' && entity.offset === 0 && entity.length === expected.length)) return;
  const id = message.from.id;
  return parseConfiguration({
    botId: setup.botId, botUsername: setup.botUsername, chatId: message.chat.id, topicId: message.message_thread_id,
    directory: setup.directory, provider: setup.provider, model: setup.model, requesters: [id], confirmers: [id], operators: [id],
    approvedFingerprints: [
      'Refill the guest-room water jug', 'Ask Sam to check the spare batteries before Friday', 'Put the clean towels in the hall cupboard',
    ].map(fingerprint),
  });
}
