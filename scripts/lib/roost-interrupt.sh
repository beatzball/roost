# shellcheck shell=bash
# One attempt per running turn. Keep the receipt on the pane even when the
# client loses tmux's answer or the harness never flushes its transcript.
. "$ROOST_HOME/scripts/lib/roost-adapters.sh"
. "$ROOST_HOME/scripts/lib/roost-resume.sh"
. "$ROOST_HOME/scripts/lib/roost-pending.sh"
. "$ROOST_HOME/scripts/lib/roost-panelock.sh"
. "$ROOST_HOME/scripts/lib/roost-send-guard.sh"

interrupt_result() {
  if [ "$json" = 1 ]; then
    printf '{"schema":1,"command":"interrupt","delivery":"%s","reason":"%s"}\n' "$2" "$3" || exit 5
  elif [ "$1" = 0 ]; then
    echo "Stopped turn $turn"
  else
    echo "roost interrupt: $3 (delivery $2)" >&2
  fi
  exit "$1"
}

interrupt_number() {
  record_for "$pane" "$pane" && [ "$RF_STATE" = 0 ] || return 1
  # Identity publishes the schema before the first reply. An unreadable
  # directory, unlike a missing one, cannot establish a high-water mark.
  if [ -e "$RF_DIR/replies" ] || [ -L "$RF_DIR/replies" ]; then
    [ -d "$RF_DIR/replies" ] && [ -r "$RF_DIR/replies" ] && [ -x "$RF_DIR/replies" ] || return 1
  fi
  roost_record_scan "$RF_DIR/replies"
  [ "$((ROOST_RECORD_MAX + 1))" = "$turn" ]
}

