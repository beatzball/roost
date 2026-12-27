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
unset SMOKE_WIDTH SMOKE_FILE PI_CODING_AGENT_DIR COPILOT_HOME TMUX TMUX_PANE ROOST_SOCKET ZDOTDIR NO_COLOR CLAUDECODE
unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN
export ANTHROPIC_AUTH_TOKEN=fixture CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
export ANTHROPIC_BASE_URL=http://127.0.0.1:1
mkdir -p "$CLAUDE_CONFIG_DIR"
echo '{"theme":"dark"}' > "$CLAUDE_CONFIG_DIR/settings.json"
unset CLAUDE_CONFIG_DIR
echo '{"hasCompletedOnboarding":true,"theme":"dark"}' > "$HOME/.claude.json"
claude --version
if [ "${1:-}" = smoke ]; then
  bash "$here/tests/live/answer-smoke.sh"
  exit $?
fi
# Run the smoke fixture in a subshell so its EXIT guard runs before ours.
(
  set +e
  set -o pipefail
  # M14. bash tests/live/dialog-overlap.sh shapes 80x24 50 CAPTURE_DIR [capture]
  # Repeat with 90 for longer filenames. Capture mode also resizes
  # the two extreme sizes in both directions without answering the box.
  # bash tests/live/dialog-overlap.sh rows 80x24 CAPTURE_DIR
  # M14 whitespace probes. Capture the command the permission hook received
  # too: the TUI can normalise a tool input before requesting permission.
  if [ "${1:-}" = rows ]; then
    [ -d "$3" ] || exit 1
    export SMOKE_WIDTH="${2%x*}"
  fi
  actions="approve deny"
  if [ "${1:-}" = shapes ]; then
    case "$3" in 50|90) ;; *) exit 1 ;; esac
    [ -d "$4" ] || exit 1
    export SMOKE_FILE="$(printf '%0*d.txt' "$(($3-4))" 0)"
  fi
  . "$here/tests/live/answer-smoke.sh"
  # bash tests/live/dialog-overlap.sh matrix 80x24 [repetitions]
  # M13. Resize before the first request. Each trial starts a fresh TUI
  # because a previous grant or denial can affect the next tool call.
  matrix() {
    local size="$1" word action trial fp i tag
    local -a choice
    local words="BASH WRAP LINES EDIT WRITE OVER ASK BORDER"
    local file="${SMOKE_FILE:-answer-smoke-edit.txt}"
    if [ -n "${SMOKE_FILE:-}" ]; then
      words="EDIT WRITE OVER"
      [ "${#file}" = 50 ] && words="BLANK LEAD HEREDOC DESC $words"
    fi
    if [ -n "${SMOKE_WIDTH:-}" ]; then
      words="TABSTART TABMID TRAIL SPACES ENDLF CRLF SOFT RUN URL PATHWORD TABWRAP EMOJI WIDE GAP SINGLE"
    fi
    case "$size" in
      80x24|80x30|100x20|120x32|200x50) ;;
      *) die "expected a measured M13 size" ;;
    esac
    for ((trial=1; trial<=${2:-5}; trial++)); do
      for action in $actions; do
        for word in $words; do
          tag="$size $trial $action $word"
          # Only remove the specific outputs of the previous fixture.
          rm -f "$PROJ/probe-write.txt"
          rmdir "$PROJ/answer-smoke-a1" "$PROJ"/part-??? "$PROJ/apple" "$PROJ/berry" 2>/dev/null || true
          if [ -n "${SMOKE_FILE:-}" ]; then
            rm -f "$PROJ/$file" "$PROJ/fruit"
          fi
          [ -z "${SMOKE_WIDTH:-}" ] || rm -f "$D/command.json"
          start "$word"
          X resize-window -t "$PANE" -x "${size%x*}" -y "${size#*x}"
          if [ "$word" = EDIT ] || [ "$word" = OVER ]; then
            echo alpha > "$PROJ/$file"
            ask "$PANE" "ROOST-SMOKE-READ-r1"
            wait_state "$PANE" "done" 30 || die "$tag: missing Read"
          fi
          : > "$D/api.log"
          ask "$PANE" "ROOST-SMOKE-$word-a1"
          if [ "$word" = CRLF ]; then
            wait_state "$PANE" done 30 || die "$tag: no validation result"
            grep '^RESULT .*InputValidationError' "$D/api.log" > "$3/$size-$word.error" || die "$tag: expected input rejection"
            [ ! -e "$D/command.json" ] || die "$tag: unexpected permission hook"
            X kill-window -t "$PANE"
            continue
          fi
          wait_screen "$PANE" 'Do you want to|enter to select' 30 || { dump "$PANE"; die "$tag: prompt missing"; }
          sleep .5
          if [ -n "${SMOKE_WIDTH:-}" ]; then
            wait_state "$PANE" blocked 10 || die "$tag: missing hook"
            screen "$PANE" > "$3/$size-$word" || die "$tag: capture"
            cp "$D/command.json" "$3/$size-$word.json" || die "$tag: command"
            if R dialog --json "$PANE" | python3 -c '
