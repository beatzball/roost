#!/usr/bin/env bash
# `roost events`: one JSON line per state change, read back with cursors (#98).
#
# Every line here is written by the REAL hook, scripts/roost-agent-state, driven
# with the payloads Claude Code sends, except in the two blocks that need many
# writers at once: those call the lib's writer directly, because the property
# under test is the append, not the hook.
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOST="$HERE/bin/roost"
HOOK="$HERE/scripts/roost-agent-state"
LIB="$HERE/scripts/lib/roost-events.sh"

# Everything under one throwaway directory. HOME and XDG_STATE_HOME point at
# canaries nothing may write to: the last block checks them, so a log that
# ignored ROOST_RECORD_DIR and fell through to the default path fails here
# instead of landing in the developer's real state directory.
work="$(mktemp -d /tmp/amx.XXXX)"
s="$work/roost"
REC="$work/rec"
export ROOST_RECORD_DIR="$REC"
unset ROOST_EVENTS ROOST_EVENTS_KEEP ROOST_SOCKET ROOST_HOME ROOST_TMUX ROOST_WIRING_DIR TMUX TMUX_PANE
export ROOST_SOCKET="$s"
export HOME="$work/home" XDG_STATE_HOME="$work/xdg-state" XDG_CONFIG_HOME="$work/xdg-config"
mkdir -p "$HOME" "$XDG_STATE_HOME" "$XDG_CONFIG_HOME"
follow_pid=""
cleanup() {
  [ -n "$follow_pid" ] && kill "$follow_pid" 2>/dev/null
  tmux -S "$s" kill-server 2>/dev/null
  rm -rf "$work"
}
trap cleanup EXIT

# roost-agent-state acts only on a socket path ending in /roost, and bin/roost
# takes its socket from $ROOST_SOCKET — tests/test-reply-record.sh's shape.
tmux -S "$s" -f /dev/null new-session -d -x 200 -y 50 'ENV= exec /bin/sh'
spid="$(tmux -S "$s" display -p '#{pid}')"
boot="$(tmux -S "$s" display -p '#{start_time}-#{pid}')"

new_pane() { tmux -S "$s" new-window -d -P -F '#{pane_id}' 'ENV= exec /bin/sh'; }
as_pane() { local p="$1"; shift; env TMUX="$s,$spid,0" TMUX_PANE="$p" "$@"; }
# hook PANE STATE [FLAG] [PAYLOAD] — one hook call, stdin the payload (or none).
hook() {
  local p="$1" st="$2" flag="${3:-}" payload="${4:-}"
  printf '%s' "$payload" > "$work/payload"
  if [ -n "$flag" ]; then
    as_pane "$p" "$HOOK" "$st" "$flag" < "$work/payload"
  else
    as_pane "$p" "$HOOK" "$st" < "$work/payload"
  fi
}
EVDIR="$REC/events"

# fields — one "event|from|to|turn|reason" row per JSON line on stdin. A line
# that is not JSON prints BAD, so a torn line cannot pass as a missing one.
fields() {
  python3 -c '
import sys, json
for line in sys.stdin:
    try:
        d = json.loads(line)
    except Exception:
        print("BAD"); continue
    f = lambda k: "null" if d.get(k) is None else str(d.get(k))
    print("|".join([f("event"), f("from"), f("to"), f("turn"), f("reason")]))'
}
# field KEY — the value of KEY on each JSON line on stdin.
field() {
  python3 -c '
import sys, json
for line in sys.stdin:
    v = json.loads(line).get(sys.argv[1], "MISSING")
    print("null" if v is None else v)' "$1"
}

# Pi, OpenCode and Copilot publish the answer in a separate process before
# the badge. A later empty completion must never reuse that pointer.
published="$(new_pane)"
export ROOST_EVENTS="$work/published"
tmux -S "$s" set -p -t "$published" @roost-session example
hook "$published" working
as_pane "$published" "$ROOST" reply 'one'
hook "$published" done
assert_eq "$(tmux -S "$s" show -pqv -t "$published" @roost-ended-turn)" example/1 "done exposes the same guard number"
hook "$published" working
hook "$published" done
assert_eq "$("$ROOST" events --pane "$published" | field ended_turn | paste -sd, -)" "null,1,null,null" \
  "reply before done names its own turn once"

hook "$published" working
hook "$published" idle --interrupted
assert_eq "$("$ROOST" events --pane "$published" | field ended_turn | tail -1)" "2" \
  "an interrupt files the empty turn under its own number"
hook "$published" working
assert_eq "$(tmux -S "$s" show -pqv -t "$published" @roost-ended-turn)" "" "a prompt revokes the resting turn"
hook "$published" done --stop-hook '{"last_assistant_message":"second"}'
assert_eq "$("$ROOST" events --pane "$published" | field ended_turn | tail -1)" "3" \
  "an inline Stop after a published reply still names its own turn"
unset ROOST_EVENTS
# --- 1. a pane through working, blocked, done and error ----------------------

p1="$(new_pane)"; require_pane "$p1" "p1"
w1="$(tmux -S "$s" display -p -t "$p1" '#{window_id}')"
PR_NPM='{"tool_name":"Bash","tool_input":{"command":"npm test"},"transcript_path":"/tmp/t1.jsonl"}'
PR_RM='{"tool_name":"Bash","tool_input":{"command":"rm -rf build"},"transcript_path":"/tmp/t1.jsonl"}'
NOTE='{"notification_type":"permission_prompt","transcript_path":"/tmp/t1.jsonl"}'

hook "$p1" working
hook "$p1" working --tool-hook '{}'                     # PostToolUse, state unchanged
hook "$p1" blocked --permission-request-hook "$PR_NPM"
hook "$p1" blocked --notification-hook "$NOTE"          # the same dialog, six seconds on
hook "$p1" blocked --permission-request-hook "$PR_RM"   # a second dialog, still blocked
hook "$p1" blocked --permission-request-hook "$PR_RM"   # the same one again
hook "$p1" working --tool-hook '{}'
hook "$p1" done --stop-hook '{"last_assistant_message":"SECRET-REPLY-TEXT"}'
hook "$p1" working
hook "$p1" error --stop-failure-hook '{"error":"rate_limit"}'

"$ROOST" events --pane "$p1" > "$work/all" 2> "$work/err"; rc=$?
assert_eq "$rc" 0 "roost events exits 0"
assert_eq "$(cat "$work/err")" "" "...with nothing on stderr"
want="state|null|working|1|
state|working|blocked|1|Bash: npm test
blocked_on|blocked|blocked|1|Bash: rm -rf build
state|blocked|working|1|
state|working|done|1|
state|done|working|2|
state|working|error|2|Claude ended the turn on an API error (rate_limit)"
assert_eq "$(fields < "$work/all")" "$want" \
  "working, blocked, a new dialog, done and error read back as exactly those lines, in order"

assert_eq "$(field schema < "$work/all" | sort -u)" "1" "every line carries schema 1"
assert_eq "$(field server < "$work/all" | sort -u)" "$boot" "every line names its server by boot key"
assert_eq "$(field pane < "$work/all" | sort -u)" "$p1" "every line names its pane"
assert_eq "$(field window < "$work/all" | sort -u)" "$w1" "every line names its window"
assert_eq "$(field session_id < "$work/all" | sort -u)" "null" "session_id is null when @roost-session is not set"
now="$(date +%s)"
bad_ts="$(field ts < "$work/all" | awk -v n="$now" '$0 !~ /^[0-9]+$/ || $0 > n || $0 < n - 120' | head -1)"
assert_eq "$bad_ts" "" "ts is epoch seconds, and recent"
cursors="$(field cursor < "$work/all")"
bad_cur="$(printf '%s\n' "$cursors" | grep -v '^[0-9][0-9]*-[0-9][0-9]*:[0-9][0-9]*:[0-9][0-9]*$' || true)"
assert_eq "$bad_cur" "" "every line carries a cursor"
assert_eq "$(printf '%s\n' "$cursors" | sort -u | wc -l | tr -d ' ')" "7" "...and no two lines share one"

