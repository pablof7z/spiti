import type { Configuration } from './config.ts';

export type Voice = { file_id: string; duration: number; file_size?: number };

export type Update = {
  update_id: number;
  message?: {
    message_id: number;
    date: number;
    chat: { id: number; type: string };
    from?: { id: number; is_bot: boolean; username?: string };
    sender_chat?: unknown;
    text?: string;
    voice?: Voice;
    entities?: { type: string; offset: number; length: number }[];
  };
};

export const maxVoiceSeconds = 120;
const maxVoiceBytes = 4 * 1024 * 1024;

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

type Destination = Pick<Configuration, 'botId' | 'botUsername' | 'chatId'>;

export class Telegram {
  private readonly config: Destination;
  private readonly endpoint: string;
  private readonly fileEndpoint: string;
  private readonly request: typeof fetch;

  constructor(config: Destination, token: string, request: typeof fetch = fetch) {
    if (!/^\d{7,15}:[A-Za-z0-9_-]{30,}$/.test(token) || Number(token.split(':')[0]) !== config.botId) {
      throw new TelegramError(401);
    }
    this.config = config;
    this.endpoint = `https://api.telegram.org/bot${token}/`;
    this.fileEndpoint = `https://api.telegram.org/file/bot${token}/`;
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
    const chat = await this.call<{ id: number; type: string; is_forum?: boolean }>('getChat', { chat_id: this.config.chatId }, 10_000);
    if (chat.id !== this.config.chatId || !['group', 'supergroup'].includes(chat.type) || chat.is_forum === true) {
      throw new TelegramError(403);
    }
  }

  async downloadVoice(voice: Voice): Promise<Buffer> {
    if (!/^[\w-]{1,512}$/.test(voice.file_id) ||
      !Number.isSafeInteger(voice.duration) || voice.duration < 0 || voice.duration > maxVoiceSeconds ||
      (voice.file_size !== undefined && (!Number.isSafeInteger(voice.file_size) ||
        voice.file_size <= 0 || voice.file_size > maxVoiceBytes))) throw new TelegramError(400);

    const file = await this.call<{ file_path?: string; file_size?: number }>('getFile', { file_id: voice.file_id }, 5_000);
    const path = file.file_path;
    if (typeof path !== 'string' || !path.split('/').every(part => /^[\w.-]+$/.test(part) && part !== '.' && part !== '..') ||
      (file.file_size ?? 0) > maxVoiceBytes) throw new TelegramError(400);
    try {
      const response = await this.request(this.fileEndpoint + path, { redirect: 'error', signal: AbortSignal.timeout(8_000) });
      if (!response.ok || !response.body) {
        await response.body?.cancel();
        throw new TelegramError(response.status);
      }
      const chunks: Uint8Array[] = [];
      let size = 0;
      const reader = response.body.getReader();
      try {
        for (;;) {
          const { done, value } = await reader.read();
          if (done) break;
          size += value.byteLength;
          if (size > maxVoiceBytes) throw new TelegramError(400);
          chunks.push(value);
        }
      } finally { await reader.cancel(); }
      if (!size) throw new TelegramError(400);
      return Buffer.concat(chunks, size);
    } catch (error) {
      if (error instanceof TelegramError) throw error;
      throw new TelegramError(0);
    }
  }

  async reply(text: string): Promise<Delivery> {
    try {
      const result = await this.call<{ chat?: { id?: number } }>('sendMessage', {
        chat_id: this.config.chatId,
        text, link_preview_options: { is_disabled: true },
      }, 10_000);
      return result.chat?.id === this.config.chatId ? 'acknowledged' : 'unknown';
    } catch (error) {
      return error instanceof TelegramError && error.code >= 400 && error.code < 500 ? 'failed' : 'unknown';
    }
  }
}
