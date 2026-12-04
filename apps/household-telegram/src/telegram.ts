import type { Configuration } from './config.ts';

export type Update = {
  update_id: number;
  message?: {
    message_id: number;
    date: number;
    chat: { id: number; type: string; is_forum?: boolean; title?: string };
    from?: { id: number; is_bot: boolean; username?: string };
    sender_chat?: unknown;
    is_topic_message?: boolean;
    message_thread_id?: number;
    text?: string;
    entities?: { type: string; offset: number; length: number }[];
  };
};

export const generalTopicId = 1;

type Thread = { is_topic_message?: boolean; message_thread_id?: number };

// Without the topic flag, Telegram may still attach a generic reply-thread ID in General.
export function forumTopicId(message: Thread): number | undefined {
  if (message.is_topic_message !== true) return generalTopicId;
  const id = message.message_thread_id;
  return typeof id === 'number' && Number.isSafeInteger(id) && id > 0 ? id : undefined;
}

export type Delivery = 'acknowledged' | 'failed' | 'unknown';
export type Reply = (message: string) => Promise<Delivery>;

export class TelegramError extends Error {
  readonly code: number;
  readonly retryAfter: number;
  constructor(code: number, retryAfter = 0) {
    super(`telegram_${code}`);
    this.code = code;
    this.retryAfter = retryAfter;
  }
}

type Destination = Pick<Configuration, 'botId' | 'botUsername'> & Partial<Pick<Configuration, 'chatId' | 'topicId'>>;

export class Telegram {
  private readonly config: Destination;
  private readonly endpoint: string;
  private readonly request: typeof fetch;

  constructor(config: Destination, token: string, request: typeof fetch = fetch) {
    if (!/^\d{7,15}:[A-Za-z0-9_-]{30,}$/.test(token) || Number(token.split(':')[0]) !== config.botId) {
      throw new TelegramError(401);
    }
    this.config = config;
    this.endpoint = `https://api.telegram.org/bot${token}/`;
    this.request = request;
  }

  private async call<T>(method: string, body: object, timeout: number, signal?: AbortSignal): Promise<T> {
    const deadline = AbortSignal.timeout(timeout);
    try {
      const response = await this.request(this.endpoint + method, {
        method: 'POST', redirect: 'error', headers: { 'content-type': 'application/json' },
        body: JSON.stringify(body), signal: signal ? AbortSignal.any([signal, deadline]) : deadline,
      });
      const payload = await response.json() as { ok?: boolean; result?: T; error_code?: number; parameters?: { retry_after?: number } };
      if (!response.ok || payload.ok !== true || payload.result === undefined) {
        throw new TelegramError(payload.error_code ?? (response.ok ? 503 : response.status), payload.parameters?.retry_after);
      }
      return payload.result;
    } catch (error) {
      if (error instanceof TelegramError) throw error;
      throw new TelegramError(0);
    }
  }

  async preflight(): Promise<void> {
    const bot = await this.call<{ id: number; is_bot: boolean; username?: string }>('getMe', {}, 10_000);
    if (bot.id !== this.config.botId || bot.is_bot !== true || bot.username?.toLowerCase() !== this.config.botUsername) {
      throw new TelegramError(401);
    }
    if (this.config.chatId === undefined) return;
    const chat = await this.call<{ id: number; type: string; title?: string; is_forum?: boolean }>('getChat', { chat_id: this.config.chatId }, 10_000);
    if (chat.id !== this.config.chatId || chat.type !== 'supergroup' || chat.is_forum !== true ||
      chat.title !== 'Household Mgmt Staging') throw new TelegramError(403);
  }

  async reply(text: string): Promise<Delivery> {
    if (this.config.chatId === undefined || this.config.topicId === undefined) return 'failed';
    try {
      const result = await this.call<{ chat?: { id?: number }; message_thread_id?: number; is_topic_message?: boolean }>('sendMessage', {
        chat_id: this.config.chatId,
        ...(this.config.topicId === generalTopicId ? {} : { message_thread_id: this.config.topicId }),
        text, link_preview_options: { is_disabled: true },
      }, 10_000);
      return result.chat?.id === this.config.chatId && forumTopicId(result) === this.config.topicId
        ? 'acknowledged' : 'unknown';
    } catch (error) {
      return error instanceof TelegramError && error.code >= 400 && error.code < 500 ? 'failed' : 'unknown';
    }
  }
}
