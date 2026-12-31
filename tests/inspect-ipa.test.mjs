// Unit tests for cross-platform static IPA inspection (ZIP, plist, Mach-O, entitlements, dev endpoints).
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { deflateRawSync } from 'node:zlib';
import { ROOT } from '../scripts/build-web.mjs';
import { inspectMachO, parsePlist, parseProjectEntitlements, readZip } from '../scripts/ipa-parsers.mjs';
import { formatReport, inspectIpa } from '../scripts/inspect-ipa.mjs';

const APP = 'Payload/LiftLog.app';
const WIDGET = `${APP}/PlugIns/LiftLogWidget.appex`;
const WATCH = `${APP}/Watch/LiftLogWatch.app`;
const COMPLICATION = `${WATCH}/PlugIns/LiftLogComplication.appex`;

// Builds a minimal valid ZIP archive buffer (supports both stored and deflated entries).
function buildZip(files) {
  const localParts = [];
  const cdParts = [];
  let offset = 0;
  for (const [name, content, { deflate = true } = {}] of files) {
    const nameBuf = Buffer.from(name, 'utf8');
    const raw = Buffer.isBuffer(content) ? content : Buffer.from(content, 'utf8');
    const comp = deflate ? deflateRawSync(raw) : raw;
    const method = deflate ? 8 : 0;

    const local = Buffer.alloc(30 + nameBuf.length);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(method, 8);
    local.writeUInt32LE(comp.length, 18);
    local.writeUInt32LE(raw.length, 22);
    local.writeUInt16LE(nameBuf.length, 26);
    nameBuf.copy(local, 30);
    localParts.push(local, comp);

    const cd = Buffer.alloc(46 + nameBuf.length);
    cd.writeUInt32LE(0x02014b50, 0);
    cd.writeUInt16LE(20, 4);
    cd.writeUInt16LE(20, 6);
    cd.writeUInt16LE(method, 10);
    cd.writeUInt32LE(comp.length, 20);
    cd.writeUInt32LE(raw.length, 24);
    cd.writeUInt16LE(nameBuf.length, 28);
    cd.writeUInt32LE(offset, 42);
    nameBuf.copy(cd, 46);
    cdParts.push(cd);

    offset += local.length + comp.length;
  }
  const cdBuf = Buffer.concat(cdParts);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(files.length, 8);
  eocd.writeUInt16LE(files.length, 10);
  eocd.writeUInt32LE(cdBuf.length, 12);
  eocd.writeUInt32LE(offset, 16);
  return Buffer.concat([...localParts, cdBuf, eocd]);
}

function toXmlPlist(val, indent = '') {
  const esc = (s) => String(s).replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
  const inner = (v, pad) => {
    if (typeof v === 'boolean') return `${pad}<${v ? 'true' : 'false'}/>`;
    if (typeof v === 'number') return `${pad}<integer>${v}</integer>`;
    if (typeof v === 'string') return `${pad}<string>${esc(v)}</string>`;
    if (Array.isArray(v)) {
      if (!v.length) return `${pad}<array/>`;
      return `${pad}<array>\n${v.map((x) => inner(x, pad + '  ')).join('\n')}\n${pad}</array>`;
    }
    if (v && typeof v === 'object') {
      const keys = Object.keys(v);
      if (!keys.length) return `${pad}<dict/>`;
      return `${pad}<dict>\n${keys.map((k) => `${pad}  <key>${esc(k)}</key>\n${inner(v[k], pad + '  ')}`).join('\n')}\n${pad}</dict>`;
    }
    throw new Error(`Unsupported test plist value: ${typeof v}`);
  };
  return `<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0">\n${inner(val, indent)}\n</plist>\n`;
}

