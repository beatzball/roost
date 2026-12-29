#!/usr/bin/env bash
# tests/test-trust-watch.sh — the trust watcher `roost spawn` starts for a pane
# with a command (#40, decision 5;
# docs/airig/specs/2026-12-01-worktree-spawn-and-fanout-design.md §4.10).
#
# INSTRUMENTED, as the spec's oracle says (§1): no real harness runs here. A
# stand-in prints one of the two measured dialog screens
# (tests/fixtures/trust-claude.txt and trust-codex.txt: the real screens of
# Claude Code 2.1.333 and codex-cli 0.171.0, captured on a throwaway server
# in the #40 live pass, with the rig's path replaced by /path/to/repo), then
# waits for a person's answer on stdin. Each line it reads goes
# into its own log first, so a test can prove what was typed into it -- and,
# as much, what was not. An answer clears the screen, as the harnesses do once
# the dialog is answered.
#
# Both phases are driven: phase 1 finds the dialog and badges the pane
# `blocked`, phase 2 sees it leave the screen and takes the badge away. The
# bounds are shortened through ROOST_TRUST_LOOK and ROOST_TRUST_HOLD.
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOST="$HERE/bin/roost"

work="$(mktemp -d /tmp/amx.XXXX)"
work="$(cd -P "$work" && pwd)"
s="$work/s"
export HOME="$work/home" XDG_CONFIG_HOME="$work/home/config" XDG_STATE_HOME="$work/home/state" \
       XDG_DATA_HOME="$work/home/data" CODEX_HOME="$work/home/codex" COPILOT_HOME="$work/home/copilot"
mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export ROOST_EVENTS="$work/events"
export ROOST_TRUST_LOOK=8 ROOST_TRUST_HOLD=40
trap 'tmux -S "$s" kill-server 2>/dev/null; rm -rf "$work"' EXIT

# The first pane, and this file itself, start in the run's own folder. A
# `send-keys -t ""` -- a pane id that was never printed -- goes to the active
# pane, and the first version of this file started that pane wherever the
# test was run from: one run, before spawn knew --worktree, typed `git add &&
# git commit` into it and committed into the roost checkout it was run from.
# require_pane below stops the empty id; this makes the fallback harmless.
cd "$work"
tmux -S "$s" -f /dev/null new-session -d -s main -x 200 -y 50 -c "$work" 'ENV= exec /bin/sh'
tmux -S "$s" set-option -g default-shell /bin/sh
export ROOST_SOCKET="$s"
unset TMUX TMUX_PANE
T() { tmux -S "$s" "$@"; }
opt() { T show-options -pqv -t "$1" "$2" 2>/dev/null; }

# The stand-in: dialog FIXTURE LOG [DELAY]
cat > "$work/dialog" <<'EOF'
#!/bin/sh
[ -n "${3:-}" ] && sleep "$3"
cat "$1"
while IFS= read -r line; do
  printf '%s\n' "$line" >> "$2"
  printf '\033[2J\033[H'
  echo "answered"
done
EOF
chmod +x "$work/dialog"
mkdir -p "$work/plain"

# until_opt PANE OPTION VALUE [TENTHS] — wait, bounded, for OPTION to read VALUE.
until_opt() {
  local n="${4:-100}"
  while [ "$n" -gt 0 ]; do
    [ "$(opt "$1" "$2")" = "$3" ] && return 0
    sleep 0.1; n=$((n - 1))
  done
  return 1
}

# until_event TEXT — wait, bounded, for the event log to hold TEXT. The watcher
# changes the badge first and writes the line after it, so a badge that is
# right does not mean that the line is there yet (#409).
until_event() {
  local n=100
  while [ "$n" -gt 0 ]; do
    cat "$work/events"/0* 2>/dev/null | grep -qF -- "$1" && return 0
    sleep 0.1; n=$((n - 1))
  done
  return 1
}

