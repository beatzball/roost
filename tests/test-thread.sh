#!/usr/bin/env bash
# tests/test-thread.sh — `roost thread` (#451): the prompts that panes sent
# each other and the replies, read back in order. tests/test-thread.py holds
# the rules for which reply belongs to which message. This file runs it, and
# then asks the command itself: real sends between two fixture agents on a
# private server, every way to name a pane, and what reaches a terminal.
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOST="$HERE/bin/roost"

work="$(mktemp -d /tmp/amx.XXXX)"; sock="$work/roost"
trap 'tmux -S "$work/roost" kill-server 2>/dev/null; rm -rf "$work"' EXIT
export HOME="$work/home" XDG_CONFIG_HOME="$work/config" XDG_DATA_HOME="$work/data" XDG_STATE_HOME="$work/state"
export COPILOT_HOME="$work/copilot" CODEX_HOME="$work/codex" PI_CODING_AGENT_DIR="$work/pi"
export CLAUDE_SETTINGS="$work/claude/settings.json" CLAUDE_CONFIG_DIR="$work/claude"
export OPENCODE_CONFIG_DIR="$work/opencode" ROOST_SOCKET="$sock" ROOST_NO_SHIM=1
export ROOST_RECORD_DIR="$work/records" ROOST_EVENTS="$work/events" ROOST_FANOUT_DIR="$work/fanouts"
export ROOST_TRUST_LOOK=0
unset TMUX TMUX_PANE ZDOTDIR ROOST_RECORD_DAYS ROOST_RECORD_KEEP
mkdir -p "$HOME"
T() { tmux -S "$sock" "$@"; }
. "$HERE/scripts/lib/roost-record.sh"
. "$HERE/scripts/lib/roost-message.sh"
. "$HERE/scripts/lib/roost-pane-id.sh"
roost_record_root

python3 -I "$HERE/tests/test-thread.py" > "$work/py" 2>&1
assert_true $? "the reader's own tests"
grep -q '^OK' "$work/py" || cat "$work/py"

# rt WANT WHAT ARGS... — run `roost thread ARGS`, check its exit, and leave
# its output in $out and $err.
rt() {
  local want="$1" what="$2" rc=0
  shift 2
  out="$("$ROOST" thread "$@" 2> "$work/err")" || rc=$?
  err="$(cat "$work/err")"
  assert_eq "$rc" "$want" "exit $want: $what"
}
# j EXPR — a value out of the JSON in $out, as `d`.
j() { printf '%s' "$out" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1]))' "$1"; }

# --- before there is anything to read, and with no server at all ------------
rt 0 "no messages at all"
assert_eq "$out" "" "an empty list prints nothing"
assert_contains "$err" "no messages" "and says so"
test -s "$work/records/messages-since"
assert_true $? "the first thread of a new install sets the cutoff"
for bad in "--wat" "--limit" "--limit 0" "--limit x" "--limit -1" "--session" "a b c"; do
  # shellcheck disable=SC2086 # the words of each case are its arguments
  rt 2 "usage: $bad" $bad
done
rt 2 "an empty target is not the list" ""
rt 2 "an unknown label" typo
ROOST_RECORD_DIR="" rt 1 "records are off"
assert_contains "$err" "no record directory" "records off says why"

