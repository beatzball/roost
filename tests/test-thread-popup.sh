#!/usr/bin/env bash
# tests/test-thread-popup.sh — `prefix t` (#451): the popup of the threads
# between panes, scripts/roost-threads. The rows, the preview and the pane that
# Enter goes to are asked of the script's own helper modes. Then the popup
# itself runs, once with a stand-in fzf and once with the real one, on a
# private server with a client attached.
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOST="$HERE/bin/roost"
POPUP="$HERE/scripts/roost-threads"

work="$(mktemp -d /tmp/amx.XXXX)"; sock="$work/roost"
trap 'roost_test_nested_teardown; tmux -S "$work/roost" kill-server 2>/dev/null; rm -rf "$work"' EXIT
export HOME="$work/home" XDG_CONFIG_HOME="$work/config" XDG_DATA_HOME="$work/data" XDG_STATE_HOME="$work/state"
export COPILOT_HOME="$work/copilot" CODEX_HOME="$work/codex" PI_CODING_AGENT_DIR="$work/pi"
export CLAUDE_SETTINGS="$work/claude/settings.json" CLAUDE_CONFIG_DIR="$work/claude"
export OPENCODE_CONFIG_DIR="$work/opencode" ROOST_SOCKET="$sock" ROOST_NO_SHIM=1
export ROOST_RECORD_DIR="$work/records" ROOST_EVENTS="$work/events" ROOST_FANOUT_DIR="$work/fanouts"
export ROOST_THREADS_SOCK="$sock"
unset TMUX TMUX_PANE ZDOTDIR ROOST_RECORD_DAYS ROOST_RECORD_KEEP NO_COLOR FZF_DEFAULT_OPTS FZF_DEFAULT_OPTS_FILE FZF_PREVIEW_COLUMNS
mkdir -p "$HOME"
T() { tmux -S "$sock" "$@"; }
. "$HERE/scripts/lib/roost-pane-id.sh"
esc="$(printf '\033')" tab="$(printf '\t')"
real_python="$(command -v python3)" real_fzf="$(command -v fzf || true)"

[ -x "$POPUP" ]; assert_true $? "the script is there and can run"

# --- a stand-in fzf -----------------------------------------------------------
# It writes down what it was given, and answers with the next line of
# $work/answers: `@esc`, or a word that the chosen row holds.
mkdir -p "$work/fz" "$work/nothing"
cat > "$work/fz/fzf" <<SH
#!/bin/sh
case "\$*" in *--filter*) exit "\${FZF_PROBE:-1}" ;; esac
echo call >> "$work/calls"
cat > "$work/given"
echo "\$SHELL" > "$work/shell"
printf '%s\n' "\$@" > "$work/args.\$(wc -l < "$work/calls" | tr -d ' ')"
n="\$(head -n 1 "$work/answers")"
sed 1d "$work/answers" > "$work/answers.new"; mv "$work/answers.new" "$work/answers"
[ "\$n" != @esc ] && [ -n "\$n" ] || exit 130
echo "\${TYPED-typed}"
grep -m1 -e "\$n" "$work/given"
SH
chmod +x "$work/fz/fzf"
# fake ANSWER... — run the whole popup against it. $out and $calls after it.
fake() {
  rm -f "$work"/args.*; : > "$work/calls"
  printf '%s\n' "$@" > "$work/answers"
  out="$(PATH="$work/fz:$PATH" "$POPUP" 2>&1)"; rc=$?
  calls="$(wc -l < "$work/calls" | tr -d ' ')"
}

# --- before there is anything to show -----------------------------------------
T -f /dev/null new-session -d -s api -x 160 -y 40 'exec cat'
assert_eq "$("$POPUP" --rows)" "" "no messages, no rows"
fake @esc
assert_eq "$rc $calls" "0 0" "with no messages no list opens"
assert_contains "$out" "no messages between panes yet" "and it says so"
assert_contains "$out" "roost send NAME TEXT" "and how to get some"
test -s "$ROOST_RECORD_DIR/messages-since"; assert_true $? "the first popup of a new install sets the cutoff"
out="$(ROOST_RECORD_DIR="" PATH="$work/fz:$PATH" "$POPUP" 2>&1)"
assert_contains "$out" "no record directory" "records are off"
# PATH is ONLY an empty directory, as in tests/test-switcher.sh.
out="$(PATH="$work/nothing" "$BASH" "$POPUP" 2>&1)"; rc=$?
assert_eq "$rc" 0 "no fzf is not a failure"
assert_contains "$out" "roost: install fzf to" "no fzf says what the switcher says"
mkdir "$work/nopy"
printf '#!/bin/sh\nexit 1\n' > "$work/nopy/python3"; chmod +x "$work/nopy/python3"
out="$(PATH="$work/nopy:$work/fz:$PATH" "$POPUP" 2>&1)"
assert_contains "$out" "needs Python 3" "no Python says so"

