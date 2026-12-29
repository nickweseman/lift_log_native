#!/bin/bash
# macOS CI only. Runs the phone app and the Watch app in two paired simulators with invented data: the Watch
# logs two sets and undoes the second (TestScript in ios/Watch/Debug.swift); the backend must end up with
# exactly the first. Usage: pair-test.sh <phone app> <watch app> <phone sim name> <watch sim name>
set -uo pipefail
mkdir -p build/shots
find_sim() { xcrun simctl list devices available | grep -m1 -F "    $1 (" | grep -oE '[0-9A-F-]{36}'; }
phone=$(find_sim "$3"); watch=$(find_sim "$4")
echo "phone $phone, watch $watch"
pair=$(xcrun simctl list pairs | grep -B3 "$phone" | grep -A3 -i "$watch" >/dev/null && echo existing || xcrun simctl pair "$watch" "$phone")
echo "pair: $pair"
[ "$pair" = existing ] || xcrun simctl pair_activate "$pair"
xcrun simctl bootstatus "$phone" -b >/dev/null & xcrun simctl bootstatus "$watch" -b >/dev/null & wait
node server/mock-server.mjs --port 8791 >/dev/null & server=$!
trap 'kill $server' EXIT
xcrun simctl install "$phone" "$1" && xcrun simctl install "$watch" "$2" || exit 1
SIMCTL_CHILD_LIFTLOG_TEST_SERVER=http://127.0.0.1:8791 SIMCTL_CHILD_LIFTLOG_TEST_CODE=test-only-sync-code-0001 \
  xcrun simctl launch "$phone" com.nickweseman.liftlog || exit 1
sleep 8
SIMCTL_CHILD_LIFTLOG_SCRIPT=1 xcrun simctl launch "$watch" com.nickweseman.liftlog.watchkitapp || exit 1
reps() { curl -s -H 'Authorization: Bearer test-only-sync-code-0001' http://127.0.0.1:8791/api/sync |
  node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>console.log((JSON.parse(s).data.session.sets.t1||[]).filter(r=>r.logged).map(r=>r.reps).join(",")))'; }
shot() { xcrun simctl io "$phone" screenshot "build/shots/pair-$1-phone.png" >/dev/null 2>&1; xcrun simctl io "$watch" screenshot "build/shots/pair-$1-watch.png" >/dev/null 2>&1; }
seen=""
for i in $(seq 1 45); do
  now=$(reps)
  if [ "$now" != "${last-none}" ]; then echo "$(date +%T) backend has reps: [$now]"; seen="$seen [$now]"; last=$now; [ -n "$now" ] && shot "$i"; fi
  [ "$seen" = " [] [11] [11,12] [11]" ] && { echo "PASS  Watch log, log, undo reached the backend in order"; exit 0; }
  sleep 1
done
shot end
echo "FAIL  saw:$seen"
exit 1
