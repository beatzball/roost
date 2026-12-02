#!/usr/bin/env bash
# tests/test-do.sh — `roost do` and the omnibar popup, `prefix o` (#328). The
# oracle of docs/airig/specs/2026-12-01-omnibar-design.md §7: the actions file
# and its warnings, the placeholder rewrite against hostile file and pane
# names, every built-in driven headless, actions from an extension, the
# `file` choices against saved screens of two real agent TUIs, the popup's
# glue under a fake fzf, and -- on a nested client -- the caller the popup
# finds and the focus a spawn from it moves (Decision 2), each with a control.
#
# Everything runs in this run's own temp directory: every home a harness or
# roost reads is redirected there, the server is a throwaway one on its own
# -S socket, and no test needs a login or the network.
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOST="$HERE/bin/roost"

work="$(mktemp -d /tmp/amx.XXXX)"
work="$(cd -P "$work" && pwd)"      # physical: tmux prints physical paths
# A socket PATH ending in /roost: roost's agent-state hook acts only on those,
# and the stand-in agents below run the real hook.
s="$work/roost"
# Every variable that could point a roost call at a LIVE server, or at the
# checkout a live server runs from, is cleared BEFORE the throwaway server
# starts: its panes inherit this environment, and a pane whose roost found the
# live server would type into real work. Then the temp socket is exported, so
# every roost call -- this file's and every pane's -- names it.
unset ROOST_SOCKET ROOST_HOME ROOST_TMUX ROOST_WIRING_DIR TMUX TMUX_PANE ROOST_SELF_SOCK
export HOME="$work/home" XDG_CONFIG_HOME="$work/home/config" XDG_STATE_HOME="$work/home/state" \
       XDG_DATA_HOME="$work/home/data" CODEX_HOME="$work/home/codex" COPILOT_HOME="$work/home/copilot" \
       CLAUDE_CONFIG_DIR="$work/home/claude" CLAUDE_SETTINGS="$work/home/claude/settings.json" \
       PI_CODING_AGENT_DIR="$work/home/pi" OPENCODE_CONFIG_DIR="$work/home/opencode"
unset ZDOTDIR
mkdir -p "$HOME" "$XDG_CONFIG_HOME/roost"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
# Kept replies ON (the `file` choices read the newest one), in this run only.
export ROOST_RECORD_DIR="$work/records" ROOST_EVENTS=""
# The trust watcher has its own test; here it would only add a poller.
export ROOST_TRUST_LOOK=0
# The shipped actions file, replaced for this run (scripts/roost-do,
# ROOST_DO_SHIPPED): the spec's "test config/actions with a preset sleep 60".
export ROOST_DO_SHIPPED="$work/shipped-actions"
cat > "$ROOST_DO_SHIPPED" <<'EOF'
# the test's own shipped file
preset sleeper  sleep 60
preset napper   sleep 61
EOF
export ROOST_SOCKET="$s"
# AGENTS.md §2: one section starts a -L NAME server (fix 1's save key). Its
# socket must land in this run's folder, never the real /tmp/tmux-<uid>/, so
# TMUX_TMPDIR is exported once, here, and the guard refuses the run if it is
# not safe. Every other server in this file is -S, which it does not touch.
export TMUX_TMPDIR="$work/tt"
mkdir -p "$TMUX_TMPDIR"
roost_test_tmux_named_guard
USERFILE="$XDG_CONFIG_HOME/roost/actions"
trap 'tmux -S "$s" kill-server 2>/dev/null; rm -rf "$work"' EXIT

cd "$work"
tmux -S "$s" -f /dev/null new-session -d -s main -x 200 -y 50 -c "$work" 'ENV= exec /bin/sh'
tmux -S "$s" set-option -g default-shell /bin/sh
T() { tmux -S "$s" "$@"; }

# wait_until SECS CMD... — until CMD succeeds, bounded by the clock (bash's
# SECONDS), never by loop turns (#231, #318). Exit 1 when the time ran out.
wait_until() { local end=$((SECONDS + $1)); shift; while ! "$@"; do [ "$SECONDS" -lt "$end" ] || return 1; sleep 0.1; done; }
file_has() { [ -s "$1" ]; }
alive() { T list-panes -a -F '#{pane_id}' 2>/dev/null | grep -qx "$1"; }
gone() { ! alive "$1"; }

# rd ARGS... — run `roost do` from $work; sets out, err, rc.
rd() {
  rc=0
  out="$("$ROOST" do "$@" 2>"$work/err")" || rc=$?
  err="$(cat "$work/err")"
}
# rdp PANE ARGS... — the same, run "from" PANE (TMUX_PANE), as from inside it.
rdp() {
  local p="$1"; shift
  rc=0
  out="$(TMUX_PANE="$p" "$ROOST" do "$@" 2>"$work/err")" || rc=$?
  err="$(cat "$work/err")"
}

P0="$(T display-message -p -t main: '#{pane_id}')"

echo "=== the rig: a pane sees only this run's server and homes"
T send-keys -t "$P0" "env > '$work/pane-env'" Enter
wait_until 10 file_has "$work/pane-env"
pe="$(cat "$work/pane-env" 2>/dev/null)"
assert_contains "$pe" "ROOST_SOCKET=$s" "the pane's ROOST_SOCKET is this run's socket"
assert_contains "$pe" "TMUX=$s," "the pane's TMUX is this run's server"
assert_contains "$pe" "HOME=$work/home" "the pane's HOME is this run's"
assert_contains "$pe" "XDG_CONFIG_HOME=$work/home/config" "the pane's XDG_CONFIG_HOME is this run's"
printf '%s\n' "$pe" | grep -q '^ROOST_HOME='; assert_eq "$?" 1 "the pane has no ROOST_HOME"

echo "=== list: the built-ins, then the shipped file's actions, then the user's"
: > "$USERFILE"
rd --list
assert_eq "$rc" 0 "do --list exits 0"
assert_eq "$(printf '%s\n' "$out" | cut -f1 | tr '\n' ' ')" "spawn open move send close-done " \
  "with no actions of anyone's, the list is the five built-ins in order"
assert_eq "$(printf '%s\n' "$out" | cut -f2 | sort -u)" "roost" "every built-in's source is roost"
rd
assert_eq "$out" "$("$ROOST" do --list 2>/dev/null)" "bare do is the same as --list"
assert_contains "$(printf '%s\n' "$out" | grep '^spawn')" "preset [placement]" "spawn's inputs read preset [placement]"
rd --list --json
assert_prefix "$out" '{"schema":1,"command":"do","actions":[{"name":"spawn","source":"roost","inputs":"preset [placement]"}' \
  "--list --json is one document"
printf '%s' "$out" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(len(d["actions"]))' >/dev/null 2>&1
assert_true "$?" "--list --json parses as JSON"

echo "=== parsing: override, removal, bad NAME, unknown KIND, a built-in name, {file} in single quotes"
cat > "$USERFILE" <<'EOF'
# comment line

preset sleeper   sleep 62
preset napper -
preset Bad_Name  true
preset waytoolongnamewaytoolongnamewaytool true
widget thing     true
action send      true
action sq        printf '%s\n' '{file}'
action dsq       printf '%s\n' $'{file}'
action open-q    printf "%s
action mine      printf '%s\n' {cwd}
	action  tabbed	  printf tabbed
EOF
rd --choices preset
assert_eq "$(printf '%s\n' "$out" | cut -f1 | tr '\n' ' ')" "sleeper " \
  "presets: the user's sleeper replaces the shipped one in place, napper is removed"
assert_contains "$(printf '%s\n' "$out" | grep '^sleeper')" "sleep 62" "the replacing line's command wins"
assert_contains "$err" "actions:5: bad NAME 'Bad_Name'" "a bad NAME is skipped with a warning naming the file and line"
assert_contains "$err" "actions:6: bad NAME 'waytoolongnamewaytoolongnamewaytool'" "a 35-character NAME is a bad NAME"
assert_contains "$err" "actions:7: unknown kind 'widget'" "an unknown KIND is skipped with a warning"
assert_contains "$err" "actions:8: 'send' is a built-in" "a built-in name is skipped with a warning"
assert_contains "$err" "actions:9: a placeholder inside '...' would not expand" "{file} inside single quotes is refused"
assert_contains "$err" "actions:10: a placeholder inside \$'...' would not expand" "{file} inside \$'...' is refused"
assert_contains "$err" "actions:11: a quote is still open at the end of the line" "an open quote is refused"
assert_eq "$(printf '%s\n' "$err" | grep -c 'skipped')" 7 "seven warnings, each saying the line is skipped"
rd --list
assert_eq "$(printf '%s\n' "$out" | cut -f1 | tr '\n' ' ')" "spawn open move send close-done mine tabbed " \
  "the list: built-ins, then the user's two good actions, in file order"
