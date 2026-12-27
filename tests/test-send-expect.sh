#!/usr/bin/env bash
# The foreground process is a job. Its shell survives and can receive keys.
set -u
. "$(dirname "$0")/lib.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
if ! command -v cc >/dev/null 2>&1; then
  echo '  SKIP: the foreground job fixture needs a C compiler'
  exit 0
fi
work="$(mktemp -d /tmp/rs.XXXXXX)"
export HOME="$work" XDG_CONFIG_HOME="$work/config" ROOST_RECORD_DIR="$work/records"
unset TMUX TMUX_PANE
roost_test_server || exit 1
trap 'roost_test_teardown; rm -rf "$work"' EXIT
export ROOST_SOCKET="$ROOST_TEST_SOCK"
T set -g @roost-send-turn-timeout 0
T set -g @roost-send-enter-delay 0.2
T set -g @roost-send-idle-timeout 8
# Like test-send-guard, use a real executable name and the hook's ancestry walk.
cat > "$work/editor.c" <<'C'
#include <unistd.h>
#include <sys/wait.h>
int main(int argc, char **argv) {
    if (fork() == 0) {
        execv(argv[1], argv + 1);
        _exit(1);
    }
    return wait(NULL) < 0;
}
C
cc -o "$work/codex" "$work/editor.c" || exit 1
cat > "$work/job" <<'SH'
set -m
"$1/codex" /bin/bash "$1/run" "$@"
echo returned
read -r line
echo "$line" > "$1/shell"
SH
cat > "$work/run" <<'SH'
/bin/bash -c '. "$1/scripts/lib/roost-identity.sh"; roost_identity_stamp "$ROOST_TEST_SOCK" "$TMUX_PANE" shared-session "$2" codex ""' reporter "$2" "$1/$3"
ROOST_TEST_INPUT_HARNESS=codex ROOST_TEST_INPUT_BRACKETS="$4" python3 "$2/tests/fixtures/input-box.py" "$1/$3"
SH
wait_for() {
  local i
  for ((i=0;i<120;i++)); do
    "$@" && return 0
    sleep 0.05
  done
  cat "$work/err" >&2
  exit 1
}
visible() { T capture-pane -p -t "$p" | grep -q "$1"; }
launch() {
  : > "$work/err"
  file="$work/$1"
  printf %s "${2:-}" > "$file.draft"
  p="$(T new-window -dP -F '#{pane_id}' "exec /bin/bash '$work/job' '$work' '$root' '$1' '${3:-1}'")"
  wait_for visible "${2:-Ask Codex}"
}
send() { "$root/bin/roost" send --json --expect-session shared-session "$@" > "$work/out" 2> "$work/err"; }
check() {
  assert_eq "$1" "$2" "$4 status"
  assert_contains "$(cat "$work/out")" "\"delivery\":\"$3\"" "$4 delivery"
  if [ "$3" = none ]; then assert_file_absent "$file.keys" "$4 no bytes"; fi
}
launch busy draft
# --input-wait alone is useful for a plain send and enables failure JSON.
"$root/bin/roost" send --json --input-wait 0 "$p" hello > "$work/out" 2>"$work/err"
check $? 6 none 'bounded ordinary send'
"$root/bin/roost" send --json --expect-session wrong "$p" hello > "$work/out" 2>"$work/err"
check $? 11 none 'wrong session before waiting'

send --expect-turn 0 "$p" hello
check $? 2 none 'turn must be positive'
send --input-wait -1 "$p" hello
check $? 2 none 'wait must be nonnegative'
send "$p" $'escape\033[201~'
check $? 2 none 'literal paste terminator'
T set -p -t "$p" @agent_state blocked
send "$p" hello
check $? 3 none 'dialog'
T set -pu -t "$p" @agent_state
send --input-wait 0 "$p" hello
check $? 6 none 'immediate refusal'
for change in session exit; do
  launch "$change" draft
  ( send --input-wait 5 "$p" hello; echo $? > "$file.rc" ) & sender=$!
  wait_for grep -q 'waiting.*input box' "$work/err"
  if [ "$change" = session ]; then
    T set -p -t "$p" @roost-session other
    : > "$file.draft"
  else
    kill -TERM "$(T display -pt "$p" '#{@roost-agent-process}' | cut -d- -f3)"
    wait_for visible returned
  fi
  wait "$sender"
  if [ "$change" = session ]; then expected=11; else expected=7; fi
  check "$(cat "$file.rc")" "$expected" none "$change during wait"
  assert_file_absent "$work/shell" 'shell received no submission'
