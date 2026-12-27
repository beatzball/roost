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
        claude = "messages" in request
        history = request.get("messages", request.get("input", []))
        prompts = re.findall(r"ROOST-HOLD-([a-zA-Z0-9-]+)", str(history))
        test = prompts[-1] if prompts and request.get("tools") else "ready"
        row = test.split("-")[0]
        if (home / "manual.pending").exists() and len(history) > 1:
            (home / "summary.waiting").touch()
            for _ in range(200):
                if (home / "summary.release").exists():
                    break
                time.sleep(.1)
            test = row = "ready"
        # A large synthetic usage report after the first tool forces automatic
        # compaction. Let the summary finish, then hold the model continuation.
        if (home / "auto.pending").exists():
            if "resume-held-request" not in str(history) or not request.get("tools"):
                test = row = "ready"
            else:
                test = (home / "auto.pending").read_text()
                row = "continuation"
        # Hold B before the failure or tool request until the caller has
        # obtained its ID through the same read-only interface as a board.
        if row in ("error", "dialog"):
            (home / (test + ".waiting")).touch()
            for _ in range(200):
                if (home / (test + ".continue")).exists():
                    break
                time.sleep(.1)
            else:
                return
        if row == "error":
            self.send_response(400)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(b'{"type":"error","error":{"type":"invalid_request_error","message":"fixture rejection"}}')
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()

        def emit(event, **body):
            data = json.dumps(dict(type=event, **body))
            self.wfile.write(("event: %s\ndata: %s\n\n" % (event, data)).encode())

        def mark(phase):
            (home / (test + "." + phase)).touch()

        if claude:
            emit("message_start", message=dict(id="msg_" + str(time.time_ns()), type="message", role="assistant",
                 model="claude-haiku-4-5", content=[], stop_reason=None, stop_sequence=None,
                 usage=dict(input_tokens=999000 if row == "automatic" else 1, output_tokens=1)))
        else:
            emit("response.created", response=dict(id="resp_smoke", status="in_progress"))
        first = not any("tool_result" in str(item) or "function_call_output" in str(item) for item in history)
        if first and row in ("automatic","dialog","shell","parallel","between","after","background","edit","task"):
            for i in range(2 if row == "parallel" else 1):
                key = "call_" + str(i)
                cmd = "sleep 20" if row in ("shell","parallel","background") else "sleep 0.1"
                if row == "automatic":
                    cmd = "sleep 5"
                if row == "dialog":
                    cmd = "printf approved > /tmp/roost-approval-" + home.name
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
                usage = dict(output_tokens=1)
                if row == "automatic":
                    usage["input_tokens"] = 999000
                    (home / "auto.pending").write_text(test)
                emit("message_delta",delta=dict(stop_reason="tool_use",stop_sequence=None),usage=usage)
                emit("message_stop")
            else:
                emit("response.completed",response=dict(id="resp_smoke",status="completed",output=[]))
            mark("tool")
            return
        if row not in ("thinking","between","cancel"):
            if claude:
                emit("content_block_start", index=0, content_block=dict(type="text", text=""))
                text = "resume-held-request" if (home / "auto.pending").exists() and row == "ready" else "still here"
                emit("content_block_delta", index=0, delta=dict(type="text_delta", text=text))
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
  T show-options -p -t "$p" | grep -E "^@(agent_state|roost-(dialog|ended|background|blocked|stop|interrupt))" || true
  screen | tail -18
  exit 1
}
start() {
  local i
  local launch="exec env -i PATH='/opt/homebrew/bin:/usr/bin:/bin' HOME='$work' ROOST_RECORD_DIR='$ROOST_RECORD_DIR' ROOST_SOCKET='$ROOST_SOCKET' TMUX='$ROOST_TEST_SOCKDIR/roost,0,0' TMUX_PANE=\"\$TMUX_PANE\" CODEX_HOME='$CODEX_HOME' TERM=xterm-256color ANTHROPIC_BASE_URL='$url' ANTHROPIC_API_KEY='$key' CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 $cmd"
  if [ "$row" = restore ]; then
    if [ -z "$p" ]; then
      p="$(T new-session -ds replay -P -F '#{pane_id}' -c "$work" "$launch")"
    else
      T respawn-pane -k -t "$p" -c "$work" "$launch"
    fi
  else
    p="$(T new-window -dP -F '#{pane_id}' -c "$work" "$launch")"
  fi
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
  local text="ROOST-HOLD-$test"
  case "$row" in
    title) text="$text please review the tests and explain what each result tells us about a long running command in this project" ;;
    skill) text="/fixture $text" ;;
    link) text="$text describe https://example.org" ;;
  esac
  T send-keys -lt "$p" "$text"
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
check() {
  "$root/bin/roost" interrupt --json --check "$p"
}
current() {
  local observation
  observation="$(check)" || fail "check $observation"
  prompt="$(printf '%s' "$observation" | python3 -c '
import json,sys
d=json.load(sys.stdin)
assert d["ready"] and d["session"] == sys.argv[1] and d["prompt"]
print(d["prompt"])' "$sid")" || fail "no running ID: $observation"
}
stop() { "$root/bin/roost" interrupt --json --expect-session "$sid" --expect-prompt "$prompt" "${stable:-$p}"; }
rejected() {
  local report code=0
  [[ "$(check)" = *'"ready":false'* ]] || fail "check enabled $1"
  report="$(stop)" || code=$?
  [ "$code" = 3 ] && [[ "$report" = *'"delivery":"none"'* ]] || fail "$1 $report"
  echo "  PASS: $test $1 refused $report"
}
run() {
  local h="$1" width="$2" height="$3" mode="$4" theme="$5" row="$6" cmd ready p="" sid tr rc out i
  local test="$row-$h-$mode-$width-$theme" stage=answer prompt stable=""
  case "$row" in shell|parallel|automatic) stage=tool ;; esac
  case "$h" in
    claude)
      cmd="'$claude' --model haiku --permission-mode $mode --setting-sources local --settings '$work/settings.json'"
      if [ "$row" = skill ]; then
        mkdir -p "$work/.claude/skills/fixture"
        printf '%s\n' --- 'name: fixture' 'description: A held model call' --- 'Evaluate this fixture: $ARGUMENTS' > "$work/.claude/skills/fixture/SKILL.md"
        cmd="${cmd/--setting-sources local/--setting-sources user,project,local}"
      fi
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
  if [[ "$row" = shared || "$row" = cancel || "$row" = finished || "$row" = resume ||
        "$row" = compact || "$row" = stale || "$row" = dialog || "$row" = error ]]; then
    local next="$test"
    test="warm-$test"
    submit
    touch "$work/$test.release"
    for ((i=0;i<180;i++)); do [ "$(opt agent_state)" != "done" ] || break; sleep .1; done
    [ "$(opt roost-reply-turn)" = 1 ] || fail "no warmup reply"
    sleep .8
    test="$next"
    if [ "$row" = resume ]; then
      T kill-window -t "$p"
      case "$h" in
        claude) cmd="$cmd --resume '$sid'" ;;
        codex) cmd="$cmd resume '$sid'" ;;
      esac
      start
      submit
      [ "$(opt roost-session)" = "$sid" ] || fail "resume changed session"
    elif [ "$row" = compact ]; then
      T send-keys -lt "$p" /compact
      sleep .5
      T send-keys -t "$p" Enter
      sleep 3
      submit
    else
      rc=0
      out="$("$root/bin/roost" send --json --expect-session "$sid" "$p" "ROOST-HOLD-$test")" || rc=$?
      [ "$rc" = 0 ] && [[ "$out" = *'"turn":2'* ]] || fail "guarded send $out"
      if [ "$row" = error ] || [ "$row" = dialog ]; then
        for ((i=0;i<100;i++)); do [ ! -f "$work/$test.waiting" ] || break; sleep .1; done
        [ -f "$work/$test.waiting" ] || fail "API never received B"
        sleep .5
        current
        touch "$work/$test.continue"
        local state=blocked
        if [ "$row" = error ]; then state=error; fi
        for ((i=0;i<180;i++)); do [ "$(opt agent_state)" != "$state" ] || break; sleep .1; done
        [ "$(opt agent_state)" = "$state" ] || fail "no $state badge"
        [[ "$(check)" = *'"ready":false'* ]] || fail "check admitted $state"
        if [ "$row" = dialog ]; then T send-keys -t "$p" Escape; sleep 1; fi
        test="next-$test"
        submit
      else
        for ((i=0;i<100;i++)); do [ ! -f "$work/$test.answer" ] || break; sleep .1; done
        [ -f "$work/$test.answer" ] || fail "send did not start the second turn"
        sleep .5
      fi
    fi
  else
    submit
  fi
  case "$row" in
    error|dialog)
      rc=0
      out="$(stop)" || rc=$?
      [ "$rc" = 3 ] && [[ "$out" = *'"delivery":"none"'* ]] || fail "stale $out"
      echo "  PASS: $test old ID refused $out" ;;
  esac
  if [ "$row" = automatic ]; then
    current
    # The request can reach the API before Claude flushes the boundary.
    for ((i=0;i<160;i++)); do
      [ -f "$work/$test.answer" ] && grep -q '"isCompactSummary":true' "$tr" && break
      sleep .1
    done
    [ -f "$work/$test.answer" ] || fail "no continuation after summary"
    [ -f "$work/auto.pending" ] && grep -q '"compact_boundary"' "$tr" || fail "no automatic boundary"
    grep -q '"isCompactSummary":true' "$tr" || fail "no summary"
    python3 - "$tr" "$prompt" <<'PY' || fail "automatic compact changed the ID"
