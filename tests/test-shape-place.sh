#!/usr/bin/env bash
# Placement (#51, #191): the placeholder a placed pane runs, and `roost
# restore` putting a saved shape back as shells. Design:
# docs/airig/specs/2026-10-24-persistent-sessions-design.md §4.3 (placement),
# §4.7 (the placeholder and who owns a pane), §2.10 (what it rests on).
#
# "A shell started in this pane" is read from $HOME/shells.log, which the
# redirected HOME's .bash_profile and .bashrc append to (tests/lib-shape.sh),
# never from #{pane_current_command}: on macOS that reads `bash` for the
# placeholder too (§2.10).
set -u
cd "$(dirname "$0")/.."
. tests/lib.sh
. tests/lib-shape.sh
shape_test_setup; trap shape_test_teardown EXIT
HERE="$PWD"
PH="$HERE/scripts/roost-placeholder"
# A bash the handover can start, so the rc files above run in it. The server's
# default-shell otherwise comes from the developer's $SHELL (zsh here), which
# reads neither file.
BASH_BIN="$(command -v bash)"
TL set -g default-shell "$BASH_BIN"
# A server restore starts takes its default-shell from $SHELL; bash, so a
# shell it hands over reads the rc files above too.
export SHELL="$BASH_BIN"

# wait_screen PANE TEXT [TENTHS] — until TEXT is on the pane's screen.
wait_screen() {
  local i=0 n="${3:-20}"
  while [ "$i" -lt "$n" ]; do
    TL capture-pane -p -t "$1" 2>/dev/null | grep -qF -- "$2" && return 0
    sleep 0.1; i=$((i+1))
  done
  return 1
}
# boot_file [SUFFIX] -> the run's bootstrap file with SUFFIX (.used, .taken),
# or nothing. Each run's names carry its own token (bootstrap.<run>), so the
# tests find them by pattern.
boot_file() { ls -d "$SD/restoring/"bootstrap.*"${1:-}" 2>/dev/null | head -1; }
# wait_boot SUFFIX [TENTHS] — until boot_file SUFFIX exists.
wait_boot() { local i=0 n="${2:-30}"; while [ "$i" -lt "$n" ]; do [ -n "$(boot_file "$1")" ] && return 0; sleep 0.1; i=$((i+1)); done; return 1; }
# wait_file PATH [TENTHS] — until PATH exists.
wait_file() { local i=0 n="${2:-30}"; while [ "$i" -lt "$n" ]; do [ -e "$1" ] && return 0; sleep 0.1; i=$((i+1)); done; return 1; }
# shells_wait PANE — until shells.log has a line for PANE (3 s).
shells_wait() { local i=0; while [ "$i" -lt 30 ]; do [ -n "$(shells_for "$1")" ] && return 0; sleep 0.1; i=$((i+1)); done; return 1; }
PLACING='roost restore is placing this session - press any key for a shell'
CLAIMED='roost restore is placing this pane'
RD="$SHAPE_TMP/restoring"; mkdir -p "$RD"
# placeholder FILE -> a new pane running the placeholder by its own path, as argv.
placeholder() {
  local p
  p="$(TL new-window -d -P -F '#{pane_id}' -t shp: 'sleep 600')"
  TL set -p -t "$p" remain-on-exit failed
  TL respawn-pane -k -t "$p" "$PH" "$1" --placing
  printf '%s\n' "$p"
}

echo "== the placing placeholder (Task 1.11) =="
F="$RD/place.1"; : > "$F"
p="$(placeholder "$F")"
wait_screen "$p" "$PLACING"; assert_true $? "within 2 s the screen shows the placing line"
assert_eq "$(shells_for "$p")" "" "no shell has started in it"
pid="$(TL display -p -t "$p" '#{pane_pid}')"
TL send-keys -t "$p" x
wait_file "$F.taken"; assert_true $? "one key: the placeholder wins F -> F.taken"
[ ! -e "$F" ]; assert_true $? "...F is gone"
shells_wait "$p"; assert_eq "$(shells_for "$p" | wc -l | tr -d ' ')" "1" "...and a shell started in the pane (one shells.log line)"
assert_eq "$(TL display -p -t "$p" '#{pane_pid}')" "$pid" "...in the same process: the placeholder exec'd it"
assert_eq "$(TL show -pqv -t "$p" remain-on-exit)" "" "remain-on-exit is unset on the pane after a winning key"

F="$RD/place.2"; : > "$F"
p="$(placeholder "$F")"
wait_screen "$p" "$PLACING"
mv "$F" "$F.used"     # restore won T2 first
TL send-keys -t "$p" x
wait_screen "$p" "$CLAIMED"; assert_true $? "F.used first, then a key: the screen says restore is placing this pane"
sleep 1
assert_eq "$(shells_for "$p")" "" "...no shell started (never a shell after a lost rename)"
[ -e "$F.used" ] && [ ! -e "$F.taken" ]; assert_true $? "...and F.used is still there"

F="$RD/place.3"; : > "$F"
p="$(placeholder "$F")"
wait_screen "$p" "$PLACING"
TL send-keys -t "$p" -l 'echo keep-me'; TL send-keys -t "$p" C-a
shells_wait "$p"; sleep 0.5
TL send-keys -t "$p" -l 'echo LINE-WAS-['; TL send-keys -t "$p" C-e; TL send-keys -t "$p" -l ']'; TL send-keys -t "$p" Enter
wait_screen "$p" 'LINE-WAS-[]' 30; assert_true $? "typed text then C-a: the first byte ends the wait and the rest is thrown away (an empty line)"
TL capture-pane -p -t "$p" | grep -q 'keep-me'; assert_eq "$?" "1" "...keep-me never reached the shell"

F="$RD/place.4"; : > "$F"
TL set -g default-command 'exec /bin/sh'
p="$(placeholder "$F")"
wait_screen "$p" "$PLACING"
TL send-keys -t "$p" x
wait_file "$F.taken"; sleep 0.5
assert_eq "$(ps -o args= -p "$(TL display -p -t "$p" '#{pane_pid}')" | sed 's/^ *//')" "/bin/sh" \
  "a user's own default-command: the key hands over to it (exec, read at that moment)"
TL set -gu default-command

echo "== the pending modes: waiting, launching, failed (Task 3.2, §4.7 T6/T15) =="
PD="$SHAPE_TMP/pend"; mkdir -p "$PD"
WAITING='waiting to resume claude - press any key for a shell'
RESUMING='resuming claude now'
# pending PANE-NAME -> a planted pending file for a placeholder (the block
# roost_pending_write writes; its keys do not matter to the placeholder).
pending() { printf 'was %%900\nharness claude\nsession_id x\ncwd /\nsession s\nwindow 1\norder 0\n' > "$PD/$1"; printf '%s\n' "$PD/$1"; }
# waiter FILE -> a new pane running the waiting placeholder by its own path.
waiter() {
  local p
  p="$(TL new-window -d -P -F '#{pane_id}' -t shp: 'sleep 600')"
  TL set -p -t "$p" remain-on-exit failed
  TL respawn-pane -k -t "$p" "$PH" "$1" claude
  printf '%s\n' "$p"
}
# T6: a key in waiting -> taken, the person's shell.
F="$(pending %71)"; p="$(waiter "$F")"
wait_screen "$p" "$WAITING"; assert_true $? "FILE HARNESS: the screen shows the waiting line"
pid="$(TL display -p -t "$p" '#{pane_pid}')"
printf 'origin waiting\n' >> "$F"   # planted: T6 cannot rewrite before its rename
TL send-keys -t "$p" x
wait_file "$F.taken"; assert_true $? "a key on FILE: the placeholder wins FILE -> FILE.taken (T6)"
shells_wait "$p"; assert_eq "$(shells_for "$p" | wc -l | tr -d ' ')" "1" "...and a shell started (one shells.log line)"
assert_eq "$(TL display -p -t "$p" '#{pane_pid}')" "$pid" "...in the same process"
TL capture-pane -p -t "$p" | grep -qF 'this pane is yours; claude was not resumed (roost revive %71 to resume it)'
assert_true $? "...after saying the pane is the person's, and how to resume it"
assert_eq "$(grep -c '^origin ' "$F.taken")" "0" "an origin line in the file it won is removed before the shell starts"
assert_eq "$(TL show -pqv -t "$p" remain-on-exit)" "" "...and remain-on-exit is unset"
# Launching: the line follows the file, and a key then starts no shell.
F="$(pending %72)"; p="$(waiter "$F")"
wait_screen "$p" "$WAITING"
mv "$F" "$F.launching"
wait_screen "$p" "$RESUMING" 60; assert_true $? "renamed to .launching: within 6 s the screen says resuming claude now"
TL send-keys -t "$p" x
sleep 1
assert_eq "$(shells_for "$p")" "" "...a key then starts no shell (the rename is lost)"
[ -e "$F.launching" ] && [ ! -e "$F.taken" ]; assert_true $? "...and the file is still .launching"
# Failed, waiting: the reason, no respawn; a key -> taken (T15).
F="$(pending %73)"; p="$(waiter "$F")"
wait_screen "$p" "$WAITING"
pid="$(TL display -p -t "$p" '#{pane_pid}')"
{ printf 'store miss\n'; cat "$F"; } > "$F.failed"; rm -f "$F"
FAILED='claude was not resumed: store miss - press any key for a shell; roost restore --resume --retry tries again'
wait_screen "$p" "$FAILED" 60; assert_true $? "renamed to .failed (store miss): within 6 s the screen shows the reason"
assert_eq "$(TL display -p -t "$p" '#{pane_pid}')|$(shells_for "$p")" "$pid|" "...no respawn, no shell"
TL send-keys -t "$p" x
wait_file "$F.taken"; assert_true $? "a key there: FILE.failed -> FILE.taken (T15)"
[ ! -e "$F.failed" ]; assert_true $? "...the .failed file is gone"
shells_wait "$p"; assert_eq "$(shells_for "$p" | wc -l | tr -d ' ')" "1" "...then a shell"
TL capture-pane -p -t "$p" | grep -qF 'claude was not resumed: store miss'
assert_true $? "...after the reason"
"$PH" "$F" >/dev/null 2>&1; rc=$?
assert_eq "$rc" "2" "no harness and no --placing: usage, exit 2"

# --- restore: server, sessions, the bootstrap (Task 1.12) ---------------------
# `roost wiring apply` runs when restore starts a server, and writes under
# XDG_CONFIG_HOME: a temp dir here, not the canary (tests/lib-shape.sh points
# it at the canary only because no earlier case starts a roost server).
export XDG_CONFIG_HOME="$SHAPE_TMP/config"
ROOST="$HERE/bin/roost"
R() { ROOST_SOCKET=roost "$ROOST" "$@"; }
SD="$ROOST_SHAPE_DIR/roost"; mkdir -p "$SD"
# mkshape NAME:CWD ... -> a shape at $SD/shape with one session per argument,
# each one window (index 1) of one pane (index 0) in CWD, 200x50.
mkshape() {
  local a n=0
  { printf '%s\n' 'roost-shape 1' 'server roost' "socket $SHAPE_SOCK" 'boot 1-1' \
      'saved 2026-10-28T12:00:00Z' 'gen 1' 'trigger save' 'roost 0.10.0' 'tmux 3.6' 'host h' ''
    for a in "$@"; do
      printf '%s\n' "session ${a%%:*}" "id \$$n" '' "window ${a%%:*}:1" "id @$n" \
        "layout b25d,200x50,0,0,$n" 'active 1' '' "pane ${a%%:*}:1.0" "id %$n" "cwd ${a#*:}" ''
      n=$((n+1))
    done; } > "$SD/shape"
}
# server_pid — the test server's pid, empty when it is not running.
server_pid() { TL display -p '#{pid}' 2>/dev/null; }
# stop_server — kill the test server and wait until its socket REFUSES a
# client and its process is gone, bounded at 20 s by the clock (#314). An
# empty `display` is not enough. On Linux kill-server runs the conf's
# session-closed hooks, and each forks a `run-shell -b` job; tmux's job child
# keeps the server's listening socket until its closefrom(), after it has
# copied the environment (job.c). For those milliseconds a client still
# connects and is then dropped: `display` prints nothing (stderr reads
# "server exited unexpectedly"), and the next `new-session` here met the
# same socket and made no session (CI ubuntu-latest, 2026-12-01; caught again
# in an Ubuntu container with every tmux call logged: the old server's pid
# already gone, and no other tmux call in between). Only tmux's own
# "no server running" / "error connecting" says the socket is closed. A
# zombie (a container whose init does not reap) counts as gone.
server_alive() { kill -0 "$1" 2>/dev/null && [ "$(ps -o stat= -p "$1" 2>/dev/null | cut -c1)" != Z ]; }
stop_server() {
  local pid end out
  pid="$(server_pid)"
  TL kill-server 2>/dev/null
  end=$((SECONDS + 20))
  while [ "$SECONDS" -lt "$end" ]; do
    out="$(TL display -p '#{pid}' 2>&1)"
    case "$out" in
      *"no server running"*|*"error connecting"*) { [ -z "$pid" ] || ! server_alive "$pid"; } && return 0 ;;
    esac
    sleep 0.1
  done
}
# first_pane SESSION -> the pane id of the session's first window's first pane
first_pane() { TL list-panes -s -t "=$1:" -F '#{pane_id}' 2>/dev/null | head -1; }
# A second throwaway server whose pane runs a REAL client of the test server
# (the tests/test-notify-osc.sh way, through a pty): an attach is not a key.
OUTER="$SHAPE_TMP/outer.sock"
OT() { tmux -S "$OUTER" "$@"; }
attach_client() { # SESSION WIDTH HEIGHT -> the outer pane
  OT -f /dev/null new-session -d -x "$2" -y "$3" -s outer \
    "env -u TMUX TMUX_TMPDIR=$TMUX_TMPDIR tmux -S $SHAPE_SOCK attach -t =$1"
  local i=0; while [ "$i" -lt 30 ] && [ -z "$(TL list-clients 2>/dev/null)" ]; do sleep 0.1; i=$((i+1)); done
  OT display -p -t outer: '#{pane_id}'
}
detach_client() { OT kill-server 2>/dev/null; }
mkdir -p "$SHAPE_TMP/d1" "$SHAPE_TMP/d2" "$SHAPE_TMP/d3"

