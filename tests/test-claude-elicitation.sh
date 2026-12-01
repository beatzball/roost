#!/usr/bin/env bash
# An MCP server's form badges 🛑 blocked the moment it opens, and `roost send`
# and `roost answer` refuse it (#106).
#
# WHAT WAS MEASURED, on Claude Code 2.1.333 with a fake Messages API, a
# throwaway tmux server and redirected homes (the issue's last comment, 2 of 2
# runs). A Claude pane runs an MCP tool that is already allowed. The tool asks
# the human through MCP elicitation ("Permanently delete yn-test-thing?"):
#
#   +0.000 s  PreToolUse        mcp__yn__confirm_empty
#   +0.034 s  Elicitation       {"message": ..., "mode": "form", "mcp_server_name": "yn"}
#   +6.458 s  Notification      {"notification_type": "elicitation_dialog"}
#             ElicitationResult {"mode": "form", "action": "accept", "mcp_server_name": "yn"}
#             Notification      {"notification_type": "elicitation_response"}
#
# No PermissionRequest fires for a form. Before this change roost wired
# neither Elicitation nor the `elicitation_dialog` Notification, so the pane
# read `working` with the form open; `roost send` typed its text (the form
# ignores it) and pressed Enter, which submits the selected button, Accept.
#
# The form with no fields has two unnumbered buttons, `Accept    Decline`,
# Accept selected. Digits, y, n and Tab do nothing; Enter submits the selected
# button; Escape sends `cancel`. ElicitationResult fires for every one of them.
#
# A LIVE CHECK on the same version, with roost's hooks from this change, agreed
# with every case below: the pane read blocked 0.26 s after the prompt was
# typed, `roost status --json` named kind elicitation, `roost send` exited 3
# and `roost answer --deny` exited 8 with the form still open, and Escape
# (`cancel`) or Enter (`accept`) put the pane back to working within 0.15 s.
# Ctrl-C, once or twice, did not close the form and fired no hook. The rig is
# not committed, for the reason tests/test-claude-permission-request.sh gives.
#
# The stand-in below is a pane that reads keys raw and logs each byte as hex
# BEFORE it reacts, the shape tests/test-answer.sh uses, so a refusal can be
# proved to have sent nothing. The hooks are run with the EXACT command
# strings `roost hooks claude` prints, so the wiring and the behaviour are
# tested as one thing.
#
# The payloads are shaped like the measured ones, with every id a fake of the
# same shape and no home path.
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd -P)"
ROOST="$HERE/bin/roost"
HOOK="$HERE/scripts/roost-agent-state"

if ! command -v python3 >/dev/null 2>&1; then
  echo "  SKIP: python3 not available (this file builds its payloads with it)"
  exit 0
fi

work="$(mktemp -d /tmp/amx.XXXX)"
s="$work/roost"   # a PATH ending in /roost: the hook acts only on those
CANARY="$work/canary"
export HOME="$CANARY/home" XDG_CONFIG_HOME="$CANARY/xdg-config" \
       XDG_STATE_HOME="$CANARY/xdg-state" XDG_DATA_HOME="$CANARY/xdg-data" \
       CLAUDE_CONFIG_DIR="$CANARY/claude-config" CLAUDE_SETTINGS="$CANARY/claude/settings.json" CODEX_HOME="$CANARY/codex" \
       COPILOT_HOME="$CANARY/copilot" PI_CODING_AGENT_DIR="$CANARY/pi/agent"
unset ZDOTDIR
export ROOST_RECORD_DIR="$work/rec"
export ROOST_EVENTS="$work/events"
trap 'tmux -S "$s" kill-server 2>/dev/null; rm -rf "$work"' EXIT
tmux -S "$s" -f /dev/null new-session -d -s main -n home -x 200 -y 50 'ENV= exec /bin/sh'
T() { tmux -S "$s" "$@"; }
T set -g @roost-notify-backend none
T set -g @roost-answer-timeout 1
spid="$(T display -p '#{pid}')"
export ROOST_SOCKET="$s"
unset TMUX TMUX_PANE