assert_eq "$(field ended_turn < "$work/all" | paste -sd, -)" "null,null,null,null,1,null,null" \
  "only the recorded Stop names an ended turn"

# Privacy: the reply went into the Stop payload and must not reach the log.
grep -rq 'SECRET-REPLY-TEXT' "$EVDIR"; assert_eq "$?" 1 "no reply text is written to the log"
# The files are the user's alone, as the kept replies are.
case "$(ls -ld "$EVDIR" | cut -c1-10)" in drwx------) r=0 ;; *) r=1 ;; esac
assert_true "$r" "the log directory is 0700"
bad_mode="$(ls -l "$EVDIR" | awk 'NR > 1 && substr($1,1,10) != "-rw-------"')"
assert_eq "$bad_mode" "" "every log file is 0600"

# --- 2. cursors resume ---------------------------------------------------------

i=0; resume_ok=0
while IFS= read -r c; do
  i=$((i + 1))
  "$ROOST" events --pane "$p1" --since "$c" > "$work/rest"; rc=$?
  tail -n +"$((i + 1))" "$work/all" > "$work/want"
  if [ "$rc" = 0 ] && cmp -s "$work/rest" "$work/want"; then resume_ok=$((resume_ok + 1)); fi
done <<EOF
$cursors
EOF
assert_eq "$resume_ok" "7" "--since each line's cursor prints exactly the lines after it"
last="$(printf '%s\n' "$cursors" | tail -n 1)"
hook "$p1" working
"$ROOST" events --pane "$p1" --since "$last" | fields > "$work/new"
# Turn 2 errored and recorded nothing, so the next turn is numbered 2 again:
# the number `roost send` would print for it.
assert_eq "$(cat "$work/new")" "state|error|working|2|" "a line written after the cursor is the one --since prints"

# --- 3. filters, sessions, and what writes nothing -----------------------------

p2="$(new_pane)"; require_pane "$p2" "p2"
tmux -S "$s" set-option -p -t "$p2" @roost-session "0b7d4c52-9a1e-4c1a-8f5e-2d3c4b5a6f70"
hook "$p2" working
assert_eq "$("$ROOST" events --pane "$p2" | field session_id)" "0b7d4c52-9a1e-4c1a-8f5e-2d3c4b5a6f70" \
  "session_id is read from @roost-session when it is set"
assert_eq "$("$ROOST" events --pane "$p1" | field pane | sort -u)" "$p1" "--pane keeps only that pane's lines"
assert_eq "$("$ROOST" events | field pane | sort -u)" "$(printf '%s\n%s\n' "$p1" "$p2" | sort)" "no --pane prints every pane"

n_before="$(cat "$EVDIR"/[0-9]* | wc -l | tr -d ' ')"
hook "$p2" working --tool-hook '{}'
hook "$p2" working
n_after="$(cat "$EVDIR"/[0-9]* | wc -l | tr -d ' ')"
assert_eq "$n_after" "$n_before" "a hook call that changes no state writes no line"

# A Stop that lands while a dialog is open is swallowed (#91): the badge stays
# blocked, so no line may say it moved.
p3="$(new_pane)"; require_pane "$p3" "p3"
hook "$p3" working
hook "$p3" blocked --permission-request-hook "$PR_NPM"
hook "$p3" done --stop-hook '{"last_assistant_message":"x"}'
assert_eq "$(tmux -S "$s" show-options -pqv -t "$p3" @agent_state)" "blocked" "(setup) the Stop was held back"
assert_eq "$("$ROOST" events --pane "$p3" | fields | tail -n 1)" "state|working|blocked|1|Bash: npm test" \
  "a Stop held back under an open dialog writes no line"

# A tab in a free-text option must not cost the line: ROOST_ERROR_REASON is
# process env and @roost-session is an option anyone can set, and either
# holding a tab once dropped the whole line. The line is written with reason ""
# and session_id null instead.
p6="$(new_pane)"; require_pane "$p6" "p6"
hook "$p6" working
ROOST_ERROR_REASON="$(printf 'a\tb')" hook "$p6" error
assert_eq "$(tmux -S "$s" show-options -pqv -t "$p6" @agent_state)" "error" "(setup) the tab reason was stored"
assert_eq "$("$ROOST" events --pane "$p6" | fields | tail -n 1)" "state|working|error|1|" \
  "a tab in the error reason still writes the line, with reason \"\""
tmux -S "$s" set-option -p -t "$p6" @roost-session "$(printf 'bad\tvalue')"
hook "$p6" working
assert_eq "$("$ROOST" events --pane "$p6" | fields | tail -n 1)" "state|error|working|1|" \
  "a tab in @roost-session still writes the line"
assert_eq "$("$ROOST" events --pane "$p6" | field session_id | tail -n 1)" "null" "...with session_id null"

# --- 4. the off switch -----------------------------------------------------------

p4="$(new_pane)"; require_pane "$p4" "p4"
n_before="$(cat "$EVDIR"/[0-9]* | wc -l | tr -d ' ')"
ROOST_EVENTS="" hook "$p4" working
n_after="$(cat "$EVDIR"/[0-9]* | wc -l | tr -d ' ')"
assert_eq "$n_after" "$n_before" "ROOST_EVENTS=\"\" writes nothing"
ROOST_EVENTS="" "$ROOST" events > "$work/out" 2> "$work/err"; rc=$?
assert_eq "$rc" 1 "roost events with the log off exits 1"
assert_contains "$(cat "$work/err")" "off" "...and says the log is off"
ROOST_RECORD_DIR="" hook "$p4" idle
n_after="$(cat "$EVDIR"/[0-9]* | wc -l | tr -d ' ')"
assert_eq "$n_after" "$n_before" "with kept replies off (ROOST_RECORD_DIR=\"\"), nothing is written either"
alt="$work/alt-events"
ROOST_EVENTS="$alt" hook "$p4" working
assert_eq "$(ROOST_EVENTS="$alt" "$ROOST" events | fields)" "state|idle|working|1|" \
  "ROOST_EVENTS=/path moves the log there"
# ROOST_EVENTS wins outright: with kept replies off it still names a log, and
# there is no turn numbering to give.
alt2="$work/alt2-events"
ROOST_RECORD_DIR="" ROOST_EVENTS="$alt2" hook "$p4" idle
assert_eq "$(ROOST_RECORD_DIR="" ROOST_EVENTS="$alt2" "$ROOST" events | fields)" "state|working|idle|null|" \
  "ROOST_EVENTS=/path writes a log even with kept replies off, with turn null"

# --- 5. rotation, and a cursor that has been rotated away ------------------------

rot="$work/rot"
# roost_events_write LINE through the lib, as the hook does.
write_line() { ROOST_EVENTS="$rot" ROOST_EVENTS_KEEP="${2:-8}" bash -c '. "$1"; roost_events_write "$2"' _ "$LIB" "$1"; }
line_n() { printf '{"schema":1,"ts":1,"server":"%s","pane":"%%9","window":"@9","session_id":null,"event":"state","from":null,"to":"working","turn":%s,"reason":""}' "$boot" "$1"; }
write_line "$(line_n 1)"
first="$(ROOST_EVENTS="$rot" "$ROOST" events | field cursor)"
k=2; while [ "$k" -le 30 ]; do write_line "$(line_n "$k")"; k=$((k + 1)); done
kept="$(ROOST_EVENTS="$rot" "$ROOST" events | field turn)"
nk="$(printf '%s\n' "$kept" | wc -l | tr -d ' ')"
[ "$nk" -ge 8 ] && [ "$nk" -le 10 ]; assert_true $? "ROOST_EVENTS_KEEP=8 keeps the newest 8 to 10 lines (kept $nk)"
assert_eq "$(printf '%s\n' "$kept" | tail -n 1)" "30" "...ending with the newest"
assert_eq "$(printf '%s\n' "$kept" | awk 'NR > 1 && $0 != p + 1 {print "gap"} {p = $0}')" "" "...with no gap"
nseg="$(ls "$rot" | grep -c '^[0-9][0-9]*$')"
[ "$nseg" -le 5 ]; assert_true $? "the log is bounded: at most five segment files ($nseg)"
ROOST_EVENTS="$rot" "$ROOST" events --since "$first" > "$work/out" 2> "$work/err"; rc=$?
assert_eq "$rc" 3 "a cursor that has been rotated away exits 3"
assert_eq "$(cat "$work/out")" "" "...printing nothing on stdout"
assert_eq "$(wc -l < "$work/err" | tr -d ' ')" "1" "...and one line on stderr"
assert_contains "$(cat "$work/err")" "rotated" "...that says why"
ROOST_EVENTS="$rot" "$ROOST" events --since "not-a-cursor" > /dev/null 2>&1; rc=$?
assert_eq "$rc" 1 "a --since that is not a cursor at all is a usage error, exit 1"

