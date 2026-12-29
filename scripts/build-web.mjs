// Builds build/public (the web files inside the iPhone app) = web/upstream + web/native.
// --preview also adds a fake native plugin, to look at the screens in a desktop browser.
import { cpSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

function insertBefore(html, marker, addition) {
  if (html.split(marker).length !== 2) throw Error(`Expected exactly one ${marker} in index.html`);
  return html.replace(marker, () => addition + marker);
}

export function nativeIndex(html, { preview = false } = {}) {
  html = html.replace(/\s*<link rel="manifest"[^>]*>/, '');
  html = insertBefore(html, '</head>', '  <link rel="stylesheet" href="native/native.css" />\n  ');
  html = insertBefore(html, '<div id="toast"></div>', '<div id="restbar"></div>\n    ');
  const first =
    (preview ? '<script src="native/preview-plugin.js"></script>\n    ' : '') +
    '<script src="native/native-pre.js"></script>\n    ';
  html = insertBefore(html, '<script src="js/config.js"></script>', first);
  return insertBefore(
    html,
    '<script src="js/main.js"></script>',
    '<script src="native/rest-rules.js"></script>\n    <script src="native/native-ui.js"></script>\n    ' +
      '<script src="native/watch-sync.js"></script>\n    ',
  );
}

export function build({ preview = false } = {}) {
  const out = path.join(ROOT, 'build/public');
  rmSync(out, { recursive: true, force: true });
  mkdirSync(out, { recursive: true });
  cpSync(path.join(ROOT, 'web/upstream'), out, { recursive: true });
  rmSync(path.join(out, 'sw.js'), { force: true }); // the app is already on the phone; no service worker
  cpSync(path.join(ROOT, 'web/native'), path.join(out, 'native'), { recursive: true });
  if (preview)
    cpSync(path.join(ROOT, 'web/preview-plugin.js'), path.join(out, 'native/preview-plugin.js'));
  const index = path.join(out, 'index.html');
  writeFileSync(index, nativeIndex(readFileSync(index, 'utf8'), { preview }));
  writeFileSync(
    path.join(ROOT, 'build/capacitor.config.json'),
    JSON.stringify(
      {
        appId: 'com.nickweseman.liftlog',
        appName: 'Lift Log',
        webDir: 'public',
        backgroundColor: '#101218',
        loggingBehavior: 'none', // plugin calls carry the sync code: never log them
        packageClassList: [],
      },
      null,
      2,
    ) + '\n',
  );
  return out;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url))
  console.log('Built', build({ preview: process.argv.includes('--preview') }));