// Builds a minimal bplist00 binary plist covering dicts, arrays, strings, ints, booleans.
function toBinaryPlist(root) {
  const objects = [];
  const add = (val) => {
    const idx = objects.length;
    objects.push(null);
    if (typeof val === 'boolean') {
      objects[idx] = Buffer.from([val ? 0x09 : 0x08]);
    } else if (typeof val === 'number') {
      const b = Buffer.alloc(5);
      b[0] = 0x12; // 4-byte int
      b.writeUInt32BE(val, 1);
      objects[idx] = b;
    } else if (typeof val === 'string') {
      const strBuf = Buffer.from(val, 'latin1');
      if (strBuf.length < 15) {
        objects[idx] = Buffer.concat([Buffer.from([0x50 | strBuf.length]), strBuf]);
      } else {
        const lenBuf = Buffer.alloc(3);
        lenBuf[0] = 0x5f;
        lenBuf[1] = 0x10;
        lenBuf[2] = strBuf.length;
        objects[idx] = Buffer.concat([lenBuf, strBuf]);
      }
    } else if (Array.isArray(val)) {
      const refs = val.map((item) => add(item));
      const head = refs.length < 15 ? Buffer.from([0xa0 | refs.length]) : Buffer.from([0xaf, 0x10, refs.length]);
      objects[idx] = Buffer.concat([head, Buffer.from(refs)]);
    } else if (val && typeof val === 'object') {
      const entries = Object.entries(val);
      const keyRefs = entries.map(([k]) => add(k));
      const valRefs = entries.map(([, v]) => add(v));
      const head = entries.length < 15 ? Buffer.from([0xd0 | entries.length]) : Buffer.from([0xdf, 0x10, entries.length]);
      objects[idx] = Buffer.concat([head, Buffer.from(keyRefs), Buffer.from(valRefs)]);
    }
    return idx;
  };
  add(root);
  const header = Buffer.from('bplist00', 'ascii');
  const offsets = [];
  let cursor = header.length;
  for (const obj of objects) {
    offsets.push(cursor);
    cursor += obj.length;
  }
  const offsetTableOffset = cursor;
  const offsetTable = Buffer.alloc(offsets.length * 2);
  offsets.forEach((off, i) => offsetTable.writeUInt16BE(off, i * 2));
  const trailer = Buffer.alloc(32);
  trailer[6] = 2; // offsetIntSize
  trailer[7] = 1; // objectRefSize
  trailer.writeBigUInt64BE(BigInt(objects.length), 8);
  trailer.writeBigUInt64BE(0n, 16);
  trailer.writeBigUInt64BE(BigInt(offsetTableOffset), 24);
  return Buffer.concat([header, ...objects, offsetTable, trailer]);
}

// Builds a minimal thin 64-bit Mach-O binary, optionally with LC_CODE_SIGNATURE + embedded entitlements XML.
function buildMachO({ cputype = 0x0100000c, cpusubtype = 0, entitlementsXml = null, extraString = '' } = {}) {
  const header = Buffer.alloc(32);
  header.writeUInt32LE(0xfeedfacf, 0); // MH_MAGIC_64
  header.writeUInt32LE(cputype, 4);
  header.writeUInt32LE(cpusubtype, 8);
  header.writeUInt32LE(2, 12); // MH_EXECUTE

  const payloadParts = [];
  const cmdParts = [];
  let dataOffset = 32;

  if (entitlementsXml !== null) {
    header.writeUInt32LE(1, 16); // ncmds
    header.writeUInt32LE(16, 20); // sizeofcmds
    dataOffset += 16;

    const xmlBuf = Buffer.from(entitlementsXml, 'utf8');
    const entBlob = Buffer.alloc(8 + xmlBuf.length);
    entBlob.writeUInt32BE(0xfade7171, 0); // CSMAGIC_EMBEDDED_ENTITLEMENTS
    entBlob.writeUInt32BE(entBlob.length, 4);
    xmlBuf.copy(entBlob, 8);

    const superLen = 12 + 8 + entBlob.length;
    const superBlob = Buffer.alloc(12 + 8);
    superBlob.writeUInt32BE(0xfade0cc0, 0); // CSMAGIC_EMBEDDED_SIGNATURE
    superBlob.writeUInt32BE(superLen, 4);
    superBlob.writeUInt32BE(1, 8); // count
    superBlob.writeUInt32BE(5, 12); // CSSLOT_ENTITLEMENTS
    superBlob.writeUInt32BE(20, 16); // offset to entBlob

    const sigCmd = Buffer.alloc(16);
    sigCmd.writeUInt32LE(0x1d, 0); // LC_CODE_SIGNATURE
    sigCmd.writeUInt32LE(16, 4);
    sigCmd.writeUInt32LE(dataOffset, 8);
    sigCmd.writeUInt32LE(superLen, 12);

    cmdParts.push(sigCmd);
    payloadParts.push(superBlob, entBlob);
  }
  if (extraString) payloadParts.push(Buffer.from(extraString, 'utf8'));
  return Buffer.concat([header, ...cmdParts, ...payloadParts]);
}