roost_interrupt() {
  # roost_send_expect_pin reads expect_turn from its caller. Its resting-turn
  # check is only for send, so give it an empty value here.
  # shellcheck disable=SC2034
  local expect_turn=""
  local json=0 expect_session="" turn="" raw="" pane sock guard_token
  local since harness path key proof guard opt rc=0 claim result before
  local reader="$ROOST_HOME/scripts/lib/roost-interrupt.py"
  for opt in "$@"; do [ "$opt" != --json ] || json=1; done
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --json) ;;
      --expect-session) [ -z "$expect_session" ] && [ -n "${2:-}" ] || interrupt_result 1 none usage
        expect_session="$2"; shift ;;
      --turn) [ -z "$turn" ] && [ -n "${2:-}" ] || interrupt_result 1 none usage
        turn="$2"; shift ;;
      -*) interrupt_result 1 none usage ;;
      *) [ -z "$raw" ] || interrupt_result 1 none usage
        raw="$1" ;;
    esac
    shift
  done
  [[ "$turn" =~ ^[1-9][0-9]{0,14}$ ]] && [ -n "$expect_session" ] && [ -n "$raw" ] || interrupt_result 1 none usage
  resolve_was interrupt "$raw" && roost_target_check interrupt "$RW_TARGET" || interrupt_result 2 none target
  pane="$(roost_target_lookup "$RW_TARGET" '#{pane_id}')" || interrupt_result 2 none target
  [[ "$pane" =~ ^%[0-9]+$ ]] || interrupt_result 2 none target
  sock="$(t display-message -p -t "$pane" '#{socket_path}')" || interrupt_result 2 none target
  roost_panelock_take "$sock" "$pane" 0 || interrupt_result 3 none busy
  trap 'roost_panelock_drop' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  roost_send_expect_pin "$pane" || interrupt_result 3 none session
  roost_send_guard_args "$guard_token" "$pane" "$expect_session" || interrupt_result 3 none agent
  harness="$GUARD_HARNESS"
  case "$harness" in claude|codex) ;; *) interrupt_result 3 none unsupported ;; esac
  # A dialog resume gets a new badge timestamp but the original user
  # message still identifies the foreground turn. Pre-upgrade panes know
  # only the badge timestamp. Pin both values through the server decision.
  local stamps badge
  stamps="$(t display-message -pt "$pane" '#{@agent_since}/#{@roost-prompt-since}')" || interrupt_result 3 none stamp
  [[ "$stamps" =~ ^[0-9]+/[0-9]*$ ]] || interrupt_result 3 none stamp
  badge="${stamps%/*}"
  since="${stamps#*/}"
  [ -n "$since" ] || since="$badge"
  # The badge can stay working through a dialog admission, an idle
  # background hold or a second prompt. Require an uninterrupted run of
  # the same turn stamp and refuse all open or in-flight requests.
  # Do not accept "done" followed by "working" as one long turn. The
  # event writer snapshots the reply number before every prompt, including
  # one that began within the same badge second as its predecessor.
  claim="$expect_session/$turn"
  # The shared session guard checks synchronize-panes in the server's
  # action queue, after the probe, even for an explicit pane ID.
  guard="#{==:#{@agent_state}/#{@agent_since}/#{@roost-prompt-since},working/$stamps}"
  for opt in roost-turn-uncertain roost-ended roost-ended-turn roost-dialog roost-dialogs roost-dialog-admissions roost-dialog-writer roost-ask roost-background roost-blocked-on roost-stop-swallowed; do
    guard="#{&&:$guard,#{==:#{@$opt},}}"
  done
  guard="#{&&:$guard,#{!=:#{@roost-interrupt},$claim}}"
  interrupt_number || interrupt_result 3 none turn
  path="$(t show-options -pqv -t "$pane" @roost-transcript-path)" || interrupt_result 3 none transcript
  [[ "$path" =~ ^/[a-zA-Z0-9_./:+-]+$ ]] || interrupt_result 3 none transcript
  guard="#{&&:$guard,#{==:#{@roost-transcript-path},$path}}"
  local check arg
  local -a read_turn
  read_turn=(python3 -B "$reader")
  # A refusal here is definite. Do not take another sample if the cursor
  # moves, even when the pane still says working.
  proof="$("${read_turn[@]}" screen "$harness" "$expect_session" "$since" "$path" "$_SOCKET_FLAG" "$SOCKET" "$pane")" || interrupt_result 3 none screen
  [ "$proof" != queued ] || interrupt_result 3 none queued
  if [ -n "$(t show-options -pqv -t "$pane" @roost-turn-uncertain)" ]; then
    interrupt_result 3 none uncertain_turn
  fi
  [[ "$proof" =~ ^[0-9]+/[0-9]+/[0-9]+/[0-9]+$ ]] || interrupt_result 3 none screen
  key="$("${read_turn[@]}" start "$harness" "$expect_session" "$since" "$path")" || interrupt_result 3 none transcript
  [ -n "$key" ] || interrupt_result 3 none inactive
  before="$(t display-message -pt "$pane" '#{@roost-before-turn}/#{@roost-reply-turn}')" || interrupt_result 3 none turn
  [[ "$before" =~ ^(before/[0-9]*)?/[0-9]*$ ]] || interrupt_result 3 none turn
  [ "$before" = / ] || [ "$before" = "before/${before##*/}/${before##*/}" ] || interrupt_result 3 none turn
  guard="#{&&:$guard,#{==:#{@roost-before-turn}/#{@roost-reply-turn},$before}}"
  # Quote the checkout and transcript for the server shell. The shared
  # guard doubles hashes before tmux expands the probe as a format.
  check=""
  for arg in "$(command -v python3)" -B "$reader" check "$harness" "$expect_session" "$since" "$path" "$key" "$RF_DIR/replies" "$turn"; do
    check="$check $(roost_shell_quote "$arg")"
  done
  roost_send_guard_action "$guard_token" "$pane" \
    "set-option -p -t $pane @roost-interrupt $claim ; send-keys -t $pane Escape" \
    "$RW_STABLE_ID" "$RW_STABLE_BOOT" "$expect_session" "" 0 "$proof" "$guard" "$check" || rc=$?
  case "$rc" in
    0) ;;
    7|12) interrupt_result 3 none changed ;;
    8) interrupt_result 4 sent agent_changed ;;
    *) interrupt_result 5 maybe lost_ack ;;
  esac
  # Send's second process check is about the recipient, not completion.
  # A terminal event for a successor must never prove the claimed turn.
  result="$("${read_turn[@]}" prove "$harness" "$expect_session" "$since" "$path" "$key")" || interrupt_result 4 sent unproved
  case "$result" in
    stopped) interrupt_result 0 sent stopped ;;
    turn_changed) interrupt_result 4 sent turn_changed ;;
    *) interrupt_result 4 sent unproved ;;
  esac
}
