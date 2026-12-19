#!/usr/bin/env bash
# tests/test-targets.sh — `roost targets` (#378): where the other tabs and panes
# are, for a tool that puts letters on them.
#
# What it prints gets clicked, so the oracle is a click. A real client is
# attached on a nested server, the roost config is loaded, and the mouse is
# pressed at both ends and the middle of every target: tmux has to go to that
# window or pane, by its own map of the bar it drew. The left end of a tab is
# its second cell, because tmux gives the first one to the tab before it (see
# roost_targets_tabs). So the edges are checked a second way: the cells named
# are read off the screen, and have to hold the tab's own label and no more.
# The bar is tried with room for all the tabs and with too many, the current
# one first, in the middle and last.
#
# --neru runs over a made-up list; neru is not needed and never called.
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOST="$HERE/bin/roost"

work="$(mktemp -d /tmp/amx.XXXX)"
work="$(cd -P "$work" && pwd)"
s="$work/roost"
# Cleared before the server starts, for the reason tests/test-do.sh gives.
unset ROOST_SOCKET ROOST_HOME ROOST_TMUX ROOST_WIRING_DIR TMUX TMUX_PANE ROOST_SELF_SOCK
export ROOST_SOCKET="$s" ROOST_EVENTS="" ROOST_TRUST_LOOK=0
T() { tmux -S "$s" "$@"; }
OT() { tmux -S "$ROOST_TEST_OUTER_SOCK" "$@"; }
trap 'roost_test_nested_teardown; tmux -S "$s" kill-server 2>/dev/null; rm -rf "$work"' EXIT
wait_until() { local end=$((SECONDS + $1)); shift; while ! "$@"; do [ "$SECONDS" -lt "$end" ] || return 1; sleep 0.1; done; }

cd "$work" || exit 1
ROOST_HOME="$HERE" tmux -S "$s" -f "$HERE/tmux/roost.conf" new-session -d -s main -n zero -x 160 -y 48 -c "$work" 'ENV= exec /bin/sh'
T set-option -g default-shell /bin/sh
T set-option -g @roost-home "$HERE"
# The right side of the bar counts agents: two, so that it is not empty.
for n in one two; do T new-window -d -n "$n" 'exec sleep 600'; done
T set-option -p -t main:one @agent_state working
T set-option -p -t main:two @agent_state "done"
T new-window -d -n 'a longer name' 'exec sleep 600'
roost_test_nested_client "$s" main
assert_true $? "a client is attached"

tg() { "$ROOST" targets --client "$ROOST_TEST_CLIENT" "$@" 2>"$work/err"; }
here() { T display-message -p -t main: "#{$1}"; }
is_at() { [ "$(here "$1")" = "$2" ]; }
# press COL ROW — the left button, down and up, at a cell counted from 0.
press() { OT send-keys -t outer: -l "$(printf '\033[<0;%d;%dM\033[<0;%d;%dm' $(($1 + 1)) $(($2 + 1)) $(($1 + 1)) $(($2 + 1)))"; }
# goes COL ROW FORMAT ID — a press there ends at ID. The pause comes first: tmux
# reads two presses inside 300 ms as a double click, which is bound to nothing.
# On a slow machine the two can still arrive together, so a press that did not
# go is tried again; a wrong place stays wrong however often it is pressed.
goes() {
  local try
  for try in 1 2 3; do
    sleep 0.35
    press "$1" "$2"
    wait_until 2 is_at "$3" "$4" && return 0
  done
  return 1
}

# drawn — for each tab in $work/out, what the screen shows in its cells and what
# tmux says its label is. A cell is found by width, since a badge can take two.
drawn() {
  local id
  while IFS=$'\t' read -r _ _ _ _ _ id _; do
    printf '%s\t%s\n' "$id" "$(T display-message -p -t "$id" '#{T:window-status-format}')"
  done < "$work/out" > "$work/labels"
  OT capture-pane -p -t outer: > "$work/screen"
  python3 - "$work/out" "$work/labels" "$work/screen" <<'EOF'
import re, sys, unicodedata
rows = [l.rstrip("\n").split("\t", 6) for l in open(sys.argv[1], encoding="utf-8")]
labels = dict(l.rstrip("\n").split("\t", 1) for l in open(sys.argv[2], encoding="utf-8"))
screen = open(sys.argv[3], encoding="utf-8").read().split("\n")
def cells(text):
    out = []
    for c in text:
        if unicodedata.combining(c) or c in "\ufe0f\u200d":
            continue
        out += [c, ""] if unicodedata.east_asian_width(c) in "WF" else [c]
    return out
for col, row, wide, high, kind, ident, title in rows:
    if kind != "tab":
        continue
    col, row, wide = int(col), int(row), int(wide)
    label = cells(re.sub(r"#\[[^]]*\]", "", labels[ident]))
    line = cells(screen[row])
    line += [" "] * (col + wide - len(line))
    seen = line[col:col + wide]
    if wide == len(label):
        ok = seen == label
    else:  # cut: the start of the label, or the end of it
        ok = seen in (label[:wide], label[-wide:])
    if not ok:
        print(f"[{title}: {''.join(seen)!r} is not {''.join(label)!r}]")
EOF
}