done
launch plain '' 0
send "$p" $'one\ntwo\nthree'
check $? 10 none 'brackets disabled'
send "$p" single
check $? 0 sent 'single line with brackets disabled'
assert_eq "$(cat "$file")" '"single"' 'single line reached the same editor'
launch multi
if [ "$(T display -pt "$p" '#{bracket_paste_flag}')" = 1 ]; then
  send "$p" $'one\ntwo\nthree'
  check $? 0 sent 'bracketed paste'
  assert_eq "$(cat "$file")" '"one\ntwo\nthree"' 'one submission'
  launch switch draft
  ( send --input-wait 5 "$p" $'a\nb'; echo $? > "$file.rc" ) & sender=$!
  wait_for grep -q 'waiting.*input box' "$work/err"
  # The editor can reset its terminal modes while the box is occupied.
  printf '\033[?2004l' > "$(T display -pt "$p" '#{pane_tty}')"
  : > "$file.draft"
  wait "$sender"
  check "$(cat "$file.rc")" 10 none 'brackets disabled during wait'
else
  send "$p" $'one\ntwo\nthree'
  check $? 10 none 'unknown bracket mode'
fi
# The hook accepts only a socket ending in /roost. This name is a link
# inside this test's directory to tests/lib.sh's private server.
ln -s "$ROOST_TEST_SOCK" "$work/roost"
server="$(T display -p '#{pid}')"
report() {
  env TMUX="$work/roost,$server,0" TMUX_PANE="$p" "$root/scripts/roost-agent-state" "$@"
}
rest() {
  report working </dev/null
  printf '%s' '{"last_assistant_message":"answer"}' | report done --stop-hook
}
launch turn
report working </dev/null
send --expect-turn 1 "$p" hello
check $? 9 none 'busy turn'
printf '%s' '{"last_assistant_message":"answer"}' | report done --stop-hook
send --expect-turn 2 "$p" hello
check $? 9 none 'different turn'
T set -p -t "$p" @roost-reply-turn 2
send --expect-turn 1 "$p" hello
check $? 9 none 'reply changed before badge'
T set -p -t "$p" @roost-reply-turn 1
send --expect-turn 1 "$p" hello
check $? 0 sent 'matching resting turn'
launch turn-race draft
rest
( send --expect-turn 1 --input-wait 5 "$p" hello; echo $? > "$file.rc" ) & sender=$!
wait_for grep -q 'waiting.*input box' "$work/err"
report working </dev/null
: > "$file.draft"
wait "$sender"
check "$(cat "$file.rc")" 9 none 'new turn during wait'
launch draft ''
T set -g @roost-send-enter-delay 1
( send "$p" hello; echo $? > "$file.rc" ) & sender=$!
wait_for test -s "$file.keys"
T set -p -t "$p" @roost-session other
wait "$sender"
check "$(cat "$file.rc")" 8 maybe 'session changed after paste'
assert_file_absent "$file" 'no Enter into replacement conversation'
launch guard-only ''
"$root/bin/roost" send --agent-token "$p" >"$work/out" 2>"$work/err"
assert_eq "$?" 7 'the same foreground job is ineligible for --agent-only'
assert_file_absent "$file.keys" 'strict token probe leaves the terminal alone'

launch success ''
send --input-wait 0 "$p" hello
check $? 0 sent 'foreground job'
assert_eq "$(cat "$file")" '"hello"' 'submitted once'
T set -p -t "$p" @agent_state done
T set -g @roost-send-turn-timeout 1
send "$p" timeout
check $? 4 sent 'submitted but no new badge'
T set -g @roost-send-turn-timeout 0
"$root/bin/roost" send --json --expect-session shared-session "$p" again >&- 2>"$work/err"
assert_eq "$?" 8 'stdout failure after Enter is uncertain'
assert_contains "$(cat "$file")" '"again"' 'writer failed after submission'
[ "$ROOST_TESTS_FAIL" -eq 0 ]