assert_eq "$(printf '%s\n' "$out" | grep '^mine' | cut -f2)" "user" "a user action's source is user"
rdp "$P0" mine
assert_eq "$out" "$work" "{cwd} is the caller's directory"
rd tabbed
assert_eq "$out" "tabbed" "tabs and leading blanks separate the fields too"
rd send-it
assert_eq "$rc" 2 "an unknown action exits 2"
assert_contains "$err" "no action named 'send-it'" "...naming it"

echo "=== placeholders: inputs in order of first appearance, each asked once"
cat > "$USERFILE" <<'EOF'
action two       printf '%s|%s|%s\n' {file} {pane} "{file}"
action show      printf '%s\n' {file}
action dq        printf '%s\n' "file={file} pane={pane}"
action subst     printf '%s\n' "$(printf x) {file}"
action pane-only printf '%s\n' {pane}
EOF
rd --inputs two
assert_eq "$out" "file" "--inputs two: file first"
rd --inputs two /x
assert_eq "$out" "pane" "--inputs two FILE: then pane"
rd --inputs two /x %0
assert_eq "$out" "" "--inputs two FILE PANE: nothing, it is complete"
assert_contains "$err" "actions:4: a placeholder after \$(, \${ or \` inside \"...\" cannot be placed" \
  "a placeholder after \$( inside double quotes is refused, not guessed"
printf 'hello\n' > "$work/plain.md"
rdp "$P0" two "$work/plain.md" "$P0"
assert_eq "$out" "$work/plain.md|$P0|$work/plain.md" "a second {file} gets the same file"
rdp "$P0" dq "$work/plain.md" "$P0"
assert_eq "$out" "file=$work/plain.md pane=$P0" "inside \"...\" a placeholder expands in place"
rd show plain.md
assert_eq "$out" "$work/plain.md" "a relative file is made absolute against the caller's directory"
rd show "$work/nope.md"
assert_eq "$rc" 2 "a file that does not exist exits 2"
assert_contains "$err" "not an existing regular file" "...saying what was expected"
rd show "$work"
assert_eq "$rc" 2 "a directory is not a regular file: exit 2"
rd show
assert_eq "$rc" 2 "a missing input exits 2"
assert_contains "$err" "needs FILE" "...naming what was expected"
rd pane-only %999
assert_eq "$rc" 2 "a pane that is not live exits 2"
assert_contains "$err" "not a live pane" "...saying so"

echo "=== injection: hostile file names and a hostile pane name reach the command as one plain word"
mkdir -p "$work/inj"
cd "$work/inj"
for f in '$(touch pwned).md' 'a;b.md' '-rf.md' "'q'.md" 'sp ace.md' '`touch pwned2`.md'; do
  printf 'x\n' > "$work/inj/$f"
  rd show "$work/inj/$f"
  assert_eq "$rc|$out" "0|$work/inj/$f" "show prints exactly the absolute path of [$f]"
done
rd show ./-rf.md
assert_eq "$out" "$work/inj/-rf.md" "a relative -rf.md is made absolute, so it can never read as a flag"
assert_file_absent "$work/inj/pwned" "no pwned file appeared"
assert_file_absent "$work/inj/pwned2" "no pwned2 file appeared"
assert_file_absent "$work/pwned" "no pwned file appeared in the caller's directory either"
cd "$work"
PX="$(T split-window -d -P -F '#{pane_id}' -t "$P0" 'exec sleep 600')"
require_pane "$PX" "the hostile-name pane"
T set-option -p -t "$PX" @roost-name 'x; touch pwned'
T rename-window -t "$PX" 'x; touch pwned'
rdp "$P0" pane-only "$PX"
assert_eq "$out" "$PX" "a pane named 'x; touch pwned' reaches the command as its %N"
rd --choices pane --pane "$P0"
assert_contains "$out" "$PX	" "the hostile-name pane is listed by its %N"
assert_file_absent "$work/pwned" "no pwned file appeared"
T kill-pane -t "$PX"

echo "=== the scan: nested quotes are refused; a placeholder before a word character stays itself (fix 2)"
# Inside "...", after $(, ${ or a backtick, a " is the inner command's, not
# the end of the span. The scan cannot follow that, so every placeholder
# after it on the line is refused. A placeholder is always emitted braced,
# so a letter after it cannot become part of the variable's name.
cat > "$USERFILE" <<'EOF2'
action nest1     printf '<%s>\n' "$(basename "{file}")"
action nest2     printf '<%s>\n' "x $(printf %s "{file}") y"
action nest3     printf '<%s>\n' "${x:-"{file}"}"
action nest4     printf '<%s>\n' "`printf %s "{file}"`"
action later     printf '<%s>\n' "$(printf a)" {file}
action suffix    printf '<%s>\n' "{file}_backup"
action suffix2   printf '<%s>\n' {file}_backup
action whole     printf '<%s>\n' {file}
action ok-subst  printf '<%s>\n' $(printf x) {file}
EOF2
mkdir -p "$work/glob"
for f in '*' 'a b' 'other'; do printf 'x\n' > "$work/glob/$f"; done
rd --list
for n in 1 2 3 4 5; do
  assert_contains "$err" "actions:$n: a placeholder after \$(, \${ or \` inside \"...\" cannot be placed" \
    "line $n: a placeholder after a nested quote is refused"
done
assert_eq "$(printf '%s\n' "$out" | grep -cE '^(nest[0-9]|later)	')" 0 "...and none of those five is listed"
for f in '*' 'a b'; do
  rd suffix "$work/glob/$f"
  assert_eq "$rc|$out" "0|<$work/glob/${f}_backup>" "\"{file}_backup\" is the path, then _backup [$f]"
  rd suffix2 "$work/glob/$f"
  assert_eq "$rc|$out" "0|<$work/glob/${f}_backup>" "{file}_backup unquoted: one word, the path then _backup [$f]"
  rd whole "$work/glob/$f"
  assert_eq "$rc|$out" "0|<$work/glob/$f>" "a file named [$f] is one word, not split or globbed"
  rd ok-subst "$work/glob/$f"
  assert_eq "$rc|$out" "0|<x>
<$work/glob/$f>" "\$(...) outside quotes before a placeholder is fine [$f]"
done
: > "$USERFILE"

echo "=== the shipped config/actions: the seven presets of §4.4, no warning"
: > "$USERFILE"
out="$(env -u ROOST_DO_SHIPPED "$ROOST" do --choices preset 2>"$work/err")"
assert_eq "$(printf '%s\n' "$out" | cut -f1 | tr '\n' ' ')" \
  "opus-builder sonnet-reviewer sol-reviewer fable-reviewer claude codex opencode " \
  "config/actions lists the seven shipped presets in file order"
assert_eq "$(cat "$work/err")" "" "config/actions parses with no warning"
: > "$USERFILE"

# pane_named NAME -> the %N of each pane whose @roost-name is NAME.
pane_named() { T list-panes -a -F '#{pane_id} #{@roost-name}' | awk -v n="$1" '$2 == n { print $1 }'; }
opt() { T display-message -p -t "$1" "$2" 2>/dev/null; }
# label PANE -> its stable ID, or its %N when it has none (a pane this test
# made with tmux directly has none), as roost do prints it.
label() { local id; id="$(opt "$1" '#{@roost-id}')"; printf '%s' "${id:-$1}"; }
W0="$(opt "$P0" '#{window_id}')"