echo "=== Claude's dialog: blocked, send refuses, answer refuses, a person answers, the badge goes"
rc=0; p="$(cd "$work/plain" && "$ROOST" spawn claudish "$work/dialog" "$HERE/tests/fixtures/trust-claude.txt" "$work/log.c")" || rc=$?
assert_eq "$rc" 0 "spawn with a command exits 0"
case "$p" in %[0-9]*) ok=0 ;; *) ok=1 ;; esac
assert_true "$ok" "and prints only the pane id, as before [$p]"
until_opt "$p" @agent_state blocked
assert_eq "$(opt "$p" @agent_state)" blocked "the pane is badged blocked"
assert_eq "$(opt "$p" @roost-blocked-on)" "trust dialog: $work/plain" "@roost-blocked-on names the trust dialog and the folder"
since="$(opt "$p" @agent_since)"
case "$since" in ''|*[!0-9]*) ok=1 ;; *) ok=0 ;; esac
assert_true "$ok" "@agent_since is a fresh stamp [$since]"
until_event "\"from\":null,\"to\":\"blocked\""
ev="$(cat "$work/events"/0* 2>/dev/null)"
assert_contains "$ev" "\"pane\":\"$p\"" "the event log has a line for the pane"
assert_contains "$ev" "\"from\":null,\"to\":\"blocked\"" "from null to blocked"
assert_contains "$ev" "\"reason\":\"trust dialog: $work/plain\"" "with the trust dialog as its reason"
rc=0; "$ROOST" send "$p" "hello" >/dev/null 2>"$work/err" || rc=$?
assert_eq "$rc" 3 "send refuses the blocked pane with exit 3"
assert_contains "$(cat "$work/err")" "trust dialog" "and its line says trust dialog, not permission dialog"
sleep 0.5
assert_eq "$(cat "$work/log.c" 2>/dev/null)" "" "nothing was typed into the dialog"
# The spec (§4.10) expected exit 6 here. `answer` reads the badge first, and
# the pane IS blocked, so it refuses at the next step instead: no dialog
# record, exit 8. Either way nothing is typed; that is what this pins.
rc=0; "$ROOST" answer "$p" --deny >/dev/null 2>"$work/err" || rc=$?
assert_eq "$rc" 8 "roost answer refuses: there is no dialog record (a person answers in the pane)"
assert_contains "$(cat "$work/err")" "no dialog record" "and says why"
sleep 0.5
assert_eq "$(cat "$work/log.c" 2>/dev/null)" "" "answer typed nothing either"
st="$("$ROOST" status --json)"
assert_contains "$st" "\"id\":\"$p\"" "status --json lists the pane"
case "$st" in *"\"id\":\"$p\""*"\"state\":\"blocked\""*) ok=0 ;; *) ok=1 ;; esac
assert_true "$ok" "status --json shows it blocked"
require_pane "$p" "the claude dialog pane"
T send-keys -t "$p" "2" Enter       # a person answers, in the pane
until_opt "$p" @agent_state "" 80
assert_eq "$(opt "$p" @agent_state)" "" "once the dialog leaves the screen the badge is gone"
assert_eq "$(opt "$p" @agent_since)" "" "and its stamp"
assert_eq "$(opt "$p" @roost-blocked-on)" "" "and @roost-blocked-on"
until_event "\"from\":\"blocked\",\"to\":null"
ev="$(cat "$work/events"/0* 2>/dev/null)"
assert_contains "$ev" "\"from\":\"blocked\",\"to\":null" "the event log has the clear"
rc=0; "$ROOST" send "$p" "after" >/dev/null 2>"$work/err" || rc=$?
assert_eq "$rc" 0 "send takes the pane once the badge is gone"
n=0; while [ "$n" -lt 50 ] && ! grep -q after "$work/log.c" 2>/dev/null; do sleep 0.1; n=$((n + 1)); done
assert_eq "$(tail -n 1 "$work/log.c" 2>/dev/null)" "after" "and the text reached the program"

