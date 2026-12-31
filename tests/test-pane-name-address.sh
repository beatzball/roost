#!/usr/bin/env bash
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
. "$HERE/scripts/lib/roost-pane-id.sh"
ROOST="$HERE/bin/roost"

work="$(mktemp -d /tmp/amx.XXXX)"; sock="$work/roost"
trap 'tmux -S "$work/roost" kill-server 2>/dev/null; tmux -S "$work/restored/roost" kill-server 2>/dev/null; rm -rf "$work"' EXIT
export HOME="$work/home" XDG_CONFIG_HOME="$work/config" XDG_DATA_HOME="$work/data" XDG_STATE_HOME="$work/state"
export COPILOT_HOME="$work/copilot" CODEX_HOME="$work/codex" PI_CODING_AGENT_DIR="$work/pi"
export CLAUDE_SETTINGS="$work/claude/settings.json" CLAUDE_CONFIG_DIR="$work/claude"
export OPENCODE_CONFIG_DIR="$work/opencode" ROOST_SOCKET="$sock" ROOST_NO_SHIM=1
export ROOST_RECORD_DIR="$work/records" ROOST_EVENTS="$work/events"
unset TMUX TMUX_PANE ZDOTDIR
mkdir -p "$HOME"
T() { tmux -S "$sock" "$@"; }
R() { "$ROOST" "$@"; }
id_of() { T show-options -pqv -t "$1" @roost-id; }
export ROOST_NAME_WORDS="$work/words"
mkdir -p "$ROOST_NAME_WORDS"
printf '%s\n' bright brave calm shiny gentle golden kind merry snowy tiny quiet > "$ROOST_NAME_WORDS/adjectives"
printf '%s\n' ferret otter heron badger fox owl rabbit tiger dolphin raven > "$ROOST_NAME_WORDS/nouns"

# Capture stdout separately so a matching diagnostic cannot hide a bad exit.
run() {
  rc=0
  R "$@" >"$work/out" 2>"$work/err" || rc=$?
  err="$(cat "$work/err")"
}

[ ! -e "$XDG_STATE_HOME/roost/names/br/bright-ferret" ]
assert_true $? "bright-ferret has no name file"
T -f /dev/null new-session -d -s main -n bright-ferret "cat > '$work/input'" || exit 1
for target in bright-ferret quiet-heron; do
  run send "$target" hello
  assert_eq "$rc|$err" "2|roost send: no pane is called $target" "$target refuses window fallback"
done
[ -f "$work/input" ] && [ ! -s "$work/input" ]
assert_true $? "the matching window received nothing"

for target in otter-brave brave-brave-otter; do
  roost_pane_id_target "$target"
  assert_eq $? 1 "$target stays ordinary"
done
T new-window -d -n otter-brave 'echo reached; exec sleep 300'
run screen otter-brave
assert_contains "$(cat "$work/out")" reached "screen shows the intended window"
assert_eq "$rc" 0 "screen reaches the reversed window name"
before="$(T list-windows -F '#{window_id}')"
run spawn brave-otter 'sleep 300'
assert_eq "$rc|$err" "2|roost spawn: brave-otter looks like a pane name; pick another name for the window" "spawn refuses a reserved name"
assert_eq "$(T list-windows -F '#{window_id}')" "$before" "refusal opened no window"

# Keep quiet-heron unissued even if the random draw would have picked it.
sed '$d' "$ROOST_NAME_WORDS/adjectives" > "$work/short"
mv "$work/short" "$ROOST_NAME_WORDS/adjectives"
agent="exec /bin/sh '$HERE/tests/fixtures/turn-agent.sh' '$HERE/scripts/roost-agent-state' 0 0.5"
other="$(R spawn map-mockup 'sleep 300')"
assert_eq $? 0 "spawn accepts map-mockup"
require_pane "$other" map-mockup
T respawn-pane -k -t "$other" "$agent"
pane="$(R spawn worker "$agent")"
require_pane "$pane" worker
# A first send can predict a turn only after the agent reports a badge.
for p in "$pane" "$other"; do
  env TMUX="$sock,$(T display -p '#{pid}'),0" TMUX_PANE="$p" "$HERE/scripts/roost-agent-state" idle </dev/null
done
echo quiet >> "$ROOST_NAME_WORDS/adjectives"
id="$(id_of "$pane")"
nick="$(T show-options -pqv -t "$pane" @roost-nick)"
upper="$(printf '%s' "$nick" | tr a-z A-Z)"
[ -n "$nick" ] && [ -n "$id" ] || exit 1