echo "== a saved session that exists is skipped; the others placed (§8.1 test 2 base) =="
TL new-session -d -s keep -c "$SHAPE_TMP" 'ENV= exec /bin/sh'
kp="$(first_pane keep)"; TL set -p -t "$kp" @roost-name keeper
mkshape "keep:$SHAPE_TMP/d1" "s2:$SHAPE_TMP/d2"
R restore >"$SHAPE_TMP/out" 2>"$SHAPE_TMP/err"; rc=$?
assert_eq "$rc" "12" "exit 12 when a session was skipped as existing"
assert_contains "$(cat "$SHAPE_TMP/err")" "session 'keep' exists — skipped, 1 panes not restored" "...and it is named"
assert_eq "$(TL list-panes -s -t '=keep:' -F x | wc -l | tr -d ' '):$(TL show -pqv -t "$kp" @roost-name)" "1:keeper" "nothing was added to the live session"
s2p="$(first_pane s2)"
assert_eq "$(TL display -p -t "$s2p" '#{pane_current_path}')" "$SHAPE_TMP/d2" "the other session is placed, its pane in the saved directory"
shells_wait "$s2p"; assert_eq "$(shells_for "$s2p" | wc -l | tr -d ' ')" "1" "...as a shell (one shells.log line)"
[ ! -e "$SD/restoring" ]; assert_true $? "restoring/ is removed once restore is done (§3.5 step 4)"
TL kill-session -t '=s2'

echo "== sessions a person made are never replaced (§8.1 test 2 a-e) =="
# Each case: a server running, the saved session's name taken by a session a
# person uses; restore skips it, exit 12, its pane's process untouched.
mkshape "ca:$SHAPE_TMP/d1" "cb:$SHAPE_TMP/d1" "cc:$SHAPE_TMP/d1" "cd:$SHAPE_TMP/d1" "ce:$SHAPE_TMP/d1"
TL new-session -d -s ca -c "$SHAPE_TMP" "$BASH_BIN"; TL send-keys -t '=ca:' 'sleep 60 &' Enter
TL new-session -d -s cb -c "$SHAPE_TMP" "$BASH_BIN"
TL new-session -d -s cc -c "$SHAPE_TMP" "$BASH_BIN"; TL send-keys -t '=cc:' 'sleep 60' Enter
TL new-session -d -s cd -c "$SHAPE_TMP" "$BASH_BIN"; TL send-keys -t '=cd:' -l 'echo keep-me'; TL send-keys -t '=cd:' C-a
TL new-session -d -s ce -c "$SHAPE_TMP" "$BASH_BIN"; TL send-keys -t '=ce:' 'cd /tmp' Enter; TL send-keys -t '=ce:' 'true' Enter
sleep 1
for s in ca cb cc cd ce; do eval "pid_$s=\$(TL display -p -t \"\$(first_pane $s)\" '#{pane_pid}')"; done
R restore >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
assert_eq "$rc" "12" "(a)-(e) exit 12"
for s in ca cb cc cd ce; do
  eval "want=\$pid_$s"
  assert_eq "$(TL display -p -t "$(first_pane $s)" '#{pane_pid}')" "$want" "($s) skipped, its pane_pid unchanged"
done
TL capture-pane -p -t '=cd:' | grep -q 'echo keep-me'; assert_true $? "(d) the screen still shows the pending echo keep-me"
for s in ca cb cc cd ce; do TL kill-session -t "=$s" 2>/dev/null; done

echo "== a stopped server: restore's own bootstrap is placed into =="
mkshape "first:$SHAPE_TMP/d1" "second:$SHAPE_TMP/d2"
stop_server
R restore >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
assert_eq "$rc" "0" "exit 0 (the bootstrap was replaceable)"
fp="$(first_pane first)"
assert_eq "$(TL display -p -t "$fp" '#{pane_current_path}')" "$SHAPE_TMP/d1" "the first pane's cwd is the saved first pane's"
assert_eq "$(TL list-sessions -F '#{session_name}' | sort | tr '\n' ' ')" "first second " "every saved session exists, none twice"
assert_eq "$(TL display -p -t "$fp" '#{window_width}x#{window_height}')" "200x50" "the server was made at the saved size, not 80x24"
assert_eq "$(TL show -gqv @roost-home)" "$HERE" "the server got ensure_session's globals"
# bootstrap.used is asserted while restore is held, in case (h) below: §3.5
# step 4 removes restoring/ with its files when restore ends.
[ ! -e "$SD/restoring" ]; assert_true $? "...and restoring/ is gone afterwards"

echo "== (f) a key in the held bootstrap: taken, the saved session skipped =="
# Pane ids restart at %0 with every server, so a line an earlier server's %0
# left in shells.log would count for this one: start the log empty.
stop_server; rm -rf "$SD/restoring"; : > "$HOME/shells.log"
H="$SHAPE_TMP/hold"; rm -f "$H"
sgf="$(sed -n 's/^saved //p;/^$/q' "$SD/shape" | tr -d ':-')-$(sed -n 's/^gen //p;/^$/q' "$SD/shape")"
ROOST_TEST_RESTORE_HOLD="$H" R restore >/dev/null 2>"$SHAPE_TMP/err" &
rpid=$!
wait_boot "" 50
i=0; while [ "$i" -lt 50 ] && [ -z "$(first_pane first)" ]; do sleep 0.1; i=$((i+1)); done
bp="$(first_pane first)"
wait_screen "$bp" "$PLACING" 30
attach_client first 80 20 >/dev/null
TL send-keys -t "$bp" x
wait_boot .taken; assert_true $? "the key won: bootstrap.taken"
: > "$H"; wait "$rpid"; rc=$?
assert_eq "$rc" "12" "...the saved session of that name is skipped, exit 12"
assert_contains "$(cat "$SHAPE_TMP/err")" "the bootstrap pane was taken by a key" "...and the reason is named"
# Part 4: the way back names the save restored, by STAMP-GEN — after the
# kill-session it advises, a plain restore would pick a newer save with no
# such session (§3.6; tests/test-shape-address.sh follows the advice).
assert_contains "$(cat "$SHAPE_TMP/err")" "then roost restore --from $sgf --only NAME" "...and the way back names that save"
shells_wait "$bp"; assert_eq "$(shells_for "$bp" | wc -l | tr -d ' ')" "1" "...the pane is the person's shell"
detach_client

echo "== (g) a held bootstrap with a client attached at another size, no key: placed =="
stop_server; rm -rf "$SD/restoring"; rm -f "$H"
ROOST_TEST_RESTORE_HOLD="$H" R restore >/dev/null 2>"$SHAPE_TMP/err" &
rpid=$!
i=0; while [ "$i" -lt 50 ] && [ -z "$(first_pane first)" ]; do sleep 0.1; i=$((i+1)); done
attach_client first 80 20 >/dev/null
sleep 0.5; : > "$H"; wait "$rpid"; rc=$?
assert_eq "$rc" "0" "an attach is not a key: exit 0, the bootstrap placed into"
detach_client

echo "== (h) a key after restore has won the bootstrap =="
stop_server; rm -rf "$SD/restoring"; rm -f "$H"; : > "$HOME/shells.log"
ROOST_TEST_PLACE_HOLD_AFTER_USED="$H" R restore >/dev/null 2>"$SHAPE_TMP/err" &
rpid=$!
wait_boot .used 50
bp="$(first_pane first)"
attach_client first 100 30 >/dev/null
TL send-keys -t "$bp" x
wait_screen "$bp" "$CLAIMED"; assert_true $? "while held: the screen says restore is placing this pane"
sleep 0.5
assert_eq "$(shells_for "$bp")" "" "...no shell started"
[ -n "$(boot_file .used)" ]; assert_true $? "...the file is still bootstrap.used"
: > "$H"; wait "$rpid"; rc=$?
assert_eq "$rc" "0" "released: exit 0, the session placed into"
shells_wait "$bp"; assert_eq "$(shells_for "$bp" | wc -l | tr -d ' ')" "1" "...one shell, started by restore's own respawn"
detach_client

echo "== a first block that cannot start the server stops the run (review round 1, Fable B1) =="
stop_server; rm -rf "$SD/restoring"
mkshape "s2:$SHAPE_TMP/d1"
{ sed '/^$/q' "$SD/shape"; printf '%s\n' 'session empty' 'id $9' ''; sed '1,/^$/d' "$SD/shape"; } > "$SHAPE_TMP/nowin.shape"
cp "$SHAPE_TMP/nowin.shape" "$SD/shape"
R restore >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
assert_eq "$rc" "16" "a session block with no windows, server stopped: refused whole, exit 16"
TL ls >/dev/null 2>&1; assert_eq "$?" "1" "...and no server was started"
mkshape "huge:$SHAPE_TMP/d1" "s2:$SHAPE_TMP/d2"
sed -i.bak 's/^layout b25d,200x50,0,0,0$/layout b25d,99999x99999,0,0,0/' "$SD/shape"
R restore >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
assert_eq "$rc" "1" "a bootstrap new-session tmux refuses: the whole run stops, exit 1"
assert_contains "$(cat "$SHAPE_TMP/err")" "could not start the tmux server" "...with its error"
TL ls >/dev/null 2>&1; assert_eq "$?" "1" "...and nothing was placed on a server roost did not start (none is running)"
[ ! -e "$SD/restoring" ]; assert_true $? "...and restoring/ is removed"

echo "== the restored server survives a resize storm from a real client =="
# Another tool's users crashed tmux this way on a server made by
# `new-session -x -y`: a client attached at a different size, then resized fast.
stop_server; rm -rf "$SD/restoring"
mkshape "first:$SHAPE_TMP/d1" "second:$SHAPE_TMP/d2"
R restore >/dev/null 2>&1
op="$(attach_client first 80 20)"
for i in 1 2 3 4 5 6 7 8 9 10; do
  OT resize-window -t outer: -x 100 -y 30 2>/dev/null; sleep 0.025
  OT resize-window -t outer: -x 80 -y 20 2>/dev/null; sleep 0.025
done
sleep 0.5
TL ls >/dev/null 2>&1; assert_true $? "20 resizes in one second: the restored server is still running"
detach_client

