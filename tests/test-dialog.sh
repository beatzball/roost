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

# M13. Replay the final box without the transcript or temporary project ID.
python3 -B - "$HERE" <<'PY'
import json
import runpy
import sys

root = sys.argv[1]
reader = runpy.run_path(root + "/scripts/lib/roost-dialog.py")
visible, matches = reader["visible"], reader["matches"]
with open(root + "/tests/live/claude-boxes.json", encoding="utf-8") as captures:
    boxes = json.load(captures)
assert len(boxes) == 45
tools = dict(BASH="Bash", WRAP="Bash", LINES="Bash", EDIT="Edit", WRITE="Write",
             OVER="Write", ASK="AskUserQuestion", BORDER="AskUserQuestion")
for key, rows in boxes.items():
    box = visible(rows)
    assert box and box[0] == tools[key.split("-")[1]], key
    assert not visible(rows[1:]) and not visible(rows[:-1]), key

rows = boxes["80x24-WRAP"]
request = {"tool_name": "Bash", "harness": "claude",
           "tool_input": {"command": "mkdir " + " ".join("part-%03d" % i for i in range(30))}}
assert matches(visible(rows), request)
changed = [row.replace("part-015", "part-999") for row in rows]
assert changed != rows and not matches(visible(changed), request)
for key in ("80x24-BASH", "80x30-BASH"):
    box = boxes[key]
    prompt = box.index(" Do you want to proceed?")
    for index in (3, prompt - 1 if not box[prompt - 1] else prompt):
        # Deleting just one spacer, or adding one to the compact box,
        # produces a hybrid that was never measured.
        altered = box[:index] + (box[index+1:] if not box[index] else [""] + box[index:])
        assert not visible(altered), (key, index)
    body = next(i for i, row in enumerate(box) if row == " mkdir answer-smoke-a1")
    assert not visible(box[:body] + box[body+1:]), key
for key in ("80x24-WRAP", "100x20-WRAP", "80x30-WRAP", "120x32-WRAP", "200x50-WRAP"):
    wrapped = boxes[key]
    assert matches(visible(wrapped), request), key
    for i, row in enumerate(wrapped):
        if row.startswith(" │ "):
            assert not matches(visible(wrapped[:i] + wrapped[i+1:]), request), (key, i)
composer = [rows[0], "❯", rows[0], "  ? for shortcuts"]
assert not visible(rows + composer)
assert matches(visible(boxes["80x24-BASH"] + rows), request)
assert visible(rows + boxes["80x24-BASH"]) == visible(boxes["80x24-BASH"])
assert not matches(visible(rows + boxes["80x24-BASH"]), request)
assert visible([rows[0], rows[1] + "  1 of 2"] + rows[2:]) == ("multiple_requests",)
assert visible([rows[0], rows[1] + " · from the helper"] + rows[2:]) == ("subagent",)

# M14. The same command and filename must survive a resize in either direction.
with open(root + "/tests/live/claude-shapes.json", encoding="utf-8") as captures:
    shapes = json.load(captures)
assert len(shapes) == 60
commands = {"BLANK": "mkdir apple\n\nmkdir berry", "LEAD": "\nmkdir apple",
            "HEREDOC": "cat > fruit <<'EOF'\napple\n\nberry\nEOF", "DESC": "mkdir apple"}
