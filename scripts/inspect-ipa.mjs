// Static IPA inspection (Linux, macOS, and Windows: zero external tools, pure Node.js).
// Unzips the IPA, parses binary/XML plists, Mach-O headers/entitlements, Capacitor config, and bundled assets.
// Usage: node scripts/inspect-ipa.mjs <ipa> [expected-build-sha] [--phone-only] [--project-spec <path>] [--no-project-spec] [--json <out>]
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { inspectMachO, parsePlist, parseProjectEntitlements, readZip } from './ipa-parsers.mjs';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

const APP = 'Payload/LiftLog.app';
const WIDGET = `${APP}/PlugIns/LiftLogWidget.appex`;
const WATCH = `${APP}/Watch/LiftLogWatch.app`;
const COMPLICATION = `${WATCH}/PlugIns/LiftLogComplication.appex`;

const PRIVATE_LAN_HOST = '(?:10(?:\\.(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)){3}|172\\.(?:1[6-9]|2\\d|3[01])(?:\\.(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)){2}|192\\.168(?:\\.(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)){2})';
const MDNS_LOCAL_HOST = '(?:[a-z0-9-]+\\.)+local';

const DEV_TEXT_PATTERNS = [
  { label: 'localhost URL', re: /(?:https?|wss?):\/\/localhost(?::\d+)?(?![a-z0-9.-])/i },
  { label: 'loopback IP', re: /\b127\.0\.0\.1\b|(?:https?|wss?):\/\/\[::1\](?::\d+)?/i },
  { label: 'wildcard bind IP', re: /(?:https?|wss?):\/\/0\.0\.0\.0(?::\d+)?(?![\d.])/i },
  { label: 'private LAN URL', re: new RegExp(`(?:https?|wss?):\\/\\/${PRIVATE_LAN_HOST}(?::\\d+)?(?![\\d.])`, 'i') },
  { label: 'mDNS .local URL', re: new RegExp(`(?:https?|wss?):\\/\\/${MDNS_LOCAL_HOST}(?::\\d+)?(?![a-z0-9.-])`, 'i') },
  { label: 'preview port 8790', re: /:8790\b/ },
  { label: 'preview plugin reference', re: /preview-plugin\.js/i },
  { label: 'test server env var', re: /LIFTLOG_TEST_SERVER/ },
  { label: 'test sync code env var', re: /LIFTLOG_TEST_CODE/ },
  { label: 'test sync code literal', re: /test-only-sync-code/i },
  { label: 'tunnel/dev host', re: /\b(?:trycloudflare\.com|ngrok(?:-free)?\.(?:io|app)|\.local(?::\d+)?)\b/i },
];

