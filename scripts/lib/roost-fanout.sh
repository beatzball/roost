# roost-fanout.sh — `roost fanout` (#288): one coordinator's set of workers,
# each given one task, and the barrier that ends when every one has finished.
# The design, every decision and every measurement this rests on, is
# docs/airig/specs/2026-12-01-worktree-spawn-and-fanout-design.md, Part 2
# (§5). Section numbers below are that file's.
#
# Sourced by bin/roost, and only inside the `fanout` arm (and `forget --all`),
# so every other command pays nothing for it. Needs bin/roost's `t`,
# `server_running`, `job_gone` and `record_for`, roost_died_pane from
# scripts/lib/roost-unblock.sh, and the stable-ID helpers of
# scripts/lib/roost-pane-id.sh, all of which bin/roost has loaded already.
#
# THE MANIFEST, one folder per fan-out, plain files, no parser (§5.2):
#
#   <root>/<server>/<id>/
#     schema      "1", written LAST: a folder without it is one `new` is still
#                 making, and every reader passes it by
#     created     epoch seconds
#     by          who made it: --from LABEL, else the caller's stable ID, else
#                 "human"
#     name        the --name LABEL, if any
#     dir         the directory every worker starts in, made absolute
#     socket      the server's socket path, so a sweep can ask whether that
#                 server still runs (decided while building: the spec's
#                 retention rule needs it, and a `path-<cksum>` key cannot be
#                 turned back into a path)
#     worktree    exists when made with --worktree
#     base        the base commit, when made with --worktree
#     sealed      exists once the first `wait` has run (§5.5)
#     finished    "<epoch> <done> <gone>", once someone saw every worker
#                 marked; the retention clock (decided while building)
#     workers/<worker>/      made by mkdir, which is what claims the name
#       claimed   epoch seconds, written first, right after the mkdir
#       task.md   a copy of TASKFILE
#       roost_id  the pane's stable roost ID
#       tmux_pane %N at start
#       boot      the server's boot key at start, so `read` finds the kept
#                 reply of a pane that has closed (decided while building)
#       cmd       the command as handed, each word shell-quoted
#       harness   the harness it was matched to, or "none" with --no-prompt
#       session   the session id, when roost chose it (Claude, M4)
#       worktree  path, and `branch`, when the fan-out has --worktree
#       started   epoch seconds, written LAST of these: a reader that sees it
#                 sees the rest (decided while building; the spec lists it
#                 before "the rest")
#       done      the done marker: "<epoch> <by>", and `note` beside it
#       gone      the gone marker: "<epoch> <reason>"
#
# EVERY FILE IS WRITTEN ONCE, the roost-record.sh way: a mktemp file beside
# it, then link(2), which refuses a name that exists, so two writers can never
# share one and a reader never sees half a file.
#
# DONE AND GONE EXCLUDE EACH OTHER. Two names, two links, and a `done` and a
# `gone` racing for one worker could both succeed. So the first writer claims
# the worker's end by linking `.end` ("done <epoch> <by>" or "gone <epoch>
# <reason>"), and only the claimer writes its marker after it. A reader takes
# `done` or `gone`, and falls back to `.end` for the moment between the two
# links, or for a writer that died there.
#
# bash 3.2, like the rest of roost: no associative arrays, and no expansion of
# an array that may be empty under `set -u`.

ROOST_FANOUT_SCHEMA=1

# The fan-out's off switch and its root follow the kept records' rule
# (scripts/lib/roost-record.sh, roost_record_root): ROOST_FANOUT_DIR, when SET,
# wins outright, and "" turns fan-outs off. Then $XDG_STATE_HOME/roost/fanouts,
# else $HOME/.local/state/roost/fanouts.
#
# roost_fo_root -> FO_TOP (every server's fan-outs) and FO_ROOT (this
# server's); 1, with both "", when fan-outs are off.
#
# The server key is the one saved shapes use (roost_shape_key), from the pair
# roost_pending__server gives for a socket path. That second step matters: a
# coordinator in a plain terminal reaches the live server by NAME (`-L
# roost`), and a worker inside one of its panes reaches it by PATH (its $TMUX
# names /tmp/tmux-<uid>/roost). Keyed as given, the two would be `roost` and
# `path-<cksum>`, and a worker's `fanout done` would find no fan-out.
roost_fo_root() {
  local r x flag="$_SOCKET_FLAG" sock="$SOCKET"
  FO_TOP="" FO_ROOT=""
  if [ "${ROOST_FANOUT_DIR+set}" = set ]; then
    r="$ROOST_FANOUT_DIR"
  else
    x="${XDG_STATE_HOME:-}"
    case "$x" in
      /*) r="$x/roost/fanouts" ;;
      *)
        case "${HOME:-}" in
          /*) r="$HOME/.local/state/roost/fanouts" ;;
          *) return 1 ;;
        esac ;;
    esac
  fi
  case "$r" in /*) ;; *) return 1 ;; esac
  while [ "${r%/}" != "$r" ]; do r="${r%/}"; done
  [ -n "$r" ] || return 1
  [ -n "$(type -t roost_shape_key)" ] || . "$ROOST_HOME/scripts/lib/roost-shape.sh"
  [ -n "$(type -t roost_pending__server)" ] || . "$ROOST_HOME/scripts/lib/roost-pending.sh"
  if [ "$flag" = -S ]; then
    roost_pending__server "$sock"
    flag="$ROOST_PENDING_FLAG" sock="$ROOST_PENDING_SOCK"
  fi
  FO_TOP="$r"
  FO_ROOT="$r/$(roost_shape_key "$flag" "$sock")"
}

# roost_fo_say VERB TEXT — one line on stderr, the shape every roost refusal
# has.
roost_fo_say() { printf 'roost fanout %s: %s\n' "$1" "$2" >&2; }

# roost_fo_put FILE CONTENT -> 0 when FILE was written whole; 1 when the name
# exists already, or nothing could be written. Never replaces a file.
roost_fo_put() {
  local tmp
  tmp="$(mktemp "${1%/*}/.tmp.XXXXXX" 2>/dev/null)" || return 1
  if { printf '%s' "$2" > "$tmp"; } 2>/dev/null && ln "$tmp" "$1" 2>/dev/null; then
    rm -f "$tmp"
    return 0
  fi
  rm -f "$tmp"
  return 1
}

# roost_fo_get FILE -> FO_V, the first line of FILE, or "" (and 1) when there
# is none. `read -r`, no fork.
roost_fo_get() {
  local v=""
  FO_V=""
  [ -f "$1" ] || return 1
  IFS= read -r v < "$1" || [ -n "$v" ] || return 1
  FO_V="$v"
}

# roost_fo_id_ok ID -> 0 when ID is `f-` and two groups of three letters of
# the stable-ID alphabet (§5.2). Checked before an ID becomes a path.
roost_fo_id_ok() {
  local LC_ALL=C
  case "$1" in f-???-???) ;; *) return 1 ;; esac
  case "${1#f-}" in *[!0123456789abcdefghjkmnpqrstvwxyz-]*) return 1 ;; esac
  case "${1:5:1}" in -) ;; *) return 1 ;; esac
  case "${1:2:3}${1:6:3}" in *-*) return 1 ;; esac
  return 0
}

# roost_fo_name_ok WORKER -> 0 when WORKER is a good worker name: one or
# more of A-Z a-z 0-9 . _ -, not beginning with a dot or a dash.
#
# Stricter than a spawn NAME (§5.2 said "the same rules"), because WORKER
# also goes into the done line of the first prompt as ONE shell word, and the
# agent runs that line as typed. A space makes it two words (`done ID api
# review`: usage, exit 2), and a quote, `$`, backtick or `;` makes the shell
# change it or run part of it, so nobody would mark that worker done. Each
# character here means itself to the shell. Not a leading dot: `.` and `..`
# are not folders of their own, and `.end` / `.tmp.*` are this file's. Not a
# leading dash: the line's parser would read it as an option.
#
# The set is spelled out, not written as ranges: in some locales a range
# such as A-Z also matches other letters.
ROOST_FO_NAME_CHARS='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-'
roost_fo_name_ok() {
  case "$1" in
    ''|.*|-*) return 1 ;;
    *[!"$ROOST_FO_NAME_CHARS"]*) return 1 ;;
  esac
  return 0
}

# roost_fo_label_ok LABEL -> 0 for one word of at most 64 bytes, no space or
# control character, not beginning with a dash: `send --from`'s rule (#56),
# so the label `add` files as the turn's sent_by is one `send` would take.
roost_fo_label_ok() {
  local LC_ALL=C
  case "$1" in ''|-*|*[[:space:]]*|*[[:cntrl:]]*) return 1 ;; esac
  [ "${#1}" -le 64 ]
}

# roost_fo_canon LABEL -> FO_LABEL: a pane address spelled the one way, so
# `list --by "$(roost whoami)"` finds a fan-out made with `--from pane:p-…`
# and one made from the same pane with no --from at all.
roost_fo_canon() {
  FO_LABEL="$1"
  if roost_pane_id_parse "${1#pane:}"; then FO_LABEL="$ROOST_PANE_ID"; fi
}

# roost_fo_caller -> FO_CALLER, the caller's stable ID when it is a pane of
# THIS server, else "human". The rule `send` uses for its default sender
# (#56): $TMUX must name this server by pid and $TMUX_PANE a pane it has,
# because the user's everyday tmux sets both variables too.
roost_fo_caller() {
  local pid
  FO_CALLER=human
  [ -n "${TMUX_PANE:-}" ] && [ -n "${TMUX:-}" ] || return 0
  pid="${TMUX#*,}"; pid="${pid%%,*}"
  [ "$(t display-message -p -t "$TMUX_PANE" '#{pid} #{pane_id}' 2>/dev/null || true)" = "$pid $TMUX_PANE" ] || return 0
  if roost_pane_id_ensure t "$TMUX_PANE"; then
    [ -z "$ROOST_PANE_ID" ] || FO_CALLER="$ROOST_PANE_ID"
  fi
}

# roost_fo_draw N -> FO_DRAW, N letters of the stable-ID alphabet from
# /dev/urandom, the way roost_pane_id__new draws a pane ID.
roost_fo_draw() {
  local bytes byte out=""
  FO_DRAW=""
  bytes="$(od -An -N"$1" -tu1 /dev/urandom)" || return 1
  for byte in $bytes; do out="$out${ROOST_PANE_ID_ALPHABET:byte%32:1}"; done
  [ "${#out}" = "$1" ] || return 1
  FO_DRAW="$out"
}

# roost_fo_uuid -> FO_UUID, a random (version 4) UUID, lower case, from
# /dev/urandom. Not uuidgen: the Ubuntu images CI uses do not ship it.
roost_fo_uuid() {
  local h v
  FO_UUID=""
  h="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')" || return 1
  [ "${#h}" = 32 ] || return 1
  case "${h:16:1}" in
    [0-3]) v=8 ;; [4-7]) v=9 ;; [89ab]) v=a ;; *) v=b ;;
  esac
  FO_UUID="${h:0:8}-${h:8:4}-4${h:13:3}-$v${h:17:3}-${h:20:12}"
}

# roost_fo_load VERB ID -> FO_DIR, the fan-out's folder; else one line and 3
# (no such fan-out). An ID of the wrong shape is "no such" too: it can name
# none.
roost_fo_load() {
  FO_DIR=""
  if roost_fo_id_ok "$2" && roost_fo_get "$FO_ROOT/$2/schema" && [ "$FO_V" = "$ROOST_FANOUT_SCHEMA" ]; then
    FO_DIR="$FO_ROOT/$2"
    return 0
  fi
  roost_fo_say "$1" "no such fan-out '$2' on this server"
  return 3
}

# roost_fo_workers DIR -> FO_WORKERS, every worker's name, one per line, in
# the order the shell globs them (byte order under LC_ALL=C).
roost_fo_workers() {
  local LC_ALL=C w
  FO_WORKERS=""
  for w in "$1"/workers/*; do
    [ -d "$w" ] || continue
    FO_WORKERS="$FO_WORKERS${w##*/}