echo "== the claimed bootstrap, changed by hand before its respawn, is left alone (review round 1, Codex B1) =="
# The bootstrap is claimed BEFORE its window is built (its session's
# replaceability rests on that rename), so a person can respawn it in the gap;
# the respawn must look again.
stop_server; rm -rf "$SD/restoring"; rm -f "$H"
mkshape "first:$SHAPE_TMP/d1"
ROOST_TEST_PLACE_HOLD="$H" R restore >/dev/null 2>"$SHAPE_TMP/err" &
rpid=$!
wait_boot .used 50; sleep 1
bp="$(first_pane first)"
TL respawn-pane -k -t "$bp" 'sleep 600'; sleep 0.3
bpid="$(TL display -p -t "$bp" '#{pane_pid}')"
: > "$H"; wait "$rpid"; rc=$?
assert_eq "$(TL display -p -t "$bp" '#{pane_pid}:#{pane_current_command}')" "$bpid:sleep" "the person's process survives: same pane_pid, still sleep"
assert_contains "$(cat "$SHAPE_TMP/err")" "pane first:1.0 ($bp) was changed by hand during placement; left as it is" "...and restore says it left the pane"

echo "== a bootstrap split by a person during placement is not left stuck (review round 1, Fable N1) =="
stop_server; rm -rf "$SD/restoring"; rm -f "$H"; : > "$HOME/shells.log"
mkshape "first:$SHAPE_TMP/d1"
ROOST_TEST_PLACE_HOLD_AFTER_USED="$H" R restore >/dev/null 2>"$SHAPE_TMP/err" &
rpid=$!
wait_boot .used 50
bp="$(first_pane first)"
TL split-window -d -t "$bp" "$BASH_BIN"; sleep 0.3
: > "$H"; wait "$rpid"; rc=$?
assert_eq "$rc" "12" "the session is skipped: it no longer holds the one pane restore made"
shells_wait "$bp"; assert_eq "$(shells_for "$bp" | wc -l | tr -d ' ')" "1" "...and the bootstrap pane is a shell, not a placeholder no key can free"
TL display -p -t "$bp" '#{pane_start_command}' | grep -q roost-placeholder; assert_eq "$?" "1" "...no longer running the placeholder"
# No key was pressed, and the session now holds a person's pane: the line
# must not say a key took it, nor advise killing the session (review round
# 3, Fable N1).
assert_contains "$(cat "$SHAPE_TMP/err")" "session 'first' skipped: it was changed by hand during placement" "...and restore says the session was changed by hand"
assert_eq "$(grep -c 'taken by a key\|kill-session' "$SHAPE_TMP/err")" "0" "...not that a key took it, and no advice to kill it"

echo "== each pane is a shell by its own step, not by the final sweep =="
# The final sweep turns any pane of the run still placing into a shell, so a
# per-pane step that respawned the placeholder again (a bare respawn-pane
# re-runs the pane's creation command) ended the same. Held before the
# sweep, the pane must already have left the placeholder.
stop_server; rm -rf "$SD/restoring"; rm -f "$H"
TL -f /dev/null new-session -d -s keep -c "$SHAPE_TMP/d1" 'sleep 600'
mkshape "first:$SHAPE_TMP/d1"
ROOST_TEST_HOLD_BEFORE_SWEEP="$H" R restore >/dev/null 2>"$SHAPE_TMP/err" &
rpid=$!
i=0; while [ "$i" -lt 50 ] && [ -z "$(first_pane first)" ]; do sleep 0.1; i=$((i+1)); done
fp="$(first_pane first)"
i=0; while [ "$i" -lt 30 ] && TL display -p -t "$fp" '#{pane_start_command}' | grep -q roost-placeholder; do sleep 0.1; i=$((i+1)); done
TL display -p -t "$fp" '#{pane_start_command}' | grep -q roost-placeholder; assert_eq "$?" "1" \
  "held before the sweep: the placed pane already runs a shell, not the placeholder"
: > "$H"; wait "$rpid"

echo "== a bootstrap replaced and split after its claim is left alone (review round 2, Codex R2-B2) =="
# The split-session fallback respawned the bootstrap with no second look. A
# person who replaced it (and split the session) after the claim's check
# lost that process. ROOST_TEST_BOOT_HOLD_AFTER_CLAIM holds restore right
# after the claim returned, before it counts the session's panes.
stop_server; rm -rf "$SD/restoring"; rm -f "$H"
mkshape "first:$SHAPE_TMP/d1"
ROOST_TEST_BOOT_HOLD_AFTER_CLAIM="$H" R restore >/dev/null 2>"$SHAPE_TMP/err" &
rpid=$!
wait_boot .used 50; sleep 1
bp="$(first_pane first)"
TL respawn-pane -k -t "$bp" 'sleep 600'; TL split-window -d -t "$bp" 'sleep 600'; sleep 0.3
bpid="$(TL display -p -t "$bp" '#{pane_pid}')"
: > "$H"; wait "$rpid"; rc=$?
assert_eq "$rc" "12" "the session is skipped: it no longer holds the one pane restore made"
assert_eq "$(TL display -p -t "$bp" '#{pane_pid}:#{pane_current_command}')" "$bpid:sleep" \
  "...and the person's process in the bootstrap pane survives: same pane_pid, still sleep"
assert_contains "$(cat "$SHAPE_TMP/err")" "pane first:1.0 ($bp) was changed by hand during placement; left as it is" "...restore names the pane it left (review round 3, Fable N1)"
assert_eq "$(grep -c 'taken by a key\|kill-session' "$SHAPE_TMP/err")" "0" "...not that a key took it, and no advice to kill it"

echo "== a pane a person took in one restore is left alone by the next (review round 2, Codex R2-B1) =="
# A shell a key took keeps the placeholder's start command, which names its
# placing file. Every run used to count from place.1 again, so the next
# run's own place.1 made its final sweep take the old pane for one of its
# own and respawn it, killing what the person ran there. A real foreground
# process (sleep 600) is in the taken shell, as a person's would be.
stop_server; rm -rf "$SD/restoring"; rm -f "$H"; : > "$HOME/shells.log"
TL -f /dev/null new-session -d -s keep -c "$SHAPE_TMP/d1" 'sleep 600'
TL set -g default-shell "$BASH_BIN"
mkshape "first:$SHAPE_TMP/d1"
ROOST_TEST_PLACE_HOLD="$H" R restore >/dev/null 2>"$SHAPE_TMP/err" &
rpid=$!
i=0; while [ "$i" -lt 50 ] && [ -z "$(first_pane first)" ]; do sleep 0.1; i=$((i+1)); done
tp="$(first_pane first)"; wait_screen "$tp" "$PLACING" 30
TL send-keys -t "$tp" x
i=0; while [ "$i" -lt 50 ] && ! ls "$SD/restoring/"place.*.taken >/dev/null 2>&1; do sleep 0.1; i=$((i+1)); done
shells_wait "$tp"
TL send-keys -t "$tp" 'sleep 600' Enter
i=0; while [ "$i" -lt 50 ] && [ "$(TL display -p -t "$tp" '#{pane_current_command}')" != sleep ]; do sleep 0.1; i=$((i+1)); done
tpid="$(TL display -p -t "$tp" '#{pane_pid}')"; spid="$(pgrep -P "$tpid" -x sleep)"
: > "$H"; wait "$rpid"; rc=$?
assert_eq "$rc" "0" "the first restore exits 0, the pane left to the person"
kill -0 "$spid" 2>/dev/null; assert_true $? "...and the person's sleep is running"
mkshape "second:$SHAPE_TMP/d2"
R restore >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
assert_eq "$rc" "0" "a second restore, of another session, exits 0"
assert_eq "$(TL display -p -t "$tp" '#{pane_pid}')" "$tpid" "...the taken pane is not respawned: same pane_pid"
kill -0 "$spid" 2>/dev/null; assert_true $? "...and the person's sleep is still running, same pid"
kill "$spid" 2>/dev/null

echo "== a group whose first member has spaces round its name (review round 1, Codex B6) =="
stop_server; rm -rf "$SD/restoring"
TL -f /dev/null new-session -d -s ' lead ' -x 200 -y 50 -c "$SHAPE_TMP/d1" 'ENV= exec /bin/sh'
TL new-session -d -t '= lead ' -s view
R save >/dev/null 2>&1; stop_server
R restore >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
assert_eq "$rc" "0" "restore exits 0"
assert_eq "$(TL list-sessions -F '[#{session_name}] [#{session_group}]' | sort | tr '\n' ',')" "[ lead ] [ lead ],[view] [ lead ]," \
  "...the member joins ' lead ', its name kept byte for byte"

echo "== a default-command with \$ in it runs as the person wrote it (review round 1, Codex B7) =="
# tmux 3.4 prints `$` as `\$` (R6), in default-command too: read back raw, a
# person's `"$HOME/x"` became `"\$HOME/x"` and stopped expanding. Red on 3.4
# only; 3.2a and 3.6 print `$` bare.
stop_server; rm -rf "$SD/restoring"; rm -f "$HOME/landed-restore" "$HOME/landed-key"
TL -f /dev/null new-session -d -s other -c "$SHAPE_TMP/d1" 'sleep 600'
TL new-session -d -s shp 'sleep 600'      # where the placeholder helper opens its window
TL set -g default-shell "$BASH_BIN"
TL new-session -d -s victim -c "$SHAPE_TMP/d1" 'sleep 600'
R save >/dev/null 2>&1; TL kill-session -t '=victim'
TL set -g default-command 'printf landed > "$HOME/landed-restore"; exec '"$BASH_BIN"' -l'
R restore --only victim >/dev/null 2>&1
i=0; while [ "$i" -lt 30 ] && [ ! -e "$HOME/landed-restore" ]; do sleep 0.1; i=$((i+1)); done
[ -e "$HOME/landed-restore" ]; assert_true $? "restore's shell runs the person's default-command with its \$HOME ($(TL display -p '#{version}'))"
TL set -g default-command 'printf landed > "$HOME/landed-key"; exec '"$BASH_BIN"' -l'
F="$RD/place.dollar"; : > "$F"
p="$(placeholder "$F")"; wait_screen "$p" "$PLACING"; TL send-keys -t "$p" x
i=0; while [ "$i" -lt 30 ] && [ ! -e "$HOME/landed-key" ]; do sleep 0.1; i=$((i+1)); done
[ -e "$HOME/landed-key" ]; assert_true $? "...and so does the shell a placeholder hands over at a key"
TL set -gu default-command

echo "== a default-shell with \$ in its path runs as the person set it (review round 2, Codex R2-B3) =="
# The same R6 correction, for default-shell: read back raw on 3.4, its path
# named a file that does not exist, the respawned pane died at once and the
# pane was gone. Red on 3.4 only. The shell marks $HOME/dollar-shell when it
# runs: the fallback for a shell that cannot run (the next case) also keeps
# the pane, so only the mark shows that THIS shell was the one started.
stop_server; rm -rf "$SD/restoring"; : > "$HOME/shells.log"; rm -f "$HOME/dollar-shell"
SHD="$SHAPE_TMP/sh\$ell"; mkdir -p "$SHD"
printf '#!/bin/sh\n: > "$HOME/dollar-shell"\nexec "%s" "$@"\n' "$BASH_BIN" > "$SHD/bash"; chmod +x "$SHD/bash"
TL -f /dev/null new-session -d -s other -c "$SHAPE_TMP/d1" 'sleep 600'
TL new-session -d -s victim -c "$SHAPE_TMP/d1" 'sleep 600'
R save >/dev/null 2>&1; TL kill-session -t '=victim'
TL set -g default-shell "$SHD/bash"; TL set -gu default-command
R restore --only victim >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
vp="$(first_pane victim)"
assert_eq "$rc:$([ -n "$vp" ] && echo kept)" "0:kept" "restore exits 0 and the victim's pane is there ($(TL display -p '#{version}'))"
shells_wait "$vp"; assert_eq "$(shells_for "$vp" | wc -l | tr -d ' ')" "1" "...running a shell"
[ -e "$HOME/dollar-shell" ]; assert_true $? "...started through that default-shell, with no fallback"
assert_eq "$(grep -c 'cannot be run' "$SHAPE_TMP/err")" "0" "...and no line saying it cannot be run"

echo "== a default-shell that cannot be run is said, and the pane kept (review round 2, Codex R2-B3) =="
# A pane whose shell cannot start dies at once, and restore said nothing and
# exited 0. tmux checks default-shell only when it is set, so a shell removed
# since is the way to reach this on every build.
stop_server; rm -rf "$SD/restoring"; : > "$HOME/shells.log"
cp "$SHD/bash" "$SHAPE_TMP/gone-shell"
TL -f /dev/null new-session -d -s other -c "$SHAPE_TMP/d1" 'sleep 600'
TL new-session -d -s victim -c "$SHAPE_TMP/d1" 'sleep 600'
R save >/dev/null 2>&1; TL kill-session -t '=victim'
TL set -g default-shell "$SHAPE_TMP/gone-shell"; TL set -gu default-command
rm -f "$SHAPE_TMP/gone-shell"
R restore --only victim >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
assert_contains "$(cat "$SHAPE_TMP/err")" "default-shell $SHAPE_TMP/gone-shell cannot be run" "restore says the default-shell cannot be run"
vp="$(first_pane victim)"
assert_eq "$rc:$([ -n "$vp" ] && echo kept)" "0:kept" "...and the pane is kept, a shell from \$SHELL instead"
TL set -g default-shell "$BASH_BIN"