opt() { T show-options -pqv -t "$1" "$2"; }
keys() { cat "$work/keys.$1" 2>/dev/null | tr '\n' ' ' | sed 's/ $//'; }

# --- the wiring --------------------------------------------------------------
# The hook entries as `roost hooks claude` prints them: the JSON object after
# its comment lines. Every hook call below runs one of THESE command strings.
"$ROOST" hooks claude > "$work/hooks.txt" 2>/dev/null
python3 - "$work/hooks.txt" "$work" <<'PY'
import json, sys
text = open(sys.argv[1]).read()
d = json.loads(text[text.index("\n{") + 1:])["hooks"]
w = sys.argv[2]
def one(event):
    es = d.get(event, [])
    return es[0] if len(es) == 1 else {}
for event in ("Elicitation", "ElicitationResult", "Notification", "PermissionRequest", "PostToolUse"):
    e = one(event)
    hs = e.get("hooks", [])
    open(w + "/cmd." + event, "w").write(hs[0]["command"] if len(hs) == 1 else "")
    open(w + "/matcher." + event, "w").write(e.get("matcher", "") if e else "")
PY
cmd() { cat "$work/cmd.$1"; }
assert_eq "$(cmd Elicitation)" "$HOOK blocked --elicitation-hook" \
  "roost hooks claude wires Elicitation to blocked --elicitation-hook"
assert_eq "$(cmd ElicitationResult)" "$HOOK working --elicitation-result-hook" \
  "roost hooks claude wires ElicitationResult to working --elicitation-result-hook"
assert_eq "$(cat "$work/matcher.Notification")" "permission_prompt|elicitation_dialog|elicitation_url_dialog" \
  "the Notification matcher takes both form types beside permission_prompt"
assert_eq "$(cmd PermissionRequest)" "$HOOK blocked --permission-request-hook" \
  "control: PermissionRequest is wired as before"

# Claude matches a Notification matcher as a regular expression over the
# notification type. Which of the 2.1.333 types this one lets through: the
# three dialogs, and NOT agent_needs_input, which Claude sends when ANOTHER
# session in its agent list starts waiting, nor the idle and auth types.
m="$(cat "$work/matcher.Notification")"
got="$(python3 - "$m" <<'PY'
import re, sys
m = re.compile(sys.argv[1])
types = ["permission_prompt", "idle_prompt", "auth_success", "elicitation_dialog",
         "agent_needs_input", "agent_completed", "elicitation_url_dialog",
         "elicitation_response", "worker_permission_prompt"]
print(" ".join(t for t in types if m.fullmatch(t)))
PY
)"
assert_eq "$got" "permission_prompt elicitation_dialog elicitation_url_dialog" \
  "the matcher lets through the three dialog types and no other type, agent_needs_input included"

# A merge into a settings.json wired by an older roost replaces roost's own
# Notification entry rather than adding a second one beside it, and adds the
# two new events. This is what `roost install` runs.
. "$HERE/scripts/lib/roost-json.sh"
old="$work/old-settings.json"
python3 - "$work/hooks.txt" "$old" <<'PY'
import json, sys
text = open(sys.argv[1]).read()
d = json.loads(text[text.index("\n{") + 1:])
for e in ("Elicitation", "ElicitationResult"):
    del d["hooks"][e]
d["hooks"]["Notification"][0]["matcher"] = "permission_prompt"
json.dump(d, open(sys.argv[2], "w"), indent=2)
PY
roost_json_merge "$old" claude-hooks "$HOOK" >/dev/null 2>&1
got="$(python3 - "$old" <<'PY'
import json, sys
h = json.load(open(sys.argv[1]))["hooks"]
print(len(h.get("Notification", [])), h["Notification"][0].get("matcher"),
      len(h.get("Elicitation", [])), len(h.get("ElicitationResult", [])))
PY
)"
assert_eq "$got" "1 permission_prompt|elicitation_dialog|elicitation_url_dialog 1 1" \
  "a merge over an old wiring replaces the Notification entry and adds both new events once"

