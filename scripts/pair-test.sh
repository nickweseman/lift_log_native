#!/bin/bash
# macOS CI only. Runs the phone app and the Watch app in two paired simulators with invented data: the Watch
# ticks warm-ups 1..3 (confirming with the phone while writing zero working sets), then logs two sets and
# undoes the second (TestScript in ios/Watch/Debug.swift); the backend must end up with exactly the first.
# Usage: pair-test.sh <phone app> <watch app> <OS version> <phone sim name> <watch sim name>
set -uo pipefail
mkdir -p build/shots
. "$(dirname "$0")/sim.sh"
phone= watch= server=
dump_logs() {
  if [ -n "$phone" ]; then
    say "--- phone WatchLink log ---"
    run 30 xcrun simctl spawn "$phone" log show --last 10m --style compact --predicate 'subsystem == "com.nickweseman.liftlog"' 2>&1 | tail -40 >&2 || true
  fi
  if [ -n "$watch" ]; then
    say "--- watch PhoneLink log ---"
    run 30 xcrun simctl spawn "$watch" log show --last 10m --style compact --predicate 'subsystem == "com.nickweseman.liftlog"' 2>&1 | tail -40 >&2 || true
  fi
}
cleanup() { [ -n "$server" ] && kill "$server" 2>/dev/null || true; }
trap cleanup EXIT
status() { run 60 xcrun simctl list pairs >&2; run 30 xcrun simctl list devices booted >&2; }
fail() { say "FAIL  $*"; dump_logs; load; status; exit 1; }
say "+ find the simulators '$4' and '$5' on $3"
phone=$(find_sim "iOS $3" "$4"); watch=$(find_sim "watchOS $3" "$5")
say "phone ${phone:-not found}, watch ${watch:-not found}"
[ -n "$phone" ] && [ -n "$watch" ] || fail "simulator missing"
pairs=$(run 60 xcrun simctl list pairs); echo "$pairs"
pair_id=$(awk -v w="$watch" -v p="$phone" '/^[^ ]/ && $1 ~ /-/{id=$1; hw=0; hp=0} index($0,w){hw=1} index($0,p){hp=1} hw && hp{print id; exit}' <<<"$pairs")
if [ -n "$pair_id" ]; then
  say "already paired ($pair_id)"
  run 60 xcrun simctl pair_activate "$pair_id" || true
else
  pair_id=$(run 60 xcrun simctl pair "$watch" "$phone") || fail "pairing"
  run 60 xcrun simctl pair_activate "$pair_id"
fi
# 1. Boot and warm the phone's WebView BEFORE booting the Watch: a cold WKWebView on CI takes ~4-5 min
#    and stalls if a Watch simulator is booted concurrently.
run 400 xcrun simctl bootstatus "$phone" -b || fail "phone boot"
node server/mock-server.mjs --port 8791 > build/pair-server.log 2>&1 & server=$!
run 180 xcrun simctl install "$phone" "$1" || fail "phone install"
export SIMCTL_CHILD_LIFTLOG_TEST_SERVER=http://127.0.0.1:8791 SIMCTL_CHILD_LIFTLOG_TEST_CODE=test-only-sync-code-0001
run 120 xcrun simctl launch "$phone" com.nickweseman.liftlog || fail "phone launch"
phone_ready=0
for i in $(seq 1 240); do
  if grep -q 'GET /api/sync' build/pair-server.log; then phone_ready=1; break; fi
  sleep 2
done
say "phone warm-up asked for its data after $((i * 2)) s (ready=$phone_ready)"
[ "$phone_ready" -eq 1 ] || { run 20 xcrun simctl io "$phone" screenshot "build/shots/pair-phone-not-ready.png"; fail "phone page never synced"; }
# Stop the phone app while watchOS boots so WebKit does not contend with the Watch cold boot.
run 30 xcrun simctl terminate "$phone" com.nickweseman.liftlog || true
# 2. Boot the Watch and install LiftLogWatch so both paired simulators and both apps are ready together.
run 400 xcrun simctl bootstatus "$watch" -b || fail "watch boot"
run 180 xcrun simctl install "$watch" "$2" || fail "Watch install"
sleep 10
status
# 3. Reset mock server and relaunch the phone app (WebView is warm) so WCSession activates with Watch installed.
curl -s -m 10 http://127.0.0.1:8791/test/reset || fail "server reset"
before_syncs=$(grep -c 'GET /api/sync' build/pair-server.log || true)
run 120 xcrun simctl launch "$phone" com.nickweseman.liftlog || fail "phone relaunch"
phone_ready=0
for i in $(seq 1 90); do
  now_syncs=$(grep -c 'GET /api/sync' build/pair-server.log || true)
  if [ "$now_syncs" -gt "$before_syncs" ]; then phone_ready=1; break; fi
  sleep 2
done
say "phone relaunch asked for its data after $((i * 2)) s (ready=$phone_ready)"
[ "$phone_ready" -eq 1 ] || { run 20 xcrun simctl io "$phone" screenshot "build/shots/pair-phone-relaunch-not-ready.png"; fail "phone relaunch never synced"; }
sleep 5
# 4. Launch the Watch app with the scripted 2-log + 1-undo sequence.
SIMCTL_CHILD_LIFTLOG_SCRIPT=1 run 120 xcrun simctl launch "$watch" com.nickweseman.liftlog.watchkitapp || fail "Watch launch"
# Poll inside a single Node process to avoid repeated curl+node forks under simulator load.
node --input-type=module -e '
import { execFileSync } from "node:child_process";
const [phone, watch] = process.argv.slice(1);
const shot = (tag) => {
  for (const [id, role] of [[phone, "phone"], [watch, "watch"]]) {
    try { execFileSync("xcrun", ["simctl", "io", id, "screenshot", `build/shots/pair-${tag}-${role}.png`], { timeout: 20000, stdio: "inherit" }); } catch {}
  }
};
let seen = "", last = null;
for (let i = 1; i <= 150; i++) {
  try {
    const res = await fetch("http://127.0.0.1:8791/api/sync", {
      headers: { Authorization: "Bearer test-only-sync-code-0001" },
      signal: AbortSignal.timeout(5000),
    });
    const json = await res.json();
    const now = (json.data?.session?.sets?.t1 || []).filter((r) => r.logged).map((r) => r.reps).join(",");
    if (now !== last) {
      console.log(`${new Date().toTimeString().slice(0, 8)} backend has reps: [${now}]`);
      seen += ` [${now}]`;
      last = now;
      if (now) shot(String(i));
    }
    if (seen === " [] [11] [11,12] [11]") {
      console.log("PASS  Watch warm-ups (3/3 confirmed) + log, log, undo reached the backend in order");
      process.exit(0);
    }
  } catch {}
  await new Promise((r) => setTimeout(r, 2000));
}
shot("end");
console.error(`saw:${seen}`);
process.exit(1);
' "$phone" "$watch" || fail "paired watch sequence did not complete"
dump_logs