# --- four panes, and records made by hand --------------------------------------
pane() { T new-window -dP -F '#{pane_id}' -t api: 'exec cat'; }
boot="$(T display -p '#{start_time}-#{pid}')"
a="$(pane)" c="$(pane)" d="$(pane)"
# In another session, not in its first window, and not the active pane there:
# Enter has to take the client all the way.
T new-session -d -s web -x 160 -y 40 'exec cat'
b="$(T new-window -dP -F '#{pane_id}' -t web: 'exec cat')"
T split-window -t "$b" 'exec cat'
name() { roost_pane_id_ensure T "$1" "" "$boot"; }
name "$a"; ai="$ROOST_PANE_ID"; name "$b"; bi="$ROOST_PANE_ID"; name "$c"; ci="$ROOST_PANE_ID"
an="$(T show -pqvt "$a" @roost-nick)" bn="$(T show -pqvt "$b" @roost-nick)" cn="$(T show -pqvt "$c" @roost-nick)"
[ -n "$an" ] && [ -n "$bn" ] && [ -n "$cn" ]; assert_true $? "the panes have names"
T kill-pane -t "$c"

# put DIR N SECONDS-AGO FROM TO AFTER_TURN [kept] < TEXT — one message.
# answer DIR N SECONDS-AGO [SENT_BY] < TEXT — one reply, or one old turn.
cat > "$work/put.py" <<'PY'
import os, pathlib, sys, time
what, d, n, ago, *rest = sys.argv[1:]
d, name, at = pathlib.Path(d), "%06d" % int(n), int(time.time()) - int(ago)
(d / "messages").mkdir(parents=True, exist_ok=True)
(d / "replies").mkdir(exist_ok=True)
(d / "schema").write_text("1\n")
body = sys.stdin.buffer.read()
def write(path, data, at=at):
    path.write_bytes(data)
    os.utime(str(path), (at, at))
if what == "put":
    sender, to, after, *kept = rest
    head = "schema 1\nat %d\nfrom %s\nto %s\nto_session api\nstate done\nafter_turn %s\nbytes %d\n%s\n" % (
        at, sender, to, after, len(body), "kept 0\n" if kept else "")
    write(d / "messages" / name, head.encode() + (b"" if kept else body))
else:
    write(d / "replies" / name, body)
    if rest:
        write(d / "replies" / (name + ".sent_by"), rest[0].encode(), at - 60)
PY
put() { python3 -I "$work/put.py" put "$@"; }
answer() { python3 -I "$work/put.py" answer "$@"; }
R="$ROOST_RECORD_DIR/$boot"
bd="$R/${b#%}" ad="$R/${a#%}"
rows() { rows="$("$POPUP" --rows)"; }
# key WORD — the key of the one row that holds WORD.
key() { printf '%s\n' "$rows" | grep -e "$1" | cut -f1; }

printf 'run the tests\nall of them' | put "$bd" 1 500 "pane:$ai" "$bi" 0
rows
k="$(key "$an")"
assert_eq "$(printf '%s\n' "$rows" | wc -l | tr -d ' ')" 1 "one row for one thread"
assert_contains "$rows" "$bn" "a row has both names"
assert_contains "$rows" "run the tests all of them" "and the newest text, in one line"
assert_eq "$("$POPUP" --target "$k")" "$a" "the sender spoke last"
printf 'all pass\nDONE' | answer "$bd" 1 400
assert_eq "$("$POPUP" --target "$k")" "$b" "a reply is the newest: the receiver spoke last"
printf 'thank you' | put "$ad" 1 300 "pane:$bi" "$ai" 0
assert_eq "$("$POPUP" --target "$k")" "$b" "a prompt the other way is of the same thread"