# --- two agents that talk to each other -------------------------------------
# As in tests/test-messages.sh: roost saves a message only when a known agent
# holds the terminal, so a process named claude wraps the turn fixture.
cat > "$work/agent.c" <<'C'
#include <unistd.h>
#include <sys/wait.h>
int main(int argc, char **argv) {
    if (fork() == 0) { execv(argv[1], argv + 1); _exit(1); }
    return wait(NULL) < 0;
}
C
mkdir "$work/bin"
cc -o "$work/claude" "$work/agent.c" || exit 1
agent="exec $work/claude /bin/sh $HERE/tests/fixtures/turn-agent.sh $HERE/scripts/roost-agent-state"
T -f /dev/null new-session -d -s api -x 200 -y 50 'exec cat'
T set -g @roost-send-enter-delay 0.15
T set -g @roost-send-turn-timeout 5
T set -g @roost-send-idle-timeout 0
a="$(T new-window -dP -F '#{pane_id}' -t api: "$agent 0 0.5")"
# The second agent's first turn lasts until this file says so. A turn of a
# fixed length would end before the second send on a slow machine.
mkdir "$work/gate"
cat > "$work/gate/sleep" <<SH
#!/bin/sh
case "\$1" in gate) while [ ! -e "$work/go" ]; do /bin/sleep 0.05; done ;; *) exec /bin/sleep "\$@" ;; esac
SH
chmod +x "$work/gate/sleep"
b="$(T new-session -dP -F '#{pane_id}' -s web -x 200 -y 50 "PATH='$work/gate:$PATH'; export PATH; $agent 0 gate")"
boot="$(T display -p '#{start_time}-#{pid}')"
pid="$(T display -p '#{pid}')"
wait_for() { local i; for i in {1..200}; do "$@" && return 0; sleep 0.05; done; return 1; }
ready() { T capture-pane -pt "$1" | grep -q READY; }
turn_over() { [ -f "$ROOST_RECORD_ROOT/$boot/${1#%}/replies/00000$2" ] && [ "$(T display -pt "$1" '#{@agent_state}')" = done ]; }
# send_as FROM TO TEXT... — what an agent in pane FROM runs.
send_as() { local from="$1"; shift; TMUX="$sock,$pid,0" TMUX_PANE="$from" "$ROOST" send "$@" >/dev/null 2>"$work/err"; }
wait_for ready "$a" && wait_for ready "$b"
assert_true $? "both agents are up"

# The first prompt finds no badge, so nothing names its turn. The second
# lands in the middle of that turn. The third starts a turn of its own.
send_as "$a" "$b" "read the brief"
assert_true $? "first send"
working() { [ "$(T display -pt "$b" '#{@agent_state}')" = working ]; }
wait_for working
send_as "$a" "$b" "one more thing"
assert_true $? "a send into the running turn"
touch "$work/go"
wait_for turn_over "$b" 2
assert_true $? "both turns ended"
# At once, as a coordinator does: the prompt comes after the reply that it
# followed, in whatever second both are.
send_as "$a" "$b" "and now this"
wait_for turn_over "$b" 3
# Times are whole seconds, and between two panes the order inside one is not
# known. So sends to DIFFERENT panes, whose order is checked below, are never
# in the same second.
next_second() { local now; now="$(date +%s)"; while [ "$(date +%s)" = "$now" ]; do sleep 0.05; done; }
next_second
send_as "$b" "$a" "all done"
wait_for turn_over "$a" 1
assert_true $? "the report started a turn"
an="$(T show -pqvt "$a" @roost-nick)" bn="$(T show -pqvt "$b" @roost-nick)"
ai="$(T show -pqvt "$a" @roost-id)" bi="$(T show -pqvt "$b" @roost-id)"

rt 0 "one thread as JSON" --json "$an" "$bn"
assert_eq "$(j '[(e["kind"], e["from"]["nick"], e["link"], e.get("queued")) for e in d["entries"] if e["kind"] == "message"]')" \
  "[('message', '$an', 'next', False), ('message', '$an', 'none', True), ('message', '$an', 'exact', False), ('message', '$bn', 'next', False)]" \
  "first, queued, numbered, and the report, which is the first prompt of its pane"
assert_eq "$(j '" ".join(e["kind"][0] for e in d["entries"])')" "m m r m r m r" "each prompt after the reply it followed"
assert_eq "$(j 'd["entries"][0]["text"] + "|" + d["entries"][0]["from"]["session"] + "|" + d["entries"][0]["to"]["session"]')" \
  "read the brief|api|web" "text and sessions"
assert_contains "$(j '[e["text"] for e in d["entries"] if e["id"] == d["entries"][0]["reply"]][0]')" \
  "REPLY-TO[read the brief]" "the first prompt has its own reply"

rt 0 "one thread for a person" "$an" "$bn"
assert_contains "$out" "$an → $bn   " "who wrote to whom"
assert_contains "$out" "  read the brief" "the text is indented"
assert_contains "$out" "   turn 1   next reply" "a reply roost cannot prove is marked"
assert_contains "$out" "   answer not known" "a queued message says so"
assert_contains "$out" "$bn → $an   " "the other direction is in the same thread"
case "$out" in *"$(date +%H:)"*|*"$(date -v-1M +%H: 2>/dev/null || date -d '1 minute ago' +%H:)"*) ok=0 ;; *) ok=1 ;; esac
assert_true "$ok" "the time of day"
both="$out"