# --- the stand-in form -------------------------------------------------------
# form TAG -> a pane that draws a form and logs every key byte as hex. Enter
# and Escape close it the way Claude does: the form goes and ElicitationResult
# fires, with action accept or cancel.
cat > "$work/form" <<EOF
#!/bin/sh
TAG="\$1"
LOG="$work/keys.\$TAG"
: > "\$LOG"
printf '\033[2J\033[H Permanently delete yn-test-thing?\n\n   > Accept    Decline\n'
stty raw -echo 2>/dev/null
while :; do
  k="\$(dd bs=1 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')"
  [ -n "\$k" ] || continue
  printf '%s\n' "\$k" >> "\$LOG"
done
EOF
chmod +x "$work/form"
new_form() { T new-window -d -P -F '#{pane_id}' -t main -n "form-$1" "$work/form $1"; }

# The payloads. ev EVENT EXTRA-JSON -> one hook payload with the common fields.
tr_path="$work/transcript.jsonl"; : > "$tr_path"
ev() {
  python3 - "$tr_path" "$1" "$2" <<'PY'
import json, sys
d = {"session_id": "00000000-0000-4000-8000-000000001061",
     "transcript_path": sys.argv[1], "cwd": "/tmp/roost-fixture/proj",
     "permission_mode": "default", "hook_event_name": sys.argv[2]}
d.update(json.loads(sys.argv[3]))
sys.stdout.write(json.dumps(d))
PY
}
ELICIT="$(ev Elicitation '{"mcp_server_name": "yn", "message": "Permanently delete yn-test-thing?", "mode": "form", "elicitation_id": "el-0001", "requested_schema": {"type": "object", "properties": {}}}')"
RESULT_ACCEPT="$(ev ElicitationResult '{"mcp_server_name": "yn", "mode": "form", "action": "accept", "elicitation_id": "el-0001"}')"
RESULT_CANCEL="$(ev ElicitationResult '{"mcp_server_name": "yn", "mode": "form", "action": "cancel", "elicitation_id": "el-0001"}')"
NOTE_FORM="$(ev Notification '{"notification_type": "elicitation_dialog", "message": "yn needs your input"}')"
NOTE_URL="$(ev Notification '{"notification_type": "elicitation_url_dialog", "message": "An MCP server needs your input"}')"
UPS="$(ev UserPromptSubmit '{"prompt": "delete the test thing"}')"
POST="$(ev PostToolUse '{"tool_name": "mcp__yn__confirm_empty", "tool_input": {}, "tool_response": {"ok": true}}')"
BASH_PR="$(ev PermissionRequest '{"tool_name": "Bash", "tool_input": {"command": "mkdir build-106", "description": "x"}, "permission_suggestions": []}')"

# fire PANE EVENT PAYLOAD -> run that event's wired command as Claude would:
# the command string through sh, the payload on a stdin that is not a tty.
fire() {
  printf '%s' "$3" | env TMUX="$s,$spid,0" TMUX_PANE="$1" sh -c "$(cmd "$2")"
}
# working PANE -> the start of a turn, as Claude's UserPromptSubmit stamps it.
working() { printf '%s' "$UPS" | env TMUX="$s,$spid,0" TMUX_PANE="$1" "$HOOK" working --prompt-hook; }

snd() {
  out="$(env -u TMUX -u TMUX_PANE "$ROOST" send "$@" </dev/null 2>"$work/err")"; rc=$?
  err="$(cat "$work/err")"
}
ans() {
  out="$(env -u TMUX -u TMUX_PANE "$ROOST" answer "$@" </dev/null 2>"$work/err")"; rc=$?
  err="$(cat "$work/err")"
}