# --- the preview ---------------------------------------------------------------
see() { out="$("$POPUP" --preview "$1")"; }
see "$k"
assert_eq "$(printf '%s\n' "$out" | tail -1)" "  thank you" "the newest message is at the bottom"
assert_contains "$out" "$an → $bn" "who wrote to whom"
assert_contains "$out" "  all of them" "each line is there"
assert_contains "$out" "  DONE" "and each reply"
assert_contains "$out" "${esc}[1m" "a heading is bold"
out="$(NO_COLOR=1 "$POPUP" --preview "$k")"
case "$out" in *"$esc"*) ok=1 ;; *) ok=0 ;; esac
assert_true "$ok" "NO_COLOR leaves no escape codes"
assert_contains "$out" "$an → $bn" "control: the heading is there"

# Lines are fitted to the preview, and the rest of one is never at the left
# edge, where it could pass for a heading.
long="$(printf 'word%s ' 1 2 3 4 5 6 7 8 9) 日本語の長い文章はスペースなしで続きますとても長いです"
printf '%s\n    indented code that is long enough to wrap around here\n%0100d' "$long" 7 | put "$ad" 2 290 "pane:$bi" "$ai" 0
NO_COLOR=1 FZF_PREVIEW_COLUMNS=32 "$POPUP" --preview "$k" > "$work/folded"
python3 -I - "$work/folded" "$long" <<'PY'
import sys, unicodedata
lines = open(sys.argv[1], encoding="utf-8").read().split("\n")[:-1]
wide = [l for l in lines if sum(1 + (unicodedata.east_asian_width(c) in "WF") for c in l) > 32]
text = lines[max(i for i, l in enumerate(lines) if l and not l.startswith(" ")) + 1:]
squeeze = lambda s: "".join(s.split())
want = squeeze(sys.argv[2] + "indented code that is long enough to wrap around here" + "%0100d" % 7)
assert not wide, wide
assert all(l.startswith("  ") for l in text), text
assert squeeze("".join(text)) == want, squeeze("".join(text))
assert any(l == "      indented code that is long" for l in text), text
PY
assert_true $? "every line fits, nothing is lost, and the rest of a line is indented"
for width in "" 0 x 3; do
  out="$(FZF_PREVIEW_COLUMNS="$width" "$POPUP" --preview "$k" 2>&1)"
  assert_contains "$out" "thank you" "a width of '$width' still draws"
done
python3 -I -c 'print("\n".join("line %d" % n for n in range(5000)))' | put "$ad" 3 280 "pane:$bi" "$ai" 0
see "$k"
assert_eq "$(printf '%s\n' "$out" | tail -1)" "  line 4999" "a very long message ends with its end"
[ "$(printf '%s\n' "$out" | wc -l)" -le 1010 ]; assert_true $? "and the preview stays short"
assert_contains "$(printf '%s\n' "$out" | head -1)" "only the newest lines" "and says that it is cut"
rm "$ad/messages/000003"
see "label:0000,label:1111"
assert_contains "$out" "These messages are gone" "a thread that was deleted meanwhile"

# --- which pane Enter goes to -----------------------------------------------------
# none KEY WHAT — Enter has no pane to go to.
none() { out="$("$POPUP" --target "$1" 2>&1)"; assert_eq "$? $out" "1 " "$2"; }
printf 'from a person' | put "$bd" 2 200 human "$bi" 1
rows
assert_eq "$("$POPUP" --target "$(key human)")" "$b" "a person spoke last: the other end"
printf 'to a closed pane' | put "$R/${c#%}" 1 190 "pane:$ai" "$ci" 0
printf 'I am closed' | answer "$R/${c#%}" 1 180
rows
assert_eq "$("$POPUP" --target "$(key "I am closed")")" "$a" "the last speaker is closed: the other end"
printf 'both are gone' | put "$R/${c#%}" 2 170 boss "$ci" 1
rows
none "$(key boss)" "a label and a closed pane"
# A pane from before stable IDs, in an older server. Its number is a live
# pane's number now, and a label is spelled like that number too.
old="$ROOST_RECORD_DIR/1700000000-9/${d#%}"
echo 99999999999 > "$ROOST_RECORD_DIR/messages-since"
printf 'an old answer' | answer "$old" 1 160 boss
printf 'an old answer with a number' | answer "$old" 2 150 "$d"
rows
assert_contains "$(key "an old answer with a number")" "pane:1700000000-9/${d#%}" "a pane with no ID is its record"
none "$(key "an old answer with a number")" "an old number is never a live pane"
# The same number on THIS server: still not by its number.
printf 'no ID here' | answer "$R/${d#%}" 1 140 "pane:$ai"
rows
assert_eq "$("$POPUP" --target "$(key "no ID here")")" "$a" "a pane with no ID is not gone to"
# An ID that two panes claim names neither.
e="$(pane)"; T set -pt "$e" @roost-id "$bi"
assert_eq "$("$POPUP" --target "$k")" "$a" "two panes with one ID: the other end"
T kill-pane -t "$e"
assert_eq "$("$POPUP" --target "$k")" "$b" "control: with one again, it is gone to"