for key, rows in shapes.items():
    _, word, length = key.split("-")[:3]
    if word in commands:
        inp = {"command": commands[word]}
        if word == "DESC":
            inp["description"] = "Make " + "some " * 17 + "test files"
        tool = "Bash"
    else:
        inp = {"file_path": "0" * (int(length)-4) + ".txt"}
        tool = "Edit" if word == "EDIT" else "Write"
    request = {"tool_name": tool, "tool_input": inp, "harness": "claude"}
    assert matches(visible(rows), request), key
    for i, row in enumerate(rows):
        if row.startswith(" │") or "000000" in row:
            assert not matches(visible(rows[:i] + rows[i+1:]), request), (key, i)
            changed = rows[:i] + [row + "x"] + rows[i+1:]
            assert not matches(visible(changed), request), (key, i)
    if word == "DESC":
        assert len(inp["description"]) == 100
        inp["description"] = inp["description"].replace("some ", "", 1)
        assert not matches(visible(rows), request), key
    if word not in commands:
        # Both displayed copies can agree on the same wrong suffix.
        other = [row.replace(".txt", ".log") for row in rows]
        assert visible(other) and not matches(visible(other), request), key
    if word in ("BLANK", "LEAD", "HEREDOC"):
        blank = rows.index(" │")
        assert not matches(visible(rows[:blank] + [" │"] + rows[blank:]), request), key
        inp["command"] = inp["command"].replace("\n", " ")
        assert not matches(visible(rows), request), key
# Both copies of a wrapped filename must match, including punctuation.
# Use an absolute hook path as in the live matrix, with a relative display.
rows = shapes["80x24-WRITE-90"]
name = "0" * 86 + ".txt"
request = {"tool_name": "Write", "harness": "claude", "_cwd": "/tmp/project",
           "tool_input": {"file_path": "/tmp/project/" + name}}
assert matches(visible(rows), request)
prompt = next(i for i, row in enumerate(rows) if row.startswith(" Do you want to create "))
three = rows[:prompt+1] + [rows[prompt+1][:-5], " .txt?"] + rows[prompt+2:]
assert not visible(three)
assert not visible(rows[:2] + [" Warning", " Check the file"] + rows[4:])
# If the terminal lost a space at the break, even two identical screen
# copies cannot prove the path supplied by the hook.
split = len(rows[prompt]) - len(" Do you want to create ")
request["tool_input"]["file_path"] = name[:split] + " " + name[split:]
assert not matches(visible(rows), request)
request["tool_input"]["file_path"] = name + "?"
punctuated = [row.replace(".txt", ".txt?") for row in rows]
assert matches(visible(punctuated), request) and not matches(visible(rows), request)

# Equal row counts and non-space characters can still hide a different
# shell program. A soft wrap cannot replace a logical newline.
rows = shapes["80x24-BLANK-50"]
request = {"tool_name": "Bash", "harness": "claude", "tool_input": {}}
for changed in ("mkdir applemkdir berry", "mkdir apple\nmkdir berry",
                "mkdir apple\n\nmkdirberry", "mkdir apple\nmkdir\nberry"):
    request["tool_input"]["command"] = changed
    assert not matches(visible(rows), request), changed

# The hook sees the original whitespace even where the terminal loses it.
with open(root + "/tests/live/claude-whitespace.json", encoding="utf-8") as captured:
    whitespace = json.load(captured)
for size in ("80x24", "120x32"):
    for word in ("TABSTART", "TABMID", "TRAIL", "SPACES", "ENDLF", "CRLF", "SOFT", "RUN",
                 "URL", "PATHWORD", "TABWRAP", "EMOJI", "WIDE", "GAP", "SINGLE"):
        key = size + "-" + word
        sample = whitespace[key]
        if word == "CRLF":
            # Claude rejected the tool input before the permission hook.
            assert "InputValidationError" in sample["error"] and "rows" not in sample
            continue
        rows = sample["rows"]
        command = sample["command"]
        request["tool_input"]["command"] = command
        assert matches(visible(rows), request), key
        for i, row in enumerate(rows):
            if row.startswith(" │") or row.startswith(" mkdir"):
                assert not matches(visible(rows[:i] + rows[i+1:]), request), (key, i)
                assert not matches(visible(rows[:i] + [" │"] + rows[i:]), request), (key, i)
                assert not matches(visible(rows[:i] + [row + "x"] + rows[i+1:]), request), (key, i)
        # A tab has a measured stop. Neither a different indent nor an
        # extra space within a command can be explained by capture-pane.
        if word in ("TABSTART", "TABMID", "SOFT", "RUN", "TABWRAP", "EMOJI", "WIDE", "GAP", "SINGLE"):
            altered = [row.replace("  ", " ", 1) if row.startswith((" │ ", " mkdir")) else row for row in rows]
            assert altered != rows and not matches(visible(altered), request), key
        if word == "GAP":
            # The first row has exactly two free cells. Only two spaces
            # can have disappeared there, even with the same visible words.
            for count in (3, 4, 6):
                request["tool_input"]["command"] = command.replace("     ", " " * count)
                assert not matches(visible(rows), request), (key, count)
        if word in ("SOFT", "RUN"):
            request["tool_input"]["command"] = command.replace(" berry", "berry")
            assert not matches(visible(rows), request), key
        if word == "TRAIL":
            request["tool_input"]["command"] = command.replace("  \n", "\r\n")
            assert not matches(visible(rows), request), key
