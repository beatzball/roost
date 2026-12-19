# roost-targets.sh — where the tabs and panes are, in cells, for `roost targets`
# (#378).
#
# Sourced inside the `targets` branch of bin/roost and nowhere else, with the
# `roost_targets_*` prefix. Uses bin/roost's own `t` wrapper, so the socket rule
# stays in one place.
#
# tmux keeps the place of every tab for its own mouse, and tells nobody: there
# is no format for it. So the places are worked out again here by tmux's rule.
# The widths are tmux's own (`#{w:}`), never counted here, because a badge glyph
# is one cell or two by tmux's table and not by ours.
#
# NO LETTER IS BETTER THAN A WRONG ONE. What is printed here gets clicked. When
# a place cannot be known, its line is left out and stderr says why.
#
# `t -u`, always: a click tool runs this from launchd, with no locale, and tmux
# turns every tab and non-ASCII byte into `_` for a client that is not UTF-8
# (measured on 3.4, 3.6 and 3.7c; see roost-jsonout.sh).

# roost_targets_client -> RT_CLIENT, the client that has focus, or exit 1.
# Every roost window the person has open is a client, and tmux marks the focused
# one, because tmux/roost.conf turns focus-events on. More than one can carry the
# mark when a terminal was killed rather than closed, so the last one used wins.
roost_targets_client() {
  local act name flags best=-1
  RT_CLIENT=""
  while IFS='|' read -r act flags name; do
    case ",$flags," in *,focused,*) ;; *) continue ;; esac
    if [ "$act" -gt "$best" ]; then best="$act" RT_CLIENT="$name"; fi
  done < <(t -u list-clients -F '#{client_activity}|#{client_flags}|#{client_name}' 2>/dev/null)
  [ -n "$RT_CLIENT" ]
}

# roost_targets_ask FORMAT -> what tmux says FORMAT is for RT_CLIENT. -t as well
# as -c: -c alone leaves the session to tmux's guess.
roost_targets_ask() { t -u display-message -p -c "$RT_CLIENT" -t "$RT_SESSION:" "$1" 2>/dev/null; }

# roost_targets_load -> the client's size, its cell size in pixels, the window's
# offset in it and the status line's settings. Exit 1 when the client is gone.
roost_targets_load() {
  local line
  RT_SESSION="$(t -u list-clients -F '#{client_name}|#{session_id}' 2>/dev/null \
    | while IFS='|' read -r n s; do [ "$n" = "$RT_CLIENT" ] && printf '%s' "$s" && break; done || true)"
  [ -n "$RT_SESSION" ] || return 1
  # `|` and not a tab: some of these are empty, and `read` folds empty fields
  # when the separator is white space.
  line="$(roost_targets_ask '#{client_width}|#{client_height}|#{client_cell_width}|#{client_cell_height}|#{window_offset_x}|#{window_offset_y}|#{window_zoomed_flag}|#{status}|#{status-position}|#{status-justify}')" || return 1
  IFS='|' read -r RT_COLS RT_ROWS RT_PX RT_PY RT_OFFX RT_OFFY RT_ZOOM RT_STATUS RT_POS RT_JUSTIFY <<EOF
$line
EOF
  [ -n "$RT_COLS" ] && [ -n "$RT_ROWS" ] || return 1
  # The offset is empty unless the window is bigger than this client, which
  # happens when a second client shows it in a bigger terminal.
  RT_OFFX="${RT_OFFX:-0}" RT_OFFY="${RT_OFFY:-0}" RT_PX="${RT_PX:-0}" RT_PY="${RT_PY:-0}"
  case "$RT_STATUS" in on) RT_STATUS=1 ;; [2-5]) ;; *) RT_STATUS=0 ;; esac
}

# roost_targets_right -> RT_RIGHT, the cells the right side of the status line
# takes. Exit 1 when that cannot be known.
#
# The hard part is `#(command)`. tmux runs it for the bar and keeps the answer
# with the client; a client that has just arrived, which is what every call from
# here is, gets an empty string. So the bar's own command, roost's count of
# agents, is run here and measured apart. Any other `#(` is somebody else's
# command, and running it to learn its width is not roost's to do.
roost_targets_right() {
  local raw job out home w
  # shellcheck disable=SC2016  # tmux's format, not the shell's
  job='#(#{q:@roost-home}/scripts/roost-status)'
  raw="$(roost_targets_ask '#{status-right}')"
  RT_RIGHT="$(roost_targets_ask '#{w:#{T:status-right}}')"
  case "$raw" in
    *"$job"*)
      raw="${raw/"$job"/}"
      home="$(t -u show-options -gqv @roost-home 2>/dev/null || true)"
      out="$(ROOST_STATUS_SOCK="$(t -u display-message -p '#{socket_path}' 2>/dev/null)" "$home/scripts/roost-status" 2>/dev/null || true)"
      # The glyphs are the person's to choose, and these would end or split the
      # format the width is asked with.
      case "$out" in *['#{},']*) return 1 ;; esac
      if [ -n "$out" ]; then
        w="$(roost_targets_ask "#{w:#{l:$out}}")"
        RT_RIGHT=$((RT_RIGHT + w))
      fi ;;
  esac
  case "$raw" in *'#('*) return 1 ;; esac
  w="$(roost_targets_ask '#{status-right-length}')"
  [ "$RT_RIGHT" -le "$w" ] || RT_RIGHT="$w"
}