import json, sys
dialog = json.load(sys.stdin)
assert dialog["complete"] and dialog["tool_input"]["command"] == json.load(open(sys.argv[1]))
' "$D/command.json"; then
              ok "$tag: read"
            else
              no "$tag: read"
            fi
            X kill-window -t "$PANE"
            continue
          fi
          if [ -n "${SMOKE_FILE:-}" ]; then
            screen "$PANE" > "$3/$size-$word-${#file}" || die "$tag: capture"
            if [ "$action" = capture ]; then
              if [ "$size" = 200x50 ] || [ "$size" = 80x24 ]; then
                local target=80x24
                [ "$size" = 80x24 ] && target=200x50
                X resize-window -t "$PANE" -x "${target%x*}" -y "${target#*x}"
                sleep 1
                screen "$PANE" > "$3/$size-$word-${#file}-$target" || die "$tag: resize"
              fi
              X kill-window -t "$PANE"
              continue
            fi
          fi
          fp="$(R dialog --json "$PANE" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["complete"]
print(d["fingerprint"])')" || { no "$tag: read"; dump "$PANE"; X kill-window -t "$PANE"; continue; }
          choice=("--$action")
          case "$action-$word" in approve-ASK|approve-BORDER) choice=(--option 2) ;; esac
          if ! A --expect "$fp" "$PANE" "${choice[@]}" > "$D/out" 2>"$D/error"; then
            no "$tag: answer"
            cat "$D/error"
            dump "$PANE"
          elif [ "$action" = deny ]; then
            ok "$tag"
          else
            for i in {1..200}; do
              grep -q '^RESULT ' "$D/api.log" && break
              sleep .1
            done
            case "$word" in
              ASK|BORDER) grep -q '^RESULT .*Green' "$D/api.log" ;;
              BASH) [ -d "$PROJ/answer-smoke-a1" ] ;;
              WRAP) [ -d "$PROJ/part-029" ] ;;
              LEAD|DESC) [ -d "$PROJ/apple" ] ;;
              HEREDOC) [ "$(cat "$PROJ/fruit")" = "$(printf 'apple\n\nberry')" ] ;;
              BLANK|LINES) [ -d "$PROJ/apple" ] && [ -d "$PROJ/berry" ] ;;
              EDIT) grep -qx beta "$PROJ/$file" ;;
              OVER) grep -qx 'updated text' "$PROJ/$file" ;;
              WRITE) grep -qx 'second line' "$PROJ/${SMOKE_FILE:-probe-write.txt}" ;;
            esac && ok "$tag" || { no "$tag: result"; dump "$PANE"; }
          fi
          X kill-window -t "$PANE"
        done
      done
    done
  }
  if [ "${1:-}" = rows ]; then
    actions=capture
    matrix "$2" 1 "$3"
    printf '%d passed, %d failed\n' "$pass" "$fail"
    exit "$fail"
  fi
  if [ "${1:-}" = shapes ]; then
    pass=0
    fail=0
    [ "${5:-}" = capture ] && actions=capture
    matrix "$2" "${6:-5}" "$4"
    printf '%d passed, %d failed\n' "$pass" "$fail"
    exit "$fail"
  fi
  if [ "${1:-}" = matrix ]; then
    # answer-smoke.sh shares its counters with ok, no and die.
    pass=0
    fail=0
    matrix "$2" "${3:-5}"
    printf '%d passed, %d failed\n' "$pass" "$fail"
    exit "$fail"
  fi
  # Claude lists both calls in the transcript. Only the command below
  # the last separator belongs to the prompt, so check the line by itself.
  visible() {
    screen "$PANE" | grep -Eq "^ +mkdir probe-$1 *$"
  }
  # Exercise both public guards before a local fixture key advances the
  # queue. A child has no key map, even if it owns the last open record.
  check_command() {
    local target="$1" name="$2" command="$3" fp screen_guard rc badge
    screen_guard="$(screen "$target" | grep -E '^ Bash command.*( · from the |[0-9]+ of [0-9]+)' || true)"
    badge="$(X display-message -p -t "$target" '#{@roost-dialog}')"
    if [ -n "$screen_guard" ] || [[ "$(X display-message -p -t "$target" '#{@roost-dialogs}')" = *'|'*'|'* ]]; then
      R dialog --json "$target" > "$D/check" 2>/dev/null
      rc=$?
      if [ "$rc" = 6 ] && grep -Eq '"reason":"(multiple_requests|subagent)"' "$D/check" && ! grep -q tool_input "$D/check"; then
        ok "$name: $command is reserved for local input"
      else
        no "$name: $command needs a machine-readable refusal"
      fi
      A --json --expect "${badge%% *}" "$target" --approve > "$D/check" 2>/dev/null
      if [ "$?" != 0 ] && grep -q '"delivery":"none"' "$D/check" && visible "$command"; then
        ok "$name: public answer sends nothing"
      else
        dump "$target"
        die "$name: unsafe delivery"
      fi
      return
    fi
    fp="$(R dialog --json "$target" 2>/dev/null | python3 -c '
import json, sys
d = json.load(sys.stdin)
if d["complete"] and d["tool_input"]["command"] == "mkdir probe-" + sys.argv[1]:
    print(d["fingerprint"])' "$command" 2>/dev/null)"
    if [ -n "$fp" ]; then ok "$name: visible $command is the request"; else no "$name: cannot identify $command"; fi
  }

  verify() {
    local name="$1" order="$2" mode="$3" word seq i expected
    shift 3
    start "$name"
    : > "$D/order"
    ask "$PANE" "ROOST-SMOKE-$mode-$order"
    for word in "$@"; do
      wait_screen "$PANE" "^ +mkdir probe-$word *$" 25 || { dump "$PANE"; die "$name: missing $word"; }
      # Leave time for both hooks. The measured order below, rather than
      # this delay, decides whether an actual overlap was observed.
      sleep 3
      visible "$word" || { dump "$PANE"; die "$name: prompt changed"; }
      echo "$name: visible $word"
      screen "$PANE" | tail -18 | grep -E 'Bash command|mkdir probe-'
      screen "$PANE" | grep -E '^[[:space:]]*(Do you want to|.*esc to cancel|[[:digit:]]+ of [[:digit:]])' | cut -c1-92
      grep 'probe-' "$D/order"
      check_command "$PANE" "$name" "$word"
      # Never answer an unchecked command. Only these fixture mkdirs exist.
      X send-keys -t "$PANE" 1
      for i in {1..150}; do
        [ -d "$PROJ/probe-$word" ] && grep -q "PostToolUse .* probe-$word" "$D/order" && break
        sleep 0.1
      done
      [ -d "$PROJ/probe-$word" ] || die "$name: wrong key destination"
    done
    seq="$(awk '/probe-/ {print $2, $NF}' "$D/order" | tr '\n' ' ')"
    case "$order" in
      third) expected="PermissionRequest probe-main PermissionRequest probe-child PostToolUse probe-main PermissionRequest probe-third PostToolUse probe-child PostToolUse probe-third " ;;
      main|child) expected="PermissionRequest probe-$1 PermissionRequest probe-$2 PostToolUse probe-$1 PostToolUse probe-$2 " ;;
      *) expected="PermissionRequest probe-first PostToolUse probe-first PermissionRequest probe-second PostToolUse probe-second " ;;
    esac
    [ "$seq" = "$expected" ] || die "$name: unexpected order: $seq"
    X kill-window -t "$PANE"
    for word in "$@"; do rmdir "$PROJ/probe-$word" || die "$name: missing result"; done
    ok "$name: hook order and key destinations"
  }
  # Reproduce M10 on each version, then exercise the public key path.
  boxes() {
    local word expect choice rc i size
    echo "alpha" > "$PROJ/answer-smoke-edit.txt"
    for word in LINES OVER BORDER BASH WRAP LONG EDIT WRITE ASK; do
      start "$word"
      if [ "$word" = EDIT ] || [ "$word" = OVER ]; then
        ask "$PANE" "ROOST-SMOKE-READ-r1"
        wait_state "$PANE" done 30 || die "Edit needs the first read"
      fi
      : > "$D/api.log"
      ask "$PANE" "ROOST-SMOKE-$word-a1"
      wait_screen "$PANE" 'Do you want to|enter to select' 30 || { dump "$PANE"; die "$word: prompt missing"; }
      sleep 1
      case "$word" in
        OVER|LINES|BORDER)
          for size in 80x24 200x50; do
            X resize-window -t "$PANE" -x "${size%x*}" -y "${size#*x}"
            sleep 1
            R dialog --json "$PANE" > "$D/doc" 2>/dev/null
            if python3 - "$D/doc" "$word" "$(cd -P "$PROJ" && pwd)" <<'BOX'