# Every way to name a pane reaches the same thread.
for target in "$bi" "$b" "$(printf '%s' "$bn" | tr a-z A-Z)"; do
  rt 0 "named $target" "$an" "$target"
  assert_eq "$out" "$both" "the same thread by $target"
done
rt 0 "the newest message only" --limit 1 "$an" "$bn"
assert_eq "$(printf '%s\n' "$out" | grep -c ' → ')" 1 "--limit 1 shows one message"
assert_contains "$out" "REPLY-TO[all done]" "and brings its reply"

# --- labels, people, and the list -------------------------------------------
next_second
"$ROOST" send --from coordinator "$a" "from a script" >/dev/null 2>&1
wait_for turn_over "$a" 2
"$ROOST" send "$a" "from a person" >/dev/null 2>&1
wait_for turn_over "$a" 3
T set -pt "$a" @roost-save-messages off
next_second
"$ROOST" send --from coordinator "$a" "a secret" >/dev/null 2>&1
wait_for turn_over "$a" 4
rt 0 "a label" coordinator
assert_contains "$out" "coordinator → $an   " "a label is an end"
assert_contains "$out" "   prompt not kept" "a pane that keeps no text"
case "$out" in *"→ $an"*"a secret"*"REPLY"*) ok=1 ;; *) ok=0 ;; esac
assert_true "$ok" "the text that was not kept is nowhere in the prompt"
rt 0 "human" human "$a"
assert_contains "$out" "  from a person" "a person is an end"
rt 0 "every thread of one pane" "$an"
assert_contains "$out" "from a script" "one target has each of its threads: a label"
assert_contains "$out" "read the brief" "one target has each of its threads: a pane"

rt 0 "the list"
assert_eq "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" 3 "one line per thread"
assert_contains "$(printf '%s\n' "$out" | head -1)" "coordinator" "the newest is first"
assert_contains "$(printf '%s\n' "$out" | tail -1)" "4 messages" "the count is of messages"
assert_contains "$(printf '%s\n' "$out" | tail -1)" "REPLY-TO[all done]" "the start of the newest text"
rt 0 "a channel" --session web
assert_eq "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" 1 "only threads of that session"
rt 0 "a session nobody wrote in" --session nowhere
assert_contains "$err" "'nowhere'" "an empty channel is named"

# A turn from before roost kept prompts has no session to go by.
old="$ROOST_RECORD_ROOT/$boot/${b#%}/replies"
touch -t 202001010000 "$old/000001"
rm -f "$old/000001.message"; printf 'pane:%s' "$ai" > "$old/000001.sent_by"
rt 0 "a channel with an old turn" --session web
assert_contains "$err" "1 turn from before" "its number goes to stderr"
rt 0 "the same, for a thread it is not in" --session web coordinator
case "$err" in *"from before"*) ok=1 ;; *) ok=0 ;; esac
assert_true "$ok" "only turns between the ends asked for are counted"

# --- turns from before roost kept prompts ------------------------------------
# A record with one such turn, and a made-up transcript with its two rows.
cat > "$work/old.py" <<'PY'
import datetime, json, os, pathlib, sys, time
d, rid, log = pathlib.Path(sys.argv[1]), sys.argv[2], pathlib.Path(sys.argv[3])
sent = int(time.time()) - 3600
(d / "replies").mkdir(parents=True, exist_ok=True)
for name, text in (("schema", "1"), ("roost_id", rid), ("harness", "claude"), ("transcript", str(log))):
    (d / name).write_text(text + "\n")
for name, text, at in (("000001.sent_by", "boss", sent), ("000001", "old answer", sent + 60)):
    (d / "replies" / name).write_text(text)
    os.utime(str(d / "replies" / name), (at, at))
