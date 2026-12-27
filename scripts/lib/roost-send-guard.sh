# Guard tokens are opaque to callers. Pin both the tmux pane and the process
# that reported this harness session, including a resume with the same id.
ROOST_SEND_GUARD_FORMAT='v1/#{start_time}-#{pid}/#{pane_id}/#{pane_pid}/#{@roost-harness}/#{@roost-session}/#{@roost-agent-process}/#{pane_current_command}'
. "${BASH_SOURCE[0]%/*}/roost-close.sh"

roost_send_guard_args() {
  local LC_ALL=C pattern
  pattern='^v1/[0-9]+-[0-9]+/(%[0-9]+)/([0-9]+)/(claude|codex|opencode|copilot|pi)/[a-zA-Z0-9._:][a-zA-Z0-9._:-]{0,127}/([0-9]+)-([0-9]+)-([0-9]+)-([a-zA-Z0-9]+)/([a-zA-Z0-9._-]+)$'
  [[ "$1" =~ $pattern ]] || return 1
  GUARD_PANE="${BASH_REMATCH[1]}" GUARD_HARNESS="${BASH_REMATCH[3]}"
  GUARD_PANE_PID="${BASH_REMATCH[4]}" GUARD_GROUP="${BASH_REMATCH[5]}"
  GUARD_PID="${BASH_REMATCH[6]}" GUARD_BIRTH="${BASH_REMATCH[7]}"
  roost_close_harness "" "${BASH_REMATCH[8]}" ""
  # A job-control shell can hand off to a second agent with the same command
  # name after ps returns, leaving the pane PID and all tmux metadata intact.
  # A dedicated agent owns the pane PID and leads its foreground group. A
  # tmux respawn then changes the pane PID in the final identity comparison.
  if [ -z "${3:-}" ] && [ "$GUARD_PANE_PID" != "$GUARD_PID" ]; then return 1; fi
  [ "$GUARD_PANE_PID" = "${BASH_REMATCH[2]}" ] \
    && [ "$GUARD_PID" = "$GUARD_GROUP" ] && [ "$GUARD_PANE" = "$2" ] \
    && [ "$ROOST_CLOSE_HARNESS" = "$GUARD_HARNESS" ]
}

roost_send_guard_query() {
  local pane="$1" probe="$2" format="$3" action="${4:-}" result
  if [ -n "$action" ]; then action="$action ; "; fi
  local accept="${action}display-message -p guarded"
  if [ -n "${5:-}" ]; then
    # tmux reaches this branch only after the identity and policy checks.
    # A moved cursor refuses the key in the queue itself. Only that refusal
    # permits another editor sample. A lost acknowledgement never does.
    [[ "$5" =~ ^[0-9]+/[0-9]+/[0-9]+/[0-9]+$ ]] || return 7
    # A resize can reflow the whole composer. Refuse it outright.
    # A busy footer redraw can move just the cursor; re-read that draft.
    format="#{&&:$format,#{==:#{pane_width}/#{pane_height},${5#*/*/}}}"
    local cursor="#{==:#{cursor_x}/#{cursor_y},${5%/*/*}}"
    accept="if-shell -F -t $pane \"$cursor\" \"$accept\" \"display-message -p moved\""
  fi
  result="$(t if-shell -t "$pane" "$probe" \
    "if-shell -F -t $pane '$format' '$accept' 'display-message -p refused'" \
    'display-message -p refused' 2>/dev/null)" || return 1
  case "$result" in
    guarded) return 0 ;;
    moved) return 12 ;;
    refused) return 7 ;;
    *) return 1 ;;
  esac
}

