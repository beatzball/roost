#!/usr/bin/env bash
# A held SSE response, two installed TUIs and a private server. Seed the
# prompt hook's options from the real rollout so this also exercises Codex
# without granting trust to a hooks file in the user's profile.
set -eu
root="$(cd "$(dirname "$0")/../.." && pwd)"
. "$root/tests/lib.sh"
claude="$(which -a claude | grep -v '/shims/' | head -1)"
codex="$(which -a codex | grep -v '/shims/' | head -1)"
[ -x "$claude" ] && [ -x "$codex" ] || { echo '  SKIP: install both harnesses'; exit 0; }
work="$(mktemp -d /tmp/ris.XXXXXX)"
work="$(cd "$work" && pwd -P)"
unset TMUX TMUX_PANE ZDOTDIR CLAUDE_SETTINGS
export HOME="$work" XDG_CONFIG_HOME="$work/config" CODEX_HOME="$work/codex" CLAUDE_CONFIG_DIR="$work/.claude"
export COPILOT_HOME="$work/copilot" PI_CODING_AGENT_DIR="$work/pi" ROOST_RECORD_DIR="$work/records"
mkdir -p "$CODEX_HOME" "$CLAUDE_CONFIG_DIR"
roost_test_server
export ROOST_SOCKET="$ROOST_TEST_SOCK"
trap 'roost_test_teardown; kill "$api" 2>/dev/null || true; wait "$api" 2>/dev/null || true; rm -rf "$work"' EXIT
key="sk-ant-api03-$(printf '%083d' 0)"
python3 - "$work" "$key" <<'PY' &
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import json
import sys
import time

home = Path(sys.argv[1])
key = sys.argv[2]
(home / ".claude.json").write_text(json.dumps({
    "hasCompletedOnboarding": True, "theme": "dark", "numStartups": 5,
    "customApiKeyResponses": {"approved": [key, key[-20:]], "rejected": []},
    "projects": {str(home): {"hasTrustDialogAccepted": True, "allowedTools": [],
                             "hasCompletedProjectOnboarding": True}},
}))


class Local(BaseHTTPRequestHandler):
    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()

        def emit(event, **body):
            data = json.dumps(dict(type=event, **body))
            self.wfile.write(("event: %s\ndata: %s\n\n" % (event, data)).encode())

        if "messages" in request:
            emit("message_start", message=dict(id="msg_smoke", type="message", role="assistant",
                 model="claude-haiku-4-5", content=[], stop_reason=None, stop_sequence=None,
                 usage=dict(input_tokens=1, output_tokens=1)))
            emit("content_block_start", index=0, content_block=dict(type="text", text=""))
            emit("content_block_delta", index=0, delta=dict(type="text_delta", text="still here"))
        else:
            emit("response.created", response=dict(id="resp_smoke", status="in_progress"))
            # Hold Codex before the first delta. After a text delta it can
            # hide the live status row entirely, a deliberate screen refusal.
        if request.get("tools") and "ROOST-HOLD" in str(request):
            time.sleep(45)

    def log_message(self, *args):
        pass