PY
assert_true $? "M13 and M14: complete permission boxes, blank lines, wraps and resizes"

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
# Use a process that redraws a whole screen on demand. No shell prompt
# follows the footer, and the transcript can quote any number of requests.
cat > "$sdir/screen" <<'SH'
#!/bin/sh
while read -r line; do
  printf '\033[2J\033[H'
  cat "$(dirname "$0")/visible"
done
SH
chmod +x "$sdir/screen"
tmux -S "$s" -f /dev/null new-session -d -s main -x 200 -y 50 "exec $sdir/screen"
pane="$(tmux -S "$s" display -p '#{pane_id}')"
paint() {
  cat > "$sdir/visible"
  tmux -S "$s" send-keys -t "$pane" Enter
  sleep 0.08
}
bash_box() {
  python3 - "$1" <<'PY' | paint
import sys, textwrap
cmd = sys.argv[1]
print("─"*200, " Bash command", " Run shell command", "", "╌"*200, sep="\n")
wrap = textwrap.wrap(cmd, width=188)
for i,w in enumerate(wrap):
    print((" " if len(wrap)==1 else " │ " if not i else " │ ")+w)
print("╌"*200,""," Do you want to proceed?"," ❯ 1. Yes","   2. Yes, and always allow access to this project","   3. No",""," tab to amend · esc to cancel",sep="\n")
PY
}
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
bash_box "second live"
assert_contains "$(opt @roost-blocked-on)" "second live" "the later hook published its own description"
dialog > "$sdir/winner"
assert_eq "$?" 6 "a paused admission leaves an incomplete inventory"
exec 8>&-
wait "$slow_pid"
assert_contains "$(opt @roost-blocked-on)" "second live" "the losing hook cannot replace the description"
assert_eq "$(pdialog)" "$winner" "earlier hook cannot replace the later fingerprint"
dialog > "$sdir/after"
assert_eq "$?" 6 "both admitted requests still count after the late reader returns"
assert_eq "$(find "$dir" -name 'dialog.*' | wc -l | tr -d ' ')" 2 "both live requests survive admission"
reset
pr "$first"
bash_box "$(printf '%05000d' 0 | tr 0 x)"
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
reset
pr '{"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which?","header":"Choice","options":[{"label":"A"},{"label":"B"}],"multiSelect":false}]}}'
paint <<'SCREEN'
────────────────────────────────────────────────────────────────
  Ask · Choice

  Which?
  ❯ 1. A
    2. B
    3. Type something else

  ↑/↓ to navigate · enter to select · esc to cancel
