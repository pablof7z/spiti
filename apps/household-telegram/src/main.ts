import { existsSync, lstatSync, realpathSync, writeFileSync } from 'node:fs';
import { dirname, isAbsolute, resolve } from 'node:path';
import { parseArgs } from 'node:util';
import { Capture } from './capture.ts';
import { loadConfiguration, PilotError } from './config.ts';
import type { Configuration } from './config.ts';
import { enroll } from './enrollment.ts';
import { piProposer } from './propose.ts';
import { TaskStore, workerLock } from './task-store.ts';
import { Telegram, TelegramError } from './telegram.ts';
import { transcribe } from './transcribe.ts';
import { webhook } from './webhook.ts';

async function main(): Promise<void> {
  process.umask(0o077);
  const [mode, ...args] = process.argv.slice(2);
  if (!['run', 'status', 'close-uncertain'].includes(mode)) throw new PilotError('unknown_operator_command');
  const { values } = parseArgs({ args, options: { config: { type: 'string' }, proposal: { type: 'string' } } });
  const path = values.config;
  if (!path || !isAbsolute(path)) throw new PilotError('absolute_config_path_required');
  const config = existsSync(path) ? loadConfiguration(path) : undefined;
  if (mode === 'status') {
    if (!config) { console.log('Awaiting setup.'); return; }
    const store = new TaskStore(config, true);
    try { console.log(JSON.stringify(store.status(), null, 2)); } finally { store.close(); }
    return;
  }
  const directory = config?.directory ?? dirname(resolve(path));
  const info = lstatSync(directory);
  if (!info.isDirectory() || (info.mode & 0o077) !== 0 || realpathSync(directory) !== directory ||
    (process.getuid && info.uid !== process.getuid())) throw new PilotError('unsafe_task_directory');
  const unlock = workerLock(directory);
  let store: TaskStore | undefined;
  try {
    if (mode === 'close-uncertain') {
      if (!config || !values.proposal) throw new PilotError('proposal_reference_required');
      store = new TaskStore(config);
      store.reconcile();
      if (store.proposal(values.proposal)?.state === 'uncertain') store.closeUncertain(values.proposal);
      else if (!['applied', 'failed', 'uncertain_closed'].includes(store.proposal(values.proposal)?.state ?? '')) {
        throw new PilotError('paused_uncertain_attempt_required');
      }
      console.log('Attempt reconciled or closed. Check local status before resuming.');
      return;
    }
    const token = process.env.HOUSEHOLD_TELEGRAM_TOKEN ?? '';
    const brainDump = process.env.HOUSEHOLD_BRAIN_DUMP_CHAT_ID;
    const brainDumpId = brainDump ? Number(brainDump) : undefined;
    if (brainDumpId !== undefined && (!Number.isSafeInteger(brainDumpId) || brainDumpId >= 0)) {
      throw new PilotError('invalid_brain_dump_chat');
    }
    const enrollment = {
      botId: Number(process.env.HOUSEHOLD_BOT_ID), botUsername: (process.env.HOUSEHOLD_BOT_USERNAME ?? '').toLowerCase(),
      chatId: Number(process.env.HOUSEHOLD_ENROLL_CHAT_ID),
      owner: (process.env.HOUSEHOLD_ENROLL_OWNER ?? '').toLowerCase(), directory,
      provider: process.env.HOUSEHOLD_PROVIDER ?? 'ollama', model: process.env.HOUSEHOLD_MODEL ?? 'qwen2.5:1.5b',
    };
    const routes = new Map<number, Capture>();
    const activate = async (target: Configuration, persist: boolean) => {
      if (brainDumpId === target.chatId || (brainDumpId !== undefined && target.provider !== 'ollama')) {
        throw new PilotError('invalid_brain_dump_configuration');
      }
      const chatIds = brainDumpId === undefined ? [target.chatId] : [target.chatId, brainDumpId];
      const destinations = chatIds.map(chatId => ({ chatId, bot: new Telegram({ ...target, chatId }, token) }));
      await Promise.all(destinations.map(({ bot }) => bot.preflight()));
      const propose = piProposer(target.provider, target.model, process.env.HOUSEHOLD_MODEL_API_KEY ?? '');
      if (persist) writeFileSync(path, `${JSON.stringify(target, null, 2)}\n`, { flag: 'wx', mode: 0o600 });
      store = new TaskStore(target);
      store.reconcile();
      if (!store.ready() && !store.state().paused) store.pause();
      for (const { chatId, bot } of destinations) {
        routes.set(chatId, new Capture(target, store, propose, text => bot.reply(text),
          async voice => transcribe(await bot.downloadVoice(voice)), undefined, chatId));
      }
      if (persist) await destinations[0].bot.reply(`Group configured. The pilot is paused. Use /resume@${target.botUsername} to start.`);
    };
    if (config) await activate(config, false);
    else {
      if (!Number.isSafeInteger(enrollment.chatId) || enrollment.chatId >= 0 ||
        !/^[a-z0-9_]{5,32}$/.test(enrollment.owner) || !/^[a-z0-9_]{5,32}$/.test(enrollment.botUsername)) {
        throw new PilotError('enrollment_configuration_required');
      }
      await new Telegram(enrollment, token).preflight();
    }
    const server = webhook(process.env.HOUSEHOLD_WEBHOOK_SECRET ?? '', async update => {
      if (routes.size) {
        const chatId = update.message?.chat?.id;
        if (typeof chatId === 'number') await routes.get(chatId)?.handle(update);
        return;
      }
      const target = enroll(update, enrollment);
      if (target) {
        try { await activate(target, true); }
        catch (error) {
          if (existsSync(path) && !routes.size) setImmediate(() => process.kill(process.pid, 'SIGTERM'));
          throw error;
        }
      }
    }, () => routes.size > 0);
    const port = Number(process.env.HOUSEHOLD_WEBHOOK_PORT ?? 3417);
    if (!Number.isInteger(port) || port < 1024 || port > 65535) throw new PilotError('invalid_webhook_port');
    const stopped = new Promise<void>((done, reject) => {
      server.once('error', reject);
      server.once('close', done);
    });
    server.listen(port, '127.0.0.1', () => console.log('Telegram webhook ready.'));
    process.once('SIGINT', () => server.close());
    process.once('SIGTERM', () => server.close());
    await stopped;
  } finally { store?.close(); unlock(); }
}

main().catch(error => {
  console.error(error instanceof PilotError || error instanceof TelegramError ? error.message : 'pilot_start_or_runtime_failed');
  process.exitCode = 1;
});