# --- old prompts, transcripts and the cleanup ----------------------------------------
# Nobody looked for the prompt, so the preview must not say that it is lost.
echo "$work/transcript.jsonl" > "$old/transcript"; echo claude > "$old/harness"; echo '{}' > "$work/transcript.jsonl"
printf 'a secret' | put "$bd" 3 130 quiet "$bi" 2 kept
rows
see "$(key "an old answer with")"
assert_contains "$out" "   from before roost kept prompts" "an old prompt"
case "$out" in *"prompt not kept"*) ok=1 ;; *) ok=0 ;; esac
assert_true "$ok" "and it is not called lost"
see "$(key quiet)"
assert_contains "$out" "   prompt not kept" "a prompt that roost was told not to keep"

# Python's own audit events say what was opened, whatever the reader does.
mkdir "$work/audit"
cat > "$work/audit.py" <<'PY'
import runpy, sys
log = open(sys.argv[1], "a", buffering=1)  # 3.9 does not write the rest out at its exit
def hook(event, args):
    if event == "open" and isinstance(args[0], str):
        log.write(args[0] + "\n")
sys.addaudithook(hook)
sys.argv = sys.argv[2:]
runpy.run_path(sys.argv[0], run_name="__main__")
PY
cat > "$work/audit/python3" <<SH
#!/bin/sh
[ "\$2" != -c ] || exit 0
shift
exec "$real_python" -I "$work/audit.py" "$work/opened" "\$@"
SH
chmod +x "$work/audit/python3"
printf 'ninety days and more' | put "$bd" 9 9000000 human "$bi" 1
kept() { grep -q "ninety days" "$bd/messages/000009"; }
rm -f "$ROOST_RECORD_DIR/messages-swept"
: > "$work/opened"
for mode in --rows "--preview $(key "an old answer with")" "--target $(key "an old answer with")"; do
  # shellcheck disable=SC2086 # two words on purpose
  PATH="$work/audit:$PATH" "$POPUP" $mode >/dev/null 2>&1
done
grep -q "/replies/" "$work/opened"; assert_true $? "control: the audit sees what is opened"
assert_eq "$(grep -c "transcript" "$work/opened")" 0 "no transcript is opened"
kept; assert_true $? "and nothing is cleaned up"
"$ROOST" thread >/dev/null 2>&1
kept; assert_eq $? 1 "control: roost thread cleans up"

# --- text that wants out ---------------------------------------------------------------
# A label and a message with quotes, commands, fzf's own placeholders, escape
# codes, a tab, and a newline where one can be.
evil="\$(touch $work/PWNED)'\"\`touch $work/PWNED\`;touch $work/PWNED #{1} {q} ${esc}]0;title$(printf '\007')${esc}[31m${tab}end,id:$ai"
printf '%s\n%s\n' "$evil" "pane:$ai → human   12:00" | put "$bd" 4 100 "$evil" "$bi" 3
huge="$(printf '%0300d' 0)"
printf 'from a long label' | put "$bd" 5 90 "$huge" "$bi" 4
rows
python3 -I - "$rows" <<'PY'
import re, sys
end = r"(id:p-[0-9a-z]{3}-[0-9a-z]{3}-[0-9a-z]|label:[0-9a-f]{32}|pane:[0-9]+-[0-9]+/[0-9]+)"
for row in sys.argv[1].split("\n"):
    key, line = row.split("\t")
    assert re.fullmatch(end + "," + end, key), key
    assert line.isprintable() and len(line) < 200, line