# roost_targets_tabs -> a line for each tab on screen but the active one.
#
# With room for all, a tab starts where the one before it ended. With too many,
# tmux gives the list what the two sides leave, centres the active tab in that,
# and writes a `<` or a `>` over an end that is cut off. The arithmetic below is
# format_draw_put_list in tmux's format-draw.c, integer division included, so
# that a tab cut in half is given only the half that shows.
#
# A cut tab that shows fewer than three cells is left out. tmux's own map of the
# bar is one cell off at the left edge of every tab: a range ends at `cx + 1`
# (format-draw.c, the same in 3.2, 3.4 and 3.6), so the first cell of a tab
# still belongs to the one before it. The middle of three cells or more is
# clear of that.
roost_targets_tabs() {
  local left row id act wi wa sep name w i n total=0 fs=0 fe=0 room start off lo hi
  local ids=() acts=() ats=() ws=() names=()
  [ "$RT_STATUS" -gt 0 ] || return 0
  if [ "$RT_JUSTIFY" != left ]; then
    echo "roost targets: no tabs: status-justify is '$RT_JUSTIFY', and only left is known" >&2
    return 0
  fi
  case "$(roost_targets_ask '#{status-left}#{window-status-format}#{window-status-current-format}')" in
    *'#('*)
      echo "roost targets: no tabs: a command in the tab bar has a width roost cannot know" >&2
      return 0 ;;
  esac
  left="$(roost_targets_ask '#{w:#{T;=/#{status-left-length}:status-left}}')"
  n=0
  while IFS='|' read -r id act wi wa sep name; do
    [ -n "$id" ] || continue
    [ "$n" = 0 ] || total=$((total + sep))
    if [ "$act" = 1 ]; then w="$wa" fs="$total" fe=$((total + wa)); else w="$wi"; fi
    ids[n]="$id" acts[n]="$act" ats[n]="$total" ws[n]="$w" names[n]="$name"
    total=$((total + w)) n=$((n + 1))
  done < <(t -u list-windows -t "$RT_SESSION" -F '#{window_id}|#{window_active}|#{w:#{T:window-status-format}}|#{w:#{T:window-status-current-format}}|#{w:#{T:window-status-separator}}|#{window_index} #{window_name}' 2>/dev/null)
  [ "$n" -gt 0 ] || return 0

  # The right side matters only when it might be in the way, and asking costs
  # eight calls to tmux.
  start=0 off="$left" room="$total"
  if [ $((left + total + $(roost_targets_ask '#{status-right-length}'))) -gt "$RT_COLS" ]; then
    if ! roost_targets_right; then
      echo "roost targets: no tabs: they may not fit, and the right side of the bar has a width roost cannot know" >&2
      return 0
    fi
    room=$((RT_COLS - left - RT_RIGHT))
    [ "$room" -gt 0 ] || return 0
    if [ "$room" -ge "$total" ]; then
      room="$total"
    else
      start=$((fs + (fe - fs) / 2))
      if [ "$start" -lt $((room / 2)) ]; then start=0; else start=$((start - room / 2)); fi
      [ $((start + room)) -le "$total" ] || start=$((total - room))
      if [ "$start" != 0 ] && [ "$room" -gt 1 ]; then off=$((off + 1)) start=$((start + 1)) room=$((room - 1)); fi
      if [ $((start + room)) -lt "$total" ] && [ "$room" -gt 1 ]; then room=$((room - 1)); fi
    fi
  fi

  if [ "$RT_POS" = bottom ]; then row=$((RT_ROWS - RT_STATUS)); else row=0; fi
  for ((i = 0; i < n; i++)); do
    [ "${acts[i]}" != 1 ] || continue
    lo="${ats[i]}" hi=$((ats[i] + ws[i]))
    [ "$lo" -ge "$start" ] || lo="$start"
    [ "$hi" -le $((start + room)) ] || hi=$((start + room))
    [ $((hi - lo)) -ge 3 ] || continue
    printf '%s\t%s\t%s\t%s\ttab\t%s\t%s\n' $((off + lo - start)) "$row" $((hi - lo)) 1 "${ids[i]}" "${names[i]}"
  done
}

# roost_targets_panes -> a line for each other pane of the window on screen.
#
# One row of it, the first, and not the whole pane. A click in a pane selects it
# and then goes on to the program in it, when that program asked for the mouse,
# and the middle of a pane is where a list or an editor has something to act on.
# The border would be safer still, but tmux binds no click on it.
roost_targets_panes() {
  local id act x y w name top=0
  # Zoomed: the others are behind the one on screen.
  [ "$RT_ZOOM" != 1 ] || return 0
  [ "$RT_POS" = bottom ] || top="$RT_STATUS"
  while IFS='|' read -r id act x y w name; do
    [ -n "$id" ] && [ "$act" != 1 ] || continue
    x=$((x - RT_OFFX)) y=$((y - RT_OFFY))
    if [ "$x" -lt 0 ]; then w=$((w + x)) x=0; fi
    [ $((x + w)) -le "$RT_COLS" ] || w=$((RT_COLS - x))
    [ "$w" -gt 0 ] && [ "$y" -ge 0 ] && [ "$y" -lt $((RT_ROWS - RT_STATUS)) ] || continue
    printf '%s\t%s\t%s\t%s\tpane\t%s\t%s\n' "$x" $((y + top)) "$w" 1 "$id" "$name"
  done < <(t -u list-panes -t "$RT_SESSION:" -F '#{pane_id}|#{pane_active}|#{pane_left}|#{pane_top}|#{pane_width}|#{?#{@roost-name},#{@roost-name},#{pane_current_command}}' 2>/dev/null)
}