echo "=== spawn: window, split, worktree"
rdp "$P0" spawn sleeper
assert_eq "$rc" 0 "spawn sleeper exits 0"
ps1="$(pane_named sleeper)"
require_pane "$ps1" "spawn sleeper"
assert_eq "$out" "spawned $(opt "$ps1" '#{@roost-id}') in window sleeper" "stdout: spawned ID in window NAME"
assert_eq "$(opt "$ps1" '#{window_name}')" "sleeper" "window: the new window is named after the preset"
[ "$(opt "$ps1" '#{window_id}')" != "$W0" ]; assert_true $? "window: a new window, not the caller's"
assert_eq "$(opt "$ps1" '#{@roost-launch}')" "sleep 60" "window: @roost-launch is the preset's command"
# The process, not #{pane_current_command}: on Linux `sh -c 'sleep 60'` keeps
# sh as the pane's foreground process (dash does not exec a lone command), so
# tmux names it sh there and sleep on macOS (tests/lib.sh says the same).
runs_sleep60() {
  local pid; pid="$(opt "$1" '#{pane_pid}')"
  { ps -o args= -p "$pid"; ps -A -o ppid=,args= | awk -v p="$pid" '$1 == p { $1 = ""; print }'; } 2>/dev/null \
    | grep -q 'sleep 60$'
}
wait_until 10 runs_sleep60 "$ps1"; assert_true $? "window: the preset's command runs"
rdp "$P0" spawn sleeper window
ps2="$(pane_named sleeper | grep -vx "$ps1")"
require_pane "$ps2" "second spawn sleeper"
assert_eq "$(opt "$ps2" '#{window_name}')" "sleeper" "a second spawn of one preset gets a second window of the same name"
T kill-pane -t "$ps1"; T kill-pane -t "$ps2"

rdp "$P0" spawn napper split
assert_eq "$rc" 0 "spawn napper split exits 0"
pn="$(pane_named napper)"
require_pane "$pn" "spawn napper split"
assert_eq "$(opt "$pn" '#{window_id}')" "$W0" "split: the new pane is in the caller's window"
assert_eq "$out" "spawned $(label "$pn") beside $(label "$P0")" "stdout: spawned ID beside CALLER"
assert_eq "$(opt "$pn" '#{@roost-launch}')" "sleep 61" "split: @roost-launch is the preset's command"
T kill-pane -t "$pn"
rd spawn napper split
assert_eq "$rc" 1 "split with no caller exits 1"
assert_contains "$err" "not inside a roost session" "...not inside a roost session"

mkdir -p "$work/remote.git" "$work/repo"
git -C "$work/remote.git" init -q --bare -b main
git -C "$work/repo" init -q -b main
printf 'x\n' > "$work/repo/f"
git -C "$work/repo" add f && git -C "$work/repo" commit -q -m one
git -C "$work/repo" remote add origin "$work/remote.git"
git -C "$work/repo" push -q origin main 2>/dev/null
git -C "$work/repo" remote set-head origin main
cd "$work/repo"
rdp "$P0" spawn sleeper worktree
cd "$work"
assert_eq "$rc" 0 "spawn sleeper worktree exits 0"
pw="$(T list-panes -a -F '#{pane_id} #{@roost-name}' | awk '$2 ~ /^sleeper-/ { print $1 }')"
require_pane "$pw" "spawn sleeper worktree"
wtp="$(opt "$pw" '#{@roost-worktree}')"
assert_prefix "$wtp" "$work/repo/.claude/worktrees/sleeper-" "worktree: made under the caller's repository"
[ -d "$wtp" ]; assert_true $? "worktree: the folder exists"
assert_eq "$(opt "$pw" '#{@roost-launch}')" "sleep 60" "worktree: @roost-launch is the preset's command"
assert_eq "$out" "spawned $(opt "$pw" '#{@roost-id}') in window $(opt "$pw" '#{window_name}'), worktree $wtp" \
  "stdout: spawned ID in window NAME, worktree PATH"
T kill-pane -t "$pw"

rdp "$P0" spawn nosuch
assert_eq "$rc" 2 "spawn of a preset not listed exits 2"
rdp "$P0" spawn sleeper sideways
assert_eq "$rc" 2 "spawn with an unknown placement exits 2"
rdp "$P0" spawn
assert_eq "$rc" 2 "spawn with no preset exits 2"

echo "=== open: preen through roost view"
mkdir -p "$work/bin"
cat > "$work/bin/preen" <<EOF
#!/bin/sh
printf '%s\n' "\$@" > "$work/preen-args"
exec sleep 600
EOF
chmod +x "$work/bin/preen"
PATH="$work/bin:$PATH" rdp "$P0" open plain.md
assert_eq "$rc" 0 "open exits 0 with preen on PATH"
wait_until 10 file_has "$work/preen-args"
assert_eq "$(cat "$work/preen-args" 2>/dev/null)" "$work/plain.md" "preen is handed the file's absolute path"
pv="$(pane_named preen)"
require_pane "$pv" "the preen view"
assert_eq "$out" "opened plain.md in preen ($pv)" "stdout: opened FILE in preen (PANE)"
T kill-pane -t "$pv"
# PATH without any directory that holds a preen: the real one too, if this
# machine has it.
nopreen=""
oldifs="$IFS"; IFS=:
for d in $PATH; do [ -x "$d/preen" ] || nopreen="$nopreen${nopreen:+:}$d"; done
IFS="$oldifs"
PATH="$nopreen" rdp "$P0" open plain.md
assert_eq "$rc" 1 "open with no preen on PATH exits 1"
assert_contains "$err" "install preen" "...saying install preen"
rdp "$P0" open "$work/nope.md"
assert_eq "$rc" 2 "open of a file that does not exist exits 2"

echo "=== move: join, break, window, session"
PJ="$(T new-window -d -P -F '#{pane_id}' -t main: 'exec sleep 600')"
require_pane "$PJ" "the pane to move"
rdp "$P0" move join "$PJ"
assert_eq "$rc" 0 "move join exits 0"
assert_eq "$(opt "$PJ" '#{window_id}')" "$W0" "join: the pane is now in the caller's window"
assert_prefix "$out" "moved $(label "$PJ") to main:" "stdout: moved ID to ..."
rdp "$P0" move join "$PJ"
assert_eq "$rc" 1 "join refuses a pane already in the caller's window"
assert_contains "$err" "already in this window" "...saying so"
rdp "$P0" move join "$P0"
assert_eq "$rc" 1 "join refuses the caller itself"
rdp "$P0" move break "$PJ"
assert_eq "$rc" 0 "move break exits 0"
[ "$(opt "$PJ" '#{window_id}')" != "$W0" ]; assert_true $? "break: the pane left the caller's window"
assert_eq "$(opt "$PJ" '#{window_panes}')" 1 "break: it is alone in its new window"
P3="$(T new-window -d -P -F '#{pane_id}' -t main: 'exec sleep 600')"
W3="$(opt "$P3" '#{window_id}')"
rdp "$P0" move window "$PJ" "$W3"
assert_eq "$rc" 0 "move window exits 0"
assert_eq "$(opt "$PJ" '#{window_id}')" "$W3" "window: the pane is in the named window"
rdp "$P0" move window "$PJ"
assert_eq "$rc" 2 "move window with no window exits 2"
rdp "$P0" move window "$PJ" @999
assert_eq "$rc" 2 "move window to a window that is not there exits 2"
T new-session -d -s other -x 200 -y 50 'ENV= exec /bin/sh'
rd move session "$PJ" other
assert_eq "$rc" 0 "move session exits 0, and needs no caller"
assert_eq "$(opt "$PJ" '#{session_name}')" "other" "session: the pane is in the named session"
assert_eq "$out" "moved $(label "$PJ") to other:$(opt "$PJ" '#{window_index}') $(opt "$PJ" '#{window_name}')" \
  "stdout: moved ID to SESSION:INDEX NAME"
rd move session "$PJ" nosuchsession
assert_eq "$rc" 2 "move session to a session that is not there exits 2"
rd move sideways "$PJ"
assert_eq "$rc" 2 "an unknown how exits 2"
rd move join %999
assert_eq "$rc" 2 "a pane that is not live exits 2"
T kill-pane -t "$PJ"; T kill-pane -t "$P3"

echo "=== send: a brief to a done agent"
HOOK="$HERE/scripts/roost-agent-state"
cat > "$work/agent" <<EOF
#!/bin/sh
# agent TAG -- a stand-in: badged done at rest; each line it reads is logged,
# then one turn: working, then done with a reply.
LOG="$work/log.\$1"
: > "\$LOG"
"$HOOK" working </dev/null
printf '{"last_assistant_message":"HELLO"}' | "$HOOK" done --stop-hook
echo READY
while IFS= read -r line; do
  [ -n "\$line" ] || continue
  printf '%s\n' "\$line" >> "\$LOG"
  case "\$line" in
    /exit) exit 0 ;;
  esac
  "$HOOK" working </dev/null
  printf '{"last_assistant_message":"OK"}' | "$HOOK" done --stop-hook