# --- 1. Elicitation badges the pane and records the form -------------------
p="$(new_form a)"; require_pane "$p" "the form pane"
working "$p"
assert_eq "$(opt "$p" @agent_state)" "working" "(the turn is running)"
fire "$p" Elicitation "$ELICIT"
assert_eq "$(opt "$p" @agent_state)" "blocked" "Elicitation: the pane reads blocked at once"
rec="$(opt "$p" @roost-dialog)"
python3 -c 'import re,sys; sys.exit(0 if re.fullmatch(r"[0-9a-f]{12} claude elicitation 0 [0-9a-f]{8}", sys.argv[1]) else 1)' "$rec"
assert_true $? "Elicitation: the dialog record is kind elicitation ($rec)"
fp="${rec%% *}"
assert_eq "$(opt "$p" @roost-blocked-on)" "yn form: Permanently delete yn-test-thing?" \
  "Elicitation: the description names the server and the form's message"
assert_eq "$(opt "$p" @roost-transcript)" "$(opt "$p" @agent_since) $tr_path" \
  "Elicitation: the transcript is recorded with the stamp, as for a permission prompt"

# status --json names it.
kind="$(env -u TMUX -u TMUX_PANE "$ROOST" status --json 2>/dev/null | python3 -c '
import json, sys
p = [x for x in json.load(sys.stdin)["panes"] if x["id"] == sys.argv[1]][0]
print(p["state"], (p.get("dialog") or {}).get("kind"), (p.get("dialog") or {}).get("fingerprint"))' "$p")"
assert_eq "$kind" "blocked elicitation $fp" "status --json: dialog.kind is elicitation, with the record's fingerprint"

# --- 2. send refuses it, and nothing is typed --------------------------------
snd "$p" "hello there"
assert_eq "$rc" "3" "send to a pane with a form open: exit 3"
assert_eq "$(keys a)" "" "send: no key reached the form"

# --- 3. answer refuses it by name, and nothing is typed ---------------------
ans --expect "$fp" "$p" --approve
assert_eq "$rc" "8" "answer --approve on a form: exit 8"
assert_eq "$err" "roost answer: this is an MCP form (an MCP server asked for input). roost has no keys for it; answer it at the pane. Nothing was sent" \
  "answer: ...saying what it is"
ans "$p" --deny
assert_eq "$rc" "8" "answer --deny on a form: exit 8"
ans --expect "$fp" "$p" --option 1
assert_eq "$rc" "8" "answer --option on a form: exit 8"
assert_eq "$(keys a)" "" "answer: no key reached the form"

# --- 4. wait-done and the event log, as for a permission prompt -------------
env -u TMUX -u TMUX_PANE "$ROOST" wait-done "$p" 1 >/dev/null 2>"$work/err"; rc=$?
assert_eq "$rc" "1" "wait-done on a form: still busy, so it times out (exit 1), as for a permission prompt"
assert_contains "$(cat "$work/err")" "timed out" "wait-done: ...saying it timed out"
# evlines PANE -> "event|from|to|reason" for each of that pane's lines. Only
# lines that start with `{`: the directory holds the generation file too.
evlines() {
  find "$ROOST_EVENTS" -type f -exec grep -h '^{' {} + 2>/dev/null | python3 -c '
import json, sys
for line in sys.stdin:
    d = json.loads(line)
    if d.get("pane") == sys.argv[1]:
        print("%s|%s|%s|%s" % (d.get("event"), d.get("from"), d.get("to"), d.get("reason")))' "$1"
}
evl="$(evlines "$p")"
assert_contains "$evl" "state|working|blocked|yn form: Permanently delete yn-test-thing?" \
  "events: working -> blocked, with the form as the reason"

# --- 5. the Notification six seconds later keeps the record -----------------
fire "$p" Notification "$NOTE_FORM"
assert_eq "$(opt "$p" @agent_state)" "blocked" "the elicitation_dialog Notification: still blocked"
assert_eq "$(opt "$p" @roost-dialog)" "$rec" "...and the dialog record is unchanged, fingerprint and all"
assert_eq "$(opt "$p" @roost-blocked-on)" "yn form: Permanently delete yn-test-thing?" "...and so is the description"

