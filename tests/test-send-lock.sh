#!/usr/bin/env bash
# tests/test-send-lock.sh — two `roost send`s at once must each deliver their
# own message, whole and on its own, and must not share a turn number (#175).
#
# THE BUG, MEASURED before anything here was written, with the real bin/roost
# on a throwaway server and a TUI that does not echo a paste (tmux 3.5a, bash
# 5 on Linux; tmux 3.5a, bash 3.2 on macOS):
#
#   same pane, 15 trials (Linux):  7 silent losses — both exit 0, one message
#                                  never submitted; 8 loud — one sender exit 1,
#                                  "failed to paste text … (pane may have
#                                  died)" on a healthy pane; 0 clean
#   different panes, 15 (Linux):   15 with one sender failing the same way
#   same pane, 6 trials (macOS):   6 loud, 0 clean
#   different panes, 6 (macOS):    6 with one sender failing
#
# Three causes, one fix each: every send loaded its text into ONE tmux buffer
# named roost-send (now one per process); nothing kept two senders out of one
# input box, so the head-check retry's C-u erased the other sender's paste (now
# a per-pane lock, scripts/lib/roost-panelock.sh); and a re-paste that tmux
# refused was swallowed by `|| true` (now said and stopped on).
#
# The fixture is tests/fixtures/cold-start-tui.py with no startup delay and
# `draw`: a TUI that does not echo a paste and draws a placeholder for it,
# the shape pi, opencode 2 and Claude Code all have. That shape is what puts
# `send` into its head-check retry loop — C-u, re-paste — which is where one
# sender erased the other's text. The placeholder drawn is `[Pasted blob #N]`,
# a shape roost does NOT recognise: since #176 a new Claude, pi or opencode 2
# placeholder is proof of delivery and ends the loop at once, so a fixture
# drawing one of those would never reach the step this file is about. A
# harness whose wording changes still lands here, which is why it stays
# tested. @roost-send-ready-timeout is 2 here, not 15:
# enough for exactly one C-u + re-paste per send, which is the dangerous step,
# and it keeps the file quick.
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOST="$HERE/bin/roost"
HOOK="$HERE/scripts/roost-agent-state"
TUI="$HERE/tests/fixtures/cold-start-tui.py"
AGENT="$HERE/tests/fixtures/turn-agent.sh"

# Records are on, for the turn-number case at the end — tests/lib.sh switches
# them off for the suite. HOME and the XDG dirs point at a canary directory the
# last block checks, the way tests/test-send-turn.sh does.
work="$(mktemp -d /tmp/amx.XXXX)"
s="$work/roost"          # a PATH ending in /roost: the hook acts only on those
export ROOST_RECORD_DIR="$work/rec"
export HOME="$work/canary" XDG_CONFIG_HOME="$work/canary/config" \
       XDG_STATE_HOME="$work/canary/state" XDG_DATA_HOME="$work/canary/data"
mkdir -p "$work/canary"
trap 'tmux -S "$s" kill-server 2>/dev/null; rm -rf "$work"' EXIT

tmux -S "$s" -f /dev/null new-session -d -x 200 -y 50 'ENV= exec /bin/sh'
export ROOST_SOCKET="$s"
T() { tmux -S "$s" "$@"; }
state() { T display-message -p -t "$1" '#{@agent_state}' 2>/dev/null; }

# newtui LINES_FILE -> %N, once its prompt is drawn. Submitted lines go to the
# file, never to the screen, so a test cannot mistake text still sitting in
# the input box for a delivery.
printf '%s\n' '[Pasted blob #%(n)d]' >"$work/template"
newtui() {
  local p n=50
  p="$(T new-window -d -P -F '#{pane_id}' "exec python3 $TUI 0 $1 0 draw $work/template")"
  require_pane "$p" "collapse tui"
  while [ "$n" -gt 0 ]; do
    T capture-pane -p -t "$p" 2>/dev/null | grep -q 'ready>' && break
    sleep 0.1; n=$((n - 1))
  done
  printf '%s' "$p"
}
# snd TAG SEND-ARGS... — one send in the background. Its stdout, stderr and
# exit code land in $work/TAG.{out,err,rc}; the caller `wait`s.
snd() {
  local tag="$1"; shift
  ( "$ROOST" send "$@" >"$work/$tag.out" 2>"$work/$tag.err"; echo $? >"$work/$tag.rc" ) &
}
# say_errors TAG... — what each failed sender said, so that a CI log holds the
# reason and not only an exit code (#409).
say_errors() {
  local tag
  for tag in "$@"; do
    [ "$(cat "$work/$tag.rc")" = 0 ] || printf '       %s said: %s\n' "$tag" "$(cat "$work/$tag.err")"
  done
}
# The lock directory for a pane on this server, spelled out rather than asked
# of the library: the NAME is the contract (beside the socket, named for the
# socket and the pane), and a test that derived it from the code under test
# would pass whatever the code did.
lockdir() { printf '%s/roost-send-lock.roost.%s' "$work" "${1#%}"; }
# Non-blank lines only: the fixture writes a line for every Enter, and `send`
# may press more than one.
lines() { grep -c . "$1" 2>/dev/null || true; }