echo "== the owner rule (§3.5): restoring/ held by a live restore =="
# A running server with the saved session in it, so a run that is let through
# skips it (exit 12) and one that is refused says so (exit 1).
stop_server; rm -rf "$SD/restoring"
TL -f /dev/null new-session -d -s first -c "$SHAPE_TMP/d1" 'sleep 600'
mkshape "first:$SHAPE_TMP/d1"
# The owner record is a symbolic link whose target is "PID LSTART"
# (scripts/lib/roost-shape.sh, the owner rule).
mkdir -p "$SD/restoring"; ln -s "$$ $(ps -o lstart= -p $$ | sed 's/^ *//;s/ *$//')" "$SD/restoring/owner"
R restore >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
assert_eq "$rc" "1" "a live owner: a second restore refuses, exit 1"
assert_contains "$(cat "$SHAPE_TMP/err")" "pid $$" "...naming the pid"
rm -f "$SD/restoring/owner"; ln -s "$$ Thu Jan  1 00:00:00 1970" "$SD/restoring/owner"
R restore >/dev/null 2>&1; rc=$?
assert_eq "$rc" "12" "a live pid with another start time is a reused pid: taken over (first exists: exit 12)"
[ ! -e "$SD/restoring" ]; assert_true $? "...and restoring/ is removed at the end"
echo "== T2b: a dead run's bootstrap is settled into a shell =="
stop_server; mkshape "first:$SHAPE_TMP/d1" "second:$SHAPE_TMP/d2"
mkdir -p "$SD/restoring"; : > "$SD/restoring/bootstrap.1-1-1"
sh -c 'exit 0' & dead=$!; wait "$dead"
ln -s "$dead Thu Jan  1 00:00:00 1970" "$SD/restoring/owner"
TL -f /dev/null new-session -d -s first -c "$SHAPE_TMP/d3" -x 200 -y 50 "$PH" "$SD/restoring/bootstrap.1-1-1" --placing
TL set -g default-shell "$BASH_BIN"
bp="$(first_pane first)"; wait_screen "$bp" "$PLACING" 30
R restore >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
assert_eq "$rc" "12" "a dead owner: taken over; the dead run's session exists, so it is skipped (exit 12)"
shells_wait "$bp"; assert_eq "$(TL display -p -t "$bp" '#{pane_current_path}')" "$SHAPE_TMP/d3" "...its bootstrap is now a shell in that pane's directory"
assert_eq "$(TL list-sessions -F '#{session_name}' | sort | tr '\n' ' ')" "first second " "...and the other saved session is placed"

echo "== which tmux versions store a session name's dots as _ (review round 5, Codex B1) =="
# roost_restore__learn_dots reads #{version} and nothing else; `t` here
# prints a version, so each row is the rule alone. 1: `.` and `:` stored as
# `_`; 0: kept. CHANGES puts the change in 3.7 -> 3.7a (Codex measured 3.7a
# on a real build); a git build (next-3.8, master) is past it. A version
# that is neither a release nor a git build (OpenBSD's own, `openbsd-` and
# the OS release) keeps the old rule, which was right for every build before
# the change: roost does not support those builds (doctor refuses them), and
# OpenBSD's tmux of 7.6 maps the dots (review round 5, Codex B2).
dots_rule() { ( . scripts/lib/roost-shape.sh; . scripts/lib/roost-restore.sh
  t() { printf '%s\n' "$V"; }; roost_restore__learn_dots; printf '%s' "$ROOST_RESTORE_MAPDOTS" ) 2>/dev/null; }
got="" want=""
for row in 3.2a:1 3.4:1 3.6:1 3.7:1 3.7a:0 3.7b:0 3.8:0 3.10:0 next-3.8:0 master:0 next-3.7:1 3.8-rc2:0 openbsd-7.6:1; do
  got="$got ${row%:*}=$(V="${row%:*}" dots_rule)"; want="$want $row"
done
assert_eq "$got" "$(printf '%s' "$want" | tr ':' '=')" "the version table: up to 3.7 maps, 3.7a and later and git builds keep, anything else maps"
# No server yet (the bootstrap): display-message prints nothing, and the
# rule is the tmux binary's own `tmux -V`, the one that will start it.
noserver() { ( . scripts/lib/roost-shape.sh; . scripts/lib/roost-restore.sh
  t() { case "$*" in *-V*) printf 'tmux %s\n' "$V" ;; esac; }; roost_restore__learn_dots; printf '%s' "$ROOST_RESTORE_MAPDOTS" ) 2>/dev/null; }
assert_eq "$(V=3.8 noserver)$(V=3.7 noserver)$(V=3.6 noserver)" "011" "...and with no server yet, tmux -V decides: 3.8 keeps, 3.7 and 3.6 map"

echo "== dotted and numeric session names (probe 1.4) =="
# Up to tmux 3.6 a session name's `.` and `:` are stored as `_` (probe 1.4),
# so a saved v3.69-x IS the session v3_69-x; tmux 3.7 refuses them ("invalid
# session name", measured on a 3.7 built from its release tarball); from
# 3.7a both are kept (docs/airig/probes/persist-1-tmux38.md), and those are
# two sessions. The test asks THIS tmux which, never the rule under test.
# Where tmux maps or refuses, restore gives new-session the `_` form, so a
# dotted saved name is made as the `_` one either way.
if ! TL new-session -d -s p.q 'ENV= exec /bin/sh' 2>/dev/null; then dots=refuses maps=1
elif TL has-session -t '=p_q:' 2>/dev/null; then dots=maps maps=1; TL kill-session -t '=p_q:'
else dots=keeps maps=0; TL kill-session -t '=p.q:'; fi
if [ "$maps" = 1 ]; then TL new-session -d -s v3_69-x 'ENV= exec /bin/sh'; else TL new-session -d -s v3.69-x 'ENV= exec /bin/sh'; fi
mkshape "v3_69-x:$SHAPE_TMP/d1" "v3.69-x:$SHAPE_TMP/d1" "1:$SHAPE_TMP/d2" 2>/dev/null
R restore >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
if [ "$maps" = 1 ]; then
  assert_eq "$rc" "12" "tmux $(TL display -p '#{version}') $dots a dot: a saved v3_69-x that exists is skipped (exit 12)"
  assert_eq "$(TL list-sessions -F '#{session_name}' | grep -c '^v3_69-x$')" "1" "...never made twice (the dotted saved name is the same session)"
  assert_eq "$(grep -cF "session 'v3.69-x' exists — skipped" "$SHAPE_TMP/err")" "1" \
    "...and restore knew it existed (not a new-session that tmux happened to refuse)"
else
  assert_eq "$rc" "12" "tmux $(TL display -p '#{version}') keeps the dot: the saved v3.69-x exists and is skipped (exit 12)"
  assert_eq "$(TL list-sessions -F '#{session_name}' | grep -c '^v3_69-x$'):$(grep -cF "session 'v3_69-x' exists" "$SHAPE_TMP/err")" "1:0" \
    "...and the saved v3_69-x, another session there, is made"
fi
assert_eq "$(TL display -p -t "$(first_pane 1)" '#{pane_current_path}')" "$SHAPE_TMP/d2" "a session named 1 is placed, its pane in its saved directory"
# A trailing `:` keeps the target exact: without it tmux reads the `.` as a
# pane separator (probe 1.4), and on 3.8 the session was never killed.
if [ "$maps" = 1 ]; then TL kill-session -t '=v3_69-x:'; else TL kill-session -t '=v3.69-x:'; fi
TL kill-session -t '=1:'
if [ "$maps" = 1 ]; then
  # A tmux on PATH that logs each command shows the name new-session got.
  DSHIM="$SHAPE_TMP/dshim"; mkdir -p "$DSHIM"; : > "$SHAPE_TMP/dtmux.log"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\nexec "%s" "$@"\n' "$SHAPE_TMP/dtmux.log" "$(command -v tmux)" > "$DSHIM/tmux"
  chmod +x "$DSHIM/tmux"
  mkshape "v3.69-x:$SHAPE_TMP/d1"
  PATH="$DSHIM:$PATH" R restore >/dev/null 2>&1; rc=$?
  assert_eq "$rc:$(TL display -p -t "$(first_pane v3_69-x)" '#{pane_current_path}')" "0:$SHAPE_TMP/d1" \
    "a saved dotted name that does not exist is placed as v3_69-x (tmux $dots a dot)"
  assert_eq "$(grep ' new-session ' "$SHAPE_TMP/dtmux.log" | grep -c -- ' -s v3_69-x ')" "1" \
    "...because restore gave new-session the _ form, not the dotted name (review round 6, Fable N1)"
else
  # v3_69-x is still there; the saved v3.69-x is not it.
  mkshape "v3.69-x:$SHAPE_TMP/d1"
  R restore >/dev/null 2>&1; rc=$?
  assert_eq "$rc:$(TL display -p -t "$(first_pane v3.69-x)" '#{pane_current_path}')" "0:$SHAPE_TMP/d1" \
    "a saved v3.69-x is placed though v3_69-x exists (tmux keeps the dot)"
fi
TL kill-session -t '=v3_69-x:' 2>/dev/null; TL kill-session -t '=v3.69-x:' 2>/dev/null

echo "== session names with a backslash or \$ do not drift (R8.3) =="
stop_server
TL -f /dev/null new-session -d -s 'a\b' -c "$SHAPE_TMP/d1" 'ENV= exec /bin/sh'
TL new-session -d -s 'a$b' -c "$SHAPE_TMP/d1" 'ENV= exec /bin/sh'
before="$(TL list-sessions -F '#{session_name}' | sort)"
for cycle in 1 2; do
  R save >/dev/null 2>&1; stop_server; R restore >/dev/null 2>&1
  assert_eq "$(TL list-sessions -F '#{session_name}' | sort)" "$before" "cycle $cycle: the session names a person sees are the same, not grown ($(TL display -p '#{version}'))"
done

echo "== the bootstrap's first window is read back with the server's read rules (review round 5, Fable N1) =="
# A first window named a\$b, restored on a stopped server: the bootstrap
# path. Its name is read back to see whether tmux escaped it (from 3.7). That
# read must use this server's rules (roost_shape__read_rules: 3.2a and 3.4
# print `$` as `\$`); read before them, the name looked grown on 3.2a and
# 3.4 and was renamed. A tmux on PATH that logs each command shows whether a
# rename ran; before 3.7 none may (the name is stored as given there).
stop_server
TL -f /dev/null new-session -d -s nb -x 200 -y 50 -c "$SHAPE_TMP/d1" 'ENV= exec /bin/sh'
TL rename-window -t '=nb:' 'a\$b'
R save >/dev/null 2>&1; before="$(TL list-windows -a -F '#{window_name}')"; stop_server
TSHIM="$SHAPE_TMP/tshim"; mkdir -p "$TSHIM"; : > "$SHAPE_TMP/tmux.log"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\nexec "%s" "$@"\n' "$SHAPE_TMP/tmux.log" "$(command -v tmux)" > "$TSHIM/tmux"
chmod +x "$TSHIM/tmux"
PATH="$TSHIM:$PATH" R restore >/dev/null 2>&1; rc=$?
assert_eq "$rc:$(TL list-windows -a -F '#{window_name}')" "0:$before" "the first window's name is the same after a bootstrap restore"
case "$(TL display -p '#{version}')" in
  [0-2].*|3.[0-6]*)
    assert_eq "$(grep -c ' rename-window ' "$SHAPE_TMP/tmux.log")" "0" \
      "...and tmux $(TL display -p '#{version}') stores it as given, so it is not renamed" ;;
esac
stop_server

