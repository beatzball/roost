# Process evidence for an identity report, guarded send and status. The pane's
# shell can survive the agent, and a resumed conversation can reuse its session
# id. Bind the report to the process that made it and to its foreground group.

# These captures also sit inside the guard token. Keep the four fields
# in one order for both consumers of the hook's stamp.
ROOST_AGENT_PROCESS_FIELDS='([0-9]+)-([0-9]+)-([0-9]+)-([a-zA-Z0-9]+)'

roost_agent_process_foreground() {
  local group
  case "$1" in ''|0|1|*[!0123456789]*) return 1 ;; esac
  group="$(LC_ALL=C /bin/ps -o tpgid= -p "$1" 2>/dev/null)" || return 1
  group="${group//[[:space:]]/}"
  case "$group" in ''|0|1|*[!0123456789]*) return 1 ;; esac
  printf '%s\n' "$group"
}

# ps comm can include a path on macOS. Use roost's distinctive command names,
# with no fallback to labels or to a generic runtime such as node.
roost_agent_process_command() {
  # Use the same foreground names as close, including the agy title client.
  roost_close_harness "" "${2##*/}" ""
  [ "$ROOST_CLOSE_HARNESS" = "$1" ]
}

roost_agent_process_birth() {
  local started
  started="$(LC_ALL=C TZ=UTC0 /bin/ps -o lstart= -p "$1" 2>/dev/null)" || return 1
  started="${started//[[:space:]]/}"; started="${started//:/}"
  case "$started" in ''|*[!abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789]*) return 1 ;; esac
  printf '%s\n' "$started"
}

# Walk the reporter's parents to locate the harness. A launcher can lead the
# process group while its child runs the harness (for example an npm shim).
# A detached hook cannot borrow an unrelated foreground process's identity.
roost_agent_process_stamp() {
  local pane_pid="$1" harness="$2" process="$3" group row parent pgid tpgid command started n
  case "$harness" in claude|codex|opencode|copilot|pi|agy) ;; *) return 1 ;; esac
  group="$(roost_agent_process_foreground "$pane_pid")" || return 1
  for ((n=0; n<32; n++)); do
    case "$process" in ''|0|1|*[!0123456789]*) break ;; esac
    row="$(LC_ALL=C /bin/ps -o ppid= -o pgid= -o tpgid= -o comm= -p "$process" 2>/dev/null)" || return 1
    read -r parent pgid tpgid command <<< "$row"
    if [ "$pgid" = "$group" ] && [ "$tpgid" = "$group" ] && roost_agent_process_command "$harness" "$command"; then
      started="$(roost_agent_process_birth "$process")" || return 1
      printf '%s-%s-%s-%s\n' "$pane_pid" "$group" "$process" "$started"
      return 0
    fi
    [ "$process" != "$pane_pid" ] || break
    process="$parent"
  done
  return 1
}

# Run by tmux if-shell immediately before it queues the format check and key.
# Recheck the command as well as birth: exec can replace a process in place.
roost_agent_process_matches() {
  local pane_pid="$1" group="$2" process="$3" started="$4" harness="$5" row pgid tpgid state command
  row="$(LC_ALL=C /bin/ps -o pgid= -o tpgid= -o stat= -o comm= -p "$process" 2>/dev/null)" || return 1
  read -r pgid tpgid state command <<< "$row"
  case "$state" in ''|Z*|T*|X*) return 1 ;; esac
  [ "$pgid" = "$group" ] && [ "$tpgid" = "$group" ] && roost_agent_process_command "$harness" "$command" \
    && [ "$(roost_agent_process_birth "$process")" = "$started" ] \
    && [ "$(roost_agent_process_foreground "$pane_pid")" = "$group" ]
}

# A complete process table distinguishes an unavailable ps from a process
# that has exited. A PID-specific query fails in both cases.
roost_agent_process_table() {
  LC_ALL=C /bin/ps -axww -o pid= -o pgid= -o tpgid= -o stat= -o comm= 2>/dev/null
}