# -> 0 action confirmed, 7 refused before input, 1 outcome uncertain,
#    8 action was queued but the recipient could no longer be confirmed,
#   12 the draft cursor moved before Enter (no key queued).
# The process probe runs from the server, then the format is evaluated in the
# same command queue as the action. Compare tmux's live foreground command
# with the identity and pane PID. Do not evaluate an option as a format or
# put it into a command: only the validated token supplies command arguments.
# The terminal action cannot pin the foreground process through the PTY write.
roost_send_guard_action() {
  local token="$1" pane="$2" action="${3:-}" stable_id="${4:-}" stable_boot="${5:-}" probe identity format claims rc=0
  local RW_TARGET RW_OLD RW_OLDBOOT RW_STABLE_INPUT RW_STABLE_ID RW_STABLE_BOOT RW_STABLE_MISSING
  roost_send_guard_args "$token" "$pane" "${6:-}" || return 7
  if [ -n "$stable_id" ]; then
    case "$token" in "v1/$stable_boot/$pane/"*) ;; *) return 7 ;; esac
    roost_pane_id_parse "$stable_id" && [ "$ROOST_PANE_ID" = "$stable_id" ] || return 7
    roost_pane_id_find t "$stable_id" && [ "$ROOST_PANE_ID_PANE" = "$pane" ] &&
      [ "$ROOST_PANE_ID_BOOT" = "$stable_boot" ] || return 7
    RW_TARGET="$pane" RW_STABLE_BOOT="$stable_boot"
  else
    resolve_was send "$pane" 1 || return 7
  fi
  roost_pane__owner "$pane" 2>/dev/null || return 7
  [ "$(roost_send_policy "$ROOST_PENDING_STATE" 0)" = allow ] || return 7

  probe="$(roost_shell_quote "$ROOST_HOME/scripts/lib/roost-agent-process.sh")"
  # if-shell expands formats in its shell command. Preserve literal hashes
  # in the path to this checkout, including a path that looks like a format.
  probe="${probe//#/##}"
  probe="exec /bin/bash $probe $GUARD_PANE_PID $GUARD_GROUP $GUARD_PID $GUARD_BIRTH $GUARD_HARNESS"
  # A transcript cannot be a tmux format. For interrupt, check its native
  # turn ID and the reply counter inside the same if-shell as the process.
  local action_probe="$probe"
  if [ -n "${11:-}" ]; then
    local check="${11}"
    action_probe="${check//#/##} && $probe"
  fi
  identity="#{&&:#{==:$ROOST_SEND_GUARD_FORMAT,$token},#{==:#{pane_dead},0}}"
  if [ -n "$stable_id" ]; then identity="#{&&:$identity,#{==:#{@roost-id},$stable_id}}"; fi
  format="#{&&:$identity,#{==:#{pane_in_mode}/#{pane_input_off},0/0}}"
  format="#{&&:$format,#{m/r:^(idle|done|asking|working|error)?$,#{@agent_state}}}"
  if [ -n "${6:-}" ]; then
    format="$(roost_send_expect_format "$format" "$6" "$7" "$8")"
  fi
  # Interrupt uses the same foreground probe and the same cursor gate as
  # Enter. Its additional predicate is built only from validated turn facts.
  if [ -n "${10:-}" ]; then format="#{&&:$format,${10}}"; fi
  # Keep the ordinary alias resolver's pane-local check and diagnostic above.
  # This final scan catches a claim added during the process probe. Each
  # visit to the intended pane emits 'a', and each live competing claim emits
  # 'x'. Requiring at least one 'a' also rejects an empty scan. tmux format
  # lookup inherits user options, so this last check errs on the side of refusal.
  if [ -n "$stable_id" ]; then
    # A stable target disambiguates an old %N claim. Check for competing
    # stable IDs instead, and bind the final action to the same stable ID.
    claims="#{S:#{W:#{P:#{?#{==:#{pane_id},$pane},a,#{?#{==:#{@roost-id},$stable_id},x,}}}}}"
  else
    claims="#{S:#{W:#{P:#{?#{==:#{pane_id},$pane},a,#{?#{&&:#{==:#{pane_dead},0},#{m/r:^%0*${pane#%}$,#{@roost-was}}},x,}}}}}"
  fi
  format="#{&&:$format,#{m/r:^a+$,$claims}}"
  roost_send_guard_query "$pane" "$action_probe" "$format" "$action" "${9:-}" || rc=$?
  [ "$rc" = 0 ] || return "$rc"
  # The queue accepted the action. If the recipient disappeared during
  # delivery, preserve the uncertain outcome even after a final Enter. A
  # state change on the same agent (for example a new dialog) is allowed here.
  [ -z "$action" ] || roost_send_guard_query "$pane" "$probe" "$identity" || return 8
}