"
  done
}

# roost_fo_mark WDIR -> FO_MARK (done | gone | ""), FO_MARK_AT (its epoch)
# and FO_MARK_WHAT (the done marker's `by`, the gone marker's reason).
roost_fo_mark() {
  local w="$1" kind
  FO_MARK="" FO_MARK_AT="" FO_MARK_WHAT=""
  if roost_fo_get "$w/done"; then
    FO_MARK=done
  elif roost_fo_get "$w/gone"; then
    FO_MARK=gone
  elif roost_fo_get "$w/.end"; then
    kind="${FO_V%% *}"
    case "$kind" in done|gone) FO_MARK="$kind"; FO_V="${FO_V#* }" ;; *) return 0 ;; esac
  else
    return 0
  fi
  FO_MARK_AT="${FO_V%% *}"
  case "$FO_V" in *' '*) FO_MARK_WHAT="${FO_V#* }" ;; esac
}

# roost_fo_end WDIR KIND TEXT -> 0 when this call claimed the worker's end and
# wrote the KIND marker ("TEXT" is "<epoch> <by or reason>"); 1 when the end
# was claimed already, with FO_MARK naming what by. NOTE, when FO_NOTE_SET is
# 1, is written between the claim and the marker, so a reader that sees
# `done` sees its note.
roost_fo_end() {
  local w="$1" kind="$2" text="$3"
  if ! roost_fo_put "$w/.end" "$kind $text
"; then
    roost_fo_mark "$w"
    return 1
  fi
  if [ "$kind" = done ] && [ "${FO_NOTE_SET:-0}" = 1 ]; then
    roost_fo_put "$w/note" "$FO_NOTE" || true
  fi
  roost_fo_put "$w/$kind" "$text
" || true
  return 0
}

# roost_fo_event EVENT PANE FROM TO REASON [SESSION] — one line in the event
# log (§5.8), through roost_events_line with today's keys and no new ones.
# PANE "" is null, and then the window is too (`fanout-new`,
# `fanout-finish`). Fails soft, like every other event writer: a fan-out never
# fails because its log line could not be written.
roost_fo_event() {
  local event="$1" pane="$2" from="$3" to="$4" reason="$5" session="${6:-}" info boot window=""
  . "$ROOST_HOME/scripts/lib/roost-events.sh" 2>/dev/null || return 0
  roost_events_dir
  [ -n "$ROOST_EVENTS_DIR" ] || return 0
  if [ -n "$pane" ]; then
    info="$(t display-message -p -t "$pane" '#{pane_id}|#{start_time}-#{pid}|#{window_id}' 2>/dev/null || true)"
    if [ "${info%%|*}" = "$pane" ]; then
      info="${info#*|}"; boot="${info%%|*}"; window="${info#*|}"
    else
      # The pane has closed: the line still names it, with this server's boot
      # and no window, so `events --pane` still finds a worker's last line.
      boot="$(t display-message -p '#{start_time}-#{pid}' 2>/dev/null || true)"
    fi
  else
    boot="$(t display-message -p '#{start_time}-#{pid}' 2>/dev/null || true)"
  fi
  case "$boot" in [0-9]*-[0-9]*) ;; *) return 0 ;; esac
  case "${boot%%-*}${boot#*-}" in ''|*[!0-9]*) return 0 ;; esac
  case "$pane" in ''|%[0-9]*) ;; *) pane="" ;; esac
  case "$window" in ''|@[0-9]*) ;; *) window="" ;; esac
  case "$session" in
    *[!abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:-]*) session="" ;;
  esac
  [ "${#session}" -le 64 ] || session=""
  roost_events_line "$(date +%s)" "$boot" "$pane" "$window" "$session" \
    "$event" "$from" "$to" "" "$reason" || return 0
  roost_events_write "$ROOST_EVENTS_LINE" || true
}

# roost_fo_ev_who WDIR -> FO_EV_PANE, the pane a worker's event line names:
# the one its stable ID names now, else the %N it started with, so a line for
# a worker whose pane has closed still names that pane and `events --pane`
# finds it; and FO_EV_SESSION, its session id when roost chose one. Call
# roost_fo_look on WDIR first.
roost_fo_ev_who() {
  FO_EV_PANE="$FO_PANE" FO_EV_SESSION=""
  if [ -z "$FO_EV_PANE" ] && roost_fo_get "$1/tmux_pane"; then FO_EV_PANE="$FO_V"; fi
  if roost_fo_get "$1/session"; then FO_EV_SESSION="$FO_V"; fi
}

# roost_fo_grace -> FO_GRACE, the seconds after a worker starts before it may
# be called gone (decision 8: 15). ROOST_FANOUT_GRACE is a knob for tests, not
# a setting: a person has no reason to change it.
roost_fo_grace() {
  case "${ROOST_FANOUT_GRACE:-}" in
    ''|*[!0-9]*) FO_GRACE=15 ;;
    *) FO_GRACE="$ROOST_FANOUT_GRACE" ;;
  esac
}

# roost_fo_pending_holds ID -> 0 when a pending restore record of this boot
# names the stable ID and is in a state a resume may still bring back (§5.4:
# "roost_pending_state says no pending restore record holds it"). Read from
# where `restore` writes them, pending/<boot>/ in this server's shape
# directory; with saving off there are none to read.
roost_fo_pending_holds() {
  local id="$1" root key boot f st line
  root="$(roost_shape_saving 2>/dev/null)" || return 1
  if [ "$_SOCKET_FLAG" = -S ]; then
    roost_pending__server "$SOCKET"
    key="$(roost_shape_key "$ROOST_PENDING_FLAG" "$ROOST_PENDING_SOCK")"
  else
    key="$(roost_shape_key "$_SOCKET_FLAG" "$SOCKET")"
  fi
  boot="$(t display-message -p '#{start_time}-#{pid}' 2>/dev/null || true)"
  case "$boot" in [0-9]*-[0-9]*) ;; *) return 1 ;; esac
  for f in "$root/$key/pending/$boot"/%*; do
    [ -f "$f" ] || continue
    st="$(roost_pending_state "$f" 2>/dev/null || true)"
    case "$st" in ''|taken|failed-exited|failed-replaced|failed-changed) continue ;; esac
    while IFS= read -r line; do
      [ "$line" = "roost_id $id" ] && return 0
    done < "$f"
  done
  return 1
}