PY
assert_true $? "every row is a plain key, one tab, and one short printable line"
k="$(key 'PWNED')"
assert_eq "$("$POPUP" --target "$k")" "$b" "a label that holds another pane's ID is still a label"
see "$k"
assert_contains "$out" "touch $work/PWNED" "the preview shows the text"
case "$(printf '%s' "$out" | sed "s/$esc\[[01]m//g")" in *"$esc"*|*"$(printf '\007')"*) ok=1 ;; *) ok=0 ;; esac
assert_true "$ok" "with no escape code of theirs"
printf '%s\n' "$out" | grep -q "^pane:"; assert_eq $? 1 "and no line of theirs at the left edge"

# --- the popup, with the stand-in ------------------------------------------------------
fake @esc
assert_eq "$rc $calls" "0 1" "Esc closes it"
assert_contains "$(cat "$work/given")" "I am closed" "fzf gets the rows"
assert_contains "$(cat "$work/args.1")" "follow" "the preview starts at its end"
assert_eq "$(cat "$work/shell")" /bin/sh "fzf gives its commands to sh, whatever the login shell is"
fake boss @esc
assert_eq "$rc $calls" "0 2" "Enter with no live pane keeps the popup"
assert_contains "$(cat "$work/args.2")" "No live pane in that thread" "and says why"
assert_contains "$(cat "$work/args.2")" "--query=typed" "and keeps what was typed"
TYPED="" fake boss @esc
assert_contains "$(cat "$work/args.2")" "load:pos($(grep -n boss "$work/given" | head -1 | cut -d: -f1))" "with nothing typed the cursor stays"
FZF_PROBE=2 fake @esc
assert_eq "$rc $calls" "0 1" "an fzf with no preview still gets a list"
case "$(cat "$work/args.1")" in *--preview*|*load:*) ok=1 ;; *) ok=0 ;; esac
assert_true "$ok" "without the flags it would refuse"
rows="$(env -u ROOST_THREADS_SOCK TMUX="$sock,1,0" "$POPUP" --target "$(key human)")"
assert_eq "$rows" "$b" "with no seam, the server is the one of \$TMUX"

# --- the key, in a real popup, with the real fzf -----------------------------------------
if [ -z "$real_fzf" ]; then
  echo "  (no fzf here: the popup itself was not opened)"
  exit "$ROOST_TESTS_FAIL"
fi
grep '^bind t ' "$HERE/tmux/roost.conf" > "$work/bind-t.conf"
assert_eq "$(cat "$work/bind-t.conf")" "bind t display-popup -E -w 90% -h 80% '\$ROOST_HOME/scripts/roost-threads'" \
  "tmux/roost.conf binds prefix t to the popup"
T source-file "$work/bind-t.conf"
T set-environment -g ROOST_HOME "$HERE"
T set-environment -gu ROOST_THREADS_SOCK
printf '%s\nthe very last line' "$(for i in {1..400}; do printf 'w%s ' "$i"; done)" | put "$ad" 4 5 "pane:$bi" "$ai" 0
roost_test_nested_client "$sock" api || { echo "  FAIL: no client attached"; exit 1; }
OT() { tmux -S "$ROOST_TEST_OUTER_SOCK" "$@"; }
screen() { OT capture-pane -p -t outer:0; }
shows() { screen | grep -qF -e "$1"; }
shut() { ! shows "thread >"; }
wait_for() { local end=$((SECONDS + 15)); until "$@"; do [ "$SECONDS" -lt "$end" ] || return 1; sleep 0.1; done; }
# The pane that a client shows. NOT `display-message -c CLIENT -p`: with two
# clients that prints the pane of the session tmux likes best.
on() { T list-clients -F '#{client_name} #{pane_id}' | awk -v c="$1" '$1 == c { print $2 }'; }
at() { [ "$(on "$ROOST_TEST_CLIENT")" = "$1" ]; }
open() { OT send-keys -t outer:0 C-b t; wait_for shows "thread >"; }

open; assert_true $? "prefix t opens the popup"
wait_for shows "the very last line"; assert_true $? "the preview is at the newest line"
shows "w400"; assert_true $? "under the wrapped line before it"
shows "$an"; assert_true $? "and the list is beside it"
# Over each row in turn: fzf runs the preview with each key.
for i in 1 2 3 4 5 6 7 8 9; do OT send-keys -t outer:0 Down; sleep 0.1; done
OT send-keys -t outer:0 C-c; wait_for shut
open; OT send-keys -t outer:0 -l PWNED; wait_for shows "{q}"; assert_true $? "the hostile thread is drawn"
OT send-keys -t outer:0 C-c; wait_for shut; assert_true $? "and the popup closes"
test ! -e "$work/PWNED"; assert_true $? "no shell ran a word of it"
assert_eq "$(on "$ROOST_TEST_CLIENT")" "$(T list-panes -t api:0 -F '#{pane_id}')" "nobody was moved"
open; OT send-keys -t outer:0 -l "w1 w2"; wait_for shows "thread > w1 w2"; sleep 0.3
OT send-keys -t outer:0 Enter; wait_for at "$b"; assert_true $? "Enter goes to the pane that spoke last"
open; OT send-keys -t outer:0 -l "both are gone"; wait_for shows "thread > both are gone"; sleep 0.3
OT send-keys -t outer:0 Enter; wait_for shows "No live pane in that thread"; assert_true $? "with no live pane the popup stays"
shows "$cn ↔ boss"; assert_true $? "a match far to the right leaves the names in sight"
at "$b"; assert_true $? "and nobody was moved"
OT send-keys -t outer:0 C-c; wait_for shut; assert_true $? "Esc or ctrl-c closes it then"