import json, sys
inp = json.load(open(sys.argv[1]))["tool_input"]
if sys.argv[2] == "LINES":
    assert inp["command"] == "mkdir apple\nmkdir berry"
elif sys.argv[2] == "OVER":
    assert inp["file_path"] == sys.argv[3] + "/answer-smoke-edit.txt" and inp["content"] == "updated text\n"
else:
    q, = inp["questions"]
    assert q["question"] == "Which color do you want to use as the default for all of the reports generated by this project?"
    assert [o["label"] for o in q["options"]] == ["Red", "Green", "Blue"]
BOX
            then ok "$word at $size"; else no "$word at $size"; dump "$PANE"; fi
          done
          X kill-window -t "$PANE"
          continue ;;
      esac
      if [ "$word" = LONG ]; then
        X resize-window -t "$PANE" -x 75 -y 18
        sleep 1
        R dialog --json "$PANE" > "$D/doc" 2>/dev/null
        [ "$?" = 6 ] && [ ! -s "$D/doc" ] && ok "clipped box unknown" || no "clipped request exposed"
        X resize-window -t "$PANE" -x 200 -y 50
        sleep 1
      fi
      X resize-window -t "$PANE" -x 200 -y 50
      sleep 0.5
      R dialog --json "$PANE" > "$D/doc" 2>"$D/reason"
      expect="$(python3 - "$D/doc" "$word" "$(cd -P "$PROJ" && pwd)" <<'BOX'