# --- 6. two hundred writers at once ----------------------------------------------

# Lines of 454 bytes, near the 512-byte PIPE_BUF this machine reports, so a
# torn append would show as a line that does not parse.
pad="$(printf '%0300d' 0)"
many() {
  local dir="$1" keep="$2" k=1
  while [ "$k" -le 200 ]; do
    ROOST_EVENTS="$dir" ROOST_EVENTS_KEEP="$keep" bash -c '. "$1"; roost_events_write "$2"' _ "$LIB" \
      "$(printf '{"schema":1,"ts":1,"server":"%s","pane":"%%9","window":"@9","session_id":null,"event":"state","from":null,"to":"working","turn":%s,"reason":"%s"}' "$boot" "$k" "$pad")" &
    k=$((k + 1))
  done
  wait
}
check_many() {
  local dir="$1" label="$2" got
  got="$(cat "$dir"/[0-9]* | python3 -c '
import sys, json
seen = []
bad = 0
for line in sys.stdin:
    try:
        seen.append(json.loads(line)["turn"])
    except Exception:
        bad += 1
print(len(seen), len(set(seen)), bad, sorted(seen) == list(range(1, 201)))')"
  assert_eq "$got" "200 200 0 True" "$label: 200 lines, 200 distinct, none torn, none lost"
}
many "$work/many" 100000
check_many "$work/many" "200 writers at once"
many "$work/many-rot" 200
nseg="$(ls "$work/many-rot" | grep -c '^[0-9][0-9]*$')"
[ "$nseg" -ge 3 ]; assert_true $? "(setup) the second run rotated during the race ($nseg segments)"
check_many "$work/many-rot" "200 writers racing four rotations"

# --- 7. forget --all clears the log ------------------------------------------------

# forget --all removes a log, never a directory that merely looks like one. A
# directory with no gen file was never written by roost, whatever it holds.
foreign="$work/foreign"; mkdir -p "$foreign"
for f in 20260930 7 .tmp.someone-elses notes.txt; do printf 'keep\n' > "$foreign/$f"; done
ROOST_RECORD_DIR="$work/other-rec" ROOST_EVENTS="$foreign" "$ROOST" forget --all > "$work/out" 2>&1
assert_eq "$(ls -A "$foreign" | sort | tr '\n' ' ')" ".tmp.someone-elses 20260930 7 notes.txt " \
  "forget --all with ROOST_EVENTS at a directory that is not a log removes nothing in it"
case "$(cat "$work/out")" in *"event log"*) r=1 ;; *) r=0 ;; esac
assert_true "$r" "...and does not say it cleared an event log"

old="$("$ROOST" events | field cursor | tail -n 1)"
"$ROOST" forget --all > "$work/out" 2>&1; rc=$?
assert_eq "$rc" 0 "forget --all exits 0"
assert_contains "$(cat "$work/out")" "event log" "...and says it cleared the event log"
left="$(ls "$EVDIR" 2>/dev/null | grep -c '^[0-9][0-9]*$')"
assert_eq "$left" "0" "...and no segment of it is left"
"$ROOST" events --since "$old" > /dev/null 2> "$work/err"; rc=$?
assert_eq "$rc" 3 "a cursor from before forget --all exits 3"
hook "$p4" working
assert_eq "$("$ROOST" events | fields)" "state|idle|working|1|" "the log starts again after forget --all"

# --- 7b. a 🛑 roost clears itself after a declined dialog --------------------------

# scripts/lib/roost-unblock.sh clears the badge without any hook (#38). The
# stamp and record are set by hand to the real capture's Notification time,
# the way tests/test-claude-decline.sh does, because the decline records in
# the fixture are older than a stamp taken now.
cp "$HERE/tests/fixtures/claude-transcript-no.jsonl" "$work/no.jsonl"
p5="$(new_pane)"; require_pane "$p5" "p5"
hook "$p5" working
hook "$p5" blocked --notification-hook "{\"transcript_path\":\"$work/no.jsonl\"}"
tmux -S "$s" set-option -p -t "$p5" @agent_since 1789398932
tmux -S "$s" set-option -p -t "$p5" @roost-transcript "1789398932 $work/no.jsonl"
"$ROOST" read "$p5" > /dev/null 2>&1
assert_eq "$(tmux -S "$s" show-options -pqv -t "$p5" @agent_state)" "" "(setup) read cleared the declined 🛑"
assert_eq "$("$ROOST" events --pane "$p5" | fields | tail -n 2)" "state|working|blocked|1|
state|blocked|null|1|the dialog was declined or dismissed" \
  "a 🛑 cleared after a declined dialog writes a line, blocked to null"
"$ROOST" read "$p5" > /dev/null 2>&1
assert_eq "$("$ROOST" events --pane "$p5" | fields | grep -c 'blocked|null')" "1" "...once"

# --- 7c. a pane closing ------------------------------------------------------------

# tmux/roost.conf hooks every way a pane can go (measured on tmux 3.4 and 3.6):
# a pane whose program exits fires pane-exited, kill-pane fires
# after-kill-pane with no ids at all, kill-window fires window-unlinked and
# kill-session session-closed. Each runs `roost events --reconcile`, which
# writes a closed line for every pane the log knows that the server no longer
# has. Loaded into this throwaway server only.
tmux -S "$s" set-option -g @roost-home "$HERE"
tmux -S "$s" source-file "$HERE/tmux/roost.conf"
closed_n() { "$ROOST" events | fields | grep -c '^closed|' ; }
wait_closed() { local k=0; while [ "$k" -lt 100 ] && [ "$(closed_n)" -lt "$1" ]; do sleep 0.1; k=$((k + 1)); done; }

# A SPLIT, in a window that stays: then only pane-exited fires, and only that
# hook can write the line. As a window's only pane its exit also fired
# window-unlinked, and the test passed with pane-exited removed (review round 2).
p7="$(tmux -S "$s" split-window -d -t "$p1" -P -F '#{pane_id}' 'sleep 2')"; require_pane "$p7" "p7"
hook "$p7" working
wait_closed 1
assert_eq "$("$ROOST" events --pane "$p7" | fields | tail -n 1)" "closed|working|null|null|exited" \
  "a pane whose program exits writes a closed line, from its last state, with reason exited (#340)"