SCREEN
dialog | python3 -c 'import json,sys; d=json.load(sys.stdin); q=d["tool_input"]["questions"][0]; assert d["kind"]=="question" and q["question"]=="Which?" and q["options"][1]["label"]=="B"'
assert_true $? "immediate replacement has its own question and options"
sed 's/2. B/2. Wrong/' "$sdir/visible" > "$sdir/changed"
cp "$sdir/visible" "$sdir/question"
paint < "$sdir/changed"
unknown "wrong question option"
paint < "$sdir/question"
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
pr "$first"
file="$(request)"
saved="$(pdialog)|$(opt @roost-blocked-on)"
hook blocked </dev/null
assert_eq "$(pdialog)|$(opt @roost-blocked-on)" "$saved" "a legacy flagless Claude notification keeps the fingerprint and detail"
[ -f "$file" ]; assert_true $? "a legacy Claude block retains the private request"
reset
printf '%s' '{"tool_name":"Bash","tool_input":{"command":"mkdir build"}}' |
  env TMUX="$s,0,0" TMUX_PANE="$pane" "$CODEX" PermissionRequest
refused() {
  local got reason="$1"
  got="$(dialog)"
  assert_eq "$?" 6 "$2"
  assert_contains "$got" "\"reason\":\"$reason\"" "machine-readable $reason"
  case "$got" in *tool_input*) assert_true 1 "no input on refusal" ;; *) assert_true 0 "no input on refusal" ;; esac
}
codex_refused() {
  local got reason="$1"
  refused "$@"
  got="$("$ROOST" answer --json "$pane" --deny 2>/dev/null)"
  assert_contains "$got" '"delivery":"none"' "denial sends no key on $reason"
  assert_contains "$got" "\"reason\":\"$reason\"" "answer also names $reason"
}
codex_refused unknown_pane "an unowned Codex prompt yields no command"
reset
tmux -S "$s" set -pt "$pane" @roost-session main
cx='{"session_id":"main","tool_name":"Bash","tool_input":{"command":"echo one\necho two","description":"Run this probe?"}}'
codex_request() {
  env ROOST_CODEX_TUI="$$" TMUX="$s,0,0" TMUX_PANE="$pane" "$CODEX" PermissionRequest <<< "$1"
}
codex_request '{"session_id":"main","tool_name":"Edit","tool_input":{"file_path":"sample"}}'
codex_refused unsupported_prompt "a Codex file edit stays at the pane"
reset
python3 -c 'import json; print(json.dumps({"session_id":"main","tool_name":"Bash","tool_input":{"command":"x"*270000}}))' > "$sdir/too-big"
env ROOST_CODEX_TUI="$$" TMUX="$s,0,0" TMUX_PANE="$pane" "$CODEX" PermissionRequest < "$sdir/too-big"
codex_refused incomplete "an oversized Codex command cannot be shown in full"
reset
codex_request "$cx"
paint <<'SCREEN'
  Would you like to run the following command?

  Environment: local

  Reason: Run this probe?

  $ echo one
  echo two


› 1. Yes, proceed (y)
  2. Yes, and don't ask again for commands that start with `echo one` (p)
  3. No, and tell Codex what to do differently (esc)

  Press enter to confirm or esc to cancel
