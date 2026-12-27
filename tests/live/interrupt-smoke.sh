#!/usr/bin/env bash
# Two installed clients, real hooks, private homes and a held loopback API.
# A different pane and session per sample so even a lost stop cannot prime
# the next one. Trust only this checkout's hook registration in these homes.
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
# Hooks require a /roost socket, even when running on a throwaway server.
ln -s "$ROOST_TEST_SOCK" "$ROOST_TEST_SOCKDIR/roost"
export ROOST_SOCKET="$ROOST_TEST_SOCK"
trap 'roost_test_teardown; kill "$api" 2>/dev/null || true; wait "$api" 2>/dev/null || true; rm -rf "$work"' EXIT
key="sk-ant-api03-$(printf '%083d' 0)"
python3 - "$work" "$key" <<'PY' &
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import json
import sys
import time
import re

home = Path(sys.argv[1])
key = sys.argv[2]
(home / ".claude.json").write_text(json.dumps({
    "skipDangerousModePermissionPrompt": True, "hasCompletedOnboarding": True, "theme": "dark", "numStartups": 5,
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

        claude = "messages" in request
        history = request.get("messages", request.get("input", []))
        prompts = re.findall(r"ROOST-HOLD-([a-zA-Z0-9-]+)", str(history))
        test = prompts[-1] if prompts and request.get("tools") else "ready"
        row = test.split("-")[0]
        def mark(phase):
            (home / (test + "." + phase)).touch()

        if claude:
            emit("message_start", message=dict(id="msg_" + str(time.time_ns()), type="message", role="assistant",
                 model="claude-haiku-4-5", content=[], stop_reason=None, stop_sequence=None,
                 usage=dict(input_tokens=1, output_tokens=1)))
        else:
            emit("response.created", response=dict(id="resp_smoke", status="in_progress"))
        first = not any("tool_result" in str(item) or "function_call_output" in str(item) for item in history)
        if first and row in ("shell","parallel","between","after","background","edit","task"):
            for i in range(2 if row == "parallel" else 1):
                key = "call_" + str(i)
                cmd = "sleep 20" if row in ("shell","parallel","background") else "sleep 0.1"
                if row == "edit":
                    cmd = "echo fixture > smoke-edit"
                if claude:
                    name, inputs = "Bash", dict(command=cmd, run_in_background=row=="background")
                    if row == "task":
                        name, inputs = "TaskCreate", dict(subject="Local check",description="Test the list")
                    if row == "edit":
                        name, inputs = "Write", dict(file_path=str(home / "smoke-edit"),content="fixture")
                    emit("content_block_start",index=i,content_block=dict(type="tool_use",id=key,name=name,input={}))
                    emit("content_block_delta",index=i,delta=dict(type="input_json_delta",partial_json=json.dumps(inputs)))
                    emit("content_block_stop",index=i)
                else:
                    emit("response.output_item.done",item=dict(type="function_call",name="exec_command",
                         call_id=key,arguments=json.dumps(dict(cmd=cmd,yield_time_ms=100 if row=="background" else 30000))))
            if claude:
                emit("message_delta",delta=dict(stop_reason="tool_use",stop_sequence=None),usage=dict(output_tokens=1))
                emit("message_stop")
            else:
                emit("response.completed",response=dict(id="resp_smoke",status="completed",output=[]))
            mark("tool")
            return
        if row not in ("thinking","between"):
            if claude:
                emit("content_block_start", index=0, content_block=dict(type="text", text=""))
                emit("content_block_delta", index=0, delta=dict(type="text_delta", text="still here"))
            else:
                emit("response.output_item.added",output_index=0,
                     item=dict(type="message",role="assistant",id="msg_1",content=[]))
                emit("response.content_part.added",output_index=0,item_id="msg_1",content_index=0,
                     part=dict(type="output_text",text="",annotations=[]))
                emit("response.output_text.delta",output_index=0,item_id="msg_1",content_index=0,
                     delta="still here")
        if test != "ready":
            mark("answer")
            for _ in range(900):
                if (home / (test + ".release")).exists():
                    break
                time.sleep(.1)
            else:
                return
        if claude:
            emit("content_block_stop", index=0)
            emit("message_delta",delta=dict(stop_reason="end_turn",stop_sequence=None),usage=dict(output_tokens=2))
            emit("message_stop")
        else:
            emit("response.output_item.done",item=dict(type="message",role="assistant",id="msg_final",
                 content=[dict(type="output_text",text="still here")]))
            emit("response.completed",response=dict(id="resp_final",status="completed",output=[]))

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
"$root/bin/roost" hooks claude | sed -n '/^{/,$p' > "$work/settings.json"
"$root/bin/roost" hooks codex | sed -n '/^{/,$p' > "$CODEX_HOME/hooks.json"
python3 - "$work/settings.json" <<'PY'
import json, sys
path = sys.argv[1]
d = json.load(open(path))
d["permissions"] = {"allow": ["Bash(sleep:*)", "Write", "TaskCreate"]}
json.dump(d, open(path, "w"))
PY
screen() { T capture-pane -pt "$p"; }
opt() { T show-options -pqv -t "$p" "@$1"; }
fail() {
  echo "  FAIL: $test $*"
  screen | tail -18
  exit 1
}
start() {
  local i
  p="$(T new-window -dP -F '#{pane_id}' -c "$work" "exec env -i PATH='/opt/homebrew/bin:/usr/bin:/bin' HOME='$work' ROOST_RECORD_DIR='$ROOST_RECORD_DIR' ROOST_SOCKET='$ROOST_SOCKET' TMUX='$ROOST_TEST_SOCKDIR/roost,0,0' TMUX_PANE=\"\$TMUX_PANE\" CODEX_HOME='$CODEX_HOME' TERM=xterm-256color ANTHROPIC_BASE_URL='$url' ANTHROPIC_API_KEY='$key' CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 $cmd")"
  T resize-window -t "$p" -x "$width" -y "$height"
  if [ "$h" = codex ] && [ ! -e "$work/reviewed" ]; then sleep 2; fi
  for ((i=0;i<160;i++)); do
    if [ "$h" = codex ]; then
      if screen | grep -q 'Trust all and continue'; then
        T send-keys -t "$p" 2
        sleep 1
        if screen | grep -q "Trust all and continue"; then T send-keys -t "$p" Enter; fi
      elif screen | grep -q 't trust'; then
        T send-keys -t "$p" t
      elif screen | grep -q 'space/enter toggle'; then
        T send-keys -t "$p" Escape
      elif screen | grep -q 'Hooks need review'; then
        T send-keys -t "$p" 2
        sleep .4
        if screen | grep -q 'Hooks need review'; then T send-keys -t "$p" Enter; fi
      elif screen | grep -q 'hook.*review'; then
        T send-keys -t "$p" Enter
      elif screen | grep -q "^$ready [[:alpha:]]" && ! screen | grep -q "Trust  *\|hooks\.json\|hooks to review"; then
        break
      else
        sleep .1
        continue
      fi
      sleep .4
      continue
    fi
    if screen | grep -qiE 'accept.*(risk|responsib)'; then
      T send-keys -t "$p" Down Enter
      sleep .6
      continue
    fi
    screen | grep -q "^$ready" && break
    sleep .1
  done
  [ "$i" -lt 160 ] || fail "no composer"
  sleep .4
  if [ "$h" = codex ]; then touch "$work/reviewed"; fi
}
submit() {
  T send-keys -lt "$p" "ROOST-HOLD-$test"
  sleep .25
  T send-keys -t "$p" Enter
  for ((i=0;i<150;i++)); do
    [ -f "$work/$test.$stage" ] && [ -n "$(opt roost-session)" ] && break
    sleep .1
  done
  [ "$i" -lt 150 ] || fail "no held $stage or hook identity"
  sleep .7
  sid="$(opt roost-session)"
  tr="$(opt roost-transcript-path)"
  [ -f "$tr" ] && [ "$(opt agent_state)" = working ] || fail "missing rollout or badge"
}
stop() { "$root/bin/roost" interrupt --json --expect-session "$sid" --turn "${turn:-1}" "$p"; }
run() {
  local h="$1" width="$2" height="$3" mode="$4" theme="$5" row="$6" cmd ready p sid tr rc out i
  local test="$row-$h-$mode-$width-$theme" stage=answer turn=1
  case "$row" in shell|parallel) stage=tool ;; esac
  case "$h" in
    claude)
      cmd="'$claude' --model haiku --permission-mode $mode --setting-sources local --settings '$work/settings.json'"
      ready='❯'
      python3 - "$work/.claude.json" "$theme" <<'PY'
import json,sys
path=sys.argv[1]
d=json.load(open(path))
d["theme"]=sys.argv[2]
json.dump(d,open(path,"w"))
PY
      ;;
    codex)
      cmd="'$codex' --no-daemon -a $mode -c 'tui.theme=\"$theme\"'"
      if [[ "$row" = bare || "$row" = barestream ]]; then cmd="$cmd -c 'tui.status_line=[]'"; fi
      ready='›' ;;
  esac
  start
  if [ "$row" = resume ] || [ "$row" = compact ] || [ "$row" = stale ]; then
    local next="$test"
    test="warm-$test"
    submit
    touch "$work/$test.release"
    for ((i=0;i<180;i++)); do [ "$(opt agent_state)" != "done" ] || break; sleep .1; done
    [ "$(opt roost-reply-turn)" = 1 ] || fail "no warmup reply"
    sleep .8
    test="$next"
    turn=2
    if [ "$row" = resume ]; then
      T kill-window -t "$p"
      case "$h" in
        claude) cmd="$cmd --resume '$sid'" ;;
        codex) cmd="$cmd resume '$sid'" ;;
      esac
      start
      turn=1
      submit
      [ "$(opt roost-session)" = "$sid" ] || fail "resume changed session"
    elif [ "$row" = compact ]; then
      T send-keys -lt "$p" /compact
      sleep .5
      T send-keys -t "$p" Enter
      sleep 3
      turn=$(($(opt roost-reply-turn)+1))
      submit
    else
      rc=0
      out="$("$root/bin/roost" send --json --expect-session "$sid" "$p" "ROOST-HOLD-$test")" || rc=$?
      [ "$rc" = 0 ] && [[ "$out" = *'"turn":2'* ]] || fail "guarded send $out"
      for ((i=0;i<100;i++)); do [ ! -f "$work/$test.answer" ] || break; sleep .1; done
      [ -f "$work/$test.answer" ] || fail "send did not start the second turn"
      sleep .5
    fi
  else
    submit
  fi
  case "$row" in
    stream)
      T send-keys -lt "$p" draft-key
      sleep .3
      rc=0
      out="$(stop)" || rc=$?
      if [ "$rc" != 3 ] || ! screen | grep -q 'draft-key'; then fail "draft $out"; fi
      echo "  PASS: $test draft refused"
      T send-keys -t "$p" C-u
      sleep .4 ;;
    stale|queued)
      if [ "$row" = stale ]; then
        T send-keys -t "$p" Escape
        sleep 1
      fi

      local old="$test"
      test="new-$test"
      T send-keys -lt "$p" "ROOST-HOLD-$test"
      sleep .35
      if [ "$row" = queued ]; then
        case "$h" in claude) T send-keys -t "$p" Enter ;; codex) T send-keys -t "$p" Tab ;; esac
        sleep .7
        rc=0
        out="$(stop)" || rc=$?
        if [ "$rc" != 3 ] || [[ "$out" != *'"reason":"queued"'* ]]; then fail "queue $out"; fi
        echo "  PASS: $test queue refused"
        touch "$work/$old.release"
      else
        T send-keys -t "$p" Enter
      fi
      for ((i=0;i<120;i++)); do [ ! -f "$work/$test.answer" ] || break; sleep .1; done
      sleep .6
      if [ "$h" = claude ]; then
        [ "$(opt roost-turn-uncertain)" = 1 ] || fail "repeat submit was not recorded"
      else
        [ -z "$(opt roost-turn-uncertain)" ] || fail "healthy Codex submission lost its number"
      fi
      [ -f "$work/$test.answer" ] || fail "next response never began"
      rc=0
      out="$(stop)" || rc=$?
      [ "$rc" = 3 ] && [[ "$out" = *'"delivery":"none"'* ]] || fail "stale $out"
      echo "  PASS: $test stale number refused $out"
      if [ "$h" = claude ]; then
        touch "$work/$test.release"
        for ((i=0;i<150;i++)); do [ "$(opt agent_state)" != "done" ] || break; sleep .1; done
        sleep .5
        test="reset-$test"
        turn=$(($(opt roost-reply-turn)+1))
        submit
        [ -z "$(opt roost-turn-uncertain)" ] || fail "new turn did not clear the mark"
      else
        turn=$((turn+1))
      fi
      ;;
  esac
  rc=0
  out="$(stop)" || rc=$?
  # Claude's hook can go silent before a first delta. Only those
  # deliberately pre-text rows may lack a receipt.
  if [ "$rc" = 4 ] && [ "$h" = claude ] && [[ "$row" = thinking || "$row" = between ]]; then
    [[ "$out" = *'"reason":"unproved"'* ]] || fail "$out"
  elif [ "$rc" != 0 ] || [[ "$out" != *'"reason":"stopped"'* ]]; then
    fail "$out"
  fi
  echo "  PASS: $test $out"
  rc=0
  out="$(stop)" || rc=$?
  [ "$rc" = 3 ] && [[ "$out" = *'"delivery":"none"'* ]] || fail "repeat $out"
  echo "  PASS: $test repeat refused"
  T kill-window -t "$p"
}
# The card can arrive at any of these phases. Deliberately vary the mode
# while holding the same response, then the terminal geometry and theme.
for h in ${HARNESS_LIST:-claude codex}; do
  case "$h" in
    claude) primary=default; alternate=light; dark=dark; modes="plan auto acceptEdits dontAsk bypassPermissions"; extras=task ;;
    codex) primary=never; alternate=github; dark=dracula; modes=on-request; extras="bare barestream" ;;
  esac
  for dimensions in ${SIZES:-80x24 120x32 200x50}; do
    width="${dimensions%x*}" height="${dimensions#*x}"
    for row in ${CASES:-thinking stream shell parallel between after edit background $extras}; do
      run "$h" "$width" "$height" "$primary" "$dark" "$row"
    done
    if [ -z "${CASES:-}" ]; then
      for row in thinking stream; do
        run "$h" "$width" "$height" "$primary" "$alternate" "$row"
        for mode in ${MODES:-$modes}; do
          run "$h" "$width" "$height" "$mode" "$dark" "$row"
        done
      done
    fi
  done
  if [ -z "${CASES:-}" ]; then
    run "$h" 120 32 "$primary" "$dark" resume
    run "$h" 120 32 "$primary" "$dark" compact
    run "$h" 120 32 "$primary" "$dark" stale
    run "$h" 120 32 "$primary" "$dark" queued
  fi
done