turn=0
for target in "$id" "$nick" "$upper"; do
  turn=$((turn+1))
  run send "$target" hello
  assert_eq "$rc|$(cat "$work/out")" "0|$pane $turn" "send reaches $target"
  R wait-done --turn "$turn" "$id" 5 >/dev/null || exit 1
done

# Compare the same completed reply, including the no-dialog refusal's target.
for verb in read wait-done answer; do
  case "$verb" in read) set -- ;; wait-done) set -- 1 ;; answer) set -- --deny ;; esac
  for target in "$id" "$nick" "$upper"; do
    run "$verb" "$target" "$@"
    if [ "$target" = "$id" ]; then
      expected="$rc"
      cp "$work/out" "$work/reference"
    fi
    cmp -s "$work/out" "$work/reference"
    assert_eq "$rc|$?" "$expected|0" "$verb $target matches the ID's status and stdout"
    if [ "$verb" = answer ]; then
      assert_eq "$rc" 6 "answer sees no dialog"
      assert_contains "$err" "'$pane' is not blocked" "answer identifies $pane"
    fi
  done
done

# The action picker checks its own pane inputs before handing off to send.
T set-option -p -t "$pane" @roost-harness claude
for target in "$id" "$nick"; do
  brief="$work/$target.md"
  echo hello > "$brief"
  run do send "$brief" "$target"
  assert_eq "$rc" 0 "do send accepts $target"
  turn=$((turn+1))
  R wait-done --turn "$turn" "$id" 5 >/dev/null || exit 1
  assert_contains "$(R read "$id")" "Read $brief and follow it." "do send delivered the brief for $target"
done
run do send "$brief" quiet-heron
assert_eq "$rc" 2 "do send refuses an unissued name"

turn=0
for label in "$nick" quiet-heron; do
  run send --from "$label" "$other" hi
  assert_eq "$rc" 0 "send accepts --from $label"
  turn=$((turn+1))
  R wait-done --turn "$turn" "$other" 5 >/dev/null
  expected="$label"
  [ "$label" != "$nick" ] || expected="pane:$id"
  assert_eq "$(cat "$ROOST_RECORD_DIR"/*/"${other#%}"/replies/00000$turn.sent_by 2>/dev/null)" "$expected" "sender recorded for $label"
done

# Closing consumes the pane. Restore its identity at the same tmux number
# on a fresh server for each spelling so even the close output can match.
# On tmux 3.4 starting a session while the old server is shutting down can
# fail with "server exited unexpectedly". Wait for its PID to disappear
# because tmux can leave the socket file behind after it exits.
for target in "$id" "$nick" "$upper"; do
  if [ "$target" != "$id" ]; then
    old_pid="$(T display -p '#{pid}')"
    T kill-server
    for ((attempt=0; attempt<100; attempt++)); do
      kill -0 "$old_pid" 2>/dev/null || break
      sleep 0.05
    done
    if [ "$attempt" -eq 100 ]; then
      echo "FAIL: timed out waiting for tmux server PID $old_pid to exit" >&2
      exit 1
    fi
    T -f /dev/null new-session -d -s main 'exec sleep 300'
    for ((i=1; i<=${pane#%}; i++)); do T new-window -d 'exec sleep 300'; done
    roost_pane_id_restore T "$pane" "$id" || exit 1
  fi
  # Without a badge send has no predicted turn, so its stdout can also
  # be compared byte for byte across addresses, independent of turn order.
  T respawn-pane -k -t "$pane" "exec sleep 300"
  T set-option -pu -t "$pane" @agent_state
  run send "$target" hello
  [ "$target" != "$id" ] || cp "$work/out" "$work/sent"
  cmp -s "$work/out" "$work/sent"
  assert_eq "$rc|$?" "0|0" "send $target matches the stable ID before a badge"
  run close --force "$target"
  [ "$target" != "$id" ] || cp "$work/out" "$work/closed"
  cmp -s "$work/out" "$work/closed"
  assert_eq "$rc|$?" "0|0" "close $target matches the stable ID"
done
run send "$nick" x
assert_eq "$rc|$err" "2|roost send: $nick ($id) has closed" "closed name retains its ID"
run wait-done "$nick" 1
assert_eq "$rc" 2 "wait-done refuses a closed name"
[ "$ROOST_TESTS_FAIL" -eq 0 ]
