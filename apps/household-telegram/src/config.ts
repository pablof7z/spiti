import { createHash } from 'node:crypto';
import { lstatSync, readFileSync, realpathSync } from 'node:fs';
import { isAbsolute, relative, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

export class PilotError extends Error {}

export type Configuration = {
  botId: number;
  botUsername: string;
  chatId: number;
  topicId: number;
  requesters: number[];
  confirmers: number[];
  operators: number[];
  provider: string;
  model: string;
  approvedFingerprints: string[];
  directory: string;
};

const repository = fileURLToPath(new URL('../../../', import.meta.url));
const fields = [
  'botId', 'botUsername', 'chatId', 'topicId', 'requesters', 'confirmers',
  'operators', 'provider', 'model', 'approvedFingerprints', 'directory',
];

export function fingerprint(value: string | Buffer): string {
  return createHash('sha256').update(value).digest('hex');
}

function integer(value: unknown, positive: boolean): number {
  if (typeof value !== 'number' || !Number.isSafeInteger(value) || (positive ? value < 1 : value >= 0)) {
    throw new PilotError('invalid_telegram_id');
  }
  return value;
}

function roles(value: unknown): number[] {
  if (!Array.isArray(value) || value.length === 0) throw new PilotError('invalid_role_members');
  return [...new Set(value.map(id => integer(id, true)))].sort((a, b) => a - b);
}

function identifier(value: unknown): string {
  if (typeof value !== 'string' || !/^[\w.:-][\w./:-]{0,127}$/.test(value)) {
    throw new PilotError('invalid_provider_or_model');
  }
  return value;
}

function isInside(parent: string, child: string): boolean {
  const path = relative(parent, child);
  return path === '' || (path !== '..' && !path.startsWith(`..${sep}`) && !isAbsolute(path));
}

export function parseConfiguration(input: unknown): Configuration {
  if (!input || typeof input !== 'object' || Array.isArray(input)) throw new PilotError('invalid_configuration');
  const value = input as Record<string, unknown>;
  if (Object.keys(value).sort().join() !== fields.toSorted().join()) throw new PilotError('invalid_configuration_fields');
  if (typeof value.botUsername !== 'string' || !/^[a-zA-Z0-9_]{5,32}$/.test(value.botUsername)) {
    throw new PilotError('invalid_bot_username');
  }
  if (!Array.isArray(value.approvedFingerprints) || value.approvedFingerprints.length === 0 ||
    value.approvedFingerprints.some(item => typeof item !== 'string' || !/^[a-f0-9]{64}$/.test(item))) {
    throw new PilotError('invalid_fixture_fingerprints');
  }
  if (typeof value.directory !== 'string' || !isAbsolute(value.directory)) throw new PilotError('invalid_staging_directory');
  const directory = resolve(value.directory);
  const stat = lstatSync(directory);
  if (!stat.isDirectory() || realpathSync(directory) !== directory || isInside(repository, directory) ||
    (stat.mode & 0o077) !== 0 || (process.getuid && stat.uid !== process.getuid())) {
    throw new PilotError('unsafe_staging_directory');
  }
  const topicId = integer(value.topicId, true);
  if (topicId === 1) throw new PilotError('named_topic_required');
  const chatId = integer(value.chatId, false);
  return {
    botId: integer(value.botId, true), botUsername: value.botUsername.toLowerCase(), chatId, topicId,
    requesters: roles(value.requesters), confirmers: roles(value.confirmers), operators: roles(value.operators),
    provider: identifier(value.provider), model: identifier(value.model),
    approvedFingerprints: [...new Set(value.approvedFingerprints as string[])].sort(), directory,
  };
}

export function loadConfiguration(path: string | undefined): Configuration {
  if (!path || !isAbsolute(path)) throw new PilotError('absolute_config_path_required');
  try {
    const info = lstatSync(path);
    if (!info.isFile() || (info.mode & 0o077) !== 0 || (process.getuid && info.uid !== process.getuid())) {
      throw new PilotError('private_config_file_required');
    }
    return parseConfiguration(JSON.parse(readFileSync(path, 'utf8')));
  } catch (error) {
    if (error instanceof PilotError) throw error;
    throw new PilotError('configuration_unavailable');
  }
}
