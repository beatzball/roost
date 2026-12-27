#!/usr/bin/env bash
# Private requests follow the live dialog, including duplicate hooks.
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd -P)"
ROOST="$HERE/bin/roost"
HOOK="$HERE/scripts/roost-agent-state"
CODEX="$HERE/adapters/codex/roost-codex-hook"

if ! command -v python3 >/dev/null 2>&1; then
  echo "  SKIP: python3 not available (this file builds its payloads with it)"
  exit 0
fi

# Every home a hook or adapter could reach, at a canary nothing may write to
# (the shape of tests/test-install.sh). Only the test record root is writable by the hook.
sdir="$(mktemp -d /tmp/amx.XXXX)"; s="$sdir/roost"
CANARY="$sdir/canary"
export HOME="$CANARY/home" XDG_CONFIG_HOME="$CANARY/xdg-config" \
       XDG_STATE_HOME="$CANARY/xdg-state" XDG_DATA_HOME="$CANARY/xdg-data" \
       CLAUDE_CONFIG_DIR="$CANARY/claude-config" CLAUDE_SETTINGS="$CANARY/claude/settings.json" CODEX_HOME="$CANARY/codex" \
       COPILOT_HOME="$CANARY/copilot" PI_CODING_AGENT_DIR="$CANARY/pi/agent"
export ROOST_RECORD_DIR="$sdir/records"
export ROOST_EVENTS=""
trap 'tmux -S "$s" kill-server 2>/dev/null; rm -rf "$sdir"' EXIT
tmux -S "$s" -f /dev/null new-session -d -s main -x 200 -y 50 'exec /bin/sh'
pane="$(tmux -S "$s" display -p '#{pane_id}')"
marks='printf "Do you want to proceed?\nEnter to select · Esc to cancel\n"'
tmux -S "$s" send-keys -t "$pane" "$marks" Enter
tmux -S "$s" new-window -d -t main
export ROOST_SOCKET="$s"
unset TMUX TMUX_PANE

tr_path="$sdir/transcript.jsonl"; : > "$tr_path"
opt()     { tmux -S "$s" show-options -pqv -t "$pane" "$1"; }
pstate()  { opt @agent_state; }
pdialog() { opt @roost-dialog; }
hook() { env TMUX="$s,0,0" TMUX_PANE="$pane" "$HOOK" "$@"; }
pr()   { hook blocked --permission-request-hook <<< "$1"; }
reset() { hook working <<< '{}'; }
dialog() { "$ROOST" dialog --json "$pane" 2>"$sdir/dialog-err"; }
unknown() {
  local got rc
  got="$(dialog)"; rc=$?
  assert_eq "$rc|$got" "6|" "$1"
}
boot="$(tmux -S "$s" display -p '#{start_time}-#{pid}')"
dir="$ROOST_RECORD_DIR/$boot/${pane#%}"
request() { local d; d="$(pdialog)"; echo "$dir/dialog.${d%% *}"; }
gone() { [ -n "$file" ] && [ ! -e "$file" ]; assert_true $? "$1"; }
first="$(python3 -c 'import json; print(json.dumps({"tool_name":"Bash","tool_input":{"command":"x"*5000}}))')"
# Hold A in its stdin read, including when it has every byte but EOF.
# Seeing the pipe read start fixes the order without a scheduling sleep.
slow='{"tool_name":"Bash","tool_input":{"command":"first held"}}'
mkfifo "$sdir/input"
hook blocked --permission-request-hook < "$sdir/input" &
slow_pid=$!
exec 8>"$sdir/input"
printf '%s' "$slow" >&8
for ((i=0; i<100; i++)); do
  [ -n "$(opt @roost-dialog-writer)" ] && break
  sleep 0.02