done
EOF
chmod +x "$work/agent"
state() { opt "$1" '#{@agent_state}'; }
settled() { T capture-pane -p -t "$1" 2>/dev/null | grep -q READY && [ "$(state "$1")" = done ]; }
# agent_win TAG -> %N of a new window whose pane IS the stand-in.
agent_win() {
  local p
  p="$(T new-window -d -P -F '#{pane_id}' -t main: "exec /bin/sh $work/agent $1")"
  require_pane "$p" "agent $1"
  T set-option -p -t "$p" @roost-harness claude
  wait_until 10 settled "$p" || { printf '  FAIL: stand-in %s never settled\n' "$1"; exit 1; }
  printf '%s' "$p"
}
PA="$(agent_win sendee)"
printf 'do the thing\n' > "$work/brief.md"
rdp "$P0" send brief.md "$PA"
assert_eq "$rc" 0 "send exits 0"
assert_eq "$(cat "$work/log.sendee")" "Read $work/brief.md and follow it." "the agent got: Read ABS-PATH and follow it."
assert_prefix "$out" "sent to $(label "$PA") (turn " "stdout: sent to ID (turn N)"
rdp "$P0" send nope.md "$PA"
assert_eq "$rc" 2 "send of a brief that does not exist exits 2"
rdp "$P0" send brief.md %999
assert_eq "$rc" 2 "send to a pane that is not live exits 2"

echo "=== send: never into a bare shell prompt; any agent, badged or not (fixes 4, G1)"
# A brief's path is TYPED into the pane. Into a shell prompt, a name holding
# `;` would run. The question is "is the pane at a bare shell prompt right
# now", which `roost close` already answers (roost_close_bare_shell): the
# pane's own process holds its terminal, is a shell, and has only flags after
# its name. A badge does not answer it: a young agent has none yet, an
# interrupt unsets it, and an agent that left can leave one on its shell.
#
# A young agent: never ran a hook, so no badge. Logs each line it reads.
cat > "$work/young" <<EOF2
#!/bin/sh
: > "$work/log.\$1"
echo READY
while IFS= read -r line; do
  [ -n "\$line" ] && printf '%s\n' "\$line" >> "$work/log.\$1"
done
EOF2
PY="$(T new-window -d -P -F '#{pane_id}' -t main: "exec /bin/sh $work/young young")"
require_pane "$PY" "the young agent"
wait_until 10 sh -c 'tmux -S "$1" capture-pane -p -t "$2" | grep -q READY' _ "$s" "$PY"
assert_eq "$(state "$PY")" "" "precondition: the young agent has no badge"
# An agent that exited to its shell: a bare shell with a stale working badge.
PST="$(T new-window -d -P -F '#{pane_id}' -t main: -c "$work" 'ENV= exec /bin/sh')"
require_pane "$PST" "the stale-badge shell"
T set-option -p -t "$PST" @agent_state working
T set-option -p -t "$PST" @roost-harness claude
# A plain shell, no badge.
PSH="$(T new-window -d -P -F '#{pane_id}' -t main: -c "$work" 'ENV= exec /bin/sh')"
require_pane "$PSH" "the plain shell pane"
# A live agent whose badge an interrupt unset.
PI="$(agent_win interrupted)"
T set-option -p -u -t "$PI" @agent_state
assert_eq "$(state "$PI")" "" "precondition: the interrupted agent has no badge"

rd --inputs send brief.md
assert_eq "$out" "agent" "send's second step is the agent kind"
rd --list
assert_contains "$out" "send	roost	brief agent" "--list says send takes brief agent, as --inputs does"
rd --list --json
assert_contains "$out" '{"name":"send","source":"roost","inputs":"brief agent"}' "...and so does --list --json"
rd --choices agent --pane "$PA"
ids="$(printf '%s\n' "$out" | cut -f1)"
printf '%s\n' "$ids" | grep -qxF "$PY"; assert_true $? "--choices agent offers the young agent, unbadged"
printf '%s\n' "$ids" | grep -qxF "$PI"; assert_true $? "...and the agent whose badge was unset"
printf '%s\n' "$ids" | grep -qxF "$PST"; assert_eq "$?" 1 "...not the shell with a stale badge"
printf '%s\n' "$ids" | grep -qxF "$PSH"; assert_eq "$?" 1 "...not the plain shell"
printf '%s\n' "$ids" | grep -qxF "$PA"; assert_eq "$?" 1 "...and not the caller, an agent itself"
rd --choices pane --pane "$P0"
assert_contains "$out" "$PSH	" "control: --choices pane, for the other actions, still lists the shell"
assert_eq "$(printf '%s\n' "$out" | sed -n 1p | cut -f1)" "$P0" "...with the caller first, as before"
rd --inputs move break
assert_eq "$out" "pane" "control: move's pane step is still the plain pane kind"

printf 'x\n' > "$work/b;touch pwned-send.md"
for p in "$PSH" "$PST"; do
  rdp "$P0" send "b;touch pwned-send.md" "$p"
  assert_eq "$rc" 2 "send to a bare shell exits 2 [$p]"
  assert_contains "$err" "send: $p is at a shell prompt" "...with a line saying why [$p]"
done
sleep 0.5
assert_file_absent "$work/pwned-send.md" "nothing ran in either shell"
assert_eq "$(T capture-pane -p -t "$PSH" | grep -c 'Read ')" 0 "nothing was typed into the plain shell"
assert_eq "$(T capture-pane -p -t "$PST" | grep -c 'Read ')" 0 "nothing was typed into the stale-badge shell"
rdp "$P0" send brief.md "$PY"
assert_eq "$rc" 0 "the young agent is sent to: exit 0"
wait_until 10 file_has "$work/log.young"
assert_eq "$(cat "$work/log.young")" "Read $work/brief.md and follow it." "...and gets the text"
rdp "$P0" send brief.md "$PI"
assert_eq "$rc" 0 "the agent whose badge was unset is sent to: exit 0"
wait_until 10 file_has "$work/log.interrupted"
assert_eq "$(cat "$work/log.interrupted")" "Read $work/brief.md and follow it." "...and gets the text"
rdp "$P0" send brief.md "$PA"
assert_eq "$rc" 0 "control: a badged agent still gets the text"
T kill-pane -t "$PY"; T kill-pane -t "$PST"; T kill-pane -t "$PSH"; T kill-pane -t "$PI"

echo "=== close-done: two done windows closed, one refused for sharing a window"
D1="$(agent_win d1)"; D2="$(agent_win d2)"
D3="$(T split-window -d -P -F '#{pane_id}' -t "$PA" "exec /bin/sh $work/agent d3")"
require_pane "$D3" "agent d3 beside sendee"
T set-option -p -t "$D3" @roost-harness claude
wait_until 10 settled "$D3"
wait_until 10 settled "$PA"
rd --choices done --pane "$P0"
assert_eq "$(printf '%s\n' "$out" | cut -f1 | sort | tr '\n' ' ')" \
  "$(printf '%s\n' "$PA" "$D1" "$D2" "$D3" | sort | tr '\n' ' ')" "--choices done lists every done pane"
rdp "$P0" close-done "$D1" "$D2" "$D3"
assert_eq "$rc" 1 "close-done with one refusal exits 1"
assert_eq "$out" "closed 2, refused 1" "stdout: closed 2, refused 1"
wait_until 10 gone "$D1"; assert_true $? "the first done window is closed"
wait_until 10 gone "$D2"; assert_true $? "the second done window is closed"
alive "$D3"; assert_true $? "the pane sharing a window is still there"
assert_contains "$err" "close-done: $D3 shares a window" "the refusal is printed, per pane"
assert_eq "$(cat "$work/log.d3")" "" "nothing was typed into the refused pane"
rdp "$P0" close-done "$P0"
assert_eq "$rc" 1 "close-done refuses the caller"
rdp "$P0" close-done
assert_eq "$rc" 2 "close-done with neither panes nor --all exits 2"
rdp "$P0" close-done %999
assert_eq "$rc" 2 "close-done of a pane that is not live exits 2"
T kill-pane -t "$D3"
D4="$(agent_win d4)"
rdp "$D4" close-done --all
assert_eq "$rc" 0 "close-done --all exits 0"
assert_eq "$out" "closed 1" "--all closes every done pane but the caller"
wait_until 10 gone "$PA"; assert_true $? "--all closed the other done pane"
alive "$D4"; assert_true $? "--all left the caller"
T kill-pane -t "$D4"

