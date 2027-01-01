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
unset ZDOTDIR CLAUDE_CONFIG_DIR CLAUDE_SETTINGS CODEX_HOME COPILOT_HOME PI_CODING_AGENT_DIR
export HOME="$work" XDG_CONFIG_HOME="$work/config" ROOST_RECORD_DIR="$work/records"
unset TMUX TMUX_PANE
roost_test_server || exit 1
# Killing tmux closes the PTY, but the pane job can finish its last write
# after the kill-server client returns. Wait for our own pane shells before
# removing their receipt directory. Only the private test server is queried.
cleanup() {
  local jobs pid i
  jobs="$(T list-panes -a -F '#{pane_pid}' 2>/dev/null || true)"
  roost_test_teardown
  for pid in $jobs; do
    for ((i=0;i<100;i++)); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.05
    done
  done
  rm -rf "$work"
}
trap cleanup EXIT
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
cp "$work/codex" "$work/claude" || exit 1
cp "$work/codex" "$work/agy" || exit 1
cp "$work/codex" "$work/pi" || exit 1
cp "$work/codex" "$work/copilot" || exit 1
cat > "$work/job" <<'SH'
set -m
"$1/$5" /bin/bash "$1/run" "$@"
echo returned
if read -r line; then echo "$line" > "$1/shell"; fi
SH
cat > "$work/run" <<'SH'
/bin/bash -c '. "$1/scripts/lib/roost-identity.sh"; roost_identity_stamp "$ROOST_TEST_SOCK" "$TMUX_PANE" shared-session "$2" "$3" ""' reporter "$2" "$1/$3" "$5"
ROOST_TEST_INPUT_HARNESS="$5" ROOST_TEST_INPUT_BRACKETS="$4" python3 "$2/tests/fixtures/input-box.py" "$1/$3"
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
  if [ -n "${p:-}" ]; then T kill-window -t "$p" || exit 1; fi
  : > "$work/err"
  file="$work/$address-$1"
  printf %s "${2:-}" > "$file.draft"
  p="$(T new-window -dP -F '#{pane_id}' "exec /bin/bash '$work/job' '$work' '$root' '$address-$1' '${3:-1}' '${4:-codex}'")"
  local ready="${2:-Ask Codex}"
  if [ "${4:-codex}" != codex ] && [ -z "${2:-}" ]; then ready=❯; fi
  if [ "${4:-}" = agy ]; then ready=Auto; fi
  wait_for visible "${ready%%$'\n'*}"
  target="$p"
  if [ "$address" = stable ]; then
    target="$(TMUX_PANE="$p" "$root/bin/roost" whoami)" || exit 1
    case "$target" in p-*) ;; *) exit 1 ;; esac
  fi
}
send() { "$root/bin/roost" send --json --expect-session shared-session "$@" > "$work/out" 2> "$work/err"; }
check() {
  assert_eq "$1" "$2" "$4 status"
  assert_eq "$(python3 -c 'import json,sys; print(json.load(sys.stdin)["delivery"])' < "$work/out" 2>/dev/null)" "$3" "$4 one document"
  if [ "$1" = 0 ]; then assert_eq "$(cat "$work/err")" "" "$4 quiet success"; fi
  if [ "$3" = none ]; then assert_file_absent "$file.keys" "$4 no bytes"; fi
}
# A client can fail to report an accepted paste. The old send still owns
# that draft and must clear it with C-u.
mkdir "$work/shim"
export REAL_TMUX="$(command -v tmux)"
cat > "$work/shim/tmux" <<'SH'
#!/bin/bash
# Interpose on the LAST guard, after the Python reader has returned its
# verdict. Leave the job, session and working badge alone. A captured
# composer can remain painted behind a modal that now owns Enter.
case "$*" in
  *"send-keys -t ${RACE_PANE:-unused} Enter"*)
    if [ -n "${RACE_KIND:-}" ]; then
      printf '%s\n' attempt >> "$RACE_BASE.calls"
      if [ ! -f "$RACE_BASE.moved" ]; then
        : > "$RACE_BASE.moved"
        tty="$("$REAL_TMUX" "$1" "$2" display -pt "$RACE_PANE" '#{pane_tty}')" || exit 1
        case "$RACE_KIND" in
          height) "$REAL_TMUX" "$1" "$2" resize-window -t "$RACE_PANE" -y 16 ;;
          width) "$REAL_TMUX" "$1" "$2" resize-window -t "$RACE_PANE" -x 50 ;;
          row) printf '\033[5;7H' > "$tty" ;;
          column|once) printf '\033[1;3H' > "$tty" ;;
        esac
        sleep 0.08
        if [ "$RACE_KIND" = once ]; then
          result="$("$REAL_TMUX" "$@")" || exit 1
          printf '\033[1;7H' > "$tty"
          printf '%s\n' "$result"
          exit 0
        fi
      fi
    fi ;;
