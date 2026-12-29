#!/bin/bash
# macOS CI only. Runs the phone app and the Watch app in two paired simulators with invented data: the Watch
# logs two sets and undoes the second (TestScript in ios/Watch/Debug.swift); the backend must end up with
# exactly the first. Usage: pair-test.sh <phone app> <watch app> <phone sim name> <watch sim name>
set -uo pipefail
mkdir -p build/shots
# Simulator commands sometimes never return. Each is written to the log before it runs, has a time limit in
# seconds, and logs its exit code (142 = ran out of time), so a hang shows exactly where it is.
say() { echo "$(date +%T) $*" >&2; }
limit() {
  perl -e '$s = shift; $p = fork; if (!$p) { exec @ARGV; exit 127 }
    $SIG{ALRM} = sub { kill 9, $p; exit 142 }; alarm $s; waitpid $p, 0; exit($? & 127 ? 128 + ($? & 127) : $? >> 8)' "$@"
}
run() {
  local seconds=$1 code; shift
  say "+ $* (limit ${seconds}s)"
  limit "$seconds" "$@"; code=$?
  say "  exit $code: $*"
  return $code
}
fail() { say "FAIL  $*"; status; exit 1; }
status() { run 30 xcrun simctl list pairs >&2; run 30 xcrun simctl list devices booted >&2; }
find_sim() { limit 60 xcrun simctl list devices available | grep -m1 -F "    $1 (" | grep -oE '[0-9A-F-]{36}'; }
say "+ find the simulators '$3' and '$4'"
phone=$(find_sim "$3"); watch=$(find_sim "$4")
say "phone ${phone:-not found}, watch ${watch:-not found}"
[ -n "$phone" ] && [ -n "$watch" ] || fail "simulator missing"
pairs=$(run 60 xcrun simctl list pairs); echo "$pairs"
if grep -B3 "$phone" <<<"$pairs" | grep -qi "$watch"; then say "already paired"
else
  pair=$(run 60 xcrun simctl pair "$watch" "$phone") || fail "pairing"
  run 60 xcrun simctl pair_activate "$pair"
fi
# A first start on a CI Mac is slow: minutes, not seconds.
run 400 xcrun simctl bootstatus "$phone" -b &
run 400 xcrun simctl bootstatus "$watch" -b &
wait
status
node server/mock-server.mjs --port 8791 > build/pair-server.log & server=$!
trap 'kill $server' EXIT
run 90 xcrun simctl install "$phone" "$1" || fail "phone install"
run 90 xcrun simctl install "$watch" "$2" || fail "Watch install"
export SIMCTL_CHILD_LIFTLOG_TEST_SERVER=http://127.0.0.1:8791 SIMCTL_CHILD_LIFTLOG_TEST_CODE=test-only-sync-code-0001
run 120 xcrun simctl launch "$phone" com.nickweseman.liftlog || fail "phone launch"
sleep 8
SIMCTL_CHILD_LIFTLOG_SCRIPT=1 run 120 xcrun simctl launch "$watch" com.nickweseman.liftlog.watchkitapp || fail "Watch launch"
reps() { curl -s -m 5 -H 'Authorization: Bearer test-only-sync-code-0001' http://127.0.0.1:8791/api/sync |
  node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>console.log((JSON.parse(s).data.session.sets.t1||[]).filter(r=>r.logged).map(r=>r.reps).join(",")))'; }
shot() { run 20 xcrun simctl io "$phone" screenshot "build/shots/pair-$1-phone.png"; run 20 xcrun simctl io "$watch" screenshot "build/shots/pair-$1-watch.png"; }
seen=""
for i in $(seq 1 150); do
  now=$(reps)
  if [ "$now" != "${last-none}" ]; then echo "$(date +%T) backend has reps: [$now]"; seen="$seen [$now]"; last=$now; [ -n "$now" ] && shot "$i"; fi
  [ "$seen" = " [] [11] [11,12] [11]" ] && { echo "PASS  Watch log, log, undo reached the backend in order"; exit 0; }
  sleep 1
done
shot end
fail "saw:$seen"
