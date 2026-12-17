import { lstatSync, readFileSync } from 'node:fs';
import { isAbsolute, resolve } from 'node:path';

export class AgentError extends Error {
  readonly code: string;
  readonly status: number;

  constructor(code: string, message?: string, status = 400) {
    super(message ?? code);
    this.code = code;
    this.status = status;
  }
}

export type GroupConfig = {
  groupId: string;
  name: string;
  peerSocket: string;
  markdownDir: string;
  sessionsDir: string;
};

export type TelegramUserBinding = {
  telegramUserId: number;
  memberId: string;
  groupId: string;
  isOperator: boolean;
  captureChatIds?: number[];
};

export type TelegramConfig = {
  botId: number;
  botUsername: string;
  botToken: string;
  webhookSecret: string;
  householdGroupChatId?: number;
  brainDumpChatId?: number;
  groceryChatIds?: number[];
  groceryTopicIds?: number[];
  channelAuthors?: Record<string, number>;
  inbox?: { url: string; token: string };
  whisperBin?: string;
  whisperModel?: string;
  ffmpegBin?: string;
  users: TelegramUserBinding[];
};

export type AgentConfig = {
  listenHost: string;
  listenPort: number;
  stateDbPath: string;
  piBin: string;
  spitiBin: string;
  idleTimeoutMs: number;
  groups: GroupConfig[];
  telegram?: TelegramConfig;
};

const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function assertAbsolutePath(value: unknown, field: string): string {
  if (typeof value !== 'string' || !isAbsolute(value)) {
    throw new AgentError('invalid_config', `${field} must be an absolute path`);
  }
  return resolve(value);
}

function optionalTelegramIds(value: unknown, field: string): number[] | undefined {
  if (value === undefined) return undefined;
  if (!Array.isArray(value) || !value.length || !value.every(Number.isSafeInteger)) {
    throw new AgentError('invalid_config', `${field} must be a non-empty array of Telegram IDs`);
  }
  return value;
}

function assertNonEmptyString(value: unknown, field: string): string {
  if (typeof value !== 'string' || value.trim().length === 0) {
    throw new AgentError('invalid_config', `${field} must be a non-empty string`);
  }
  return value.trim();
}

