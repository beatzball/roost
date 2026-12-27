#!/usr/bin/env bash
# Real TUI, trusted scratch hooks and a loopback Responses API. The only
# commands offered by the fixture write a marker inside the scratch project.
set -eu
root="$(cd "$(dirname "$0")/../.." && pwd)"
D="$(mktemp -d /tmp/cx.XXXX)"
export HOME="$D" CODEX_HOME="$D/cx" ROOST_SOCKET="$D/roost" ROOST_RECORD_DIR="$D/records"
export XDG_CONFIG_HOME="$D/config" XDG_STATE_HOME="$D/state" XDG_DATA_HOME="$D/data"
export COPILOT_HOME="$D/copilot" PI_CODING_AGENT_DIR="$D/pi" CLAUDE_CONFIG_DIR="$D/claude" CLAUDE_SETTINGS="$D/claude/settings.json"
unset TMUX TMUX_PANE ZDOTDIR
T() { tmux -S "$ROOST_SOCKET" "$@"; }
cleanup() {
  T kill-server 2>/dev/null || true
  if [ -n "${api:-}" ]; then
    kill "$api" 2>/dev/null || true
    wait "$api" 2>/dev/null || true
  fi
  rm -rf "$D"
}
trap cleanup EXIT
mkdir "$D/proj" "$CODEX_HOME"
cd "$D"
python3 - <<'PY' &
import http.server
import json
import pathlib


class API(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()

        def send(event, **fields):
            data = json.dumps(dict(type='response.' + event, **fields))
            self.wfile.write(('data: ' + data + '\n\n').encode())

        send('created', response=dict(id='resp_1'))
        if req['input'][-1]['type'] == 'function_call_output':
            item = dict(type='message', role='assistant',
                        content=[dict(type='output_text', text='finished')])
        else:
            args = dict(cmd=pathlib.Path('cmd').read_text().rstrip(),
                        sandbox_permissions='require_escalated', justification=pathlib.Path('reason').read_text().strip())
            if not args['justification']:
                del args['justification']
            item = dict(type='function_call', name='exec_command', call_id='call_1',
                        arguments=json.dumps(args))
        send('output_item.done', item=item)
        send('completed', response=dict(id='resp_1', output=[]))


server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), API)
pathlib.Path('port').write_text(str(server.server_port))
server.serve_forever()
PY
api=$!
for ((i=0;i<100;i++)); do
  [ ! -s port ] || break
  kill -0 "$api"
  sleep .1
done
test -s port
cat > "$CODEX_HOME/config.toml" <<TOML
model = "gpt-5.4"
model_provider = "localtest"
approval_policy = "on-request"
sandbox_mode = "workspace-write"
check_for_update_on_startup = false
[model_providers.localtest]
name = "test"
base_url = "http://127.0.0.1:$(cat port)/v1"
wire_api = "responses"
[projects."$D/proj"]
trust_level = "trusted"
TOML
R="$root/bin/roost"
"$R" hooks codex | sed -n '/^{/,$p' > "$CODEX_HOME/hooks.json"
wait_for() {
  local i=0
  until T capture-pane -pt "$1" | grep -Fq "$2"; do
    i=$((i+1))
    if [ "$i" -gt 150 ]; then T capture-pane -pt "$1"; exit 1; fi
    sleep .1
  done
}
echo 'Run this probe?' > reason
echo 'touch approved' > cmd
env -i HOME="$D" CODEX_HOME="$CODEX_HOME" PATH="$PATH" \
  ROOST_SOCKET="$ROOST_SOCKET" ROOST_RECORD_DIR="$ROOST_RECORD_DIR" \
  tmux -S "$ROOST_SOCKET" -f /dev/null new-session -d -x80 -y24 -c "$D/proj" "exec '$root/shims/codex' probe"