# --- 6. ElicitationResult: the form closed, the tool goes on ----------------
fire "$p" ElicitationResult "$RESULT_ACCEPT"
assert_eq "$(opt "$p" @agent_state)" "working" "ElicitationResult (accept): back to working"
assert_eq "$(opt "$p" @roost-dialog)" "" "...and the dialog record is gone"
assert_eq "$(opt "$p" @roost-blocked-on)" "" "...and so is the description"
assert_eq "$(evlines "$p" | cut -d'|' -f1-3 | tr '\n' ' ')" "state|None|working state|working|blocked state|blocked|working " \
  "events: the turn starts, the form blocks it, the result frees it; the Notification's repeat adds no line"

# Escape: action cancel, the same way back.
fire "$p" Elicitation "$ELICIT"
assert_eq "$(opt "$p" @agent_state)" "blocked" "(a second form opens)"
[ "$(opt "$p" @roost-dialog | cut -d' ' -f1)" != "$fp" ]
assert_true $? "a new form gets a new fingerprint"
fire "$p" ElicitationResult "$RESULT_CANCEL"
assert_eq "$(opt "$p" @agent_state)" "working" "ElicitationResult (cancel, Escape): back to working"
assert_eq "$(opt "$p" @roost-dialog)" "" "...and the dialog record is gone"

# The tool ending clears it too, for a Claude that fired no ElicitationResult.
fire "$p" Elicitation "$ELICIT"
fire "$p" PostToolUse "$POST"
assert_eq "$(opt "$p" @agent_state)" "working" "the tool's PostToolUse clears a form badge"
assert_eq "$(opt "$p" @roost-dialog)" "" "...and its record"

# A subagent's form: badged the same, and its ElicitationResult clears it.
SUB_ELICIT="$(ev Elicitation '{"mcp_server_name": "yn", "message": "Permanently delete yn-test-thing?", "mode": "form", "agent_id": "a0123456789abcdef", "agent_type": "general-purpose"}')"
SUB_RESULT="$(ev ElicitationResult '{"mcp_server_name": "yn", "mode": "form", "action": "decline", "agent_id": "a0123456789abcdef", "agent_type": "general-purpose"}')"
fire "$p" Elicitation "$SUB_ELICIT"
assert_contains "$(opt "$p" @agent_state) $(opt "$p" @roost-dialog)" "blocked " "a subagent's form: blocked"
assert_contains "$(opt "$p" @roost-dialog)" " claude elicitation 0 " "...and still kind elicitation"
fire "$p" ElicitationResult "$SUB_RESULT"
assert_eq "$(opt "$p" @agent_state)" "working" "a subagent's ElicitationResult: back to working, never left blocked"
assert_eq "$(keys a)" "" "no key reached the form in this whole section"
T kill-window -t "$p"

# --- 7. a form seen only through its Notification (an older Claude) --------
# No Elicitation hook ran, so there is no dialog record: no kind, and `roost
# answer` refuses with its generic line for a dialog it cannot name, not the
# form's own line. The form kind and that line come from the Elicitation hook.
for t in form url; do
  p="$(new_form "n$t")"; require_pane "$p" "the $t notification pane"
  working "$p"
  if [ "$t" = form ]; then fire "$p" Notification "$NOTE_FORM"; else fire "$p" Notification "$NOTE_URL"; fi
  assert_eq "$(opt "$p" @agent_state)" "blocked" "a $t Notification alone: blocked"
  assert_eq "$(opt "$p" @roost-dialog)" "" "...with no dialog record (the Notification does not say what it is)"
  snd "$p" "hello there"
  assert_eq "$rc" "3" "...and send refuses it: exit 3"
  ans "$p" --deny
  assert_eq "$rc" "8" "...and answer refuses it: exit 8"
  assert_eq "$(keys "n$t")" "" "...and no key reached it"
  T kill-window -t "$p"
done