T set-option -g @roost-send-ready-timeout 2

f1="$work/p1.lines"; : >"$f1"; p1="$(newtui "$f1")"
f2="$work/p2.lines"; : >"$f2"; p2="$(newtui "$f2")"

# --- 1. two sends into ONE pane, at once ------------------------------------
# Three trials, not one: the broken code lost one message in 7 of 15 trials
# and failed loudly in the other 8, so a single trial could pass it by luck.
echo "1. two concurrent sends to the same pane"
for i in 1 2 3; do
  : >"$f1"
  snd a "$p1" "AAAA$i from sender A"
  snd b "$p1" "BBBB$i from sender B"
  wait
  sleep 0.5
  assert_eq "$(cat "$work/a.rc") $(cat "$work/b.rc")" "0 0" "trial $i: both sends exit 0"
  say_errors a b
  assert_eq "$(grep -c "^AAAA$i from sender A\$" "$f1")" 1 "trial $i: A's message arrived whole, on a line of its own"
  assert_eq "$(grep -c "^BBBB$i from sender B\$" "$f1")" 1 "trial $i: B's message arrived whole, on a line of its own"
  assert_eq "$(lines "$f1")" 2 "trial $i: two submissions — not one merged, not one lost"
done

# --- 2. two sends into DIFFERENT panes, at once -----------------------------
# The shared buffer alone broke this one: the second paste found "no buffer"
# and a healthy pane was reported as dead, 15 times out of 15.
echo "2. two concurrent sends to different panes"
for i in 1 2; do
  : >"$f1"; : >"$f2"
  snd c "$p1" "CCCC$i to pane one"
  snd d "$p2" "DDDD$i to pane two"
  wait
  sleep 0.5
  assert_eq "$(cat "$work/c.rc") $(cat "$work/d.rc")" "0 0" "trial $i: both sends exit 0"
  say_errors c d
  assert_eq "$(grep -c "^CCCC$i to pane one\$" "$f1")" 1 "trial $i: pane one got its message"
  assert_eq "$(grep -c "^DDDD$i to pane two\$" "$f2")" 1 "trial $i: pane two got its message"
  assert_eq "$(grep -c DDDD "$f1")$(grep -c CCCC "$f2")" "00" "trial $i: nothing crossed over"
done

# --- 3. nothing is left behind ----------------------------------------------
assert_eq "$(T list-buffers -F '#{buffer_name}' 2>/dev/null)" "" "no roost-send buffer is left on the server"
[ ! -d "$(lockdir "$p1")" ] && [ ! -d "$(lockdir "$p2")" ]; assert_true $? "no lock directory is left beside the socket"

# --- 4. a lock whose holder is gone is taken over ---------------------------
echo "4. stale and live locks"
lock="$(lockdir "$p1")"
mkdir "$lock"
sh -c 'echo $$' >"$lock/pid"           # a pid that has already exited
: >"$f1"
"$ROOST" send "$p1" "after a dead holder" >/dev/null 2>"$work/e.err"; rc=$?
assert_eq "$rc" 0 "a lock whose holder is gone is taken over: exit 0"
assert_eq "$(grep -c 'after a dead holder' "$f1")" 1 "...and the message is delivered"
[ ! -d "$lock" ]; assert_true $? "...and the lock is gone afterwards"

