#!/usr/bin/env bash
# Measure the visible queue on real Claude Code. Like answer-smoke.sh this
# uses only a private tmux server, local settings and a loopback fake API.
# No slash commands. A disposable HOME also owns trust and onboarding.
set -eu
here="$(cd "$(dirname "$0")/../.." && pwd -P)"
scratch="$(mktemp -d /tmp/dlg.XXXXXX)"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/home" "$scratch/work"
export HOME="$scratch/home" CLAUDE_CONFIG_DIR="$scratch/home/.claude" CODEX_HOME="$scratch/codex"
export XDG_CONFIG_HOME="$scratch/config" XDG_STATE_HOME="$scratch/state" XDG_DATA_HOME="$scratch/data"
export ROOST_LIVE_CLAUDE_DIR="$scratch/work" ROOST_RECORD_DIR="$scratch/records" ROOST_EVENTS=""
export CLAUDE_SETTINGS="$scratch/settings.json" ROOST_NO_SHIM=1
unset TMUX TMUX_PANE ROOST_SOCKET ZDOTDIR NO_COLOR CLAUDECODE
unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN
export ANTHROPIC_AUTH_TOKEN=fixture CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
export ANTHROPIC_BASE_URL=http://127.0.0.1:1
mkdir -p "$CLAUDE_CONFIG_DIR"
echo '{"theme":"dark"}' > "$CLAUDE_CONFIG_DIR/settings.json"
unset CLAUDE_CONFIG_DIR
echo '{"hasCompletedOnboarding":true,"theme":"dark"}' > "$HOME/.claude.json"
claude --version
# Run the smoke fixture in a subshell so its EXIT guard runs before ours.
(
  set +e
  set -o pipefail
  . "$here/tests/live/answer-smoke.sh"
  # Claude lists both calls in the transcript. Only the command below
  # the last separator belongs to the prompt, so check the line by itself.
  visible() {
    screen "$PANE" | grep -Eq "^ +mkdir probe-$1 *$"
  }
  verify() {
    local name="$1" first="$2" second="$3" sequence
    start "$name"
    : > "$D/order"
    ask "$PANE" "ROOST-SMOKE-$4-$first"
    wait_screen "$PANE" 'Do you want to' 30 || { dump "$PANE"; die "$name: no dialog"; }
    sleep 3
    grep 'probe-' "$D/order"
    visible "$first" || { dump "$PANE"; die "$name: $first was not first"; }
    echo "$name: visible $first"
    # A negative control before the fix: the newer hook can describe a
    # different command from the one to which tmux would deliver this 1.
    if [ "$4" = TEAM ]; then
      grep -q "PermissionRequest .* probe-$second" "$D/order" || die "$name: no overlap"
      R dialog --json "$PANE" > "$D/doc" 2>/dev/null
      if [ "$?" != 6 ] || [ -s "$D/doc" ]; then
        no "$name: returned a request for a queue"
      else
        ok "$name: queue unknown"
      fi
    else
      grep -q "PermissionRequest .* probe-$second" "$D/order" && die "$name: new overlap"
      R dialog --json "$PANE" | python3 -c 'import json,sys; assert json.load(sys.stdin)["tool_input"]["command"]=="mkdir probe-first"' &&
        ok "serialized calls: first request readable" || no "first request unavailable"
    fi
    X send-keys -t "$PANE" 1
    wait_screen "$PANE" "^ +mkdir probe-$second *$" 20 || { dump "$PANE"; die "$name: missing second prompt"; }
    for i in {1..100}; do
      [ -d "$PROJ/probe-$first" ] && break
      sleep 0.1
    done
    [ -d "$PROJ/probe-$first" ] && [ ! -d "$PROJ/probe-$second" ] || die "$name: wrong key destination"
    echo "$name: after one approval, visible $second"
    sleep 1
    if [ "$4" = TEAM ]; then
      R dialog --json "$PANE" > "$D/doc" 2>/dev/null
      [ "$?" = 6 ] && [ ! -s "$D/doc" ] && ok "$name: no hook for next in queue" ||
        no "$name: queue changed without a new request"
    fi
    if [ "$4" = PAIR ]; then
      R dialog --json "$PANE" | python3 -c 'import json,sys; assert json.load(sys.stdin)["tool_input"]["command"]=="mkdir probe-second"' &&
        ok "serialized calls: second request readable" || no "second request unavailable"
    fi
    X send-keys -t "$PANE" 1
    for i in {1..100}; do
      [ -d "$PROJ/probe-$second" ] && grep -q "PostToolUse .* probe-$second" "$D/order" && break
      sleep 0.1
    done
    grep 'probe-' "$D/order"
    sequence="$(awk '/probe-/ {print $2, $NF}' "$D/order" | tr '\n' ' ')"
    if [ "$4" = TEAM ]; then
      expected="PermissionRequest probe-$first PermissionRequest probe-$second PostToolUse probe-$first PostToolUse probe-$second "
    else
      expected="PermissionRequest probe-$first PostToolUse probe-$first PermissionRequest probe-$second PostToolUse probe-$second "
    fi
    [ "$sequence" = "$expected" ] || die "$name: unexpected hook order"
    X kill-window -t "$PANE"
    rmdir "$PROJ/probe-$first" "$PROJ/probe-$second" || die "missing probe directory"
    ok "$name: permission order and both tool results"
  }
  verify paired first second PAIR
  verify background child main TEAM
  verify foreground main child TEAM
  printf '%d passed, %d failed\n' "$pass" "$fail"
  exit "$fail"
)