# --- 8. controls: a permission prompt badges, records and refuses as before -
p="$(new_form c)"; require_pane "$p" "the control pane"
working "$p"
fire "$p" PermissionRequest "$BASH_PR"
assert_eq "$(opt "$p" @agent_state)" "blocked" "control: a permission prompt badges blocked"
assert_contains "$(opt "$p" @roost-dialog)" " claude permission 0 " "control: ...kind permission"
assert_eq "$(opt "$p" @roost-blocked-on)" "Bash: mkdir build-106" "control: ...with its description"
snd "$p" "hello there"
assert_eq "$rc" "3" "control: send refuses it: exit 3"
ans "$p" --deny
# The stand-in draws a form, not a permission prompt, so the screen check
# refuses here: exit 6, with the screen line. What matters is that the
# refusal is NOT the form's: a permission prompt still has keys.
assert_eq "$rc" "6" "control: answer --deny gets past the key map (exit 6 at the screen check, not 8)"
assert_contains "$err" "no dialog is on its screen" "control: ...refused at the screen, not by kind"
env -u TMUX -u TMUX_PANE "$ROOST" wait-done "$p" 1 >/dev/null 2>&1; rc=$?
assert_eq "$rc" "1" "control: wait-done times out on a permission prompt too"
fire "$p" PostToolUse "$(ev PostToolUse '{"tool_name": "Bash", "tool_input": {"command": "mkdir build-106"}, "tool_response": {}}')"
assert_eq "$(opt "$p" @agent_state)" "working" "control: its PostToolUse clears it"
assert_eq "$(keys c)" "" "control: no key reached the pane"
T kill-window -t "$p"

# --- 9. the jq reader, on a PATH with no python3 ----------------------------
# The same shape tests/test-claude-permission-request.sh uses: exec wrappers,
# never symlinks, and python3 deliberately absent.
if command -v jq >/dev/null 2>&1; then
  shim="$work/jq-only-bin"; mkdir -p "$shim"
  for c in tmux jq cat date dirname readlink sh bash env ps cksum; do
    real="$(command -v "$c")" || continue
    printf '#!/bin/sh\nexec %s "$@"\n' "$real" > "$shim/$c"; chmod +x "$shim/$c"
  done
  env PATH="$shim" sh -c 'command -v python3' >/dev/null 2>&1
  jrc=$?
  [ "$jrc" -ne 0 ]; assert_true $? "the jq-only PATH really has no python3 (probe exit $jrc)"
  p="$(new_form j)"; require_pane "$p" "the jq pane"
  working "$p"
  printf '%s' "$ELICIT" | env PATH="$shim" TMUX="$s,$spid,0" TMUX_PANE="$p" "$HOOK" blocked --elicitation-hook
  assert_eq "$(opt "$p" @agent_state)" "blocked" "jq reader: a form badges blocked"
  rec="$(opt "$p" @roost-dialog)"
  python3 -c 'import re,sys; sys.exit(0 if re.fullmatch(r"[0-9a-f]{12} claude elicitation 0 [0-9a-f]{8}", sys.argv[1]) else 1)' "$rec"
  assert_true $? "jq reader: kind elicitation ($rec)"
  assert_eq "$(opt "$p" @roost-blocked-on)" "yn form: Permanently delete yn-test-thing?" "jq reader: the same description"
  working "$p"
  printf 'not json at all' | env PATH="$shim" TMUX="$s,$spid,0" TMUX_PANE="$p" "$HOOK" blocked --elicitation-hook
  assert_eq "$(opt "$p" @agent_state)" "blocked" "jq reader: an unreadable payload still badges blocked"
  assert_contains "$(opt "$p" @roost-dialog)" " claude elicitation 0 " "jq reader: ...and is still kind elicitation"
  T kill-window -t "$p"
else
  echo "  SKIP: jq not available, so the jq reader is not run here"
fi