# --- 5. a lock held by a LIVE roost is waited on, then refused --------------
# Exit 1 is the documented "nothing was submitted, retry the same target" code,
# and it is exactly true here: not one byte was typed. The holder is a bash
# whose $0 is "roost-fake-holder", so `ps -o args=` mentions roost the way a
# real `bash .../bin/roost send` does — the staleness check asks that. Two
# commands, not one: bash execs a lone `-c` command in place, and the holder
# would then BE `sleep 60`, with no roost in its args (measured: the first
# version of this case saw its holder taken over).
bash -c 'sleep 60; true' roost-fake-holder & holder=$!
mkdir "$lock"
printf '%s\n' "$holder" >"$lock/pid"
T set-option -g @roost-send-lock-timeout 1
: >"$f1"
err="$("$ROOST" send "$p1" "while another send holds the pane" 2>&1 >/dev/null)"; rc=$?
assert_eq "$rc" 1 "a lock held by a live roost: exit 1 after the bound"
assert_contains "$err" "still in progress" "...and the message says another send is in progress"
assert_contains "$err" "nothing was submitted" "...and that nothing was submitted"
assert_eq "$(lines "$f1")" 0 "...and nothing reached the pane"
[ -d "$lock" ]; assert_true $? "...and the live holder's lock was not stolen"

# uutils mkdir can report success for both creators in a race. Its -v prints
# only for the actual creator. Force a success with no output for the two
# already-held directories to check both the pane lock and the takeover guard.
# Use a subshell with an output file: Bash 3.2 misparses a case inside a
# function declared directly inside a command substitution.
mkdir "$lock.take"
printf '%s\n' "$holder" >"$lock.take/pid"
(
  . "$HERE/scripts/lib/roost-panelock.sh"
  mkdir() {
    case "$1" in
      --version) printf '%s\n' 'mkdir (uutils coreutils) 0.10.0'; return ;;
      -v) shift ;;
    esac
    if [ -d "$1" ] || [ "$1" = "$lock.released" ]; then return 0; fi
    command mkdir -v "$@"
  }
  roost_panelock__mkdir "$lock"; printf '%s ' "$?"
  roost_panelock__takeover "$lock"; printf '%s ' "$?"
  roost_panelock__mkdir "$lock.released"; printf '%s\n' "$?"
) >"$work/fake-mkdir-result"
assert_eq "$(cat "$work/fake-mkdir-result")" "1 1 1" \
  "a silent uutils mkdir success is contention even if the winner already released"
assert_eq "$(cat "$lock/pid")|$(cat "$lock.take/pid" 2>/dev/null)" "$holder|$holder" \
  "...and both directories still belong to the live holder"
rm -rf "$lock.take"

# The holder drops its lock between a mkdir that lost to it and the look at
# the name (#416). mkdir fails and nothing is there: a lost race, so the next
# try takes the lock. A parent that cannot be written is still 3, at once.
for flavour in 'mkdir (uutils coreutils) 0.10.0' 'mkdir (GNU coreutils) 9.7'; do
  (
    . "$HERE/scripts/lib/roost-panelock.sh"
    mkdir() {
      [ "$1" = --version ] && { printf '%s\n' "$flavour"; return; }
      if [ ! -e "$work/lost-once" ]; then : >"$work/lost-once"; return 1; fi
      command mkdir "$@"
    }
    roost_panelock__mkdir "$lock.dropped"; printf '%s ' "$?"
    roost_panelock__mkdir "$work/no-such-parent/lock"; printf '%s\n' "$?"
  ) >"$work/fake-mkdir-result"
  assert_eq "$(cat "$work/fake-mkdir-result")" "0 3" \
    "a lock dropped during the mkdir is taken, and a missing parent is still 3 (${flavour%% coreutils*})"
  rm -rf "$lock.dropped" "$work/lost-once"
done

# A timeout with a leading zero is read as a human reads it, not as octal:
# `$((08 * 10))` aborts bash 3.2 and 5 alike ("value too great for base"),
# which under `set -e` would end the send with no message at all.
T set-option -g @roost-send-lock-timeout 08
err="$("$ROOST" send "$p1" "while another send holds the pane" 2>&1 >/dev/null)"; rc=$?
assert_eq "$rc" 1 "@roost-send-lock-timeout 08 waits eight seconds and exits 1"
assert_contains "$err" "after 8s" "...and reports the bound it waited"
# And a string of zeros is zero — no wait — not "too long, clamp to the cap".
T set-option -g @roost-send-lock-timeout 0000000
err="$("$ROOST" send "$p1" "while another send holds the pane" 2>&1 >/dev/null)"; rc=$?
assert_eq "$rc" 1 "@roost-send-lock-timeout 0000000 is zero: exit 1 at once"
assert_contains "$err" "after 0s" "...and reports a bound of 0s, not the cap"
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
rm -rf "$lock"
T set-option -gu @roost-send-lock-timeout 2>/dev/null || true

