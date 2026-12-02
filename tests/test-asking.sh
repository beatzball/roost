#!/usr/bin/env bash
# tests/test-asking.sh — the ❓ `asking` state (#345): a pane whose turn ended
# on a question to the person, so it waits on an answer although its turn is
# over.
#
# Two ways in, and every one has a control beside it:
#
#   - the kept reply, read where a turn ends: the `peck` rule (the peck's fixed
#     closing line) and the `question` rule (a board's question test, ported
#     to scripts/lib/roost-ask.sh). A reply that matches neither is `done`.
#   - the agent says so itself: `roost ask`, and `roost ask --clear`.
#
# Then what every other verb does with it: the event line, `status`, the
# status bar, the pane list, `wait-done`, `send --when-idle`, `read --json`
# and `roost fanout`. Every text below is written for this file; none comes
# from a real transcript.
#
# Everything runs in this run's own temp directory, on a throwaway tmux server
# addressed by its own -S socket, with every home redirected. The server is
# killed by its socket on exit.
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOST="$HERE/bin/roost"
HOOK="$HERE/scripts/roost-agent-state"
ASKLIB="$HERE/scripts/lib/roost-ask.sh"

if ! command -v python3 >/dev/null 2>&1; then
  echo "  SKIP: python3 not available (this file parses documents with it)"
  exit 0
fi

work="$(mktemp -d /tmp/amx.XXXX)"
work="$(cd -P "$work" && pwd)"
s="$work/roost"
# Nothing that could point a call at a LIVE server survives into this run:
# cleared BEFORE the throwaway server starts, so its panes inherit none of
# it, and then the temp socket is exported.
unset ROOST_SOCKET ROOST_HOME ROOST_TMUX ROOST_WIRING_DIR TMUX TMUX_PANE ROOST_SELF_SOCK ZDOTDIR
export HOME="$work/home" XDG_CONFIG_HOME="$work/home/config" XDG_STATE_HOME="$work/home/state" \
       XDG_DATA_HOME="$work/home/data" CODEX_HOME="$work/home/codex" COPILOT_HOME="$work/home/copilot" \
       CLAUDE_CONFIG_DIR="$work/home/claude" CLAUDE_SETTINGS="$work/home/claude/settings.json" \
       PI_CODING_AGENT_DIR="$work/home/pi" OPENCODE_CONFIG_DIR="$work/home/opencode"
mkdir -p "$HOME"
export ROOST_RECORD_DIR="$work/rec" ROOST_FANOUT_DIR="$work/fanouts" ROOST_TRUST_LOOK=0
unset ROOST_EVENTS ROOST_EVENTS_KEEP
export ROOST_SOCKET="$s"
trap 'tmux -S "$s" kill-server 2>/dev/null; rm -rf "$work"' EXIT

tmux -S "$s" -f /dev/null new-session -d -s main -x 200 -y 50 -c "$work" 'ENV= exec /bin/sh'
spid="$(tmux -S "$s" display -p '#{pid}')"
X() { tmux -S "$s" "$@"; }
new_pane() { X new-window -d -P -F '#{pane_id}' 'ENV= exec /bin/sh'; }
opt() { X show-options -pqv -t "$1" "$2" 2>/dev/null; }
as_pane() { local p="$1"; shift; env TMUX="$s,$spid,0" TMUX_PANE="$p" "$@"; }
# stop PANE REPLY -- Claude's Stop, with REPLY as last_assistant_message.
stop() {
  python3 -c 'import json,sys; print(json.dumps({"last_assistant_message": sys.argv[1], "background_tasks": []}))' "$2" \
    > "$work/payload"
  as_pane "$1" "$HOOK" done --stop-hook < "$work/payload"
}
prompt() { as_pane "$1" "$HOOK" working < /dev/null; }
# fields -- one "event|from|to|reason" row per JSON line on stdin.
fields() {
  python3 -c '
import sys, json
for line in sys.stdin:
    d = json.loads(line)
    f = lambda k: "null" if d.get(k) is None else str(d.get(k))
    print("|".join([f("event"), f("from"), f("to"), f("reason")]))'
}
# wait_until SECS CMD... -- bounded by the clock (#318), never by loop turns.
wait_until() { local end=$((SECONDS + $1)); shift; while ! "$@"; do [ "$SECONDS" -lt "$end" ] || return 1; sleep 0.1; done; }
rr() {
  rc=0
  out="$("$@" 2>"$work/err")" || rc=$?
  err="$(cat "$work/err")"
}