log.write_text("".join(json.dumps({"type": kind, "message": {"content": text}, "timestamp":
    datetime.datetime.fromtimestamp(at, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")}) + "\n"
    for kind, text, at in (("user", "old ask", sent), ("assistant", "old answer", sent + 60))))
PY
worker="$("$ROOST" spawn worker "exec cat")"
roost_pane_id_ensure T "$worker" "" "$boot"
wi="$ROOST_PANE_ID" wd="$ROOST_RECORD_ROOT/$boot/${worker#%}"
python3 -I "$work/old.py" "$wd" "$wi" "$work/old.jsonl"
# seen WHAT / hidden WHAT — the old prompt is shown, or only its entry is.
seen() {
  rt 0 "$1" boss
  assert_contains "$out" "   from transcript
  old ask" "the prompt: $1"
}
hidden() {
  rt 0 "$1" boss
  assert_contains "$out" "   prompt not kept" "the entry stays: $1"
  case "$out" in *"old ask"*) ok=1 ;; *) ok=0 ;; esac
  assert_true "$ok" "no old prompt: $1"
  assert_contains "$out" "  old answer" "the reply stays: $1"
}
seen "an old turn"
rt 0 "an old turn as JSON" --json "$worker"
assert_eq "$(j '[(e["id"].split("/")[-1], e.get("source"), e["link"]) for e in d["entries"]]')" \
  "[('p1', 'transcript', 'exact'), ('t1', None, 'exact')]" "its ID and its source"
rt 0 "the list with an old turn"
assert_contains "$(printf '%s\n' "$out" | grep boss)" "1 message " "the list counts it"
assert_contains "$(printf '%s\n' "$out" | grep boss)" "old answer" "and shows its saved reply"
T set -pt "$worker" @roost-save-messages off
hidden "off for the receiver"
T set -s @roost-save-messages on
hidden "off for the receiver, on for the server"
# A restored pane: the same ID, and the old turn is under another server.
mkdir "$ROOST_RECORD_ROOT/1700000000-9"
mv "$wd" "$ROOST_RECORD_ROOT/1700000000-9/3"
hidden "off for a restored pane"
T set -pu -t "$worker" @roost-save-messages
seen "on for the server"
T set -s @roost-save-messages off
hidden "off for the server"
T set -su @roost-save-messages
T set -g @roost-save-messages off
hidden "off for every session"
T set -gu @roost-save-messages
T kill-pane -t "$worker"
seen "a closed pane, which has only the server's value"
# More panes are not more tmux calls: one for each hundred of them.
real_tmux="$(command -v tmux)"
mkdir "$work/count"
printf '#!/bin/sh\necho call >> "%s"\nexec "%s" "$@"\n' "$work/calls" "$real_tmux" > "$work/count/tmux"
chmod +x "$work/count/tmux"
PATH="$work/count:$PATH" seen "counting tmux calls"
few="$(wc -l < "$work/calls" | tr -d ' ')"
T new-session -d -s crowd -x 80 -y 24 'exec cat'
for i in {1..105}; do printf 'new-window -d -t crowd: "exec cat"\n'; done > "$work/crowd"
T source-file "$work/crowd"
last="$(T list-panes -s -t crowd -F '#{pane_id}' | tail -1)"
T set -pt "$last" @roost-save-messages off
mv "$ROOST_RECORD_ROOT/1700000000-9/3" "$ROOST_RECORD_ROOT/$boot/${last#%}"
: > "$work/calls"
PATH="$work/count:$PATH" hidden "off for the last of many panes"
assert_eq "$(wc -l < "$work/calls" | tr -d ' ')" "$((few + 1))" "a hundred more panes cost one more tmux call"
# A pane that closes after the list and before its turn to answer. Nobody
# knows what the panes after it would have said.
mv "$ROOST_RECORD_ROOT/$boot/${last#%}" "$ROOST_RECORD_ROOT/$boot/99999"
cat > "$work/count/tmux" <<SH
#!/bin/sh
"$real_tmux" "\$@"; rc=\$?
case "\$*" in *list-panes*start_time*) echo "$boot/%99998/"; echo "$boot/%99999/\$CLOSING_ID" ;; esac
exit \$rc
SH
CLOSING_ID="" PATH="$work/count:$PATH" hidden "a pane that did not answer"
T kill-session -t crowd
# The same for a restored pane: only its ID leads to its old turn.
mv "$ROOST_RECORD_ROOT/$boot/99999" "$ROOST_RECORD_ROOT/1700000000-9/3"
CLOSING_ID="" PATH="$work/count:$PATH" seen "a turn of no pane that failed to answer"
CLOSING_ID="$wi" PATH="$work/count:$PATH" hidden "a restored pane that did not answer"