// Match full URLs (not bare hostnames) in binaries: ServerAddress.swift legitimately contains bare "localhost" and "127.0.0.1".
const DEV_BINARY_PATTERNS = [
  { label: 'test server env var', re: /LIFTLOG_TEST_SERVER/ },
  { label: 'test sync code env var', re: /LIFTLOG_TEST_CODE/ },
  { label: 'test sync code literal', re: /test-only-sync-code/i },
  { label: 'localhost URL', re: /(?:https?|wss?):\/\/localhost(?::\d+)?(?![a-z0-9.-])/i },
  { label: 'loopback URL', re: /(?:https?|wss?):\/\/(?:127\.0\.0\.1|\[::1\])(?::\d+)?(?![\d.])/i },
  { label: 'wildcard bind URL', re: /(?:https?|wss?):\/\/0\.0\.0\.0(?::\d+)?(?![\d.])/i },
  { label: 'private LAN URL', re: new RegExp(`(?:https?|wss?):\\/\\/${PRIVATE_LAN_HOST}(?::\\d+)?(?![\\d.])`, 'i') },
  { label: 'mDNS .local URL', re: new RegExp(`(?:https?|wss?):\\/\\/${MDNS_LOCAL_HOST}(?::\\d+)?(?![a-z0-9.-])`, 'i') },
  { label: 'preview port 8790', re: /:8790\b/ },
  { label: 'tunnel/dev host', re: /(?:https?|wss?):\/\/[^\x00-\x20"'<>`]*(?:trycloudflare\.com|ngrok(?:-free)?\.(?:io|app))/i },
];

const ALLOWED_URL_PREFIXES = ['http://www.w3.org/', 'https://www.w3.org/', 'http://www.apple.com/', 'https://www.apple.com/'];
const THIRD_PARTY_BUNDLE_PREFIXES = [`${APP}/Capacitor_Capacitor.bundle/`];
const TEXT_FILE_EXT_RE = /\.(html|htm|js|mjs|cjs|css|json|svg|webmanifest|txt|xml|plist|xcprivacy|strings|yaml|yml|toml|env|ini|cfg|conf|actionsdata)$/i;
const APP_GROUP_RE = /^group\.com\.nickweseman\.liftlog(\.[A-Z0-9]+)?$/;

function collectPlistStrings(value, prefix = '', out = []) {
  if (typeof value === 'string') {
    out.push([prefix, value]);
  } else if (Array.isArray(value)) {
    value.forEach((item, i) => collectPlistStrings(item, `${prefix}[${i}]`, out));
  } else if (value && typeof value === 'object' && !Buffer.isBuffer(value)) {
    for (const [k, v] of Object.entries(value)) {
      collectPlistStrings(v, prefix ? `${prefix}.${k}` : k, out);
    }
  }
  return out;
}

function findDevTextFindings(location, text, { checkHardcodedUrls = true } = {}) {
  const hits = [];
  for (const { label, re } of DEV_TEXT_PATTERNS) {
    if (re.test(text)) hits.push(`${location} (${label})`);
  }
  if (checkHardcodedUrls) {
    for (const m of text.matchAll(/(?:https?|wss?):\/\/[^\s"'<>`]+/gi)) {
      const url = m[0];
      if (!ALLOWED_URL_PREFIXES.some((ok) => url.startsWith(ok))) {
        hits.push(`${location} (hardcoded URL: ${url})`);
      }
    }
  }
  return hits;
}

function decodeTextBuffer(buf) {
  if (buf.length >= 2 && buf[0] === 0xff && buf[1] === 0xfe) {
    return buf.subarray(2).toString('utf16le');
  }
  if (buf.length >= 2 && buf[0] === 0xfe && buf[1] === 0xff) {
    const swapped = Buffer.from(buf.subarray(2));
    swapped.swap16();
    return swapped.toString('utf16le');
  }
  return buf.toString('utf8');
}

function findDevBinaryFindings(location, buf) {
  const text = buf.toString('latin1');
  const hits = [];
  for (const { label, re } of DEV_BINARY_PATTERNS) {
    if (re.test(text)) hits.push(`${location} (${label})`);
  }
  return hits;
}

function findBundleEntitlements(zip, bundlePath, machO) {
  if (machO?.entitlements) {
    return { source: 'Mach-O embedded signature/section', entitlements: machO.entitlements };
  }
  for (const name of zip.listDir(bundlePath)) {
    if (name.endsWith('.xcent') || name.endsWith('.entitlements')) {
      const raw = zip.read(`${bundlePath}/${name}`);
      if (raw) return { source: `${bundlePath}/${name}`, entitlements: parsePlist(raw) };
    }
  }
  return null;
}

export function inspectIpa(ipaPath, {
  expectedBuildSha = null,
  phoneOnly = false,
  projectSpecPath = existsSync(path.join(ROOT, 'project.yml')) ? path.join(ROOT, 'project.yml') : null,
} = {}) {
  const assertions = [];
  const notes = [];
  const record = (name, ok, actual, expected) => {
    assertions.push({ name, ok: Boolean(ok), actual, expected });
  };
  const checkEq = (name, actual, expected) => {
    record(name, JSON.stringify(actual) === JSON.stringify(expected), actual, expected);
  };
  const checkMatch = (name, actual, re, expectedDesc) => {
    record(name, typeof actual === 'string' && re.test(actual), actual ?? null, expectedDesc);
  };

  if (!ipaPath || !existsSync(ipaPath)) {
    record('IPA file exists', false, ipaPath ?? null, 'existing .ipa file');
    return { passed: false, ipaPath, phoneOnly, assertions, notes };
  }

  let zip;
  try {
    zip = readZip(readFileSync(ipaPath));
  } catch (err) {
    record('IPA archive valid ZIP', false, err.message, 'valid ZIP archive');
    return { passed: false, ipaPath, phoneOnly, assertions, notes };
  }
  record('IPA archive valid ZIP', true, `${zip.names.length} entries`, 'valid ZIP archive');

  const readPlistSafe = (bundlePath, label) => {
    const raw = zip.read(`${bundlePath}/Info.plist`);
    if (!raw) {
      record(`${label} Info.plist present`, false, null, `${bundlePath}/Info.plist`);
      return null;
    }
    try {
      return parsePlist(raw);
    } catch (err) {
      record(`${label} Info.plist parseable`, false, err.message, 'valid plist');
      return null;
    }
  };

  // 1. Bundle layout & embedded Watch app
  checkEq('phone extensions', zip.listDir(`${APP}/PlugIns`), ['LiftLogWidget.appex']);
  if (phoneOnly) {
    checkEq('Watch folder present (phone-only)', zip.has(`${APP}/Watch`), false);
  } else {
    checkEq('embedded watch app present', zip.listDir(`${APP}/Watch`), ['LiftLogWatch.app']);
    checkEq('watch extensions', zip.listDir(`${WATCH}/PlugIns`), ['LiftLogComplication.appex']);
  }

  // 2. Per-bundle IDs, Minimum OS, Info.plist keys, Mach-O arm64, and Mach-O entitlements
  const targets = [
    { name: 'phone', path: APP, id: 'com.nickweseman.liftlog', platform: 'iPhoneOS', family: 1, pkgType: 'APPL' },
    { name: 'widget', path: WIDGET, id: 'com.nickweseman.liftlog.widget', platform: 'iPhoneOS', family: 1, pkgType: 'XPC!' },
    ...(phoneOnly ? [] : [
      { name: 'watch', path: WATCH, id: 'com.nickweseman.liftlog.watchkitapp', platform: 'WatchOS', family: 4, pkgType: 'APPL' },
      { name: 'complication', path: COMPLICATION, id: 'com.nickweseman.liftlog.watchkitapp.widget', platform: 'WatchOS', family: 4, pkgType: 'XPC!' },
    ]),
  ];

  const plists = {};
  const machOs = {};
  const embeddedEntitlements = {};
  const scannedPlists = new Set();
  const scannedExecutables = new Set();
  const binaryDevHits = [];
  const plistDevHits = [];

  for (const target of targets) {
    const info = readPlistSafe(target.path, target.name);
    plists[target.name] = info;
    if (!info) continue;
    scannedPlists.add(`${target.path}/Info.plist`);

    checkEq(`${target.name} bundle ID`, info.CFBundleIdentifier, target.id);
    checkEq(`${target.name} minimum OS`, info.MinimumOSVersion, '27.0');
    checkEq(`${target.name} display name`, info.CFBundleDisplayName, 'Lift Log');
    checkEq(`${target.name} package type`, info.CFBundlePackageType, target.pkgType);
    checkMatch(`${target.name} short version`, info.CFBundleShortVersionString, /^\d+\.\d+(\.\d+)?$/, 'semver string');
    checkMatch(`${target.name} bundle version`, info.CFBundleVersion, /^\d+$/, 'numeric string');
    checkEq(`${target.name} supported platforms`, info.CFBundleSupportedPlatforms, [target.platform]);
    checkEq(`${target.name} device family`, info.UIDeviceFamily, [target.family]);

    for (const [keyPath, str] of collectPlistStrings(info)) {
      plistDevHits.push(...findDevTextFindings(`${target.path}/Info.plist:${keyPath}`, str));
    }

    const exeName = info.CFBundleExecutable;
    const exePath = exeName ? `${target.path}/${exeName}` : null;
    const exeBuf = exePath ? zip.read(exePath) : null;
    if (!exeBuf) {
      record(`${target.name} executable present`, false, exePath, 'Mach-O executable');
      continue;
    }
    try {
      const machO = inspectMachO(exeBuf);
      machOs[target.name] = machO;
      checkEq(`${target.name} built for arm64 device`, machO.archs.includes('arm64'), true);
      notes.push(`${target.name}: archs=${machO.archs.join(',')}, size=${(exeBuf.length / 1e6).toFixed(2)} MB, signed=${machO.hasCodeSignature}`);
      embeddedEntitlements[target.name] = findBundleEntitlements(zip, target.path, machO);
      scannedExecutables.add(exePath);
      binaryDevHits.push(...findDevBinaryFindings(exePath, exeBuf));
    } catch (err) {
      record(`${target.name} Mach-O header valid`, false, err.message, 'valid Mach-O binary');
    }
  }

  // 3. Target-specific Info.plist keys & capabilities
  const phoneInfo = plists.phone;
  if (phoneInfo) {
    checkEq('phone interface orientations', phoneInfo.UISupportedInterfaceOrientations, ['UIInterfaceOrientationPortrait']);
    checkEq('phone UIApplicationSupportsMultipleScenes', phoneInfo.UIApplicationSceneManifest?.UIApplicationSupportsMultipleScenes, false);
    checkEq('phone launch screen color', phoneInfo.UILaunchScreen?.UIColorName, 'LaunchBackground');
    checkEq('phone ATS NSAllowsArbitraryLoads', phoneInfo.NSAppTransportSecurity?.NSAllowsArbitraryLoads === true, false);
    checkEq('phone ATS NSExceptionDomains', phoneInfo.NSAppTransportSecurity?.NSExceptionDomains ?? null, null);
    if (expectedBuildSha) {
      checkEq('phone build marker', phoneInfo.LiftLogBuild, expectedBuildSha);
    } else {
      checkMatch('phone build marker (non-dev SHA)', phoneInfo.LiftLogBuild, /^[0-9a-f]{7,40}$/i, '7-40 char hex git SHA');
    }
    checkEq('entitlement/capability: phone Live Activities enabled', phoneInfo.NSSupportsLiveActivities, true);
  }

  if (plists.widget) {
    checkEq('widget extension point', plists.widget.NSExtension?.NSExtensionPointIdentifier, 'com.apple.widgetkit-extension');
  }

  if (!phoneOnly && plists.watch) {
    checkEq('watch WKApplication enabled', plists.watch.WKApplication, true);
    checkEq('watch companion bundle ID', plists.watch.WKCompanionAppBundleIdentifier, 'com.nickweseman.liftlog');
    checkEq('entitlement/capability: watch background modes', plists.watch.WKBackgroundModes, ['physical-therapy', 'workout-processing']);
  }
  // Asking for Health access without these texts crashes the app.
  for (const name of phoneOnly ? [] : ['phone', 'watch']) {
    if (!plists[name]) continue;
    for (const key of ['NSHealthShareUsageDescription', 'NSHealthUpdateUsageDescription']) {
      checkMatch(`${name} ${key}`, plists[name][key], /\S/, 'non-empty text');
    }
  }

  if (!phoneOnly && plists.complication) {
    checkEq('complication extension point', plists.complication.NSExtension?.NSExtensionPointIdentifier, 'com.apple.widgetkit-extension');
  }

  // 4. Entitlements (App Groups & signing state)
  const provisioningProfiles = targets
    .map((t) => `${t.path}/embedded.mobileprovision`)
    .filter((p) => zip.has(p));
  const anyCodeSigned = Object.values(machOs).some((m) => m?.hasCodeSignature);
  const anyEmbeddedEnt = Object.values(embeddedEntitlements).some(Boolean);

  if (!phoneOnly) {
    // Read from the executables themselves: project.yml alone does not prove what is in the IPA.
    for (const name of ['phone', 'watch']) {
      checkEq(`entitlement: ${name} HealthKit (embedded)`, embeddedEntitlements[name]?.entitlements?.['com.apple.developer.healthkit'] ?? null, true);
    }
    if (anyCodeSigned || anyEmbeddedEnt) {
      for (const targetName of ['watch', 'complication']) {
        const found = embeddedEntitlements[targetName];
        const groups = found?.entitlements?.['com.apple.security.application-groups'];
        const hasValidGroup = Array.isArray(groups) && groups.some((g) => typeof g === 'string' && APP_GROUP_RE.test(g));
        record(
          `entitlement: ${targetName} App Groups (embedded)`,
          hasValidGroup,
          groups ?? null,
          'array containing group.com.nickweseman.liftlog[.<TEAMID>]',
        );
      }
      notes.push('App Groups verified directly from embedded Mach-O/bundle entitlements.');
    } else {
      checkEq('unsigned IPA has no provisioning profiles', provisioningProfiles, []);
      if (projectSpecPath && existsSync(projectSpecPath)) {
        const specEnts = parseProjectEntitlements(readFileSync(projectSpecPath, 'utf8'));
        for (const [label, targetKey] of [['watch', 'LiftLogWatch'], ['complication', 'LiftLogComplication']]) {
          const groups = specEnts[targetKey]?.properties?.['com.apple.security.application-groups'] ?? null;
          checkEq(`entitlement: ${label} App Groups (project.yml for unsigned IPA)`, groups, ['group.com.nickweseman.liftlog']);
        }
        notes.push('Unsigned IPA (CODE_SIGNING_ALLOWED=NO): no LC_CODE_SIGNATURE; App Groups verified in project.yml (signing tool re-embeds team-scoped group).');
      } else {
        record('entitlement: App Groups source available', false, null, 'embedded entitlements or project.yml');
      }
    }
  } else {
    checkEq('unsigned phone-only IPA has no provisioning profiles', provisioningProfiles, []);
  }

  // 5. Required bundled web files, native script wiring, Shortcuts metadata, notification sound
  for (const file of [
    'public/index.html',
    'public/native/native-pre.js',
    'public/native/rest-rules.js',
    'public/native/native-ui.js',
    'public/native/watch-sync.js',
    'public/native/native.css',
    'public/js/store.js',
    'capacitor.config.json',
  ]) {
    checkEq(`bundled ${file}`, zip.has(`${APP}/${file}`), true);
  }
  const indexHtml = zip.read(`${APP}/public/index.html`)?.toString('utf8') ?? '';
  checkEq(
    'bundled index.html loads native scripts and rest bar',
    ['native/native-pre.js', 'native/rest-rules.js', 'native/native-ui.js', 'native/watch-sync.js', 'id="restbar"'].every((s) =>
      indexHtml.includes(s),
    ),
    true,
  );
  checkEq('Shortcuts Metadata.appintents present', zip.has(`${APP}/Metadata.appintents`), true);
  checkEq('silent notification sound present', zip.has(`${APP}/silence.wav`), true);
  checkEq('service worker sw.js present', zip.has(`${APP}/public/sw.js`), false);
  checkEq('preview-plugin.js present', zip.has(`${APP}/public/native/preview-plugin.js`), false);

  // 6. Capacitor config & no dev endpoints
  const capRaw = zip.read(`${APP}/capacitor.config.json`);
  let capConfig = null;
  if (capRaw) {
    try {
      capConfig = JSON.parse(capRaw.toString('utf8'));
    } catch (err) {
      record('capacitor.config.json valid JSON', false, err.message, 'valid JSON');
    }
  }
  if (capConfig) {
    checkEq('capacitor.config.json appId', capConfig.appId, 'com.nickweseman.liftlog');
    checkEq('capacitor.config.json loggingBehavior', capConfig.loggingBehavior, 'none');
    checkEq('capacitor.config.json server.url', capConfig.server?.url ?? null, null);
    checkEq('capacitor.config.json server.cleartext', capConfig.server?.cleartext === true, false);
  }

  const textDevHits = [...plistDevHits];
  for (const name of zip.names) {
    if (!name.startsWith('Payload/') || name.endsWith('/')) continue;
    if (scannedPlists.has(name) || scannedExecutables.has(name)) continue;
    if (!TEXT_FILE_EXT_RE.test(name)) continue;
    const raw = zip.read(name);
    if (!raw) continue;
    const checkHardcodedUrls = !THIRD_PARTY_BUNDLE_PREFIXES.some((prefix) => name.startsWith(prefix));
    const isBinaryPlist = raw.length >= 8 && raw.subarray(0, 8).toString('ascii') === 'bplist00';
    if (isBinaryPlist || /\.(plist|xcprivacy)$/i.test(name)) {
      try {
        const parsed = parsePlist(raw);
        for (const [keyPath, str] of collectPlistStrings(parsed)) {
          textDevHits.push(...findDevTextFindings(`${name}:${keyPath}`, str, { checkHardcodedUrls }));
        }
        continue;
      } catch {
        // Fall through to plain-text scan if the file is not a valid plist.
      }
    }
    textDevHits.push(...findDevTextFindings(name, decodeTextBuffer(raw), { checkHardcodedUrls }));
  }
  checkEq('no dev endpoints in bundle text files or plists', textDevHits, []);
  checkEq('no dev endpoints or debug hooks in executables', binaryDevHits, []);

  const frameworks = zip.has(`${APP}/Frameworks`) ? zip.listDir(`${APP}/Frameworks`) : [];
  notes.push(`frameworks: ${frameworks.length ? frameworks.join(', ') : 'none'}`);

  const failed = assertions.filter((a) => !a.ok);
  return {
    passed: failed.length === 0,
    ipaPath,
    phoneOnly,
    totalAssertions: assertions.length,
    failedCount: failed.length,
    failedNames: failed.map((a) => a.name),
    assertions,
    notes,
  };
}

export function formatReport(result) {
  const lines = [];
  for (const a of result.assertions) {
    lines.push(
      `${a.ok ? 'PASS' : 'FAIL'}  ${a.name}: ${JSON.stringify(a.actual)}${a.ok ? '' : ` (expected ${JSON.stringify(a.expected)})`}`,
    );
  }
  for (const note of result.notes) lines.push(`      ${note}`);
  if (result.passed) {
    lines.push(`RESULT: PASS (${result.totalAssertions}/${result.totalAssertions} assertions passed)`);
  } else {
    lines.push(`RESULT: FAIL (${result.failedCount}/${result.totalAssertions} assertions failed: ${result.failedNames.join(', ')})`);
  }
  return lines.join('\n');
}

function parseCliArgs(argv) {
  const positional = [];
  let phoneOnly = false;
  let projectSpecPath;
  let noProjectSpec = false;
  let jsonOut = null;

  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '--phone-only') phoneOnly = true;
    else if (arg === '--no-project-spec') noProjectSpec = true;
    else if (arg === '--project-spec') projectSpecPath = argv[++i];
    else if (arg === '--json') jsonOut = argv[++i];
    else positional.push(arg);
  }

  return {
    ipaPath: positional[0],
    expectedBuildSha: positional[1] || null,
    phoneOnly,
    projectSpecPath: noProjectSpec ? null : projectSpecPath,
    jsonOut,
  };
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const opts = parseCliArgs(process.argv.slice(2));
  const result = inspectIpa(opts.ipaPath, {
    expectedBuildSha: opts.expectedBuildSha,
    phoneOnly: opts.phoneOnly,
    ...(opts.projectSpecPath !== undefined ? { projectSpecPath: opts.projectSpecPath } : {}),
  });
  console.log(formatReport(result));
  if (opts.jsonOut) {
    mkdirSync(path.dirname(path.resolve(opts.jsonOut)), { recursive: true });
    writeFileSync(opts.jsonOut, JSON.stringify(result, null, 2) + '\n');
  }
  process.exit(result.passed ? 0 : 1);
}