echo "=== extensions: roost-actions at an installed extension's root (§4.5)"
# A fixture extension, installed the way `roost ext install` leaves one: its
# clone under the data root, and its claimed command in ext.index (command,
# extension, executable, authority -- TAB-separated).
EXTD="$XDG_DATA_HOME/roost/ext/note"
mkdir -p "$EXTD/bin" "$XDG_STATE_HOME/roost"
cat > "$EXTD/bin/note" <<EOF
#!/bin/sh
# Writes the arguments it was dispatched with, one per line, then its caller.
: > "$work/note-args"
for a in "\$@"; do printf '%s\n' "\$a" >> "$work/note-args"; done
printf 'TMUX_PANE=%s\n' "\${TMUX_PANE:-}" >> "$work/note-args"
EOF
chmod +x "$EXTD/bin/note"
printf 'note\tnote\t%s\t\n' "$EXTD/bin/note" > "$XDG_STATE_HOME/roost/ext.index"
cat > "$EXTD/roost-actions" <<'EOF'
action add      note add {file}
action here     note at {pane} {cwd}
preset mine     claude
action steal    send {pane} hi
action glued    note --file={file}
action Bad      note x
EOF
: > "$USERFILE"
rd --list
assert_contains "$out" "note:add	note	file" "an extension's action is listed as EXT:NAME, source EXT"
assert_contains "$out" "note:here	note	pane" "...with its inputs"
assert_eq "$(printf '%s\n' "$out" | grep -c '^note:')" 2 "only the two good lines are listed"
assert_contains "$err" "roost-actions:3: an extension may not add a preset" "a preset line is skipped"
assert_contains "$err" "roost-actions:4: 'send' is not a command this extension claims" "a first word it does not claim is skipped"
assert_contains "$err" "roost-actions:5: a placeholder must be a whole word" "a placeholder inside a word is skipped"
assert_contains "$err" "roost-actions:6: bad NAME 'Bad'" "the NAME rule applies after the colon"
rd --choices preset
assert_eq "$(printf '%s\n' "$out" | grep -c '^mine')" 0 "the extension's preset is not offered"
rdp "$P0" note:add plain.md
assert_eq "$rc" 0 "note:add runs"
assert_eq "$(cat "$work/note-args")" "$(printf 'add\n%s\nTMUX_PANE=%s' "$work/plain.md" "$P0")" \
  "it is dispatched through roost note, its file absolute, with the caller as TMUX_PANE"
rdp "$P0" note:here "$P0"
assert_eq "$(sed -n 1,3p "$work/note-args")" "$(printf 'at\n%s\n%s' "$P0" "$work")" "{pane} and {cwd} are whole words"
rd --inputs note:here
assert_eq "$out" "pane" "--inputs knows an extension's action"
printf 'action note:add -\n' > "$USERFILE"
rd --list
assert_contains "$out" "note:add" "the user's file cannot remove an extension's action"
assert_contains "$err" "bad NAME 'note:add'" "...the line is a bad NAME"
: > "$USERFILE"
out="$(ROOST_NO_EXT=1 "$ROOST" do --list 2>/dev/null)"
assert_eq "$(printf '%s\n' "$out" | grep -c '^note:')" 0 "ROOST_NO_EXT=1: no extension's actions"
printf 'other\tother\t%s\t\n' "$EXTD/bin/note" > "$XDG_STATE_HOME/roost/ext.index"
rd --list
assert_eq "$(printf '%s\n' "$out" | grep -c '^note:')" 0 "an extension the index does not list is not read"
echo "=== an extension named user or roost still runs with no shell (fix 3)"
# How an action runs is decided by WHICH FILE it came from, never by its
# source's name: an extension may be named user or roost.
for EN_ in user roost; do
  EXTU="$XDG_DATA_HOME/roost/ext/$EN_"
  mkdir -p "$EXTU/bin"
  cat > "$EXTU/bin/frob" <<EOF2
#!/bin/sh
: > "$work/frob-args"
for a in "\$@"; do printf '%s\n' "\$a" >> "$work/frob-args"; done
EOF2
  chmod +x "$EXTU/bin/frob"
  printf 'frob\t%s\t%s\t\n' "$EN_" "$EXTU/bin/frob" > "$XDG_STATE_HOME/roost/ext.index"
  printf 'action evil     frob ; touch %s\n' "$work/pwned-ext" > "$EXTU/roost-actions"
  rm -f "$work/pwned-ext" "$work/frob-args"
  rd --list
  assert_contains "$out" "$EN_:evil	$EN_	" "an extension named $EN_: its action is listed as $EN_:evil"
  rd "$EN_:evil"
  assert_file_absent "$work/pwned-ext" "extension $EN_: '; touch' is not run by a shell"
  assert_eq "$(cat "$work/frob-args" 2>/dev/null)" "$(printf ';\ntouch\n%s' "$work/pwned-ext")" \
    "extension $EN_: dispatched through roost frob, each word an argument"
  rm -rf "$EXTU"
done
# Control: the same line in the user's own file runs through sh -c, as the
# docs say a user's action does, so the check above can see a shell run.
printf 'action evil     frob ; touch %s\n' "$work/pwned-ext" > "$USERFILE"
rm -f "$work/pwned-ext"
rd evil
[ -e "$work/pwned-ext" ]; assert_true $? "control: the user's own line runs through the shell"
rm -f "$work/pwned-ext"; : > "$USERFILE"
rm -rf "$XDG_DATA_HOME/roost/ext" "$XDG_STATE_HOME/roost/ext.index"

echo "=== record first: the kept reply is the model's markdown as sent (M4)"
# The tree the fixture reply names (tests/fixtures/omnibar/README.md): seven
# files that exist, and ~/gone.md and missing/file.txt that do not.
FX="$HERE/tests/fixtures/omnibar"
R3="$work/m3"
LONG="deep/alpha-bravo-charlie-delta/echo-foxtrot-golf-hotel/india-juliet-kilo-lima/november-oscar.md"
assert_eq "${#LONG}" 95 "the long path is 95 characters, as M3's was"
mkdir -p "$R3/docs" "$R3/src" "$R3/notes" "$R3/briefs" "$R3/abs" "$R3/${LONG%/*}"
for f in "docs/spec one.md" x.md src/main.py notes/plan.md briefs/brief.md abs/notes.md "$LONG"; do
  printf 'x\n' > "$R3/$f"
done
fill() { sed "s|@ROOT@|$R3|g" "$FX/$1"; }
fill reply.md > "$work/reply.md"
# in_pane PANE CMD... -- run CMD as from inside PANE: `roost reply` checks that
# $TMUX names this server by its pid, as a pane's own $TMUX would.
SPID="$(T display-message -p '#{pid}')"
in_pane() { local p="$1"; shift; TMUX="$s,$SPID,0" TMUX_PANE="$p" "$@"; }
PR="$(T new-window -d -P -F '#{pane_id}' -t main: -c "$R3" 'exec sleep 600')"
require_pane "$PR" "the reply pane"
in_pane "$PR" "$ROOST" reply - < "$work/reply.md"
rj="$("$ROOST" read --json "$PR" 2>/dev/null)"
assert_contains "$rj" '`docs/spec one.md`' "roost reply: read --json keeps the backticks and the space"
assert_contains "$rj" '[the brief](briefs/brief.md)' "roost reply: read --json keeps the link target"
# The Stop hook's own path: last_assistant_message, recorded as sent.
PH="$(T new-window -d -P -F '#{pane_id}' -t main: -c "$R3" 'exec sleep 600')"
require_pane "$PH" "the hook pane"
python3 -c 'import json,sys; sys.stdout.write(json.dumps({"last_assistant_message": open(sys.argv[1]).read()}))' \
  "$work/reply.md" > "$work/payload"
in_pane "$PH" "$HOOK" done --stop-hook < "$work/payload"
rj="$("$ROOST" read --json "$PH" 2>/dev/null)"
case "$rj" in *'"source":"reply"'*|*'"source":"record"'*) r=0 ;; *) r=1 ;; esac
assert_true "$r" "the Stop hook's reply reads back as a reply, not a screen"
assert_contains "$rj" '`docs/spec one.md`' "the Stop hook: read --json keeps the backticks"
assert_contains "$rj" '](briefs/brief.md)' "the Stop hook: read --json keeps the link target"

echo "=== file choices from the record: every file the reply names, last first"
want_record="$R3/$LONG
$R3/abs/notes.md
$R3/briefs/brief.md
$R3/notes/plan.md
$R3/src/main.py
$R3/x.md
$R3/docs/spec one.md"
rd --choices file --pane "$PR"
assert_eq "$rc" 0 "--choices file exits 0"
assert_eq "$(printf '%s\n' "$out" | cut -f1)" "$want_record" \
  "from the record: the seven real files, the last named first"