w8="$(tmux -S "$s" new-window -d -P -F '#{window_id}' 'ENV= exec /bin/sh')"
p8a="$(tmux -S "$s" display -p -t "$w8" '#{pane_id}')"
p8b="$(tmux -S "$s" split-window -d -t "$w8" -P -F '#{pane_id}' 'ENV= exec /bin/sh')"; require_pane "$p8b" "p8b"
p8c="$(tmux -S "$s" split-window -d -t "$w8" -P -F '#{pane_id}' 'ENV= exec /bin/sh')"; require_pane "$p8c" "p8c"
hook "$p8a" working; hook "$p8b" working; hook "$p8c" blocked
tmux -S "$s" kill-pane -t "$p8a"
wait_closed 2
assert_eq "$("$ROOST" events --pane "$p8a" | fields | tail -n 1)" "closed|working|null|null|kill-pane" "kill-pane writes a closed line, reason kill-pane"
assert_eq "$("$ROOST" events --pane "$p8b" | fields | tail -n 1)" "state|null|working|1|" "...and none for the pane beside it"
assert_eq "$("$ROOST" events --pane "$p8a" | field window | tail -n 1)" "$w8" "...naming the window it was in"
tmux -S "$s" kill-window -t "$w8"
wait_closed 4
assert_eq "$("$ROOST" events --pane "$p8c" | fields | tail -n 1)" "closed|blocked|null|null|kill-window" "kill-window writes a closed line for each agent pane in it, reason kill-window"
assert_eq "$("$ROOST" events --pane "$p8b" | fields | tail -n 1)" "closed|working|null|null|kill-window" "...the other pane of that window too"
tmux -S "$s" new-session -d -s two 'ENV= exec /bin/sh'
p9="$(tmux -S "$s" display -p -t two: '#{pane_id}')"
hook "$p9" working
tmux -S "$s" kill-session -t two
wait_closed 5
assert_eq "$("$ROOST" events --pane "$p9" | fields | tail -n 1)" "closed|working|null|null|kill-session" "kill-session writes a closed line, reason kill-session"
sleep 1
assert_eq "$("$ROOST" events | fields | grep '^closed|' | wc -l | tr -d ' ')" "5" \
  "five panes closed, five closed lines: no pane twice, though several hooks fired for some"
assert_eq "$("$ROOST" events | field pane | sort -u | while read -r x; do "$ROOST" events --pane "$x" | fields | grep -c '^closed|' ; done | sort | uniq -c | awk '{print $2":"$1}' | tr '\n' ' ')" "0:2 1:5 " \
  "...and the two open panes the log still knows (forget --all cleared the rest) have none"

# The close check takes turns through a lock directory. One left behind by a
# run that was killed is taken over only when it is old, and by one run only:
# a pane alone in its window fires after-kill-pane AND window-unlinked, and
# when both runs took over the same stale lock the pane was logged twice
# (review round 2).
lockd="$EVDIR/.reconcile"
mkdir "$lockd"; touch -t 202001010000 "$lockd"
w10="$(tmux -S "$s" new-window -d -P -F '#{window_id}' 'ENV= exec /bin/sh')"
p10="$(tmux -S "$s" display -p -t "$w10" '#{pane_id}')"
hook "$p10" working
tmux -S "$s" kill-pane -t "$p10"
wait_closed 6
sleep 7
assert_eq "$("$ROOST" events --pane "$p10" | fields | grep -c '^closed|')" "1" \
  "an old lock left behind is taken over, and the close is logged once"
assert_eq "$("$ROOST" events --pane "$p10" | fields | tail -n 1)" "closed|working|null|null|kill-pane" \
  "...as kill-pane: the last pane of a window is in after-kill-pane's kill difference"
[ ! -d "$lockd" ]; assert_true $? "...and no lock is left behind"
# A lock that is NOT old belongs to a run that is still working: it is never
# taken, and the waiting run gives up quietly.
mkdir "$lockd"
w11="$(tmux -S "$s" new-window -d -P -F '#{window_id}' 'ENV= exec /bin/sh')"
p11="$(tmux -S "$s" display -p -t "$w11" '#{pane_id}')"
hook "$p11" working
tmux -S "$s" kill-window -t "$w11"
# Wait for the waiting run to give up, by the clock, not a fixed sleep: it
# tries the lock 50 times with a 0.1 s sleep and two small processes each, so
# on a slow runner it takes well over 5 s (a fixed `sleep 7` failed twice on
# macOS CI). The evidence file is what it writes as it gives up. The bound
# stays under a minute, after which the lock made above would count as old.
giveup_by=$((SECONDS + 45))
while [ ! -e "$EVDIR/why/$boot.${p11#%}" ] && [ "$SECONDS" -lt "$giveup_by" ]; do sleep 0.2; done
sleep 0.5
[ -d "$lockd" ]; assert_true $? "a lock that is not old is never taken over"
assert_eq "$("$ROOST" events --pane "$p11" | fields | grep -c '^closed|')" "0" "...and the run that waited on it wrote nothing"
# ...but it left its evidence behind (#340): its kill difference, as a file in
# why/, which the next run reads.
assert_eq "$(cat "$EVDIR/why/$boot.${p11#%}" 2>/dev/null)" "kill-window" "...except its evidence, in why/"
rmdir "$lockd"
"$ROOST" events --reconcile "$s" "$boot"
assert_eq "$("$ROOST" events --pane "$p11" | fields | grep -c '^closed|')" "1" "...until the next run logs the close"
assert_eq "$("$ROOST" events --pane "$p11" | fields | tail -n 1)" "closed|working|null|null|kill-window" \
  "...with the reason the run that gave up saw, though this run had none of its own"
[ ! -e "$EVDIR/why/$boot.${p11#%}" ]; assert_true $? "...and the evidence file is used up"

# A socket and a boot key that do not belong together: the server at the
# socket answers with its OWN boot key, so it cannot say anything about
# another boot's panes, and nothing is written.
bash -c '. "$1"; roost_events_write "$2"' _ "$LIB" \
  '{"schema":1,"ts":1,"server":"123-456","pane":"%1","window":"@1","session_id":null,"event":"state","from":null,"to":"working","turn":1,"reason":""}'
"$ROOST" events --reconcile "$s" 123-456
assert_eq "$(cat "$EVDIR"/[0-9]* | grep '"server":"123-456"' | grep -c '"event":"closed"')" "0" \
  "--reconcile with a boot key the server does not answer to writes nothing"

# A fan-out line (fanout-done, fanout-gone) names a worker's pane with
# "window":null: it is about the fan-out, not the pane's state. The close
# check reads each pane's newest line, so it must skip these. Before, a
# fanout-gone written before the close hook ran hid the pane's state, the
# shape check failed, and the pane never got its closed line. Panes %901-%903
# are not on the server; the lines are fixtures in this server's own log.
fo_line() {  # PANE WINDOW EVENT FROM TO
  local w=null; [ -z "$2" ] || w="\"$2\""
  bash -c '. "$1"; roost_events_write "$2"' _ "$LIB" \
    "{\"schema\":1,\"ts\":1,\"server\":\"$boot\",\"pane\":\"$1\",\"window\":$w,\"session_id\":null,\"event\":\"$3\",\"from\":$4,\"to\":\"$5\",\"turn\":null,\"reason\":\"\"}"
}
fo_line %901 @901 state null working
fo_line %901 "" fanout-gone '"unbadged"' gone
fo_line %902 @902 state null working
fo_line %902 @902 closed '"working"' ""
fo_line %902 "" fanout-gone '"unbadged"' gone
fo_line %903 @903 state null working
# A --no-prompt worker no hook stamps has only its fanout-add line, which
# names a real window: that pane still gets its closed line.
fo_line %904 @904 fanout-add null unbadged
"$ROOST" events --reconcile "$s" "$boot"
"$ROOST" events --reconcile "$s" "$boot"
assert_eq "$("$ROOST" events --pane %901 | fields | grep -c '^closed|')" "1" \
  "working, then fanout-gone: the close check still writes the pane's closed line"
assert_eq "$("$ROOST" events --pane %901 | fields | grep '^closed|')" "closed|working|null|null|unknown" \
  "...from the pane's last state, not the fan-out's (unknown: a run by hand has no evidence)"
assert_eq "$("$ROOST" events --pane %901 | field window | grep -c '@901')" "2" \
  "...naming the window from the pane's own line"
assert_eq "$("$ROOST" events --pane %902 | fields | grep -c '^closed|')" "1" \
  "closed, then fanout-gone: no second closed line, on two runs"
assert_eq "$("$ROOST" events --pane %903 | fields | grep -c '^closed|')" "1" \
  "control: a pane with no fan-out line gets its closed line"
assert_eq "$("$ROOST" events --pane %904 | fields | grep -c '^closed|')" "1" \
  "a pane whose only line is fanout-add (a real window) gets exactly one closed line"
assert_eq "$("$ROOST" events --pane %904 | field window | tail -n 1)" "@904" \
  "...naming that window"

# --- 7d. why a pane closed (#340) -------------------------------------------------

# The `reason` of a closed line says how the pane went. Every value comes from
# evidence kept before any background run starts, because the runs race: for a
# program exiting alone in its window, window-unlinked's run took the lock
# before pane-exited's in 22 of 60 tries on tmux 3.6 (5 of 60 on 3.4). Each
# check below has a control: a twin closed another way, which must read
# differently.

# reason_of PANE -> the reason on PANE's closed line, waiting (bounded by the
# clock, #318) until there is one. "NONE" when none came in five seconds.
reason_of() {
  local end=$(( $(date +%s) + 5 )) r
  while :; do
    r="$("$ROOST" events --pane "$1" | fields | grep '^closed|' | tail -n 1)"
    [ -n "$r" ] && { printf '%s\n' "${r##*|}"; return 0; }
    [ "$(date +%s)" -lt "$end" ] || { echo NONE; return 0; }
    sleep 0.1
  done
}
# A stand-in agent, as in tests/test-close.sh: it badges itself through the
# real hook, then waits for lines. `exit` leaves on /exit; `ignore` never does.
cat > "$work/agent" <<EOS
#!/bin/sh
"$HOOK" working </dev/null
printf '{"last_assistant_message":"HI"}' | "$HOOK" done --stop-hook
echo READY
while IFS= read -r line; do
  case "\$line" in /exit) [ "\$1" = exit ] && exit 0 ;; esac