done
pr '{"tool_name":"Bash","tool_input":{"command":"second live"}}' 8>&-
winner="$(pdialog)"
assert_contains "$(opt @roost-blocked-on)" "second live" "the later hook published its own description"
dialog > "$sdir/winner"
exec 8>&-
wait "$slow_pid"
assert_contains "$(opt @roost-blocked-on)" "second live" "the losing hook cannot replace the description"
assert_eq "$(pdialog)" "$winner" "earlier hook cannot replace the later fingerprint"
assert_eq "$(dialog)" "$(cat "$sdir/winner")" "late writer cannot remove the new request"
assert_eq "$(find "$dir" -name 'dialog.*' | wc -l | tr -d ' ')" 1 "obsolete writer removes its own copy"
reset
pr "$first"
file="$(request)"
dialog > "$sdir/out"
assert_eq "$?" 0 "read the live request"
python3 - "$sdir/out" "$file" <<'PY'
import json, os, sys
d = json.load(open(sys.argv[1]))
assert d["complete"] and d["tool_input"]["command"] == "x"*5000
assert os.stat(sys.argv[2]).st_mode & 0o777 == 0o600
assert os.stat(os.path.dirname(sys.argv[2])).st_mode & 0o777 == 0o700
PY
assert_true $? "5000 characters whole, private from creation"
pr "$first"
assert_eq "$(request)" "$file" "duplicate kept the fingerprint"
assert_eq "$(dialog)" "$(cat "$sdir/out")" "duplicate kept the request"
assert_eq "$(find "$dir" -name 'dialog.*' | wc -l | tr -d ' ')" 1 "no extra secret copy after a duplicate"
pr '{"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which?","options":[{"label":"A"},{"label":"B"}],"multiSelect":false}]}}'
gone "replacement removes the old request"
dialog | python3 -c 'import json,sys; d=json.load(sys.stdin); q=d["tool_input"]["questions"][0]; assert d["kind"]=="question" and q["question"]=="Which?" and q["options"][1]["label"]=="B"'
assert_true $? "immediate replacement has its own question and options"
real="$(pdialog)"
tmux -S "$s" set -p -t "$pane" @roost-dialog "${real% *} 00000000"
unknown "wrong digest reveals nothing"
tmux -S "$s" set -p -t "$pane" @roost-dialog "$real"
file="$(request)"
reset
gone "tool resumed"
pr "$first"
file="$(request)"
hook 'done' --stop-hook <<< '{}'
present=0
[ -f "$file" ] || present=1
assert_true "$present" "a swallowed Stop keeps the request"
hook 'done' --stop-hook <<< '{}'
gone "a second Stop clears the request"
reset
pr "$first"
file="$(request)"
original="$(pdialog)"
tmux -S "$s" set -p -t "$pane" @roost-dialog "123456789abc ${original#* }"
cp "$file" "$dir/dialog.123456789abc"
unknown "fingerprint mismatch yields no output"
rm -f "$dir/dialog.123456789abc"
tmux -S "$s" set -p -t "$pane" @roost-dialog "$original"
reset
pr '{"tool_name":"Bash","tool_input":{"command":"decline"},"transcript_path":"'"$tr_path"'"}'
file="$(request)"
present=0
[ -f "$file" ] || present=1
assert_true "$present" "before Escape the file exists"
since="$(opt @agent_since)"
python3 - "$tr_path" "$since" <<'PY'
import json, sys, datetime
p, since = sys.argv[1], int(sys.argv[2])
ts = datetime.datetime.fromtimestamp(since + 1, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
recs = [
  {"type": "user", "toolDenialKind": "user-rejected", "timestamp": ts,
   "message": {"content": [{"type": "tool_result", "content": "The user doesn't want to proceed with this tool use. x"}]}},
  {"type": "user", "timestamp": ts, "message": {"content": [{"type": "text", "text": "[Request interrupted by user for tool use]"}]}},
  {"type": "system", "subtype": "turn_duration", "timestamp": ts},
]
open(p, "w").write("".join(json.dumps(r) + "\n" for r in recs))
PY
unknown "Escape at the pane leaves no readable dialog"
gone "transcript recovery removes the declined request"
reset
printf '%s' '{"tool_name":"Bash","tool_input":{"command":"mkdir build"}}' |
  env TMUX="$s,0,0" TMUX_PANE="$pane" "$CODEX" PermissionRequest
dialog | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["harness"]=="codex" and d["tool_input"]["command"]=="mkdir build"'
assert_true $? "Codex keeps the command"
reset
python3 -c 'import json; print(json.dumps({"tool_name":"Write","tool_input":{"content":"y"*270000,"file_path":"/tmp/test"}}))' | hook blocked --permission-request-hook
dialog | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["complete"] is False and d["tool_input"] is None'
assert_true $? "over the limit, never present a prefix as complete"
reset
ROOST_RECORD_DIR="$tr_path" pr "$first" 2>"$sdir/err"
assert_eq "$(pstate)|$(cat "$sdir/err")" "blocked|" "storage failure leaves the badge and no error text"
assert_contains "$(pdialog)" " claude permission " "storage failure still records the fingerprint"
unknown "storage failure leaves the request unknown"
reset
child='{"tool_name":"Bash","agent_id":"agent-x","agent_type":"general-purpose","tool_input":{"command":"child"}}'
for order in child main; do
  if [ "$order" = child ]; then pr "$child"; pr "$first"; else pr "$first"; pr "$child"; fi
  unknown "Claude queue ($order first) cannot identify the prompt"
  pr "$first"
  unknown "a duplicate cannot resolve the queue"
  reset
done
pr "$first"
tmux -S "$s" split-window -d -t "$pane" 'exec sleep 600'
address="$(tmux -S "$s" display -p -t "$pane" '#{session_name}:#{window_index}')"
"$ROOST" dialog --json "$address.1" > "$sdir/sibling" 2>/dev/null
assert_eq "$?|$(wc -c < "$sdir/sibling" | tr -d ' ')" "6|0" "an idle sibling reveals nothing"
"$ROOST" dialog --json "%0${pane#%}" >/dev/null
assert_eq "$?" 0 "a zero-padded pane resolves to its real ID"
"$ROOST" dialog --json "$address.0" >/dev/null
assert_eq "$?" 0 "an explicit blocked pane succeeds"
tmux -S "$s" send-keys -t "$pane" 'printf "\033[2J\033[Hfixture running\n"' Enter
for ((i=0; i<100; i++)); do
  tmux -S "$s" capture-pane -p -t "$pane" | grep -q '^fixture running' && break
  sleep 0.02
done
file="$(request)"
unknown "local approval removed the permission markers"
gone "a closed permission request is retired"
reset
pr "$first"
tmux -S "$s" send-keys -t "$pane" "$marks" Enter
sleep 0.2
file="$(request)"
"$ROOST" forget "$pane" >/dev/null
gone "forget removed the request"
unknown "missing request fails closed"
reset
pr "$first"
file="$(request)"
"$ROOST" close --force "$pane" >/dev/null
gone "close removed the request"
printf '\n%d passed, %d failed\n' "$ROOST_TESTS_PASS" "$ROOST_TESTS_FAIL"
[ "$ROOST_TESTS_FAIL" -eq 0 ]