# No server at all is still the documented exit 2, "no such target": the lock
# timeout is the first knob read before the target check, and an unguarded
# read of it under `set -e` turned this into a bare exit 1 (found by review).
err="$(ROOST_SOCKET="$work/no-such-server" "$ROOST" send %1 "to nobody" 2>&1 >/dev/null)"; rc=$?
assert_eq "$rc" 2 "no server: exit 2"
assert_contains "$err" "no such target" "...with the no-such-target message"

# --- 5b. a pid that was handed to a stranger does not hold the lock ----------
# A killed sender's pid can be reused by a long-lived process that is not
# roost; without the `ps` clause every later send to the pane would wait the
# whole bound and fail for as long as that process lived.
sleep 60 & stranger=$!
mkdir "$lock"
printf '%s\n' "$stranger" >"$lock/pid"
: >"$f1"
"$ROOST" send "$p1" "after a stranger took the pid" >/dev/null 2>"$work/e.err"; rc=$?
assert_eq "$rc" 0 "a lock whose pid now belongs to a non-roost process is taken over: exit 0"
assert_eq "$(grep -c 'after a stranger took the pid' "$f1")" 1 "...and the message is delivered"
[ ! -d "$lock" ]; assert_true $? "...and the lock is gone afterwards"
kill "$stranger" 2>/dev/null; wait "$stranger" 2>/dev/null

# --- 5c. a send killed midway drops its lock and types nothing more ----------
# SIGTERM lands during the head-check sleep, after the paste and before any
# Enter. The handler must EXIT, not clean up and carry on: a send that went on
# to C-u, paste and Enter after dropping its lock would be typing beside
# whoever took the lock next. Bash runs the trap once the foreground sleep
# returns, so the exit is collected with wait. The kill waits for the
# victim's PASTE to be on the screen first — a new `[Pasted blob #N]`, N one
# past the last one there — which proves it holds the lock, has its traps
# installed, and is in its head-check sleep. A victim killed before that
# would pass every assertion here through the default signal handling and
# prove nothing; waiting for the lock DIRECTORY alone was not enough either,
# since it exists before the pid is written and before the traps are set
# (both found by review).
# paste_no PANE — the highest `[Pasted blob #N]` on the screen, 0 when none.
# wait_paste PANE N — until the highest number is strictly ABOVE N. Strictly:
# a C-u erases the newest placeholder, so "changed" would also fire on a
# decrease and release the next case before its victim has pasted (flock
# review). input_line PANE — the last non-blank screen line, which the
# fixture redraws as a bare `ready>` after a C-u.
paste_no() { T capture-pane -p -t "$1" 2>/dev/null | grep -o 'Pasted blob #[0-9]*' | sed 's/.*#//' | sort -n | tail -n 1 | grep . || echo 0; }
wait_paste() {
  local pane="$1" before="$2" n=100
  while [ "$n" -gt 0 ]; do
    [ "$(paste_no "$pane")" -gt "$before" ] && return 0
    sleep 0.1; n=$((n - 1))
  done
  return 1
}
input_line() { T capture-pane -p -t "$1" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -n 1 | sed 's/[[:space:]]*$//'; }
: >"$f1"
before_paste="$(paste_no "$p1")"
"$ROOST" send "$p1" "killed midway" >/dev/null 2>&1 & victim=$!
wait_paste "$p1" "$before_paste"; assert_true $? "the victim pasted, so it holds the lock and its traps are set"
kill -TERM "$victim" 2>/dev/null
wait "$victim" 2>/dev/null; rc=$?
assert_eq "$rc" 143 "a send that takes SIGTERM exits 143"
assert_eq "$(lines "$f1")" 0 "...and submits nothing"
[ ! -d "$lock" ]; assert_true $? "...and its lock is gone"
# The draft it pasted is cleared on the way out (flock review, 2 of 6): a
# draft left in the box is submitted by the NEXT sender together with its
# own text. The fixture draws a bare prompt once its line is cleared.
assert_eq "$(input_line "$p1")" "ready>" "...and the box holds no draft of the killed send"

