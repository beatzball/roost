#!/usr/bin/env bash
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOST="$HERE/bin/roost"

work="$(mktemp -d /tmp/amx.XXXX)"; sock="$work/roost"
trap 'tmux -S "$work/roost" kill-server 2>/dev/null; rm -rf "$work"' EXIT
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

in_pane() {
  local p="$1"
  shift
  env TMUX="$sock,$(T display -p '#{pid}'),0" TMUX_PANE="$p" "$@"
}

# One possible name makes both the name and the fallback deterministic.
export ROOST_SWITCH_SOCK="$sock" ROOST_NAME_WORDS="$work/words"
mkdir -p "$ROOST_NAME_WORDS"
echo brave > "$ROOST_NAME_WORDS/adjectives"
echo otter > "$ROOST_NAME_WORDS/nouns"
T -f /dev/null new-session -d -s main 'exec sleep 600' || exit 1

# Compare the parsed value and the position of the key, even for JSON null.
check_nick() {
  python3 -c '
import json, sys
doc = json.load(sys.stdin)
if "panes" in doc:
    doc = next(p for p in doc["panes"] if p["id"] == sys.argv[1])
else:
    assert doc["pane"] == sys.argv[1]
assert list(doc)[-1] == "nick" and doc["nick"] == (sys.argv[2] or None)
' "$1" "$2"
  assert_true $? "$3"
}

for name in first second; do
  spawn="$(R spawn --json "$name" 'sleep 600' 2>"$work/err")"
  pane="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["pane"])' <<< "$spawn")" || exit 1
  id="$(id_of "$pane")"
  nick="$(T show -pqv -t "$pane" @roost-nick)"
  if [ "$name" = first ]; then
    assert_eq "$nick" brave-otter "first pane gets the only name"
    assert_contains "$("$HERE/scripts/roost-switch" --rows)" "$nick $id $pane" "switcher shows both addresses before the pane number"
    note="$(in_pane "$pane" "$HERE/scripts/roost-session-context" </dev/null)"
    assert_contains "$note" "This pane is $nick ($id, $pane)" "session note identifies the named pane"
    assert_contains "$note" "roost send $nick " "session note uses the name for replies"
  else
    assert_eq "$nick" "" "second pane has no free name"
    note="$(in_pane "$pane" "$HERE/scripts/roost-session-context" </dev/null)"
    assert_contains "$note" "This pane is $id ($pane)" "unnamed session keeps the stable address"
    assert_contains "$note" "roost send $id " "unnamed session uses the stable ID for replies"
  fi
  check_nick "$pane" "$nick" "$name spawn JSON ends with the pane name or null" <<< "$spawn"
  assert_eq "$(in_pane "$pane" "$ROOST" whoami)" "$id" "$name plain whoami keeps the stable ID"
  assert_eq "$(in_pane "$pane" "$ROOST" whoami --nick)" "${nick:-$id}" "$name whoami --nick gives a usable address"
  check_nick "$pane" "$nick" "$name whoami JSON ends with the pane name or null" <<< "$(in_pane "$pane" "$ROOST" whoami --json)"
done

status="$(R status 2>"$work/status.err")"
json="$(R status --json 2>"$work/json.err")"
while IFS='|' read -r pane id nick; do
  assert_contains "$status" "$id ${nick:--}  $pane" "status shows the name or dash beside $id"
  check_nick "$pane" "$nick" "status JSON ends with the name or null for $pane" <<< "$json"
done < <(T list-panes -a -F '#{pane_id}|#{@roost-id}|#{@roost-nick}')
[ "$ROOST_TESTS_FAIL" -eq 0 ]
