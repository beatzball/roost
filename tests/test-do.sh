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
s="$work/s"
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
assert_contains "$err" "actions:4: a placeholder after \$( or \` inside \"...\" cannot be placed" \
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
