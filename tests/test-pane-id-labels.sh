#!/usr/bin/env bash
# The stable pane ID (#247, @roost-id) in the TUI: the pane border, the
# switcher rows, and the creation hooks that stamp a pane opened by hand.
# The border shows the friendly name (@roost-nick) in place of the ID, and the
# ID when there is no friendly name; then %N, then the label.
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
. "$HERE/scripts/lib/roost-pane-id.sh"
roost_test_server; trap roost_test_teardown EXIT
T source-file "$HERE/tmux/roost.conf"
# No @roost-home on this server yet: the creation hooks would run
# "/bin/roost" and do nothing, so the border and switcher cases below see
# exactly the IDs this file stamps and no others. The hook cases at the end
# set it.
T set-option -gu @roost-home

# A pane pinned to `exec sleep 600` reports "sleep" on every OS (tests/lib.sh,
# roost_test_server), so a whole border string can be compared exactly.
wait_sleep() {
  local _
  for _ in $(seq 1 50); do
    [ "$(T display-message -p -t "$1" '#{pane_current_command}')" = sleep ] && return 0
    sleep 0.05
  done
  return 1
}
border() { T list-panes -a -F "#{pane_id}|#{E:@roost-pane-border}" | awk -F'|' -v p="$1" '$1==p { print $2 }'; }

# --- the pane border ---------------------------------------------------------
w0="$(T display-message -p '#{window_id}')"
p0="$(T display-message -p '#{pane_id}')"
pa="$(T split-window -d -P -F '#{pane_id}' -t "$p0" 'exec sleep 600')"
pb="$(T split-window -d -P -F '#{pane_id}' -t "$p0" 'exec sleep 600')"
wait_sleep "$pa"; wait_sleep "$pb"
ida="p-38m-3t4-3"
roost_pane_id_parse "$ida"; assert_eq "$ROOST_PANE_ID" "$ida" "the fixture ID is a valid pane ID"
T set-option -p -t "$pa" @roost-id "$ida"

assert_eq "$(border "$pa")" " $ida $pa sleep " "an ID and no friendly name: the border reads ID, then %N, then the label"
assert_eq "$(border "$pb")" " $pb sleep " "a pane with no ID: the border reads %N exactly as before, no stray space"

T set-option -p -t "$pa" @roost-name claude
T set-option -p -t "$pa" @agent_state blocked
T set-option -g @roost-glyph-blocked "B"
assert_eq "$(border "$pa")" " B $ida $pa claude · blocked " "an agent pane: glyph, ID, %N, name, state"
T set-option -p -t "$pb" @agent_state blocked
assert_eq "$(border "$pb")" " B $pb sleep · blocked " "an agent pane with no ID: glyph, %N, name, state"
T set-option -pu -t "$pb" @agent_state
T set-option -pu -t "$pa" @agent_state
T set-option -pu -t "$pa" @roost-name

# A friendly name takes the ID's place; without one the ID comes back.
T set-option -p -t "$pa" @roost-nick swift-otter
assert_eq "$(border "$pa")" " swift-otter $pa sleep " "a named pane: the border reads the friendly name, then %N, and no ID"
T set-option -p -t "$pa" @roost-name claude
T set-option -p -t "$pa" @agent_state blocked
assert_eq "$(border "$pa")" " B swift-otter $pa claude · blocked " "a named agent pane: glyph, friendly name, %N, label, state"
T set-option -pu -t "$pa" @agent_state
T set-option -pu -t "$pa" @roost-name
T set-option -pu -t "$pa" @roost-nick
assert_eq "$(border "$pa")" " $ida $pa sleep " "with the friendly name gone, the border shows the ID again"

# The format tmux actually draws is the installed option, not a copy of it.
assert_eq "$(T show-options -wgqv pane-border-format)" "#{E:@roost-pane-border}" \
  "pane-border-format draws @roost-pane-border"

# --- the switcher rows -------------------------------------------------------
# w0 holds three panes (a header and three indented rows); w1 is a single-pane
# window (one flat row). Mixed: pa and p1 have IDs, p0 and pb do not.
p1="$(T new-window -d -P -F '#{pane_id}' 'exec sleep 600')"
wait_sleep "$p1"
id1="p-2dw-ggk-6"
roost_pane_id_parse "$id1"; assert_eq "$ROOST_PANE_ID" "$id1" "the second fixture ID is a valid pane ID"
T set-option -p -t "$p1" @roost-id "$id1"
T rename-window -t "$w0" multi
T rename-window -t "$p1" single