import json,sys
summary = [r for r in map(json.loads, open(sys.argv[1])) if r.get("isCompactSummary")]
assert summary[-1].get("promptId") == sys.argv[2]
PY
    rejected automatic-continuation
    rm -f "$work/auto.pending"
    T kill-window -t "$p"
    return
  fi
  current
  case "$row" in
    shared)
      # One file, two live clients, and a different held request in each.
      local a="$p" saved="$test" session="$sid" peer
      cmd="$cmd --resume '$sid'"
      start
      test="peer-$test"
      submit
      [ "$sid" = "$session" ] || fail "resume changed the session"
      peer="$p"
      for p in "$a" "$peer"; do
        [[ "$(check)" = *'"reason":"shared_session"'* ]] || fail "check accepted competing writer"
        rc=0
        out="$(stop)" || rc=$?
        [ "$rc" = 3 ] && [[ "$out" = *'"reason":"shared_session"'* ]] || fail "shared $out"
        screen | grep -qi 'esc to interrupt' || fail "request was disturbed"
      done
      echo "  PASS: $saved both live writers refused"
      T kill-window -t "$peer"
      T kill-window -t "$a"
      return ;;
    cancel|finished)
      T send-keys -t "$p" Escape
      sleep 1
      T send-keys -t "$p" C-u
      sleep .5
      rejected idle
      if [ "$row" = cancel ]; then
        T send-keys -lt "$p" '!sleep 6 && touch local-completed'
        sleep .35
        T send-keys -t "$p" Enter
        sleep 1
        screen | grep -q 'Running…' || fail "no local command"
        rejected running-shell
        for ((i=0;i<80;i++)); do [ ! -e "$work/local-completed" ] || break; sleep .1; done
        [ -e "$work/local-completed" ] || fail "shell lost its completion"
        rejected finished-shell
      fi
      touch "$work/manual.pending"
      rm -f "$work/summary.release" "$work/summary.waiting"
      T send-keys -lt "$p" /compact
      sleep .4
      T send-keys -t "$p" Enter
      for ((i=0;i<120;i++)); do [ ! -f "$work/summary.waiting" ] || break; sleep .1; done
      [ -f "$work/summary.waiting" ] || fail "summary did not start"
      rejected compacting
      touch "$work/summary.release"
      for ((i=0;i<180;i++)); do
        grep -q '"compact_boundary"' "$tr" && screen | grep -qi 'Compacted' && break
        sleep .1
      done
      [ "$i" -lt 180 ] || fail "compaction never finished"
      sleep .5
      rm -f "$work/manual.pending"
      rejected compacted
      T kill-window -t "$p"
      return ;;
    restore)
      local saved="$work/$h.shape" prior="$sid" old="$prompt"
      . "$root/scripts/lib/roost-pane-id.sh"
      roost_pane_id_ensure T "$p" || fail "cannot assign pane ID"
      "$root/bin/roost" save --to "$saved" >/dev/null
      stable="$(opt roost-id)"
      [ -n "$stable" ] || fail "no stable ID"
      rc=0
      out="$(stop)" || rc=$?
      [ "$rc" = 0 ] || fail "first stop $out"
      T kill-session -t '=replay'
      "$root/bin/roost" restore --from "$saved" --only replay --no-resume >/dev/null
      p="$(T display-message -pt '=replay:' '#{pane_id}')"
      [ "$(opt roost-id)" = "$stable" ] || fail "pane ID changed"
      case "$h" in
        claude) cmd="$cmd --resume '$sid'" ;;
        codex) cmd="$cmd resume '$sid'" ;;
      esac
      start
      test="new-$test"
      submit
      [ "$sid" = "$prior" ] || fail "native session changed"
      rc=0
      out="$(stop)" || rc=$?
      [ "$rc" = 3 ] && [[ "$out" = *'"delivery":"none"'* ]] || fail "replay $out"
      current
      [ "$prompt" != "$old" ] || fail "restore reused ID"
      echo "  PASS: $test restored pane refused previous ID" ;;
    stream)
      T send-keys -lt "$p" draft-key
      sleep .3
      rc=0
      out="$(stop)" || rc=$?
      [[ "$(check)" = *'"ready":false'* ]] || fail "check admitted draft"
      if [ "$rc" != 3 ] || ! screen | grep -q 'draft-key'; then fail "draft $out"; fi
      echo "  PASS: $test draft refused"
      T send-keys -t "$p" C-u
      sleep .4 ;;
    steer)
      local original="$prompt"
      T send-keys -lt "$p" "ROOST-HOLD-next-$test"
      sleep .4
      T send-keys -t "$p" Enter
      sleep 1
      # Claude queues Enter. Release the held response so its successor
      # gets a prompt ID. Codex applies Enter to the ongoing work.
      if [ "$h" = claude ]; then touch "$work/$test.release"; fi
      for ((i=0;i<150;i++)); do [ ! -f "$work/next-$test.answer" ] || break; sleep .1; done
      [ -f "$work/next-$test.answer" ] || fail "steering never reached the API"
      sleep .6
      local native
      native="$(python3 - "$tr" "$h" <<'PY'
