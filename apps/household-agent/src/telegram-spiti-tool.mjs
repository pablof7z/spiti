import { spawn } from 'node:child_process';
import { readFile } from 'node:fs/promises';
import { join } from 'node:path';

function publicPath(path) {
  if (typeof path !== 'string') return false;
  const trimmed = path.trim();
  if (trimmed === '/') return true;
  const normalized = trimmed.replace(/^\/+/, '');
  return normalized.length > 0 && normalized.split('/').every(
    (part) => part.length > 0 && !part.startsWith('.') && !/[\\\u0000-\u001f]/u.test(part),
  );
}

function isSafePatch(value) {
  if (value === null || typeof value !== 'object') return true;
  return Object.entries(value).every(([key, child]) => key !== 'delete' && isSafePatch(child));
}

async function spiti(args, input, signal) {
  return new Promise((resolve, reject) => {
    const child = spawn(process.env.SPITI_BIN, [...args, '--group', process.env.SPITI_GROUP], {
      signal, timeout: 30_000, stdio: ['pipe', 'pipe', 'pipe'],
    });
    let output = '';
    child.stdout.setEncoding('utf8').on('data', (text) => {
      output += text;
      if (output.length > 512_000) {
        child.kill();
        reject(new Error('Spiti output is too large. List a subfolder or read a smaller note.'));
      }
    });
    child.stderr.resume();
    child.stdin.on('error', () => {});
    child.on('error', reject);
    child.on('close', (code) => {
      if (code === 0 || code === 3 && output) resolve({ content: [{ type: 'text', text: output }] });
      else reject(new Error('Spiti operation failed.'));
    });
    child.stdin.end(input);
  });
}

export default function register(pi) {
  pi.registerTool({
    name: 'spiti_workspace',
    label: 'Spitimas notes',
    description: 'List, read, and update notes in the assigned Spiti+ workspace. Edit uses the Spiti CLI JSON tree format. Attach puts a supplied Telegram photo inside the matching todo item note.',
    parameters: {
      type: 'object',
      properties: {
        action: { type: 'string', enum: ['list', 'read', 'edit', 'attach'] },
        path: { type: 'string', description: 'Relative note or folder path' },
        patch: { type: 'string', description: 'For edit, a JSON object mapping note or tree paths to patches' },
        photo_id: { type: 'string', description: 'For attach, the photo_id supplied with the Telegram message' },
        alt: { type: 'string', description: 'For attach, a short description of the photo' },
      },
      required: ['action'],
      additionalProperties: false,
    },
    async execute(_id, { action, path, patch, photo_id, alt }, signal) {
      if (path !== undefined && !publicPath(path)) throw new Error('Use a relative workspace path.');
      if (action === 'list') return spiti(['ls', ...(path ? [path] : []), '--json'], undefined, signal);
      if (action === 'read' && path) return spiti(['read', path, '--json', '--depth', '1'], undefined, signal);
      if (action === 'edit' && typeof patch === 'string' && patch.length <= 64_000) {
        const edits = JSON.parse(patch);
        if (!edits || typeof edits !== 'object' || Array.isArray(edits)
          || !Object.keys(edits).length || !Object.keys(edits).every(publicPath) || !isSafePatch(edits)) {
          throw new Error('Use relative note paths and non-deleting patches.');
        }
        return spiti(['apply'], JSON.stringify(edits), signal);
      }
      if (action === 'attach' && path && typeof alt === 'string' && alt.trim() && alt.length <= 160) {
        const directory = process.env.SPITI_TELEGRAM_PHOTO_DIR;
        if (!directory || typeof photo_id !== 'string' || !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/.test(photo_id)) {
          throw new Error('Use a photo_id from this Telegram turn.');
        }
        const image = await readFile(join(directory, photo_id), { signal }).catch(() => {
          throw new Error('That photo is unavailable in this Telegram turn.');
        });
        return spiti(['attach', path, '-', `--alt=${alt}`], image, signal);
      }
      throw new Error('Specify list, read with a path, edit with a JSON patch, or attach with a path, photo_id, and alt text.');
    },
  });
}
