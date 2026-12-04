import { fingerprint } from './config.ts';
import type { Configuration } from './config.ts';
import { describeTask, TaskStore } from './task-store.ts';
import type { Propose, Task } from './propose.ts';
import { forumTopicId } from './telegram.ts';
import type { Reply, Update } from './telegram.ts';

const reference = /^[a-f0-9]{32}$/;
const commands = /^(\/capture|\/confirm|\/decline|\/pause|\/resume|\/setup)@([\w]+)$/i;
const savedText = (id: string) => `Saved task ${id} in the staging record.`;

export class Capture {
  private readonly config: Configuration;
  private readonly store: TaskStore;
  private readonly propose: Propose;
  private readonly reply: Reply;
  private readonly seconds: () => number;
  private readonly started: number;

  constructor(config: Configuration, store: TaskStore, propose: Propose, reply: Reply, seconds = () => Math.floor(Date.now() / 1000)) {
    this.config = config;
    this.store = store;
    this.propose = propose;
    this.reply = reply;
    this.seconds = seconds;
    this.started = seconds();
  }

  async handle(update: Update): Promise<void> {
    const message = update.message;
    const config = this.config;
    if (!message || message.chat?.id !== config.chatId || message.chat.type !== 'supergroup' ||
      message.chat.is_forum !== true || forumTopicId(message) !== config.topicId ||
      message.sender_chat !== undefined || !message.from || message.from.is_bot !== false ||
      !Number.isSafeInteger(message.from.id) || !Number.isSafeInteger(message.message_id) || message.message_id < 1 ||
      !Number.isSafeInteger(message.date) || typeof message.text !== 'string' || !Array.isArray(message.entities)) return;
    const tag = message.entities.find(entity => entity?.type === 'bot_command' && entity.offset === 0);
    if (!tag || !Number.isInteger(tag.length) || tag.length < 1) return;
    const command = commands.exec(message.text.slice(0, tag.length));
    const suffix = message.text.slice(tag.length);
    if (!command || command[2].toLowerCase() !== config.botUsername || (suffix && !/^\s/u.test(suffix))) return;
    const kind = command[1].slice(1).toLowerCase();
    const actor = message.from.id;
    const key = `${config.botId}:${config.chatId}:${message.message_id}`;
    if (this.store.seen(key)) return;
    const mark = (disposition: string, reason: string, proposalId?: string) => {
      this.store.record({ messageKey: key, kind, disposition, reason, proposalId, at: this.seconds() });
    };
    const argument = suffix.trim();
    const allowed = kind === 'capture' ? config.requesters : kind === 'confirm' || kind === 'decline' ? config.confirmers : config.operators;
    if (!allowed.includes(actor)) { mark('blocked', 'actor_not_allowed'); return; }
    if (kind === 'setup') {
      if (argument) return;
      mark('completed', 'already_configured');
      const status = this.store.state().paused ? `Paused. Use /resume@${config.botUsername} to start.` : 'The pilot is active.';
      await this.reply(`This staging topic is configured. ${status}`);
      return;
    }
    if (kind === 'pause' || kind === 'resume') {
      if (argument || message.date < this.started) { mark('blocked', 'invalid_operator_command'); return; }
      if (kind === 'pause') {
        this.store.pause();
        mark('completed', 'paused');
        await this.reply('Pilot paused. Unapplied proposals are closed.');
      } else {
        const resumed = this.store.resume(Math.max(message.date, this.seconds()));
        mark(resumed ? 'completed' : 'blocked', resumed ? 'resumed' : 'pilot_unavailable');
        await this.reply(resumed ? 'Pilot active. Send a new capture request.' : 'The pilot cannot resume. Check local status.');
      }
      return;
    }
    const state = this.store.state();
    if (state.paused || message.date <= state.earliestMessage) { mark('blocked', 'paused_or_stale'); return; }
    if (kind === 'capture') {
      if (this.store.hasProposal(key)) { mark('replayed', 'request_already_handled'); return; }
      if (!argument || argument.length > 160 || !config.approvedFingerprints.includes(fingerprint(argument))) {
        mark('blocked', 'fixture_not_approved');
        await this.reply('That capture is outside the approved staging examples. Use an approved example.');
        return;
      }
      if (!this.store.ready()) {
        mark('blocked', 'pilot_unavailable');
        await this.reply('The staging record is unavailable. Check local status.');
        return;
      }
      let task: Task;
      try {
        const suggestion = await this.propose(argument);
        if (suggestion.kind === 'clarify') {
          mark('blocked', suggestion.reason);
          await this.reply('Please send a new, clearer capture request for one agreed task.');
          return;
        }
        const { summary, owner, timing, context } = suggestion;
        task = { summary, owner, timing, context };
      } catch {
        mark('failed', 'model_proposal_failed');
        await this.reply('Could not prepare a task proposal. Try a new approved request.');
        return;
      }
      let id: string | null;
      try { id = this.store.prepare(key, actor, task); }
      catch {
        mark('failed', 'record_unavailable');
        await this.reply('The staging record is unavailable. Check local status.');
        return;
      }
      if (!id) {
        mark('blocked', 'possible_duplicate');
        await this.reply('A similar task is already in the staging record. Check it before requesting a distinct addition.');
        return;
      }
      mark('pending', 'preview_created', id);
      const message = `Proposed task\n${describeTask(task)}\n\n/confirm@${config.botUsername} ${id}\n/decline@${config.botUsername} ${id}`;
      this.store.preview(id, await this.reply(message));
      return;
    }
    if (!reference.test(argument)) {
      mark('blocked', 'invalid_reference');
      await this.reply('Use the proposal reference shown in the staging preview.');
      return;
    }
    const proposal = this.store.proposal(argument);
    if (!proposal) {
      mark('blocked', 'unknown_reference');
      await this.reply('No matching staging proposal.');
      return;
    }
    const result = kind === 'confirm' ? this.store.confirm(argument) : this.store.decline(argument);
    mark(result === 'applied' || result === 'declined' ? 'completed' : 'blocked', result ?? 'unknown_reference', argument);
    if (kind === 'confirm' && result === 'applied') {
      this.store.setResultDelivery(argument, 'unknown');
      this.store.setResultDelivery(argument, await this.reply(savedText(argument)));
    } else if (result === 'conflicted') {
      await this.reply(`The staging record changed. Request a fresh proposal. Ref ${argument}.`);
    } else if (result === 'uncertain' || result === 'uncertain_closed') {
      await this.reply(`The save could not be verified. Check local status. Ref ${argument}.`);
    } else if (result === 'declined') {
      await this.reply(`Proposal ${argument} declined.`);
    } else {
      await this.reply(`Proposal ${argument} cannot be applied. Check local status or make a fresh request.`);
    }
  }
}