echo "== a bootstrap a person took keeps the person's window name (review round 6, Codex R6-B1) =="
# The bootstrap's first window name is put right only once restore knows
# the bootstrap is still its own (the claim won, the recheck passed). Here
# the person replaces the held bootstrap's pane and renames its window:
# restore skips the session, and must leave both as the person made them.
# The saved name holds a backslash, so a repair would rename it.
stop_server; rm -rf "$SD/restoring"
TL -f /dev/null new-session -d -s victim -n 'saved\name' -x 200 -y 50 -c "$SHAPE_TMP/d1" 'ENV= exec /bin/sh'
R save >/dev/null 2>&1; stop_server
H="$SHAPE_TMP/hold"; rm -f "$H"
ROOST_TEST_RESTORE_HOLD="$H" R restore --only victim >/dev/null 2>"$SHAPE_TMP/err" &
rpid=$!
i=0; while [ "$i" -lt 100 ] && [ -z "$(first_pane victim)" ]; do sleep 0.1; i=$((i+1)); done
bp="$(first_pane victim)"
# remain-on-exit is set just before the hold: from then on restore is held.
i=0; while [ "$i" -lt 100 ] && [ "$(TL show -pv -t "$bp" remain-on-exit 2>/dev/null)" != failed ]; do sleep 0.1; i=$((i+1)); done
TL respawn-pane -k -t "$bp" 'exec sleep 300'
TL rename-window -t '=victim:' personal-window
ppid_before="$(TL display -p -t "$bp" '#{pane_pid}')"
: > "$H"; wait "$rpid"; rc=$?
assert_eq "$rc:$(TL display -p -t '=victim:' '#{window_name}'):$(TL display -p -t "$bp" '#{pane_pid}')" "12:personal-window:$ppid_before" \
  "restore skips it (exit 12), and the person's window name and pane are as they made them ($(TL display -p '#{version}'))"
stop_server; rm -f "$H"

echo "== a bootstrap a person took after the claim keeps the person's window name (review round 7, Codex R7-B1) =="
# The same, but the person replaces the pane AFTER restore's claim won, and
# does not split it: the one-pane recheck still passes, and only the second
# look right before the respawn sees the person's command. The name is put
# right only there, when the respawn really happens, so here it stays the
# person's.
stop_server; rm -rf "$SD/restoring"
TL -f /dev/null new-session -d -s victim -n 'saved\name' -x 200 -y 50 -c "$SHAPE_TMP/d1" 'ENV= exec /bin/sh'
R save >/dev/null 2>&1; stop_server
H="$SHAPE_TMP/hold"; rm -f "$H"
ROOST_TEST_BOOT_HOLD_AFTER_CLAIM="$H" R restore --only victim >/dev/null 2>"$SHAPE_TMP/err" &
rpid=$!
# Held after the claim: the bootstrap's file is .used.
i=0; while [ "$i" -lt 100 ] && ! ls "$SD"/restoring/bootstrap.*.used >/dev/null 2>&1; do sleep 0.1; i=$((i+1)); done
bp="$(first_pane victim)"
TL respawn-pane -k -t "$bp" 'exec sleep 300'
TL rename-window -t '=victim:' personal-window
ppid_before="$(TL display -p -t "$bp" '#{pane_pid}')"
: > "$H"; wait "$rpid"; rc=$?
assert_eq "$(TL display -p -t '=victim:' '#{window_name}'):$(TL display -p -t "$bp" '#{pane_pid}')" "personal-window:$ppid_before" \
  "the person's window name and pane are as they made them (exit $rc, $(TL display -p '#{version}'))"
assert_contains "$(cat "$SHAPE_TMP/err")" "was changed by hand during placement" "...and restore says the pane was changed by hand"
stop_server; rm -f "$H"

echo "== a dead bootstrap's name record is not a later bootstrap's (review round 8, Codex R8-B1) =="
# Two saved sessions on a stopped server, each first window named. The first
# bootstrap passes its claim, then its server dies at restore's first look
# at its panes (a tmux on PATH kills the TEST server there, once), so its
# respawn never runs. Restore starts a fresh server for the second session:
# its pane and window ids are %0 and @0 again. A person splits that
# bootstrap after its claim and names the window. Restore skips it as
# changed by hand, and must not rename it with the first session's record.
stop_server; rm -rf "$SD/restoring"
{ printf '%s\n' 'roost-shape 1' 'server roost' "socket $SHAPE_SOCK" 'boot 1-1' \
    'saved 2026-10-28T12:00:00Z' 'gen 1' 'trigger save' 'roost 0.10.0' 'tmux 3.6' 'host h' ''
  n=0
  for nm in bfirst bsecond; do
    printf '%s\n' "session $nm" "id \$$n" '' "window $nm:1" "id @$n" "name $nm"'\\name' \
      "layout b25d,200x50,0,0,0" 'active 1' '' "pane $nm:1.0" "id %$n" "cwd $SHAPE_TMP/d1" ''
    n=$((n+1))
  done
} > "$SD/shape"
KSHIM="$SHAPE_TMP/kshim"; mkdir -p "$KSHIM"; rm -f "$SHAPE_TMP/killed"
H="$SHAPE_TMP/hold"; : > "$H"
cat > "$KSHIM/tmux" <<KSH
#!/bin/sh
case "\$*" in
  *'list-panes -t @0 -F #{pane_id}')
    if [ ! -e "$SHAPE_TMP/killed" ]; then
      : > "$SHAPE_TMP/killed"; rm -f "$H"
      "$(command -v tmux)" -S "$SHAPE_SOCK" kill-server; exit 1
    fi ;;
esac
exec "$(command -v tmux)" "\$@"
KSH
chmod +x "$KSHIM/tmux"
# The hold file exists, so the first bootstrap passes the after-claim hold;
# the kill removes it, so the second one waits there.
PATH="$KSHIM:$PATH" ROOST_TEST_BOOT_HOLD_AFTER_CLAIM="$H" R restore >/dev/null 2>"$SHAPE_TMP/err" &
rpid=$!
i=0; p=""; while [ "$i" -lt 150 ] && [ -z "$p" ]; do p="$(first_pane bsecond)"; [ -n "$p" ] || sleep 0.1; i=$((i+1)); done
# Both bootstraps of one run share one file name, so its .used says nothing
# here; a split before or after the claim takes the same split path.
sleep 1
TL split-window -d -t "$p" 'exec sleep 300'
TL rename-window -t "$p" personal-second
: > "$H"; wait "$rpid"; rc=$?
assert_eq "$([ -e "$SHAPE_TMP/killed" ] && echo killed):$p" "killed:%0" "the fixture: the first server died, and the second bootstrap is %0 again"
assert_eq "$rc:$(TL display -p -t "$p" '#{window_name}')" "12:personal-second" \
  "a split second bootstrap is skipped (exit 12) and keeps the person's window name ($(TL display -p '#{version}'))"
# The first server died with its window's panes not yet listed: on bash 4.4
# and later an array declared and never set is unbound under `set -u`, and
# restore stopped there (exit 1) before it reached the second session.
assert_eq "$(grep -c 'unbound variable' "$SHAPE_TMP/err")" "0" "...and restore did not stop on an unbound variable when the first server died"
stop_server; rm -f "$H"

echo "== a name record in the environment is not a record (review round 8, Fable N1) =="
# restore's own run state starts empty: a ROOST_RESTORE_BOOT_NAME_PANE that
# reaches it from the environment is not taken as a record. Split after the
# claim (the split fallback reads the record): the session is skipped,
# restore ends cleanly, and restoring/ is gone.
stop_server; rm -rf "$SD/restoring"
TL -f /dev/null new-session -d -s envsplit -n 'saved\name' -x 200 -y 50 -c "$SHAPE_TMP/d1" 'ENV= exec /bin/sh'
R save >/dev/null 2>&1; stop_server
H="$SHAPE_TMP/hold"; rm -f "$H"
ROOST_RESTORE_BOOT_NAME_PANE=%0 ROOST_TEST_BOOT_HOLD_AFTER_CLAIM="$H" R restore --only envsplit >/dev/null 2>"$SHAPE_TMP/err" &
rpid=$!
i=0; while [ "$i" -lt 100 ] && ! ls "$SD"/restoring/bootstrap.*.used >/dev/null 2>&1; do sleep 0.1; i=$((i+1)); done
TL split-window -d -t "$(first_pane envsplit)" 'exec sleep 300'
: > "$H"; wait "$rpid"; rc=$?
assert_eq "$rc:$(grep -c 'unbound variable' "$SHAPE_TMP/err"):$([ -e "$SD/restoring" ] && echo left || echo gone)" "12:0:gone" \
  "exported ROOST_RESTORE_BOOT_NAME_PANE=%0, split after the claim: exit 12, no unbound variable, restoring/ gone"
stop_server; rm -f "$H"

echo "== a session group comes back as a group (R7) =="
stop_server
TL -f /dev/null new-session -d -s gm -c "$SHAPE_TMP/d1" -x 200 -y 50 'ENV= exec /bin/sh'
TL new-session -d -t '=gm' -s gv
TL new-session -d -t '=gm' -s gw
R save >/dev/null 2>&1; npanes="$(grep -c '^pane ' "$SD/shape")"
stop_server; R restore >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
assert_eq "$rc" "0" "a three-member group restores, exit 0"
assert_eq "$(TL list-sessions -F '#{session_name} #{session_group}' | sort | tr '\n' ',')" "gm gm,gv gm,gw gm," "every member is back, in one group"
assert_eq "$(TL list-panes -a -F '#{pane_id}' | sort -u | wc -l | tr -d ' ')" "$npanes" "one copy of each saved pane, not one per member"
TL new-window -d -t '=gm:'
assert_eq "$(TL list-windows -t '=gv:' -F x | wc -l | tr -d ' ')" "2" "a window made in one member is visible in another"
stop_server