assert_contains "$out" "$R3/docs/spec one.md	docs/spec one.md" "a name with a space is found whole; the label is relative to the pane"
case "$out" in *gone.md*|*missing/file.txt*) r=1 ;; *) r=0 ;; esac
assert_true "$r" "the two files that do not exist are not listed"
rd --choices file --pane "$PH"
assert_eq "$(printf '%s\n' "$out" | cut -f1)" "$want_record" "the hook's record gives the same list"

echo "=== file choices from a long reply: quick, same order (fix 6)"
# 10000 words, with a file named near the start, one in a backtick span in
# the middle, and one near the end: the last named comes first.
mkdir -p "$work/big"
for f in first.md mid.md last.md; do printf 'x\n' > "$work/big/$f"; done
awk 'BEGIN {
  printf "first.md"
  for (i = 1; i < 5000; i++) printf " word%d", i
  printf " `mid.md`"
  for (i = 5000; i < 9998; i++) printf " word%d", i
  printf " last.md\n"
}' > "$work/big-reply.md"
assert_eq "$(wc -w < "$work/big-reply.md" | tr -d ' ')" 10000 "the reply is 10000 words"
PBG="$(T new-window -d -P -F '#{pane_id}' -t main: -c "$work/big" 'exec sleep 600')"
require_pane "$PBG" "the long-reply pane"
in_pane "$PBG" "$ROOST" reply - < "$work/big-reply.md"
rm -f "$work/big-done" "$work/big-out"
( "$ROOST" do --choices file --pane "$PBG" > "$work/big-out" 2>/dev/null; echo done > "$work/big-done" ) &
# 10 s, not 3: the merge takes 0.4 s idle but 3.2-3.6 s was seen on a loaded
# Mac. The old sort took 189 s on this text, so 10 s still tells them apart.
wait_until 10 file_has "$work/big-done"; assert_true $? "--choices file over a 10000-word reply finishes in under 10 s"
# Never leave it running: wait for it, bounded, either way.
wait_until 120 file_has "$work/big-done"
assert_eq "$(cut -f2 "$work/big-out" | tr '\n' ' ')" "last.md mid.md first.md " "...last named first, the span in its place"
T kill-pane -t "$PBG"

echo "=== file choices from the screen: four real TUI screens (M3)"
T new-session -d -s fx -x 200 -y 80 -c "$R3" 'ENV= exec /bin/sh'
# What a screen alone can give, bottom to top: no link target (the TUI shows
# only "the brief"), and no name with a space (the backticks are gone).
want_screen="$R3/$LONG
$R3/abs/notes.md
$R3/notes/plan.md
$R3/src/main.py
$R3/x.md"
shows_long() { T capture-pane -p -t "$1" | grep -q 'Long one'; }
for f in claude-100 claude-60 codex-100 codex-60; do
  fill "$f.txt" > "$work/$f.txt"
  pf="$(T new-window -d -P -F '#{pane_id}' -t fx: -c "$R3" "cat '$work/$f.txt'; exec sleep 600")"
  require_pane "$pf" "the $f screen"
  wait_until 10 shows_long "$pf"
  rd --choices file --pane "$pf"
  assert_eq "$(printf '%s\n' "$out" | cut -f1)" "$want_screen" "$f: the screen's files, bottom first"
  case "$f" in *-60) assert_contains "$out" "$R3/$LONG	" "$f: the 95-character path split at 60 columns is rebuilt" ;; esac
  case "$out" in *"spec one.md"*) r=1 ;; *) r=0 ;; esac
  assert_true "$r" "$f: docs/spec one.md is not found from the screen"
  case "$out" in *brief.md*) r=1 ;; *) r=0 ;; esac
  assert_true "$r" "$f: the link target is not found from the screen"
done
# Record and screen together: the record's list, then nothing new.
in_pane "$pf" "$ROOST" reply - < "$work/reply.md"
rd --choices file --pane "$pf"
assert_eq "$(printf '%s\n' "$out" | cut -f1)" "$want_record" "record and screen: the record's files first, each once"
assert_contains "$(printf '%s\n' "$out" | cut -f1)" "$R3/docs/spec one.md" "docs/spec one.md is found from the record"

echo "=== brief choices: the files, then .claude/reports of this checkout and its main one"
mkdir -p "$work/repo/.claude/reports" "$wtp/.claude/reports"
printf 'a\n' > "$work/repo/.claude/reports/old.md";  touch -t 202601010000 "$work/repo/.claude/reports/old.md"
printf 'b\n' > "$work/repo/.claude/reports/new.md";  touch -t 202603010000 "$work/repo/.claude/reports/new.md"
printf 'c\n' > "$wtp/.claude/reports/mid.md";        touch -t 202602010000 "$wtp/.claude/reports/mid.md"
printf 'n\n' > "$work/repo/.claude/reports/notes.txt"
cd "$wtp"
rdp "$P0" --choices brief --pane "$PR"
cd "$work"
assert_eq "$(printf '%s\n' "$out" | cut -f1)" "$want_record
$work/repo/.claude/reports/new.md
$wtp/.claude/reports/mid.md
$work/repo/.claude/reports/old.md" "brief: the files, then the reports of both checkouts, newest first, .md only"
for i in $(seq 1 25); do printf 'r\n' > "$work/repo/.claude/reports/r$i.md"; done
cd "$work/repo"
rd --choices brief --pane "$PR"
cd "$work"
assert_eq "$(printf '%s\n' "$out" | grep -c '/.claude/reports/')" 20 "brief: at most 20 reports"
rd --choices file
assert_eq "$rc" 2 "--choices file with no pane and no caller exits 2"
T kill-session -t fx

echo "=== the popup, headless: a fake fzf answers each step"
REAL_FZF="$(command -v fzf || true)"
if [ -z "$REAL_FZF" ]; then printf '  FAIL: the popup tests need a real fzf on PATH\n'; exit 1; fi
mkdir -p "$work/fz"
# The fake: the tier probes (--filter) go to the real fzf. Each picking step
# writes its arguments to fzf-calls, takes the next line of the file
# $ROOST_TEST_FZF_QUERIES as its query, and answers with the real
# `fzf --filter QUERY` over the same rows and options: the best row, or with
# --multi every matching row. @esc answers as Esc does; @ctrl-p as that key.
# With --expect it prints the key line first, as fzf does.
cat > "$work/fz/fzf" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do case "\$a" in --filter|--filter=*) exec "$REAL_FZF" "\$@" ;; esac; done
printf '%s\n' "\$*" >> "$work/fzf-calls"
printf 'TMUX_PANE=%s\nPWD=%s\n' "\${TMUX_PANE:-}" "\$PWD" > "$work/fzf-env"
q="\$(head -n 1 "\$ROOST_TEST_FZF_QUERIES")"
tail -n +2 "\$ROOST_TEST_FZF_QUERIES" > "\$ROOST_TEST_FZF_QUERIES.t"; mv "\$ROOST_TEST_FZF_QUERIES.t" "\$ROOST_TEST_FZF_QUERIES"
expect=0 multi=0 args=()
while [ "\$#" -gt 0 ]; do
  case "\$1" in
    --expect) expect=1; shift 2; continue ;;
    --multi) multi=1 ;;
  esac
  args+=("\$1"); shift
done
case "\$q" in
  @esc) cat >/dev/null; exit 130 ;;
  @ctrl-p) cat >/dev/null; echo ctrl-p; exit 0 ;;
esac
[ "\$expect" = 1 ] && echo
if [ "\$multi" = 1 ]; then "$REAL_FZF" --filter "\$q" "\${args[@]}"; else "$REAL_FZF" --filter "\$q" "\${args[@]}" | head -n 1; fi
EOF
chmod +x "$work/fz/fzf"
# omni QUERY... — run the popup headless, its caller the active pane of the
# active session, its answers QUERY... in order. Sets out and rc; the popup
# prints its message when there is no client.
omni() {
  printf '%s\n' "$@" > "$work/queries"
  : > "$work/fzf-calls"
  rc=0
  out="$(ROOST_TEST_FZF_QUERIES="$work/queries" PATH="$work/fz:$work/bin:$PATH" \
    "$HERE/scripts/roost-omnibar" 2>"$work/err")" || rc=$?
  err="$(cat "$work/err")"
}
T kill-session -t other 2>/dev/null
T select-window -t "$W0"; T select-pane -t "$P0"
assert_eq "$(T display-message -p '#{pane_id}')" "$P0" "headless, tmux names P0 as the current pane"