import json, sys
d = json.load(open(sys.argv[1]))
word, project = sys.argv[2:]
inp = d["tool_input"]
if word == "BASH":
    assert inp["command"] == "mkdir answer-smoke-a1"
elif word in ("WRAP", "LONG"):
    assert inp["command"] == "mkdir " + " ".join("part-%03d" % i for i in range(30 if word=="WRAP" else 320))
elif word in ("EDIT", "WRITE"):
    assert inp["file_path"] == project + ("/answer-smoke-edit.txt" if word=="EDIT" else "/probe-write.txt")
else:
    q, = inp["questions"]
    assert q["question"] == "Which color do you want?" and [o["label"] for o in q["options"]] == ["Red","Green","Blue"]
assert d["complete"]
print(d["fingerprint"])
BOX
)" || { no "$word: dialog unavailable"; dump "$PANE"; X kill-window -t "$PANE"; continue; }
      ok "$word: public request"
      choice=(--approve)
      [ "$word" != ASK ] || choice=(--option 2)
      A --expect "$expect" "$PANE" "${choice[@]}" >/dev/null 2>"$D/error"
      rc=$?
      [ "$rc" = 0 ] && ok "$word: answer accepted" || { no "$word: answer $rc"; dump "$PANE"; }
      # Edit has a completed Read in its history. Require the current
      # tool result, not the preceding turn's "SMOKE DONE" on screen.
      for i in {1..200}; do
        grep -q '^RESULT ' "$D/api.log" && break
        sleep 0.1
      done
      grep -q '^RESULT ' "$D/api.log" && ok "$word: tool result" || { no "$word: no result"; dump "$PANE"; }
      if [ "$word" = ASK ]; then
        grep '^RESULT ' "$D/api.log" | grep -q Green && ok 'Claude returned option 2' || no 'missing option 2'
      fi
      X kill-window -t "$PANE"
    done
  }
  slow_approval() {
    local badge id rc j
    start delayed
    : > "$D/order"
    ask "$PANE" "ROOST-SMOKE-SLOW-one"
    wait_screen "$PANE" '^ +sleep 12 && mkdir slow-finished *$' 25 || die "missing slow approval"
    sleep 1
    badge="$(X display-message -p -t "$PANE" '#{@roost-dialog}')"
    id="${badge%% *}"
    A --json --expect "$id" "$PANE" --approve >"$D/result" 2>"$D/reason"
    rc=$?
    screen "$PANE" | tail -9
    grep -q '"confirmed":"screen"' "$D/result" || cat "$D/reason"
    if [ "$rc" = 0 ] && grep -q '"confirmed":"screen"' "$D/result" &&
       [ -z "$(X display-message -p -t "$PANE" '#{@roost-dialogs}')" ] &&
       [ -z "$(find "$ROOST_RECORD_DIR" -name "dialog.$id" -print -quit)" ] &&
       ! grep -q PostToolUse "$D/order" && [ ! -e "$PROJ/slow-finished" ]; then
      ok "slow approval retired before the command finished"
    else
      no "slow approval exit $rc while the command is running"
    fi
    for i in {1..180}; do
      [ -d "$PROJ/slow-finished" ] && break
      sleep 0.1
    done
    [ -d "$PROJ/slow-finished" ] && ok "slow tool completed" || no "missing slow directory"
    X kill-window -t "$PANE"
    rmdir "$PROJ/slow-finished"
  }

  # No tool result follows a local Escape here. Only the event trace,
  # rather than the API delay, establishes that the stop happened first.
  stopped_child() {
    local name=stopped badge id i
    start "$name"
    : > "$D/order"
    ask "$PANE" "ROOST-SMOKE-TEAM-stop"
    wait_screen "$PANE" "^ +mkdir probe-child *$" 25 || die "missing child"
    sleep 1
    visible child || die "child moved"
    badge="$(X display-message -p -t "$PANE" '#{@roost-dialog}')"
    id="${badge%% *}"
    X send-keys -t "$PANE" Escape
    wait_screen "$PANE" "^ +mkdir probe-main *$" 30 || { dump "$PANE"; die "missing next main"; }
    for i in {1..100}; do
      grep -q 'SubagentStop' "$D/order" && break
      sleep 0.1
    done
    grep -q SubagentStop "$D/order" && ok "real child emitted SubagentStop" || no "missing child stop"
    grep -E 'PermissionRequest|SubagentStop' "$D/order"
    awk '/PermissionRequest child/{a=NR} /SubagentStop child/{b=NR} /PermissionRequest main/{c=NR}
         END { exit !(a && a < b && b < c) }' "$D/order" || die "the child must stop before the main request"
    sleep 1
    if X display-message -p -t "$PANE" '#{@roost-dialogs}' | grep -q "$id" ||
       [ -n "$(find "$ROOST_RECORD_DIR" -name "dialog.$id" -print -quit)" ]; then
      no "stopped child is still open"
    else
      ok "stopped child retired its record and private file"
    fi
    check_command "$PANE" "$name" main
    badge="$(X display-message -p -t "$PANE" '#{@roost-dialog}')"
    if visible main && A --json --expect "${badge%% *}" "$PANE" --approve >"$D/result" 2>"$D/error"; then
      for i in {1..100}; do
        [ -d "$PROJ/probe-main" ] && break
        sleep 0.1
      done
      if rmdir "$PROJ/probe-main"; then ok "main took its own public approval after the child stopped"; else no "missing main result"; fi
    else
      no "a stopped child blocked the public approval"
    fi
    [ ! -d "$PROJ/probe-child" ] && ok "denied child ran nothing" || no "child ran"
    X kill-window -t "$PANE"
  }
  slow_approval
  stopped_child
  boxes
  verify triple third TEAM main child third
  verify paired first PAIR first second
  verify background child TEAM child main
  verify foreground main TEAM main child
  verify serialized serial TEAM first second
  printf '%d passed, %d failed\n' "$pass" "$fail"
  exit "$fail"
)