import json,sys
for line in open(sys.argv[1]):
    r=json.loads(line)
    if sys.argv[2]=="claude" and r.get("type")=="user" and not r.get("isMeta"):
        prompt=r.get("promptId")
    elif r.get("type")=="event_msg" and r["payload"]["type"]=="task_started":
        prompt=r["payload"]["turn_id"]
print(prompt)
PY
)"
      if [ "$original" = "$native" ]; then
        current
        [ "$original" = "$prompt" ] || fail "check changed a continuing ID"
        echo "  PASS: $test steering kept the same ID"
      else
        rc=0
        out="$(stop)" || rc=$?
        [ "$rc" = 3 ] && [[ "$out" = *'"delivery":"none"'* ]] || fail "old steering ID $out"
        echo "  PASS: $test steering changed ID and refused the old ID"
        # Claude may publish the previous Stop after the queue starts.
        # Its done badge must still veto an Escape into that editor.
        if [ "$(opt agent_state)" != working ]; then
          touch "$work/next-$test.release"
          T kill-window -t "$p"
          return
        fi
        current
        [ "$prompt" = "$native" ] || fail "new work did not continue"
      fi ;;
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
        [[ "$(check)" = *'"ready":false'* ]] || fail "check admitted queue"
        if [ "$rc" != 3 ] || [[ "$out" != *'"reason":"queued"'* ]]; then fail "queue $out"; fi
        echo "  PASS: $test queue refused"
        touch "$work/$old.release"
      else
        T send-keys -t "$p" Enter
      fi
      for ((i=0;i<120;i++)); do [ ! -f "$work/$test.answer" ] || break; sleep .1; done
      sleep .6
      [ -f "$work/$test.answer" ] || fail "next response never started"
      rc=0
      out="$(stop)" || rc=$?
      [ "$rc" = 3 ] && [[ "$out" = *'"delivery":"none"'* ]] || fail "stale $out"
      local old_prompt="$prompt"
      if [ "$row" = queued ] && [ "$(opt agent_state)" != working ]; then
        touch "$work/$test.release"
        echo "  PASS: $test previous Stop left a resting badge, old ID refused"
        T kill-window -t "$p"
        return
      fi
      current
      [ "$prompt" != "$old_prompt" ] || fail "successor reused native ID"
      echo "  PASS: $test stale ID refused $out"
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
  [[ "$(check)" = *'"ready":false'* ]] || fail "check enabled the same Escape twice"
  echo "  PASS: $test repeat refused"
  T kill-window -t "$p"
}
# The card can arrive at any of these phases. Deliberately vary the mode
# while holding the same response, then the terminal geometry and theme.
for h in ${HARNESS_LIST:-claude codex}; do
  case "$h" in
    claude) primary=default; alternate=light; dark=dark; modes="plan auto acceptEdits dontAsk bypassPermissions"; extras=task ;;
    codex) primary=never; alternate=github; dark=dracula; modes=on-request; extras="bare barestream title link" ;;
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
    if [ "$h" = claude ]; then
      run "$h" 120 32 "$primary" "$dark" skill
      run "$h" 120 32 "$primary" "$dark" automatic
      run "$h" 120 32 "$primary" "$dark" shared
      run "$h" 120 32 "$primary" "$dark" cancel
      run "$h" 120 32 "$primary" "$dark" finished
      run "$h" 120 32 "$primary" "$dark" dialog
      run "$h" 120 32 "$primary" "$dark" error
    fi
    run "$h" 120 32 "$primary" "$dark" restore
    run "$h" 120 32 "$primary" "$dark" resume
    run "$h" 120 32 "$primary" "$dark" compact
    run "$h" 120 32 "$primary" "$dark" steer
    # These panes use main's hooks from their first prompt. Capture the
    # original ID before manual Escape and first try the action on C.
    run "$h" 120 32 "$primary" "$dark" stale
    run "$h" 120 32 "$primary" "$dark" queued
  fi
done
