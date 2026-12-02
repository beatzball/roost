#!/usr/bin/env bash
# `status --json` reports the recorded agent's process, even when a child owns
# the foreground or tmux still displays a pane whose process has exited.
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOST="$HERE/bin/roost"
. "$HERE/scripts/lib/roost-agent-process.sh"

work="$(mktemp -d /tmp/amx.XXXX)" || exit 1
unset ROOST_SOCKET ROOST_HOME ROOST_TMUX ROOST_WIRING_DIR ROOST_SELF_SOCK TMUX TMUX_PANE
export ROOST_SOCKET="$work/roost"
T() { tmux -S "$ROOST_SOCKET" "$@"; }
trap 'T kill-server 2>/dev/null; rm -rf "$work"' EXIT
T -f /dev/null new-session -d -s main 'exec /bin/sleep 600' || exit 1
plain="$(T display-message -p -t main '#{pane_id}')"

wait_for() {
  local deadline=$((SECONDS + 8))
  until "$@"; do
    [ "$SECONDS" -lt "$deadline" ] || return 1
    sleep 0.05
  done
}
foreground_group() { roost_agent_process_foreground "$agent_pid"; }
has_foreground() { [ "$(foreground_group)" = "$agent_pid" ]; }
foreground_child_sleep() {
  local group
  group="$(foreground_group)" && [ "$group" != "$agent_pid" ] && pgrep -P "$group" -x sleep
}
agent_ready() { [ -f "$work/ready" ] && has_foreground; }
agent_dead() { [ "$(T display-message -p -t "$agent" '#{pane_dead}')" = 1 ]; }

cat > "$work/agent" <<'SH'
set -m
touch "$1"
while IFS= read -r action; do
  if [ "$action" = foreground ]; then
    /bin/bash -c 'sleep 600; :'
  fi
done
SH
agent="$(T new-window -d -P -F '#{pane_id}' -n agent "exec /bin/bash '$work/agent' '$work/ready'")" || exit 1
T set-option -w -t "$agent" remain-on-exit on
agent_pid="$(T display-message -p -t "$agent" '#{pane_pid}')"
wait_for agent_ready || { printf '  FAIL: the stand-in never became ready in the foreground\n'; exit 1; }
birth="$(roost_agent_process_birth "$agent_pid")" || exit 1
stamp="$agent_pid-$agent_pid-$agent_pid-$birth"
T set-option -p -t "$agent" @roost-agent-process "$stamp"

capture_status() {
  "$ROOST" status --json > "$work/status.json" || exit 1
}
pane_alive() {
  python3 - "$work/status.json" "$1" <<'PY'
import json, sys

with open(sys.argv[1]) as status:
    panes = json.load(status)["panes"]
for pane in panes:
    if pane["id"] == sys.argv[2]:
        print(json.dumps(pane["agent_alive"]) if "agent_alive" in pane else "missing field")
        break
else:
    print("absent")
PY
}

capture_status
assert_eq "$(pane_alive "$agent")" true 'the recorded foreground agent is alive'
assert_eq "$(pane_alive "$plain")" null 'a pane with no process record is unknown'

T set-option -p -t "$agent" @roost-agent-process "$stamp"wrong
capture_status
assert_eq "$(pane_alive "$agent")" false 'the same live PID with a different birth time is gone'
T set-option -p -t "$agent" @roost-agent-process "$stamp"
capture_status
assert_eq "$(pane_alive "$agent")" true 'the original birth time identifies the live process'

plain_pid="$(T display-message -p -t "$plain" '#{pane_pid}')"
T set-option -p -t "$plain" @roost-agent-job "$plain_pid:$plain_pid"
capture_status
assert_eq "$(pane_alive "$plain")" null 'a live job record without a birth time is unknown'
assert_eq "$(pane_alive "$agent")" true 'the identity stamp supplies the birth evidence the job lacks'

T send-keys -t "$agent" -l foreground
T send-keys -t "$agent" Enter
foreground_sleep="$(wait_for foreground_child_sleep)" || { printf '  FAIL: the child shell never took the foreground\n'; exit 1; }
capture_status
assert_eq "$(pane_alive "$agent")" true 'the agent is alive while its child shell owns the foreground'
assert_eq "$(pane_alive "$plain")" null 'foreground activity in another pane gives no process evidence'
kill -TERM "$foreground_sleep" || exit 1
wait_for has_foreground || { printf '  FAIL: the agent did not regain the foreground\n'; exit 1; }

# Use the same real process table through the shim in every mode. A failure
# with output must still yield unknown, and Z/X must beat a matching birth.
mkdir "$work/path"
cat > "$work/path/ps" <<'SH'
#!/bin/sh
printf '.\n' >> "$ROOST_TEST_PS_LOG"
case "$ROOST_TEST_PS_MODE" in
  fail) /bin/ps "$@"; exit 1 ;;
  T|Z|X) /bin/ps "$@" | awk -v pid="$ROOST_TEST_PID" -v state="$ROOST_TEST_PS_MODE" '
    $1 == pid { $2 = state "+" }
    { print }
  '; exit $? ;;
esac
exec /bin/ps "$@"
SH
chmod +x "$work/path/ps"
capture_with_ps() {
  : > "$work/ps.log"
  PATH="$work/path:$PATH" ROOST_TEST_PID="$agent_pid" ROOST_TEST_PS_MODE="$1" \
    ROOST_TEST_PS_LOG="$work/ps.log" capture_status
}
T set-option -p -t "$plain" @roost-agent-process "$plain_pid-$plain_pid-$plain_pid-$(roost_agent_process_birth "$plain_pid")"
capture_with_ps ok
assert_eq "$(pane_alive "$plain")" true 'a second valid record is live in the same snapshot'
assert_eq "$(pane_alive "$agent")" true 'a successful ps is the control for the failure and state tests'
assert_eq "$(cat "$work/ps.log")" . 'status takes one ps snapshot for both recorded panes'
capture_with_ps fail
assert_eq "$(pane_alive "$agent")" null 'ps failure makes a recorded process unknown'
assert_eq "$(pane_alive "$plain")" null 'ps failure affects both records in the snapshot'
capture_with_ps T
assert_eq "$(pane_alive "$agent")" true 'a stopped process is still alive'
for unavailable_state in Z X; do
  capture_with_ps "$unavailable_state"
  assert_eq "$(pane_alive "$agent")" false "a process in state $unavailable_state is gone even when its birth matches"
  assert_eq "$(pane_alive "$plain")" true "state $unavailable_state affects only the matching process"
done

# A raw tab in a tmux option forces the delimiter-safe status fallback.
T set-option -p -t "$agent" @roost-name $'a\tb'
capture_status
assert_eq "$(pane_alive "$agent")" true 'the fallback status read also gets the process stamp'
T set-option -pu -t "$agent" @roost-name

kill -TERM "$agent_pid" || exit 1
wait_for agent_dead || { printf '  FAIL: the terminated agent pane did not become dead\n'; exit 1; }
capture_status
assert_eq "$(pane_alive "$agent")" false 'a retained dead pane reports its gone process'
assert_eq "$(pane_alive "$plain")" true 'the other process survives the termination'

T kill-pane -t "$agent"
capture_status
assert_eq "$(pane_alive "$agent")" absent 'a removed pane is absent from status'
[ "$ROOST_TESTS_FAIL" -eq 0 ]