wait_for %0 'Hooks need review'
# The first paint can precede the TUI's input reader.
sleep 1
T send -t %0 2
sleep .3
T send -t %0 Enter
wait_for %0 'Yes, proceed'
echo 'touch denied' > cmd
T new-window -c "$D/proj" "exec '$root/shims/codex' probe"
T resize-window -x200 -y50
wait_for %1 'Yes, proceed'
# Hook admission can still be in flight when the title first appears.
ready() {
  local i
  for ((i=0;i<100;i++)); do
    if "$R" dialog --json "$1" > "$2" 2>err; then return; fi
    sleep .1
  done
  cat err >&2
  cat "$2" >&2
  T capture-pane -pt "$1"
  exit 1
}
ready %0 first
ready %1 second
fp() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["fingerprint"])' "$1"; }
grep -q 'touch approved' first
grep -q 'touch denied' second
"$R" answer --json --expect "$(fp first)" %0 --approve
test -f proj/approved
"$R" dialog --json %1 > still
cmp second still
"$R" answer --json --expect "$(fp second)" %1 --deny
test ! -e proj/denied
test "$(T display -pt %1 '#{@agent_state}')" = idle
# The same invocation must ask again. A standing grant would run it.
wait_for %0 "finished"
echo "touch approved" > cmd
T send -t %0 probe
sleep .3
T send -t %0 Enter
wait_for %0 'Yes, proceed'
ready %0 repeat
test "$(fp repeat)" != "$(fp first)"
test ! -e proj/denied
T send -t %0 Escape
echo "touch denied" > cmd
echo 'PASS: approve once, sibling unchanged, deny interrupts'
# M12. The choice can already be on the grant row. The letter and
# Escape have to work independently of the selected index.
pos() { T display -pt "$1" '#{cursor_x}/#{cursor_y}/#{pane_width}/#{pane_height}/#{cursor_flag}'; }
failures=0
box() {
  local size="$1" shape="$2" key=deny pane loc cursor reason
  local flags=""
  reason="Run this probe?"
  echo "touch $shape" > cmd
  case "$shape" in
    plain) reason="" ;;
    explanation) reason="$(printf 'long reason %.0s' {1..21})" ;;
    long) printf 'echo %0110d\n' 1 > cmd ;;
    prefix) printf 'touch layout-probe && echo %0220d\n' 1 > cmd ;;
    multiline) printf 'echo one\necho two\necho three\n' > cmd ;;
    blank) printf 'echo one\n\necho two\n' > cmd ;;
    heredoc) printf 'cat <<EOF\nline\nEOF\n' > cmd ;;
    touch) echo 'touch layout-probe' > cmd ;;
    selected) echo 'touch moved' > cmd ;;
    slow) echo 'sleep 8' > cmd; key=approve ;;
    bare) flags="-c 'tui.status_line=[]'" ;;
  esac
  printf '%s' "$reason" > reason
  # Hold startup until the opening geometry is set, even on a fast host.
  pane="$(T new-window -P -F '#{pane_id}' -c "$D/proj" "tmux -S '$ROOST_SOCKET' wait-for sized && exec '$root/shims/codex' $flags probe")"
  T resize-window -t "$pane" -x "${size%x*}" -y "${size#*x}"
  T wait-for -S sized
  wait_for "$pane" 'Press enter to confirm'
  if [ "$shape" = selected ]; then
    sleep .4
    T send -t "$pane" Down
    wait_for "$pane" '› 2.'
    if [ "$size" = 80x24 ]; then key=approve; fi
  fi
  cursor="$(pos "$pane")"
  if ! "$R" dialog --json "$pane" > visible 2>err; then
    cat visible err >&2
    T capture-pane -pt "$pane"
    return 1
  fi
  python3 -c 'import json; assert json.load(open("visible"))["tool_input"]["command"] == open("cmd").read().rstrip()' || return 1
  if ! "$R" answer --json --expect "$(fp visible)" "$pane" "--$key" > result; then
    cat result >&2
    T capture-pane -pt "$pane"
    return 1
  fi
  # The placeholder is selected at startup and can vary by TUI version.
  wait_for "$pane" '› '
  loc="$(pos "$pane")"
  test "$cursor" != "$loc" || return 1
  test "${cursor##*/}/${loc##*/}" = 0/1 || return 1
  test -z "$(T capture-pane -pt "$pane" | grep 'Press enter to confirm')" || return 1
  if [ "$shape" = slow ]; then
    grep -q '"confirmed":"screen"' result || return 1
    test "$(T display -pt "$pane" '#{@agent_state}')" = blocked || return 1
  elif [ "$key" = deny ]; then
    test "$(T display -pt "$pane" '#{@agent_state}')" = idle || return 1
  else
    test -f proj/moved || return 1
  fi
  echo "PASS: $size $shape $key $cursor -> $loc"
}
for size in 80x24 100x20 200x50; do
  for shape in plain explanation long prefix multiline blank heredoc touch selected slow bare; do
    if ! box "$size" "$shape"; then
      echo "FAIL: $size $shape"
      failures=$((failures + 1))
    fi
  done
done
test "$failures" = 0 || exit 1

# Both clients inherit the app-server pane in their hooks (#145).
# A real local server exercises that routing even without a managed daemon.
port="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')"
addr="ws://127.0.0.1:$port"
server="$(T new-window -P -F '#{pane_id}' -c "$D/proj" "exec codex app-server --listen $addr")"
wait_for "$server" 'listening on'
echo 'touch shared' > cmd
for client in a b; do
  remote="$(T new-window -P -F '#{pane_id}' -c "$D/proj" "exec codex --remote $addr probe")"
  wait_for "$remote" 'Yes, proceed'
  for target in "$server" "$remote"; do
    test -z "$(T display -pt "$target" '#{@roost-dialog}')"
    if "$R" dialog --json "$target" > unreadable 2>/dev/null; then exit 1; fi
    if "$R" answer --json "$target" --deny > refusal 2>/dev/null; then exit 1; fi
    grep -q '"delivery":"none"' refusal
  done
  T capture-pane -pt "$remote" | grep -q 'Yes, proceed'
done
echo 'PASS: two unshimmed clients of one app-server receive no key'
