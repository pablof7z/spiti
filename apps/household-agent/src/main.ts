import { loadConfigFile } from './config.ts';
import { createAgentHttpServer } from './api.ts';
import { UnixPeerClient } from './peer-client.ts';
import { PiSessionManager } from './pi-manager.ts';
import { AgentStore } from './store.ts';
import { createTelegramTransport, TelegramBridge } from './telegram.ts';
import { createWhisperTranscriber } from './transcribe.ts';
import { startTelegramInboxWorker } from './telegram-inbox-worker.ts';

function parseArgs(argv: string[]): { command: string; configPath?: string; groupId?: string } {
  const [command = 'run', ...rest] = argv;
  let configPath: string | undefined;
  let groupId: string | undefined;
  for (let i = 0; i < rest.length; i += 1) {
    if (rest[i] === '--config' && rest[i + 1]) {
      configPath = rest[++i];
    } else if (rest[i] === '--group' && rest[i + 1]) {
      groupId = rest[++i];
    }
  }
  return { command, configPath, groupId };
}

async function main(): Promise<void> {
  const { command, configPath, groupId } = parseArgs(process.argv.slice(2));
  if (!configPath) {
    console.error('Usage: node src/main.ts <run|status|pause|resume> --config <path> [--group <uuid>]');
    process.exit(1);
  }
  const config = loadConfigFile(configPath);
  const store = new AgentStore(config.stateDbPath);

  if (command === 'status') {
    const peerClient = new UnixPeerClient();
    const groups = await Promise.all(
      config.groups.map(async (g) => {
        const state = store.getServiceState(g.groupId);
        let peerOk = false;
        try {
          peerOk = (await peerClient.health(g.peerSocket)).ok;
        } catch { /* unreachable */ }
        return { group_id: g.groupId, name: g.name, paused: state.paused, peer_ok: peerOk };
      }),
    );
    console.log(JSON.stringify({ ok: true, groups }, null, 2));
    store.close();
    return;
  }

  if (command === 'pause' || command === 'resume') {
    const targets = groupId
      ? config.groups.filter((g) => g.groupId.toLowerCase() === groupId.toLowerCase())
      : config.groups;
    for (const g of targets) {
      store.setPaused(g.groupId, command === 'pause', 'cli');
    }
    console.log(JSON.stringify({ ok: true, action: command, count: targets.length }));
    store.close();
    return;
  }

  if (command !== 'run') {
    console.error(`Unknown command: ${command}`);
    store.close();
    process.exit(1);
  }

  const peerClient = new UnixPeerClient();
  const pi = new PiSessionManager(store, {
    piBin: config.piBin,
    spitiBin: config.spitiBin,
    idleTimeoutMs: config.idleTimeoutMs,
    limitTelegramTools: Boolean(config.telegram?.inbox),
  });

  const telegram = config.telegram
    ? new TelegramBridge({
        config: config.telegram,
        groups: config.groups,
        store,
        pi,
        transport: createTelegramTransport(config.telegram.botToken),
        transcribe: createWhisperTranscriber({
          ffmpegBin: config.telegram.ffmpegBin,
          whisperBin: config.telegram.whisperBin,
          whisperModel: config.telegram.whisperModel,
        }),
      })
    : undefined;

  const server = createAgentHttpServer({ config, store, peerClient, pi, telegram });
  const stopInbox = telegram && config.telegram?.inbox
    ? startTelegramInboxWorker({ ...config.telegram.inbox, bridge: telegram })
    : undefined;
  server.listen(config.listenPort, config.listenHost, () => {
    console.log(JSON.stringify({ event: 'listening', host: config.listenHost, port: config.listenPort, groups: config.groups.length }));
  });

  const shutdown = () => {
    stopInbox?.();
    pi.shutdownAll();
    server.close(() => {
      store.close();
      process.exit(0);
    });
  };
  process.on('SIGINT', shutdown);
  process.on('SIGTERM', shutdown);
}

void main();