done
EOS
chmod +x "$work/agent"
# settle PANE: bounded wait until the stand-in is up and badged done.
settle() {
  local end=$(( $(date +%s) + 10 ))
  until tmux -S "$s" capture-pane -p -t "$1" 2>/dev/null | grep -q READY \
    && [ "$(tmux -S "$s" display -p -t "$1" '#{@agent_state}')" = done ]; do
    [ "$(date +%s)" -lt "$end" ] || return 1
    sleep 0.1
  done
}
# agent_win MODE: a window whose pane IS the stand-in (`roost spawn NAME CMD`).
agent_win() {
  local p
  p="$(tmux -S "$s" new-window -d -P -F '#{pane_id}' "exec /bin/sh $work/agent $1")"
  tmux -S "$s" set-option -p -t "$p" @roost-harness claude
  settle "$p" || { printf '  FAIL: a stand-in never settled\n' >&2; }
  printf '%s' "$p"
}
# agent_shell: a window running a shell, with the stand-in as its job.
agent_shell() {
  local p
  p="$(tmux -S "$s" new-window -d -P -F '#{pane_id}' 'ENV= HISTFILE=/dev/null exec /bin/sh -i')"
  tmux -S "$s" set-option -p -t "$p" @roost-harness claude
  sleep 0.3
  tmux -S "$s" send-keys -t "$p" "$work/agent exit" Enter
  settle "$p" || { printf '  FAIL: a stand-in never settled\n' >&2; }
  printf '%s' "$p"
}

# The panes inherit the server's environment: check one, so nothing here runs
# against a real home (the brief's rule, and AGENTS.md §8).
penv="$(tmux -S "$s" new-window -d -P -F '#{pane_id}' "env > $work/pane-env; exec sleep 30")"
end=$(( $(date +%s) + 5 )); until [ -s "$work/pane-env" ] || [ "$(date +%s)" -ge "$end" ]; do sleep 0.1; done
assert_eq "$(grep -E '^(HOME|ROOST_RECORD_DIR)=' "$work/pane-env" | grep -vc "=$work/")" "0" \
  "(setup) a pane's HOME and ROOST_RECORD_DIR are under this run's temp folder"
tmux -S "$s" kill-pane -t "$penv"

# `roost close` of an agent that is the pane's own process: the agent leaves
# after /exit, so the hook that fires is pane-exited. The intent file close
# wrote first wins over that.
pa="$(agent_win exit)"; require_pane "$pa" "pa"
"$ROOST" close "$pa" > /dev/null 2>&1
assert_eq "$(reason_of "$pa")" "roost close" "roost close of an agent that is the pane's process: reason 'roost close'"
[ ! -e "$EVDIR/why/$boot.${pa#%}" ]; assert_true $? "...and its intent file is used up"
pb="$(agent_win exit)"; require_pane "$pb" "pb"
tmux -S "$s" send-keys -t "$pb" /exit Enter
assert_eq "$(reason_of "$pb")" "exited" "control: the same agent leaving on its own: reason exited"

# `roost close` of an agent that runs under a shell: the agent leaves, the shell
# stays, and close kills the pane, so the hook is after-kill-pane.
pc="$(agent_shell)"; require_pane "$pc" "pc"
"$ROOST" close "$pc" > /dev/null 2>&1
assert_eq "$(reason_of "$pc")" "roost close" "roost close of an agent under a shell: reason 'roost close'"
pd="$(agent_shell)"; require_pane "$pd" "pd"
tmux -S "$s" kill-pane -t "$pd"
assert_eq "$(reason_of "$pd")" "kill-pane" "control: the same shape by tmux kill-pane: reason kill-pane"

# --force on a working split.
pe="$(tmux -S "$s" split-window -d -t "$p1" -P -F '#{pane_id}' 'ENV= exec /bin/sh')"; require_pane "$pe" "pe"
hook "$pe" working
"$ROOST" close --force "$pe" > /dev/null 2>&1
assert_eq "$(reason_of "$pe")" "roost close --force" "roost close --force of a working split: reason 'roost close --force'"
pf="$(tmux -S "$s" split-window -d -t "$p1" -P -F '#{pane_id}' 'ENV= exec /bin/sh')"; require_pane "$pf" "pf"
hook "$pf" working
tmux -S "$s" kill-pane -t "$pf"
assert_eq "$(reason_of "$pf")" "kill-pane" "control: a working split by tmux kill-pane: reason kill-pane"

# A close that gives up leaves no claim: its intent file is there while it
# waits, and gone once it has timed out. The pane closed later reads as what
# closed it.
pg="$(agent_win ignore)"; require_pane "$pg" "pg"
"$ROOST" close "$pg" 2 > /dev/null 2>&1 &
cpid=$!
end=$(( $(date +%s) + 5 )); until [ -e "$EVDIR/why/$boot.${pg#%}" ] || [ "$(date +%s)" -ge "$end" ]; do sleep 0.05; done
[ -e "$EVDIR/why/$boot.${pg#%}" ]; assert_true $? "control: a close that is still waiting has its intent file"
wait "$cpid"; rc=$?
assert_eq "$rc" "1" "(setup) a close the agent ignores times out"
[ ! -e "$EVDIR/why/$boot.${pg#%}" ]; assert_true $? "a close that timed out takes its intent file back"
tmux -S "$s" kill-pane -t "$pg"
assert_eq "$(reason_of "$pg")" "kill-pane" "...so the later kill-pane reads kill-pane, not roost close"

# Twenty programs exiting, each alone in its window: pane-exited and
# window-unlinked race every time, and every line must still read exited.
ex=""
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  q="$(tmux -S "$s" new-window -d -P -F '#{pane_id}' 'ENV= exec /bin/sh')"
  hook "$q" working
  ex="$ex $q"
done
for q in $ex; do tmux -S "$s" respawn-pane -k -t "$q" 'exit 0' 2>/dev/null || true; done
got=""; for q in $ex; do got="$got $(reason_of "$q")"; done
assert_eq "$got" "$(for q in $ex; do printf ' exited'; done)" \
  "twenty own-window exits, all exited, whichever run took the lock first"