# Check `env` inside one pane: the throwaway server's panes must not carry a
# live server's socket or pane.
pe="$(new_pane)"; require_pane "$pe" "env pane"
X send-keys -t "$pe" 'env > '"$work/pane-env"'; echo ok' Enter
wait_until 5 test -s "$work/pane-env" || true
assert_eq "$(grep -c '^ROOST_SOCKET=\|^ROOST_HOME=\|^ROOST_TMUX=\|^ROOST_WIRING_DIR=' "$work/pane-env")" "1" \
  "a pane of the throwaway server carries only the temp ROOST_SOCKET"
assert_eq "$(sed -n 's/^ROOST_SOCKET=//p' "$work/pane-env")" "$s" "...and it names this run's socket"
X kill-pane -t "$pe"

PECK='Reply `defaults` to take every recommendation, or answer only the ones you want to change.'

echo "=== the rules, as a unit, over texts written for this file"
. "$ASKLIB"
rule() { roost_ask_rule "$1"; printf '%s' "${ROOST_ASK_RULE:-none}"; }
nl=$'\n'
assert_eq "$(rule "All set. Which branch should I use?")" question "a reply whose last line ends with ? is a question"
assert_eq "$(rule "Which branch should I use?$nl$nl$nl")" question "trailing blank lines are dropped first"
assert_eq "$(rule "Which branch should I use?$nl   ")" question "a trailing line of spaces is blank"
assert_eq "$(rule "Which branch should I use?\r")" none "control: a literal backslash-r is text, not a space"
assert_eq "$(rule "Which branch should I use?"$'\r\n')" question "a CRLF line end is a space"
assert_eq "$(rule "The tests pass. I pushed the branch.")" none "control: a plain reply is not a question"
assert_eq "$(rule "")" none "control: an empty reply is not a question"
assert_eq "$(rule "Here is the plan.$nl- Should I add tests?$nl- Should I bump the version?")" none \
  "control: a question that is a list item does not count"
assert_eq "$(rule "Pick one?$nl$nl- the first$nl$nl- the second$nl")" question \
  "a trailing list is dropped, with the blank lines between its items"
assert_eq "$(rule "Pick one?${nl}  * nested${nl}1. numbered${nl}12. also numbered")" question \
  "list items: any indent, '- ', '* ', or a number and '. '"
