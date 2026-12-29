// Checks the built IPA without a device (macOS only: uses plutil and lipo). Fails if anything is off.
import { execFileSync } from 'node:child_process';
import { existsSync, mkdtempSync, readdirSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';

const ipa = process.argv[2];
const phoneOnly = process.argv.includes('--phone-only');
const dir = mkdtempSync(path.join(tmpdir(), 'ipa-'));
execFileSync('unzip', ['-q', ipa, '-d', dir]);
const app = path.join(dir, 'Payload/LiftLog.app');
const plist = (bundle) =>
  JSON.parse(execFileSync('plutil', ['-convert', 'json', '-o', '-', path.join(bundle, 'Info.plist')], { encoding: 'utf8' }));
let failed = false;
const check = (name, actual, expected) => {
  const ok = JSON.stringify(actual) === JSON.stringify(expected);
  failed ||= !ok;
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}: ${JSON.stringify(actual)}${ok ? '' : ` (expected ${JSON.stringify(expected)})`}`);
};

const widget = path.join(app, 'PlugIns/LiftLogWidget.appex');
const watch = path.join(app, 'Watch/LiftLogWatch.app');
const complication = path.join(watch, 'PlugIns/LiftLogComplication.appex');
if (!phoneOnly) check('watch extensions', readdirSync(path.join(watch, 'PlugIns')), ['LiftLogComplication.appex']);
check('phone extensions', readdirSync(path.join(app, 'PlugIns')), ['LiftLogWidget.appex']);
if (phoneOnly) check('Watch folder present', existsSync(path.join(app, 'Watch')), false);
else check('watch apps', readdirSync(path.join(app, 'Watch')), ['LiftLogWatch.app']);
for (const [name, bundle, id] of [
  ['phone', app, 'com.nickweseman.liftlog'],
  ['widget', widget, 'com.nickweseman.liftlog.widget'],
  ...(phoneOnly ? [] : [
    ['watch', watch, 'com.nickweseman.liftlog.watchkitapp'],
    ['complication', complication, 'com.nickweseman.liftlog.watchkitapp.widget'],
  ]),
]) {
  const info = plist(bundle);
  check(`${name} bundle ID`, info.CFBundleIdentifier, id);
  check(`${name} minimum OS`, info.MinimumOSVersion, '27.0');
  const executable = path.join(bundle, info.CFBundleExecutable);
  const archs = execFileSync('lipo', ['-archs', executable], { encoding: 'utf8' }).trim();
  check(`${name} is built for a device`, archs.split(' ').includes('arm64'), true);
  console.log(`      ${name} architectures: ${archs}, ${(statSync(executable).size / 1e6).toFixed(1)} MB`);
}
if (!phoneOnly) {
  check('watch belongs to phone app', plist(watch).WKCompanionAppBundleIdentifier, 'com.nickweseman.liftlog');
  check('watch may run during a rest', plist(watch).WKBackgroundModes, ['physical-therapy']);
}
check('Live Activities on', plist(app).NSSupportsLiveActivities, true);
check('build marker', plist(app).LiftLogBuild, process.argv[3]);
for (const [name, bundle] of [['widget', widget], ...(phoneOnly ? [] : [['complication', complication]])])
  check(`${name} type`, plist(bundle).NSExtension.NSExtensionPointIdentifier, 'com.apple.widgetkit-extension');
for (const file of ['public/index.html', 'public/native/native-ui.js', 'public/native/watch-sync.js', 'public/js/store.js', 'capacitor.config.json'])
  check(file, existsSync(path.join(app, file)), true);
check('Shortcuts actions', existsSync(path.join(app, 'Metadata.appintents')), true);
check('silent notification sound', existsSync(path.join(app, 'silence.wav')), true);
check('no preview plugin', existsSync(path.join(app, 'public/native/preview-plugin.js')), false);
check('no provisioning profile', existsSync(path.join(app, 'embedded.mobileprovision')), false);
console.log('      frameworks:', existsSync(path.join(app, 'Frameworks')) ? readdirSync(path.join(app, 'Frameworks')) : 'none');
process.exit(failed ? 1 : 0);