# --- restore: windows, splits, the saved layout (Task 1.13) -------------------
# strip LAYOUT -> the layout with its checksum and every pane id removed, so a
# layout compares by its cells alone (§8.1 test 1).
# strip LAYOUT -> the layout without what restore cannot keep: the pane ids,
# and the old form's checksum (which covers them). Both forms: CSUM,WxH,...
# up to tmux 3.7, JSON from 3.8, whose pane ids are its "I" members.
strip() { printf '%s\n' "$1" | sed -E 's/^[0-9a-f]{4},//; s/([0-9]+x[0-9]+,[0-9]+,[0-9]+),[0-9]+/\1/g; s/,"I":"%[0-9]+"//g'; }
# fleet -> one line per pane: session|window index|window name|pane index|@roost-name|directory
fleet() { TL list-panes -a -F '#{session_name}|#{window_index}|#{window_name}|#{pane_index}|#{@roost-name}|#{pane_current_path}' | sort; }
layouts() { TL list-windows -a -F '#{session_name}:#{window_index} #{window_layout} #{window_zoomed_flag}' | while read -r w l z; do printf '%s %s %s\n' "$w" "$(strip "$l")" "$z"; done | sort; }
# json5 -> session, window_name, window_index, pane_index, name of every pane, from status --json
json5() { R status --json 2>/dev/null | python3 -c 'import json,sys
d=json.load(sys.stdin)
for p in sorted(d.get("panes", []), key=lambda p: (p.get("session"), p.get("window_index"), p.get("pane_index"))):
    print(p.get("session"), p.get("window_name"), p.get("window_index"), p.get("pane_index"), p.get("name"))'; }
# fresh_server: a stopped server, then a new one with the restored conf's
# indices, so a fixture's indices are what restore's conf gives back.
fresh_server() {
  stop_server; rm -rf "$SD/restoring"
  TL -f /dev/null new-session -d -s scratch -x 200 -y 50 'sleep 600'
  TL set -g base-index 1; TL setw -g pane-base-index 1; TL set -g default-shell "$BASH_BIN"
  # roost.conf names a window after its pane's directory; the restored server
  # runs roost.conf, so the fixture's automatic names must follow the same rule.
  TL setw -g automatic-rename-format '#{b:pane_current_path}'
}
for d in d1 d2 d3 d4 d5 d6; do mkdir -p "$SHAPE_TMP/$d"; done

echo "== placement: sessions, windows, splits, layouts, zoom (§8.1 test 1) =="
fresh_server
TL new-session -d -s alpha -x 200 -y 50 -c "$SHAPE_TMP/d1" "$BASH_BIN"
TL kill-session -t '=scratch'
TL rename-window -t '=alpha:1' left-right
a1="$(first_pane alpha)"; TL set -p -t "$a1" @roost-name left
a2="$(TL split-window -h -d -P -F '#{pane_id}' -t "$a1" -c "$SHAPE_TMP/d2" "$BASH_BIN")"; TL set -p -t "$a2" @roost-name right
z1="$(TL new-window -d -P -F '#{pane_id}' -t '=alpha:5' -n zoomy -c "$SHAPE_TMP/d3" "$BASH_BIN")"
TL split-window -v -d -t "$z1" -c "$SHAPE_TMP/d4" "$BASH_BIN"
TL resize-pane -Z -t "$z1"
TL new-session -d -s beta -x 200 -y 50 -c "$SHAPE_TMP/d1" "$BASH_BIN"
TL rename-window -t '=beta:1' stacked
b1="$(first_pane beta)"
for d in d2 d3 d4 d5 d6; do TL split-window -v -d -t "$b1" -c "$SHAPE_TMP/$d" "$BASH_BIN"; TL select-layout -t '=beta:1' even-vertical; done
k="$(TL list-panes -t '=beta:1' -F '#{pane_id}' | tail -1)"
TL respawn-pane -k -t "$k" -c "$SHAPE_TMP/d6" -e STUB_IDENTIFY=1 "claude --resume 3fa32375-68cd-43c9-8bcf-fbb876b2db1e"
TL new-session -d -s gamma -x 200 -y 10 -c "$SHAPE_TMP/d1" "$BASH_BIN"
TL rename-window -t '=gamma:1' wide
g1="$(first_pane gamma)"
for d in d2 d3 d4 d5 d6; do TL split-window -h -d -t "$g1" -c "$SHAPE_TMP/$d" "$BASH_BIN"; TL select-layout -t '=gamma:1' even-horizontal; done
# The link goes into beta, never gamma: restore makes a session at the size
# of its LARGEST saved window, so a 200x50 window linked into gamma made it
# 200x50 and its splits never ran out of rows, which hid a build that splits
# by area in tmux's default direction (review round 3, Codex R3-B1, Fable N3).
TL link-window -s '=alpha:1' -t '=beta:9'
sleep 1
F1="$(fleet)"; L1="$(layouts)"; J1="$(json5)"
linked_id="$(TL show-options -pqv -t "$a1" @roost-id)"
R save >/dev/null 2>&1
stop_server; : > "$HOME/shells.log"; : > "$HOME/env.log"
# --no-resume: this case is placement's (§8.1 test 1), every pane a shell. Since
# Part 3 a plain restore puts a keyed pane in a waiting placeholder and then
# resumes it; tests/test-shape-resume.sh covers that.
R restore --no-resume >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
assert_eq "$rc" "0" "restore exits 0"
sleep 1
F2="$(fleet)"
assert_eq "$(printf '%s\n' "$F2" | grep -v '^beta|9|')" "$(printf '%s\n' "$F1" | grep -v '^beta|9|')" \
  "every pane is back: session, window index and name, pane index, name, directory (the first pane's included)"
# The linked window (alpha:1, linked as beta:9) is left out of THIS compare
# under both names: before restore its panes are listed twice, and status
# --json files each pane once, under whichever context it read — under a C
# locale tmux 3.4 prints a tab as `_` (docs/known-gaps.md), status falls back
# to reading each pane by id, and the two copies land under beta:9. The tmux
# listing compare above covers those panes byte for byte.
assert_eq "$(json5 | grep -v ' left-right ')" "$(printf '%s\n' "$J1" | grep -v ' left-right ')" "status --json agrees on session, window_name, window_index, pane_index, name"
L2="$(layouts)"
assert_eq "$(printf '%s\n' "$L2" | grep -v '^beta:9 ')" "$(printf '%s\n' "$L1" | grep -v '^beta:9 ')" \
  "every layout is the saved one (checksum and pane ids stripped); the zoomed window is zoomed"
assert_eq "$(TL list-panes -t '=beta:1' -F x | wc -l | tr -d ' ')" "6" "six stacked panes in a 200x50 window"
assert_eq "$(TL list-panes -t '=gamma:1' -F x | wc -l | tr -d ' ')" "6" "six side-by-side panes in a 200x10 window (the largest side, across it)"
assert_eq "$(TL display -p -t '=gamma:1' '#{window_width}x#{window_height}')" "200x10" "...gamma holds no taller window, so it was made 200x10"
zl="$(TL display -p -t '=alpha:5' '#{window_layout}')"
TL resize-pane -Z -t '=alpha:5'
assert_eq "$(strip "$(TL display -p -t '=alpha:5' '#{window_layout}')")" "$(strip "$(sed -n '/^window alpha:5$/,/^$/s/^layout //p' "$SD/shape")")" \
  "unzoomed after restore, the zoomed window's layout is the saved one (probe 1.1)"
assert_eq "$(TL display -p -t "$(first_pane alpha)" '#{window_width}x#{window_height}')" "200x50" "the first window is 200x50"
assert_eq "$(TL list-panes -t '=beta:9' -F x | wc -l | tr -d ' '):$(TL display -p -t '=beta:9' '#{window_linked}')" "2:0" \
  "a window linked into two sessions comes back as two windows (§3.2)"
copy_id="$(TL display -p -t '=beta:9.1' '#{@roost-id}')"
assert_eq "$(TL display -p -t '=alpha:1.1' '#{@roost-id}')" "$linked_id" "the first copy keeps its stable ID"
[ -n "$copy_id" ] && [ "$copy_id" != "$linked_id" ]; assert_true $? "the second copy gets a fresh stable ID"
assert_eq "$(TL display -p -t "$(TL list-panes -t '=beta:1' -F '#{pane_id}' | tail -1)" '#{pane_current_path}')" "$SHAPE_TMP/d6" \
  "a keyed pane is a shell in its directory (--no-resume)"
npl="$(TL list-panes -a -F x | wc -l | tr -d ' ')"
assert_eq "$(cut -d' ' -f1 "$HOME/shells.log" | sort -u | wc -l | tr -d ' ')" "$npl" "every pane, the first included, started a shell"
assert_eq "$(grep -c ' wired$' "$HOME/env.log")" "$npl" "...and every one of them is wired (ROOST_TMUX set)"
assert_eq "$(TL list-panes -a -F '#{pane_start_command}' | grep -vc roost-pane-shell)" "0" "every pane's start command is roost-pane-shell (§8.1 test 1, wired)"

echo "== four panes in a 4x4 window: the largest side, not the largest area (review round 3, Codex R3-B1) =="
# Splitting a 4x4 window three times leaves 2x2, 2x1 and 1x4. The largest
# AREA is a tie of 2x2 and 1x4, and the first of them, 2x2, cannot be split
# again (two columns, one goes to the border): a build that picks by area
# stops at three panes even across the right side. The largest SIDE is the
# 1x4, which splits. Pane headers are off (tmux's own default, set here on
# purpose): a header row would change every size above.
stop_server; rm -rf "$SD/restoring"
TL -f /dev/null new-session -d -s keep -c "$SHAPE_TMP/d1" 'sleep 600'
TL set -g default-shell "$BASH_BIN"; TL setw -g pane-border-status off
TL new-session -d -s mini -x 4 -y 4 -c "$SHAPE_TMP/d1" "$BASH_BIN"
m1="$(first_pane mini)"
m2="$(TL split-window -h -d -P -F '#{pane_id}' -t "$m1" -c "$SHAPE_TMP/d2" "$BASH_BIN")"
TL split-window -v -d -t "$m1" -c "$SHAPE_TMP/d3" "$BASH_BIN"
TL split-window -v -d -t "$m2" -c "$SHAPE_TMP/d4" "$BASH_BIN"
assert_eq "$(TL list-panes -t '=mini:' -F x | wc -l | tr -d ' '):$(TL display -p -t "$m1" '#{window_width}x#{window_height}')" "4:4x4" \
  "the fixture: four panes in a 4x4 window"
R save >/dev/null 2>&1; TL kill-session -t '=mini'
R restore --only mini >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
assert_eq "$rc:$(TL list-panes -t '=mini:' -F x | wc -l | tr -d ' ')" "0:4" "restored: exit 0 and all four panes"

echo "== a restored session keeps its saved size for the windows after it, in either layout form (tmux 3.8) =="
# Restore makes each session at its largest saved layout (-x/-y), and tmux
# keeps that as the session's default-size: a window made in it later, by
# the person before a client attaches, is that size. select-layout widens a
# window to its saved layout whatever size it was made at (measured on 3.6
# and 3.8), so the windows restore builds cannot tell a wrong size; this
# can. tmux 3.8 prints the layout as JSON (docs/airig/probes/persist-1-tmux38.md),
# and a size read in the old form only fell back to 80x24 there. Same server
# as above.
TL new-session -d -s tall -x 200 -y 50 -c "$SHAPE_TMP/d1" "$BASH_BIN"
TL split-window -v -d -t '=tall:' -c "$SHAPE_TMP/d1" "$BASH_BIN"
R save >/dev/null 2>&1; TL kill-session -t '=tall'
R restore --only tall >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
TL new-window -d -t '=tall:' "$BASH_BIN"
assert_eq "$rc:$(TL list-windows -t '=tall:' -F '#{window_width}x#{window_height}' | tr '\n' ' ')" "0:200x50 200x50 " \
  "a window made after restore is the saved 200x50, not 80x24 ($(TL display -p '#{version}'))"

echo "== odd names come back exactly, twice (probe 1.3, R8.3) =="
fresh_server
ODDN=('sp ace' 'a$b' "a'b" 'a"b' 'a#b' 'trail ' 'a🐓b' 'a\b')
TL new-session -d -s v3.69-x -x 200 -y 50 -c "$SHAPE_TMP/d1" "$BASH_BIN"
TL new-session -d -s 1 -x 200 -y 50 -c "$SHAPE_TMP/d1" "$BASH_BIN"
TL kill-session -t '=scratch'
for v in "${ODDN[@]}"; do
  mkdir -p "$SHAPE_TMP/o/$v"
  w="$(TL new-window -d -P -F '#{window_id}' -t '=1:' -c "$SHAPE_TMP/o/$v" "$BASH_BIN")"
  TL rename-window -t "$w" "$v"
done
sleep 1
before="$(fleet)"
for cycle in 1 2; do
  R save >/dev/null 2>&1; stop_server; R restore >/dev/null 2>&1; sleep 1
  assert_eq "$(fleet)" "$before" "cycle $cycle: window names and directories with odd characters are the same, none grown ($(TL display -p '#{version}'))"
done

echo "== (i) a pane placement made, used during placement (§8.1 test 2 i, unkeyed) =="
fresh_server
# The two-pane session comes FIRST: ROOST_TEST_PLACE_HOLD holds at the first
# window restore builds, and this case needs that window held.
mkshape "two:$SHAPE_TMP/d1" "keepme:$SHAPE_TMP/d1"
# The fixture must be what the case thinks it is: the edit refuses (exit 1)
# when the window it rewrites is not there, and an error in the edit itself
# fails the case instead of leaving the one-pane shape (review round 7,
# Codex NOTE: `%9` in a %-formatted string raised, and the two-pane case
# never ran).
python3 - "$SD/shape" "$SHAPE_TMP/d2" <<'PYS'
import sys
p, d = sys.argv[1], sys.argv[2]
s = open(p).read()
old = "window two:1\nid @0\nlayout b25d,200x50,0,0,0"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "window two:1\nid @0\nlayout 9d6f,200x50,0,0{100x50,0,0,0,99x50,101,0,9}")
s += "pane two:1.1\nid %9\ncwd " + d + "\n\n"
open(p, "w").write(s)
PYS
assert_eq "$?:$(grep -c '^pane two:1\.' "$SD/shape")" "0:2" "the fixture: the saved window two:1 holds two panes"
TL kill-session -t '=scratch' 2>/dev/null; TL -f /dev/null new-session -d -s other 'sleep 600'; TL set -g default-shell "$BASH_BIN"
rm -f "$H"
ROOST_TEST_PLACE_HOLD="$H" R restore >/dev/null 2>"$SHAPE_TMP/err" &
rpid=$!
i=0; while [ "$i" -lt 50 ] && [ "$(TL list-panes -t '=two:' -F x 2>/dev/null | wc -l | tr -d ' ')" != 2 ]; do sleep 0.1; i=$((i+1)); done
sleep 0.5
tp="$(TL list-panes -t '=two:' -F '#{pane_id}' | tail -1)"
TL send-keys -t "$tp" x; shells_wait "$tp"; sleep 0.3
TL send-keys -t "$tp" 'sleep 60' Enter; sleep 0.5
tpid="$(TL display -p -t "$tp" '#{pane_pid}')"; spid="$(pgrep -P "$tpid" sleep | head -1)"
: > "$H"; wait "$rpid"; rc=$?
assert_eq "$rc" "0" "released: exit 0"
assert_eq "$(TL display -p -t "$tp" '#{pane_pid}')" "$tpid" "the used pane is the person's: its pane_pid unchanged"
kill -0 "$spid" 2>/dev/null; assert_true $? "...and the sleep started in it still runs"
assert_contains "$(cat "$SHAPE_TMP/err")" "($tp) was taken by a key during placement; left as it is" "...and restore says it left that pane to the person"
assert_eq "$(TL display -p -t "$(TL list-panes -t '=two:' -F '#{pane_id}' | head -1)" '#{pane_current_path}')" "$SHAPE_TMP/d1" "every other pane is placed as saved"

