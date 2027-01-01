#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
. tests/lib.sh
roost_test_server roost
trap roost_test_teardown EXIT
export ROOST_TEST_SOCKDIR
export HOME="$ROOST_TEST_SOCKDIR/home" XDG_CONFIG_HOME="$ROOST_TEST_SOCKDIR/config"
export ROOST_SOCKET="$ROOST_TEST_SOCK" ROOST_AGY_PID=$$
export TMUX="$ROOST_SOCKET,1,0" XDG_STATE_HOME="$ROOST_TEST_SOCKDIR/state"
export TMUX_PANE="$(tmux -S "$ROOST_SOCKET" display-message -p '#{pane_id}')"
export ROOST_WIRING_DIR="$ROOST_TEST_SOCKDIR/wiring"
mkdir -p "$ROOST_WIRING_DIR/agy" "$HOME/.gemini/antigravity-cli"
# Exercise the shim with a fixture binary only. Restrict the lookup to this
# directory so a missing fixture could never launch an installed client.
echo 'printf "%s\n" "$@"' > "$ROOST_TEST_SOCKDIR/agy"
chmod +x "$ROOST_TEST_SOCKDIR/agy"
touch "$ROOST_WIRING_DIR/agy/settings.json"
args() { PATH="$ROOST_TEST_SOCKDIR" ROOST_TMUX="$(command -v tmux)" shims/agy --settings mine; }
assert_eq "$(args)" "$(printf '%s\n' --settings "$ROOST_WIRING_DIR/agy/settings.json" --settings mine)" "last settings win"
assert_eq "$(ROOST_NO_SHIM=1 args)" "$(printf '%s\n' --settings mine)" "shim opt out"
assert_eq "$(TMUX= args)" "$(printf '%s\n' --settings mine)" "ordinary shell bypasses shim"
bin/roost wiring apply
export ROOST_WIRING_DIR="$(tmux -S "$ROOST_SOCKET" show-environment -g ROOST_WIRING_DIR | cut -d= -f2-)"
# Exercise the foreground recogniser without launching a client.
. scripts/lib/roost-agent-process.sh
if roost_agent_process_command agy /opt/bin/agy && ! roost_agent_process_command agy sh; then
  assert_eq yes yes "agy process identity"
else
  assert_eq no yes "agy process identity"
fi
python3 tests/agy-replay.py
