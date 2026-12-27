# shellcheck shell=bash
# One attempt per running turn. Keep the receipt on the pane even when the
# client loses tmux's answer or the harness never flushes its transcript.
. "$ROOST_HOME/scripts/lib/roost-adapters.sh"
. "$ROOST_HOME/scripts/lib/roost-resume.sh"
. "$ROOST_HOME/scripts/lib/roost-pending.sh"
. "$ROOST_HOME/scripts/lib/roost-panelock.sh"
. "$ROOST_HOME/scripts/lib/roost-send-guard.sh"

interrupt_result() {
  if [ "$inspect" = 1 ] && [ "$json" = 1 ]; then
    local ready=false
    if [ "$1" = 0 ]; then ready=true; fi
    printf '{"schema":1,"command":"interrupt","ready":%s,"reason":"%s","session":%s,"prompt":%s}\n' \
      "$ready" "$3" "$session_json" "$prompt_json" || exit 5
    # A negative readiness observation is still a successful query.
    if [ "$1" = 3 ]; then exit 0; fi
  elif [ "$json" = 1 ]; then
    printf '{"schema":1,"command":"interrupt","delivery":"%s","reason":"%s"}\n' "$2" "$3" || exit 5
  elif [ "$1" = 0 ]; then
    echo "Stopped prompt $prompt"
  else
    echo "roost interrupt: $3 (delivery $2)" >&2
  fi
  exit "$1"
}

