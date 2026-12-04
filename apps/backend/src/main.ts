import { parseArgs } from 'node:util';
import { openStore } from './db.ts';
import { createHTTPServer } from './http.ts';

const { values } = parseArgs({ options: {
  'state-dir': { type: 'string' },
  listen: { type: 'string', default: '127.0.0.1:18761' },
} });
const port = Number(values.listen.match(/^127\.0\.0\.1:(\d{1,5})$/)?.[1]);
if (!values['state-dir'] || !Number.isInteger(port) || port < 1 || port > 65535) {
  throw new Error('Provide --state-dir and a loopback --listen address');
}
const db = openStore(values['state-dir']);
const server = createHTTPServer(db);
server.listen(port, '127.0.0.1', () => console.log(JSON.stringify({ category: 'listening', port })));
process.once('SIGTERM', () => {
  server.stopLive();
  server.close(() => db.close());
});