rows="$(NO_COLOR=1 ROOST_SWITCH_SOCK="$ROOST_TEST_SOCK" ROOST_SWITCH_DUMP=1 "$HERE/scripts/roost-switch")"
prow() { printf '%s\n' "$rows" | awk -F'\t' -v p="$1" '$3==p'; }
# Fields 4.. are what fzf shows (--with-nth=4..); the rows have no tab there.
shown() { prow "$1" | cut -f4-; }

assert_eq "$(prow "$pa" | wc -l | tr -d ' ')" "1" "a pane with an ID has exactly one row"
assert_eq "$(prow "$pa" | cut -f3)" "$pa" "the hidden key field stays %N for a pane with an ID (indented row)"
assert_eq "$(prow "$p1" | cut -f3)" "$p1" "the hidden key field stays %N for a pane with an ID (flat row)"
assert_contains "$(shown "$pa")" "$ida $pa multi·sleep" "an indented row shows the ID, then %N, then window·command"
assert_contains "$(shown "$p1")" "$id1 $p1 single·sleep" "a flat row shows the ID, then %N, then window·command"
case "$(shown "$pb")" in
  *"p-"*) assert_eq "has-id" "none" "a pane with no ID shows no ID in its row" ;;
  *) assert_contains "$(shown "$pb")" "$pb " "a pane with no ID shows %N in its row" ;;
esac

# Alignment: the window name starts in the same column on every pane row of a
# window, with an ID or without. Measured as the offset of "multi·" in the
# shown text (the rows of one window share the badge width and the indent).
col() { shown "$1" | awk '{ print index($0, "multi·") }'; }
ca="$(col "$pa")" cb="$(col "$pb")" c0="$(col "$p0")"
[ "$ca" -gt 0 ]; assert_true $? "the indented ID row names its window"
assert_eq "$cb" "$ca" "a no-ID row's window name lines up with an ID row's"
assert_eq "$c0" "$ca" "every pane row of the window lines up"
# The no-ID row is padded with spaces, not given a stray ID-shaped gap
# before %N: its pane column starts where the ID row's does.
pcol() { shown "$1" | awk -v p="$2" '{ print index($0, p) }'; }
assert_eq "$(pcol "$pb" "$pb ")" "$(pcol "$pa" "$ida ")" "a no-ID row's %N starts where an ID row's ID starts"

# A list with no IDs at all is laid out as it always was: %N padded to 6.
T set-option -pu -t "$pa" @roost-id
T set-option -pu -t "$p1" @roost-id
rows="$(NO_COLOR=1 ROOST_SWITCH_SOCK="$ROOST_TEST_SOCK" ROOST_SWITCH_DUMP=1 "$HERE/scripts/roost-switch")"
want="$(printf '%-6s multi·sleep' "$pa")"
assert_contains "$(shown "$pa")" "$want" "with no IDs at all, the pane column is %N padded to 6, as before"
T set-option -p -t "$pa" @roost-id "$ida"
T set-option -p -t "$p1" @roost-id "$id1"
rows="$(NO_COLOR=1 ROOST_SWITCH_SOCK="$ROOST_TEST_SOCK" ROOST_SWITCH_DUMP=1 "$HERE/scripts/roost-switch")"

# Typing part of an ID finds the row. With fzf installed, ask fzf itself in
# the popup's own field mode; without it (CI installs none), the shown text
# is what fzf would match, so check that.
if command -v fzf >/dev/null 2>&1; then
  hit="$(printf '%s\n' "$rows" | fzf --filter 2dw-ggk --with-nth=4.. --delimiter='\t' | cut -f3)"
  assert_eq "$hit" "$p1" "fzf finds the row from part of its ID"
else
  assert_contains "$(shown "$p1")" "2dw-ggk" "the shown text fzf matches holds the ID"
fi

# The status line of `--rows status` is unchanged by the new field.
assert_contains "$(ROOST_SWITCH_SOCK="$ROOST_TEST_SOCK" "$HERE/scripts/roost-switch" --rows status | head -1)" \
  "show: all · all panes" "the sticky header is unchanged"