# PANE_PID HARNESS STAMP TMUX_CALL PANE. A hook can identify a child of
# a launcher. Require the same pane process, birth and foreground ownership
# before trusting the stamp, since a shell can keep all the old options.
roost_agent_process_receiver() {
  local LC_ALL=C pid="$1" harness="$2" stamp="$3" tmux_call="$4" pane="$5"
  local pattern="^$ROOST_AGENT_PROCESS_FIELDS$" snapshot command
  case "$pid" in ''|0|1|*[!0-9]*) return 1 ;; esac
  if [ -n "$harness" ] && [[ "$stamp" =~ $pattern ]] && [ "${BASH_REMATCH[1]}" = "$pid" ] &&
     roost_agent_process_matches "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" \
       "${BASH_REMATCH[3]}" "${BASH_REMATCH[4]}" "$harness"; then
    return 0
  fi

  # Before the first hook the foreground leader can still be a generic
  # launcher. Read the tty owner and its whole group in the same snapshot.
  # A missing or stopped agent is a definite no, even with a stale title.
  if snapshot="$(roost_agent_process_table)"; then
    while IFS= read -r command; do
      roost_close_harness "" "${command##*/}" ""
      [ -z "$ROOST_CLOSE_HARNESS" ] || return 0
    done < <(LC_ALL=C awk -v pane="$pid" '
      $1 == pane { foreground = $3 }
      $2 == $3 && $2 > 1 && $4 !~ /^[ZTX]/ {
        group = $2
        # Preserve spaces in an executable path after the four ps fields.
        for (i = 1; i <= 4; i++) sub(/^[[:space:]]*[^[:space:]]+[[:space:]]+/, "")
        names[group] = names[group] $0 "\n"
      }
      END { printf "%s", names[foreground] }
    ' <<< "$snapshot")
    return 1
  fi

  # Sandboxed senders can lack ps while the server can still inspect the
  # terminal. Only a failed probe permits this weaker command-only check.
  command="$("$tmux_call" display-message -pt "$pane" '#{pane_current_command}')" || return 1
  roost_close_harness "" "${command##*/}" ""
  [ -n "$ROOST_CLOSE_HARNESS" ]
}

# roost_agent_process_alive STAMP... -> JSON literals in the same order.
# The identity stamp carries the process and its birth. The busy-time job
# record has neither an individual process nor a birth, so it cannot identify
# a reused PID. Terminal ownership is irrelevant: an agent can hand the
# foreground to a child shell, and a stopped agent still exists.
roost_agent_process_alive() {
  local LC_ALL=C IFS=' ' stamp snapshot have_stamp=0
  local stamp_pattern='^[1-9][0-9]*-[1-9][0-9]*-[1-9][0-9]*-[[:alnum:]]+$'
  local -a stamps
  stamps=()
  for stamp in "$@"; do
    if [[ "$stamp" =~ $stamp_pattern ]]; then
      stamps+=("$stamp")
      have_stamp=1
    else
      stamps+=(-)
    fi
  done
  # The caller already defaults each pane to null. No records, no probe.
  [ "$have_stamp" -eq 1 ] || return 0

  # Ask for the whole table: `ps -p` fails when every requested PID is gone,
  # which would be indistinguishable from a failed probe. A successful table
  # can say a PID is absent. Match roost_agent_process_birth's locale, zone
  # and removal of whitespace and colons on both BSD ps and procps.
  snapshot="$(LC_ALL=C TZ=UTC0 ps -ax -o pid= -o stat= -o lstart= 2>/dev/null)" || return 1
  [ -n "$snapshot" ] || return 1
  LC_ALL=C awk '
    NR == 1 { count = split($0, stamps, " "); next }
    $1 ~ /^[0-9]+$/ {
      pid = $1
      state[pid] = $2
      $1 = $2 = ""
      gsub(/[[:space:]:]/, "")
      birth[pid] = $0
    }
    END {
      for (i = 1; i <= count; i++) {
        result = "null"
        if (split(stamps[i], stamp, "-") == 4) {
          pid = stamp[3]
          if (!(pid in state) || state[pid] ~ /^[ZXx]/)
            result = "false"
          else if (state[pid] != "" && birth[pid] ~ /^[[:alnum:]]+$/)
            result = (birth[pid] == stamp[4] ? "true" : "false")
        }
        printf "%s%s", (i == 1 ? "" : " "), result
      }
      print ""
    }
  ' <<< "${stamps[*]}"$'\n'"$snapshot"
}

. "${BASH_SOURCE[0]%/*}/roost-close.sh"
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  roost_agent_process_matches "$@"
fi