function makeFixtureFiles({
  phoneOnly = false,
  signed = !phoneOnly, // CI signs the full IPA ad hoc (scripts/adhoc-sign.sh), never the phone-only one
  phoneHealthKit = true,
  watchHealthKit = true,
  watchAppGroups = ['group.com.nickweseman.liftlog'],
  complicationAppGroups = ['group.com.nickweseman.liftlog'],
  phonePlist = {},
  widgetPlist = {},
  watchPlist = {},
  complicationPlist = {},
  capacitorConfig = {},
  phoneMachO = {},
  watchMachO = {},
  complicationMachO = {},
  extraFiles = [],
  omitPaths = [],
} = {}) {
  const entXml = (groups, health = false) => toXmlPlist({
    ...(groups ? { 'com.apple.security.application-groups': groups } : {}),
    ...(health ? { 'com.apple.developer.healthkit': true } : {}),
  });
  const healthTexts = { NSHealthShareUsageDescription: 'Shows heart rate.', NSHealthUpdateUsageDescription: 'Saves workouts.' };
  const files = new Map([
    [`${APP}/Info.plist`, toBinaryPlist({
      CFBundleIdentifier: 'com.nickweseman.liftlog',
      CFBundleDisplayName: 'Lift Log',
      CFBundleExecutable: 'LiftLog',
      CFBundlePackageType: 'APPL',
      CFBundleShortVersionString: '0.1.0',
      CFBundleVersion: '1',
      CFBundleSupportedPlatforms: ['iPhoneOS'],
      UIDeviceFamily: [1],
      MinimumOSVersion: '27.0',
      UISupportedInterfaceOrientations: ['UIInterfaceOrientationPortrait'],
      UIApplicationSceneManifest: { UIApplicationSupportsMultipleScenes: false },
      UILaunchScreen: { UIColorName: 'LaunchBackground' },
      NSAppTransportSecurity: { NSAllowsLocalNetworking: true },
      NSSupportsLiveActivities: true,
      LiftLogBuild: 'f381010',
      ...healthTexts,
      ...phonePlist,
    })],
    [`${APP}/LiftLog`, buildMachO({ entitlementsXml: signed ? entXml(null, phoneHealthKit) : null, ...phoneMachO })],
    [`${WIDGET}/Info.plist`, toBinaryPlist({
      CFBundleIdentifier: 'com.nickweseman.liftlog.widget',
      CFBundleDisplayName: 'Lift Log',
      CFBundleExecutable: 'LiftLogWidget',
      CFBundlePackageType: 'XPC!',
      CFBundleShortVersionString: '0.1.0',
      CFBundleVersion: '1',
      CFBundleSupportedPlatforms: ['iPhoneOS'],
      UIDeviceFamily: [1],
      MinimumOSVersion: '27.0',
      NSExtension: { NSExtensionPointIdentifier: 'com.apple.widgetkit-extension' },
      ...widgetPlist,
    })],
    [`${WIDGET}/LiftLogWidget`, buildMachO({ entitlementsXml: signed ? toXmlPlist({}) : null })],
    [`${APP}/public/index.html`, '<!doctype html><html><body><div id="restbar"></div><script src="native/native-pre.js"></script><script src="native/rest-rules.js"></script><script src="native/native-ui.js"></script><script src="native/watch-sync.js"></script></body></html>'],
    [`${APP}/public/native/native-pre.js`, 'console.log("native-pre");'],
    [`${APP}/public/native/rest-rules.js`, 'console.log("rest-rules");'],
    [`${APP}/public/native/native-ui.js`, 'console.log("native");'],
    [`${APP}/public/native/watch-sync.js`, 'console.log("watch-sync");'],
    [`${APP}/public/native/native.css`, '#restbar{}'],
    [`${APP}/public/js/store.js`, 'console.log("store");'],
    [`${APP}/capacitor.config.json`, JSON.stringify({
      appId: 'com.nickweseman.liftlog',
      appName: 'Lift Log',
      webDir: 'public',
      loggingBehavior: 'none',
      packageClassList: [],
      ...capacitorConfig,
    })],
    [`${APP}/Metadata.appintents/version.json`, '{"version":1}'],
    [`${APP}/silence.wav`, Buffer.from('RIFF....WAVE')],
  ]);

  if (!phoneOnly) {
    files.set(`${WATCH}/Info.plist`, toBinaryPlist({
      CFBundleIdentifier: 'com.nickweseman.liftlog.watchkitapp',
      CFBundleDisplayName: 'Lift Log',
      CFBundleExecutable: 'LiftLogWatch',
      CFBundlePackageType: 'APPL',
      CFBundleShortVersionString: '0.1.0',
      CFBundleVersion: '1',
      CFBundleSupportedPlatforms: ['WatchOS'],
      UIDeviceFamily: [4],
      MinimumOSVersion: '27.0',
      WKApplication: true,
      WKCompanionAppBundleIdentifier: 'com.nickweseman.liftlog',
      WKBackgroundModes: ['physical-therapy', 'workout-processing'],
      ...healthTexts,
      ...watchPlist,
    }));
    files.set(`${WATCH}/LiftLogWatch`, buildMachO({
      entitlementsXml: signed ? entXml(watchAppGroups, watchHealthKit) : null,
      ...watchMachO,
    }));
    files.set(`${COMPLICATION}/Info.plist`, toBinaryPlist({
      CFBundleIdentifier: 'com.nickweseman.liftlog.watchkitapp.widget',
      CFBundleDisplayName: 'Lift Log',
      CFBundleExecutable: 'LiftLogComplication',
      CFBundlePackageType: 'XPC!',
      CFBundleShortVersionString: '0.1.0',
      CFBundleVersion: '1',
      CFBundleSupportedPlatforms: ['WatchOS'],
      UIDeviceFamily: [4],
      MinimumOSVersion: '27.0',
      NSExtension: { NSExtensionPointIdentifier: 'com.apple.widgetkit-extension' },
      ...complicationPlist,
    }));
    files.set(`${COMPLICATION}/LiftLogComplication`, buildMachO({
      entitlementsXml: signed ? entXml(complicationAppGroups) : null,
      ...complicationMachO,
    }));
  }

  for (const [k, v] of extraFiles) files.set(k, v);
  for (const k of omitPaths) files.delete(k);
  return [...files.entries()];
}