# --- 5c'. an echoing pane: the next sender does not inherit the draft -------
# The case the flock reproduced: on a pane that ECHOES, the next sender's head
# is on screen at once, it never sends C-u, and an abandoned draft rides into
# its submission. `cat` echoes and prints each submitted line again.
pe="$(T new-window -d -P -F '#{pane_id}' 'exec cat')"
require_pane "$pe" "cat pane"
sleep 0.3
"$ROOST" send "$pe" "FIRST draft" >/dev/null 2>&1 & victim=$!
n=50; while [ "$n" -gt 0 ]; do T capture-pane -p -t "$pe" 2>/dev/null | grep -q 'FIRST draft' && break; sleep 0.1; n=$((n - 1)); done
[ "$n" -gt 0 ]; assert_true $? "the first sender's paste is echoed on the cat pane"
kill -TERM "$victim" 2>/dev/null; wait "$victim" 2>/dev/null
"$ROOST" send "$pe" "SECOND message" >/dev/null 2>&1; rc=$?
assert_eq "$rc" 0 "a second send after the killed one: exit 0"
assert_eq "$(T capture-pane -p -t "$pe" | grep -c 'FIRST draftSECOND')" 0 "...and it did not submit the first sender's draft with its own text"
assert_eq "$(T capture-pane -p -t "$pe" | grep -c '^SECOND message$')" 2 "...and its own text was submitted alone (typed once, echoed back once by cat)"
T kill-pane -t "$pe" 2>/dev/null || true

# --- 5c''. a re-paste that tmux refuses is exit 1, not "submitting anyway" ---
# The third of the three causes (`type_message || true`) had no test: with it
# put back, a send into a pane that died mid-send exited 0 "accepted the keys
# ... submitting anyway" (flock review, mutant run). Killing the target after
# its paste makes the retry's re-paste the first tmux call to fail.
f3="$work/p3.lines"; : >"$f3"; p3="$(newtui "$f3")"
"$ROOST" send "$p3" "into a pane that dies" >/dev/null 2>"$work/d.err" & victim=$!
wait_paste "$p3" 0; assert_true $? "the paste landed in the doomed pane"
T kill-pane -t "$p3" 2>/dev/null || true
wait "$victim" 2>/dev/null; rc=$?
assert_eq "$rc" 1 "the target died after the paste: exit 1"
assert_contains "$(cat "$work/d.err")" "failed to re-paste" "...and the re-paste failure is named"
assert_contains "$(cat "$work/d.err")" "nothing was submitted" "...and nothing was submitted"
[ ! -d "$(lockdir "$p3")" ]; assert_true $? "...and the dead pane's lock is gone"

# --- 5d. a holder whose lock was taken from under it stops, loudly ----------
# The safety net under every takeover rule: before each C-u and before Enter
# the holder re-reads its own pid file. Here the lock is rewritten to another
# pid while the send is in its head-check sleep, the way a takeover that
# misjudged would. The send must exit 1 having submitted nothing, and must not
# remove a lock that is no longer its own.
: >"$f1"
before_paste="$(paste_no "$p1")"
"$ROOST" send "$p1" "under a stolen lock" >"$work/s.out" 2>"$work/s.err" & victim=$!
wait_paste "$p1" "$before_paste"; assert_true $? "the victim pasted, so it holds the lock with its pid written"
printf '%s\n' 999999 >"$lock/pid"
# The new owner's draft, typed into the box the victim no longer owns. The
# victim must not touch it: without the check BEFORE C-u the victim would
# clear it and re-paste, and only the check before Enter would stop it — same
# exit, same stderr, a box wiped (flock review).
T send-keys -t "$p1" -l 'DRAFT-OF-THE-NEW-OWNER'
after_steal="$(paste_no "$p1")"
wait "$victim" 2>/dev/null; rc=$?
assert_eq "$rc" 1 "a send whose lock was taken from it: exit 1"
assert_contains "$(cat "$work/s.err")" "was taken from this send" "...and says so"
assert_contains "$(cat "$work/s.err")" "nothing was submitted" "...and that nothing was submitted"
assert_eq "$(lines "$f1")" 0 "...and nothing reached the pane"
assert_contains "$(input_line "$p1")" "DRAFT-OF-THE-NEW-OWNER" "...and the new owner's draft is untouched: no C-u was sent"
assert_eq "$(paste_no "$p1")" "$after_steal" "...and nothing was re-pasted"
assert_eq "$(cat "$lock/pid" 2>/dev/null)" 999999 "...and the lock that is now someone else's was left alone"
rm -rf "$lock"
T send-keys -t "$p1" C-u 2>/dev/null