# The bar is drawn a moment after a command that changes it.
settled() { [ -z "$(drawn)" ]; }

# every_tab LABEL — read each tab off the screen, then press the two ends and
# the middle of it, from the same current tab each time: the bar moves with it
# when it is cut.
every_tab() {
  local label="$1" from col row w h kind id name at bad="" n=0
  from="$(here window_id)"
  tg > "$work/out"
  assert_eq "$(cat "$work/err")" "" "$label: nothing on stderr"
  wait_until 5 settled
  assert_eq "$(drawn)" "" "$label: the cells of each tab hold its label"
  while IFS=$'\t' read -r col row w h kind id name; do
    [ "$kind" = tab ] || continue
    n=$((n + 1))
    [ "$id" != "$from" ] || bad="$bad [the current tab is listed]"
    for at in $((col + 1)) $((col + w / 2)) $((col + w - 1)); do
      goes "$at" "$row" window_id "$id" || bad="$bad [$name: cell $at is $(here window_name)]"
      T select-window -t "$from"
    done
  done < "$work/out"
  assert_eq "$bad" "" "$label: a press in each of $n tabs goes to it"
  TABS="$n"
}

# --- tabs, all of them in the bar ---------------------------------------------
T select-window -t main:one
counted() { OT capture-pane -p -t outer: | grep -q '1.*main'; }
wait_until 10 counted
every_tab "room for all"
assert_eq "$TABS" 3 "room for all: the three other tabs"
assert_contains "$(cat "$work/out")" "4 a longer name" "the title is the tab's number and name"

T set-option -g status-position bottom
every_tab "bar at the bottom"
assert_eq "$TABS" 3 "bar at the bottom: the three other tabs"
T set-option -gu status-position
T set-option -g status-position top

# --- more tabs than fit -------------------------------------------------------
for n in 5 6 7 8 9 10 11 12 13 14; do T new-window -d -n "window-$n" 'exec sleep 600'; done
for at in 1 2 8 13 14; do
  T select-window -t "main:$at"
  every_tab "too many tabs, at $at"
  assert_true "$([ "$TABS" -gt 3 ] && [ "$TABS" -lt 13 ]; echo $?)" "too many tabs, at $at: some and not all [$TABS]"
done

# A width that cannot be known: no tabs, and the reason.
T select-window -t main:8
T set-option -g status-right '#(echo somebody else)#S '
assert_eq "$(tg | grep -c "$(printf '\ttab\t')")" 0 "another command on the right, and a full bar: no tabs"
assert_contains "$(cat "$work/err")" "cannot know" "and the reason is on stderr"
T set-option -gu status-right
T set-option -g status-justify centre
assert_eq "$(tg | grep -c "$(printf '\ttab\t')")" 0 "a centred bar: no tabs"
assert_contains "$(cat "$work/err")" "status-justify" "and the reason is on stderr"
T set-option -g status-justify left
T set-option -g status off
assert_eq "$(tg)" "" "no bar, one pane: nothing to print"
T set-option -g status on

# --- panes --------------------------------------------------------------------
T select-window -t main:one
T split-window -h -t main:one 'exec sleep 600'
T split-window -v -t main:one 'exec sleep 600'
every_pane() {
  local label="$1" from col row w h kind id name at bad="" n=0
  from="$(here pane_id)"
  tg > "$work/out"
  while IFS=$'\t' read -r col row w _ kind id name; do
    [ "$kind" = pane ] || continue
    n=$((n + 1))
    for at in "$col" $((col + w / 2)) $((col + w - 1)); do
      goes "$at" "$row" pane_id "$id" || bad="$bad [$id: cell $at,$row is $(here pane_id)]"
      T select-pane -t "$from"
    done
  done < "$work/out"
  assert_eq "$n$bad" 2 "$label: the two other panes, and every press goes to its pane"
}
every_pane "bar at the top"
T set-option -g status-position bottom
every_pane "bar at the bottom"
T set-option -g status-position top
T resize-pane -Z -t main:one
assert_eq "$(tg | grep -c "$(printf '\tpane\t')")" 0 "zoomed: the panes behind are not listed"
T resize-pane -Z -t main:one

