import type { TelegramMessage } from './telegram.ts';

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

export function telegramMessageKey(chatId: number, messageId: number): string {
  return `${chatId}:${messageId}`;
}
