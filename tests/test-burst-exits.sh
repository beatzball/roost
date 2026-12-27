#!/usr/bin/env bash
# Exercise the real hook queue at burst speed (#374). Capture both consumers'
# arguments here. test-events.sh checks the resulting JSON and death notes.
set -eu
. "$(dirname "$0")/lib.sh"
repo="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d /tmp/amx.XXXXXX)"
s="$work/roost"
T() { tmux -S "$s" "$@"; }
# The hooks' background jobs can outlive the server and still append to the
# log while rm empties the directory, so try again, and never let a leftover
# directory fail a test that passed.
cleanup() {
  local i
  T kill-server 2>/dev/null || true
  for i in 1 2 3 4 5; do
    rm -rf "$work" 2>/dev/null && return 0
    sleep 0.2
  done
  return 0
}
trap cleanup EXIT
mkdir "$work/bin"
cat > "$work/bin/roost" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$BURST_LOG"
SH
chmod +x "$work/bin/roost"
export BURST_LOG="$work/log"
: > "$BURST_LOG"
T -f /dev/null new-session -d 'exec sleep 120'
T set -g @roost-home "$work"
T source-file "$repo/tmux/roost.conf"
if [ "$(T show -gqv @roost-reap-supported)" != 1 ]; then
  echo "  SKIP: burst exits require tmux 3.6 or newer"
  exit 0
fi
T set -g remain-on-exit on
T set -g remain-on-exit-format ''
T set -g @roost-reap 1
: > "$work/expected"
# Queue terminal input even if the child has yet to reach read.
rounds=32
total=$((3 * rounds))
for ((round = 0; round < rounds; round++)); do
  a="$(T new-window -dPF '#{pane_id}' "exec sh -c 'read x; exit 0'")"
  b="$(T new-window -dPF '#{pane_id}' "exec sh -c 'read x; exit 3'")"
  c="$(T new-window -dPF '#{pane_id}' "exec sh -c 'read x; kill -TERM \$\$'")"
  printf '%s x0:\n%s x3:\n%s x:15\n' "$a" "$b" "$c" >> "$work/expected"
  T send-keys -t "$a" a Enter \; send-keys -t "$b" b Enter \; send-keys -t "$c" c Enter
done
end=$((SECONDS + 5))
while [ "$SECONDS" -lt "$end" ]; do
  [ "$(grep -c -- "--trigger pane-exited" "$BURST_LOG")" = "$total" ] &&
    [ "$(grep -c -- --reaped "$BURST_LOG")" = "$total" ] &&
    [ "$(T list-panes -a -F '#{pane_id}')" = %0 ] && break
  sleep 0.05
done
T list-panes -a -F '#{pane_id}' > "$work/live"
rc=0
python3 - "$work" <<'PY' || rc=$?
import collections
import pathlib
import sys
root = pathlib.Path(sys.argv[1])
expected = collections.Counter((root / "expected").read_text().splitlines())
actual = collections.Counter()
saved = collections.Counter()
for line in (root / "log").read_text().splitlines():
    args = line.split()
    if "--reaped" in args:
        # tmux reports the signal number on 3.6 and its name on 3.8.
        token = args[-1]
        if token.upper() == "X:TERM":
            token = "x:15"
        actual[f"{args[-3]} {token}"] += 1
    if "--trigger pane-exited" in line:
        saved[args[-1]] += 1
    if "--ids-before" in args:
        before, after = line.split("--ids-before ")[1].split(" --ids-after ")
        assert before.split() == after.split(" --exited ")[0].split(), line
live = (root / "live").read_text().splitlines()
print(f"{sum(actual.values())} reconciles, {len(live)-1} panes left behind")
assert live == ["%0"] and actual == expected, (live, expected - actual, actual - expected)
assert saved == collections.Counter(row.split()[0] for row in expected), saved
PY
assert_eq "$rc" 0 "burst exits reap every pane once with its own evidence and no kill difference"