# The evidence itself, on fixture lines for panes that are not on the server,
# by a run with the arguments a hook gives. Deterministic: no race involved.
fo_line %911 @911 state null working
fo_line %912 @912 state null working
fo_line %913 @913 state null working
fo_line %914 @914 state null working
"$ROOST" events --reconcile "$s" "$boot" --kill window-unlinked --ids-before "x%0 %913 " --ids-after "x%0 " --exited "x%911 %5 "
assert_eq "$("$ROOST" events --pane %911 | fields | tail -n 1)" "closed|working|null|null|exited" \
  "a pane in --exited (set in pane-exited's slot) reads exited, though another hook's run wrote it"
assert_eq "$("$ROOST" events --pane %913 | fields | tail -n 1)" "closed|working|null|null|kill-window" \
  "a pane in window-unlinked's kill difference reads kill-window"
assert_eq "$("$ROOST" events --pane %912 | fields | grep -c '^closed|')" "0" \
  "control: a gone pane in no list is left by a run from a hook: its own hook's run carries its evidence"
assert_eq "$("$ROOST" events --pane %914 | fields | grep -c '^closed|')" "0" \
  "...and %914 too: --ids-after naming nothing new is no difference for a pane in neither list"
"$ROOST" events --reconcile "$s" "$boot"
assert_eq "$("$ROOST" events --pane %912 | fields | tail -n 1)" "closed|working|null|null|unknown" \
  "a run with no evidence of its own (typed by hand) writes it, as unknown"
fo_line %915 @915 state null working
fo_line %916 @916 state null working
bash -c '. "$1"; roost_events_close_intent "$2" %915 "roost close --force"' _ "$LIB" "$boot"
"$ROOST" events --reconcile "$s" "$boot" --kill after-kill-pane --ids-before "x%915 %916 " --ids-after "x"
assert_eq "$("$ROOST" events --pane %915 | fields | tail -n 1)" "closed|working|null|null|roost close --force" \
  "an intent file wins over the kill difference: close killed it"
assert_eq "$("$ROOST" events --pane %916 | fields | tail -n 1)" "closed|working|null|null|kill-pane" \
  "control: its twin in the same difference with no intent reads kill-pane"
# A file in why/ holding anything but a known value is not believed: it could
# be any text, and a reason never carries free text.
fo_line %917 @917 state null working
mkdir -p "$EVDIR/why"; printf 'run rm -rf now\n' > "$EVDIR/why/$boot.917"
"$ROOST" events --reconcile "$s" "$boot"
assert_eq "$("$ROOST" events --pane %917 | fields | tail -n 1)" "closed|working|null|null|unknown" \
  "a why/ file with an unknown value is ignored"
# The exited list is cut at 64 bytes in the server (#{=64:...}), so its last
# word may be a cut id: %905 from %9050. It is dropped when the list is at its
# bound. The list here is exactly what the hook builds: the newest id, a
# space, then the old list's first 64 bytes.
fo_line %905 @905 state null working
exold="%9000 %9001 %9002 %9003 %9004 %9005 %9006 %9007 %9008 %9009 %9050 "
cut="x%9100 ${exold:0:64}"
assert_eq "${cut##* }" "%905" "(setup) the cut list ends in a cut id"
"$ROOST" events --reconcile "$s" "$boot" --kill window-unlinked --ids-before "x" --ids-after "x" --exited "$cut"
assert_eq "$("$ROOST" events --pane %905 | fields | grep -c '^closed|')" "0" \
  "a list cut at its bound drops its last word, so %905 is not read as exited"
fo_line %906 @906 state null working
"$ROOST" events --reconcile "$s" "$boot" --kill window-unlinked --ids-before "x" --ids-after "x" --exited "x%9100 %906 "
assert_eq "$("$ROOST" events --pane %906 | fields | tail -n 1)" "closed|working|null|null|exited" \
  "control: a short list keeps its last word"
# A hook from a newer roost may pass a flag this one does not know: ignored,
# and the run still writes.
fo_line %918 @918 state null working
"$ROOST" events --reconcile "$s" "$boot" --made-up x --kill after-kill-pane --ids-before "x%918 " --ids-after "x"
assert_eq "$("$ROOST" events --pane %918 | fields | tail -n 1)" "closed|working|null|null|kill-pane" \
  "an unknown --reconcile flag is skipped, and the rest are read"

# The server gone: every candidate of its boot is gone, and nothing else is
# known. A boot key of its own, so the live panes above are not touched.
gboot="1789000000-77"
bash -c '. "$1"; roost_events_write "$2"' _ "$LIB" \
  "{\"schema\":1,\"ts\":1,\"server\":\"$gboot\",\"pane\":\"%3\",\"window\":\"@3\",\"session_id\":null,\"event\":\"state\",\"from\":null,\"to\":\"working\",\"turn\":1,\"reason\":\"\"}"
bash -c '. "$1"; roost_events_write "$2"' _ "$LIB" \
  "{\"schema\":1,\"ts\":1,\"server\":\"$gboot\",\"pane\":\"%4\",\"window\":\"@3\",\"session_id\":null,\"event\":\"state\",\"from\":null,\"to\":\"working\",\"turn\":1,\"reason\":\"\"}"
"$ROOST" events --reconcile "$work/no-server" "$gboot" %4
assert_eq "$(cat "$EVDIR"/[0-9]* | grep "\"server\":\"$gboot\"" | grep '"event":"closed"' | python3 -c '
import sys, json
for l in sys.stdin:
    d = json.loads(l); print(d["pane"] + "=" + d["reason"])' | sort | tr '\n' ' ')" "%3=server-gone %4=exited " \
  "a server that is gone: server-gone, and control: the pane pane-exited named still reads exited"

# A removal that runs no hook of its own (review round 1): respawn-window -k
# on a split window takes the extra panes and fires nothing for them, so no
# run ever carries their evidence. A run from a hook skips such a pane only
# for a while: it notes when it first saw it gone, and once that is
# ROOST_EVENTS_GRACE seconds ago (10 by default, 2 here, set in the server so
# its hooks' runs see it), the next run writes it as unknown.
tmux -S "$s" set-environment -g ROOST_EVENTS_GRACE 2
wr="$(tmux -S "$s" new-window -d -P -F '#{window_id}' 'ENV= exec /bin/sh')"
pr="$(tmux -S "$s" split-window -d -t "$wr" -P -F '#{pane_id}' 'ENV= exec /bin/sh')"; require_pane "$pr" "pr"
hook "$pr" working
tmux -S "$s" respawn-window -k -t "$wr" 'ENV= exec /bin/sh'
tmux -S "$s" list-panes -a -F '#{pane_id}' | grep -qx "$pr"; assert_eq "$?" "1" "(setup) respawn-window -k removed the split pane"
pu="$(new_pane)"; hook "$pu" working; tmux -S "$s" kill-pane -t "$pu"
assert_eq "$(reason_of "$pu")" "kill-pane" "(setup) an unrelated close ran its check"
assert_eq "$("$ROOST" events --pane "$pr" | fields | grep -c '^closed|')" "0" \
  "control: a pane gone with no hook of its own gets no line inside the bound"
[ -f "$EVDIR/why/$boot.${pr#%}.seen" ]; assert_true $? "...and the run noted when it first saw it gone"
sleep 3
pu="$(new_pane)"; hook "$pu" working; tmux -S "$s" kill-pane -t "$pu"
assert_eq "$(reason_of "$pu")" "kill-pane" "(setup) a second unrelated close ran its check"
assert_eq "$("$ROOST" events --pane "$pr" | fields | tail -n 1)" "closed|working|null|null|unknown" \
  "past the bound, the next close's run writes it, as unknown: no gone pane goes without a line"
[ ! -e "$EVDIR/why/$boot.${pr#%}.seen" ]; assert_true $? "...and the note is used up"
tmux -S "$s" set-environment -gu ROOST_EVENTS_GRACE