SCREEN
cp "$sdir/visible" "$sdir/codex-box"
dialog > "$sdir/cx"
assert_eq "$?" 0 "a shim's complete command matches"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["complete"] and d["tool_input"]["command"]=="echo one\necho two" and "_local" not in d' "$sdir/cx"
assert_true $? "the entire multiline command, without the private pane check"
sed -e '/^  Reason:/{N;d;}' -e '/^  2\./d' -e 's/^  3\./  2./' "$sdir/codex-box" | paint
reset
codex_request '{"session_id":"main","tool_name":"Bash","tool_input":{"command":"echo one\necho two"}}'
dialog > "$sdir/short"
assert_eq "$?" 0 "a two-choice Codex prompt without a reason matches"
reset
codex_request "$cx"
sed 's/echo two/echo too/' "$sdir/codex-box" | paint
codex_refused screen_mismatch "same first line, different command"
sed '/^  3\./d' "$sdir/codex-box" | paint
codex_refused screen_mismatch "clipped choices"
{ cat "$sdir/codex-box"; echo '› Ask Codex to do anything'; } | paint
codex_refused screen_mismatch "a quoted prompt above the composer"
paint < "$sdir/codex-box"
codex_request "$cx"
codex_refused multiple_requests "identical Codex commands in a single turn have no per-call ID"
reset
codex_request "$cx"
codex_request '{"session_id":"main","turn_id":"next","tool_name":"Bash","tool_input":{"command":"echo one\necho two","description":"Run this probe?"}}'
codex_refused multiple_requests "even an identical command in another turn"
reset
codex_request "$cx"
codex_request "${cx/echo two/echo too}"
codex_refused multiple_requests "another open Codex request"
reset
codex_request '{"session_id":"main","agent_id":"child","tool_name":"Bash","tool_input":{"command":"echo one\necho two","description":"Run this probe?"}}'
codex_refused subagent "a child command in the same TUI"
reset
codex_request "$cx"
tmux -S "$s" set -pt "$pane" @roost-session sibling
codex_refused unknown_pane "a different session cannot claim this request"
file="$(request)"
env TMUX="$s,0,0" TMUX_PANE="$pane" "$CODEX" PermissionRequest <<< "$cx"
gone "unknown block removes the old private request"
assert_eq "$(pdialog)|$(opt @roost-dialogs)" "|" "plain blocked revokes both fingerprint and inventory"
reset
python3 -c 'import json; print(json.dumps({"tool_name":"Write","tool_input":{"content":"y"*270000,"file_path":"/tmp/test"}}))' | hook blocked --permission-request-hook
unknown "an omitted input cannot identify the visible file"
reset
ROOST_RECORD_DIR="$tr_path" pr "$first" 2>"$sdir/err"
assert_eq "$(pstate)|$(cat "$sdir/err")" "blocked|" "storage failure leaves the badge and no error text"
assert_contains "$(pdialog)" " claude permission " "storage failure still records the fingerprint"
unknown "storage failure leaves the request unknown"
reset
main='{"tool_name":"Bash","tool_input":{"command":"mkdir main"}}'
child='{"tool_name":"Bash","agent_id":"agentx1","tool_input":{"command":"mkdir child"}}'
third='{"tool_name":"Bash","tool_input":{"command":"mkdir third"}}'
pr "$main"
pr "$child"
pr "$third"
bash_box "mkdir child"

