#!/usr/bin/env bash
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"

work="$(mktemp -d /tmp/amx.XXXX)"; sock="$work/roost"
trap 'tmux -S "$work/roost" kill-server 2>/dev/null; tmux -S "$work/restored/roost" kill-server 2>/dev/null; rm -rf "$work"' EXIT
export HOME="$work/home" XDG_CONFIG_HOME="$work/config" XDG_DATA_HOME="$work/data" XDG_STATE_HOME="$work/state"
export COPILOT_HOME="$work/copilot" CODEX_HOME="$work/codex" PI_CODING_AGENT_DIR="$work/pi"
export CLAUDE_SETTINGS="$work/claude/settings.json" CLAUDE_CONFIG_DIR="$work/claude"
export OPENCODE_CONFIG_DIR="$work/opencode" ROOST_SOCKET="$sock" ROOST_NO_SHIM=1
export ROOST_RECORD_DIR="$work/records" ROOST_EVENTS="$work/events"
unset TMUX TMUX_PANE ZDOTDIR
mkdir -p "$HOME"
T() { tmux -S "$sock" "$@"; }
R() { "$ROOST" "$@"; }
. "$HERE/scripts/lib/roost-record.sh"
. "$HERE/scripts/lib/roost-message.sh" || exit 1
unset ROOST_RECORD_DAYS ROOST_RECORD_KEEP
roost_record_root
dir="$ROOST_RECORD_ROOT/1-2/3"
m="$dir/messages"
# Use distinct bodies to catch two concurrent writers taking the same number.
put() { roost_message_put "$dir" "$sock" human "" p-abc-def-1 api none 0 "$1" on; }
mode() { stat -f %Lp "$1" 2>/dev/null || stat -c %a "$1"; }
for i in {1..40}; do put "$i" & done
wait
python3 -I - "$m" <<'PYTEST'
from pathlib import Path
import sys
bodies = [p.read_bytes().split(b"\n\n", 1)[1] for p in Path(sys.argv[1]).glob("[0-9]*")]
assert sorted(map(int, bodies)) == list(range(1, 41))
PYTEST
assert_true $? "40 distinct bodies"
assert_eq "$(mode "$m")" 700 "private directory"
assert_eq "$(mode "$m/000001")" 600 "private message"
for i in {41..101}; do put "$i"; done
assert_file_absent "$m/000001" "prune oldest"
roost_record_scan "$m"
assert_eq "$ROOST_RECORD_COUNT" 100 "keep 100"
big="$(printf '%0262145d' 1)"
put "$big"
assert_eq "$(sed '/^$/q' "$m/000102" | tail -3)" $'bytes 262145\ntruncated 1' "original byte count"
assert_eq "$(tail -1 "$m/000102" | wc -c | tr -d ' ')" 262144 "byte cap"
roost_message_mark_turn "$dir" 102
touch -t 200001010000 "$m"/[0-9]* "$m/.tmp.old" "$dir/replies"
put fresh
roost_record_sweep
test -f "$m/000103"
assert_true $? "closed record survives"
touch -t 200001010000 "$m/000103"
roost_message_clean
assert_file_absent "$m/000102.turn" "expired turn"
assert_file_absent "$m/.tmp.old" "abandoned temp"
assert_contains "$(cat "$m/000103")" 'expired 1' "number retained"
assert_eq "$(tail -1 "$m/000103")" "" "expired text gone"
put next
assert_eq "$ROOST_MESSAGE_N" 104 "never reuse"
touch -t 200001010000 "$m/000104"
roost_message_clean
assert_eq "$(tail -1 "$m/000104")" next "hourly throttle"
for days in unset 200 1; do
  if [ "$days" != unset ]; then export ROOST_RECORD_DAYS="$days"; fi
  touch -t "$(date -v-35d +%Y%m%d%H%M 2>/dev/null || date -d "35 days ago" +%Y%m%d%H%M)" "$m/000104"
  rm -f "$ROOST_RECORD_ROOT/messages-swept"
  roost_message_clean
  expected=next
  if [ "$days" = 1 ]; then expected=""; fi
  assert_eq "$(tail -1 "$m/000104")" "$expected" "days $days"
done
roost_message_since
echo 123 > "$ROOST_RECORD_ROOT/messages-since"
roost_message_since
assert_eq "$(cat "$ROOST_RECORD_ROOT/messages-since")" 123 "first cutoff wins"
ROOST_RECORD_ROOT="$dir/schema" roost_message_since 2>/dev/null
assert_eq "$?" 1 "unwritable cutoff"
exit "$ROOST_TESTS_FAIL"