# roost_fo_look WDIR -> what a worker is now (§5.4), worked out from its
# folder and its pane, writing nothing:
#
#   FO_STATE    done gone unstarted unbadged blocked working asking idle
#               error, or
#               `server down` when the fan-out's server is not running
#   FO_PANE     the %N its stable ID names now, or ""
#   FO_BADGE    the pane's @agent_state
#   FO_ON       the pane's @roost-blocked-on, control bytes taken out
#   FO_DEAD     1 when tmux holds the pane dead (remain-on-exit)
#   FO_AMBIG    1 when two live panes claim the ID
#   FO_STARTED  the `started` epoch, or ""
#
# A started worker whose ID names no pane is `unbadged` with no pane until it
# is called gone (decided while building: §5.4 has no word for "its pane
# has closed and the grace has not passed", and the barrier must not end on
# it).
roost_fo_look() {
  local w="$1" id info rc
  FO_STATE="" FO_PANE="" FO_BADGE="" FO_ON="" FO_DEAD=0 FO_AMBIG=0 FO_STARTED=""
  roost_fo_get "$w/started" && FO_STARTED="$FO_V"
  roost_fo_mark "$w"
  id=""
  roost_fo_get "$w/roost_id" && id="$FO_V"
  if [ -n "$id" ] && [ "${FO_SERVER_UP:-1}" = 1 ]; then
    rc=0
    roost_pane_id_find t "$id" || rc=$?
    if [ "$rc" = 0 ]; then
      FO_PANE="$ROOST_PANE_ID_PANE"
      info="$(t display-message -p -t "$FO_PANE" '#{pane_id}|#{pane_dead}|#{@agent_state}|#{@roost-blocked-on}' 2>/dev/null || true)"
      if [ "${info%%|*}" = "$FO_PANE" ]; then
        info="${info#*|}"; FO_DEAD="${info%%|*}"; info="${info#*|}"
        FO_BADGE="${info%%|*}"; FO_ON="${info#*|}"
        FO_ON="$(printf '%s' "$FO_ON" | tr -d '[:cntrl:]')"
      else
        FO_PANE=""
      fi
    elif [ "$rc" = 2 ]; then
      FO_AMBIG=1
    fi
  fi
  if [ -n "$FO_MARK" ]; then FO_STATE="$FO_MARK"; return 0; fi
  if [ -z "$FO_STARTED" ]; then FO_STATE=unstarted; return 0; fi
  if [ "${FO_SERVER_UP:-1}" != 1 ]; then FO_STATE="server down"; return 0; fi
  case "$FO_BADGE" in
    blocked) FO_STATE=blocked ;;
    working) FO_STATE=working ;;
    # Its turn ended on a question to the person (#345): not done, and not
    # idle either, since the worker waits on an answer before it can finish.
    asking) FO_STATE=asking ;;
    done|idle) FO_STATE=idle ;;
    error) FO_STATE=error ;;
    *) FO_STATE=unbadged ;;
  esac
  [ -n "$FO_PANE" ] || FO_STATE=unbadged
}

# roost_fo_gone_check ID WORKER WDIR -> 0 when this call wrote the worker's
# `gone` marker (§5.4, decision 8), all of these holding:
#
#   1. no done or gone marker;
#   2. `started` -- or `claimed`, when there is no `started` -- at least the
#      grace ago;
#   3. the fan-out's server is running (FO_SERVER_UP);
#   4. and one of: no `started` (never started); the stable ID names no pane
#      and no pending restore record holds it (pane closed); tmux holds the
#      pane dead (pane closed); roost_died_pane clears it (agent died).
#
# Call roost_fo_look on WDIR first: this reads what it set. roost_died_pane is
# not a pure check: on a death it clears the badge and files the turn as
# `died`, as it does for `wait-done`.
roost_fo_gone_check() {
  local fid="$1" worker="$2" w="$3" at now reason="" id
  [ -z "$FO_MARK" ] || return 1
  [ "${FO_SERVER_UP:-1}" = 1 ] || return 1
  roost_fo_grace
  at="$FO_STARTED"
  if [ -z "$at" ]; then roost_fo_get "$w/claimed" && at="$FO_V"; fi
  case "$at" in ''|*[!0-9]*) at=0 ;; esac
  now="$(date +%s)"
  [ $((now - at)) -ge "$FO_GRACE" ] || return 1
  if [ -z "$FO_STARTED" ]; then
    reason="never started"
  elif [ "$FO_AMBIG" = 1 ]; then
    return 1
  elif [ -z "$FO_PANE" ]; then
    id=""
    roost_fo_get "$w/roost_id" && id="$FO_V"
    if [ -n "$id" ] && roost_fo_pending_holds "$id"; then return 1; fi
    reason="pane closed"
  elif [ "$FO_DEAD" = 1 ]; then
    reason="pane closed"
  elif roost_died_pane "$FO_PANE"; then
    reason="agent died"
  else
    return 1
  fi
  roost_fo_end "$w" gone "$now $reason" || return 1
  roost_fo_ev_who "$w"
  roost_fo_event fanout-gone "$FO_EV_PANE" "$FO_STATE" gone "$fid $worker" "$FO_EV_SESSION"
  FO_STATE=gone FO_MARK=gone FO_MARK_AT="$now" FO_MARK_WHAT="$reason"
  return 0
}

# roost_fo_scan ID DIR WRITE -> one pass over every worker, with the results
# in parallel newline-separated lists (FO_L_WORKER, FO_L_STATE, …) and the
# counts FO_N_DONE, FO_N_GONE, FO_N_OTHER, FO_N. WRITE 1 also writes `gone`
# markers (§5.4: `wait` and `status` do, `list` does not) and, when the
# fan-out is sealed and every worker is marked, `finished` and its event.
# FO_FSTATE is the fan-out's state: adding, running or done.
roost_fo_scan() {
  local fid="$1" d="$2" write="$3" worker w line
  FO_L_WORKER="" FO_L_STATE="" FO_L_PANE="" FO_L_ON=""
  FO_N_DONE=0 FO_N_GONE=0 FO_N_OTHER=0 FO_N=0
  FO_SERVER_UP=0
  if server_running; then FO_SERVER_UP=1; fi
  roost_fo_workers "$d"
  # The list on fd 3, not stdin: the body runs tmux, and roost_died_pane runs
  # more, and none of them may eat the names still to come.
  while IFS= read -r worker <&3; do
    [ -n "$worker" ] || continue
    w="$d/workers/$worker"
    roost_fo_look "$w"
    if [ "$write" = 1 ]; then roost_fo_gone_check "$fid" "$worker" "$w" || true; fi
    case "$FO_STATE" in
      done) FO_N_DONE=$((FO_N_DONE + 1)) ;;
      gone) FO_N_GONE=$((FO_N_GONE + 1)) ;;
      *) FO_N_OTHER=$((FO_N_OTHER + 1)) ;;
    esac
    FO_N=$((FO_N + 1))
    FO_L_WORKER="$FO_L_WORKER$worker
"
    FO_L_STATE="$FO_L_STATE$FO_STATE
"
    FO_L_PANE="$FO_L_PANE$FO_PANE
"
    line="$FO_ON"
    FO_L_ON="$FO_L_ON$line
"
  done 3<<EOF
$FO_WORKERS
EOF
  if [ ! -f "$d/sealed" ]; then
    FO_FSTATE=adding
  elif [ "$FO_N_OTHER" = 0 ]; then
    FO_FSTATE=done
    if [ "$write" = 1 ] && roost_fo_put "$d/finished" "$(date +%s) $FO_N_DONE $FO_N_GONE
"; then
      roost_fo_event fanout-finish "" running done "$fid"
    fi
  else
    FO_FSTATE=running
  fi
}

# roost_fo_nth LIST N -> FO_NTH, line N (from 1) of a newline-separated LIST.
roost_fo_nth() {
  local i=0 line
  FO_NTH=""
  while IFS= read -r line; do
    i=$((i + 1))
    if [ "$i" = "$2" ]; then FO_NTH="$line"; return 0; fi
  done <<EOF
$1
EOF
  return 1
}

# roost_fo_sweep — §5.2's retention, run by `fanout new`: delete a fan-out
# ROOST_RECORD_DAYS days (30) after it finished, or that long after it was
# created when it never finished and its server is not running. Only a folder
# holding this file's `schema` is ever removed. Every server's fan-outs are
# looked at, each asked about by its own `socket`; one whose server cannot be
# told is kept.
roost_fo_sweep() {
  local f d at now days socket
  [ -n "$FO_TOP" ] && [ -d "$FO_TOP" ] || return 0
  [ -n "$(type -t roost_record_days)" ] || . "$ROOST_HOME/scripts/lib/roost-record.sh"
  roost_record_days
  days="$ROOST_RECORD_DAYS_N"
  now="$(date +%s)"
  for d in "$FO_TOP"/*/f-*; do
    [ -d "$d" ] || continue
    roost_fo_id_ok "${d##*/}" || continue
    roost_fo_get "$d/schema" && [ "$FO_V" = "$ROOST_FANOUT_SCHEMA" ] || continue
    at=""
    if roost_fo_get "$d/finished"; then
      at="${FO_V%% *}"
    else
      roost_fo_get "$d/created" && at="$FO_V"
      socket=""
      roost_fo_get "$d/socket" && socket="$FO_V"
      [ -n "$socket" ] || continue
      if tmux -S "$socket" list-sessions >/dev/null 2>&1; then continue; fi
    fi
    case "$at" in ''|*[!0-9]*) continue ;; esac
    [ $((now - at)) -ge $((days * 86400)) ] || continue
    rm -rf "$d"
  done
  return 0
}