# Every closed line in the log carries a value from the fixed list, and the
# schema is still 1. No free text, so no prompt or reply text, can get in.
bad="$(cat "$EVDIR"/[0-9]* | python3 -c '
import sys, json, re
ok = re.compile(r"^(roost close|roost close --force|exited|kill-pane|kill-window|kill-session|server-gone|unknown)$")
for l in sys.stdin:
    d = json.loads(l)
    if d["schema"] != 1: print("schema", d["schema"])
    if d["event"] == "closed" and d["ts"] != 1 and not ok.match(d["reason"]): print(repr(d["reason"]))')"
assert_eq "$bad" "" "every closed reason roost wrote is from the fixed list, and schema is 1 (ts 1: a fixture's own line)"

# why/ files are swept when a segment rotates: one older than a day goes, a
# fresh one stays. A small log of its own, so a rotation comes on the 2nd line.
gc="$work/gc-log"
ROOST_EVENTS="$gc" bash -c '. "$1"; roost_events_write "$2"' _ "$LIB" "$(line_n 1)"
mkdir -p "$gc/why"; : > "$gc/why/1-1.1"; : > "$gc/why/1-1.2"; touch -t 202001010000 "$gc/why/1-1.1"
ROOST_EVENTS="$gc" ROOST_EVENTS_KEEP=4 bash -c '. "$1"; roost_events_write "$2"; roost_events_write "$2"' _ "$LIB" "$(line_n 2)"
[ ! -e "$gc/why/1-1.1" ]; assert_true $? "a why/ file older than a day is swept at rotation"
[ -e "$gc/why/1-1.2" ]; assert_true $? "control: a fresh one stays"
# The sweep takes only roost's own names, directly in why/ (review round 1):
# a ROOST_EVENTS folder can be one a person already keeps files in.
mkdir -p "$gc/why/user-notes"
: > "$gc/why/user-notes/readme.txt"; : > "$gc/why/notes.txt"; : > "$gc/why/1-1.3.seen"; : > "$gc/why/user-notes/1-1.4"
touch -t 202001010000 "$gc/why/user-notes/readme.txt" "$gc/why/notes.txt" "$gc/why/1-1.3.seen" "$gc/why/user-notes/1-1.4"
ROOST_EVENTS="$gc" ROOST_EVENTS_KEEP=4 bash -c '. "$1"; roost_events_write "$2"' _ "$LIB" "$(line_n 3)"
[ -e "$gc/why/user-notes/readme.txt" ]; assert_true $? "an old file in a folder under why/ survives a rotation"
[ -e "$gc/why/user-notes/1-1.4" ]; assert_true $? "...even one with roost's name shape: the sweep does not go down"
[ -e "$gc/why/notes.txt" ]; assert_true $? "...and so does an old why/notes.txt, not a name roost writes"
[ ! -e "$gc/why/1-1.3.seen" ]; assert_true $? "control: an old note of roost's own goes"

# The close check never makes a log. A run still waiting when the log is
# removed (forget --all) would otherwise bring it back with its own lines.
ROOST_EVENTS="$work/no-log" bash -c '. "$1"; roost_events_write "$2" nocreate' _ "$LIB" "$(line_n 1)"
[ ! -e "$work/no-log" ]; assert_true $? "a write that may not create leaves a missing log missing"

# --- 7e. exit status of a roost command pane (#360) ---------------------------
#
# Hold each program in its own shell until the log knows the pane. send-keys
# addresses only this test's socket, and each wait has a wall-clock bound.
exit_fields() {
  local p="$1" end=$((SECONDS + 5)) got
  while :; do
    got="$("$ROOST" events --pane "$p" | python3 -c '
import json, sys
for line in sys.stdin:
    row = json.loads(line)
    if row["event"] == "closed":
        print("|".join(json.dumps(row.get(k, "MISSING")) for k in ("reason", "exit_status", "exit_signal")))
')"
    [ -z "$got" ] || { printf '%s\n' "$got"; return; }
    [ "$SECONDS" -lt "$end" ] || { echo NONE; return; }
    sleep 0.1
  done
}
exit_ready() {
  local end=$((SECONDS + 5))
  until tmux -S "$s" capture-pane -p -t "$1" 2>/dev/null | grep -q EXIT_READY; do
    [ "$SECONDS" -lt "$end" ] || return 1
    sleep 0.05
  done
  hook "$1" working
}
exit_dead() {
  local end=$((SECONDS + 5))
  until [ "$(tmux -S "$s" display -p -t "$1" '#{pane_dead}')" = 1 ]; do
    [ "$SECONDS" -lt "$end" ] || return 1
    sleep 0.05
  done
}
# A single string exercises native tmux's command parsing. An argv through
# roost split below checks the other form. The noninteractive pane shell
# takes a single action from its terminal and receives TERM normally.
cat > "$work/exit-command" <<'EOF'
printf 'EXIT_READY\n'
IFS= read -r ending
case "$ending" in
  0|3) exit "$ending" ;;
  TERM) kill -TERM "$$" ;;
esac
EOF
exit_cmd="exec /bin/sh '$work/exit-command'"
exit_split() { as_pane "$p1" "$ROOST" split /bin/sh "$work/exit-command"; }
exit_end() { tmux -S "$s" send-keys -t "$1" "$2" Enter; }
assert_native_exit() {
  local p="$1" ending="$2" label="$3"
  require_pane "$p" "$label"
  exit_ready "$p" || exit 1
  assert_eq "$(tmux -S "$s" display -p -t "$p" '#{@roost-reap}|#{remain-on-exit}')" '|off' \
    "$label uses native exit handling without a reap mark"
  exit_end "$p" "$ending"
  assert_eq "$(exit_fields "$p")" '"exited"|null|null' "$label reports exited with null exit fields"
}

# Select the cases from the running server's version, independently of the
# capability option under test. A gate that is always on or always off fails.
tmux_version="$(tmux -S "$s" display-message -p '#{version}')"
if [[ ! "${tmux_version#next-}" =~ ^([0-9]+)[.]([0-9]+) ]]; then
  printf '  FAIL: cannot parse tmux version %s for the exit tests\n' "$tmux_version"
  exit 1
fi
tmux_major=${BASH_REMATCH[1]}
tmux_minor=${BASH_REMATCH[2]}

# Spawning through roost allocates stable pane IDs in state. Keep those
# allocations out of the canary the events tests check below.
saved_state="$XDG_STATE_HOME"
export XDG_STATE_HOME="$work/exit-state"
tmux -S "$s" set-environment -g XDG_STATE_HOME "$XDG_STATE_HOME"
if (( tmux_major > 3 || (tmux_major == 3 && tmux_minor >= 6) )); then
  assert_eq "$(tmux -S "$s" show-options -gqv @roost-reap-supported)" 1 \
    "tmux $tmux_version (3.6+): runs the exit-status and reaping cases"
  export ROOST_SHAPE_DIR="$work/exit-shapes"
  tmux -S "$s" set-environment -g ROOST_SHAPE_DIR "$ROOST_SHAPE_DIR"
  xp="$(as_pane "$p1" "$ROOST" spawn exit-zero "$exit_cmd")"; require_pane "$xp" "exit-zero"
  exit_ready "$xp" || exit 1
  "$ROOST" save >/dev/null 2>"$work/exit-save.err" || { cat "$work/exit-save.err" >&2; exit 1; }
  exit_end "$xp" 0
  assert_eq "$(exit_fields "$xp")" '"exited"|0|null' "roost spawn reports a successful exit"
  shape_dir="$(find "$ROOST_SHAPE_DIR" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
  end=$((SECONDS + 7))
  while [ "$SECONDS" -lt "$end" ]; do
    [ -f "$shape_dir/closed/$boot/died.${xp#%}" ] &&
      [ -n "$(grep -Fx "id $p1" "$shape_dir/shape" 2>/dev/null)" ] &&
      ! grep -Fxq "id $xp" "$shape_dir/shape" && break
    sleep 0.05
  done
  shape_result=0
  [ -f "$shape_dir/closed/$boot/died.${xp#%}" ] &&
    grep -Fxq "id $p1" "$shape_dir/shape" 2>/dev/null &&
    ! grep -Fxq "id $xp" "$shape_dir/shape" || shape_result=1
  assert_true "$shape_result" "the death note names the reaped pane and the newest shape keeps only its surviving twin"
  export ROOST_SHAPE_DIR=""
  tmux -S "$s" set-environment -g ROOST_SHAPE_DIR ""

  xp="$(exit_split)"; require_pane "$xp" "exit-three"
  exit_ready "$xp" || exit 1
  exit_end "$xp" 3
  assert_eq "$(exit_fields "$xp")" '"exited"|3|null' "roost split reports non-zero status"

  xp="$(exit_split)"; require_pane "$xp" "exit-term"
  exit_ready "$xp" || exit 1
  exit_end "$xp" TERM
  assert_eq "$(exit_fields "$xp")" '"exited"|null|"TERM"' "signal exits report a signal name and no status"

  # In a burst, reaping one window can unset the default target of another
  # pane-died hook already in the queue. The hook must use its own %N.
  xpa="$(as_pane "$p1" "$ROOST" spawn burst-zero "$exit_cmd")"; require_pane "$xpa" "burst-zero"
  xpb="$(as_pane "$p1" "$ROOST" spawn burst-three "$exit_cmd")"; require_pane "$xpb" "burst-three"
  xpc="$(as_pane "$p1" "$ROOST" spawn burst-term "$exit_cmd")"; require_pane "$xpc" "burst-term"
  exit_ready "$xpa" && exit_ready "$xpb" && exit_ready "$xpc" || exit 1
  tmux -S "$s" send-keys -t "$xpa" 0 Enter \; \
    send-keys -t "$xpb" 3 Enter \; send-keys -t "$xpc" TERM Enter
  assert_eq "$(exit_fields "$xpa")
