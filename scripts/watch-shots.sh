#!/bin/bash
# macOS CI only. Screenshots of the Watch app's screens with invented data (ios/Watch/Debug.swift).
# Usage: watch-shots.sh <watch app> <watchOS version> <watch sim name>
set -uo pipefail
. "$(dirname "$0")/sim.sh"
mkdir -p build/shots
id=
fail() { say "FAIL  $*"; load; [ -n "$id" ] && run 30 xcrun simctl shutdown "$id"; exit 1; }
say "+ find the simulator '$3' on watchOS $2"
id=$(find_sim "watchOS $2" "$3") || fail "simulator missing"
say "watch $id"
run 200 xcrun simctl bootstatus "$id" -b > /dev/null || fail "boot"
load
run 60 xcrun simctl install "$id" "$1" || fail "install"
for demo in warmup rest:95 rest:-42 sides longname picker complication; do
  SIMCTL_CHILD_LIFTLOG_DEMO=$demo run 60 xcrun simctl launch --terminate-running-process "$id" com.nickweseman.liftlog.watchkitapp || fail "launch $demo"
  sleep 5
  run 30 xcrun simctl io "$id" screenshot "build/shots/watch-${demo/:/_}.png" || fail "screenshot $demo"
done
run 30 xcrun simctl shutdown "$id"
say "PASS  7 Watch screenshots"