# roost_fo_forget_all -> FO_FORGOT, how many fan-outs `roost forget --all`
# removed, every server's. Only a folder holding this file's `schema` goes.
roost_fo_forget_all() {
  local d
  FO_FORGOT=0
  roost_fo_root || return 0
  [ -d "$FO_TOP" ] || return 0
  for d in "$FO_TOP"/*/f-*; do
    [ -d "$d" ] || continue
    roost_fo_id_ok "${d##*/}" || continue
    roost_fo_get "$d/schema" && [ "$FO_V" = "$ROOST_FANOUT_SCHEMA" ] || continue
    rm -rf "$d"
    rmdir "${d%/*}" 2>/dev/null || true
    FO_FORGOT=$((FO_FORGOT + 1))
  done
  rmdir "$FO_TOP" 2>/dev/null || true
}

# roost_fo_jstr VALUE -> FO_J, VALUE as a JSON string, or null when "".
roost_fo_jstr() {
  if [ -z "$1" ]; then FO_J=null; return 0; fi
  roost_jsonout_encode "$1" || return 1
  FO_J="${ROOST_JSONOUT_STR[0]}"
}

# roost_fo_status_json ID DIR -> FO_DOC, the `fanout status --json` document
# (§5.6), from the last roost_fo_scan of DIR.
roost_fo_status_json() {
  local fid="$1" d="$2" i=0 worker w ws wp won j_w doc sep="" v
  local j_name j_by j_dir j_base j_pane j_rid j_harness j_on j_session j_wt j_branch j_reason
  roost_fo_get "$d/name" || FO_V=""; roost_fo_jstr "$FO_V" || return 1; j_name="$FO_J"
  roost_fo_get "$d/by" || FO_V=""; roost_fo_jstr "$FO_V" || return 1; j_by="$FO_J"
  roost_fo_get "$d/dir" || FO_V=""; roost_fo_jstr "$FO_V" || return 1; j_dir="$FO_J"
  roost_fo_get "$d/base" || FO_V=""; roost_fo_jstr "$FO_V" || return 1; j_base="$FO_J"
  roost_fo_get "$d/created" || FO_V=""; roost_jsonout_int "$FO_V"
  doc="{\"schema\":$ROOST_JSON_SCHEMA,\"command\":\"fanout-status\",\"fanout\":\"$fid\",\"name\":$j_name"
  doc="$doc,\"created\":$ROOST_JSONOUT_INT,\"by\":$j_by"
  if [ -f "$d/sealed" ]; then doc="$doc,\"sealed\":true"; else doc="$doc,\"sealed\":false"; fi
  doc="$doc,\"state\":\"$FO_FSTATE\",\"dir\":$j_dir,\"base\":$j_base"
  doc="$doc,\"counts\":{\"done\":$FO_N_DONE,\"gone\":$FO_N_GONE,\"other\":$FO_N_OTHER},\"workers\":["
  while IFS= read -r worker <&3; do
    [ -n "$worker" ] || continue
    i=$((i + 1))
    w="$d/workers/$worker"
    roost_fo_nth "$FO_L_STATE" "$i"; ws="$FO_NTH"
    roost_fo_nth "$FO_L_PANE" "$i"; wp="$FO_NTH"
    roost_fo_nth "$FO_L_ON" "$i"; won="$FO_NTH"
    roost_fo_mark "$w"
    roost_fo_jstr "$worker" || return 1; j_w="$FO_J"
    roost_fo_jstr "$wp" || return 1; j_pane="$FO_J"
    roost_fo_get "$w/roost_id" || FO_V=""; roost_fo_jstr "$FO_V" || return 1; j_rid="$FO_J"
    roost_fo_get "$w/harness" || FO_V=""; roost_fo_jstr "$FO_V" || return 1; j_harness="$FO_J"
    if [ "$ws" = blocked ]; then roost_fo_jstr "$won" || return 1; j_on="$FO_J"; else j_on=null; fi
    roost_fo_get "$w/session" || FO_V=""; roost_fo_jstr "$FO_V" || return 1; j_session="$FO_J"
    roost_fo_get "$w/worktree" || FO_V=""; roost_fo_jstr "$FO_V" || return 1; j_wt="$FO_J"
    roost_fo_get "$w/branch" || FO_V=""; roost_fo_jstr "$FO_V" || return 1; j_branch="$FO_J"
    j_reason=null
    if [ "$FO_MARK" = gone ]; then roost_fo_jstr "$FO_MARK_WHAT" || return 1; j_reason="$FO_J"; fi
    roost_fo_get "$w/started" || FO_V=""; roost_jsonout_int "$FO_V"; v="$ROOST_JSONOUT_INT"
    doc="$doc$sep{\"worker\":$j_w,\"pane\":$j_pane,\"roost_id\":$j_rid,\"harness\":$j_harness"
    doc="$doc,\"state\":\"$ws\",\"blocked_on\":$j_on,\"session\":$j_session,\"worktree\":$j_wt"
    doc="$doc,\"branch\":$j_branch,\"started\":$v"
    roost_jsonout_int "$FO_MARK_AT"
    doc="$doc,\"finished\":$ROOST_JSONOUT_INT,\"reason\":$j_reason"
    if [ -f "$w/note" ]; then doc="$doc,\"note\":true}"; else doc="$doc,\"note\":false}"; fi
    sep=","
  done 3<<EOF
$FO_L_WORKER
EOF
  FO_DOC="$doc]}"
}

# roost_fo_list_json ID DIR -> FO_DOC, one entry of `fanout list --json`: the
# top-level fields of the status document, without `workers` (§5.6).
roost_fo_list_json() {
  local fid="$1" d="$2" j_name j_by j_dir j_base
  roost_fo_get "$d/name" || FO_V=""; roost_fo_jstr "$FO_V" || return 1; j_name="$FO_J"
  roost_fo_get "$d/by" || FO_V=""; roost_fo_jstr "$FO_V" || return 1; j_by="$FO_J"
  roost_fo_get "$d/dir" || FO_V=""; roost_fo_jstr "$FO_V" || return 1; j_dir="$FO_J"
  roost_fo_get "$d/base" || FO_V=""; roost_fo_jstr "$FO_V" || return 1; j_base="$FO_J"
  roost_fo_get "$d/created" || FO_V=""; roost_jsonout_int "$FO_V"
  FO_DOC="{\"fanout\":\"$fid\",\"name\":$j_name,\"created\":$ROOST_JSONOUT_INT,\"by\":$j_by"
  if [ -f "$d/sealed" ]; then FO_DOC="$FO_DOC,\"sealed\":true"; else FO_DOC="$FO_DOC,\"sealed\":false"; fi
  FO_DOC="$FO_DOC,\"state\":\"$FO_FSTATE\",\"dir\":$j_dir,\"base\":$j_base"
  FO_DOC="$FO_DOC,\"counts\":{\"done\":$FO_N_DONE,\"gone\":$FO_N_GONE,\"other\":$FO_N_OTHER}}"
}

# roost_fo_report WDIR -> FO_SRC (note | reply | ""), FO_TURN (the kept turn,
# or "") and FO_TEXT: the worker's `--note`, else the newest kept reply of its
# pane (§5.1, "glue over read"). The pane's record is found from its live
# pane when the stable ID names one, else from the boot key and %N the
# worker started with, so a closed pane's last reply still reads. No screen
# fallback: a screen is not a report.
roost_fo_report() {
  local w="$1" boot="" pane="" info
  FO_SRC="" FO_TURN="" FO_TEXT=""
  if [ -f "$w/note" ]; then
    FO_TEXT="$(cat "$w/note" 2>/dev/null; printf x)"; FO_TEXT="${FO_TEXT%x}"
    FO_SRC=note
    return 0
  fi
  . "$ROOST_HOME/scripts/lib/roost-record.sh"
  roost_record_root
  [ -n "$ROOST_RECORD_ROOT" ] || return 0
  if [ -n "${FO_PANE:-}" ]; then
    info="$(t display-message -p -t "$FO_PANE" '#{pane_id} #{start_time}-#{pid}' 2>/dev/null || true)"
    if [ "${info%% *}" = "$FO_PANE" ]; then pane="$FO_PANE"; boot="${info#* }"; fi
  fi
  if [ -z "$pane" ]; then
    roost_fo_get "$w/boot" && boot="$FO_V"
    roost_fo_get "$w/tmux_pane" && pane="$FO_V"
  fi
  [ -n "$pane" ] && [ -n "$boot" ] || return 0
  roost_record_pane_dir "$boot" "$pane" || return 0
  roost_record_schema "$ROOST_RECORD_PANE_DIR" || return 0
  roost_record_scan "$ROOST_RECORD_PANE_DIR/replies"
  [ "$ROOST_RECORD_MAX" -gt 0 ] || return 0
  roost_record_turn_file "$ROOST_RECORD_PANE_DIR" "$ROOST_RECORD_MAX"
  roost_record_read "$ROOST_RECORD_FILE" || return 0
  FO_TEXT="$ROOST_RECORD_TEXT"
  FO_TURN="$ROOST_RECORD_MAX"
  FO_SRC=reply
}

