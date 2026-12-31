#!/bin/bash
# macOS CI only. Runs the phone app and the Watch app in two paired simulators with invented data: the Watch
# logs two sets and undoes the second (TestScript in ios/Watch/Debug.swift); the backend must end up with
# exactly the first. Usage: pair-test.sh <phone app> <watch app> <OS version> <phone sim name> <watch sim name>
set -uo pipefail
mkdir -p build/shots
. "$(dirname "$0")/sim.sh"
fail() { say "FAIL  $*"; load; status; exit 1; }
status() { run 30 xcrun simctl list pairs >&2; run 30 xcrun simctl list devices booted >&2; }
say "+ find the simulators '$4' and '$5' on $3"
phone=$(find_sim "iOS $3" "$4"); watch=$(find_sim "watchOS $3" "$5")
say "phone ${phone:-not found}, watch ${watch:-not found}"
[ -n "$phone" ] && [ -n "$watch" ] || fail "simulator missing"
pairs=$(run 60 xcrun simctl list pairs); echo "$pairs"
if grep -B3 "$phone" <<<"$pairs" | grep -qi "$watch"; then say "already paired"
else
  pair=$(run 60 xcrun simctl pair "$watch" "$phone") || fail "pairing"
  run 60 xcrun simctl pair_activate "$pair"
fi
# Boot and warm the phone's WebView BEFORE booting the Watch: a cold WKWebView on CI takes ~4-5 min
# and stalls if a Watch simulator is booted concurrently.
run 400 xcrun simctl bootstatus "$phone" -b || fail "phone boot"
node server/mock-server.mjs --port 8791 > build/pair-server.log 2>&1 & server=$!
trap 'kill $server' EXIT
run 180 xcrun simctl install "$phone" "$1" || fail "phone install"
export SIMCTL_CHILD_LIFTLOG_TEST_SERVER=http://127.0.0.1:8791 SIMCTL_CHILD_LIFTLOG_TEST_CODE=test-only-sync-code-0001
run 120 xcrun simctl launch "$phone" com.nickweseman.liftlog || fail "phone launch"
phone_ready=0
for i in $(seq 1 240); do
  if grep -q 'GET /api/sync' build/pair-server.log; then phone_ready=1; break; fi
  sleep 2
done
say "phone page asked for its data after $((i * 2)) s (ready=$phone_ready)"
[ "$phone_ready" -eq 1 ] || { run 20 xcrun simctl io "$phone" screenshot "build/shots/pair-phone-not-ready.png"; fail "phone page never synced"; }
sleep 5
run 400 xcrun simctl bootstatus "$watch" -b || fail "watch boot"
status
run 180 xcrun simctl install "$watch" "$2" || fail "Watch install"
sleep 5
SIMCTL_CHILD_LIFTLOG_SCRIPT=1 run 120 xcrun simctl launch "$watch" com.nickweseman.liftlog.watchkitapp || fail "Watch launch"
reps() { curl -s -m 5 -H 'Authorization: Bearer test-only-sync-code-0001' http://127.0.0.1:8791/api/sync |
  node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>console.log((JSON.parse(s).data.session.sets.t1||[]).filter(r=>r.logged).map(r=>r.reps).join(",")))'; }
shot() { run 20 xcrun simctl io "$phone" screenshot "build/shots/pair-$1-phone.png"; run 20 xcrun simctl io "$watch" screenshot "build/shots/pair-$1-watch.png"; }
seen=""
for i in $(seq 1 120); do
  now=$(reps)
  if [ "$now" != "${last-none}" ]; then echo "$(date +%T) backend has reps: [$now]"; seen="$seen [$now]"; last=$now; [ -n "$now" ] && shot "$i"; fi
  [ "$seen" = " [] [11] [11,12] [11]" ] && { echo "PASS  Watch log, log, undo reached the backend in order"; exit 0; }
  sleep 2
done
shot end
fail "saw:$seen"
