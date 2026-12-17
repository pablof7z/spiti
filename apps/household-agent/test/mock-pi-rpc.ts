import { appendFileSync, mkdirSync } from 'node:fs';
import { dirname } from 'node:path';

// Mock Pi RPC binary used by tests. Speaks strict-LF JSONL per Pi docs/rpc.md.
const args = process.argv.slice(2);
let sessionPath = '';
for (let i = 0; i < args.length; i += 1) {
  if (args[i] === '--session' && args[i + 1]) sessionPath = args[++i];
}

function writeOut(obj: Record<string, unknown>) {
  process.stdout.write(`${JSON.stringify(obj)}\n`);
}

function appendTranscript(role: 'user' | 'assistant', text: string) {
  if (!sessionPath) return;
  mkdirSync(dirname(sessionPath), { recursive: true });
  appendFileSync(sessionPath, `${JSON.stringify({
    type: 'message',
    id: `m-${Date.now()}-${Math.random().toString(16).slice(2, 6)}`,
    timestamp: Date.now(),
    message: { role, content: [{ type: 'text', text }] },
  })}\n`);
}

let activeTimer: ReturnType<typeof setTimeout> | null = null;
let buf = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', (chunk: string) => {
  buf += chunk;
  let nl = buf.indexOf('\n');
  while (nl !== -1) {
    const raw = buf.slice(0, nl).replace(/\r$/, '');
    buf = buf.slice(nl + 1);
    nl = buf.indexOf('\n');
    if (!raw.trim()) continue;
    const cmd = JSON.parse(raw) as { id?: string; type: string; message?: string };
    if (cmd.type === 'abort') {
      if (activeTimer) {
        clearTimeout(activeTimer);
        activeTimer = null;
      }
      writeOut({ id: cmd.id, type: 'response', command: 'abort', success: true });
      writeOut({ type: 'agent_end' });
      continue;
    }
    if (cmd.type === 'prompt') {
      const text = cmd.message ?? '';
      appendTranscript('user', text);
      writeOut({ id: cmd.id, type: 'response', command: 'prompt', success: true });

      if (text.includes('SLOW_STREAM')) {
        writeOut({ type: 'message_update', assistantMessageEvent: { type: 'text_delta', delta: 'Starting research...' } });
        activeTimer = setTimeout(() => {
          const reply = 'Starting research... finished.';
          appendTranscript('assistant', reply);
          writeOut({ type: 'message_update', assistantMessageEvent: { type: 'text_delta', delta: ' finished.' } });
          writeOut({ type: 'agent_end' });
          activeTimer = null;
        }, 2_000);
        continue;
      }

      if (text.includes('EDIT_NOTE')) {
        writeOut({
          type: 'tool_execution_start',
          toolCallId: 'call-1',
          toolName: 'bash',
          args: { command: 'spiti edit projects/kitchen.md --append "- Compare tiles"' },
        });
        writeOut({
          type: 'tool_execution_end',
          toolCallId: 'call-1',
          toolName: 'bash',
          isError: false,
          result: JSON.stringify({
            version: 1,
            id: 'r1',
            results: [{ id: 'e1', path: 'projects/kitchen.md', status: 'applied', sha256: 'abc' }],
          }),
        });
      }

      // Include U+2028 line separator to verify strict-LF JSONL framing doesn't split mid-JSON.
      const reply = `Echo[${process.env.SPITI_SESSION_ID}/${process.env.SPITI_GROUP}]: ${text} \u2028done`;
      appendTranscript('assistant', reply);
      writeOut({ type: 'message_update', assistantMessageEvent: { type: 'text_delta', delta: reply.slice(0, 12) } });
      writeOut({ type: 'message_update', assistantMessageEvent: { type: 'text_delta', delta: reply.slice(12) } });
      writeOut({ type: 'agent_end' });
    }
  }
});