echo "== (j) won, then changed by hand: the person's (§8.1 test 2 j) =="
fresh_server
mkshape "solo:$SHAPE_TMP/d1"
TL kill-session -t '=scratch' 2>/dev/null; TL -f /dev/null new-session -d -s other 'sleep 600'; TL set -g default-shell "$BASH_BIN"
rm -f "$H"
ROOST_TEST_PLACE_HOLD_AFTER_USED="$H" R restore >/dev/null 2>"$SHAPE_TMP/err" &
rpid=$!
i=0; while [ "$i" -lt 50 ] && ! ls "$SD/restoring/"place.*.used >/dev/null 2>&1; do sleep 0.1; i=$((i+1)); done
jp="$(first_pane solo)"; used="$(ls "$SD/restoring/"place.*.used)"
TL respawn-pane -k -t "$jp" 'sleep 60'; sleep 0.3
jpid="$(TL display -p -t "$jp" '#{pane_pid}')"
: > "$H"; wait "$rpid"; rc=$?
assert_eq "$rc" "0" "released: exit 0"
# The file's own .taken rename is gone with restoring/ (§3.5 step 4), so the
# person-owned row is read from what restore says it did.
assert_contains "$(cat "$SHAPE_TMP/err")" "pane solo:1.0 ($jp) was changed by hand during placement; left as it is" \
  "restore names the pane it left to the person (T2: the person-owned row)"
assert_eq "$(TL display -p -t "$jp" '#{pane_pid}:#{pane_current_command}')" "$jpid:sleep" "...and the sleep is alive, the pane untouched"

echo "== hand-edited copies (§8.1 test 5, the restore half) =="
fresh_server
TL new-session -d -s hand -x 200 -y 50 -c "$SHAPE_TMP/d1" "$BASH_BIN"
TL kill-session -t '=scratch'
TL split-window -h -d -t '=hand:1' -c "$SHAPE_TMP/d2" "$BASH_BIN"
R save >/dev/null 2>&1
cp "$SD/shape" "$SHAPE_TMP/hand.shape"
stop_server
awk -v RS= -v ORS='\n\n' '!/^pane hand:1\.2\n/' "$SHAPE_TMP/hand.shape" > "$SD/shape"
R restore >/dev/null 2>"$SHAPE_TMP/err"
assert_eq "$(TL list-panes -t '=hand:1' -F x | wc -l | tr -d ' ')" "1" "a copy with a deleted pane block does not restore that pane"
stop_server
sed 's/hand/renamed/' "$SHAPE_TMP/hand.shape" > "$SD/shape"
R restore >/dev/null 2>&1; rc=$?
assert_eq "$rc:$(TL list-sessions -F '#{session_name}')" "0:renamed" "a session renamed with its addresses is created under the new name"

echo "== the K-pane fallback names every block it could not place =="
# A 4x2 window: with the largest-side rule a 20x6 one still holds six panes,
# so the case needs a window that really cannot.
fresh_server
TL kill-session -t '=scratch' 2>/dev/null; TL -f /dev/null new-session -d -s other 'sleep 600'; TL set -g default-shell "$BASH_BIN"
{ printf '%s\n' 'roost-shape 1' 'server roost' "socket $SHAPE_SOCK" 'boot 1-1' 'saved 2026-10-28T12:00:00Z' \
    'gen 1' 'trigger save' 'roost 0.10.0' 'tmux 3.6' 'host h' '' 'session tiny' 'id $0' '' \
    'window tiny:1' 'id @0' 'layout 0000,4x2,0,0[4x1,0,0,0,4x0,0,1,1]' '' 
  for n in 0 1 2 3 4 5; do
    printf '%s\n' "pane tiny:1.$n" "id %$n" "cwd $SHAPE_TMP/d1"
    case $n in 4) printf '%s\n' 'harness claude' 'session_id 3fa32375-68cd-43c9-8bcf-fbb876b2db1e' ;;
               5) printf '%s\n' 'harness codex' 'session_id 0b5e1c2a-7d4f-4e61-9a3b-5c2d1e0f9a87' ;; esac
    printf '\n'
  done; } > "$SD/shape"
R restore >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
placed="$(TL list-panes -t '=tiny:1' -F x | wc -l | tr -d ' ')"
assert_eq "$rc" "13" "a window that cannot hold every saved pane: exit 13"
[ "$placed" -ge 1 ] && [ "$placed" -lt 6 ]; assert_true $? "...the panes that fit are placed ($placed)"
assert_contains "$(cat "$SHAPE_TMP/err")" "pane tiny:1.5 not placed" "...and every block not placed is named"
assert_contains "$(cat "$SHAPE_TMP/err")" "codex 0b5e1c2a-7d4f-4e61-9a3b-5c2d1e0f9a87" "...with its key"
assert_contains "$(cat "$SHAPE_TMP/err")" "roost revive" "...and how to bring it back"
stop_server

# --- restore: --dry-run, --list, --from, --only, directories (Task 1.14) -------
echo "== --dry-run: the plan as one tree, nothing started (§4.3) =="
fresh_server
TL new-session -d -s alpha -x 200 -y 50 -c "$SHAPE_TMP/d1" "$BASH_BIN"
TL kill-session -t '=scratch'
TL rename-window -t '=alpha:1' main
ap="$(first_pane alpha)"; TL set -p -t "$ap" @roost-name promo
mkdir -p "$SHAPE_TMP/gone"
kp="$(TL split-window -d -P -F '#{pane_id}' -t "$ap" -c "$SHAPE_TMP/gone" -e STUB_IDENTIFY=1 "claude --resume 3fa32375-68cd-43c9-8bcf-fbb876b2db1e")"
xp="$(TL split-window -d -P -F '#{pane_id}' -t "$ap" -c "$SHAPE_TMP/d2" \
  "$ROOST identify --session 6a7b8c9d-1e2f-4a3b-8c4d-5e6f7a8b9c0d --cwd $SHAPE_TMP/d2 --harness codex; exec $BASH_BIN")"
TL new-session -d -s beta -x 200 -y 50 -c "$SHAPE_TMP/d3" "$BASH_BIN"
sleep 1.5
# Since Part 4 the identifies above save by themselves, in the background
# (§3.4); this save is meant to be the person's, so theirs are let finish and
# the directory starts empty.
shape_settle "$SD"; rm -rf "$SD"
R save >/dev/null 2>&1
rmdir "$SHAPE_TMP/gone"
stamp="$(sed -n 's/^saved //p;/^$/q' "$SD/shape" | tr -d ':-')-$(sed -n 's/^gen //p;/^$/q' "$SD/shape")"
stop_server
out="$(R restore --dry-run 2>"$SHAPE_TMP/err")"; rc=$?
# 13, not 0, since Part 3: a keyed pane whose directory is gone cannot be
# resumed, a reason listed (§8.1 test 3b).
assert_eq "$rc" "13" "--dry-run with no server: exit 13 (a keyed pane's directory is gone), what the real run would give"
assert_prefix "$out" "from $stamp (the newest save; saved " "the first line names the save and why it was picked"
assert_contains "$out" $'\nsession alpha\n  window 1 main\n    pane 1 promo' "sessions, two-space windows, four-space panes"
assert_contains "$(printf '%s\n' "$out" | grep "$SHAPE_TMP/gone")" "claude" "a keyed pane shows its harness"
assert_contains "$(printf '%s\n' "$out" | grep "$SHAPE_TMP/gone")" "shell in ~, not resumed: directory gone" "...and a gone directory"
assert_contains "$(printf '%s\n' "$out" | grep "$SHAPE_TMP/d2")" "not resumed: stale (exited codex)" "a stale pane says why"
assert_contains "$out" $'\nsession beta\n' "every session is in the tree"
TL ls >/dev/null 2>&1; assert_eq "$?" "1" "--dry-run never starts a server"
printf '%s' "$out" | LC_ALL=C grep -q "$(printf '\033')"; assert_eq "$?" "1" "no colour when stdout is a pipe"
R restore >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
assert_eq "$rc" "13" "the real run gives the same exit code"
assert_contains "$(cat "$SHAPE_TMP/err")" "directory $SHAPE_TMP/gone is gone; a shell in the home directory" "a gone directory: one stderr line (§8.1 test 3a)"
assert_eq "$(TL list-panes -t '=alpha:1' -F '#{pane_current_path}' | grep -cx "$HOME")" "1" "...and that pane is a shell in the home directory"
out="$(R restore --dry-run 2>/dev/null)"; rc=$?
assert_eq "$rc" "12" "--dry-run against a running server where the sessions exist: exit 12"
assert_contains "$out" "session alpha (exists - skipped, 3 panes not restored)" "...naming each skipped session"

echo "== --dry-run and --list only look: they make no shape directory (review round 1, Fable N6) =="
nd="$SHAPE_TMP/never-made"
ROOST_SHAPE_DIR="$nd" ROOST_SOCKET=roost "$ROOST" restore --dry-run >/dev/null 2>&1
ROOST_SHAPE_DIR="$nd" ROOST_SOCKET=roost "$ROOST" restore --list >/dev/null 2>&1
[ ! -e "$nd" ]; assert_true $? "neither makes the shape directory of a server with no save"

echo "== --list: every save, the one restore would pick marked (§3.6) =="
# Settled first: since Part 4 a hook or a background identify may still be
# saving, and this line is about the person's own save being the newest.
shape_settle "$SD"
TL rename-window -t '=beta:1' changed; shape_settle "$SD"; R save >/dev/null 2>&1
lst="$(R restore --list 2>&1)"; rc=$?
assert_eq "$rc" "0" "--list exits 0"
assert_eq "$(printf '%s\n' "$lst" | grep -c '^[* ] [0-9]\{8\}T[0-9]\{6\}Z-[0-9]')" "$((1 + $(ls "$SD/history" | wc -l)))" "shape and every history save, one line each"
assert_contains "$(printf '%s\n' "$lst" | grep '^\*')" "shape" "the newest, shape, is marked as the one restore picks"
assert_contains "$(printf '%s\n' "$lst" | grep "$stamp")" "save  2 sessions, 2 windows, 4 panes" "a line holds its trigger and counts"

echo "== --from STAMP-GEN, --from FILE, another host =="
# The copies the cases below restore are taken NOW: since Part 4 every
# restore ends with its own save (§3.4, --trigger restore), so after the
# first restore `shape` is what that restore placed, not this fleet.
sed 's/^host .*/host elsewhere.example/' "$SD/shape" > "$SHAPE_TMP/copy.shape"
cp "$SD/shape" "$SHAPE_TMP/only.shape"
stop_server
# --no-resume: this case is about which save is read; that save's keyed pane
# has a gone directory, which a resuming restore reports as 13 (§8.1 test 3b).
R restore --no-resume --from "$stamp" >/dev/null 2>&1; rc=$?
# Not the window's NAME: in that save beta's window is named automatically
# (from its pane's directory), and tmux sets an automatic name on its own
# timer, so a read right after restore found it empty once in about ten
# runs on 3.8 (review round 7, Codex NOTE). What the save holds is read
# instead: the window, its pane's directory, and that its name is left
# automatic (the newer shape names it `changed`, which turns that off).
assert_eq "$rc:$(TL list-windows -t '=beta:' -F '#{window_index}|#{automatic-rename}'):$(TL display -p -t "$(first_pane beta)" '#{pane_current_path}')" \
  "0:1|1:$SHAPE_TMP/d3" "--from STAMP-GEN restores that save from history/"
stop_server
R restore --from "$SHAPE_TMP/copy.shape" >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
assert_eq "$rc:$(TL list-windows -t '=beta:' -F '#{window_name}')" "0:changed" "--from FILE restores a copy"
assert_contains "$(cat "$SHAPE_TMP/err")" "elsewhere.example" "...and a copy from another host says so in one line, then restores"
stop_server
R restore --from 20000101T000000Z-1 >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
assert_eq "$rc" "2" "--from a STAMP-GEN that is not there: exit 2"

