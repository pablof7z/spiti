import { parseArgs } from 'node:util';
import { Capture } from './capture.ts';
import { loadConfiguration, PilotError } from './config.ts';
import { piProposer } from './propose.ts';
import { TaskStore, workerLock } from './task-store.ts';
import { pollBackoff, Telegram, TelegramError } from './telegram.ts';

async function main(): Promise<void> {
  process.umask(0o077);
  const [mode, ...args] = process.argv.slice(2);
  if (!['run', 'status', 'close-uncertain'].includes(mode)) throw new PilotError('unknown_operator_command');
  const { values } = parseArgs({ args, options: { config: { type: 'string' }, proposal: { type: 'string' } } });
  const config = loadConfiguration(values.config);
  if (mode === 'status') {
    const store = new TaskStore(config, true);
    try { console.log(JSON.stringify(store.status(), null, 2)); } finally { store.close(); }
    return;
  }
  const unlock = workerLock(config.directory);
  try {
    const store = new TaskStore(config);
    try {
      store.reconcile();
      if (mode === 'close-uncertain') {
        if (!values.proposal) throw new PilotError('proposal_reference_required');
        if (store.proposal(values.proposal)?.state === 'uncertain') store.closeUncertain(values.proposal);
        else if (!['applied', 'failed', 'uncertain_closed'].includes(store.proposal(values.proposal)?.state ?? '')) {
          throw new PilotError('paused_uncertain_attempt_required');
        }
        console.log('Attempt reconciled or closed. Check local status before resuming.');
        return;
      }
      const bot = new Telegram(config, process.env.HOUSEHOLD_TELEGRAM_TOKEN ?? '');
      const propose = piProposer(config.provider, config.model, process.env.HOUSEHOLD_MODEL_API_KEY ?? '');
      await bot.preflight();
      if (!store.ready() && !store.state().paused) store.pause();
      const abort = new AbortController();
      process.once('SIGINT', () => abort.abort());
      process.once('SIGTERM', () => abort.abort());
      const capture = new Capture(config, store, propose, text => bot.reply(text));
      const seconds = () => Math.floor(Date.now() / 1000);
      let failures = 0;
      if (seconds() - store.state().lastPoll >= 7 * 86400) store.advance(null, seconds());
      console.log(store.state().paused ? 'Telegram staging poller started in pause.' : 'Telegram staging poller started.');
      while (!abort.signal.aborted) {
        const offset = store.state().offset;
        let updates;
        try { updates = await bot.poll(offset, abort.signal); }
        catch (error) {
          if (abort.signal.aborted) break;
          failures += 1;
          if (failures === 1) console.error(error instanceof TelegramError ? error.message : 'poll_failed');
          try { await pollBackoff(error, failures, abort.signal); }
          catch (backoff) { if (!abort.signal.aborted) throw backoff; }
          continue;
        }
        failures = 0;
        for (const update of updates) {
          if (abort.signal.aborted) break;
          await capture.handle(update);
          store.advance(update.update_id + 1, seconds());
        }
        if (updates.length === 0) store.advance(null, seconds());
      }
    } finally { store.close(); }
  } finally { unlock(); }
}

main().catch(error => {
  console.error(error instanceof PilotError || error instanceof TelegramError ? error.message : 'pilot_start_or_runtime_failed');
  process.exitCode = 1;
});