esac
if [ "${3:-}" = paste-buffer ] && [ -z "${RACE_KIND:-}" ]; then
  "$REAL_TMUX" "$@" || exit 1
  exit 1
fi
exec "$REAL_TMUX" "$@"
SH
chmod +x "$work/shim/tmux"
address=number
# The agy title can still report the same session and working badge
# after a question takes focus. Verify delivery at the PTY as well as JSON.
paste_hex=1b5b3230307e4e4f54451b5b3230317e
for mode in focus obscured swallow clear; do
  launch "agy-$mode" '' 1 agy
  : > "$file.$mode"
  send --input-wait 0 "$target" NOTE
  rc=$?
  if [ "$mode" = clear ]; then
    check "$rc" 0 sent "agy empty after Enter"
    assert_eq "$(cat "$file")" '"NOTE"' "agy submitted once"
  elif [ "$mode" = swallow ]; then
    check "$rc" 8 maybe "agy never cleared after Enter"
    assert_eq "$(od -An -tx1 -v "$file.keys" | tr -d ' \n')" "${paste_hex}0d" "agy no retry"
  else
    check "$rc" 8 maybe "agy lost editor focus ($mode)"
    assert_eq "$(od -An -tx1 -v "$file.keys" | tr -d ' \n')" "$paste_hex" "agy paste only ($mode)"
  fi
done
launch ack
PATH="$work/shim:$PATH" "$root/bin/roost" send "$target" lost >"$work/out" 2>"$work/err"
assert_eq $? 1 'lost ordinary paste acknowledgement'
assert_eq "$(od -An -tx1 -v "$file.keys" | tr -d ' \n')" '1b5b3230307e6c6f73741b5b3230317e15' 'ordinary cleanup sends C-u'