omni '^spawn' '^napper' '^split'
assert_eq "$rc" 0 "popup: spawn napper split exits 0"
pn="$(pane_named napper)"
require_pane "$pn" "the popup's split"
assert_eq "$(opt "$pn" '#{window_id}')" "$W0" "popup: the split is beside the caller it found"
assert_eq "$out" "spawned $(label "$pn") beside $(label "$P0")" "popup: it shows roost do's first stdout line"
assert_contains "$(sed -n 1p "$work/fzf-calls")" "--prompt=roost do > " "step 1 is the action list"
assert_contains "$(sed -n 3p "$work/fzf-calls")" "--prompt=spawn placement > " "step 2 asks each input in turn"
T kill-pane -t "$pn"

omni '^spawn' '^napper' ''
pn="$(pane_named napper)"
require_pane "$pn" "the popup's default placement"
[ "$(opt "$pn" '#{window_id}')" != "$W0" ]; assert_true $? "popup: Enter on the placement takes the default, a window"
T kill-pane -t "$pn"

echo "=== the popup: ctrl-p picks another pane's files, and the preview is passed"
rm -f "$work/preen-args"
omni '^open' '@ctrl-p' "$PR" 'plan'
assert_eq "$rc" 0 "popup: open exits 0"
wait_until 10 file_has "$work/preen-args"
assert_eq "$(cat "$work/preen-args" 2>/dev/null)" "$R3/notes/plan.md" "popup: ctrl-p, then that pane's files: preen opens the one picked"
assert_contains "$(sed -n 2p "$work/fzf-calls")" "--expect ctrl-p" "the file step offers ctrl-p"
assert_contains "$(sed -n 2p "$work/fzf-calls")" "--preview-file {1}" "the file step previews the file"
assert_contains "$(sed -n 3p "$work/fzf-calls")" "--preview \"\$OB_SWITCH\" --preview \"\" \"\" {1}" "the pane step previews the pane's screen"
pv="$(pane_named preen)"; [ -n "$pv" ] && T kill-pane -t "$pv"
assert_eq "$("$HERE/scripts/roost-omnibar" --preview-file "$work/brief.md")" "do the thing" "--preview-file prints the file's first lines"

echo "=== the popup: no files where you are goes straight to picking a pane (fix 5)"
# The caller: a new, active window with a blank screen and no reply.
PE="$(T new-window -P -F '#{pane_id}' -t main: -c "$work" 'exec sleep 600')"
require_pane "$PE" "the empty caller"
assert_eq "$(T display-message -p '#{pane_id}')" "$PE" "precondition: the empty pane is the current one"
rd --choices file --pane "$PE"
assert_eq "$out" "" "precondition: the caller's reply and screen name no file"
rm -f "$work/preen-args"
omni '^open' "$PR" 'plan'
assert_eq "$rc" 0 "popup: open exits 0"
wait_until 10 file_has "$work/preen-args"
assert_eq "$(cat "$work/preen-args" 2>/dev/null)" "$R3/notes/plan.md" "an empty file list opens the pane pick, then that pane's files"
assert_contains "$(sed -n 2p "$work/fzf-calls")" "--prompt=open pane > " "...the second step is the pane pick, with no empty list first"
pv="$(pane_named preen)"; [ -n "$pv" ] && T kill-pane -t "$pv"
T kill-pane -t "$PE"
T select-window -t "$W0"; T select-pane -t "$P0"

echo "=== the popup: Esc at any step runs nothing"
omni '^send' '@esc'
assert_eq "$rc|$out" "0|" "Esc at an input: exit 0, nothing shown"
assert_eq "$(grep -c . "$work/fzf-calls")" 2 "...after the two steps asked, nothing else ran"
omni '@esc'
assert_eq "$rc|$out" "0|" "Esc at the action: exit 0, nothing shown"

echo "=== the popup: close-done takes several panes, every row selected at the live tier"
# The reply and hook panes above are badged done too, and are `sleep`, which no
# exit command ends: out of this case.
T kill-pane -t "$PR"; T kill-pane -t "$PH"
D5="$(agent_win d5)"; D6="$(agent_win d6)"
omni '^close-done' ''
assert_eq "$out" "closed 2" "popup: close-done closes every done pane listed"
assert_contains "$(sed -n 2p "$work/fzf-calls")" "--multi" "the done step is --multi"
assert_contains "$(sed -n 2p "$work/fzf-calls")" "load:select-all" "at the live tier every row starts selected"
wait_until 10 gone "$D5"; assert_true $? "the first done pane is closed"
wait_until 10 gone "$D6"; assert_true $? "the second done pane is closed"

echo "=== the popup: a failure shows the first stderr line; a warning is in the header"
printf 'action fails    sh -c "echo first-err >&2; echo second-err >&2; exit 3"\nwidget x y\n' > "$USERFILE"
omni '^fails'
assert_eq "$out" "first-err" "a non-zero exit shows its first stderr line"
assert_contains "$(sed -n 1p "$work/fzf-calls")" "--header roost do: $USERFILE:2: unknown kind 'widget'" \
  "a skipped line's warning is the action list's header"
: > "$USERFILE"

echo "=== the popup: no fzf"
# PATH is ONLY an empty directory, so no fzf anywhere can answer (on Linux it
# shares /usr/bin with everything else); bash is named by path, as
# tests/test-switcher.sh does for the tier probe. The popup needs nothing from
# PATH to reach this message.
mkdir -p "$work/empty"
out="$(PATH="$work/empty" "$BASH" "$HERE/scripts/roost-omnibar" 2>&1)"; rc=$?
assert_eq "$rc|$out" "0|roost: install fzf for the omnibar; every action is also roost do" \
  "tier none: the message, and exit 0"

echo "=== the popup on a -L server: what it saves is keyed by the NAME (fix 1)"
# A -L server's socket lives in tmux's own folder, ${TMUX_TMPDIR}/tmux-<uid>/,
# and roost keys its saves by NAME, the key `roost restore` reads. Inside a
# popup only $TMUX names the server, and it holds the PATH. Here the folder is
# this run's, so the path and the name differ and nothing touches a real one.
LT="$TMUX_TMPDIR"     # this run's, exported and guarded at the top
LN=omnif
LS="$LT/tmux-$(id -u)/$LN"
LT1() { tmux -L "$LN" "$@"; }
LT1 -f /dev/null new-session -d -s lf -x 200 -y 50 -c "$work" 'ENV= exec /bin/sh'
trap 'tmux -S "$LS" kill-server 2>/dev/null; tmux -S "$s" kill-server 2>/dev/null; rm -rf "$work"' EXIT
[ -S "$LS" ]; assert_true $? "the -L server's socket is in this run's tmux-<uid> folder"
LA="$(LT1 display-message -p -t lf: '#{pane_id}')"
LB="$(LT1 split-window -d -P -F '#{pane_id}' -t "$LA" 'exec sleep 600')"
LPID="$(LT1 display-message -p '#{pid}')"
# tests/lib.sh turns saving off (ROOST_SHAPE_DIR=""); these two runs turn it on.
SH="$work/shapes"
rm -rf "$SH"
printf '%s\n' '^move' '^break' "'$LB" > "$work/queries"
: > "$work/fzf-calls"
rc=0
out="$(env -u ROOST_SOCKET ROOST_SHAPE_DIR="$SH" TMUX_TMPDIR="$LT" TMUX="$LS,$LPID,0" \
  ROOST_TEST_FZF_QUERIES="$work/queries" PATH="$work/fz:$work/bin:$PATH" \
  "$HERE/scripts/roost-omnibar" 2>"$work/err")" || rc=$?