# --- the verbs (§5.1) -----------------------------------------------------------
#
# Each roost_fo_cmd_* is one verb, called from bin/roost's `fanout` arm with
# the words after the verb, and returns the verb's exit status. Shared by
# every verb: 0 success; 2 usage, or fan-outs are off; 3 no such fan-out, or
# no such worker in it.

ROOST_FO_USAGE='usage: roost fanout new [--name LABEL] [--cwd DIR] [--worktree [--base REF]] [--from LABEL] [--json]
       roost fanout add [--json] [--no-prompt] ID WORKER TASKFILE CMD...
       roost fanout done [--note TEXT|-] ID WORKER
       roost fanout wait [--json] ID [T]
       roost fanout read [--json] ID [WORKER]
       roost fanout status [--json] ID
       roost fanout list [--by LABEL] [--open] [--json]
       roost fanout forget ID | --done'

# roost_fo_usage — the usage text on stderr; the caller returns 2.
roost_fo_usage() { printf '%s\n' "$ROOST_FO_USAGE" >&2; }

# roost_fo_on VERB -> 0 when fan-outs are on, with FO_TOP and FO_ROOT set;
# else one line and 2 (§5.2: ROOST_FANOUT_DIR="" is the off switch).
roost_fo_on() {
  roost_fo_root && return 0
  roost_fo_say "$1" "fan-outs are off — ROOST_FANOUT_DIR is set to \"\" (or is not an absolute path), or HOME is unset"
  return 2
}

# roost_fo_jget DOC KEY -> FO_JV, the plain string value of "KEY":"..." in a
# document roost printed, or "" when it is null, missing, or holds an escape.
# Only for `spawn --json`'s own keys, whose values roost made.
roost_fo_jget() {
  local v
  FO_JV=""
  case "$1" in *"\"$2\":\""*) ;; *) return 1 ;; esac
  v="${1#*\"$2\":\"}"
  v="${v%%\"*}"
  case "$v" in *\\*) return 1 ;; esac
  FO_JV="$v"
}

# roost_fo_cmd_new [--name LABEL] [--cwd DIR] [--worktree [--base REF]]
#   [--from LABEL] [--json] -> the new fan-out's ID on stdout (§5.1, §5.3).
#
# The directory is fixed here, once: every worker starts in it, whoever runs
# `add`. With --worktree the base is resolved here too, once, the way
# `spawn --worktree` resolves it (§4.3, scripts/lib/roost-worktree.sh), so
# a fan-out fetches once and every worker of a best-of-N starts from the same
# commit (M6). Part 1's exits 20, 21 and 24 pass through; nothing is made
# before they are known.
roost_fo_cmd_new() {
  local name="" cwd="" wt=0 base="" base_given=0 from="" json=0 dir by fid tries=0 sock rc d
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --name|--cwd|--base|--from)
        if [ "$#" -lt 2 ] || [ -z "$2" ]; then
          roost_fo_say new "$1 needs a value"; roost_fo_usage; return 2
        fi
        case "$1" in
          --name) name="$2" ;;
          --cwd) cwd="$2" ;;
          --base) base="$2"; base_given=1 ;;
          --from) from="$2" ;;
        esac
        shift 2 ;;
      --worktree) wt=1; shift ;;
      --json) json=1; shift ;;
      *) roost_fo_say new "unknown word '$1'"; roost_fo_usage; return 2 ;;
    esac
  done
  if [ "$base_given" = 1 ] && [ "$wt" = 0 ]; then
    roost_fo_say new "--base needs --worktree"; return 2
  fi
  # The label rule `send --from` has (#56): `list` prints these one per line,
  # and `by` becomes the sent_by of every worker's first turn.
  if [ -n "$name" ] && ! roost_fo_label_ok "$name"; then
    roost_fo_say new "--name needs one word of at most 64 bytes, with no space or control character and not beginning with a dash"
    return 2
  fi
  if [ -n "$from" ] && ! roost_fo_label_ok "$from"; then
    roost_fo_say new "--from needs one word of at most 64 bytes, with no space or control character and not beginning with a dash"
    return 2
  fi
  roost_fo_on new || return 2
  if [ -n "$cwd" ]; then
    dir="$(cd -- "$cwd" 2>/dev/null && pwd)" || dir=""
    if [ -z "$dir" ]; then roost_fo_say new "--cwd '$cwd' is not a directory"; return 2; fi
  else
    dir="$PWD"
  fi
  ROOST_WT_BASE="" ROOST_WT_BASE_COMMIT=""
  if [ "$wt" = 1 ]; then
    . "$ROOST_HOME/scripts/lib/roost-worktree.sh"
    rc=0
    roost_wt_repo "fanout new" "$dir" || rc=$?
    [ "$rc" = 0 ] || return "$rc"
    roost_wt_base "fanout new" "$dir" "$base" "$base_given" || rc=$?
    # The private ref of §4.3 goes now, on every way out: the commit is
    # what is kept, in the manifest, and every `add` hands it to spawn as
    # --base, which needs no fetch and no ref.
    roost_wt_drop_tmpref "$dir"
    [ "$rc" = 0 ] || return "$rc"
  fi
  if [ -n "$from" ]; then
    roost_fo_canon "$from"; by="$FO_LABEL"
  else
    roost_fo_caller; by="$FO_CALLER"
  fi
  sock=""
  if server_running; then sock="$(t display-message -p '#{socket_path}' 2>/dev/null || true)"; fi
  if [ -z "$sock" ] && [ "$_SOCKET_FLAG" = -S ]; then sock="$SOCKET"; fi
  # 0700 on the folders this makes, the kept records' rule: a manifest holds
  # tasks and an agent's reports.
  if [ ! -d "$FO_ROOT" ]; then
    ( umask 077; mkdir -p "$FO_ROOT" ) 2>/dev/null || { roost_fo_say new "could not make '$FO_ROOT'"; return 1; }
  fi
  # mkdir is the claim: two `new`s that draw one ID cannot both have it.
  while :; do
    roost_fo_draw 6 || { roost_fo_say new "could not read /dev/urandom"; return 1; }
    fid="f-${FO_DRAW:0:3}-${FO_DRAW:3:3}"
    if ( umask 077; mkdir "$FO_ROOT/$fid" ) 2>/dev/null; then break; fi
    tries=$((tries + 1))
    if [ "$tries" -ge 5 ]; then roost_fo_say new "could not claim a fan-out ID under '$FO_ROOT'"; return 1; fi
  done
  d="$FO_ROOT/$fid"
  rc=0
  roost_fo_put "$d/created" "$(date +%s)
" || rc=1
  roost_fo_put "$d/by" "$by
" || rc=1
  if [ -n "$name" ]; then roost_fo_put "$d/name" "$name
" || rc=1; fi
  roost_fo_put "$d/dir" "$dir
" || rc=1
  if [ -n "$sock" ]; then roost_fo_put "$d/socket" "$sock
" || rc=1; fi
  if [ "$wt" = 1 ]; then
    roost_fo_put "$d/worktree" "$ROOST_WT_BASE
" || rc=1
    roost_fo_put "$d/base" "$ROOST_WT_BASE_COMMIT
" || rc=1
  fi
  mkdir "$d/workers" 2>/dev/null || rc=1
  # schema LAST: until it is there, every reader passes this folder by.
  if [ "$rc" = 0 ]; then roost_fo_put "$d/schema" "$ROOST_FANOUT_SCHEMA
" || rc=1; fi
  if [ "$rc" = 1 ]; then
    rm -rf "$d"
    roost_fo_say new "could not write the fan-out under '$FO_ROOT'"
    return 1
  fi
  roost_fo_sweep
  roost_fo_event fanout-new "" "" adding "$fid"
  if [ "$json" = 1 ]; then
    . "$ROOST_HOME/scripts/lib/roost-jsonout.sh"
    roost_jsonout_emit fanout-new fanout s "$fid" name z "$name" by s "$by" dir s "$dir" \
      worktree b "$wt" base z "$ROOST_WT_BASE_COMMIT" || roost_jsonout_fail "fanout new"
    return 0
  fi
  printf '%s\n' "$fid"
}

# Spawn hands the measured brief straight to the harness. Its process
# may still be starting, so the launch itself is the evidence here. No
# predicted turn link: the first working hook would immediately drop it.
roost_fo_message() {
  local pane="$1" id="$2" label="$3" prompt="$4" dir="$5" sock="$6"
  local source="" origin="" session save
  [ -n "$id" ] || return 1
  case "$label" in
    pane:p-*) if roost_pane_id_find t "${label#pane:}"; then source="$ROOST_PANE_ID_PANE"; fi ;;
    pane:%*) if [[ "${label#pane:}" =~ ^%[0-9]+$ ]]; then source="${label#pane:}"; fi ;;
  esac
  if [ -n "$source" ]; then origin="$(t display-message -pt "$source" '#{session_name}' || true)"; fi
  session="$(t display-message -pt "$pane" '#{session_name}')" || return 1
  save="$(t show-options -pqv -t "$pane" @roost-save-messages)" || return 1
  if [ -z "$save" ]; then save="$(t show-options -sqv @roost-save-messages)" || return 1; fi
  if [ -z "$save" ]; then save="$(t show-options -gqv @roost-save-messages)" || return 1; fi
  roost_message_put "$dir" "$sock" "$label" "$origin" "$id" "$session" none 0 "$prompt" "$save"
}