echo "== --only (§4.3) =="
# Each from the same copy, by path: a restore of beta alone would otherwise
# leave a `shape` holding beta alone for the next case (Part 4's final save).
R restore --from "$SHAPE_TMP/only.shape" --only beta >/dev/null 2>&1; rc=$?
assert_eq "$rc:$(TL list-sessions -F '#{session_name}' | tr '\n' ' ')" "0:beta " "--only SESSION places that session alone"
stop_server
R restore --from "$SHAPE_TMP/only.shape" --only alpha:1 >/dev/null 2>&1
assert_eq "$(TL list-sessions -F '#{session_name}' | tr '\n' ' ')" "alpha " "--only SESSION:WINDOW places that window's session with it"
stop_server
# The pane's id in THIS save: the newest save was made on a restored
# server, whose pane ids are not the fixture's.
oldxp="$(awk -v RS= -v d="cwd $SHAPE_TMP/d2" 'index($0 "\n", "\n" d "\n") && /^pane / { sub(/.*\nid /, ""); sub(/\n.*/, ""); print }' "$SHAPE_TMP/only.shape")"
R restore --from "$SHAPE_TMP/only.shape" --only "$oldxp" >/dev/null 2>"$SHAPE_TMP/err"
assert_eq "$(TL list-panes -a -F '#{pane_current_path}')" "$SHAPE_TMP/d2" "--only %OLD places that one pane"
stop_server
out="$(R restore --only nosuch 2>&1)"; rc=$?
assert_eq "$rc" "2" "--only that matches nothing: exit 2"
assert_contains "$out" "nosuch" "...naming the selector"

echo "== a group in --only, --dry-run and --list (R7) =="
fresh_server
TL new-session -d -s gm -x 200 -y 50 -c "$SHAPE_TMP/d1" "$BASH_BIN"
TL kill-session -t '=scratch'
TL new-session -d -t '=gm' -s gv
R save >/dev/null 2>&1
stop_server
out="$(R restore --dry-run 2>/dev/null)"
assert_contains "$out" "session gv (joins gm's group)" "--dry-run names a later member once, as joining its group"
assert_eq "$(printf '%s\n' "$out" | grep -c '^session ')" "2" "...each session one line"
lst="$(R restore --list 2>&1)"
assert_contains "$(printf '%s\n' "$lst" | grep -A1 '^\*')" "sessions: gm, gv (joins gm's group)" \
  "--list names each save's sessions, a later member once as joining its group (R7)"
TL -f /dev/null new-session -d -s other 'sleep 600'
before="$(TL list-sessions -F '#{session_name}')"
R restore --only gv >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
assert_eq "$rc" "16" "--only a later member whose first member is not on the server: exit 16"
assert_eq "$(TL list-sessions -F '#{session_name}')" "$before" "...nothing done"
assert_contains "$(cat "$SHAPE_TMP/err")" "gm" "...naming the first member it needs"
R restore --only gm >/dev/null 2>&1; rc=$?
assert_eq "$rc:$(TL list-sessions -F '#{session_name} #{session_group}' | grep -c ' gm$')" "0:2" "--only the first member brings its later members"
TL kill-session -t '=gv'
R restore --only gv >/dev/null 2>&1; rc=$?
assert_eq "$rc:$(TL display -p -t '=gv:' '#{session_group}')" "0:gm" "--only a later member alone joins a first member already on the server"

echo "== no save, and a malformed one =="
stop_server
mv "$SD/shape" "$SHAPE_TMP/kept.shape"
R restore >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
assert_eq "$rc" "2" "no shape for this server: exit 2"
TL -f /dev/null new-session -d -s live 'sleep 600'
before="$(TL list-sessions -F '#{session_name}'; TL list-panes -a -F '#{pane_id}')"
# The notes and the header, through their blank line (#234: a save starts
# with `#` notes, so the header is no longer a fixed eleven lines).
{ sed '/^$/q' "$SHAPE_TMP/kept.shape"; printf '%s\n' 'session broken' 'id $0' '' 'pane broken:1.0' 'id %0' 'cwd /tmp'; } > "$SD/shape"
badline=$(( $(sed '/^$/q' "$SHAPE_TMP/kept.shape" | wc -l) + 4 ))
R restore >/dev/null 2>"$SHAPE_TMP/err"; rc=$?
assert_eq "$rc" "16" "a malformed shape: exit 16"
assert_eq "$(TL list-sessions -F '#{session_name}'; TL list-panes -a -F '#{pane_id}')" "$before" "...and a listing before and after is identical (create nothing)"
assert_contains "$(cat "$SHAPE_TMP/err")" "line $badline:" "...naming the line ($badline, the notes counted)"
mv "$SHAPE_TMP/kept.shape" "$SD/shape"
stop_server

echo "== renumber-windows: the --dry-run tree notes it only when the person's own conf sets it (#233) =="
# roost's own conf (tmux/roost.conf) turns renumber-windows on for every
# server roost starts, so a note that fires on it fires on every dry run and
# every restore offer's preview, and its "in your tmux conf" names a setting
# the person never made. Noted only when the person's own roost.conf turns
# it on, and naming that file. The server here is started by roost (a
# spawn), so it loads tmux/roost.conf, and its user conf is RX's.
RN="$SHAPE_TMP/rn/roost"; mkdir -p "$SHAPE_TMP/rn"
RX="$SHAPE_TMP/rnconf"; mkdir -p "$RX/roost"; UC="$RX/roost/roost.conf"
R2() { XDG_CONFIG_HOME="$RX" ROOST_SOCKET="$RN" "$ROOST" "$@"; }
R2 spawn numbered sh >/dev/null 2>&1
assert_eq "$(tmux -S "$RN" show -gv renumber-windows 2>/dev/null)" "on" "(the control) a server roost starts has renumber-windows on, from roost's own conf"
R2 save >/dev/null 2>&1
out="$(R2 restore --dry-run 2>/dev/null)"
assert_contains "$out" "from " "(the control) the dry run printed its tree"
assert_not_contains "$out" "renumber-windows" "running, roost's own conf only: no note"
tmux -S "$RN" kill-server 2>/dev/null; sleep 0.3
out="$(R2 restore --dry-run 2>/dev/null)"
assert_contains "$out" "from " "(the control) stopped: the dry run printed its tree"
assert_not_contains "$out" "renumber-windows" "stopped, roost's own conf only: no note"
printf '%s\n' 'set -g renumber-windows on' > "$UC"
out="$(R2 restore --dry-run 2>/dev/null)"
assert_contains "$out" "note: renumber-windows is on in your roost.conf ($UC)" "stopped, the person's conf sets it: the note names that file"
R2 spawn again sh >/dev/null 2>&1
out="$(R2 restore --dry-run 2>/dev/null)"
assert_contains "$out" "note: renumber-windows is on in your roost.conf ($UC)" "running, the person's conf sets it: the note names that file"
tmux -S "$RN" set -g renumber-windows off
out="$(R2 restore --dry-run 2>/dev/null)"
assert_not_contains "$out" "renumber-windows" "...and turned off on the running server since: no note"
tmux -S "$RN" kill-server 2>/dev/null; sleep 0.3
printf '%s\n' 'set -g renumber-windows on' 'set -g renumber-windows off' > "$UC"
out="$(R2 restore --dry-run 2>/dev/null)"
assert_not_contains "$out" "renumber-windows" "stopped, the person's conf turns it on then off: no note (the last line wins)"
# Every spelling tmux reads as on or off (fix round 1; measured on tmux
# 3.6): the note follows the value, not the word.
for v in on '"on"' "'on'" yes 1 ON; do
  printf 'set -g renumber-windows %s\n' "$v" > "$UC"
  assert_contains "$(R2 restore --dry-run 2>/dev/null)" "note: renumber-windows is on" "stopped, the person's conf says $v: the note"
done
for v in off '"off"' no 0; do
  printf '%s\n' 'set -g renumber-windows on' "set -g renumber-windows $v" > "$UC"
  assert_not_contains "$(R2 restore --dry-run 2>/dev/null)" "renumber-windows" "stopped, on then $v: no note"
done

echo "== the --dry-run tree keeps its columns whatever the directory's length (#233) =="
# Each pane line is `pane IDX NAME CWD HARNESS ACTION`. NAME and CWD were
# padded to 12 and 30 characters, so a directory longer than 30 pushed its
# harness column right, and one shorter than the others (/tmp beside the
# usual long paths) left its own harness column out of line with theirs. The
# columns are now as wide as the longest NAME and CWD in the tree. Measured
# in characters: one directory holds a two-byte character (built with
# printf), and must line up with the rest on a terminal, which counts it as
# one. It is not the longest directory, so it is padded: bash 3.2's printf
# pads by bytes, and would leave its line one column short.
#
# That proves anything only under a UTF-8 locale (fix round 1, both
# reviewers): under C, `${#v}` counts bytes in the code AND in `col` below,
# so byte padding would line up too. So this block pins the first UTF-8
# locale this machine has, checked by the count itself, and says so when
# there is none rather than passing for nothing.
U8=""
for loc in C.UTF-8 en_US.UTF-8 C.utf8 en_US.utf8; do
  [ "$(LC_ALL=$loc bash -c 'v=$(printf "caf\303\251"); printf %s ${#v}' 2>/dev/null)" = 4 ] && { U8="$loc"; break; }
done
U8_WAS="${LC_ALL-unset}"
if [ -n "$U8" ]; then
  export LC_ALL="$U8"
  v="$(printf 'caf\303\251')"
  assert_eq "${#v}" "4" "(the control) under $U8, café is 4 characters"
else
  echo "  SKIP: no UTF-8 locale here; the two-byte directory below proves nothing about byte padding"
fi
CD="$SHAPE_TMP/cols"; CE="$CD/$(printf 'caf\303\251')"; CL="$CD/a-much-longer-directory-name-than-the-others"
mkdir -p "$CD/one" "$CE" "$CL"
CF="$SHAPE_TMP/cols.shape"
{ printf '%s\n' 'roost-shape 1' 'server roost' "socket $RN" 'boot 1700000000-11' \
    'saved 2026-11-01T10:00:00Z' 'gen 5' 'trigger save' 'roost 0.10.0' 'tmux 3.6' "host $(uname -n)" ''
  printf '%s\n' 'session cols' 'id $0' '' 'window cols:1' 'id @0' 'layout b25d,200x50,0,0,0' 'active 1' ''
  printf '%s\n' 'pane cols:1.0' 'id %1' 'cwd /tmp' ''
  printf '%s\n' 'pane cols:1.1' 'id %2' "cwd $CD/one" 'name a-name-longer-than-twelve' 'harness claude' "session_id 3fa3c0de-7171-4abc-8def-0000000000c1" ''
  printf '%s\n' 'pane cols:1.2' 'id %3' "cwd $CE" ''
  printf '%s\n' 'pane cols:1.3' 'id %4' "cwd $CL" ''
} > "$CF"; chmod 600 "$CF"
out="$(R2 restore --dry-run --from "$CF" 2>/dev/null)"
pl="$(printf '%s\n' "$out" | grep '^    pane ')"
assert_eq "$(printf '%s\n' "$pl" | grep -c .)" "4" "(the control) the tree has the four pane lines"
# col LINE FIELD -> where the column after FIELD starts, in characters.
col() { local rest="${1#*"$2"}" r2; r2="${rest#"${rest%%[! ]*}"}"; printf '%s' "$(( ${#1} - ${#r2} ))"; }
cwds=""; names=""
while IFS= read -r l; do
  case "$l" in *"$CE"*) c="$CE" ;; *"$CL"*) c="$CL" ;; *"$CD/one"*) c="$CD/one" ;; *) c="/tmp" ;; esac
  cwds="$cwds $(col "$l" "$c")"
  case "$l" in *a-name-longer-than-twelve*) n=a-name-longer-than-twelve ;; *) n=" -" ;; esac
  names="$names $(col "$l" "$n")"
done <<< "$pl"
assert_eq "$(printf '%s\n' $cwds | sort -u | grep -c .)" "1" "the harness column starts at one place on every pane line ($cwds)"
assert_eq "$(printf '%s\n' $names | sort -u | grep -c .)" "1" "...and so does the directory column, past a long name ($names)"
if [ "$U8_WAS" = unset ]; then unset LC_ALL; else export LC_ALL="$U8_WAS"; fi

canary_check
printf '\n%d passed, %d failed\n' "$ROOST_TESTS_PASS" "$ROOST_TESTS_FAIL"
[ "$ROOST_TESTS_FAIL" -eq 0 ]