server = ThreadingHTTPServer(("127.0.0.1", 0), Local)
(home / "port").write_text(str(server.server_port))
server.serve_forever()
PY
api=$!
for ((i=0;i<100;i++)); do [ ! -s "$work/port" ] || break; sleep .05; done
url="http://127.0.0.1:$(cat "$work/port")"
cat > "$CODEX_HOME/config.toml" <<EOF
model="gpt-5.4"
model_provider="localtest"
check_for_update_on_startup=false
[model_providers.localtest]
name="local"
base_url="$url/v1"
wire_api="responses"
[projects."$work"]
trust_level="trusted"
EOF
. "$root/scripts/lib/roost-identity.sh"
. "$root/scripts/lib/roost-agent-process.sh"
. "$root/scripts/lib/roost-record.sh"
roost_record_root
for h in claude codex; do
  case "$h" in
    claude) cmd="'$claude' --model haiku --setting-sources local"; ready='❯'; dir="$CLAUDE_CONFIG_DIR/projects" ;;
    codex) cmd="'$codex' --no-daemon"; ready='›'; dir="$CODEX_HOME/sessions" ;;
  esac
  p="$(T new-window -dP -F '#{pane_id}' -c "$work" "exec env -i PATH='/opt/homebrew/bin:/usr/bin:/bin' HOME='$work' CODEX_HOME='$CODEX_HOME' TERM=xterm-256color ANTHROPIC_BASE_URL='$url' ANTHROPIC_API_KEY='$key' CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 $cmd")"
  T resize-window -t "$p" -x 120 -y 32
  screen() { T capture-pane -pt "$p"; }
  for ((i=0;i<150;i++)); do screen | grep -q "^$ready" && break; sleep .1; done
  sleep .5
  since="$(date +%s)"
  T send-keys -t "$p" ROOST-HOLD
  sleep .4
  T send-keys -t "$p" Enter
  for ((i=0;i<150;i++)); do screen | grep -q 'esc to interrupt' && break; sleep .1; done
  sleep .6
  tr="$(find "$dir" -type f -name '*.jsonl' | head -1)"
  sid="${tr##*/}"
  sid="${sid%.jsonl}"
  sid="${sid: -36}"
  pid="$(T display -pt "$p" '#{pane_pid}')"
  roost_identity_stamp "$ROOST_TEST_SOCK" "$p" "$sid" "$work" "$h" "$tr"
  T set -p -t "$p" @roost-agent-process "$(roost_agent_process_stamp "$pid" "$h" "$pid")"
  T set -p -t "$p" @agent_state working
  T set -p -t "$p" @agent_since "$since"
  roost_record_pane_dir "$(T display -p '#{start_time}-#{pid}')" "$p"
  roost_record_ensure "$ROOST_RECORD_PANE_DIR" "$ROOST_TEST_SOCK"
  stop() { "$root/bin/roost" interrupt --json --expect-session "$sid" --turn 1 "$p"; }
  # Both TUIs can keep the draft on Escape, but a draft can hide the
  # queue marker. Exercise the refusal and the empty-editor control on the
  # very same held response.
  T send-keys -t "$p" draft-smoke
  sleep .25
  rc=0
  out="$(stop)" || rc=$?
  if [ "$rc" != 3 ] || ! screen | grep -q 'draft-smoke'; then
    echo "  FAIL: $h draft $out"; exit 1
  fi
  echo "  PASS: $h draft refused"
  T send-keys -t "$p" C-u
  sleep .4
  rc=0
  out="$(stop)" || rc=$?
  if [ "$rc" != 0 ]; then echo "  FAIL: $h $out"; screen | tail -9; exit 1; fi
  echo "  PASS: $h $out"
  rc=0
  out="$(stop)" || rc=$?
  [ "$rc" = 3 ] && [[ "$out" = *'"delivery":"none"'* ]] || exit 1
  echo "  PASS: $h repeat refused"
  # Start another real request after a stop. Use the same private metadata
  # to make the TUI, rather than an intervening hook, own this refusal.
  T send-keys -t "$p" ROOST-HOLD-QUEUE
  sleep .4
  T send-keys -t "$p" Enter
  for ((i=0;i<120;i++)); do screen | grep -q 'esc to interrupt' && break; sleep .1; done
  sleep .7
  T send-keys -t "$p" waiting-message
  sleep .4
  case "$h" in
    claude) T send-keys -t "$p" Enter ;;
    codex) T send-keys -t "$p" Tab ;;
  esac
  sleep .5
  rc=0
  out="$(stop)" || rc=$?
  if [ "$rc" != 3 ] || [[ "$out" != *'"reason":"queued"'* ]]; then
    echo "  FAIL: $h queue $out"; screen | tail -13; exit 1
  fi
  echo "  PASS: $h queue refused"
  T kill-window -t "$p"
done
