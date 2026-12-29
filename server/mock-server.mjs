// Test server: Lift Log's real /api/sync handler and sync-code check over an in-memory store holding
// invented data. Never talks to the live server. Used by the tests, the simulator run in CI and
// `npm run preview`.
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { handleSync } from './upstream/sync-handler.mjs';
import { checkSyncToken } from './upstream/sync-auth.mjs';

export const TEST_CODE = 'test-only-sync-code-0001';

export function memoryStore(initial = {}) {
  const map = new Map(Object.entries(initial));
  return {
    map,
    async get(key, { type } = {}) {
      const raw = map.get(key);
      return raw === undefined ? null : type === 'json' ? JSON.parse(raw) : raw;
    },
    async set(key, value, { onlyIfNew } = {}) {
      if (!(onlyIfNew && map.has(key))) map.set(key, value);
    },
    getMetadata: async (key) => (map.has(key) ? {} : null),
    list: async ({ prefix }) => ({
      blobs: [...map.keys()].filter((k) => k.startsWith(prefix)).map((key) => ({ key })),
    }),
    delete: async (key) => void map.delete(key),
  };
}

export function sampleState() {
  const exercise = (id, name, group, extra = {}) => ({
    id, name, group, groups: [group], machine: '', weight: '50', notes: '', previous: '', ...extra,
  });
  return {
    exercises: [
      exercise('t1', 'Test row', 'Back'),
      exercise('t2', 'Test pulldown', 'Back'),
      exercise('t3', 'Test bicep curl', 'Back'),
      exercise('t4', 'Test chest press', 'Chest & Abs', { trackOrder: false }),
    ],
    category: null,
    session: { date: '2026-01-02T12:00:00.000Z', sets: {}, notes: {}, orders: {} },
    history: [],
  };
}

export async function handle(request, store) {
  return (
    (await checkSyncToken(request, TEST_CODE)) || handleSync(request, () => store)
  );
}

const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml', '.png': 'image/png', '.ico': 'image/x-icon' };

export function serve({ port = 0, store, staticDir, log = false } = {}) {
  store ||= memoryStore({ 'shared-workout-database': JSON.stringify(sampleState()) });
  const server = createServer(async (req, res) => {
    const url = new URL(req.url, 'http://localhost');
    if (log) console.log(new Date().toISOString().slice(11, 19), req.method, url.pathname);
    if (url.pathname === '/test/reset') {
      store.map.clear();
      store.map.set('shared-workout-database', JSON.stringify(sampleState()));
      return res.writeHead(204).end();
    }
    if (url.pathname === '/api/sync') {
      const chunks = [];
      for await (const c of req) chunks.push(c);
      const body = Buffer.concat(chunks);
      const answer = await handle(
        new Request(url, { method: req.method, headers: req.headers, body: body.length ? body : undefined }),
        store,
      );
      res.writeHead(answer.status, Object.fromEntries(answer.headers));
      return res.end(Buffer.from(await answer.arrayBuffer()));
    }
    const root = staticDir && path.resolve(staticDir);
    const file = root && path.join(root, url.pathname === '/' ? 'index.html' : decodeURIComponent(url.pathname));
    if (!file || !file.startsWith(root + path.sep)) return res.writeHead(404).end();
    try {
      const data = await readFile(file);
      res.writeHead(200, { 'Content-Type': TYPES[path.extname(file)] || 'application/octet-stream', 'Cache-Control': 'no-store' });
      res.end(data);
    } catch {
      res.writeHead(404).end();
    }
  });
  return new Promise((resolve) => server.listen(port, '127.0.0.1', () => resolve({ server, store, port: server.address().port })));
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const arg = (name, fallback) => {
    const i = process.argv.indexOf(name);
    return i < 0 ? fallback : process.argv[i + 1];
  };
  const { port } = await serve({ port: Number(arg('--port', 8790)), staticDir: arg('--static'), log: true });
  console.log(`Mock Lift Log on http://127.0.0.1:${port}`);
}
