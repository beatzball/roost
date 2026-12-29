#!/usr/bin/env bash
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
. "$HERE/scripts/lib/roost-pane-id.sh"
ROOST="$HERE/bin/roost"

work="$(mktemp -d /tmp/amx.XXXX)"; sock="$work/roost"
trap 'tmux -S "$work/roost" kill-server 2>/dev/null; tmux -S "$work/other" kill-server 2>/dev/null; rm -rf "$work"' EXIT
export HOME="$work/home" XDG_CONFIG_HOME="$work/config" XDG_DATA_HOME="$work/data" XDG_STATE_HOME="$work/state"
export COPILOT_HOME="$work/copilot" CODEX_HOME="$work/codex" PI_CODING_AGENT_DIR="$work/pi"
export CLAUDE_SETTINGS="$work/claude/settings.json" CLAUDE_CONFIG_DIR="$work/claude"
export OPENCODE_CONFIG_DIR="$work/opencode" ROOST_SOCKET="$sock" ROOST_NO_SHIM=1
export ROOST_RECORD_DIR="$work/records" ROOST_EVENTS="$work/events"
unset TMUX TMUX_PANE ZDOTDIR
mkdir -p "$HOME"
export ROOST_NAME_WORDS="$work/words"
mkdir "$ROOST_NAME_WORDS"
# Enough pairs for both servers and the IDs burned by losing callers.
printf 'calm\nbrave\nquiet\nwarm\nkind\nsoft\nbright\nquick\n' > "$ROOST_NAME_WORDS/adjectives"
printf 'otter\nfox\nheron\nmouse\nduck\nraven\nlion\nbear\n' > "$ROOST_NAME_WORDS/nouns"

# Each background job has its own socket variable and shares the registry.
T() { tmux -S "$sock" "$@"; }
new_pane() { T new-window -d -P -F '#{pane_id}' 'sleep 300'; }
# Read both options from the server so stale shell outputs cannot pass.
matches() {
  local row
  row="$(T display -p -t "$1" '#{@roost-id}|#{@roost-nick}')" || return 1
  roost_pane_name_resolve "${row#*|}" && [ "$ROOST_PANE_ID" = "${row%%|*}" ]
}

T -f /dev/null new-session -d -s main 'sleep 300' || exit 1
pane="$("$ROOST" spawn worker 'sleep 300')" || exit 1
nick="$(T show-options -pqv -t "$pane" @roost-nick)"
id="$(T show-options -pqv -t "$pane" @roost-id)"
roost_pane_name_is "$nick" && matches "$pane"
assert_true $? "spawn gives a pane a name resolving to its stable ID"
boot="$(T display -p -t "$pane" '#{start_time}-#{pid}')"
TMUX="$sock,0,0" TMUX_PANE="$pane" "$ROOST" identify --session rec-1 --cwd /r/one --harness pi
dir="$ROOST_RECORD_DIR/$boot/${pane#%}"
assert_eq "$(cat "$dir/roost_id")" "$id" "identity records the stable ID"
[ -n "$nick" ] && [ "$(cat "$dir/nick")" = "$nick" ]
assert_true $? "identity records the pane name"

# The first identity report can precede adoption of a hand-opened pane.
early="$(new_pane)"
TMUX="$sock,0,0" TMUX_PANE="$early" "$ROOST" identify --session rec-2 --cwd /r/one --harness pi
early_dir="$ROOST_RECORD_DIR/$boot/${early#%}"
[ ! -e "$early_dir/nick" ] && roost_pane_id_ensure T "$early" && matches "$early" &&
  [ "$(cat "$early_dir/nick")" = "$(T show-options -pqv -t "$early" @roost-nick)" ]
assert_true $? "adoption fills in the name on an earlier record"

# A saved ID owns the name even after its pane closes.
T kill-pane -t "$pane"
a="$(new_pane)"
roost_pane_id_restore T "$a" "$id" && matches "$a" && [ "$ROOST_PANE_ID" = "$id" ] &&
  [ "$(T show-options -pqv -t "$a" @roost-nick)" = "$nick" ]
assert_true $? "restore brings back the same name and ID"
b="$(new_pane)"
roost_pane_id_ensure T "$b" && roost_pane_id_move T "$a" "$b" "$id" "$boot" &&
  matches "$b" && [ "$ROOST_PANE_ID" = "$id" ] && [ "$(T show-options -pqv -t "$b" @roost-nick)" = "$nick" ] &&
  matches "$a" && [ "$ROOST_PANE_ID" != "$id" ] && [ "$(T show-options -pqv -t "$a" @roost-nick)" != "$nick" ]