# --- roost_pane_id_adopt: which panes the creation hooks may stamp ------------
boot="$(T display-message -p '#{start_time}-#{pid}')"
# A pane opened with a command of its own (roost revive's `exec sleep 60`)
# takes its ID from roost itself, so the hook must leave it alone.
pc="$(T new-window -d -P -F '#{pane_id}' 'exec sleep 600')"
roost_pane_id_adopt T "$pc" "$boot"
assert_eq "$(T show-options -pqv -t "$pc" @roost-id)" "" "adopt leaves a pane opened with a command alone"
# A late hook from an earlier server on the same socket names another boot.
pd="$(T new-window -d -P -F '#{pane_id}')"
roost_pane_id_adopt T "$pd" "1-1"
assert_eq "$(T show-options -pqv -t "$pd" @roost-id)" "" "adopt stamps nothing for another boot"
roost_pane_id_adopt T "$pd" "$boot"
got="$(T show-options -pqv -t "$pd" @roost-id)"
roost_pane_id_parse "$got"; assert_eq "$ROOST_PANE_ID" "$got" "adopt stamps a bare pane with a valid ID"
roost_pane_id_adopt T "$pd" "$boot"
assert_eq "$(T show-options -pqv -t "$pd" @roost-id)" "$got" "adopt again keeps the same ID"
# default-command, as tmux prints it back: bare, and in double quotes when it
# holds a space or a quote.
# Each in a window of its own, so the panes never run out of room.
T set-option -g default-command 'exec sleep 600'
pe="$(T new-window -d -P -F '#{pane_id}')"
T display-message -p -t "$pe" '#{pane_start_command}' | grep -q '^"exec sleep 600"$'
assert_true $? "fixture: tmux prints a default-command with a space back in double quotes"
roost_pane_id_adopt T "$pe" "$boot"
[ -n "$(T show-options -pqv -t "$pe" @roost-id)" ]; assert_true $? "adopt stamps a pane running default-command (quoted by tmux)"
# A one-word default-command with no quote is printed back bare. The path is
# the test's own temp home, which holds no space.
bare="$ROOST_TEST_HOME/sleeper"
printf '#!/bin/sh\nexec sleep 600\n' > "$bare"; chmod +x "$bare"
T set-option -g default-command "$bare"
pf="$(T new-window -d -P -F '#{pane_id}')"
assert_eq "$(T display-message -p -t "$pf" '#{pane_start_command}')" "$bare" \
  "fixture: tmux prints a one-word default-command back bare"
roost_pane_id_adopt T "$pf" "$boot"
[ -n "$(T show-options -pqv -t "$pf" @roost-id)" ]; assert_true $? "adopt stamps a pane running default-command (bare)"
T set-option -gu default-command

# A race with roost's own stamping (spawn, split, whoami): the hook's adopt
# and an ensure on one new pane at once keep ONE ID, and the ensure caller
# reads that one, whichever side won. Before the race fix in
# roost_pane_id_ensure, the losing ensure returned 1 with no ID, so `roost
# whoami` in a pane opened by hand could print %N. The adopt side may see the
# ID already stamped and stop, so it reads that ID or nothing.
race_ok=0 race_lost=0
for i in 1 2 3 4 5 6 7 8; do
  pr="$(T new-window -d -P -F '#{pane_id}')"
  d="$(mktemp -d)"
  ( roost_pane_id_adopt T "$pr" "$boot"; printf '%s' "$ROOST_PANE_ID" > "$d/a" ) &
  ( roost_pane_id_ensure T "$pr" "" "$boot"; printf '%s %s' "$?" "$ROOST_PANE_ID" > "$d/b" ) &
  wait
  final="$(T show-options -pqv -t "$pr" @roost-id)"
  a="$(cat "$d/a")" b="$(cat "$d/b")"
  if [ -n "$final" ] && [ "$b" = "0 $final" ] && { [ -z "$a" ] || [ "$a" = "$final" ]; }; then
    race_ok=$((race_ok + 1))
  fi
  [ -z "$a" ] || [ "$a" = "${b#0 }" ] || race_lost=$((race_lost + 1))
  rm -rf "$d"
  T kill-pane -t "$pr"