$(exit_fields "$xpb")
$(exit_fields "$xpc")" '"exited"|0|null
"exited"|3|null
"exited"|null|"TERM"' "simultaneous window exits each report their own status or signal once"

  xp="$(exit_split)"; require_pane "$xp" "explicit kill"
  exit_ready "$xp" || exit 1
  assert_eq "$(tmux -S "$s" display -p -t "$xp" '#{@roost-reap}:#{remain-on-exit}:#{remain-on-exit-format}')" '1:on:' "roost marks and arms the command before it runs"
  tmux -S "$s" kill-pane -t "$xp"
  assert_eq "$(exit_fields "$xp")" '"kill-pane"|null|null' "explicit kill of a marked pane has no exit evidence"

  xp="$(exit_split)"; require_pane "$xp" "failed remain-on-exit"
  exit_ready "$xp" || exit 1
  "$ROOST" events --reconcile "$s" "$boot" "$xp" --reaped x3:
  [ ! -e "$EVDIR/why/$boot.${xp#%}.exit" ]; assert_true $? "exit evidence for a live pane is refused"
  # In-place resume takes ownership of remain-on-exit even on an existing
  # pane started by roost. Its non-zero exit must remain available to revive.
  tmux -S "$s" set-option -p -t "$xp" remain-on-exit failed
  exit_end "$xp" 3
  exit_dead "$xp"; assert_true $? "a failed resume is still held dead"
  tmux -S "$s" respawn-pane -k -t "$xp" "$exit_cmd"
  exit_ready "$xp" || exit 1
  tmux -S "$s" kill-pane -t "$xp"
  assert_eq "$(exit_fields "$xp")" '"kill-pane"|null|null' "killing a respawned program in the same pane has no stale exit evidence"

  tmux -S "$s" set-option -gw remain-on-exit on
  xp="$(exit_split)"; require_pane "$xp" "inherited remain-on-exit"
  exit_ready "$xp" || exit 1
  exit_end "$xp" 3
  exit_dead "$xp"; assert_true $? "a roost command inherits the user's remain-on-exit setting"
  tmux -S "$s" kill-pane -t "$xp"
  tmux -S "$s" set-option -gw remain-on-exit off

  # Simulate a binary upgrade against old hooks. Disable the reap capability
  # and slot after the supported cases so an old server still uses pane-exited.
  tmux -S "$s" set-option -gu @roost-reap-supported
  tmux -S "$s" set-hook -gu 'pane-died[98]'
  assert_native_exit "$(exit_split)" 3 "tmux $tmux_version with old hooks"
  tmux -S "$s" source-file "$HERE/tmux/roost.conf"
else
  assert_eq "$(tmux -S "$s" show-options -gqv @roost-reap-supported)" "" \
    "tmux $tmux_version (before 3.6): runs the native exit cases"
  assert_native_exit "$(as_pane "$p1" "$ROOST" spawn exit-zero "$exit_cmd")" 0 "tmux $tmux_version spawn exit 0"
  assert_native_exit "$(exit_split)" 3 "tmux $tmux_version split exit 3"
  assert_native_exit "$(exit_split)" TERM "tmux $tmux_version split TERM"
fi
export XDG_STATE_HOME="$saved_state"

xp="$(tmux -S "$s" split-window -d -t "$p1" -P -F '#{pane_id}' "$exit_cmd")"; require_pane "$xp" "plain split"
exit_ready "$xp" || exit 1
tmux -S "$s" set-option -p -t "$xp" remain-on-exit on
exit_end "$xp" 3
exit_dead "$xp"; assert_true $? "a user's plain split with remain-on-exit on keeps its dead pane"
tmux -S "$s" kill-pane -t "$xp"
assert_eq "$(exit_fields "$xp")" '"kill-pane"|null|null' "removing an unmarked dead pane reports the explicit kill"

# --- 8. --follow prints new lines, sleeps, and ends with its server ---------------

# A sleep shim first on the follower's PATH counts its polls. CPU time cannot
# show a spin: a loop with no pause spends its time in forked tmux and wc,
# which ps does not count for the parent.
shim="$work/shim"; mkdir -p "$shim"
real_sleep="$(command -v sleep)"
printf '#!/bin/sh\necho x >> "%s"\nexec "%s" "$@"\n' "$work/polls" "$real_sleep" > "$shim/sleep"
chmod +x "$shim/sleep"; : > "$work/polls"
PATH="$shim:$PATH" "$ROOST" events --follow > "$work/follow" 2> "$work/follow-err" &
follow_pid=$!
hook "$p4" idle
k=0; while [ "$k" -lt 50 ] && ! grep -q '"to":"idle"' "$work/follow"; do sleep 0.1; k=$((k + 1)); done
assert_eq "$(fields < "$work/follow" | tail -n 1)" "state|working|idle|1|" "--follow prints a line written after it started"
n0="$(wc -l < "$work/polls")"
sleep 3
polls=$(( $(wc -l < "$work/polls") - n0 ))
[ "$polls" -ge 3 ] && [ "$polls" -le 12 ]; r=$?
assert_true "$r" "--follow does not spin: it slept $polls times in ~3 s (want 3 to 12)"
tmux -S "$s" kill-server 2>/dev/null
k=0; while [ "$k" -lt 50 ] && kill -0 "$follow_pid" 2>/dev/null; do sleep 0.1; k=$((k + 1)); done
kill -0 "$follow_pid" 2>/dev/null; assert_eq "$?" 1 "--follow exits when its server is gone"
# A follower that did not end is killed before the wait, so a regression fails
# here instead of hanging the suite.
kill -0 "$follow_pid" 2>/dev/null && kill "$follow_pid" 2>/dev/null
wait "$follow_pid"; rc=$?; follow_pid=""
assert_eq "$rc" 0 "...at exit 0"
assert_contains "$(cat "$work/follow-err")" "stopped" "...and says the server stopped"
"$ROOST" events > /dev/null 2> "$work/err"; rc=$?
assert_eq "$rc" 2 "roost events with no server running exits 2"

# --- 9. nothing reached the real home ---------------------------------------------

assert_eq "$(find "$HOME" "$XDG_STATE_HOME" -mindepth 1 2>/dev/null | head -1)" "" \
  "nothing was written under HOME or XDG_STATE_HOME"