# roost_fo_cmd_add [--json] [--no-prompt] ID WORKER TASKFILE CMD... (§5.3).
#
# Exits: 3 no such fan-out; 4 it is sealed; 5 the worker name is taken; 8 a
# harness with no measured first-prompt form, and no --no-prompt; Part 1's
# 1 and 20 to 25 (and its usage 2) pass through from spawn. If a step after
# the claim fails, the worker's folder is removed so the name is free again.
roost_fo_cmd_add() {
  local json=0 noprompt=0 fid worker task d w harness=none form="" prompt sess="" has_name=0 prev a
  local cmd_q="" out rc dir="" base="" pane rid wtpath branch boot label info first
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --json) json=1; shift ;;
      --no-prompt) noprompt=1; shift ;;
      *) break ;;
    esac
  done
  if [ "$#" -lt 3 ] || { [ "$#" -lt 4 ] && [ "$noprompt" = 0 ]; }; then
    roost_fo_usage; return 2
  fi
  fid="$1" worker="$2" task="$3"; shift 3
  roost_fo_on add || return 2
  roost_fo_load add "$fid" || return 3
  d="$FO_DIR"
  if [ -f "$d/sealed" ]; then
    roost_fo_say add "'$fid' is sealed: its first \`roost fanout wait\` has run, and the set of workers is fixed"
    return 4
  fi
  if ! roost_fo_name_ok "$worker"; then
    roost_fo_say add "WORKER may hold only A-Z a-z 0-9 . _ - and must not begin with '.' or '-': it goes into the worker's done line as one shell word"
    return 2
  fi
  if [ ! -f "$task" ] || [ ! -r "$task" ]; then
    roost_fo_say add "TASKFILE '$task' is not a readable file"
    return 2
  fi
  # The harness: the base name of CMD's first word. A wrapper (`env X=1
  # claude`) is not matched; --no-prompt starts it as handed.
  if [ "$noprompt" = 0 ]; then
    first="${1##*/}"
    [ -n "$(type -t roost_adapter_first_prompt)" ] || . "$ROOST_HOME/scripts/lib/roost-adapters.sh"
    if ! roost_adapter_first_prompt "$first"; then
      roost_fo_say add "'$first' has no measured first-prompt form; start it with --no-prompt, and run \`roost fanout done $fid $worker\` for it"
      return 8
    fi
    harness="$first" form="$ROOST_FIRST_PROMPT_FORM"
  fi
  w="$d/workers/$worker"
  # mkdir is the claim (§5.3 step 2): two `add`s cannot both take one name.
  if ! ( umask 077; mkdir "$w" ) 2>/dev/null; then
    roost_fo_say add "'$fid' already has a worker named '$worker'"
    return 5
  fi
  roost_fo_put "$w/claimed" "$(date +%s)
" || true
  # A `wait` may have sealed it between the check above and the claim. The
  # claim is taken back: "done means all" needs a fixed "all".
  if [ -f "$d/sealed" ]; then
    rm -rf "$w"
    roost_fo_say add "'$fid' is sealed: its first \`roost fanout wait\` has run, and the set of workers is fixed"
    return 4
  fi
  if ! cp -- "$task" "$w/task.md" 2>/dev/null; then
    rm -rf "$w"
    roost_fo_say add "could not copy TASKFILE '$task'"
    return 1
  fi
  for a in "$@"; do cmd_q="$cmd_q${cmd_q:+ }$(roost_sq "$a")"; done
  # The first prompt goes on the command line, in the form the harness takes
  # (scripts/lib/roost-adapters.sh, ROOST_FIRST_PROMPTS), never through
  # `send`: §5.3 says why.
  if [ "$noprompt" = 0 ]; then
    # The done line carries the worker's report as its note. A worker runs
    # it as a tool call INSIDE its turn, so `wait` ends at once, before the
    # turn ends and before any reply is kept: without a note, `read` straight
    # after `wait` would find no report at all. The note goes through stdin
    # in a QUOTED heredoc (`--note -` ... <<'ROOST_REPORT_END'), not `--note
    # 'TEXT'`: a report is free text, and one apostrophe ("it's done") breaks
    # a single-quoted argument, or a `$` or backtick in a double-quoted one
    # runs as shell. In a quoted heredoc every character stays as typed, and
    # an agent only has to end the body with a line that is exactly the
    # delimiter. The delimiter is ROOST_REPORT_END, a word nobody writes by
    # accident: with a plain word such as REPORT, a report line that is just
    # that word ended the heredoc early, and the rest of the report ran as
    # shell commands. The line ends the prompt, so it is the last thing the
    # agent reads.
    prompt="Read $w/task.md and follow it. When you have finished, run this, with your report as the heredoc's body (quoted, so no quote or \$ in it can break the command), and end the body with a line that is exactly ROOST_REPORT_END: roost fanout done --note - $fid $worker <<'ROOST_REPORT_END'"
    if [ "$harness" = claude ]; then
      # roost chooses the session id, so the manifest knows it before the
      # agent starts (M4), unless CMD chose one; and a name that is unique on
      # this machine, so Claude does not rename it.
      prev=""
      for a in "$@"; do
        [ "$prev" != --session-id ] || sess="$a"
        case "$a" in
          --session-id=*) sess="${a#*=}" ;;
          --name|--name=*) has_name=1 ;;
        esac
        prev="$a"
      done
      if [ -z "$sess" ]; then
        if ! roost_fo_uuid; then rm -rf "$w"; roost_fo_say add "could not read /dev/urandom"; return 1; fi
        sess="$FO_UUID"
        set -- "$@" --session-id "$sess"
      fi
      [ "$has_name" = 1 ] || set -- "$@" --name "$fid-$worker"
    fi
    case "$form" in
      arg) set -- "$@" "$prompt" ;;
      flag\ *) set -- "$@" "${form#flag }" "$prompt" ;;
    esac
  fi
  roost_fo_get "$d/dir" && dir="$FO_V"
  if [ -f "$d/worktree" ]; then
    roost_fo_get "$d/base" && base="$FO_V"
    set -- --worktree --base "$base" --json "$worker" "$@"
  else
    set -- --json "$worker" "$@"
  fi
  # Spawn through Part 1, as its own process: its EXIT trap, which undoes a
  # worktree whose pane could not be made, is then its own and not this
  # one's. ROOST_SOCKET pins the server this call resolved, whichever way.
  # The worker may submit before spawn returns. Establish the cutoff
  # before launching it, also when this worker opts out of keeping text.
  local since_ok=1
  . "$ROOST_HOME/scripts/lib/roost-record.sh"
  . "$ROOST_HOME/scripts/lib/roost-message.sh"
  roost_record_root
  if [ -n "$ROOST_RECORD_ROOT" ]; then roost_message_since 2>/dev/null || since_ok=0; fi
  rc=0
  out="$(ROOST_SOCKET="$SOCKET" "$ROOST_HOME/bin/roost" spawn --cwd "$dir" "$@")" || rc=$?
  if [ "$rc" != 0 ]; then
    rm -rf "$w"
    return "$rc"
  fi
  roost_fo_jget "$out" pane || true
  pane="$FO_JV"
  case "$pane" in
    %[0-9]*) ;;
    *) rm -rf "$w"; roost_fo_say add "spawn printed no pane"; return 1 ;;
  esac
  roost_fo_jget "$out" roost_id || true; rid="$FO_JV"
  roost_fo_jget "$out" worktree || true; wtpath="$FO_JV"
  roost_fo_jget "$out" branch || true; branch="$FO_JV"
  boot="$(t display-message -p -t "$pane" '#{pane_id} #{start_time}-#{pid}' 2>/dev/null || true)"
  case "$boot" in
    "$pane "*) boot="${boot#* }" ;;
    *) boot="$(t display-message -p '#{start_time}-#{pid}' 2>/dev/null || true)" ;;
  esac
  # The first turn's sent_by (#56), what `send --from` writes: the fan-out's
  # `by`, a pane address spelled `pane:p-…` as send spells it. Fails soft, as
  # send's does.
  label=human
  if roost_fo_get "$d/by"; then label="$FO_V"; fi
  if roost_pane_id_parse "$label"; then label="pane:$ROOST_PANE_ID"; fi
  if record_for "$pane" "$pane" && [ "$RF_LIVE" = 1 ]; then
    case "$RF_STATE" in
      0|1)
        info="$(t display-message -p '#{socket_path}' 2>/dev/null || true)"
        if [ "$since_ok" = 1 ]; then
          roost_record_put_turn_field "$RF_DIR" 1 sent_by "$label" "$info" || true
        fi
        if [ "$noprompt" = 0 ]; then
          roost_fo_message "$pane" "$rid" "$label" "$prompt" "$RF_DIR" "$info" 2>/dev/null || true
        fi ;;
    esac
  fi
  roost_message_clean 2>/dev/null || true
  if [ -n "$rid" ]; then roost_fo_put "$w/roost_id" "$rid
" || true; fi
  roost_fo_put "$w/tmux_pane" "$pane
" || true
  if [ -n "$boot" ]; then roost_fo_put "$w/boot" "$boot
" || true; fi
  if [ -n "$cmd_q" ]; then roost_fo_put "$w/cmd" "$cmd_q
" || true; fi
  roost_fo_put "$w/harness" "$harness
" || true
  if [ -n "$sess" ]; then roost_fo_put "$w/session" "$sess
