// The CI simulator scripts must use the OS version they are given: the runner lists the same names under several.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import test from 'node:test';
import { ROOT } from '../scripts/build-web.mjs';

const bash = process.platform === 'win32' ? 'C:/Program Files/Git/bin/bash.exe' : 'bash';
const id = (n) => `${String(n).repeat(8)}-AAAA-BBBB-CCCC-${String(n).repeat(12)}`;
const list = `== Devices ==
-- iOS 27.0 --
    iPhone 18 Pro (${id(1)}) (Shutdown) 
-- iOS 27.2 --
    iPhone 18 Pro Max (${id(2)}) (Shutdown) 
    iPhone 18 Pro (${id(3)}) (Shutdown) 
-- watchOS 27.0 --
    Apple Watch SE 3 (40mm) (${id(4)}) (Shutdown) 
-- watchOS 27.2 --
    Apple Watch SE 3 (44mm) (${id(5)}) (Shutdown) 
    Apple Watch SE 3 (40mm) (${id(6)}) (Booted) 
`;
const pick = (os, name) => {
  const result = spawnSync(bash, ['-c', `set -o pipefail; . scripts/sim.sh; pick_sim '${os}' '${name}'`], { cwd: ROOT, input: list, encoding: 'utf8' });
  assert.equal(result.error, undefined);
  return { id: result.stdout.trim(), ok: result.status === 0 };
};

test('a simulator is picked by OS version and exact name', () => {
  assert.deepEqual(pick('watchOS 27.2', 'Apple Watch SE 3 (40mm)'), { id: id(6), ok: true });
  assert.deepEqual(pick('watchOS 27.0', 'Apple Watch SE 3 (40mm)'), { id: id(4), ok: true });
  assert.deepEqual(pick('iOS 27.2', 'iPhone 18 Pro'), { id: id(3), ok: true });
});

test('a missing OS version is an error, not another version', () => {
  assert.deepEqual(pick('iOS 27.3', 'iPhone 18 Pro'), { id: '', ok: false });
});

test('pair-test extracts the matching device pair UUID', () => {
  const pairs = `== Device Pairs ==
${id(7)} (active, disconnected)
    Watch: Apple Watch Series 12 (46mm) (${id(4)}) (Shutdown)
    Phone: iPhone 18 Pro Max (${id(1)}) (Shutdown)
${id(8)} (active, disconnected)
    Watch: Apple Watch Series 12 (46mm) (${id(5)}) (Shutdown)
    Phone: iPhone 18 Pro Max (${id(2)}) (Shutdown)
`;
  const cmd = `awk -v w="${id(5)}" -v p="${id(2)}" '/^[^ ]/ && $1 ~ /-/{id=$1; hw=0; hp=0} index($0,w){hw=1} index($0,p){hp=1} hw && hp{print id; exit}'`;
  const result = spawnSync(bash, ['-c', cmd], { cwd: ROOT, input: pairs, encoding: 'utf8' });
  assert.equal(result.error, undefined);
  assert.equal(result.status, 0);
  assert.equal(result.stdout.trim(), id(8));
});