function withTempIpa(files, fn) {
  const dir = mkdtempSync(path.join(tmpdir(), 'inspect-ipa-test-'));
  try {
    const ipaPath = path.join(dir, 'LiftLog.ipa');
    writeFileSync(ipaPath, buildZip(files));
    return fn(ipaPath, dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

test('parsers: binary plist, XML plist, Mach-O entitlements, and project.yml App Groups', () => {
  const sample = { str: 'Lift Log', flag: true, off: false, nums: [1, 4], nested: { id: 'com.nickweseman.liftlog' } };
  assert.deepEqual(parsePlist(toBinaryPlist(sample)), sample);
  assert.deepEqual(parsePlist(toXmlPlist(sample)), sample);

  const signedBin = buildMachO({
    entitlementsXml: toXmlPlist({ 'com.apple.security.application-groups': ['group.com.nickweseman.liftlog.TEAM123'] }),
  });
  const parsed = inspectMachO(signedBin);
  assert.deepEqual(parsed.archs, ['arm64']);
  assert.equal(parsed.hasCodeSignature, true);
  assert.deepEqual(parsed.entitlements, { 'com.apple.security.application-groups': ['group.com.nickweseman.liftlog.TEAM123'] });

  const specEnts = parseProjectEntitlements(readFileSync(path.join(ROOT, 'project.yml'), 'utf8'));
  assert.deepEqual(specEnts.LiftLogWatch.properties['com.apple.security.application-groups'], ['group.com.nickweseman.liftlog']);
  assert.equal(specEnts.LiftLog.properties['com.apple.developer.healthkit'], true);
  assert.equal(specEnts.LiftLogWatch.properties['com.apple.developer.healthkit'], true);
  assert.deepEqual(specEnts.LiftLogComplication.properties['com.apple.security.application-groups'], ['group.com.nickweseman.liftlog']);
});

test('full IPA as CI signs it passes all static assertions, HealthKit included', () => {
  withTempIpa(makeFixtureFiles(), (ipaPath) => {
    const res = inspectIpa(ipaPath, { expectedBuildSha: 'f381010' });
    assert.equal(res.passed, true, formatReport(res));
    for (const name of ['phone', 'watch']) {
      assert.ok(res.assertions.some((a) => a.name === `entitlement: ${name} HealthKit (embedded)` && a.ok));
    }
  });
});

test('HealthKit must be embedded in the phone and Watch executables, not only declared in project.yml', () => {
  const failures = (options) => withTempIpa(makeFixtureFiles(options), (ipaPath) =>
    inspectIpa(ipaPath, { expectedBuildSha: 'f381010' }).failedNames);
  assert.deepEqual(failures({ signed: false }), ['entitlement: phone HealthKit (embedded)', 'entitlement: watch HealthKit (embedded)']);
  assert.deepEqual(failures({ watchHealthKit: false }), ['entitlement: watch HealthKit (embedded)']);
  assert.deepEqual(failures({ phoneHealthKit: false }), ['entitlement: phone HealthKit (embedded)']);
  assert.deepEqual(failures({ watchPlist: { NSHealthShareUsageDescription: '' } }), ['watch NSHealthShareUsageDescription']);
});

test('full signed IPA verifies embedded Mach-O App Groups entitlements directly', () => {
  withTempIpa(makeFixtureFiles({
    signed: true,
    watchAppGroups: ['group.com.nickweseman.liftlog.ABC123DEF4'],
    complicationAppGroups: ['group.com.nickweseman.liftlog.ABC123DEF4'],
  }), (ipaPath) => {
    const res = inspectIpa(ipaPath, { expectedBuildSha: 'f381010', projectSpecPath: null });
    assert.equal(res.passed, true, formatReport(res));
    assert.ok(res.assertions.some((a) => a.name === 'entitlement: watch App Groups (embedded)' && a.ok));
    assert.ok(res.assertions.some((a) => a.name === 'entitlement: complication App Groups (embedded)' && a.ok));
  });
});

test('phone-only IPA passes with Watch folder absent', () => {
  withTempIpa(makeFixtureFiles({ phoneOnly: true }), (ipaPath) => {
    const res = inspectIpa(ipaPath, { expectedBuildSha: 'f381010', phoneOnly: true });
    assert.equal(res.passed, true, formatReport(res));
  });
});

test('fails with named assertions on wrong bundle IDs, minimum OS, or missing embedded watch app', () => {
  withTempIpa(makeFixtureFiles({
    phonePlist: { CFBundleIdentifier: 'com.wrong.phone', MinimumOSVersion: '26.0', LiftLogBuild: 'dev' },
    widgetPlist: { CFBundleIdentifier: 'com.wrong.widget' },
    omitPaths: [
      `${WATCH}/Info.plist`,
      `${WATCH}/LiftLogWatch`,
      `${COMPLICATION}/Info.plist`,
      `${COMPLICATION}/LiftLogComplication`,
    ],
  }), (ipaPath) => {
    const res = inspectIpa(ipaPath, { expectedBuildSha: 'f381010' });
    assert.equal(res.passed, false);
    for (const expectedName of [
      'embedded watch app present',
      'phone bundle ID',
      'phone minimum OS',
      'phone build marker',
      'widget bundle ID',
    ]) {
      assert.ok(res.failedNames.includes(expectedName), `expected failure "${expectedName}" in ${JSON.stringify(res.failedNames)}`);
    }
  });
});

test('fails with named assertions on missing Live Activities, background modes, and App Groups', () => {
  withTempIpa(makeFixtureFiles({
    signed: true,
    watchAppGroups: ['group.com.someoneelse.wrong'],
    complicationAppGroups: [],
    phonePlist: { NSSupportsLiveActivities: false },
    watchPlist: { WKBackgroundModes: [], WKCompanionAppBundleIdentifier: 'com.wrong.companion' },
  }), (ipaPath) => {
    const res = inspectIpa(ipaPath, { expectedBuildSha: 'f381010', projectSpecPath: null });
    assert.equal(res.passed, false);
    for (const expectedName of [
      'entitlement/capability: phone Live Activities enabled',
      'entitlement/capability: watch background modes',
      'watch companion bundle ID',
      'entitlement: watch App Groups (embedded)',
      'entitlement: complication App Groups (embedded)',
    ]) {
      assert.ok(res.failedNames.includes(expectedName), `expected failure "${expectedName}" in ${JSON.stringify(res.failedNames)}`);
    }
  });
});

test('fails with named assertions when unsigned IPA lacks App Groups in project.yml or contains provisioning profile', () => {
  withTempIpa(makeFixtureFiles({
    signed: false,
    extraFiles: [[`${APP}/embedded.mobileprovision`, 'mock-profile']],
  }), (ipaPath, dir) => {
    const brokenSpec = path.join(dir, 'project.yml');
    writeFileSync(brokenSpec, 'targets:\n  LiftLogWatch:\n    type: application\n');
    const res = inspectIpa(ipaPath, { expectedBuildSha: 'f381010', projectSpecPath: brokenSpec });
    assert.equal(res.passed, false);
    assert.ok(res.failedNames.includes('unsigned IPA has no provisioning profiles'));
    assert.ok(res.failedNames.includes('entitlement: watch App Groups (project.yml for unsigned IPA)'));
    assert.ok(res.failedNames.includes('entitlement: complication App Groups (project.yml for unsigned IPA)'));
  });
});

test('fails with named assertions on dev endpoints, insecure ATS, preview plugin, debug hooks, and non-arm64 binary', () => {
  withTempIpa(makeFixtureFiles({
    phonePlist: { NSAppTransportSecurity: { NSAllowsArbitraryLoads: true } },
    capacitorConfig: { loggingBehavior: 'debug', server: { url: 'http://127.0.0.1:8790', cleartext: true } },
    phoneMachO: { cputype: 0x01000007, extraString: 'LIFTLOG_TEST_SERVER=http://127.0.0.1:8790' }, // x86_64 simulator + debug string
    extraFiles: [
      [`${APP}/public/native/preview-plugin.js`, 'window.preview = true;'],
      [`${APP}/public/native/native-ui.js`, 'const url = "http://localhost:8790/api/sync";'],
    ],
  }), (ipaPath) => {
    const res = inspectIpa(ipaPath, { expectedBuildSha: 'f381010' });
    assert.equal(res.passed, false);
    for (const expectedName of [
      'phone built for arm64 device',
      'phone ATS NSAllowsArbitraryLoads',
      'preview-plugin.js present',
      'capacitor.config.json loggingBehavior',
      'capacitor.config.json server.url',
      'capacitor.config.json server.cleartext',
      'no dev endpoints in bundle text files or plists',
      'no dev endpoints or debug hooks in executables',
    ]) {
      assert.ok(res.failedNames.includes(expectedName), `expected failure "${expectedName}" in ${JSON.stringify(res.failedNames)}`);
    }
  });
});

test('catches HTTPS, WebSocket, private LAN, and .local dev URLs in executables while allowing bare ServerAddress hostnames', () => {
  // Positive control: bare localhost / 127.0.0.1 literals (as in ServerAddress.swift) and non-private URLs pass.
  withTempIpa(makeFixtureFiles({
    phoneMachO: { extraString: 'https://\x00localhost\x00127.0.0.1\x00https://capacitorjs.com/\x00https://172.32.0.1/public' },
  }), (ipaPath) => {
    const res = inspectIpa(ipaPath, { expectedBuildSha: 'f381010' });
    assert.equal(res.passed, true, formatReport(res));
  });

  const binaryCases = [
    'https://localhost:3000',
    'https://127.0.0.1:8443',
    'https://0.0.0.0:3000',
    'ws://localhost:3000',
    'wss://localhost:3000',
    'http://192.168.1.5:3000',
    'https://10.0.0.5:8080',
    'http://172.16.0.2:3000',
    'https://172.31.255.1/api',
    'https://dev-mac.local:8443',
  ];
  for (const endpoint of binaryCases) {
    withTempIpa(makeFixtureFiles({
      phoneMachO: { extraString: `\0${endpoint}\0` },
    }), (ipaPath) => {
      const res = inspectIpa(ipaPath, { expectedBuildSha: 'f381010' });
      assert.equal(res.passed, false, `expected binary endpoint ${endpoint} to fail`);
      assert.ok(
        res.failedNames.includes('no dev endpoints or debug hooks in executables'),
        `expected executable failure for ${endpoint}, got ${JSON.stringify(res.failedNames)}`,
      );
    });
  }
});

test('catches ws:// and wss:// dev URLs in web assets and text files', () => {
  for (const wsUrl of ['ws://localhost:3000', 'wss://localhost:3000', 'ws://192.168.1.5:3000', 'wss://dev-mac.local:8443']) {
    withTempIpa(makeFixtureFiles({
      extraFiles: [[`${APP}/public/js/store.js`, `const sock = new WebSocket("${wsUrl}");`]],
    }), (ipaPath) => {
      const res = inspectIpa(ipaPath, { expectedBuildSha: 'f381010' });
      assert.equal(res.passed, false, `expected WebSocket endpoint ${wsUrl} to fail`);
      assert.ok(
        res.failedNames.includes('no dev endpoints in bundle text files or plists'),
        `expected text failure for ${wsUrl}, got ${JSON.stringify(res.failedNames)}`,
      );
    });
  }
});

test('scans text files and extra plists across every bundle (phone, widget, Watch, complication)', () => {
  const bundleCases = [
    [`${APP}/config.json`, '{"u":"http://localhost:8790"}'],
    [`${WIDGET}/config.json`, '{"u":"http://192.168.1.5:3000"}'],
    [`${WATCH}/config.json`, '{"u":"http://localhost:8790"}'],
    [`${COMPLICATION}/settings.plist`, toBinaryPlist({ endpoint: 'https://localhost:3000' })],
    [`${APP}/Capacitor_Capacitor.bundle/assets/native-bridge.js`, '// dev http://localhost:8790'],
  ];
  for (const [filePath, contents] of bundleCases) {
    withTempIpa(makeFixtureFiles({
      extraFiles: [[filePath, contents]],
    }), (ipaPath) => {
      const res = inspectIpa(ipaPath, { expectedBuildSha: 'f381010' });
      assert.equal(res.passed, false, `expected ${filePath} to fail`);
      assert.ok(
        res.failedNames.includes('no dev endpoints in bundle text files or plists'),
        `expected bundle text failure for ${filePath}, got ${JSON.stringify(res.failedNames)}`,
      );
    });
  }

  // Third-party Capacitor bundle doc comments remain allowed while dev endpoints inside it fail above.
  withTempIpa(makeFixtureFiles({
    extraFiles: [[`${APP}/Capacitor_Capacitor.bundle/assets/native-bridge.js`, '/*! Capacitor: https://capacitorjs.com/ - MIT License */']],
  }), (ipaPath) => {
    const res = inspectIpa(ipaPath, { expectedBuildSha: 'f381010' });
    assert.equal(res.passed, true, formatReport(res));
  });
});

test('fails with named assertion when bundled index.html is missing native script tags or restbar', () => {
  withTempIpa(makeFixtureFiles({
    extraFiles: [[`${APP}/public/index.html`, '<!doctype html><html><body><script src="js/main.js"></script></body></html>']],
  }), (ipaPath) => {
    const res = inspectIpa(ipaPath, { expectedBuildSha: 'f381010' });
    assert.equal(res.passed, false);
    assert.ok(
      res.failedNames.includes('bundled index.html loads native scripts and rest bar'),
      `expected index.html native-wiring failure, got ${JSON.stringify(res.failedNames)}`,
    );
  });
});

test('CLI exits 0 on valid IPA and exits 1 with named failure summary on failing IPA', () => {
  withTempIpa(makeFixtureFiles(), (ipaPath, dir) => {
    const jsonOut = path.join(dir, 'report.json');
    const out = execFileSync(process.execPath, [path.join(ROOT, 'scripts/inspect-ipa.mjs'), ipaPath, 'f381010', '--json', jsonOut], {
      encoding: 'utf8',
    });
    assert.match(out, /RESULT: PASS/);
    const report = JSON.parse(readFileSync(jsonOut, 'utf8'));
    assert.equal(report.passed, true);
  });

  withTempIpa(makeFixtureFiles({ phonePlist: { MinimumOSVersion: '18.0' } }), (ipaPath) => {
    assert.throws(
      () => execFileSync(process.execPath, [path.join(ROOT, 'scripts/inspect-ipa.mjs'), ipaPath, 'f381010'], { encoding: 'utf8', stdio: 'pipe' }),
      (err) => err.status === 1 && /FAIL\s+phone minimum OS/.test(err.stdout) && /RESULT: FAIL/.test(err.stdout),
    );
  });
});