" || true; fi
  if [ -n "$wtpath" ]; then roost_fo_put "$w/worktree" "$wtpath
" || true; fi
  if [ -n "$branch" ]; then roost_fo_put "$w/branch" "$branch
" || true; fi
  roost_fo_put "$w/started" "$(date +%s)
" || true
  roost_fo_event fanout-add "$pane" "" unbadged "$fid $worker" "$sess"
  if [ "$json" = 1 ]; then
    . "$ROOST_HOME/scripts/lib/roost-jsonout.sh"
    roost_jsonout_emit fanout-add fanout s "$fid" worker s "$worker" pane s "$pane" roost_id z "$rid" \
      harness s "$harness" session z "$sess" worktree z "$wtpath" branch z "$branch" \
      || roost_jsonout_fail "fanout add"
    return 0
  fi
  if [ -n "$wtpath" ]; then printf '%s %s\n' "$pane" "$wtpath"; else printf '%s\n' "$pane"; fi
}

# roost_fo_cmd_done [--note TEXT|-] ID WORKER (§5.4, decision 7). The marker
# is written with link(2): the first writer wins, and a second exits 6
# ("already done" or "already gone") and changes nothing. Anyone may run it.
# Explicit arguments, never $TMUX_PANE: a codex worker's tool commands can
# run with another codex pane's environment (#145). `by` is the caller as
# `send` names a sender (decided while building), which is a label and not a
# proof.
roost_fo_cmd_done() {
  local fid worker w by now from
  FO_NOTE_SET=0 FO_NOTE=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --note)
        [ "$#" -ge 2 ] || { roost_fo_usage; return 2; }
        FO_NOTE_SET=1
        if [ "$2" = - ]; then
          FO_NOTE="$(cat; printf x)"; FO_NOTE="${FO_NOTE%x}"
        else
          FO_NOTE="$2"
          case "$FO_NOTE" in *$'\n') ;; *) FO_NOTE="$FO_NOTE
" ;; esac
        fi
        shift 2 ;;
      *) break ;;
    esac
  done
  # An empty note, or one of only whitespace (`--note -` with nothing on
  # stdin), is not written: `read` goes by whether the note file exists, so
  # an empty one would print a blank report and hide the worker's kept
  # reply. With none written, `read` falls back as if no note was given.
  case "$FO_NOTE" in
    *[![:space:]]*) ;;
    *) FO_NOTE_SET=0 FO_NOTE="" ;;
  esac
  [ "$#" = 2 ] || { roost_fo_usage; return 2; }
  fid="$1" worker="$2"
  roost_fo_on done || return 2
  roost_fo_load done "$fid" || return 3
  w="$FO_DIR/workers/$worker"
  if ! roost_fo_name_ok "$worker" || [ ! -d "$w" ]; then
    roost_fo_say done "'$fid' has no worker named '$worker'"
    return 3
  fi
  roost_fo_caller; by="$FO_CALLER"
  FO_SERVER_UP=0
  if server_running; then FO_SERVER_UP=1; fi
  roost_fo_look "$w"
  if [ -n "$FO_MARK" ]; then
    roost_fo_say done "'$worker' is already $FO_MARK"
    return 6
  fi
  from="$FO_STATE"
  now="$(date +%s)"
  if ! roost_fo_end "$w" done "$now $by"; then
    roost_fo_say done "'$worker' is already $FO_MARK"
    return 6
  fi
  roost_fo_ev_who "$w"
  roost_fo_event fanout-done "$FO_EV_PANE" "$from" done "$fid $worker" "$FO_EV_SESSION"
  return 0
}

# roost_fo_print_status ID DIR — the plain status of one fan-out, for people,
# from the last roost_fo_scan. May change; --json is the contract.
roost_fo_print_status() {
  local fid="$1" d="$2" i=0 worker ws wp won extra
  roost_fo_get "$d/name" || FO_V=""
  printf '%s  %s  %s done · %s gone · %s other%s\n' "$fid" "$FO_FSTATE" "$FO_N_DONE" "$FO_N_GONE" "$FO_N_OTHER" "${FO_V:+  $FO_V}"
  while IFS= read -r worker <&3; do
    [ -n "$worker" ] || continue
    i=$((i + 1))
    roost_fo_nth "$FO_L_STATE" "$i"; ws="$FO_NTH"
    roost_fo_nth "$FO_L_PANE" "$i"; wp="$FO_NTH"
    roost_fo_nth "$FO_L_ON" "$i"; won="$FO_NTH"
    roost_fo_mark "$d/workers/$worker"
    extra=""
    case "$ws" in
      blocked) extra="${won:+  $won}" ;;
      gone)
        extra="  $FO_MARK_WHAT"
        if [ -n "$wp" ]; then extra="$extra (pane is back)"; fi ;;
      idle) extra="  its turn ended without \`roost fanout done\`" ;;
      asking) extra="  its turn ended on a question: answer it with \`roost send ${wp:-PANE}\`" ;;
    esac
    roost_fo_get "$d/workers/$worker/branch" || FO_V=""
    printf '  %-12s %-10s %-6s%s%s\n' "$worker" "$ws" "${wp:--}" "${FO_V:+  $FO_V}" "$extra"
  done 3<<WORKERS
$FO_L_WORKER
WORKERS
}

# roost_fo_cmd_status [--json] ID (§5.6). Writes `gone` markers as `wait`
# does (§5.4).
roost_fo_cmd_status() {
  local json=0
  if [ "${1:-}" = --json ]; then json=1; shift; fi
  [ "$#" = 1 ] || { roost_fo_usage; return 2; }
  roost_fo_on status || return 2
  roost_fo_load status "$1" || return 3
  roost_fo_scan "$1" "$FO_DIR" 1
  if [ "$json" = 1 ]; then
    . "$ROOST_HOME/scripts/lib/roost-jsonout.sh"
    roost_fo_status_json "$1" "$FO_DIR" || roost_jsonout_fail "fanout status"
    printf '%s\n' "$FO_DOC"
    return 0
  fi
  roost_fo_print_status "$1" "$FO_DIR"
}

# roost_fo_cmd_wait [--json] ID [T] — the barrier (§5.5).
#
# The first `wait` seals the fan-out. Then, every second, each worker with no
# marker is checked for `gone`, and the wait ends when every worker has a
# `done` or a `gone` marker. It keeps nothing in memory that matters: a second
# waiter -- the same coordinator after a restart, another agent, a board --
# reads the same folder and gets the same answer. Bounded by the clock, never
# by a count of turns round the loop.
#
# Exits: 0 every worker done; 7 every worker done or gone, at least one gone;
# 6 a worker is asking (below); 1 the timeout T passed (markers so far are
# kept); 2 usage or off; 3 no such fan-out. --json prints the status document
# on 0, 7, 6 and 1.
#
# A WORKER THAT ASKS (#345) ends the wait EARLY. Its turn ended on a question
# to the person, so it has not run `roost fanout done` and will not until it
# is answered: waiting on would hang the coordinator in silence until T.
# So the wait returns 6 the first time it sees one, after one line per
# asking worker naming it and its pane, and the coordinator answers (`roost
# send`), or asks its own person, and waits again: the fan-out is sealed, and
# a second wait reads the same folder. 6 is not a code `wait` used before.
roost_fo_cmd_wait() {
  local json=0 fid timeout=0 start now d i worker ws won seen=" " key down_said=0 rc none_said=0 asking
  if [ "${1:-}" = --json ]; then json=1; shift; fi
  [ "$#" -ge 1 ] && [ "$#" -le 2 ] || { roost_fo_usage; return 2; }
  fid="$1"
  if [ "$#" = 2 ]; then
    # wait-done's rule (#66): a whole number of seconds, leading zeros
    # dropped, at most 15 digits.
    timeout="$2"
    case "$timeout" in
      ''|*[!0-9]*) timeout=bad ;;
      *) timeout="${timeout#"${timeout%%[!0]*}"}"; timeout="${timeout:-0}"
         [ "${#timeout}" -le 15 ] || timeout=bad ;;
    esac
    if [ "$timeout" = bad ]; then
      roost_fo_say wait "T must be a whole number of seconds, got '$2'"
      return 2
    fi
  fi
  roost_fo_on wait || return 2
  roost_fo_load wait "$fid" || return 3
  d="$FO_DIR"
  roost_fo_put "$d/sealed" "$(date +%s)
" || true
  start="$(date +%s)"
  while :; do
    roost_fo_scan "$fid" "$d" 1
    if [ "$FO_N" = 0 ] && [ "$none_said" = 0 ]; then
      none_said=1
      roost_fo_say wait "'$fid' has no workers, so it is done"
    fi
    # One line the first time a worker needs someone (§5.5), so a coordinator
    # never waits without a word on a worker that is blocked, idle or in
    # error.
    i=0 asking=""
    while IFS= read -r worker <&3; do
      [ -n "$worker" ] || continue
      i=$((i + 1))
      roost_fo_nth "$FO_L_STATE" "$i"; ws="$FO_NTH"
      if [ "$ws" = asking ]; then
        roost_fo_nth "$FO_L_PANE" "$i"
        roost_fo_say wait "worker '$worker' is asking: its turn ended on a question; answer it with \`roost send ${FO_NTH:-its pane}\`, then wait again"
        asking="$asking $worker"
        continue
      fi
      case "$ws" in blocked|idle|error) ;; *) continue ;; esac
      key="$worker:$ws"
      case "$seen" in *" $key "*) continue ;; esac
      seen="$seen$key "
      case "$ws" in
        blocked)
          roost_fo_nth "$FO_L_ON" "$i"; won="$FO_NTH"
          roost_fo_say wait "worker '$worker' is blocked${won:+: $won}" ;;
        idle) roost_fo_say wait "worker '$worker' is idle: its turn ended without \`roost fanout done $fid $worker\`" ;;
        error) roost_fo_say wait "worker '$worker' is in error: its last turn failed" ;;
      esac
    done 3<<WORKERS