# --- names that are wrong, closed, or have nothing ---------------------------
rt 2 "a mistyped name" "${bn}x"
rt 2 "a mistyped second name" "$an" "${bn}x"
assert_contains "$err" "no such target '${bn}x'" "the wrong one is named"
roost_pane_id__new
rt 2 "a valid ID that was never issued" "$ROOST_PANE_ID"
rt 2 "a pane number that is not there" %9999
# A name wins over a label with the same text, and the label stays readable
# from its other end.
roost_message_put "$ROOST_RECORD_ROOT/$boot/${b#%}" "$sock" "$an" "" "$bi" web done 90 "not that pane" on
rt 0 "a name that is also a label" "$an"
case "$out" in *"not that pane"*) ok=1 ;; *) ok=0 ;; esac
assert_true "$ok" "the pane name wins"
quiet="$("$ROOST" spawn quiet "exec cat")"
rt 0 "a pane with no messages" "$quiet"
assert_contains "$err" "no messages" "it exists, and says so"
rt 0 "no messages, as JSON" --json "$quiet"
assert_eq "$(j 'd["entries"]')" "[]" "an empty document"

# A fan-out worker: no badge at the start, and the working hook removes what
# the fan-out filed beside turn 1.
cat > "$work/bin/worker.sh" <<SH
"$HERE/scripts/roost-agent-state" working </dev/null
printf '{"last_assistant_message":"worker report"}' | "$HERE/scripts/roost-agent-state" done --stop-hook
exec cat
SH
cat > "$work/start.c" <<C
#include <unistd.h>
#include <sys/wait.h>
int main(void) {
    sleep(1);
    if (fork() == 0) { execl("/bin/sh", "sh", "$work/bin/worker.sh", (char *)0); _exit(1); }
    return wait(NULL) < 0;
}
C
cc -o "$work/bin/claude" "$work/start.c" || exit 1
echo "do it" > "$work/task"
fid="$(TMUX="$sock,$pid,0" TMUX_PANE="$a" "$ROOST" fanout new --cwd "$work")"
w="$("$ROOST" fanout add "$fid" one "$work/task" "$work/bin/claude" 2>"$work/err")" || cat "$work/err"
w="${w%% *}"
wait_for turn_over "$w" 1
assert_true $? "the worker's turn ended"
rt 0 "a fan-out worker" --json "$an" "$w"
assert_eq "$(j '[e["link"] for e in d["entries"]]')" "['next', 'next']" "its brief has its first reply"
assert_eq "$(j 'd["entries"][1]["text"]')" "worker report" "the worker's own words"

# Closed panes, by name and by number, and then with no server at all.
T kill-pane -t "$b"
rt 0 "a closed pane by name" "$bn" "$an"
assert_contains "$out" "all done" "its messages are still there"
rt 0 "a closed pane by number" "$b" "$an"
assert_contains "$out" "all done" "the same by number"

# --- what reaches a terminal --------------------------------------------------
evil="$ROOST_RECORD_ROOT/$boot/${b#%}"
roost_message_put "$evil" "$sock" "evil" "" "$bi" web working 90 \
  $'start \033]0;title\007 \033[31mred \302\233 C1 \342\200\256 RLO \342\201\246 LRI \177 DEL \r CR\ttab\nend' on
for args in "evil" ""; do
  # shellcheck disable=SC2086 # no argument at all is the list
  rt 0 "text from a stranger (${args:-list})" $args
  printf '%s' "$out" | python3 -I -c '
import re, sys
text = sys.stdin.buffer.read().decode("utf-8")
bad = re.findall("[\x00-\x08\x0b-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]", text)
sys.exit(1 if bad or "start" not in text else 0)'
  assert_true $? "no escape, C1 or direction override (${args:-list})"
done
rt 0 "the same as JSON" --json evil
assert_eq "$(j '"\x1b]0;title\x07" in d["entries"][0]["text"] and "\u202e" in d["entries"][0]["text"]')" True "--json keeps the text"

