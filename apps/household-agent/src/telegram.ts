import { randomUUID, timingSafeEqual } from 'node:crypto';
import type { GroupConfig, TelegramConfig, TelegramUserBinding } from './config.ts';
import type { PiSessionManager } from './pi-manager.ts';
import { sessionFilePath } from './pi-manager.ts';
import type { AgentStore, SessionRecord, TurnSource } from './store.ts';
import { sanitizeSessionTitle } from './store.ts';
import type { VoiceTranscriber } from './transcribe.ts';

export type TelegramVoice = {
  file_id: string;
  duration?: number;
};

export type TelegramMessage = {
  message_id: number;
  date: number;
  chat: { id: number; type: string };
  from?: { id: number; is_bot: boolean };
  sender_chat?: unknown;
  text?: string;
  voice?: TelegramVoice;
  entities?: Array<{ type: string; offset: number; length: number }>;
  reply_to_message?: { message_id: number; from?: { id: number; is_bot?: boolean } };
};

export type TelegramUpdate = {
  update_id: number;
  message?: TelegramMessage;
};

export type TelegramTransport = {
  sendMessage(chatId: number, text: string, replyToMessageId?: number): Promise<{ message_id: number }>;
  downloadVoice(fileId: string): Promise<Buffer>;
};

const MAX_VOICE_SECONDS = 300;
const MAX_TELEGRAM_REPLY = 3900;

export function createTelegramTransport(botToken: string): TelegramTransport {
  const apiBase = `https://api.telegram.org/bot${botToken}`;
  return {
    async sendMessage(chatId: number, text: string, replyToMessageId?: number): Promise<{ message_id: number }> {
      const clipped = text.length > MAX_TELEGRAM_REPLY ? `${text.slice(0, MAX_TELEGRAM_REPLY - 1)}…` : text;
      const res = await fetch(`${apiBase}/sendMessage`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({
          chat_id: chatId,
          text: clipped,
          ...(replyToMessageId ? { reply_to_message_id: replyToMessageId } : {}),
        }),
      });
      if (!res.ok) throw new Error(`telegram_send_failed_${res.status}`);
      const json = await res.json() as { ok?: boolean; result?: { message_id?: number } };
      if (!json.ok || typeof json.result?.message_id !== 'number') {
        throw new Error('telegram_send_invalid_response');
      }
      return { message_id: json.result.message_id };
    },

    async downloadVoice(fileId: string): Promise<Buffer> {
      const infoRes = await fetch(`${apiBase}/getFile`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ file_id: fileId }),
      });
      if (!infoRes.ok) throw new Error(`telegram_getfile_failed_${infoRes.status}`);
      const info = await infoRes.json() as { ok?: boolean; result?: { file_path?: string } };
      const filePath = info.result?.file_path;
      if (!info.ok || !filePath) throw new Error('telegram_file_path_missing');
      const fileRes = await fetch(`https://api.telegram.org/file/bot${botToken}/${filePath}`);
      if (!fileRes.ok) throw new Error(`telegram_download_failed_${fileRes.status}`);
      return Buffer.from(await fileRes.arrayBuffer());
    },
  };
}

export function verifyTelegramSecret(header: string | string[] | undefined, expectedSecret: string): boolean {
  if (typeof header !== 'string') return false;
  const supplied = Buffer.from(header);
  const expected = Buffer.from(expectedSecret);
  return supplied.length === expected.length && timingSafeEqual(supplied, expected);
}

function parseCommand(text: string, botUsername: string): { command: string; argument: string } | null {
  const match = /^\/([a-z0-9_]+)(?:@([a-z0-9_]+))?(?:\s+([\s\S]*))?$/i.exec(text.trim());
  if (!match) return null;
  const targetBot = match[2]?.toLowerCase();
  if (targetBot && targetBot !== botUsername.toLowerCase()) return null;
  return {
    command: match[1].toLowerCase(),
    argument: (match[3] ?? '').trim(),
  };
}

function stripBotMention(text: string, botUsername: string): { mentioned: boolean; cleaned: string } {
  const escaped = botUsername.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const re = new RegExp(`@${escaped}\\b`, 'gi');
  if (!re.test(text)) return { mentioned: false, cleaned: text.trim() };
  return { mentioned: true, cleaned: text.replace(re, '').replace(/\s+/gu, ' ').trim() };
}

export function formatTelegramReply(assistantText: string, editedPaths: string[]): string {
  const body = assistantText.trim() || 'Done.';
  if (editedPaths.length === 0) return body;
  const unique = [...new Set(editedPaths)];
  const suffix = unique.map((p) => `Updated ${p}`).join('\n');
  return `${body}\n\n${suffix}`;
}