# Only --expect-session may accept a foreground job under a shell. ps can
# check the exact job, but the last fact the tmux queue can compare for it
# is its command name. Keep the dedicated-pane rule for --agent-only.
roost_send_expect_pin() {
  local snapshot session
  snapshot="$(roost_target_tmux display-message -p -t "$1" "$ROOST_SEND_GUARD_FORMAT" 2>/dev/null)" || return 7
  session="${snapshot#*/*/*/*/*/}"
  [ "${session%%/*}" = "$expect_session" ] || return 11
  guard_token="$snapshot"
  if [ -n "$expect_turn" ]; then
    # Forgetting a pane can remove its numbering without changing its
    # resting badge. A caller with recording off cannot verify a number.
    if ! record_for "$1" "$1" || [ "$RF_STATE" != 0 ]; then return 9; fi
    roost_record_scan "$RF_DIR/replies"
    [ "$ROOST_RECORD_MAX" = "$expect_turn" ] || return 9
  fi
}

# A sidecar may be old, or a reply may be published while the agent is still
# working. Bind the end stamp to both the session and the live resting badge.
roost_send_expect_format() {
  local format="$1" session="$2" number="$3" brackets="$4"
  # A session pins one foreground job. A synchronized window would
  # deliver the same bytes to unexamined siblings. This format runs in
  # the key queue for both the paste and the eventual Enter.
  format="#{&&:#{==:#{synchronize-panes},0},$format}"
  local rest='#{m/r:^(done|idle)$,#{@agent_state}}'
  local reply="#{||:#{==:#{@agent_state},idle},#{==:#{@roost-reply-turn},$number}}"
  if [ -n "$number" ]; then
    format="#{&&:$format,#{&&:$rest,#{&&:$reply,#{==:#{@roost-ended-turn},$session/$number}}}}"
  fi
  if [ "$brackets" = 1 ]; then
    # Only 3.4 through 3.6 lack the live flag. The empty-editor check for
    # these two renderers is mandatory before paste (roost-input.py records
    # the terminal traces). A real zero always wins, even on a backport.
    local enabled='#{==:#{bracket_paste_flag},1}'
    case "$GUARD_HARNESS" in
      claude|codex)
        local legacy='#{&&:#{==:#{bracket_paste_flag},},#{m/r:^3[.][456][a-z]?$,#{version}}}'
        enabled="#{||:$enabled,$legacy}" ;;
    esac
    format="#{&&:$format,$enabled}"
  fi
  printf '%s' "$format"
}

# Classify only a confirmed refusal. If the facts have moved again since
# tmux refused the action, default to the identity refusal.
roost_send_expect_refusal() {
  local facts
  facts="$(roost_target_tmux display-message -p -t "$1" "$ROOST_SEND_GUARD_FORMAT|#{@agent_state}|#{@roost-ended-turn}|#{@roost-reply-turn}|#{bracket_paste_flag}" 2>/dev/null)" || return 7
  local session="${facts#*/*/*/*/*/}"
  [ "${session%%/*}" = "$expect_session" ] || return 11
  [ "${facts%%|*}" = "$guard_token" ] || return 7
  case "${facts#*|}" in blocked\|*) return 3 ;; esac
  if [ -n "$expect_turn" ]; then
    case "${facts#*|}" in
      "done|$expect_session/$expect_turn|$expect_turn|"*|"idle|$expect_session/$expect_turn|"*) ;;
      *) return 9 ;;
    esac
  fi
  if [ "$expect_brackets" = 1 ] && [ "${facts##*|}" != 1 ]; then
    echo "roost send: cannot confirm bracketed paste for multiline input" >&2
    return 10
  fi
  return 7
}
