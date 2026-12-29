// Copies the PWA's web files (and its sync handler, used only by tests) from a lift_log checkout.
// Read-only on the lift_log side. Usage: npm run web:sync [-- path/to/lift_log]   (default ../lift_log)
// Everything under web/upstream and server/upstream is replaced: never edit files there by hand.
import { execFileSync } from 'node:child_process';
import { cpSync, existsSync, mkdirSync, rmSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const source = path.resolve(process.argv[2] || path.join(root, '../lift_log'));
if (!existsSync(path.join(source, 'public/js/store.js'))) {
  console.error(`Not a lift_log checkout: ${source}`);
  process.exit(1);
}
const git = (...args) => execFileSync('git', ['-C', source, ...args], { encoding: 'utf8' }).trim();
if (git('status', '--porcelain', '--', 'public', 'lib')) {
  console.error('lift_log has uncommitted changes in public/ or lib/. Commit them first.');
  process.exit(1);
}

const web = path.join(root, 'web/upstream');
const server = path.join(root, 'server/upstream');
for (const dir of [web, server]) {
  rmSync(dir, { recursive: true, force: true });
  mkdirSync(dir, { recursive: true });
}
cpSync(path.join(source, 'public'), web, { recursive: true });
for (const file of ['sync-handler.mjs', 'sync-auth.mjs'])
  cpSync(path.join(source, 'lib', file), path.join(server, file));
const commit = git('rev-parse', 'HEAD');
writeFileSync(path.join(root, 'web/UPSTREAM_COMMIT'), commit + '\n');
console.log(`Copied lift_log ${commit.slice(0, 7)}. Now run: npm test`);
