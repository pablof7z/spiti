import { execFile } from 'node:child_process';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import { maxVoiceSeconds } from './telegram.ts';

const run = promisify(execFile);
const env = { PATH: '/usr/bin:/bin' };

export async function transcribe(audio: Buffer): Promise<string> {
  const directory = await mkdtemp(join(tmpdir(), 'household-voice-'));
  try {
    const input = join(directory, 'voice');
    const wav = join(directory, 'voice.wav');
    const output = join(directory, 'transcript');
    await writeFile(input, audio, { mode: 0o600 });
    await run('/usr/bin/ffmpeg', [
      '-nostdin', '-loglevel', 'error', '-protocol_whitelist', 'file',
      '-format_whitelist', 'ogg,mp3,mov,wav', '-i', input,
      '-vn', '-t', String(maxVoiceSeconds), '-ac', '1', '-ar', '16000', '-c:a', 'pcm_s16le', wav,
    ], { env, timeout: 5_000, killSignal: 'SIGKILL' });
    await run('/opt/household-telegram/whisper/whisper-cli', [
      '-m', '/opt/household-telegram/whisper/base.bin', '-f', wav,
      '-l', 'auto', '-t', '4', '-np', '-nt', '-otxt', '-of', output,
    ], { env, timeout: 25_000, killSignal: 'SIGKILL' });
    return (await readFile(output + '.txt', 'utf8')).replace(/\s+/gu, ' ').trim();
  } finally { await rm(directory, { recursive: true, force: true }); }
}