# --- 9b. a form inside a HELD turn keeps the hold (flock round 1 on #106) ----
# A held turn: a Stop whose background_tasks still lists a running item keeps
# the pane at working, with a hold record "<stamp> N" and its owner
# "<stamp> <session>" (#97, #188). A form in that turn stamps blocked and
# ElicitationResult stamps working: both move @agent_since, so the hold has to
# move with them, as it does through a permission dialog. With a plain
# `working` it stayed on the old stamp: `read --json` lost `background`, an
# empty release Stop lost the main reply and its turn file, and a SessionEnd
# left the pane working. The calls are MORE THAN A SECOND apart: stamps are
# whole seconds, and equal ones hide the bug. A permission dialog is the
# control, the same sequence through PermissionRequest and PostToolUse.
FIX="$HERE/tests/fixtures"
boot="$(T display -p '#{start_time}-#{pid}')"
SHELL1="$(cat "$FIX/claude-stop-bg-shell.json")"
SEND="$(cat "$FIX/claude-session-end.json")"
edit() { python3 -c 'import json,sys
d=json.loads(sys.argv[1]); exec(sys.argv[2]); print(json.dumps(d))' "$1" "$2"; }
UPS_H="$(edit "$SEND" 'd["hook_event_name"]="UserPromptSubmit"; d["prompt"]="hello"; d["permission_mode"]="default"; del d["reason"]')"
recdir() { printf '%s/%s/%s' "$ROOST_RECORD_DIR" "$boot" "${1#%}"; }
held_dialog() { # held_dialog PANE form|permission
  printf '%s' "$UPS_H" | env TMUX="$s,$spid,0" TMUX_PANE="$1" "$HOOK" working --prompt-hook
  edit "$SHELL1" "d['last_assistant_message']='MAIN-ANSWER'" | env TMUX="$s,$spid,0" TMUX_PANE="$1" "$HOOK" done --stop-hook
  sleep 1.1
  if [ "$2" = form ]; then fire "$1" Elicitation "$ELICIT"; else fire "$1" PermissionRequest "$BASH_PR"; fi
  sleep 1.1
  if [ "$2" = form ]; then fire "$1" ElicitationResult "$RESULT_ACCEPT"; else fire "$1" PostToolUse "$POST"; fi
  sleep 1.1
}
for kind in form permission; do
  what="a $kind"; [ "$kind" = permission ] && what="control: a permission dialog"
  p="$(new_form "h$kind")"; require_pane "$p" "the held $kind pane"
  held_dialog "$p" "$kind"
  since="$(opt "$p" @agent_since)"
  assert_eq "$(opt "$p" @agent_state)|$(opt "$p" @roost-background)" "working|$since 1" \
    "$what inside a held turn: back to working, the hold moved to the new stamp"
  assert_eq "$(opt "$p" @roost-background-session | cut -d' ' -f1)" "$since" "$what: ...and so did its owner"
  rj="$(env -u TMUX -u TMUX_PANE "$ROOST" read --json "$p" 2>/dev/null)"
  assert_eq "$(printf '%s' "$rj" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["background"], d["stale"], d["text"])')" "1 False MAIN-ANSWER" \
    "$what: read --json keeps background, is not stale, and reads the main reply"
  # The release: the background work reports back and Claude stops with no reply.
  printf '{"last_assistant_message":"","background_tasks":[]}' | env TMUX="$s,$spid,0" TMUX_PANE="$p" "$HOOK" done --stop-hook
  assert_eq "$(opt "$p" @agent_state)|$(opt "$p" @roost-reply)" "done|MAIN-ANSWER" \
    "$what: an empty release Stop ends the turn and keeps the main reply"
  assert_eq "$(cat "$(recdir "$p")/replies/000001" 2>/dev/null)" "MAIN-ANSWER" "$what: ...and the turn file holds it"
  T kill-window -t "$p"
  # The other ending: Claude exits while the work still runs.
  p="$(new_form "e$kind")"; require_pane "$p" "the exiting $kind pane"
  held_dialog "$p" "$kind"
  printf '%s' "$SEND" | env TMUX="$s,$spid,0" TMUX_PANE="$p" "$HOOK" --session-end-hook
  assert_eq "$(opt "$p" @agent_state)|$(opt "$p" @roost-ended | cut -d' ' -f2)" "|died" \
    "$what: SessionEnd releases the held pane, recorded as died"
  T kill-window -t "$p"
done

# --- 10. roost doctor names a config wired before this change ---------------
# Both Claude settings files: the user's own (wired by `roost install`) and the
# one scripts/roost-wiring generates when a roost server starts. The shape is
# tests/test-claude-permission-request.sh's for #91.
DOC="$HERE/scripts/roost-doctor"
dhome="$work/dhome"; mkdir -p "$dhome/.claude"
wdir="$work/wiring"; mkdir -p "$wdir/claude"
run_doctor() { # run_doctor [in-pane] -- every home doctor can be steered by
  local pane_env=()
  [ "${1:-}" = in-pane ] && pane_env=(TMUX="$s,0,0" ROOST_WIRING_DIR="$wdir" ROOST_TMUX="$(command -v tmux)")
  env HOME="$dhome" XDG_CONFIG_HOME="$dhome/.config" XDG_DATA_HOME="$dhome/.local/share" \
      XDG_STATE_HOME="$dhome/.local/state" \
      COPILOT_HOME="$dhome/.copilot" PI_CODING_AGENT_DIR="$dhome/.pi/agent" \
      CODEX_HOME="$dhome/.codex" CLAUDE_CONFIG_DIR="$dhome/.claude" CLAUDE_SETTINGS="$dhome/.claude/settings.json" \
      COLORTERM=truecolor ROOST_CONFIG_SOCK=/nonexistent/roost-el-test-sock \
      ROOST_NOTIFY_SOCK=/nonexistent/roost-el-test-sock \
      ${pane_env[@]+"${pane_env[@]}"} "$DOC" 2>&1
}
drop_elicitation() {
  python3 -c 'import json,sys
d = json.load(open(sys.argv[1])); del d["hooks"]["Elicitation"]; del d["hooks"]["ElicitationResult"]
d["hooks"]["Notification"][0]["matcher"] = "permission_prompt"
json.dump(d, open(sys.argv[1], "w"), indent=2)' "$1"
}
"$ROOST" hooks claude | sed -n '/^{/,$p' > "$dhome/.claude/settings.json"
dout="$(run_doctor)"
case "$dout" in *"has no Elicitation hook"*) w=warned ;; *) w=quiet ;; esac
assert_eq "$w" "quiet" "doctor does not warn about Elicitation on a settings.json roost wires today"
drop_elicitation "$dhome/.claude/settings.json"
dout="$(run_doctor)"
assert_contains "$dout" "Claude hooks wired in" "a pre-#106 settings.json is still reported as wired"
dline="$(printf '%s\n' "$dout" | grep -F 'has no Elicitation hook' | head -1)"
[ -n "$dline" ]; assert_true $? "doctor warns about a settings.json with no Elicitation hook"
assert_contains "$dline" "or run: roost install" "...and points at roost install, which adds it"

