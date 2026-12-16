import { readFileSync } from 'node:fs';
import { createTelegramInbox, type InboxConfig } from './telegram-inbox.ts';

const config = JSON.parse(readFileSync(process.argv[2], 'utf8')) as InboxConfig & {
  stateDbPath: string;
  listenPort: number;
};
if (!config.workerToken || !config.webhookSecret || config.workerToken === config.webhookSecret
  || !config.botUsername || !Number.isSafeInteger(config.botId) || !config.chatIds.length || !config.userIds.length) {
  throw new Error('Invalid Telegram inbox configuration');
}
const inbox = createTelegramInbox(config.stateDbPath, config);
inbox.server.listen(config.listenPort, '127.0.0.1', () => console.log('Telegram inbox listening'));
process.on('SIGTERM', () => inbox.close());
process.on('SIGINT', () => inbox.close());