assert_eq "$(rule "1. First?${nl}2. Second?")" none "control: a reply that is all list items is not a question"
assert_eq "$(rule "Not a list?$nl-no space after the dash")" none "control: '-x' is not a list item, so it is the last line"
assert_eq "$(rule "3.Not a list item either?")" question "'3.x' is not a list item"
assert_eq "$(rule "All done. (Want me to push?)")" none "control: a question inside a trailing note in brackets does not count"
assert_eq "$(rule "Shall I push? (I would say yes.)")" question "a trailing note is dropped, and the line before it ends with ?"
assert_eq "$(rule "All done.$nl(Want me to push?)")" none "control: a line that is only a note is dropped, and the line before it decides"
assert_eq "$(rule "Merge it?$nl(want me to push?)  ")" question "...and when that line is a question, it is one"
assert_eq "$(rule "Merge it? (a (b) c)**")" question "a note's brackets must balance; spaces, * or _ may follow it"
assert_eq "$(rule "Done x)")" none "control: an unbalanced ) is no note, and ) is stripped before the test"
assert_eq "$(rule "Is it this (or that?")" question "an unbalanced ( leaves the line as it is"
assert_eq "$(rule "Ready to merge?**")" question "trailing * and _ are stripped"
assert_eq "$(rule "Is it \`foo?\`")" question "trailing backticks are stripped"
assert_eq "$(rule "Is it right?_ ")" question "trailing _ and spaces are stripped"
assert_eq "$(rule "**Q1 · branch**${nl}Which one?${nl}*Recommend:* main.${nl}${nl}> $PECK")" peck \
  "the peck's closing line, quoted on one line, is the peck rule"
assert_eq "$(rule "Some questions.${nl}${nl}> Reply \`defaults\` to take every recommendation, or answer only the ones you${nl}> want to change.")" peck \
  "...and wrapped over two quoted lines, as the skill writes it"
assert_eq "$(rule "Some questions.${nl}${nl}$PECK${nl}${nl}Thanks.")" peck "...and with text after it: the reply holds it"
assert_eq "$(rule "Reply \`defaults\` to take every recommendation.")" none "control: half the peck line is not the peck rule"
assert_eq "$(rule "Reply defaults to take every recommendation, or answer only the ones you want to change.")" none \
  "control: the peck line without its backticks is not the peck rule"
long="$(printf 'word %.0s' $(seq 1 40000))"
t0="$SECONDS"
assert_eq "$(rule "$long$nl$(printf '(%.0s' $(seq 1 20000))x)")" none "a 200 KB reply with 20000 open brackets is read"
[ $((SECONDS - t0)) -lt 10 ]; assert_true $? "...in well under ten seconds (one pass, no backtracking)"
# J4: one line of 1 MiB is read in bounded time, whatever it ends in. BSD
# awk walks a string for every substr and length, so a loop of one substr
# per character costs the square of the line's length: 512 KiB of trailing
# spaces took 9 s. Measured by the clock, in milliseconds.
ms() { python3 -c 'import time; print(int(time.time()*1000))'; }
mib=1048576
for tail in ' ' ')' '*'; do
  big="Which one?$(printf '%*s' "$mib" '' | tr ' ' "$tail")"
  a="$(ms)"; got="$(rule "$big")"; b="$(ms)"
  [ $((b - a)) -lt 2000 ]; assert_true $? "a 1 MiB line ending in [$tail] is read in under 2 s (took $((b - a)) ms; rule $got)"
done
big="$(printf '%*s' "$mib" '' | tr ' ' x) Which one?"
assert_eq "$(rule "$big")" question "a 1 MiB line that ends on a question is still a question"
big="$(printf '%*s' "$mib" '' | tr ' ' x) (a note?)"
assert_eq "$(rule "$big")" none "control: ...and one that ends on a question in a note is not"
big="$(printf '%*s' "$mib" '' | tr ' ' x)${nl}Which one?"
assert_eq "$(rule "$big")" question "a 1 MiB line above a question does not hide it"
# BSD awk also takes quadratic time in the number of gsub matches. Use
# many separate spaces on one line before either kind of asking reply.
big="$(python3 -c 'import sys; sys.stdout.write("a " * (1048576 // 2))')"
for expected in question peck; do
  ending="Which one?"
  [ "$expected" = peck ] && ending="$PECK"
  a="$(ms)"; got="$(rule "$big$nl$ending")"; b="$(ms)"
  assert_eq "$got" "$expected" "a 1 MiB line of words above a $expected does not hide it"
  [ $((b - a)) -lt 2000 ]; assert_true $? "a 1 MiB line of words above a $expected is read in under 2 s (took $((b - a)) ms)"
done

echo "=== a turn that ends on a question is asking, with the rule as the reason"
p1="$(new_pane)"; require_pane "$p1" p1
prompt "$p1"
stop "$p1" "I fixed the test. Should I open the pull request?"
assert_eq "$(opt "$p1" @agent_state)" asking "a Stop whose reply ends on a question stamps asking"
assert_eq "$(opt "$p1" @roost-reply)" "I fixed the test. Should I open the pull request?" "...and the reply is kept as always"
prompt "$p1"
assert_eq "$(opt "$p1" @agent_state)" working "a new turn clears asking"
stop "$p1" "I fixed the test and opened the pull request."
assert_eq "$(opt "$p1" @agent_state)" done "control: a reply that is not a question stamps done"
prompt "$p1"
stop "$p1" "Next steps:${nl}- Should I bump the version?"
assert_eq "$(opt "$p1" @agent_state)" done "control: a list-item question stamps done"
prompt "$p1"
stop "$p1" "All done. (Shall I push?)"
assert_eq "$(opt "$p1" @agent_state)" done "control: a question in a trailing note stamps done"
prompt "$p1"
stop "$p1" "**Q1 · base**${nl}Which base?${nl}${nl}> $PECK"
assert_eq "$(opt "$p1" @agent_state)" asking "the peck line stamps asking"
"$ROOST" events --pane "$p1" | fields > "$work/ev1"
assert_eq "$(sed -n 2p "$work/ev1")" "state|working|asking|question" "the event line says to: asking, reason: question"
assert_eq "$(tail -n 1 "$work/ev1")" "state|working|asking|peck" "...and reason: peck for the peck line"
assert_eq "$(awk -F'|' '$3 == "asking"' "$work/ev1" | wc -l | tr -d ' ')" 2 "...one line each"
"$ROOST" events --pane "$p1" > "$work/ev1raw"
assert_eq "$(grep -c 'pull request\|Which base\|defaults' "$work/ev1raw")" 0 "no event line carries the question text"
assert_eq "$("$ROOST" events --pane "$p1" | python3 -c 'import sys,json; print(sorted({json.loads(l)["schema"] for l in sys.stdin}))')" "[1]" \
  "schema stays 1"
prompt "$p1"
assert_eq "$("$ROOST" events --pane "$p1" | fields | tail -n 1)" "state|asking|working|" "the next turn logs from: asking"

echo "=== a Stop with no reply, and a held Stop, are not asking"
p2="$(new_pane)"; require_pane "$p2" p2
prompt "$p2"
printf '{"last_assistant_message":"","background_tasks":[]}' > "$work/payload"
as_pane "$p2" "$HOOK" done --stop-hook < "$work/payload"
assert_eq "$(opt "$p2" @agent_state)" done "a Stop with no reply stamps done: no reply, nothing to read"
prompt "$p2"
python3 -c 'import json; print(json.dumps({"last_assistant_message":"Started it. Want the logs?","background_tasks":[{"id":"b1","type":"shell","status":"running"}]}))' > "$work/payload"
as_pane "$p2" "$HOOK" done --stop-hook < "$work/payload"
assert_eq "$(opt "$p2" @agent_state)" working "a held Stop stays working, whatever its reply says"
python3 -c 'import json; print(json.dumps({"last_assistant_message":"It finished. Want the logs?","background_tasks":[]}))' > "$work/payload"
as_pane "$p2" "$HOOK" done --stop-hook < "$work/payload"
assert_eq "$(opt "$p2" @agent_state)" asking "...and the Stop that releases it reads its own reply"

echo "=== a Stop while a dialog is open is held back, then decides"
p3="$(new_pane)"; require_pane "$p3" p3
prompt "$p3"
printf '{"tool_name":"Bash","tool_input":{"command":"ls"}}' > "$work/payload"
as_pane "$p3" "$HOOK" blocked --permission-request-hook < "$work/payload"
stop "$p3" "Should I go on?"
assert_eq "$(opt "$p3" @agent_state)" blocked "the first Stop under an open dialog is held back"
assert_eq "$("$ROOST" events --pane "$p3" | fields | grep -c asking)" 0 "...and writes no asking line"
stop "$p3" "Should I go on?"
assert_eq "$(opt "$p3" @agent_state)" asking "the second one moves the pane, to asking"

echo "=== roost ask: the agent says so itself"
p4="$(new_pane)"; require_pane "$p4" p4
prompt "$p4"
rr as_pane "$p4" "$ROOST" ask
assert_eq "$rc" 0 "roost ask mid-turn exits 0"
assert_eq "$(opt "$p4" @agent_state)" working "...and leaves the turn working (the turn is not over)"
as_pane "$p4" "$HOOK" working < /dev/null
assert_eq "$(opt "$p4" @agent_state)" working "a tool call after it changes nothing"
stop "$p4" "I wrote the plan to plan.md."
assert_eq "$(opt "$p4" @agent_state)" asking "the turn's end is asking, though the reply is not a question"
assert_eq "$("$ROOST" events --pane "$p4" | fields | tail -n 1)" "state|working|asking|ask" "...with reason: ask"
prompt "$p4"
stop "$p4" "Done with the plan."
assert_eq "$(opt "$p4" @agent_state)" done "control: the mark belonged to one turn; the next turn's end is done"
prompt "$p4"
rr as_pane "$p4" "$ROOST" ask --clear
assert_eq "$rc" 0 "roost ask --clear mid-turn exits 0"
stop "$p4" "Want me to push it?"
assert_eq "$(opt "$p4" @agent_state)" done "ask --clear in the turn: a reply ending on a question is done"
prompt "$p4"
stop "$p4" "Want me to push it?"
assert_eq "$(opt "$p4" @agent_state)" asking "control: without --clear the same reply is asking"
rr as_pane "$p4" "$ROOST" ask --clear
assert_eq "$(opt "$p4" @agent_state)" done "ask --clear on an asking pane makes it done"
assert_eq "$("$ROOST" events --pane "$p4" | fields | tail -n 1)" "state|asking|done|" "...and logs it"
rr as_pane "$p4" "$ROOST" ask
assert_eq "$(opt "$p4" @agent_state)" asking "roost ask on a finished pane stamps asking at once"
assert_eq "$("$ROOST" events --pane "$p4" | fields | tail -n 1)" "state|done|asking|ask" "...reason: ask"
rr as_pane "$p4" "$ROOST" ask --clear
p5="$(new_pane)"; require_pane "$p5" p5
rr as_pane "$p5" "$ROOST" ask --clear
assert_eq "$rc:$(opt "$p5" @agent_state)" "0:" "ask --clear on a pane with no badge changes nothing"
rr "$ROOST" ask
assert_eq "$rc:$out:$err" "0::" "roost ask outside a roost pane is a silent no-op"
rr as_pane "$p4" "$ROOST" ask --bogus
assert_eq "$rc" 2 "an unknown flag is a usage error"
assert_contains "$err" "usage: roost ask [--clear]" "...with the usage line"

echo "=== a roost ask mark ends with its turn, even a turn no hook ended (J1)"
# Esc in Claude fires no hook: the pane still reads working, and the next
# prompt's hook is a repeat of working. The mark belonged to the turn that
# was cut off, so that prompt must drop it.
prompt_hook() { as_pane "$1" "$HOOK" working --prompt-hook < /dev/null; }
pj="$(new_pane)"; require_pane "$pj" pj
prompt_hook "$pj"; as_pane "$pj" "$ROOST" ask
assert_eq "$(opt "$pj" @roost-ask)" ask "setup: the turn is marked ask"
prompt_hook "$pj"          # Esc (no hook), then a new prompt
assert_eq "$(opt "$pj" @roost-ask)" "" "a new prompt on a pane still reading working drops the ask mark"
stop "$pj" "All done."
assert_eq "$(opt "$pj" @agent_state)" done "ask, Esc, prompt, plain reply: done"
pk="$(new_pane)"; require_pane "$pk" pk
prompt_hook "$pk"; as_pane "$pk" "$ROOST" ask
stop "$pk" "All done."
assert_eq "$(opt "$pk" @agent_state)" asking "control: ask, plain reply in the same turn: asking"

pj="$(new_pane)"; require_pane "$pj" pj2
prompt_hook "$pj"; as_pane "$pj" "$ROOST" ask --clear
prompt_hook "$pj"
stop "$pj" "Which port?"
assert_eq "$(opt "$pj" @agent_state)" asking "--clear, Esc, prompt, a question: asking"
pk="$(new_pane)"; require_pane "$pk" pk2
prompt_hook "$pk"; as_pane "$pk" "$ROOST" ask --clear
stop "$pk" "Which port?"
assert_eq "$(opt "$pk" @agent_state)" done "control: --clear, a question in the same turn: done"

# A tool hook (PostToolUse) repeating working is the same turn: it keeps it.
pj="$(new_pane)"; require_pane "$pj" pj3
prompt_hook "$pj"; as_pane "$pj" "$ROOST" ask
as_pane "$pj" "$HOOK" working --tool-hook < /dev/null
assert_eq "$(opt "$pj" @roost-ask)" ask "a tool hook in the same turn keeps the mark"
# A dialog answered mid-turn resumes the same turn: the mark stays.
as_pane "$pj" "$HOOK" blocked < /dev/null
as_pane "$pj" "$HOOK" working --tool-hook < /dev/null
assert_eq "$(opt "$pj" @roost-ask)" ask "a dialog answered mid-turn (working from blocked) keeps the mark"
stop "$pj" "All done."
assert_eq "$(opt "$pj" @agent_state)" asking "...and the turn ends asking"
# A NEW prompt from blocked (the dialog was dismissed, a new prompt typed)
# is a new turn: the mark goes.
pj="$(new_pane)"; require_pane "$pj" pj4
prompt_hook "$pj"; as_pane "$pj" "$ROOST" ask
as_pane "$pj" "$HOOK" blocked < /dev/null
prompt_hook "$pj"
assert_eq "$(opt "$pj" @roost-ask)" "" "a new prompt on a pane reading blocked drops the mark"

# The recoveries that end a turn no hook ended take the mark with it.
FIX="$HERE/tests/fixtures"
cp "$FIX/claude-transcript-interrupt-stream.jsonl" "$work/int.jsonl"
cp "$FIX/claude-transcript-esc.jsonl" "$work/esc.jsonl"
pj="$(new_pane)"; require_pane "$pj" pj5
X set-option -p -t "$pj" @agent_since 1792814859
X set-option -p -t "$pj" @agent_state working
X set-option -p -t "$pj" @roost-transcript "1792814859 $work/int.jsonl"
X set-option -p -t "$pj" @roost-ask ask
rr "$ROOST" wait-done "$pj" 5
assert_eq "$rc" 5 "setup: wait-done finds the Esc mid-turn (interrupted)"
assert_eq "$(opt "$pj" @roost-ask)" "" "the interrupt recovery drops the mark"
pj="$(new_pane)"; require_pane "$pj" pj6
X set-option -p -t "$pj" @agent_since 1789399020
X set-option -p -t "$pj" @agent_state blocked
X set-option -p -t "$pj" @roost-transcript "1789399020 $work/esc.jsonl"
X set-option -p -t "$pj" @roost-ask ask
rr "$ROOST" wait-done "$pj" 5
assert_eq "$rc" 5 "setup: wait-done finds the dismissed dialog"
assert_eq "$(opt "$pj" @roost-ask)" "" "the declined-dialog recovery drops the mark"

echo "=== an adapter that publishes its reply: roost reply, then roost state done"
p6="$(new_pane)"; require_pane "$p6" p6
as_pane "$p6" "$ROOST" state working
as_pane "$p6" "$ROOST" reply "The build is green. Ship it?"
as_pane "$p6" "$ROOST" state done
assert_eq "$(opt "$p6" @agent_state)" asking "a published reply ending on a question makes the done asking"
assert_eq "$("$ROOST" events --pane "$p6" | fields | tail -n 1)" "state|working|asking|question" "...reason: question"
as_pane "$p6" "$ROOST" state working
as_pane "$p6" "$ROOST" reply "The build is green. I shipped it."
as_pane "$p6" "$ROOST" state done
assert_eq "$(opt "$p6" @agent_state)" done "control: a published reply that is not a question is done"
as_pane "$p6" "$ROOST" state working
as_pane "$p6" "$ROOST" reply "Ship it?"
as_pane "$p6" "$ROOST" reply "Shipped."
as_pane "$p6" "$ROOST" state done
assert_eq "$(opt "$p6" @agent_state)" done "the newest published reply decides"
as_pane "$p6" "$ROOST" state working
as_pane "$p6" "$ROOST" state done
assert_eq "$(opt "$p6" @agent_state)" done "a turn with no published reply is done"
as_pane "$p6" "$ROOST" state working
as_pane "$p6" "$ROOST" ask
as_pane "$p6" "$ROOST" reply "Shipped."
as_pane "$p6" "$ROOST" state done
assert_eq "$(opt "$p6" @agent_state)" asking "roost ask outranks a published reply"
rr as_pane "$p6" "$ROOST" state asking --json
assert_contains "$out" '"state":"asking"' "roost state asking --json reads back asking"
assert_contains "$out" '"recorded":true' "...recorded"
# J3: `state done --json` that the reply turned into asking reports what
# was written: asking, recorded.
as_pane "$p6" "$ROOST" state working
as_pane "$p6" "$ROOST" reply "Which port?"
rr as_pane "$p6" "$ROOST" state done --json
assert_eq "$(printf '%s' "$out" | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d["requested"], d["state"], d["recorded"], d["refused"])')" \
  "done asking True None" "state done --json after a question: state asking, recorded"
assert_eq "$(opt "$p6" @agent_state)" asking "...and the pane reads asking"
as_pane "$p6" "$ROOST" state working
as_pane "$p6" "$ROOST" reply "Port 8080 is set."
rr as_pane "$p6" "$ROOST" state done --json
assert_eq "$(printf '%s' "$out" | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d["requested"], d["state"], d["recorded"])')" \
  "done done True" "control: state done --json after a plain reply: state done, recorded"

echo "=== status, the status bar, the pane list"
rr "$ROOST" status
assert_contains "$(printf '%s\n' "$out" | grep -F "$p1 ")" "[working]" "status: a working pane, for the control below"
stop "$p1" "Which one?"
rr "$ROOST" status
assert_contains "$(printf '%s\n' "$out" | grep -F "$p1 ")" "[asking]" "status lists the pane as [asking]"
rr "$ROOST" status --json
assert_eq "$(printf '%s' "$out" | python3 -c 'import sys,json; print([p["state"] for p in json.load(sys.stdin)["panes"] if p["id"]==sys.argv[1]][0])' "$p1")" asking \
  "status --json: state asking"
X source-file "$HERE/tmux/roost.conf" 2>/dev/null || true
assert_eq "$(X show-options -gqv @roost-glyph-asking)" "❓" "roost.conf sets the asking glyph"
bar="$(ROOST_STATUS_SOCK="$s" "$HERE/scripts/roost-status")"
n_ask="$(X list-panes -a -F '#{@agent_state}' | grep -cx asking)"
assert_contains "$bar" "❓ $n_ask" "the status bar counts the asking panes"
rows="$(ROOST_SWITCH_SOCK="$s" ROOST_SWITCH_DUMP=1 NO_COLOR=1 "$HERE/scripts/roost-switch")"
assert_contains "$(printf '%s\n' "$rows" | awk -F'\t' -v p="$p1" '$3==p')" "❓ asking" "the pane list shows ❓ asking"
mkdir -p "$work/sw"; printf 'needs\n' > "$work/sw/filter"
rows="$(ROOST_SWITCH_STATE="$work/sw" ROOST_SWITCH_SOCK="$s" ROOST_SWITCH_DUMP=1 NO_COLOR=1 "$HERE/scripts/roost-switch")"
assert_contains "$rows" "$p1" "the 'needs you' filter keeps an asking pane"
pd="$(new_pane)"; require_pane "$pd" pd
prompt "$pd"; stop "$pd" "All done."
rows="$(ROOST_SWITCH_STATE="$work/sw" ROOST_SWITCH_SOCK="$s" ROOST_SWITCH_DUMP=1 NO_COLOR=1 "$HERE/scripts/roost-switch")"
assert_eq "$(printf '%s\n' "$rows" | grep -c "	$pd	")" 0 "control: ...and leaves out a done pane"
X set-option -g @roost-glyph-asking "Q?"
bar="$(ROOST_STATUS_SOCK="$s" "$HERE/scripts/roost-status")"
assert_contains "$bar" "Q? $n_ask" "the status bar takes the glyph from @roost-glyph-asking"
X set-option -g @roost-glyph-asking "❓"
border="$(X display-message -p -t "$p1" '#{E:@roost-pane-border}')"
assert_contains "$border" "❓" "the pane border shows the asking glyph"
assert_contains "$border" "asking" "...and the word"
tab="$(X display-message -p -t "$p1" '#{E:@roost-tab-badge}')"
assert_contains "$tab" "❓" "the tab badge shows the asking glyph"

echo "=== wait-done: the turn ended, on a question"
rr "$ROOST" wait-done "$p1" 5
assert_eq "$rc" 6 "wait-done on an asking pane exits 6"
assert_contains "$err" "is asking" "...and says it is asking"
rr "$ROOST" wait-done --json "$p1" 5
assert_eq "$rc" 6 "wait-done --json: exit 6 too"
assert_eq "$(printf '%s' "$out" | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d["outcome"], d["state"], d["reply"]["text"])')" \
  "asking asking Which one?" "wait-done --json: outcome asking, and the reply"
prompt "$p1"; stop "$p1" "Done."
rr "$ROOST" wait-done "$p1" 5
assert_eq "$rc:$err" "0:" "control: wait-done on a done pane exits 0, quietly"
prompt "$p1"
( sleep 1; stop "$p1" "Which file?" ) &
rr "$ROOST" wait-done "$p1" 10
wait
assert_eq "$rc" 6 "wait-done that waited on a working pane returns 6 when the turn ends asking"
w1="$(X display-message -p -t "$p1" '#{window_id}')"
rr "$ROOST" wait-done "$w1" 5
assert_eq "$rc" 6 "a window target with an asking pane exits 6"
n="$(ls "$ROOST_RECORD_DIR"/*/"${p1#%}"/replies 2>/dev/null | grep -c '^[0-9]*$')"
rr "$ROOST" wait-done --turn "$n" "$p1" 5
assert_eq "$rc" 6 "wait-done --turn N, N the asking turn: exit 6"
rr "$ROOST" wait-done --turn "$((n - 1))" "$p1" 5
assert_eq "$rc" 0 "control: --turn of an earlier turn that is recorded: exit 0"
# J2: a window whose one pane asks while a sibling still works returns 6 at
# once: the question needs the person now, not when the sibling finishes.
w2p1="$(new_pane)"; require_pane "$w2p1" w2p1
w2="$(X display-message -p -t "$w2p1" '#{window_id}')"
w2p2="$(X split-window -d -P -F '#{pane_id}' -t "$w2p1" 'ENV= exec /bin/sh')"; require_pane "$w2p2" w2p2
prompt "$w2p1"; stop "$w2p1" "Which branch?"
prompt "$w2p2"
t0="$SECONDS"
rr "$ROOST" wait-done --json "$w2" 8
assert_eq "$rc" 6 "a window with one asking pane and one working pane: exit 6"
[ $((SECONDS - t0)) -lt 5 ]; assert_true $? "...at once, not at the timeout"
assert_eq "$(printf '%s' "$out" | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d["outcome"], d["pane"])')" \
  "asking $w2p1" "...and the JSON names the asking pane"
# Control: with the sibling working and no pane asking, it still waits.
prompt "$w2p1"
rr "$ROOST" wait-done "$w2" 1
assert_eq "$rc" 1 "control: both panes working: it waits to the timeout (exit 1)"
# Error keeps precedence over asking.
stop "$w2p1" "Which branch?"
X set-option -p -t "$w2p2" @agent_state error
rr "$ROOST" wait-done "$w2" 5
assert_eq "$rc" 1 "a window with an asking pane and an errored pane: error wins (exit 1)"
assert_contains "$err" "error state" "...and says so"

echo "=== read --json is unchanged for an asking pane"
rr "$ROOST" read --json "$p1"
assert_eq "$(printf '%s' "$out" | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d["source"], d["state"], d["stale"], d["text"])')" \
  "reply asking False Which file?" "read --json: source reply, the whole reply, not stale"

echo "=== send: asking is idle"
pa="$(new_pane)"; require_pane "$pa" pa
# The pane echoes what it is given, so send can see the paste land; no hook
# runs here, so no new turn would begin: the turn watch is off for this one.
X send-keys -t "$pa" 'cat > '"$work/typed"'' Enter
sleep 0.3
X set-option -g @roost-send-turn-timeout 0
as_pane "$pa" "$ROOST" state working
as_pane "$pa" "$ROOST" reply "Which port?"
as_pane "$pa" "$ROOST" state done
assert_eq "$(opt "$pa" @agent_state)" asking "setup: the pane is asking"
t0="$SECONDS"
rr "$ROOST" send --when-idle --force "$pa" "8080"
assert_eq "$rc" 0 "send --when-idle to an asking pane sends"
[ "$rc" = 0 ] || printf '       stderr: %s\n' "$err"
[ $((SECONDS - t0)) -lt 20 ]; assert_true $? "...without waiting for the idle bound"
wait_until 5 grep -q 8080 "$work/typed" || true
assert_contains "$(cat "$work/typed" 2>/dev/null)" "8080" "...and the answer reached the pane"
X send-keys -t "$pa" C-d
X set-option -gu @roost-send-turn-timeout

echo "=== fanout: a worker that asks"
rr "$ROOST" fanout new
f="$out"
printf 'task\n' > "$work/task.md"
rr "$ROOST" fanout add --no-prompt "$f" asker "$work/task.md" sleep 600
pk="$out"
rr "$ROOST" fanout add --no-prompt "$f" worker "$work/task.md" sleep 600
pw="$out"
X set-option -p -t "$pk" @agent_state asking
X set-option -p -t "$pw" @agent_state working
rr "$ROOST" fanout status --json "$f"
assert_contains "$out" '"worker":"asker","pane":"'"$pk"'","roost_id":' "fanout status --json: the asker's entry"
assert_eq "$(printf '%s' "$out" | python3 -c 'import sys,json; print([w["state"] for w in json.load(sys.stdin)["workers"] if w["worker"]=="asker"][0])')" asking \
  "fanout status --json: the worker is asking"
rr "$ROOST" fanout status "$f"
assert_contains "$(printf '%s\n' "$out" | grep asker)" "asking" "fanout status: asking"
t0="$SECONDS"
rr "$ROOST" fanout wait "$f" 30
assert_eq "$rc" 6 "fanout wait returns 6 when a worker is asking"
[ $((SECONDS - t0)) -lt 15 ]; assert_true $? "...early, not at its limit"
assert_contains "$err" "'asker' is asking" "...and names the asking worker"
assert_eq "$(printf '%s\n' "$err" | grep -c "'worker' is asking")" 0 "...and only that one"
rr "$ROOST" fanout wait --json "$f" 30
assert_eq "$rc" 6 "fanout wait --json: exit 6"
assert_contains "$out" '"state":"asking"' "...and prints the status document"
X set-option -p -t "$pk" @agent_state working
rr "$ROOST" fanout wait "$f" 2
assert_eq "$rc" 1 "control: with no worker asking, wait runs to its limit"
X kill-pane -t "$pk"; X kill-pane -t "$pw"

echo "=== close: an asking pane's closed line"
X set-option -g @roost-home "$HERE"
pc="$(X split-window -d -t "$p1" -P -F '#{pane_id}' 'sleep 3')"; require_pane "$pc" pc
prompt "$pc"; stop "$pc" "Shall I?"
assert_eq "$(opt "$pc" @agent_state)" asking "setup: the pane is asking"
closed() { "$ROOST" events --pane "$pc" | fields | grep -q '^closed|'; }
wait_until 15 closed || true
# Its program (`sleep 3`) ends by itself, so the reason is `exited` (#340).
assert_eq "$("$ROOST" events --pane "$pc" | fields | tail -n 1)" "closed|asking|null|exited" \
  "a pane that closes while asking logs closed, from: asking"

echo "=== prefix b: a pane that needs you"
pn="$(new_pane)"; require_pane "$pn" pn
X set-option -p -t "$pn" @agent_state asking
for q in $(X list-panes -a -F '#{pane_id}'); do
  case "$(opt "$q" @agent_state)" in error|blocked) X set-option -pu -t "$q" @agent_state ;; esac
done
ROOST_NEXT_SOCK="$s" "$HERE/scripts/roost-next-blocked"
assert_eq "$(X display-message -p '#{pane_id}')" "$(X list-panes -a -F '#{@agent_state} #{pane_id}' | awk '$1=="asking"{print $2; exit}')" \
  "with nothing blocked or in error, prefix b goes to an asking pane"

echo "=== nothing reached the real home"
assert_eq "$(find "$HOME" -mindepth 1 -maxdepth 1 ! -name state ! -name config ! -name .bash_history 2>/dev/null | head -1)" "" \
  "nothing but roost's own state and config dirs (and a pane shell's history) was written under the redirected HOME"