refused multiple_requests "a third hook cannot authorize the visible child"
paint <<'SCREEN'
Document quotes Do you want to proceed? tab to amend · esc to cancel
SCREEN
refused multiple_requests "no screen text overrides several open records"
reset
pr "$child"
bash_box "mkdir child"
refused subagent "a lone child has no board approval"
child_file="$(request)"
pr '{"tool_name":"Bash","agent_id":"agentx1","tool_input":{"command":"mkdir another"}}'
other_file="$(request)"
pr '{"tool_name":"Bash","agent_id":"agenty1","tool_input":{"command":"mkdir other"}}'
sibling_file="$(request)"
pr "$main"
main_file="$(request)"
hook --subagent-hook stop <<< '{"agent_type":"worker","agent_id":"agentx"}'
refused multiple_requests "an unrelated stop cannot unblock the pane"
owner="$(pdialog)"
tmux -S "$s" set -p -t "$pane" @roost-answered "${owner%% *} 1234567890 approve program"
bash_box "mkdir main"
hook --subagent-hook stop <<< '{"agent_type":"worker","agent_id":"agentx1"}'
[ ! -e "$child_file" ] && [ ! -e "$other_file" ]
assert_true $? "one stop retires both requests and private files of that child"
[ -f "$sibling_file" ] && [ -f "$main_file" ]
assert_true $? "the other child and main keep their private files"
assert_contains "$(opt @roost-answered)" "${owner%% *}" "a child stop keeps the main receipt"
tmux -S "$s" set -pu -t "$pane" @roost-answered
refused multiple_requests "another child still waits beside the main request"
hook --subagent-hook stop <<< '{"agent_type":"worker","agent_id":"agenty1"}'
dialog > "$sdir/next"
assert_eq "$?" 0 "the remaining main request becomes readable immediately"
[ ! -e "$sibling_file" ] && [ -f "$main_file" ]
assert_true $? "the second stop retires only the second child"
reset
pr "$child"
file="$(request)"
hook error --stop-failure-hook <<< '{"agent_id":"agentx1","error":"api_error"}'
gone "a child StopFailure also retires its only request"
assert_eq "$(opt @roost-dialogs)" "" "no stopped child is left as the last member"
pr '{"tool_name":"Bash","session_id":"new-session","tool_input":{"command":"mkdir new"}}'
file="$(request)"
hook --session-end-hook <<< '{"session_id":"previous-session","reason":"other"}'
[ -f "$file" ]; assert_true $? "a stale SessionEnd keeps the current permission"
hook --session-end-hook <<< '{"session_id":"new-session","agent_id":"agentx","reason":"other"}'
[ -e "$file" ]; assert_true $? "a child sharing the session cannot end the parent"
bash_box "mkdir new"
dialog > "$sdir/board"
assert_eq "$?" 0 "the owner can still see the active request after a stale end"
python3 - "$sdir/board" <<'OWNER'
import json, sys
with open(sys.argv[1]) as raw:
    assert not {"_actor", "_session", "_subagent"}.intersection(json.load(raw))
OWNER
assert_true $? "owner labels are private"
hook --session-end-hook <<< '{"session_id":"new-session","reason":"prompt_input_exit"}'
gone "SessionEnd retires a permission from the matching Claude session"
reset
pr "$main"
pr '{"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which?"}]}}'
file="$(request)"
hook working --tool-hook <<< '{"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which?"}],"answers":{"Which?":"A"},"annotations":{}}}'
gone "the completed question file is removed with a sibling open"
bash_box "mkdir main"
dialog >/dev/null
assert_eq "$?" 0 "a question result with answers and annotations retires just that question"
reset
pr "$main"
bash_box "mkdir main"
cp "$sdir/visible" "$sdir/plain"
sed 's/Bash command/Bash command · from the general-purpose agent/' "$sdir/plain" | paint
refused subagent "a child title alone vetoes the only published main input"
sed 's/Bash command/Bash command              1 of 2/' "$sdir/plain" | paint
refused multiple_requests "a count alone vetoes the only published main input"
bash_box "mkdir main"
tmux -S "$s" resize-window -t "$pane" -x 30 -y 3
unknown "a clipped permission box hides the request"
tmux -S "$s" resize-window -t "$pane" -x 200 -y 50
bash_box "mkdir main"
dialog > /dev/null
assert_eq "$?" 0 "the full box returns without another hook"
tmux -S "$s" split-window -d -t "$pane" 'exec sleep 600'
address="$(tmux -S "$s" display -p -t "$pane" '#{session_name}:#{window_index}')"
"$ROOST" dialog --json "$address.1" > "$sdir/sibling" 2>/dev/null
assert_eq "$?|$(wc -c < "$sdir/sibling" | tr -d ' ')" "6|0" "an idle sibling reveals nothing"
"$ROOST" dialog --json "%0${pane#%}" >/dev/null
assert_eq "$?" 0 "a zero-padded pane resolves to its real ID"
"$ROOST" dialog --json "$address.0" >/dev/null
assert_eq "$?" 0 "an explicit blocked pane succeeds"
paint <<< "fixture running"
file="$(request)"
unknown "local approval removed the permission markers"
[ -f "$file" ]; assert_true $? "screen loss alone is not a close event"
reset
gone "the tool result retires the request"
pr "$first"
bash_box "$(printf '%05000d' 0 | tr 0 x)"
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
