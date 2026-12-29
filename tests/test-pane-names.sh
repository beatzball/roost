#!/usr/bin/env bash
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
. "$HERE/scripts/lib/roost-pane-id.sh"
work="$(mktemp -d /tmp/amx.XXXX)" || exit 1
sock="$work/roost"
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" XDG_CONFIG_HOME="$work/config" XDG_DATA_HOME="$work/data" XDG_STATE_HOME="$work/state"
export COPILOT_HOME="$work/copilot" CODEX_HOME="$work/codex" PI_CODING_AGENT_DIR="$work/pi"
export CLAUDE_SETTINGS="$work/claude/settings.json" CLAUDE_CONFIG_DIR="$work/claude"
export OPENCODE_CONFIG_DIR="$work/opencode" ROOST_SOCKET="$sock" ROOST_NO_SHIM=1
export ROOST_RECORD_DIR="$work/records" ROOST_EVENTS="$work/events"
unset TMUX TMUX_PANE ZDOTDIR
mkdir -p "$HOME"

# Each case starts with a fresh issued set, even when the words repeat.
fixture() {
  export XDG_STATE_HOME="$work/$1/state" ROOST_NAME_WORDS="$work/$1/words"
  root="$XDG_STATE_HOME/roost/names"
  mkdir -p "$ROOST_NAME_WORDS" || exit 1
  printf '%s\n' brave quiet > "$ROOST_NAME_WORDS/adjectives"
  printf '%s\n' otter > "$ROOST_NAME_WORDS/nouns"
}

fixture shape
roost_pane_name_shape brave-otter && roost_pane_name_shape Brave-Otter &&
  [ "$ROOST_PANE_NAME_TEXT" = brave-otter ] &&
  roost_pane_name_shape quiet-brave-otter
assert_true $? "two and three words fold to lowercase"
for bad in brave-brave-otter otter brave_otter br-otter brave-abcdefghijk brave-otter2 brave-otter-heron-cedar; do
  ! roost_pane_name_shape "$bad"
  assert_true $? "reject $bad"
done

fixture order
printf '%s\n' heron >> "$ROOST_NAME_WORDS/nouns"
roost_pane_name_listed brave-otter && roost_pane_name_listed quiet-brave-otter &&
  ! roost_pane_name_listed otter-brave && ! roost_pane_name_listed map-mockup
assert_true $? "only adjectives followed by a noun are listed"

fixture end
for i in 1 2 3 4; do
  roost_pane_id__new && roost_pane_name_for "$ROOST_PANE_ID" || exit 1
  echo "$ROOST_PANE_NICK" >> "$work/names"
done
assert_eq $'brave-otter\nquiet-otter' "$(head -2 "$work/names" | LC_ALL=C sort)" "both short names first"
assert_eq $'brave-quiet-otter\nquiet-brave-otter' "$(tail -2 "$work/names" | LC_ALL=C sort)" "both long names next"
roost_pane_id__new || exit 1
roost_pane_name_for "$ROOST_PANE_ID" 2>"$work/error"
[ "$?" = 1 ] && [ -z "$ROOST_PANE_NICK" ] &&
  echo 'roost: no free pane names; add words to the lists' | cmp -s - "$work/error"
assert_true $? "exhaustion clears nick and reports exactly one line"

fixture three
mkdir -p "$root/br" "$root/qu"
touch "$root/br/brave-otter" "$root/qu/quiet-otter"
roost_pane_id__new && roost_pane_name_for "$ROOST_PANE_ID" || exit 1
case "$ROOST_PANE_NICK" in brave-quiet-otter|quiet-brave-otter) true ;; *) false ;; esac
assert_true $? "reserved short names force a third word"

fixture stable
roost_pane_id__new || exit 1
id="$ROOST_PANE_ID"
roost_pane_name_for "$id" || exit 1
name="$ROOST_PANE_NICK"
roost_pane_name_for "$id" && [ "$ROOST_PANE_NICK" = "$name" ] &&
  roost_pane_name_resolve "$name" && [ "$ROOST_PANE_ID" = "$id" ]
assert_true $? "one ID keeps its name and resolves back"

# A broken reverse record must fail closed even when fresh words are available.
fixture damaged
roost_pane_id__new || exit 1
id="$ROOST_PANE_ID"
mkdir -p "$root/ids/${id:2:2}"
echo invalid > "$root/ids/${id:2:2}/$id"
! roost_pane_name_for "$id" && [ -z "$ROOST_PANE_NICK" ] && [ ! -d "$root/br" ] && [ ! -d "$root/qu" ]
assert_true $? "a damaged ID file prevents a second reservation"

fixture missing
rm "$ROOST_NAME_WORDS/nouns"
roost_pane_id__new || exit 1
! roost_pane_name_for "$ROOST_PANE_ID" 2>"$work/error" && [ -z "$ROOST_PANE_NICK" ] &&
  echo "roost: cannot read the pane name lists in $ROOST_NAME_WORDS" | cmp -s - "$work/error"
assert_true $? "a missing list reports the word directory"

# Check every losing reservation, even if both callers returned the winner.
race() {
  local id left right name file owner
  roost_pane_id__new || return 1
  id="$ROOST_PANE_ID"
  (roost_pane_name_for "$id" && echo "$ROOST_PANE_NICK") > "$work/left" &
  left=$!
  (roost_pane_name_for "$id" && echo "$ROOST_PANE_NICK") > "$work/right" &
  right=$!
  wait "$left" && wait "$right" || return 1
  name="$(cat "$work/left")"
  [ "$name" = "$(cat "$work/right")" ] || return 1
  roost_pane_name_resolve "$name" && [ "$ROOST_PANE_ID" = "$id" ] || return 1
  for file in "$root"/??/*; do
    IFS= read -r owner < "$file" || return 1
    [ "${file##*/}" != "$name" ] && [ "$owner" = "$id" ] || continue
    if roost_pane_name_resolve "${file##*/}"; then return 1; fi
    [ -z "$ROOST_PANE_ID" ] || return 1
  done
}
fixture race
printf '%s\n' brave quiet calm swift bright warm kind soft cool tall wide gentle green blue amber misty wild sunny tiny golden > "$ROOST_NAME_WORDS/adjectives"
printf '%s\n' otter heron bear wolf eagle fox cat dog rabbit cow horse mouse hawk raven shark whale seal moth duck owl > "$ROOST_NAME_WORDS/nouns"
for ((i=0; i<50; i++)); do race || break; done
assert_eq 50 "$i" "two callers agree and only the winner resolves in every race"

fixture crash
roost_pane_id__new || exit 1
id="$ROOST_PANE_ID"
mkdir -p "$root/br"
echo "$id" > "$root/br/brave-otter"
roost_pane_name_is Brave-Otter && ! roost_pane_name_resolve brave-otter && [ -z "$ROOST_PANE_ID" ] &&
  roost_pane_name_for "$id" && [ "$ROOST_PANE_NICK" != brave-otter ] &&
  roost_pane_name_resolve "$ROOST_PANE_NICK" && [ "$ROOST_PANE_ID" = "$id" ]
assert_true $? "a crash burns the first name and leaves the ID usable"

fixture folders
roost_pane_id__new || exit 1
id="$ROOST_PANE_ID"
roost_pane_name_for "$id" || exit 1
name="$ROOST_PANE_NICK"
[ "$(cat "$root/${name:0:2}/$name")" = "$id" ] && [ "$(cat "$root/ids/${id:2:2}/$id")" = "$name" ]
assert_true $? "both files use the first two letters or digits of their key"
[ "$ROOST_TESTS_FAIL" -eq 0 ]