T kill-server
rt 0 "names need no server" "$bn" "$an"
assert_contains "$out" "all done" "read after the server stopped"
# Nobody can say now if the option was off.
hidden "no server to ask"

# --- cleanup, and no Python ---------------------------------------------------
touch -t 202001010000 "$evil"/messages/[0-9]*
rm -f "$ROOST_RECORD_ROOT/messages-swept"
rt 2 "an expired label is gone" evil
rt 0 "the list after that"
assert_eq "$(grep -l 'read the brief' "$evil"/messages/* 2>/dev/null)" "" "thread removes expired text for every pane"

mkdir "$work/stub"
printf '#!/bin/sh\necho "xcode-select: note: no developer tools" >&2\nexit 1\n' > "$work/stub/python3"
chmod +x "$work/stub/python3"
PATH="$work/stub:$PATH" rt 1 "a python3 that cannot run"
assert_eq "$err" "roost thread: needs Python 3, and python3 did not run" "one line says what is missing"

# --- 6,000 panes ----------------------------------------------------------------
# Count what the list opens, with Python's own audit events, so that no change
# inside the reader can hide an open. Panes with no message must cost none.
cat > "$work/many.py" <<'PY'
import os, pathlib, sys
root, transcript = pathlib.Path(sys.argv[1]), sys.argv[2]
for n in range(6000):
    d = root / "1798790000-501" / str(n)
    (d / "replies").mkdir(parents=True)
    (d / "schema").write_text("1\n")
    (d / "transcript").write_text(transcript + "\n")
    (d / "harness").write_text("claude\n")
    (d / "replies/000001").write_text("done")
    (d / "replies/000001.sent_by").write_text("human")
    if n % 4 == 0:
        (d / "messages").mkdir()
        (d / "replies/000001.message").write_text("1")
        (d / "messages/000001.turn").touch()
        (d / "messages/000001").write_text(
            "schema 1\nat %d\nfrom human\nto p-%03d-%03d-0\nto_session api\nstate done\nafter_turn 0\nbytes 2\n\ngo"
            % (os.stat(str(d)).st_mtime, n // 1000, n % 1000))
PY
cat > "$work/count.py" <<'PY'
import runpy, sys
log = open(sys.argv[1], "w")
def hook(event, args):
    if event == "open" and isinstance(args[0], str):
        log.write(args[0] + "\n")
sys.addaudithook(hook)
sys.argv = sys.argv[2:]
runpy.run_path(sys.argv[0], run_name="__main__")
PY
python3 -I "$work/many.py" "$work/many" "$work/transcript.jsonl"
echo '{}' > "$work/transcript.jsonl"
python3 -I "$work/count.py" "$work/opened" "$HERE/scripts/roost-thread.py" "$work/many" > "$work/list"
assert_eq "$(wc -l < "$work/list" | tr -d ' ')" 1500 "a list of 1,500 threads among 6,000 panes"
opened="$(grep -c "^$work/many/" "$work/opened")"
# For each message: the schema, the message, the side file, and the newest text.
[ "$opened" -ge 1500 ] && [ "$opened" -le 6001 ]
assert_true $? "at most four files for each message, none for a pane without one (opened $opened)"
assert_eq "$(grep -c 'transcript' "$work/opened")" 0 "the list opens no transcript"
# The same panes, when every turn without a message is from before.
echo 99999999999 > "$work/many/messages-since"
python3 -I "$work/count.py" "$work/opened" "$HERE/scripts/roost-thread.py" "$work/many" --transcripts > "$work/list"
assert_eq "$(wc -l < "$work/list" | tr -d ' ')" 6000 "a list with 4,500 old turns"
assert_eq "$(grep -c 'transcript' "$work/opened")" 0 "the list opens no transcript for an old turn"
python3 -I "$work/count.py" "$work/opened" "$HERE/scripts/roost-thread.py" "$work/many" --transcripts \
  --limit 6000 --end known label human human > "$work/list"
assert_eq "$(grep -c "^$work/transcript.jsonl$" "$work/opened")" 1 "a thread opens each transcript once"
exit "$ROOST_TESTS_FAIL"
