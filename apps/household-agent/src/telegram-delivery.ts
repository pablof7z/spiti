import type { TelegramMessage } from './telegram.ts';

export const telegramPollMs = 15 * 60_000;

export function telegramText(message: TelegramMessage): string {
  return (message.text ?? message.caption ?? '').trim();
}

export function isExplicitTelegramMessage(message: TelegramMessage, botUsername: string, botId: number): boolean {
  const text = telegramText(message);
  const command = /^\/[a-z0-9_]+(?:@([a-z0-9_]+))?(?=\s|$)/i.exec(text);
  const mentions = text.match(/@[a-z0-9_]+/gi) ?? [];
  return message.reply_to_message?.from?.id === botId
    || Boolean(command && (!command[1] || command[1].toLowerCase() === botUsername))
    || mentions.some((mention) => mention.toLowerCase() === `@${botUsername}`);
}

export function isTelegramControl(message: TelegramMessage, botUsername: string): boolean {
  const command = /^\/(pause|resume|status|stop)(?:@([a-z0-9_]+))?(?=\s|$)/i.exec(telegramText(message));
  return Boolean(command && (!command[2] || command[2].toLowerCase() === botUsername));
}

export function telegramMessageKey(chatId: number, messageId: number): string {
  return `${chatId}:${messageId}`;
}