# --- two clients ---------------------------------------------------------------
# tmux guesses the client that had the last input, and typing in a popup does
# not count as input. So a key in another client, while the popup is open, must
# not make that client the one that moves, or the one that gets the message.
one="$ROOST_TEST_CLIENT"
OT new-window -d -t outer:1 "env -u TMUX -u TMUX_PANE TERM=xterm-256color tmux -S '$sock' attach -t '=api'"
other() { T list-clients -F '#{client_name}' | grep -vxF -e "$one"; }
wait_for other >/dev/null; two="$(other)"
[ -n "$two" ]; assert_true $? "a second client is there"
# In a session of its own, because two clients of one session show one window.
away="$(T new-session -dP -F '#{pane_id}' -s away -x 160 -y 40 'exec cat')"
T switch-client -c "$one" -t "$a"; T switch-client -c "$two" -t "$away"
busy() { OT send-keys -t outer:1 x; sleep 0.3; }
# The control below compares whole seconds, so the last input has one of its own.
busy; open; sleep 1; busy
assert_eq "$(T list-clients -F '#{client_activity} #{client_name}' | sort -n | tail -1 | cut -d' ' -f2)" "$two" \
  "control: the other client had the last input"
OT send-keys -t outer:0 -l "w1 w2"; wait_for shows "thread > w1 w2"; busy
OT send-keys -t outer:0 Enter; wait_for shut
wait_for at "$b"; assert_true $? "the client that pressed the key goes to the pane"
assert_eq "$(on "$two")" "$away" "and the other one stays"

# A pane that closes after it was found: this tmux closes it just before the
# command that would use it.
mkdir "$work/late"
cat > "$work/late/tmux" <<SH
#!/bin/sh
case "\$*" in *"display-message -p -t"*|*switch-client*)
  [ ! -s "$work/closing" ] || { "$(command -v tmux)" -S "$sock" kill-pane -t "\$(cat "$work/closing")"; rm "$work/closing"; } ;;
esac
exec "$(command -v tmux)" "\$@"
SH
chmod +x "$work/late/tmux"
T set-environment -g PATH "$work/late:$PATH"
T switch-client -c "$one" -t "$a"
f="$(pane)"; name "$f"
printf 'closes at once' | put "$R/${f#%}" 1 1 "pane:$ROOST_PANE_ID" "$ROOST_PANE_ID" 0
open; OT send-keys -t outer:0 -l "closes at once"; wait_for shows "thread > closes at once"; sleep 0.3
echo "$f" > "$work/closing"
OT send-keys -t outer:0 Enter
wait_for shows "That pane just closed"; assert_true $? "a pane that closed in between: the popup says so"
OT send-keys -t outer:0 Escape; wait_for shut
at "$a" && [ "$(on "$two")" = "$away" ]; assert_true $? "and nobody was moved"

# The message of a popup that closes. A slow Python leaves time for a key in
# the other client.
mkdir "$work/slow"
printf '#!/bin/sh\nwhile [ -e "%s" ]; do sleep 0.05; done\nexec "%s" "$@"\n' "$work/wait" "$real_python" > "$work/slow/python3"
chmod +x "$work/slow/python3"
T set-environment -g PATH "$work/slow:$PATH"
# With nothing to show the popup closes, so a message on the status line has to
# stay long enough to read.
T set-environment -g ROOST_RECORD_DIR "$work/empty"
touch "$work/wait"
OT send-keys -t outer:0 C-b t; sleep 0.5; busy; rm "$work/wait"
wait_for shows "no messages between panes yet"; assert_true $? "no messages: the status line says so"
OT capture-pane -p -t outer:1 | grep -q "no messages between"; assert_eq $? 1 "and not in the other client"
sleep 1.5
shows "no messages between panes yet"; assert_true $? "for longer than tmux's own 750 ms"
exit "$ROOST_TESTS_FAIL"
