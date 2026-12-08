import { fingerprint } from './config.ts';
import type { Configuration } from './config.ts';
import { describeTask, TaskStore } from './task-store.ts';
import type { AgentInput, Propose, Task } from './propose.ts';
import { maxVoiceSeconds } from './telegram.ts';
import type { Reply, Update, Voice } from './telegram.ts';

const reference = /^[a-f0-9]{32}$/;
const commands = /^(\/capture|\/confirm|\/decline|\/pause|\/resume|\/setup)@([\w]+)$/i;
const savedText = (id: string) => `Saved task ${id} in the task record.`;

export class Capture {
  private readonly config: Configuration;
  private readonly store: TaskStore;
  private readonly propose: Propose;
  private readonly reply: Reply;
  private readonly transcribe: (voice: Voice) => Promise<string>;
  private readonly seconds: () => number;
  private readonly started: number;
  private readonly chatId: number;

  constructor(config: Configuration, store: TaskStore, propose: Propose, reply: Reply,
    transcribe: (voice: Voice) => Promise<string>, seconds = () => Math.floor(Date.now() / 1000),
    chatId = config.chatId) {
    this.config = config;
    this.store = store;
    this.propose = propose;
    this.reply = reply;
    this.transcribe = transcribe;
    this.seconds = seconds;
    this.started = seconds();
    this.chatId = chatId;
  }

