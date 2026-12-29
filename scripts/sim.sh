# Shared by the simulator scripts (macOS CI only); source it.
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
# What keeps the Mac busy. A starved Mac makes every later command time out too.
load() { say "load: $(uptime)"; limit 20 ps -Aceo pid,pcpu,pmem,etime,comm -r | head -12 >&2; limit 20 vm_stat | head -8 >&2; }
# The runner has the same simulator names under several OS versions, and those on 27.0 can hang and take the
# whole Mac down with them (actions/runner-images#15374). So the version is always given.
# Usage: pick_sim <"iOS 27.2"> <name>, with `simctl list devices available` on stdin.
pick_sim() { awk -v os="-- $1 --" -v name="    $2 (" '/^-- /{on = ($0 == os)} on && index($0, name) == 1' | head -1 | grep -oE '[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}'; }
find_sim() { limit 60 xcrun simctl list devices available | pick_sim "$1" "$2"; }