# Run the same delivery and race checks through both address resolvers.
delivery_cases() {
  local address="$1"
  launch busy draft
  # --input-wait alone is useful for a plain send and enables failure JSON.
  "$root/bin/roost" send --json --input-wait 0 "$target" hello > "$work/out" 2>"$work/err"
  check $? 6 none 'bounded ordinary send'
  "$root/bin/roost" send --json --expect-session wrong "$target" hello > "$work/out" 2>"$work/err"
  check $? 11 none 'wrong session before waiting'

  send --expect-turn 0 "$target" hello
  check $? 2 none 'turn must be positive'
  send --input-wait -1 "$target" hello
  check $? 2 none 'wait must be nonnegative'
  send "$target" $'escape\033[201~'
  check $? 2 none 'literal paste terminator'
  T set -p -t "$p" @agent_state blocked
  send "$target" hello
  check $? 3 none 'dialog'
  T set -pu -t "$p" @agent_state
  send --input-wait 0 "$target" hello
  check $? 6 none 'immediate refusal'
  for change in session exit; do
    launch "$change" draft
    ( send --input-wait 5 "$target" hello; echo $? > "$file.rc" ) & sender=$!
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
  launch continuation $'human draft\nmore'
  send --input-wait 0 "$target" hello
  check $? 6 none 'cursor on second row of draft'
  for harness in claude pi; do
    launch "$harness" '' 1 "$harness"
    : > "$file.unknown"
    printf draft > "$file.draft"
    wait_for visible unreadable
    send --input-wait 0 "$target" hello
    check $? 6 none "unknown $harness composer"
  done
  launch unsupported '' 1 copilot
  : > "$file.unknown"
  printf draft > "$file.draft"
  wait_for visible unreadable
  send --input-wait 0 "$target" hello
  check $? 0 sent 'no reader on this harness'
  assert_eq "$(cat "$file")" '"drafthello"' 'unimplemented reader retains pass-through'
  launch unknown ''
  : > "$file.unknown"
  printf 'draft' > "$file.draft"
  wait_for visible unreadable
  send --input-wait 0 "$target" hello
  check $? 6 none 'unknown editor in known harness'
  launch trust ''
  : > "$file.dialog"
  printf 'draft' > "$file.draft"
  wait_for visible 'Trust this'
  send --input-wait 0 "$target" hello
  check $? 3 none 'unbadged trust prompt'
  launch late-trust '' 1 copilot
  T set -g @roost-send-enter-delay 1
  ( send "$target" hello; echo $? > "$file.rc" ) & sender=$!
  wait_for test -s "$file.keys"
  : > "$file.dialog"
  printf 'draft' > "$file.draft"
  wait_for visible 'Trust this'
  wait "$sender"
  check "$(cat "$file.rc")" 8 maybe 'unbadged trust after paste'
  assert_file_absent "$file" 'no Enter into trust prompt'
  T set -g @roost-send-enter-delay 0.2
  for badge in done unbadged; do
    launch "swallow-$badge"
    : > "$file.swallow"
    if [ "$badge" = done ]; then T set -p -t "$p" @agent_state done; fi
    send "$target" swallowed
    check $? 8 maybe "ignored Enter $badge"
    assert_file_absent "$file" 'draft stayed in editor'
    assert_eq "$(od -An -tx1 -v "$file.keys" | tr -d ' \n')" '1b5b3230307e7377616c6c6f7765641b5b3230317e0d' 'one paste and one Enter'
  done
  launch plain '' 0
  if [ "$(T display -pt "$p" '#{bracket_paste_flag}')" = 0 ]; then
    send "$target" $'one\ntwo\nthree'
    check $? 10 none 'brackets disabled'
    send "$target" $'one\ttwo'
    check $? 10 none 'tab refused without brackets'
  fi
  send "$target" single
  check $? 0 sent 'single line with brackets disabled'
  assert_eq "$(cat "$file")" '"single"' 'single line reached the same editor'
  launch missed
  : > "$file.discard"
  send "$target" missed
  check $? 8 maybe 'confirmed empty editor after paste'
  assert_file_absent "$file" 'no Enter on a discarded paste'
  assert_eq "$(od -An -tx1 -v "$file.keys" | tr -d ' \n')" '1b5b3230307e6d69737365641b5b3230317e' 'paste only'
  launch question
  T set -p -t "$p" @agent_state working
  : > "$file.ask"
  send "$target" "board reply"
  check $? 8 maybe 'working badge over a question after paste'
  assert_file_absent "$file" 'no Enter selects Blue'
  assert_eq "$(tail -c 1 "$file.keys" | od -An -tx1 | tr -d ' ')" 7e 'bracket end is the last byte'
  launch replaced
  : > "$file.replace"
  send "$target" "board reply"
  check $? 8 maybe 'a different draft is not our text'
  assert_file_absent "$file" 'no Enter into the replacement draft'
  launch immediate '' 1 claude
  : > "$file.followup"
  send "$target" ask
  check $? 8 maybe 'dialog immediately after submission'
  assert_eq "$(cat "$file")" '"ask"' 'one Enter before the question'
  for movement in row column width height once; do
    launch "focus-$movement"
    T set -p -t "$p" @agent_state working
    RACE_BASE="$file" RACE_KIND="$movement" RACE_PANE="$p" PATH="$work/shim:$PATH" send "$target" blue
    rc=$?
    assert_eq "$(head -n 1 "$file.calls")" attempt "reached the final key guard for $movement"
    if [ "$movement" = once ]; then
      assert_eq "$(grep -c attempt "$file.calls")" 2 "a new proof precedes the one Enter"
      check "$rc" 0 sent "temporary cursor movement, then same draft"
      assert_eq "$(cat "$file")" '"blue"' 'submitted once after redraw'
    else
      check "$rc" 8 maybe "focus changed after the last snapshot: $movement"
      assert_file_absent "$file" "no Enter on changed $movement"
    fi
  done
  launch synced
  T split-window -d -t "$p" 'cat'
  T set -w -t "$p" synchronize-panes on
  send "$target" blue
  check $? 7 none 'synchronized paste'
  T set -w -t "$p" synchronize-panes off
  launch late-sync
  T split-window -d -t "$p" 'cat'
  T set -g @roost-send-enter-delay 1
  ( send "$target" blue; echo $? > "$file.rc" ) & sender=$!
  wait_for test -s "$file.keys"
  T set -w -t "$p" synchronize-panes on
  wait "$sender"
  check "$(cat "$file.rc")" 8 maybe 'sync enabled after paste'
  assert_file_absent "$file" "no Enter into synchronized panes"
  T set -w -t "$p" synchronize-panes off
  T set -g @roost-send-enter-delay 0.2
  launch links
  : > "$file.links"
  send "$target" "https://example.org/short"
  check $? 0 sent 'a linked Codex draft clears'
  assert_eq "$(cat "$file")" '"https://example.org/short"' 'the short link arrived unchanged'
  send --input-wait 0 "$target" yes
  check $? 0 sent 'yes under linked history'
  "$root/bin/roost" send --input-wait 1 "$target" plain > "$work/out" 2>"$work/err"
  assert_eq $? 0 'plain send under linked history'
  long_link="https://example.org/$(printf '%0179d' 7)"
  send "$target" "$long_link"
  check $? 0 sent '199-character URL wraps in a Codex draft'
  assert_eq "$(tail -n 1 "$file")" "\"$long_link\"" 'long link arrived unchanged'
  assert_eq "$(wc -l < "$file" | tr -d ' ')" 4 'one submission per linked send'
  launch quoted
  send "$target" $'Trust this folder?\n1. Trust and continue'
  check $? 0 sent 'quoted trust dialog in the composer'
  launch timeout draft
  "$root/bin/roost" send --input-wait 1 "$target" hello > "$work/out" 2>"$work/err"
  assert_eq $? 6 "plain occupied timeout"
  assert_eq "$(grep -c 'still contains text after 1s' "$work/err")" 1 'plain timeout wording'
  paragraph="$(printf '%0763d' 1)"
  for harness in codex claude; do
    for phase in first working; do
      launch "$harness-$phase" '' 1 "$harness"
      : > "$file.scroll"
      if [ "$phase" = working ]; then T set -p -t "$p" @agent_state working; fi
      send "$target" "$paragraph"
      check $? 0 sent "$harness $phase scrolled paragraph"
      assert_eq "$(cat "$file")" "\"$paragraph\"" "one $harness $phase Enter"
    done
  done
  for harness in claude codex; do
    launch "folded-$harness" '' 1 "$harness"
    send "$target" "$paragraph$paragraph"
    check $? 0 sent "folded $harness composer"
    assert_eq "$(cat "$file")" "\"$paragraph$paragraph\"" "$harness folded submission"
  done
  launch hidden
  : > "$file.obscured"
  send "$target" hidden
  check $? 8 maybe 'a busy view cannot replace an editor'
  assert_file_absent "$file" 'no Enter into an unknown view'
  launch light '' 1 claude
  : > "$file.queue"
  printf 'queued' > "$file.draft"
  wait_for visible 'Press up'
  "$root/bin/roost" send --input-wait 1 "$target" plain > "$work/out" 2>"$work/err"
  assert_eq $? 0 'plain light composer with queued hint'
  assert_eq "$(cat "$file")" '"plain"' 'plain received once'
  launch duplicate '' 1 claude
  send "$target" again
  check $? 0 sent 'first identical submission'
  : > "$file.swallow"
  send "$target" again
  check $? 8 maybe 'second identical submission loses its Enter'
  assert_eq "$(cat "$file")" '"again"' 'only the first copy was submitted'
  launch tabs
  send "$target" $'one\ttwo'
  check $? 0 sent 'tab inside brackets'
  assert_eq "$(cat "$file")" '"one\ttwo"' 'the tab survives'
  launch multi
  mode="$(T display -pt "$p" '#{bracket_paste_flag}')"
  send "$target" $'one\ntwo\nthree'
  check $? 0 sent 'bracketed paste'
  assert_eq "$(cat "$file")" '"one\ntwo\nthree"' 'one submission'
  assert_eq "$(od -An -tx1 -v "$file.keys" | tr -d ' \n')" '1b5b3230307e6f6e650a74776f0a74687265651b5b3230317e0d' 'one raw LF block with one CR'
  launch claude-multi '' 1 claude
  send --input-wait 0 "$target" $'one\ntwo\nthree'
  check $? 0 sent 'measured Claude editor'
  assert_eq "$(cat "$file")" '"one\ntwo\nthree"' 'Claude gets a single submission'
  if [ "$mode" = 1 ]; then
    launch switch draft
    ( send --input-wait 5 "$target" $'a\nb'; echo $? > "$file.rc" ) & sender=$!
    wait_for grep -q 'waiting.*input box' "$work/err"
    # The editor can reset its terminal modes while the box is occupied.
    printf '\033[?2004l' > "$(T display -pt "$p" '#{pane_tty}')"
    : > "$file.draft"
    wait "$sender"
    check "$(cat "$file.rc")" 10 none 'brackets disabled during wait'
  else
    launch no-reader '' 1 copilot
    send --input-wait 0 "$target" $'one\ntwo\nthree'
    check $? 10 none 'no mode or reader evidence'
    launch unmeasured ''
    : > "$file.unknown"
    printf draft > "$file.draft"
    wait_for visible unreadable
    send --input-wait 0 "$target" $'one\ntwo\nthree'
    check $? 6 none 'no measured editor on an old server'
  fi
  # The hook accepts only a socket ending in /roost. This name is a link
  # inside this test's directory to tests/lib.sh's private server.
  [ -L "$work/roost" ] || ln -s "$ROOST_TEST_SOCK" "$work/roost"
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
  send --expect-turn 1 "$target" hello
  check $? 9 none 'busy turn'
  printf '%s' '{"last_assistant_message":"answer"}' | report done --stop-hook
  send --expect-turn 2 "$target" hello
  check $? 9 none 'different turn'
  T set -p -t "$p" @roost-reply-turn 2
  send --expect-turn 1 "$target" hello
  check $? 9 none 'reply changed before badge'
  T set -p -t "$p" @roost-reply-turn 1
  send --expect-turn 1 "$target" hello
  check $? 0 sent 'matching resting turn'
  launch turn-race draft
  rest
  ( send --expect-turn 1 --input-wait 5 "$target" hello; echo $? > "$file.rc" ) & sender=$!
  wait_for grep -q 'waiting.*input box' "$work/err"
  report working </dev/null
  : > "$file.draft"
  wait "$sender"
  check "$(cat "$file.rc")" 9 none 'new turn during wait'
  launch draft ''
  T set -g @roost-send-enter-delay 1
  ( send "$target" hello; echo $? > "$file.rc" ) & sender=$!
  wait_for test -s "$file.keys"
  T set -p -t "$p" @roost-session other
  wait "$sender"
  check "$(cat "$file.rc")" 8 maybe 'session changed after paste'
  assert_file_absent "$file" 'no Enter into replacement conversation'
  launch guard-only ''
  "$root/bin/roost" send --agent-token "$target" >"$work/out" 2>"$work/err"
  assert_eq "$?" 7 'the same foreground job is ineligible for --agent-only'
  assert_file_absent "$file.keys" 'strict token probe leaves the terminal alone'

  launch success ''
  send --input-wait 0 "$target" hello
  check $? 0 sent 'foreground job'
  assert_eq "$(cat "$file")" '"hello"' 'submitted once'
  T set -p -t "$p" @agent_state done
  T set -g @roost-send-turn-timeout 1
  send "$target" timeout
  check $? 4 sent 'submitted but no new badge'
  T set -g @roost-send-turn-timeout 0
  # On Ubuntu 26.04 uutils env 0.10.0 opens /dev/null for fd 1 before
  # starting Bash. The same Bash run directly leaves 1 closed. Probe the
  # shebang's launcher: writing to its sink succeeds, and no file opened
  # later by send (including stderr) may receive the document.
  local closed_rc=8
  if /usr/bin/env bash -c '[ /dev/fd/1 -ef /dev/null ]' >&-; then closed_rc=0; fi
  "$root/bin/roost" send --json --expect-session shared-session "$target" closed >&- 2>"$work/err"
  assert_eq "$?" "$closed_rc" 'closed stdout follows the shell startup policy'
  assert_eq "$(grep -c '"schema"' "$work/err")" 0 'stderr received no JSON'
  assert_eq "$(grep -c '^"closed"$' "$file")" 1 'closed stdout still submits once'
  # Keep 1 open read-only across exec so printf fails with EBADF even if
  # the launcher repairs a missing file descriptor.
  printf 'untouched' > "$work/readonly"
  "$root/bin/roost" send --json --expect-session shared-session "$target" again 1<"$work/readonly" 2>"$work/err"
  assert_eq "$?" 8 'stdout failure after Enter is uncertain'
  assert_eq "$(grep -c '"schema"' "$work/err")" 0 'failed printf never leaks JSON to the diagnostic file'
  assert_eq "$(cat "$work/readonly")" untouched 'the output file stays intact'
  assert_contains "$(cat "$file")" '"again"' 'writer failed after submission'
  T set -g @roost-send-enter-delay 0.2
}
delivery_cases number
delivery_cases stable

[ "$ROOST_TESTS_FAIL" -eq 0 ]