"$ROOST" hooks claude | sed -n '/^{/,$p' > "$dhome/.claude/settings.json"
"$ROOST" hooks claude | sed -n '/^{/,$p' > "$wdir/claude/settings.json"
T set-option -g @roost-wiring-active on
dout="$(run_doctor in-pane)"
case "$dout" in *"generated before the Elicitation hook existed"*) w=warned ;; *) w=quiet ;; esac
assert_eq "$w" "quiet" "doctor is quiet about a wiring file roost generates today"
drop_elicitation "$wdir/claude/settings.json"
dout="$(run_doctor in-pane)"
dline="$(printf '%s\n' "$dout" | grep -F 'generated before the Elicitation hook existed' | head -1)"
[ -n "$dline" ]; assert_true $? "doctor warns about a wiring file generated before this change"
assert_contains "$dline" "roost wiring on" "...and names the command that regenerates it"
case "$dout" in *"has no Elicitation hook"*) w=alsowarned ;; *) w=only ;; esac
assert_eq "$w" "only" "...while the user's own settings.json is still reported as fine"
T set-option -gu @roost-wiring-active

# Nothing this file ran wrote into a home it redirected.
leaked="$(find "$CANARY" -type f 2>/dev/null | grep -v '/xdg-state/' | head -3)"
assert_eq "$leaked" "" "nothing was written under the redirected homes but roost's own state"

printf '\n%d passed, %d failed\n' "$ROOST_TESTS_PASS" "$ROOST_TESTS_FAIL"
[ "$ROOST_TESTS_FAIL" -eq 0 ]
