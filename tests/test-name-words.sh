#!/usr/bin/env bash
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d /tmp/amx.XXXX)"; sock="$work/roost"
export HOME="$work/home" XDG_CONFIG_HOME="$work/config" XDG_DATA_HOME="$work/data" XDG_STATE_HOME="$work/state"
export COPILOT_HOME="$work/copilot" CODEX_HOME="$work/codex" PI_CODING_AGENT_DIR="$work/pi"
export CLAUDE_SETTINGS="$work/claude/settings.json" CLAUDE_CONFIG_DIR="$work/claude"
export OPENCODE_CONFIG_DIR="$work/opencode" ROOST_SOCKET="$sock" ROOST_NO_SHIM=1
export ROOST_RECORD_DIR="$work/records" ROOST_EVENTS="$work/events"
unset TMUX TMUX_PANE ZDOTDIR
mkdir -p "$HOME"
trap 'rm -rf "$work"' EXIT
unset ROOST_NAME_WORDS
export LC_ALL=C
words="$HERE/scripts/lib/roost-names"

# Keep help extraction separate so empty or reformatted help fails the check.
set -o pipefail
"$HERE/bin/roost" help | grep -oE '^ *roost [a-z-]+' | awk '{print $2}' > "$work/verbs"
assert_true "$?" "read roost verbs from help"
echo p >> "$work/verbs"

for list in adjectives nouns; do
  file="$words/$list"
  if [ ! -f "$file" ]; then
    assert_true 1 "missing $list"
    continue
  fi
  minimum=800
  [ "$list" = adjectives ] || minimum=600
  count="$(wc -l < "$file")"
  [ "$count" -ge "$minimum" ] && [ "$count" -le 65536 ]
  assert_true "$?" "$list has $minimum to 65536 lines"
  tail -c 1 "$file" | grep -q '^$'
  assert_true "$?" "$list ends with a newline"
  sort -c "$file"
  assert_true "$?" "$list is sorted"

  # Index deletions both ways because either length can sort first. Keep
  # the position for substitutions: bear and bare both reduce to bar by
  # deleting different positions, which does not make them a match.
  awk '
    NR == FNR { reserved[$0] = 1; next }
    function report(a, b) {
      if (!reported[a,b]++) print a, b
      bad = 1
    }
    {
      if (length($0) < 3 || length($0) > 10 || $0 !~ /^[a-z]+$/ || $0 in reserved || seen[$0]++) {
        print FILENAME, FNR, "invalid, reserved or duplicate:", $0
        bad = 1
        next
      }
      for (j = 1; j <= longerCount[$0]; j++) report(longer[$0,j], $0)
      for (i = 1; i <= length($0); i++) {
        short = substr($0,1,i-1) substr($0,i+1)
        if (short in seen) report(short, $0)
        longer[short,++longerCount[short]] = $0
        key = i ":" short
        for (j = 1; j <= count[key]; j++) report(matchWord[key,j], $0)
        matchWord[key,++count[key]] = $0
      }
    }
    END { exit bad }
  ' "$work/verbs" "$file"
  assert_true "$?" "$list contains valid, distinct, unreserved words"
done

comm -12 "$words/adjectives" "$words/nouns" > "$work/shared" && [ ! -s "$work/shared" ]
assert_true "$?" "adjectives and nouns are disjoint"
cat "$work/shared"
exit "$ROOST_TESTS_FAIL"