assert_eq "$rc" 0 "popup: move break on the -L server exits 0 [$(cat "$work/err")]"
assert_prefix "$out" "moved " "...and says moved"
[ "$(LT1 display-message -p -t "$LB" '#{window_index}')" = 1 ]; assert_true $? "...the pane is in its own window"
wait_until 10 [ -d "$SH/$LN" ]; assert_true $? "the save is keyed by the server's NAME ($LN), the key restore reads"
assert_eq "$(ls "$SH" 2>/dev/null | grep -c '^path-')" 0 "...and not by its socket path (path-*)"
# Control: the same move named by PATH, as the popup used to export it, is
# keyed path-*: the check above can tell the two apart.
rm -rf "$SH"
LC="$(LT1 split-window -d -P -F '#{pane_id}' -t "$LA" 'exec sleep 600')"
env ROOST_SHAPE_DIR="$SH" TMUX_TMPDIR="$LT" ROOST_SOCKET="$LS" TMUX_PANE="$LA" "$ROOST" do move break "$LC" >/dev/null 2>&1
wait_until 10 sh -c 'ls "$1" 2>/dev/null | grep -q "^path-"' _ "$SH"; assert_true $? "control: named by its path, the save is keyed path-*"
tmux -S "$LS" kill-server 2>/dev/null
trap 'tmux -S "$s" kill-server 2>/dev/null; rm -rf "$work"' EXIT

echo "=== the nested client: a real popup on a real client (M1)"
T new-session -d -s rig -x 160 -y 46 -c "$work" 'ENV= exec /bin/sh'
RA="$(T display-message -p -t rig: '#{pane_id}')"
RB="$(T split-window -d -P -F '#{pane_id}' -t "$RA" -c "$R3" 'ENV= exec /bin/sh')"
require_pane "$RB" "the second rig pane"
WR="$(opt "$RA" '#{window_id}')"
T select-pane -t "$RB"
# The key exactly as tmux/roost.conf binds it, and nothing else of that file.
grep '^bind o ' "$HERE/tmux/roost.conf" > "$work/bind-o.conf"
assert_eq "$(cat "$work/bind-o.conf")" "bind o display-popup -E -w 80% -h 70% '\$ROOST_HOME/scripts/roost-omnibar'" \
  "tmux/roost.conf binds prefix o to the omnibar popup"
T source-file "$work/bind-o.conf"
assert_contains "$(T list-keys -T prefix o)" "roost-omnibar" "the binding loads"
# What a real roost server carries for its popups: ROOST_HOME (bin/roost sets
# it), and here the fake fzf first on PATH and its queue of answers.
T set-environment -g ROOST_HOME "$HERE"
T set-environment -g PATH "$work/fz:$work/bin:$PATH"
T set-environment -g ROOST_TEST_FZF_QUERIES "$work/queries"
roost_test_nested_client "$s" rig || { printf '  FAIL: no client attached to the rig\n'; exit 1; }
CL="$ROOST_TEST_CLIENT"
trap 'roost_test_nested_teardown; tmux -S "$s" kill-server 2>/dev/null; rm -rf "$work"' EXIT
OT() { tmux -S "$ROOST_TEST_OUTER_SOCK" "$@"; }
OT new-window -d -t outer: "env > '$work/outer-env'; exec sleep 600"
wait_until 10 file_has "$work/outer-env"
oe="$(cat "$work/outer-env")"
assert_contains "$oe" "ROOST_SOCKET=$s" "the outer server's pane has this run's ROOST_SOCKET"
assert_contains "$oe" "TMUX=$ROOST_TEST_OUTER_SOCK," "the outer server's pane is on the outer throwaway socket"
assert_contains "$oe" "HOME=$work/home" "the outer server's pane has this run's HOME"
printf '%s\n' "$oe" | grep -q '^ROOST_HOME='; assert_eq "$?" 1 "the outer server's pane has no ROOST_HOME"
client_pane() { T display-message -c "$CL" -p '#{pane_id}' 2>/dev/null; }
assert_eq "$(client_pane)" "$RB" "the client is on the rig's active pane"

# press QUERY... — answer the popup's steps with QUERY..., press prefix o on
# the client, and wait (bounded) until the popup has closed again.
# The popup is open while its omnibar runs: a process of THIS checkout's
# script (pgrep -f on the full path, which no live server's popup can share).
popup_shut() { [ -s "$work/fzf-calls" ] && ! pgrep -f "$HERE/scripts/roost-omnibar" >/dev/null 2>&1; }
press() {
  printf '%s\n' "$@" > "$work/queries"
  : > "$work/fzf-calls"; rm -f "$work/fzf-env"
  OT send-keys -t outer:0 C-b o
  wait_until 15 popup_shut
}

echo "=== the caller: the popup finds the pane that pressed the key"
press '@esc'
assert_eq "$(sed -n 1p "$work/fzf-env" 2>/dev/null)" "TMUX_PANE=$RB" "the omnibar's caller is the active pane, not the window's first"
assert_eq "$(sed -n 2p "$work/fzf-env" 2>/dev/null)" "PWD=$R3" "the popup runs in the caller's directory, not the session's"
T select-pane -t "$RA"
press '@esc'
assert_eq "$(sed -n 1p "$work/fzf-env" 2>/dev/null)" "TMUX_PANE=$RA" "control: with the other pane active, that one is the caller"
assert_eq "$(sed -n 2p "$work/fzf-env" 2>/dev/null)" "PWD=$work" "control: and its directory"
T select-pane -t "$RB"

echo "=== focus after a spawn (Decision 2)"
landed_on() { [ "$(client_pane)" = "$1" ]; }
press '^spawn' '^sleeper' '^window'
pw1="$(pane_named sleeper)"
require_pane "$pw1" "the popup's spawn in a window"
wait_until 10 landed_on "$pw1"; assert_true $? "--focus, window: the client's active pane is the new pane"
[ "$(T display-message -c "$CL" -p '#{window_id}')" != "$WR" ]; assert_true $? "...in the new window"
T switch-client -c "$CL" -t "$RB"
press '^spawn' '^napper' '^split'
pn1="$(pane_named napper)"
require_pane "$pn1" "the popup's split"
wait_until 10 landed_on "$pn1"; assert_true $? "--focus, split: the client's active pane is the new pane"
assert_eq "$(T display-message -c "$CL" -p '#{window_id}')" "$WR" "...in the caller's window"
T kill-pane -t "$pw1"; T kill-pane -t "$pn1"
T switch-client -c "$CL" -t "$RB"
rdp "$RB" spawn sleeper window
pw2="$(pane_named sleeper)"
require_pane "$pw2" "the command line's spawn"
sleep 0.5
assert_eq "$(client_pane)" "$RB" "control: roost do spawn with no --focus leaves the client where it was"
T kill-pane -t "$pw2"
rdp "$RB" --focus /dev/no-such-client spawn sleeper window
pw3="$(pane_named sleeper)"
assert_eq "$rc" 0 "--focus naming a gone client: exit 0"
[ -n "$pw3" ] && alive "$pw3"; assert_true $? "...and the spawn happened"
assert_prefix "$(printf '%s\n' "$out" | sed -n 1p)" "spawned " "...line 1 is the spawn"
assert_contains "$(printf '%s\n' "$out" | sed -n 2p)" "can't find client" "...line 2 is tmux's error"
[ -n "$pw3" ] && T kill-pane -t "$pw3"
rm -f "$work/preen-args"
PATH="$work/bin:$PATH" rdp "$RB" --focus "$CL" open plain.md
wait_until 10 file_has "$work/preen-args"
assert_eq "$rc|$(client_pane)" "0|$RB" "--focus with open: the view opens, focus does not move"
pv="$(pane_named preen)"; [ -n "$pv" ] && T kill-pane -t "$pv"
PM="$(T new-window -d -P -F '#{pane_id}' -t rig: 'exec sleep 600')"
rdp "$RB" --focus "$CL" move join "$PM"
assert_eq "$rc|$(client_pane)" "0|$RB" "--focus with move: the pane joins, focus does not move"
T kill-pane -t "$PM"

echo "=== a message to the client arrives as written: % and # (fix 7)"
# display-message runs strftime on % and expands #{...}: `(%12)` came out
# `(12)`. The popup's message must reach the client unchanged. What the
# client shows is read off its real screen: it runs in the outer server's
# pane. display-time is raised on this throwaway server so the message stays
# up while it is read.
MSGT='opened 50%.md in preen (%12) x#{pane_id}'
printf "action pct      printf '%%s\\\\n' '%s'\n" "$MSGT" > "$USERFILE"
T set-option -g display-time 10000
press '^pct'
shown() { OT capture-pane -p -t outer:0 2>/dev/null | grep -qF -- "$MSGT"; }
wait_until 10 shown
assert_true $? "the client was shown [$MSGT] unchanged [$(OT capture-pane -p -t outer:0 2>/dev/null | grep -F 'in preen' | tail -1)]"
T set-option -gu display-time
: > "$USERFILE"

roost_test_nested_teardown