$FO_L_WORKER
WORKERS
    if [ "$FO_SERVER_UP" = 0 ] && [ "$down_said" = 0 ]; then
      down_said=1
      roost_fo_say wait "the server is not running: no worker can be called gone until it is back"
    fi
    rc=""
    if [ "$FO_FSTATE" = done ]; then
      rc=0
      [ "$FO_N_GONE" = 0 ] || rc=7
    elif [ -n "$asking" ]; then
      rc=6
    else
      now="$(date +%s)"
      if [ "$timeout" -gt 0 ] && [ $((now - start)) -ge "$timeout" ]; then
        roost_fo_say wait "timed out after ${timeout}s: $FO_N_DONE done, $FO_N_GONE gone, $FO_N_OTHER still running; the markers so far are kept"
        rc=1
      fi
    fi
    if [ -n "$rc" ]; then
      if [ "$json" = 1 ]; then
        . "$ROOST_HOME/scripts/lib/roost-jsonout.sh"
        roost_fo_status_json "$fid" "$d" || roost_jsonout_fail "fanout wait"
        printf '%s\n' "$FO_DOC"
      fi
      return "$rc"
    fi
    sleep 1
  done
}

# roost_fo_cmd_read [--json] ID [WORKER] — each worker's report: its
# `--note`, else the newest kept reply (§5.1). With WORKER, the text alone
# (exit 1 when there is none, and one line saying so); without, every worker
# under a heading.
roost_fo_cmd_read() {
  local json=0 fid one="" d worker i=0 ws doc sep="" j_w j_t j_src lossy
  if [ "${1:-}" = --json ]; then json=1; shift; fi
  [ "$#" -ge 1 ] && [ "$#" -le 2 ] || { roost_fo_usage; return 2; }
  fid="$1"; one="${2:-}"
  roost_fo_on read || return 2
  roost_fo_load read "$fid" || return 3
  d="$FO_DIR"
  if [ -n "$one" ] && { ! roost_fo_name_ok "$one" || [ ! -d "$d/workers/$one" ]; }; then
    roost_fo_say read "'$fid' has no worker named '$one'"
    return 3
  fi
  roost_fo_scan "$fid" "$d" 0
  if [ "$json" = 1 ]; then . "$ROOST_HOME/scripts/lib/roost-jsonout.sh"; fi
  doc="{\"schema\":$ROOST_JSON_SCHEMA,\"command\":\"fanout-read\",\"fanout\":\"$fid\",\"workers\":["
  while IFS= read -r worker <&3; do
    [ -n "$worker" ] || continue
    i=$((i + 1))
    if [ -n "$one" ] && [ "$worker" != "$one" ]; then continue; fi
    roost_fo_nth "$FO_L_STATE" "$i"; ws="$FO_NTH"
    roost_fo_nth "$FO_L_PANE" "$i"; FO_PANE="$FO_NTH"
    roost_fo_report "$d/workers/$worker"
    if [ "$json" = 1 ]; then
      roost_jsonout_encode "$worker" "$FO_TEXT" || roost_jsonout_fail "fanout read"
      j_w="${ROOST_JSONOUT_STR[0]}"; j_t="${ROOST_JSONOUT_STR[1]}"
      lossy=false
      if [ "${ROOST_JSONOUT_LOSSY:1:1}" = 1 ]; then lossy=true; fi
      j_src=null
      if [ -n "$FO_SRC" ]; then j_src="\"$FO_SRC\""; else j_t=null; lossy=false; fi
      roost_jsonout_int "$FO_TURN"
      doc="$doc$sep{\"worker\":$j_w,\"state\":\"$ws\",\"source\":$j_src,\"turn\":$ROOST_JSONOUT_INT,\"text\":$j_t,\"lossy\":$lossy}"
      sep=","
      continue
    fi
    if [ -n "$one" ]; then
      if [ -z "$FO_SRC" ]; then
        roost_fo_say read "'$worker' ($ws) has no note and no kept reply yet"
        return 1
      fi
      printf '%s\n' "${FO_TEXT%$'\n'}"
      continue
    fi
    case "$FO_SRC" in
      note) printf '== %s (%s) — note\n' "$worker" "$ws" ;;
      reply) printf '== %s (%s) — reply, turn %s\n' "$worker" "$ws" "$FO_TURN" ;;
      *) printf '== %s (%s) — no report yet\n\n' "$worker" "$ws"; continue ;;
    esac
    printf '%s\n\n' "${FO_TEXT%$'\n'}"
  done 3<<WORKERS
$FO_L_WORKER
WORKERS
  if [ "$json" = 1 ]; then printf '%s]}\n' "$doc"; fi
  return 0
}

# roost_fo_cmd_list [--by LABEL] [--open] [--json] — every fan-out on this
# server, oldest first (§5.6). Reads only: no gone marker is written here.
# --by compares labels spelled the one way (roost_fo_canon), so
# `--by "$(roost whoami)"` finds what that pane made.
roost_fo_cmd_list() {
  local by="" open=0 json=0 d fid c rows row doc="" sep="" by_v
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --by)
        if [ "$#" -lt 2 ] || [ -z "$2" ]; then roost_fo_usage; return 2; fi
        roost_fo_canon "$2"; by="$FO_LABEL"; shift 2 ;;
      --open) open=1; shift ;;
      --json) json=1; shift ;;
      *) roost_fo_usage; return 2 ;;
    esac
  done
  roost_fo_on list || return 2
  rows=""
  for d in "$FO_ROOT"/f-*; do
    [ -d "$d" ] || continue
    fid="${d##*/}"
    roost_fo_id_ok "$fid" || continue
    roost_fo_get "$d/schema" && [ "$FO_V" = "$ROOST_FANOUT_SCHEMA" ] || continue
    roost_fo_get "$d/created" || FO_V=0
    c="$FO_V"; case "$c" in ''|*[!0-9]*) c=0 ;; esac
    rows="$rows$c $fid
"
  done
  rows="$(printf '%s' "$rows" | sort -n)"
  if [ "$json" = 1 ]; then . "$ROOST_HOME/scripts/lib/roost-jsonout.sh"; doc="["; fi
  while IFS= read -r row <&3; do
    [ -n "$row" ] || continue
    fid="${row#* }"; d="$FO_ROOT/$fid"
    if [ -n "$by" ]; then
      roost_fo_get "$d/by" || FO_V=""
      roost_fo_canon "$FO_V"
      [ "$FO_LABEL" = "$by" ] || continue
    fi
    roost_fo_scan "$fid" "$d" 0
    if [ "$open" = 1 ] && [ "$FO_FSTATE" = done ]; then continue; fi
    if [ "$json" = 1 ]; then
      roost_fo_list_json "$fid" "$d" || roost_jsonout_fail "fanout list"
      doc="$doc$sep$FO_DOC"; sep=","
      continue
    fi
    roost_fo_get "$d/by" || FO_V=""
    by_v="$FO_V"
    roost_fo_get "$d/name" || FO_V=""
    printf '%s  %-7s  %s done · %s gone · %s other  by %s%s\n' "$fid" "$FO_FSTATE" \
      "$FO_N_DONE" "$FO_N_GONE" "$FO_N_OTHER" "$by_v" "${FO_V:+  $FO_V}"
  done 3<<ROWS
$rows
ROWS
  if [ "$json" = 1 ]; then printf '%s]\n' "$doc"; fi
  return 0
}

# roost_fo_cmd_forget ID | --done — delete fan-outs (§5.1): one, or every
# finished one on this server. Only the manifest: never a worker's pane,
# worktree or branch.
roost_fo_cmd_forget() {
  local d fid n=0
  [ "$#" = 1 ] || { roost_fo_usage; return 2; }
  roost_fo_on forget || return 2
  if [ "$1" = --done ]; then
    for d in "$FO_ROOT"/f-*; do
      [ -d "$d" ] || continue
      fid="${d##*/}"
      roost_fo_id_ok "$fid" || continue
      roost_fo_get "$d/schema" && [ "$FO_V" = "$ROOST_FANOUT_SCHEMA" ] || continue
      roost_fo_scan "$fid" "$d" 0
      [ "$FO_FSTATE" = done ] || continue
      rm -rf "$d"
      n=$((n + 1))
    done
    if [ "$n" = 1 ]; then
      printf 'roost fanout forget: removed 1 finished fan-out\n'
    else
      printf 'roost fanout forget: removed %s finished fan-outs\n' "$n"
    fi
    return 0
  fi
  case "$1" in -*) roost_fo_usage; return 2 ;; esac
  roost_fo_load forget "$1" || return 3
  rm -rf "$FO_DIR"
  printf 'roost fanout forget: removed %s\n' "$1"
}