roost_interrupt() {
  # roost_send_expect_pin reads expect_turn from its caller. Its resting-turn
  # check is only for send, so give it an empty value here.
  # shellcheck disable=SC2034
  local expect_turn=""
  local json=0 inspect=0 expect_session="" prompt="" raw="" pane sock guard_token
  local session_json=null prompt_json=null action
  local harness path key proof guard opt rc=0 claim result badge
  local reader="$ROOST_HOME/scripts/lib/roost-interrupt.py"
  for opt in "$@"; do [ "$opt" != --json ] || json=1; done
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --json) ;;
      --check) [ "$inspect" = 0 ] || interrupt_result 1 none usage
        inspect=1 ;;
      --expect-session) [ -z "$expect_session" ] && [ -n "${2:-}" ] || interrupt_result 1 none usage
        expect_session="$2"; shift ;;
      --expect-prompt) [ -z "$prompt" ] && [ -n "${2:-}" ] || interrupt_result 1 none usage
        prompt="$2"; shift ;;
      -*) interrupt_result 1 none usage ;;
      *) [ -z "$raw" ] || interrupt_result 1 none usage
        raw="$1" ;;
    esac
    shift
  done
  [ -n "$raw" ] || interrupt_result 1 none usage
  if [ "$inspect" = 1 ]; then
    [ "$json" = 1 ] && [ -z "$expect_session$prompt" ] || interrupt_result 1 none usage
  else
    [[ "$prompt" =~ ^[a-zA-Z0-9_-]{1,100}$ ]] && [ -n "$expect_session" ] || interrupt_result 1 none usage
  fi
  resolve_was interrupt "$raw" && roost_target_check interrupt "$RW_TARGET" || interrupt_result 2 none target
  pane="$(roost_target_lookup "$RW_TARGET" '#{pane_id}')" || interrupt_result 2 none target
  [[ "$pane" =~ ^%[0-9]+$ ]] || interrupt_result 2 none target
  sock="$(t display-message -p -t "$pane" '#{socket_path}')" || interrupt_result 2 none target
  roost_panelock_take "$sock" "$pane" 0 || interrupt_result 3 none busy
  trap 'roost_panelock_drop' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  if [ "$inspect" = 1 ]; then
    expect_session="$(t show-options -pqv -t "$pane" @roost-session)" || interrupt_result 3 none session
  fi
  roost_send_expect_pin "$pane" || interrupt_result 3 none session
  roost_send_guard_args "$guard_token" "$pane" "$expect_session" || interrupt_result 3 none agent
  # The validated guard token restricts the session to JSON-safe characters.
  session_json="\"$expect_session\""
  harness="$GUARD_HARNESS"
  case "$harness" in claude|codex) ;; *) interrupt_result 3 none unsupported ;; esac
  # Resumed clients can append to one native log. Even a verified
  # foreground process cannot tell which pane admitted its last prompt.
  # The session and harness are validated by the process guard above.
  # Scan this server again in the same command queue as Escape, including
  # panes in other sessions. Reject an empty scan or a missing target too.
  local owner unique
  owner="#{==:#{@roost-harness}/#{@roost-session},$harness/$expect_session}"
  owner="#{&&:#{==:#{pane_dead},0},$owner}"
  # display-message treats a literal %N as a time escape. Compare the
  # validated numeric suffix in both formats so they evaluate identically.
  unique="#{S:#{W:#{P:#{?#{m/r:^.${pane#%}$,#{pane_id}},a,#{?$owner,x,}}}}}"
  unique="#{m/r:^a+$,$unique}"
  case "$(t display-message -pt "$pane" "$unique")" in
    1) ;;
    0) interrupt_result 3 none shared_session ;;
    *) interrupt_result 3 none changed ;;
  esac
  # A dialog resume can change the badge clock while the same prompt
  # runs. Only the native transcript can distinguish it from a successor.
  badge="$(t show-options -pqv -t "$pane" @agent_since)" || interrupt_result 3 none badge
  [[ "$badge" =~ ^[0-9]+$ ]] || interrupt_result 3 none badge
  guard="#{==:#{@agent_state}/#{@agent_since},working/$badge}"
  guard="#{&&:$guard,$unique}"
  for opt in roost-ended roost-ended-turn roost-dialog roost-dialogs roost-dialog-admissions roost-dialog-writer roost-background roost-blocked-on roost-stop-swallowed; do
    guard="#{&&:$guard,#{==:#{@$opt},}}"
  done
  path="$(t show-options -pqv -t "$pane" @roost-transcript-path)" || interrupt_result 3 none transcript
  [[ "$path" =~ ^/[a-zA-Z0-9_./:+-]+$ ]] || interrupt_result 3 none transcript
  guard="#{&&:$guard,#{==:#{@roost-transcript-path},$path}}"
  local check arg
  local -a read_turn
  read_turn=(python3 -B "$reader")
  # A refusal here is definite. Do not take another sample if the cursor
  # moves, even when the pane still says working.
  proof="$("${read_turn[@]}" screen "$harness" "$expect_session" "$path" "$_SOCKET_FLAG" "$SOCKET" "$pane")" || interrupt_result 3 none screen
  [ "$proof" != queued ] || interrupt_result 3 none queued
  [[ "$proof" =~ ^[0-9]+/[0-9]+/[0-9]+/[0-9]+$ ]] || interrupt_result 3 none screen
  key="$("${read_turn[@]}" start "$harness" "$expect_session" "$path")" || interrupt_result 3 none transcript
  [ -n "$key" ] || interrupt_result 3 none inactive
  claim="$expect_session/$key"
  if [ "$inspect" = 1 ]; then
    # Empty action runs the same server checks without writing a receipt.
    action=""
  else
    [ "$prompt" = "$key" ] || interrupt_result 3 none prompt
    action="set-option -p -t $pane @roost-interrupt $claim ; send-keys -t $pane Escape"
  fi
  guard="#{&&:$guard,#{!=:#{@roost-interrupt},$claim}}"
  # Quote the checkout and transcript for the server shell. The shared
  # guard doubles hashes before tmux expands the probe as a format.
  check=""
  for arg in "$(command -v python3)" -B "$reader" check "$harness" "$expect_session" "$path" "$key"; do
    check="$check $(roost_shell_quote "$arg")"
  done
  roost_send_guard_action "$guard_token" "$pane" \
    "$action" \
    "$RW_STABLE_ID" "$RW_STABLE_BOOT" "$expect_session" "" 0 "$proof" "$guard" "$check" || rc=$?
  if [ "$rc" = 7 ] || [ "$rc" = 12 ]; then
    if [ "$(t display-message -pt "$pane" "$unique")" = 0 ]; then
      interrupt_result 3 none shared_session
    fi
    interrupt_result 3 none changed
  fi
  if [ "$inspect" = 1 ]; then
    [ "$rc" = 0 ] || interrupt_result 3 none changed
    prompt_json="\"$key\""
    interrupt_result 0 none ready
  fi
  case "$rc" in
    0) ;;
    8) interrupt_result 4 sent agent_changed ;;
    *) interrupt_result 5 maybe lost_ack ;;
  esac
  # Send's second process check is about the recipient, not completion.
  # A terminal event for a successor must never prove the claimed turn.
  result="$("${read_turn[@]}" prove "$harness" "$expect_session" "$path" "$key")" || interrupt_result 4 sent unproved
  case "$result" in
    stopped) interrupt_result 0 sent stopped ;;
    turn_changed) interrupt_result 4 sent turn_changed ;;
    *) interrupt_result 4 sent unproved ;;
  esac
}