export class TelegramBridge {
  private readonly config: TelegramConfig;
  private readonly groupsById: Map<string, GroupConfig>;
  private readonly usersById: Map<number, TelegramUserBinding>;
  private readonly store: AgentStore;
  private readonly pi: PiSessionManager;
  private readonly transport: TelegramTransport;
  private readonly transcribe: VoiceTranscriber;

  constructor(deps: {
    config: TelegramConfig;
    groups: GroupConfig[];
    store: AgentStore;
    pi: PiSessionManager;
    transport: TelegramTransport;
    transcribe: VoiceTranscriber;
  }) {
    this.config = deps.config;
    this.groupsById = new Map(deps.groups.map((g) => [g.groupId.toLowerCase(), g]));
    this.usersById = new Map(deps.config.users.map((u) => [u.telegramUserId, u]));
    this.store = deps.store;
    this.pi = deps.pi;
    this.transport = deps.transport;
    this.transcribe = deps.transcribe;
  }

  async handleUpdate(update: TelegramUpdate): Promise<void> {
    const message = update.message;
    if (!message || message.sender_chat !== undefined || !message.from || message.from.is_bot !== false) {
      return;
    }
    const chatId = message.chat?.id;
    const chatType = message.chat?.type;
    if (!Number.isSafeInteger(chatId) || !Number.isSafeInteger(message.message_id)) return;

    const binding = this.usersById.get(message.from.id);
    if (!binding) return;

    const group = this.groupsById.get(binding.groupId.toLowerCase());
    if (!group) return;

    const isDm = chatType === 'private';
    const isHouseholdGroup = this.config.householdGroupChatId !== undefined && chatId === this.config.householdGroupChatId;
    const isBrainDump = this.config.brainDumpChatId !== undefined && chatId === this.config.brainDumpChatId;
    const isGroceryChat = this.config.groceryChatIds !== undefined && this.config.groceryChatIds.includes(chatId);
    if (!isDm && !isHouseholdGroup && !isBrainDump && !isGroceryChat) {
      return;
    }

    const updateKey = `${this.config.botId}:${chatId}:${message.message_id}`;
    if (this.store.hasTelegramUpdate(updateKey)) return;

    const replyRoute = message.reply_to_message
      ? this.store.lookupTelegramRoute(chatId, message.reply_to_message.message_id)
      : undefined;

    const text = typeof message.text === 'string' ? message.text.trim() : '';
    const parsedCmd = text ? parseCommand(text, this.config.botUsername) : null;
    const mention = text ? stripBotMention(text, this.config.botUsername) : { mentioned: false, cleaned: '' };

    // Quiet ordinary group chat rule: Household Mgmt stays silent unless command, @mention, or reply to bot.
    if (isHouseholdGroup && !parsedCmd && !mention.mentioned && !replyRoute) {
      this.store.recordTelegramUpdate(updateKey, 'ignored', null);
      return;
    }

    // Operator and control commands.
    if (parsedCmd) {
      if (parsedCmd.command === 'pause' || parsedCmd.command === 'resume') {
        if (!binding.isOperator) {
          this.store.recordTelegramUpdate(updateKey, 'blocked', null);
          return;
        }
        const pause = parsedCmd.command === 'pause';
        this.store.setPaused(group.groupId, pause, `telegram:${binding.telegramUserId}`);
        this.store.recordTelegramUpdate(updateKey, 'processed', null);
        await this.transport.sendMessage(
          chatId,
          pause ? `Household agent paused for ${group.name}.` : `Household agent resumed for ${group.name}.`,
          message.message_id,
        );
        return;
      }

      if (parsedCmd.command === 'status') {
        const state = this.store.getServiceState(group.groupId);
        this.store.recordTelegramUpdate(updateKey, 'processed', null);
        await this.transport.sendMessage(
          chatId,
          state.paused
            ? `Household agent is paused (${group.name}).`
            : `Household agent is active (${group.name}).`,
          message.message_id,
        );
        return;
      }

      if (parsedCmd.command === 'stop') {
        const target = replyRoute
          ? this.store.getSession(group.groupId, binding.memberId, replyRoute.sessionId)
          : this.store.findLatestTelegramSession(chatId, group.groupId, binding.memberId);
        const stoppedTurn = target ? await this.pi.stopTurn(target.id) : null;
        this.store.recordTelegramUpdate(updateKey, 'processed', target?.id ?? null);
        await this.transport.sendMessage(
          chatId,
          stoppedTurn ? 'Stopped the running agent turn.' : 'No active agent turn to stop.',
          message.message_id,
        );
        return;
      }
    }

    // Respect pause switch before downloading voice or spawning Pi.
    if (this.store.getServiceState(group.groupId).paused) {
      this.store.recordTelegramUpdate(updateKey, 'paused', null);
      if (isDm || parsedCmd || mention.mentioned || replyRoute) {
        await this.transport.sendMessage(
          chatId,
          'Household agent is currently paused. Ask an operator to run /resume.',
          message.message_id,
        );
      }
      return;
    }

    // Extract prompt text (from voice STT or text/command).
    let promptText = '';
    let source: TurnSource = 'telegram_text';
    if (message.voice) {
      if (typeof message.voice.duration === 'number' && message.voice.duration > MAX_VOICE_SECONDS) {
        this.store.recordTelegramUpdate(updateKey, 'blocked', null);
        await this.transport.sendMessage(chatId, 'Voice note is too long (max 5 minutes).', message.message_id);
        return;
      }
      const audio = await this.transport.downloadVoice(message.voice.file_id);
      const transcript = await this.transcribe(audio);
      promptText = `[Voice note from Telegram] ${transcript}`;
      source = 'telegram_voice';
    } else if (parsedCmd && (parsedCmd.command === 'new' || parsedCmd.command === 'ask')) {
      promptText = parsedCmd.argument;
      if (parsedCmd.command === 'new' && !promptText) {
        const session = this.createNewSession(group, binding.memberId, 'New Telegram session');
        this.store.recordTelegramUpdate(updateKey, 'processed', session.id);
        const sent = await this.transport.sendMessage(chatId, 'Started a new agent session. Reply here with your request.', message.message_id);
        this.store.saveTelegramRoute(chatId, sent.message_id, session.id, group.groupId);
        return;
      }
    } else if (mention.mentioned) {
      promptText = mention.cleaned;
    } else {
      promptText = text;
    }

    if (!promptText) {
      this.store.recordTelegramUpdate(updateKey, 'ignored', null);
      return;
    }

    if (isBrainDump && !promptText.startsWith('[Voice note')) {
      promptText = `[Brain dump note from Telegram] ${promptText}`;
    } else if (isGroceryChat) {
      promptText = `[Grocery list message from Telegram] Update groceries.md via spiti edit (add needed items as unchecked todos under the right section, or check off bought items). Reply briefly confirming what changed.\n\n${promptText}`;
    }

    // Determine target Pi session per multi-session routing contract.
    let session: SessionRecord | undefined;
    const forceNew = parsedCmd?.command === 'new' || (isHouseholdGroup && !replyRoute);
    if (!forceNew && replyRoute) {
      session = this.store.getSession(group.groupId, binding.memberId, replyRoute.sessionId);
    }
    if (!forceNew && !session && (isDm || isBrainDump || isGroceryChat)) {
      session = this.store.findLatestTelegramSession(chatId, group.groupId, binding.memberId);
    }
    if (!session) {
      session = this.createNewSession(group, binding.memberId, sanitizeSessionTitle(promptText));
    }

    const turnId = randomUUID();
    this.store.createTurn({
      id: turnId,
      sessionId: session.id,
      clientMessageId: updateKey,
      source,
    });
    this.store.recordTelegramUpdate(updateKey, 'processed', session.id);
    this.store.saveTelegramRoute(chatId, message.message_id, session.id, group.groupId);

    const result = await this.pi.runTurn({
      session,
      group,
      turnId,
      message: promptText,
    });

    const replyBody = result.status === 'failed'
      ? 'Sorry, the agent encountered an error completing that request.'
      : result.status === 'stopped'
        ? (result.assistantText.trim() ? `${result.assistantText.trim()}\n\n(Stopped)` : 'Stopped.')
        : formatTelegramReply(result.assistantText, result.editedPaths);

    const sent = await this.transport.sendMessage(chatId, replyBody, message.message_id);
    this.store.saveTelegramRoute(chatId, sent.message_id, session.id, group.groupId);
  }

  private createNewSession(group: GroupConfig, ownerMemberId: string, title: string): SessionRecord {
    const id = randomUUID();
    return this.store.createSession({
      id,
      groupId: group.groupId,
      ownerMemberId,
      title,
      piSessionPath: sessionFilePath(group, id),
      sourceChannel: 'telegram',
    });
  }
}