assert_true $? "move carries the old name and gives the source a fresh pair"

# Simulate panes issued before names existed.
old_pane() {
  roost_pane_id__new && roost_pane_id_remember "$ROOST_PANE_ID" &&
    T set-option -p -t "$1" @roost-id "$ROOST_PANE_ID" || return 1
  local dir="$ROOST_RECORD_DIR/$boot/${1#%}"
  TMUX="$sock,0,0" TMUX_PANE="$1" "$ROOST" identify --session "old-${1#%}" --cwd /r/one --harness pi &&
    [ "$(cat "$dir/roost_id")" = "$ROOST_PANE_ID" ] && [ ! -e "$dir/nick" ]
}

# Check the file before another identity report can repair the record.
backed_up() {
  [ "$(cat "$ROOST_RECORD_DIR/$boot/${1#%}/nick" 2>/dev/null)" = "$(T show-options -pqv -t "$1" @roost-nick)" ]
}
a="$(new_pane)"
old_pane "$a" && roost_pane_id_ensure T "$a" && [ "$ROOST_PANE_ID_NEW" = 0 ] && matches "$a" && backed_up "$a"
assert_true $? "ensure names an old pane without requesting a shape save"
b="$(new_pane)"
old_pane "$b" && "$ROOST" status >/dev/null && matches "$b" && backed_up "$b"
assert_true $? "status names an old pane"

# Capture each caller's own result before reading the server's options.
ensure_pair() {
  roost_pane_id_ensure T "$1" && printf '%s|%s\n' "$ROOST_PANE_ID" "${ROOST_PANE_NICK:-}"
}

# Race two callers on each blank pane and inspect the winning pair.
race() {
  local i p first second pair
  for ((i=0; i<20; i++)); do
    p="$(new_pane)" || return 1
    ensure_pair "$p" > "$work/first" & first=$!
    ensure_pair "$p" > "$work/second" & second=$!
    wait "$first" && wait "$second" && matches "$p" || return 1
    pair="$(T display -p -t "$p" '#{@roost-id}|#{@roost-nick}')" || return 1
    [ "$(cat "$work/first")" = "$pair" ] && [ "$(cat "$work/second")" = "$pair" ] || return 1
  done
}
race
assert_true $? "both callers return the winning pair on each of 20 panes"

# Collect only the windows this job opened, excluding the seed session.
allocate() {
  local sock="$1" i p
  for ((i=0; i<40; i++)); do
    p="$(new_pane)" && roost_pane_id_ensure T "$p" && matches "$p" || return 1
    T show-options -pqv -t "$p" @roost-nick || return 1
  done
}
tmux -S "$work/other" -f /dev/null new-session -d -s main 'sleep 300' || exit 1
allocate "$sock" > "$work/one" & first=$!
allocate "$work/other" > "$work/two" & second=$!
wait "$first" && wait "$second" && [ "$(sort -u "$work/one" "$work/two" | grep -c .)" = 80 ]
assert_true $? "two servers issue 80 distinct names resolving to their own IDs"

# A separate registry makes all four possible names available.
export XDG_STATE_HOME="$work/tiny"
printf 'brave\nquiet\n' > "$ROOST_NAME_WORDS/adjectives"
printf 'otter\n' > "$ROOST_NAME_WORDS/nouns"
for i in 1 2 3 4; do
  p="$("$ROOST" spawn "tiny$i" 'sleep 300')" || exit 1
  T show-options -pqv -t "$p" @roost-nick >> "$work/names"
done
assert_eq "$(sort -u "$work/names" | grep -c .)" 4 "four panes get four distinct names"
p="$("$ROOST" spawn tiny5 'sleep 300' 2>"$work/err")"
assert_true $? "spawn succeeds after exhaustion"
roost_pane_id_parse "$(T show-options -pqv -t "$p" @roost-id)"
assert_true $? "the fifth pane has a stable ID"
assert_eq "$(T show-options -pqv -t "$p" @roost-nick)" "" "the fifth pane has no name"
assert_eq "$(cat "$work/err")" "roost: no free pane names; add words to the lists" "spawn warns once"
[ "$ROOST_TESTS_FAIL" -eq 0 ]