echo "=== codex's dialog, in a worktree: blocked_on names the main checkout"
git init -q -b main "$work/repo"
git -C "$work/repo" commit -q --allow-empty -m one
rc=0; out="$(cd "$work/repo" && "$ROOST" spawn --worktree codexish "$work/dialog" "$HERE/tests/fixtures/trust-codex.txt" "$work/log.x")" || rc=$?
assert_eq "$rc" 0 "spawn --worktree with a command exits 0"
px="${out%% *}"
until_opt "$px" @agent_state blocked
assert_eq "$(opt "$px" @agent_state)" blocked "codex's dialog badges the pane blocked"
assert_eq "$(opt "$px" @roost-blocked-on)" "trust dialog: $work/repo" "blocked_on names the main checkout, where the harnesses key trust (M5)"

echo "=== controls: no badge without both codex lines, without a command, after the look bound"
printf '  Trust this folder? …\n' > "$work/half.txt"
ph="$(cd "$work/plain" && "$ROOST" spawn half "$work/dialog" "$work/half.txt" "$work/log.h")"
sleep 3
assert_eq "$(opt "$ph" @agent_state)" "" "codex's first line alone is not its dialog"
pn="$(cd "$work/plain" && "$ROOST" spawn nocmd)"
require_pane "$pn" "the no-command pane"
T send-keys -t "$pn" "cat '$HERE/tests/fixtures/trust-claude.txt'" Enter
sleep 3
assert_eq "$(opt "$pn" @agent_state)" "" "a spawn with no command starts no watcher"
pl="$(cd "$work/plain" && ROOST_TRUST_LOOK=2 "$ROOST" spawn late "$work/dialog" "$HERE/tests/fixtures/trust-claude.txt" "$work/log.l" 4)"
sleep 6
assert_eq "$(opt "$pl" @agent_state)" "" "a dialog that appears after the look bound is not badged"
p0="$(cd "$work/plain" && ROOST_TRUST_LOOK=0 "$ROOST" spawn off "$work/dialog" "$HERE/tests/fixtures/trust-claude.txt" "$work/log.o")"
sleep 2
assert_eq "$(opt "$p0" @agent_state)" "" "ROOST_TRUST_LOOK=0 starts no watcher"
# control for the three above: the same dialog, found
pc="$(cd "$work/plain" && "$ROOST" spawn ctl "$work/dialog" "$HERE/tests/fixtures/trust-claude.txt" "$work/log.k")"
until_opt "$pc" @agent_state blocked
assert_eq "$(opt "$pc" @agent_state)" blocked "control: the same screen, inside the bound, is badged"

echo "=== send reads the screen itself: no typing into a dialog the watcher has not badged yet (fix round 1)"
# ROOST_TRUST_LOOK=0 starts no watcher, which is the moment right after a
# spawn, before the watcher's first look, held open for as long as needed.
# until_screen PANE TEXT — wait, bounded, for TEXT on the pane's screen.
until_screen() { local n=100; while [ "$n" -gt 0 ]; do T capture-pane -p -t "$1" | grep -qF -- "$2" && return 0; sleep 0.1; n=$((n - 1)); done; return 1; }
for which in claude codex; do
  pe="$(cd "$work/plain" && ROOST_TRUST_LOOK=0 "$ROOST" spawn "early-$which" "$work/dialog" "$HERE/tests/fixtures/trust-$which.txt" "$work/log.e-$which")"
  require_pane "$pe" "the early $which pane"
  case "$which" in claude) until_screen "$pe" "Yes, I trust this folder" ;; codex) until_screen "$pe" "Trust and continue" ;; esac
  assert_eq "$(opt "$pe" @agent_state)" "" "$which: the pane has no badge yet (control)"
  rc=0; "$ROOST" send "$pe" "hello" >/dev/null 2>"$work/err" || rc=$?
  assert_eq "$rc" 3 "$which: send on the unbadged dialog exits 3"
  assert_contains "$(cat "$work/err")" "trust dialog" "$which: and its line says trust dialog"
  sleep 0.5
  assert_eq "$(cat "$work/log.e-$which" 2>/dev/null)" "" "$which: nothing was typed into the dialog"
