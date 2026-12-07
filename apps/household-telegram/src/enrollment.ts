import { fingerprint, parseConfiguration } from './config.ts';
import type { Configuration } from './config.ts';
import { forumTopicId } from './telegram.ts';
import type { Update } from './telegram.ts';

export type Enrollment = {
  botId: number; botUsername: string; chatId: number; owner: string; provider: string; model: string; directory: string;
};

export function enroll(update: Update, setup: Enrollment): Configuration | undefined {
  const message = update.message;
  if (!message || message.chat?.type !== 'supergroup' || message.chat.id !== setup.chatId ||
    message.chat.is_forum !== true ||
    message.sender_chat !== undefined || !message.from || message.from.is_bot !== false ||
    message.from.username?.toLowerCase() !== setup.owner || !Number.isSafeInteger(message.from.id)) return;
  const topicId = forumTopicId(message);
  if (topicId === undefined) return;
  const expected = `/setup@${setup.botUsername}`;
  if (message.text?.trim().toLowerCase() !== expected || !Array.isArray(message.entities) ||
    !message.entities.some(entity => entity?.type === 'bot_command' && entity.offset === 0 && entity.length === expected.length)) return;
  const id = message.from.id;
  return parseConfiguration({
    botId: setup.botId, botUsername: setup.botUsername, chatId: message.chat.id, topicId,
    directory: setup.directory, provider: setup.provider, model: setup.model, requesters: [id], confirmers: [id], operators: [id],
    approvedFingerprints: [
      'Refill the guest-room water jug', 'Ask Sam to check the spare batteries before Friday', 'Put the clean towels in the hall cupboard',
    ].map(fingerprint),
  });
}