done
assert_eq "$race_ok" "8" "adopt racing ensure keeps one ID, and ensure reads it (8 of 8)"
assert_eq "$race_lost" "0" "adopt and ensure never read two different IDs"

# The lost race, made certain: this tmux wrapper stamps a winner's ID on the
# pane just before ensure's own conditional stamp runs, which is the moment
# the creation hook can land between ensure's read and its stamp. Fails before
# the race fix (ensure returned 1 and no ID); passes after.
pw="$(T new-window -d -P -F '#{pane_id}' 'exec sleep 600')"
winner="p-38m-3t4-3"
T set-option -pu -t "$pa" @roost-id   # the fixture ID must be free to win
racer() { if [ "$1" = if-shell ]; then T set-option -p -t "$pw" @roost-id "$winner"; fi; T "$@"; }
roost_pane_id_ensure racer "$pw" "" "$boot"; rc=$?
assert_eq "$rc $ROOST_PANE_ID" "0 $winner" "ensure that loses the stamp race reads the winner's ID"
assert_eq "$(T show-options -pqv -t "$pw" @roost-id)" "$winner" "the pane keeps the winner's one ID"
gone="$(T new-window -d -P -F '#{pane_id}')"
T kill-pane -t "$gone"
roost_pane_id_ensure T "$gone" "" "$boot"; rc=$?
assert_eq "$rc ${ROOST_PANE_ID:-none}" "1 none" "ensure on a gone pane still fails with no ID"

# --- the creation hooks, with no roost command run by hand -------------------
# @roost-home makes the hooks run this checkout's bin/roost. ROOST_SHAPE_DIR=
# (tests/lib.sh) turns the save off; the adopt step runs regardless.
T set-option -g @roost-home "$HERE"
wait_id() {
  local _ v
  for _ in $(seq 1 100); do
    v="$(T show-options -pqv -t "$1" @roost-id 2>/dev/null)"
    [ -n "$v" ] && { printf '%s' "$v"; return 0; }
    sleep 0.05
  done
  return 1
}
# A fresh window keeps the splits below from running out of room.
hbase="$(T new-window -d -P -F '#{pane_id}' 'exec sleep 600')"
hs="$(T split-window -d -P -F '#{pane_id}' -t "$hbase")"
hid="$(wait_id "$hs")"
roost_pane_id_parse "$hid"; assert_eq "$ROOST_PANE_ID" "${hid:-<none>}" "a bare split-window gets a valid ID from the after-split-window hook"
hw="$(T new-window -d -P -F '#{pane_id}')"
wid="$(wait_id "$hw")"
roost_pane_id_parse "$wid"; assert_eq "$ROOST_PANE_ID" "${wid:-<none>}" "a bare new-window gets a valid ID from the after-new-window hook"
hn="$(T new-session -d -P -F '#{pane_id}' -s handmade)"
nid="$(wait_id "$hn")"
roost_pane_id_parse "$nid"; assert_eq "$ROOST_PANE_ID" "${nid:-<none>}" "a bare new-session gets a valid ID from the after-new-session hook"
[ "$hid" != "$wid" ] && [ "$wid" != "$nid" ] && [ "$hid" != "$nid" ]; assert_true $? "the three hand-opened panes get three different IDs"
# And the border shows it, with nothing else run.
hnick="$(T show-options -pqv -t "$hs" @roost-nick)"
[ -n "$hnick" ]; assert_true $? "the hook gives the hand-opened pane a friendly name with its ID"
assert_prefix "$(border "$hs")" " $hnick $hs " "the hand-opened pane's border shows its friendly name before %N"
# A pane opened with its own command waits for roost to stamp it. The bare
# split after it is the control: once that one is stamped, the hook for the
# command pane has had the same time.
hc="$(T split-window -d -P -F '#{pane_id}' -t "$hbase" 'exec sleep 600')"
hctl="$(T split-window -d -P -F '#{pane_id}' -t "$hbase")"
[ -n "$(wait_id "$hctl")" ]; assert_true $? "the control split is stamped by its hook"
sleep 0.5
assert_eq "$(T show-options -pqv -t "$hc" @roost-id)" "" "a pane opened with a command is not stamped by the hook"