done
printf 'nothing to see here\n' > "$work/calm.txt"
pq="$(cd "$work/plain" && ROOST_TRUST_LOOK=0 "$ROOST" spawn calm "$work/dialog" "$work/calm.txt" "$work/log.q")"
require_pane "$pq" "the calm pane"
until_screen "$pq" "nothing to see here"
rc=0; "$ROOST" send "$pq" "hello" >/dev/null 2>"$work/err" || rc=$?
assert_eq "$rc" 0 "control: send to an unbadged pane with no dialog on screen exits 0"
n=0; while [ "$n" -lt 50 ] && ! grep -q hello "$work/log.q" 2>/dev/null; do sleep 0.1; n=$((n + 1)); done
assert_eq "$(cat "$work/log.q" 2>/dev/null)" "hello" "control: and the text reached the program"

echo "=== a hook that writes first wins: before the dialog, and while it is up"
pb="$(cd "$work/plain" && "$ROOST" spawn prebadged "$work/dialog" "$HERE/tests/fixtures/trust-claude.txt" "$work/log.p" 2)"
require_pane "$pb" "the pre-badged pane"
T set-option -p -t "$pb" @agent_state done
T set-option -p -t "$pb" @agent_since 1000
sleep 4
assert_eq "$(opt "$pb" @agent_state)|$(opt "$pb" @agent_since)|$(opt "$pb" @roost-blocked-on)" "done|1000|" \
  "a pane a hook already badged is left alone"
pw="$(cd "$work/plain" && "$ROOST" spawn hookwins "$work/dialog" "$HERE/tests/fixtures/trust-claude.txt" "$work/log.w")"
require_pane "$pw" "the hook-wins pane"
until_opt "$pw" @agent_state blocked
T set-option -p -t "$pw" @agent_state working
T set-option -p -t "$pw" @agent_since 2000
T send-keys -t "$pw" "1" Enter
sleep 4
assert_eq "$(opt "$pw" @agent_state)|$(opt "$pw" @agent_since)" "working|2000" \
  "a hook's badge written while the dialog was up stands after the dialog goes"

echo "=== the hold bound: an unanswered dialog stays blocked"
pu="$(cd "$work/plain" && ROOST_TRUST_HOLD=2 "$ROOST" spawn unanswered "$work/dialog" "$HERE/tests/fixtures/trust-claude.txt" "$work/log.u")"
require_pane "$pu" "the unanswered pane"
until_opt "$pu" @agent_state blocked
sleep 5
assert_eq "$(opt "$pu" @agent_state)" blocked "past the hold bound the pane is still blocked, which is still true"
T send-keys -t "$pu" "1" Enter
sleep 3
assert_eq "$(opt "$pu" @agent_state)" blocked "and the watcher has stopped: nothing clears it now"

echo "=== a pane that closes ends the watcher"
pg="$(cd "$work/plain" && "$ROOST" spawn goes "$work/dialog" "$HERE/tests/fixtures/trust-claude.txt" "$work/log.g")"
require_pane "$pg" "the closing pane"
until_opt "$pg" @agent_state blocked
# watchers PATTERN — how many processes carry PATTERN on their command line.
# The watcher is a subshell of the `roost spawn` that started it, so it keeps
# that command line, and this run's log path is unique to it.
watchers() { ps -ax -o command= 2>/dev/null | grep -F -- "$1" | grep -vc 'grep' || true; }
[ "$(watchers "$work/log.g")" -ge 1 ]; assert_true $? "control: the watcher runs while the pane is there"
T kill-pane -t "$pg"
sleep 3
assert_eq "$(watchers "$work/log.g")" 0 "no watcher for the closed pane is still running"