# --- which client ---------------------------------------------------------------
# The terminal says it has focus, or has not, with these two.
focus() { OT send-keys -t outer: -l "$(printf '\033[%s' "$1")"; }
flag() { T list-clients -F '#{client_flags}' | grep -q focused; }
unflag() { ! flag; }
focus O; wait_until 5 unflag
assert_true $? "the client has lost focus"
out="$("$ROOST" targets 2>"$work/err")"; rc=$?
assert_eq "$rc/$out/$(cat "$work/err")" "1//roost targets: no roost client has focus" "no client with focus: exit 1, and why"
focus I; wait_until 5 flag
assert_eq "$("$ROOST" targets 2>/dev/null)" "$(tg)" "with focus, the client is found without its name"
out="$("$ROOST" targets --client nobody 2>&1)"; rc=$?
assert_eq "$rc/$out" "1/roost targets: no client 'nobody'" "a client that is not there: exit 1"
"$ROOST" targets --what >/dev/null 2>&1; assert_eq "$?" 2 "an unknown flag: exit 2"

# --- the filter -----------------------------------------------------------------
# A terminal at 100,50 with 10 points of padding and, as a Retina screen has it,
# two pixels a point. The cell is what the client itself reports.
px="$(T list-clients -F '#{client_cell_width}')" py="$(T list-clients -F '#{client_cell_height}')"
assert_true "$([ "${px:-0}" -gt 0 ] && [ "${py:-0}" -gt 0 ]; echo $?)" "the client reports its cell [${px}x$py]"
cat > "$work/list" <<EOF
{"hints":[{"label":"A","role":"ax:AXButton","title":"New Tab","x":1,"y":2,"width":3,"height":4,"focused":false},
{"label":"S","role":"ax:AXTextArea","title":"","x":100,"y":50,"width":$((160 * px / 2 + 20)),"height":$((48 * py / 2 + 20)),"focused":true}]}
EOF
tg > "$work/cells"
tg --neru < "$work/list" > "$work/merged"
python3 - "$work/merged" "$work/cells" "$px" "$py" > "$work/verdict" 2>&1 <<'EOF'
import json, sys
hints = json.load(open(sys.argv[1]))["hints"]
cells = [l.rstrip("\n").split("\t") for l in open(sys.argv[2])]
w, h = int(sys.argv[3]) / 2, int(sys.argv[4]) / 2
assert hints[0]["title"] == "New Tab", "the terminal's own button is kept"
assert not [x for x in hints if x["role"] == "ax:AXTextArea"], "the text area is gone"
ours = hints[1:]
assert len(ours) == len(cells) > 3, (len(ours), len(cells))
for got, (col, row, wide, high, kind, ident, title) in zip(ours, cells):
    # To the point: a tab is wide, so a middle that is off still lands in it.
    want = (110 + int(col) * w, 60 + int(row) * h, int(wide) * w, int(high) * h)
    have = (got["x"], got["y"], got["width"], got["height"])
    assert all(abs(a - b) <= 1 for a, b in zip(want, have)), (title, want, have)
    assert got["title"] == f"{kind} {title}" and got["identifier"] == ident
print("ok")
EOF
assert_eq "$(cat "$work/verdict")" ok "--neru: each target is where its cells are, and the rest of the list is kept"

# same LABEL WHY [ARGS...] — $work/in goes through byte for byte, exit 0, and
# stderr says WHY.
same() {
  local label="$1" why="$2" rc=0; shift 2
  "$ROOST" targets --neru "$@" < "$work/in" > "$work/through" 2> "$work/err" || rc=$?
  assert_eq "$rc" 0 "$label: exit 0"
  if cmp -s "$work/in" "$work/through"; then :; else
    python3 -c 'import json,sys; sys.exit(json.load(open(sys.argv[1])) != json.load(open(sys.argv[2])))' "$work/in" "$work/through" 2>/dev/null
  fi
  assert_true $? "$label: the list goes through as it came"
  assert_contains "$(cat "$work/err")" "$why" "$label: stderr says why"
}
c=(--client "$ROOST_TEST_CLIENT")
cp "$work/list" "$work/in"; same "no such client" "no client 'nobody'" --client nobody
focus O; wait_until 5 unflag; same "no focus" "no roost client has focus"; focus I
printf 'not json\n' > "$work/in"; same "not a list" "not neru's list" "${c[@]}"
printf '{"hints":null}\n' > "$work/in"; same "an odd list" "not neru's list" "${c[@]}"
printf '{"hints":[]}\n' > "$work/in"; same "no text area" "0 text areas" "${c[@]}"
sed 's/"focused":true/"focused":false/; s/^{"hints":\[{/{"hints":[{"role":"ax:AXTextArea","x":0,"y":0,"width":9,"height":9},{/' "$work/list" > "$work/in"
same "two areas, no focus" "2 text areas" "${c[@]}"
sed 's/"width":[0-9]*,"height":[0-9]*,"focused":true/"width":90,"height":60,"focused":true/' "$work/list" > "$work/in"
same "an area too small for the client" "how big a cell is" "${c[@]}"