  async handle(update: Update): Promise<void> {
    const message = update.message;
    const config = this.config;
    if (!message || message.chat?.id !== this.chatId || !['group', 'supergroup'].includes(message.chat.type) ||
      message.sender_chat !== undefined || !message.from || message.from.is_bot !== false ||
      !Number.isSafeInteger(message.from.id) || !Number.isSafeInteger(message.message_id) || message.message_id < 1 ||
      !Number.isSafeInteger(message.date)) return;
    const voice = message.voice;
    const brainDump = this.chatId !== config.chatId;
    if ((voice || brainDump) && config.provider !== 'ollama') return;
    let kind = 'capture';
    let argument = '';
    let source: AgentInput['source'] = voice ? 'telegram_voice_stt' : 'typed_command';
    if (!voice) {
      if (typeof message.text !== 'string') return;
      const tag = Array.isArray(message.entities) && message.entities.find(entity => entity?.type === 'bot_command' && entity.offset === 0);
      if (tag) {
        if (!Number.isInteger(tag.length) || tag.length < 1) return;
        const command = commands.exec(message.text.slice(0, tag.length));
        const suffix = message.text.slice(tag.length);
        if (!command || command[2].toLowerCase() !== config.botUsername || (suffix && !/^\s/u.test(suffix))) return;
        kind = command[1].slice(1).toLowerCase();
        argument = suffix.trim();
      } else {
        if (!brainDump || message.text.startsWith('/')) return;
        argument = message.text.trim();
        if (!argument) return;
        source = 'telegram_text_note';
      }
    }
    const actor = message.from.id;
    const prefix = `${config.botId}:${this.chatId}:`;
    const key = prefix + message.message_id;
    if (this.store.seen(key)) return;
    const mark = (disposition: string, reason: string, proposalId?: string) => {
      this.store.record({ messageKey: key, kind, disposition, reason, proposalId, at: this.seconds() });
    };
    const allowed = kind === 'capture' ? config.requesters : kind === 'confirm' || kind === 'decline' ? config.confirmers : config.operators;
    if (!allowed.includes(actor)) { mark('blocked', 'actor_not_allowed'); return; }
    if (kind === 'setup') {
      if (argument) return;
      mark('completed', 'already_configured');
      const status = this.store.state().paused ? `Paused. Use /resume@${config.botUsername} to start.` : 'The pilot is active.';
      await this.reply(`This group is configured. ${status}`);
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
      if (!brainDump && !voice && (!argument || argument.length > 160 || !config.approvedFingerprints.includes(fingerprint(argument)))) {
        mark('blocked', 'fixture_not_approved');
        await this.reply('That capture is outside the approved capture examples. Use an approved example.');
        return;
      }
      if (brainDump && !voice && (!argument || argument.length > (source === 'typed_command' ? 160 : 4096))) {
        mark('blocked', 'invalid_text_capture');
        await this.reply('Please send a shorter task request.');
        return;
      }
      if (!this.store.ready()) {
        mark('blocked', 'pilot_unavailable');
        await this.reply('The task record is unavailable. Check local status.');
        return;
      }
      let task: Task;
      if (voice) {
        if (voice.duration > maxVoiceSeconds) {
          mark('blocked', 'voice_too_long');
          await this.reply('Please send a voice note of two minutes or less.');
          return;
        }
        try { argument = await this.transcribe(voice); }
        catch {
          mark('failed', 'voice_transcription_failed');
          await this.reply('I couldn’t transcribe that voice note. Please resend it or type the request.');
          return;
        }
        if (!argument || argument.length > 3200) {
          mark('blocked', 'invalid_voice_transcript');
          await this.reply('I couldn’t get a usable transcript. Please send a shorter voice note or type the request.');
          return;
        }
      }
      try {
        const suggestion = await this.propose({ text: argument, source });
        if (suggestion.kind === 'ignore') {
          mark('ignored', 'no_task_request');
          return;
        }
        if (suggestion.kind === 'clarify') {
          mark('blocked', suggestion.reason);
          if (source !== 'telegram_text_note') await this.reply('Please send a new, clearer capture request for one agreed task.');
          return;
        }
        const { summary, owner, timing, context } = suggestion;
        task = { summary, owner, timing, context };
      } catch {
        mark('failed', 'model_proposal_failed');
        await this.reply('Could not prepare a task proposal. Please try again.');
        return;
      }
      let id: string | null;
      try { id = this.store.prepare(key, actor, task); }
      catch {
        mark('failed', 'record_unavailable');
        await this.reply('The task record is unavailable. Check local status.');
        return;
      }
      if (!id) {
        mark('blocked', 'possible_duplicate');
        await this.reply('A similar task is already in the task record. Check it before requesting a distinct addition.');
        return;
      }
      mark('pending', 'preview_created', id);
      const heading = voice ? 'Proposed task from voice note. Check the transcribed details.' : 'Proposed task';
      const message = `${heading}\n${describeTask(task)}\n\n/confirm@${config.botUsername} ${id}\n/decline@${config.botUsername} ${id}`;
      this.store.preview(id, await this.reply(message));
      return;
    }
    if (!reference.test(argument)) {
      mark('blocked', 'invalid_reference');
      await this.reply('Use the proposal reference shown in the preview.');
      return;
    }
    const proposal = this.store.proposal(argument);
    if (!proposal?.requestKey.startsWith(prefix)) {
      mark('blocked', 'unknown_reference');
      await this.reply('No matching proposal.');
      return;
    }
    const result = kind === 'confirm' ? this.store.confirm(argument) : this.store.decline(argument);
    mark(result === 'applied' || result === 'declined' ? 'completed' : 'blocked', result ?? 'unknown_reference', argument);
    if (kind === 'confirm' && result === 'applied') {
      this.store.setResultDelivery(argument, 'unknown');
      this.store.setResultDelivery(argument, await this.reply(savedText(argument)));
    } else if (result === 'conflicted') {
      await this.reply(`The task record changed. Request a fresh proposal. Ref ${argument}.`);
    } else if (result === 'uncertain' || result === 'uncertain_closed') {
      await this.reply(`The save could not be verified. Check local status. Ref ${argument}.`);
    } else if (result === 'declined') {
      await this.reply(`Proposal ${argument} declined.`);
    } else {
      await this.reply(`Proposal ${argument} cannot be applied. Check local status or make a fresh request.`);
    }
  }
}