export function parseConfig(raw: unknown, env: NodeJS.ProcessEnv = process.env): AgentConfig {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new AgentError('invalid_config', 'configuration root must be an object');
  }
  const obj = raw as Record<string, unknown>;
  const listenHost = typeof obj.listenHost === 'string' && obj.listenHost.trim() ? obj.listenHost.trim() : '127.0.0.1';
  const listenPort = typeof obj.listenPort === 'number' && Number.isInteger(obj.listenPort) && obj.listenPort >= 0 && obj.listenPort <= 65535
    ? obj.listenPort
    : 3420;
  const stateDbPath = assertAbsolutePath(obj.stateDbPath, 'stateDbPath');
  const piBin = typeof obj.piBin === 'string' && obj.piBin.trim() ? obj.piBin.trim() : 'pi';
  const spitiBin = typeof obj.spitiBin === 'string' && obj.spitiBin.trim() ? obj.spitiBin.trim() : 'spiti';
  const idleTimeoutMs = typeof obj.idleTimeoutMs === 'number' && obj.idleTimeoutMs >= 5_000
    ? obj.idleTimeoutMs
    : 15 * 60 * 1000;

  if (!Array.isArray(obj.groups) || obj.groups.length === 0) {
    throw new AgentError('invalid_config', 'groups must be a non-empty array');
  }

  const seenGroups = new Set<string>();
  const groups: GroupConfig[] = obj.groups.map((item, idx) => {
    if (!item || typeof item !== 'object' || Array.isArray(item)) {
      throw new AgentError('invalid_config', `groups[${idx}] must be an object`);
    }
    const g = item as Record<string, unknown>;
    const groupId = assertNonEmptyString(g.groupId, `groups[${idx}].groupId`);
    if (!uuidPattern.test(groupId) || seenGroups.has(groupId.toLowerCase())) {
      throw new AgentError('invalid_config', `groups[${idx}].groupId must be a unique UUID`);
    }
    seenGroups.add(groupId.toLowerCase());
    return {
      groupId,
      name: assertNonEmptyString(g.name, `groups[${idx}].name`),
      peerSocket: assertAbsolutePath(g.peerSocket, `groups[${idx}].peerSocket`),
      markdownDir: assertAbsolutePath(g.markdownDir, `groups[${idx}].markdownDir`),
      sessionsDir: assertAbsolutePath(g.sessionsDir, `groups[${idx}].sessionsDir`),
    };
  });

  let telegram: TelegramConfig | undefined;
  if (obj.telegram !== undefined && obj.telegram !== null) {
    if (typeof obj.telegram !== 'object' || Array.isArray(obj.telegram)) {
      throw new AgentError('invalid_config', 'telegram must be an object');
    }
    const t = obj.telegram as Record<string, unknown>;
    const botId = Number(t.botId);
    if (!Number.isSafeInteger(botId) || botId < 1) {
      throw new AgentError('invalid_config', 'telegram.botId must be a positive integer');
    }
    const botUsername = assertNonEmptyString(t.botUsername, 'telegram.botUsername').toLowerCase();
    const botToken = (typeof t.botToken === 'string' && t.botToken.trim()) || env.TELEGRAM_BOT_TOKEN?.trim() || '';
    const webhookSecret = (typeof t.webhookSecret === 'string' && t.webhookSecret.trim()) || env.TELEGRAM_WEBHOOK_SECRET?.trim() || '';
    if (!botToken || !webhookSecret) {
      throw new AgentError('invalid_config', 'telegram botToken and webhookSecret are required');
    }
    if (!Array.isArray(t.users) || t.users.length === 0) {
      throw new AgentError('invalid_config', 'telegram.users must be a non-empty array');
    }
    const users: TelegramUserBinding[] = t.users.map((u, idx) => {
      if (!u || typeof u !== 'object' || Array.isArray(u)) {
        throw new AgentError('invalid_config', `telegram.users[${idx}] must be an object`);
      }
      const rec = u as Record<string, unknown>;
      const telegramUserId = Number(rec.telegramUserId);
      if (!Number.isSafeInteger(telegramUserId) || telegramUserId < 1) {
        throw new AgentError('invalid_config', `telegram.users[${idx}].telegramUserId invalid`);
      }
      const memberId = assertNonEmptyString(rec.memberId, `telegram.users[${idx}].memberId`);
      const groupId = assertNonEmptyString(rec.groupId, `telegram.users[${idx}].groupId`);
      if (!seenGroups.has(groupId.toLowerCase())) {
        throw new AgentError('invalid_config', `telegram.users[${idx}].groupId not found in groups`);
      }
      return {
        telegramUserId,
        memberId,
        groupId,
        isOperator: rec.isOperator === true,
        captureChatIds: optionalTelegramIds(rec.captureChatIds, `telegram.users[${idx}].captureChatIds`),
      };
    });
    const groceryChatIds = Array.isArray(t.groceryChatIds)
      ? t.groceryChatIds.filter((id): id is number => typeof id === 'number' && Number.isSafeInteger(id))
      : undefined;
    let inbox: TelegramConfig['inbox'];
    if (t.inbox !== undefined) {
      const settings = t.inbox as Record<string, unknown> | null;
      const url = new URL(assertNonEmptyString(settings?.url, 'telegram.inbox.url'));
      if (url.protocol !== 'https:' || url.username || url.password || url.search || url.hash
        || url.pathname !== '/telegram/inbox') {
        throw new AgentError('invalid_config', 'telegram.inbox.url must be an HTTPS inbox URL');
      }
      inbox = { url: url.href, token: assertNonEmptyString(settings?.token, 'telegram.inbox.token') };
    }
    telegram = {
      botId,
      botUsername,
      botToken,
      webhookSecret,
      householdGroupChatId: typeof t.householdGroupChatId === 'number' ? t.householdGroupChatId : undefined,
      brainDumpChatId: typeof t.brainDumpChatId === 'number' ? t.brainDumpChatId : undefined,
      groceryChatIds: groceryChatIds && groceryChatIds.length > 0 ? groceryChatIds : undefined,
      groceryTopicIds: optionalTelegramIds(t.groceryTopicIds, 'telegram.groceryTopicIds'),
      channelAuthors: t.channelAuthors as TelegramConfig['channelAuthors'],
      inbox,
      whisperBin: typeof t.whisperBin === 'string' ? t.whisperBin : undefined,
      whisperModel: typeof t.whisperModel === 'string' ? t.whisperModel : undefined,
      ffmpegBin: typeof t.ffmpegBin === 'string' ? t.ffmpegBin : undefined,
      users,
    };
  }

  return {
    listenHost,
    listenPort,
    stateDbPath,
    piBin,
    spitiBin,
    idleTimeoutMs,
    groups,
    telegram,
  };
}

export function loadConfigFile(configPath: string, env: NodeJS.ProcessEnv = process.env): AgentConfig {
  const resolved = assertAbsolutePath(configPath, 'configPath');
  const info = lstatSync(resolved);
  if (!info.isFile()) {
    throw new AgentError('invalid_config', 'config path must be a regular file');
  }
  const parsed = JSON.parse(readFileSync(resolved, 'utf8')) as unknown;
  return parseConfig(parsed, env);
}