# --- 5e. the age clause and an orphaned guard ------------------------------
# A lock with no pid file is gone once it is a minute old; a `.take` guard
# whose taker died is an orphan and has to go, or no lock on that pane could
# ever be taken over again. Both had no test (flock review, mutant runs).
mkdir "$lock"; touch -t 202001010000 "$lock"
: >"$f1"
"$ROOST" send "$p1" "after an old pid-less lock" >/dev/null 2>&1; rc=$?
assert_eq "$rc" 0 "a pid-less lock a minute old is taken over: exit 0"
assert_eq "$(grep -c 'after an old pid-less lock' "$f1")" 1 "...and the message is delivered"
[ ! -d "$lock" ]; assert_true $? "...and the old lock is gone"
mkdir "$lock" "$lock.take"
sh -c 'echo $$' >"$lock/pid"; sh -c 'echo $$' >"$lock.take/pid"
: >"$f1"
"$ROOST" send "$p1" "after an orphaned guard" >/dev/null 2>&1; rc=$?
assert_eq "$rc" 0 "a dead holder behind a dead taker's guard is taken over: exit 0"
assert_eq "$(grep -c 'after an orphaned guard' "$f1")" 1 "...and the message is delivered"
[ ! -d "$lock" ] && [ ! -d "$lock.take" ]; assert_true $? "...and both the lock and the guard are gone"

# --- 5f. a WINDOW target locks, and types into, one pane -------------------
# A window target used to re-resolve on every tmux call. Held on %A's lock
# while the window's active pane moved to %B, a send typed into %B beside
# whoever held %B's lock (flock review, mutant run: both `tgt="$lock_pane"`
# lines removed, 56/56 still green). Two collapse panes in one named window;
# a live roost holds the active pane's lock for 1.5 s; the active pane moves
# while the send waits; the text must land in the pane that was locked.
f4="$work/p4.lines"; : >"$f4"; f5="$work/p5.lines"; : >"$f5"
pa="$(T new-window -d -n twopane -P -F '#{pane_id}' "exec python3 $TUI 0 $f4 0 collapse")"
require_pane "$pa" "twopane first"
pb="$(T split-window -d -t twopane -P -F '#{pane_id}' "exec python3 $TUI 0 $f5 0 collapse")"
require_pane "$pb" "twopane second"
sleep 0.5
bash -c 'sleep 1.5; true' roost-fake-holder & holder=$!
mkdir "$(lockdir "$pa")"; printf '%s\n' "$holder" >"$(lockdir "$pa")/pid"
# session:window, the way the site docs spell a window target; a bare name
# would get roost's default session prefixed and miss this test server.
win="$(T display-message -p -t "$pa" '#{session_name}:#{window_index}')"
"$ROOST" send "$win" "to the window" >/dev/null 2>"$work/w.err" & victim=$!
sleep 0.5
T select-pane -t "$pb"
wait "$victim" 2>/dev/null; rc=$?
assert_eq "$rc" 0 "a send to a window whose active pane moved mid-wait: exit 0"
assert_eq "$(grep -c 'to the window' "$f4")" 1 "...and the text went into the pane that was locked"
assert_eq "$(lines "$f5")" 0 "...and not into the pane that became active"
wait "$holder" 2>/dev/null
T kill-window -t twopane 2>/dev/null || true

