import { execFile } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import { AgentError } from './config.ts';

const execFileAsync = promisify(execFile);

export type VoiceTranscriber = (audioBytes: Buffer) => Promise<string>;

export function createWhisperTranscriber(options: {
  ffmpegBin?: string;
  whisperBin?: string;
  whisperModel?: string;
} = {}): VoiceTranscriber {
  const ffmpeg = options.ffmpegBin ?? '/usr/bin/ffmpeg';
  const whisper = options.whisperBin ?? '/opt/household-telegram/whisper/whisper-cli';
  const model = options.whisperModel ?? '/opt/household-telegram/whisper/base.bin';

  return async (audioBytes: Buffer): Promise<string> => {
    const workDir = mkdtempSync(join(tmpdir(), 'spiti-voice-'));
    const inputPath = join(workDir, 'voice.ogg');
    const wavPath = join(workDir, 'voice.wav');
    const outPrefix = join(workDir, 'transcript');
    try {
      writeFileSync(inputPath, audioBytes, { mode: 0o600 });
      await execFileAsync(ffmpeg, [
        '-y', '-i', inputPath, '-ar', '16000', '-ac', '1', '-c:a', 'pcm_s16le', wavPath,
      ], { timeout: 30_000 });
      await execFileAsync(whisper, [
        '-m', model, '-f', wavPath, '-otxt', '-of', outPrefix, '-l', 'auto', '-nt',
      ], { timeout: 90_000 });
      const transcript = readFileSync(`${outPrefix}.txt`, 'utf8').replace(/\s+/gu, ' ').trim();
      if (!transcript) {
        throw new AgentError('empty_transcript', 'Voice note transcription was empty', 422);
      }
      return transcript;
    } finally {
      // Constitution Principle II: always remove temporary voice audio & transcripts.
      rmSync(workDir, { recursive: true, force: true });
    }
  };
}