# --- 6. two sends racing an IDLE agent do not share a turn number -----------
# Seen live: two senders both watched the badge leave `idle`, both printed
# `%N 1`, and the second overwrote the first's sent_by sidecar. With the lock
# held through the turn watch, the second sender gets in once the first turn
# is under way. Usually that is while the agent is still `working` (it works
# for 2 s), so the second hands back no number — the honest answer for a
# prompt that is queued inside the harness. On a loaded runner the second
# sender can get in after the first turn has finished, see `done`, and be
# handed turn 3 — also correct. What must never happen is the SAME number
# twice, or a sidecar that names the wrong sender, so that is what is
# asserted, not the schedule (found by review).
echo "6. turn numbers under a race"
newagent() {
  local p n=50
  p="$(T new-window -d -P -F '#{pane_id}' "exec /bin/sh $AGENT $HOOK $1 $2")"
  require_pane "$p" "turn-agent $1/$2"
  while [ "$n" -gt 0 ]; do
    T capture-pane -p -t "$p" 2>/dev/null | grep -q READY && break
    sleep 0.1; n=$((n - 1))
  done
  printf '%s' "$p"
}
wait_state() {
  local n=300
  while [ "$n" -gt 0 ]; do
    [ "$(state "$1")" = "$2" ] && return 0
    sleep 0.1; n=$((n - 1))
  done
  return 1
}
# turnfile N — the recorded turn N (or its sidecar) of the one agent in this block
turnfile() { find "$ROOST_RECORD_DIR" -path "*/replies/$1" 2>/dev/null | head -n 1; }
wait_turn() {
  local n=300
  while [ "$n" -gt 0 ]; do
    [ -n "$(turnfile "$1")" ] && return 0
    sleep 0.1; n=$((n - 1))
  done
  return 1
}
p="$(newagent 0 2)"                   # stamps working at once, works for 2 s
"$ROOST" send "$p" "warm up" >/dev/null 2>&1
wait_state "$p" done                  # turn 1 is recorded; the badge is done
snd x --from alpha "$p" "second prompt"
snd y --from beta "$p" "third prompt"
wait
ox="$(cat "$work/x.out")"; oy="$(cat "$work/y.out")"
assert_eq "$(cat "$work/x.rc") $(cat "$work/y.rc")" "0 0" "both racing sends exit 0"
say_errors x y
case "$ox|$oy" in
  "$p 2|"|"|$p 2"|"$p 2|$p 3"|"$p 3|$p 2")
    assert_true 0 "one sender was handed turn 2 and the other no number or turn 3, never the same number (got [$ox] and [$oy])" ;;
  *)
    assert_true 1 "one sender was handed turn 2 and the other no number or turn 3, never the same number (got [$ox] and [$oy])" ;;
esac
wait_turn 000003; assert_true $? "both prompts ran: turn 3 is recorded"
if [ "$ox" = "$p 2" ]; then winner=alpha; loser=beta; other="$oy"; else winner=beta; loser=alpha; other="$ox"; fi
assert_eq "$(cat "$(turnfile 000002.sent_by)" 2>/dev/null)" "$winner" "turn 2's sent_by names the sender that was handed the number, not the last writer"
if [ "$other" = "$p 3" ]; then
  assert_eq "$(cat "$(turnfile 000003.sent_by)" 2>/dev/null)" "$loser" "turn 3's sent_by names the sender that was handed 3"
else
  assert_eq "$(turnfile 000003.sent_by)" "" "the numberless sender filed no sidecar"
fi

# The same race against an agent whose submit hook is SLOW (1 s): the first
# sender now holds the lock through a turn watch that has to wait, and a lock
# released before the watch would let the second sender in while the badge
# still reads `done` — both would predict turn 2 (flock review: with an
# instant hook that regression stays green).
q="$(newagent 1 2)"
"$ROOST" send "$q" "warm up" >/dev/null 2>&1
wait_state "$q" done
snd v --from gamma "$q" "second prompt"
snd w --from delta "$q" "third prompt"
wait
ov="$(cat "$work/v.out")"; ow="$(cat "$work/w.out")"
assert_eq "$(cat "$work/v.rc") $(cat "$work/w.rc")" "0 0" "slow hook: both racing sends exit 0"
say_errors v w
case "$ov|$ow" in
  "$q 2|"|"|$q 2"|"$q 2|$q 3"|"$q 3|$q 2")
    assert_true 0 "slow hook: one sender was handed turn 2 and the other no number or turn 3, never the same number (got [$ov] and [$ow])" ;;
  *)
    assert_true 1 "slow hook: one sender was handed turn 2 and the other no number or turn 3, never the same number (got [$ov] and [$ow])" ;;
esac
n=300; while [ "$n" -gt 0 ]; do [ "$(find "$ROOST_RECORD_DIR" -path '*/replies/000003' 2>/dev/null | wc -l | tr -d ' ')" -ge 2 ] && break; sleep 0.1; n=$((n - 1)); done
[ "$n" -gt 0 ]; assert_true $? "slow hook: both prompts ran: its turn 3 is recorded"

# --- the canary -------------------------------------------------------------
found="$(find "$work/canary" -mindepth 1 2>/dev/null | head -n 3)"
assert_eq "$found" "" "nothing was written into HOME/XDG during this file"
