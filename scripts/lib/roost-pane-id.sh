# Stable pane addresses (#247). The tmux pane number is still the handle used
# for commands on a server. Keep stable addresses and their lookup here so a
# server selector can choose a socket before doing the same lookup later.

ROOST_PANE_ID_ALPHABET=0123456789abcdefghjkmnpqrstvwxyz

# The running check is s <- x*s XOR digit in GF(32), reduced modulo
# x^5 + x^2 + 1. Append x*s to make the final residue zero. A changed
# digit adds a nonzero difference multiplied by a power of x, which cannot
# become zero. Swapping distinct adjacent digits adds their nonzero XOR
# multiplied by (x+1) and a power of x, also nonzero. This includes a swap
# with the check digit. Separators and folded spellings encode no digit.
roost_pane_id__residue() {
  local digits="$1" i=0 s=0 prefix
  while [ "$i" -lt "${#digits}" ]; do
    prefix="${ROOST_PANE_ID_ALPHABET%%"${digits:i:1}"*}"
    s=$((s << 1))
    if [ "$s" -ge 32 ]; then s=$((s ^ 37)); fi
    s=$((s ^ ${#prefix}))
    i=$((i + 1))
  done
  ROOST_PANE_ID_RESIDUE="$s"
}

# Normalize into ROOST_PANE_ID. The prefix is syntax, not a check digit.
roost_pane_id_parse() {
  local LC_ALL=C compact="${1//-/}" digits
  ROOST_PANE_NAME_INPUT=""
  ROOST_PANE_ID=""
  roost_pane_id_target "$1" || return 1
  # A name never equals its ID, so callers checking [ "$x" = "$ROOST_PANE_ID" ]
  # still accept stable IDs only. Resolving parses the stored ID recursively.
  case "$1" in
    [pP]-*) ;;
    *)
      local folded="$ROOST_PANE_NAME_TEXT" rc=0
      roost_pane_name_resolve "$folded" || rc=$?
      ROOST_PANE_NAME_INPUT="$folded"
      return "$rc" ;;
  esac
  case "$compact" in *[ABCDEFGHIJKLMNOPQRSTUVWXYZilo]*)
    compact="$(printf '%s' "$compact" | tr 'ABCDEFGHIJKLMNOPQRSTUVWXYZilo' 'abcdefgh1jk1mn0pqrstuvwxyz110')" ;;
  esac
  case "$compact" in p???????) ;; *) return 1 ;; esac
  digits="${compact#p}"
  case "$digits" in *[!0123456789abcdefghjkmnpqrstvwxyz]*) return 1 ;; esac
  roost_pane_id__residue "$digits"
  [ "$ROOST_PANE_ID_RESIDUE" = 0 ] || return 1
  ROOST_PANE_ID="p-${digits:0:3}-${digits:3:3}-${digits:6:1}"
}

# A colon qualifies a tmux target, even when its session starts with p-.
# Reserve bare p- addresses, including a bad check digit or an extra dot,
# so a malformed ID can never fall back to a tmux name match.
# Pane names reserve address space for the same reason (#268). Check shape
# first, then the name file, then the lists only for an unissued spelling.
roost_pane_id_target() {
  # Compact forms keep the initial hyphen. Other p-prefixed words such as
  # "postgres" are ordinary window names regardless of their checksum.
  case "$1" in *:*) return 1 ;; [pP]-*) return 0 ;; esac
  roost_pane_name_is "$1"
}

roost_pane_id__new() {
  local bytes byte digits=""
  bytes="$(od -An -N6 -tu1 /dev/urandom)" || return 1
  for byte in $bytes; do digits="$digits${ROOST_PANE_ID_ALPHABET:byte%32:1}"; done
  [ "${#digits}" = 6 ] || return 1
  roost_pane_id__residue "${digits}0"
  ROOST_PANE_ID="p-${digits:0:3}-${digits:3:3}-${ROOST_PANE_ID_ALPHABET:ROOST_PANE_ID_RESIDUE:1}"
}

# Both registries must agree on an absolute root even when callers change cwd.
roost_pane_id__state_root() {
  local root="${XDG_STATE_HOME:-}"
  ROOST_PANE_ID_STATE_ROOT=""
  case "$root" in /*) ;; *)
    case "${HOME:-}" in /*) root="$HOME/.local/state" ;; *) return 1 ;; esac ;;
  esac
  [ -n "${root//\//}" ] || return 1
  ROOST_PANE_ID_STATE_ROOT="$root"
}

# An empty marker records each issued ID permanently. Bash noclobber creates
# it atomically, including when two separate tmux servers share this state
# directory. Bucket by the first two digits so no directory holds the whole
# set and allocation never reads a growing list. A process that dies after
# reservation burns the ID, which is safe even if tmux already stored it.
roost_pane_id__bucket() {
  roost_pane_id__state_root || return 1
  ROOST_PANE_ID_BUCKET="$ROOST_PANE_ID_STATE_ROOT/roost/pane-ids/${1:2:2}"
  (umask 077; mkdir -p "$ROOST_PANE_ID_BUCKET")
}

roost_pane_id__reserve() {
  (umask 077; set -C; : > "$ROOST_PANE_ID_BUCKET/$1") 2>/dev/null
}

# Backfill a record that predates adoption. A later identity report writes
# its own ID, including when a different conversation takes over the pane.
roost_pane_id__backfill_record() (
  [ "${ROOST_RECORD_DIR-unset}" != "" ] || exit 0
  local tmux_call="$1" pane="$2" id="$3" expected="${4:-}" row boot nick
  . "${BASH_SOURCE[0]%/*}/roost-record.sh"
  roost_record_root
  [ -n "$ROOST_RECORD_ROOT" ] || exit 0
  row="$("$tmux_call" display-message -p -t "$pane" '#{start_time}-#{pid} #{pane_id} #{@roost-id}|#{@roost-nick}' 2>/dev/null)" || exit 0
  boot="${row%% *}"
  nick="${row#*|}"
  [ "${row%%|*}" = "$boot $pane $id" ] || exit 0
  [ -z "$expected" ] || [ "$boot" = "$expected" ] || exit 0
  roost_record_pane_dir "$boot" "$pane" && roost_record_schema "$ROOST_RECORD_PANE_DIR" || exit 0
  [ -f "$ROOST_RECORD_PANE_DIR/roost_id" ] || roost_record__put "$ROOST_RECORD_PANE_DIR/roost_id" "$id"$'\n'
  if [ -n "$nick" ] && [ ! -f "$ROOST_RECORD_PANE_DIR/nick" ]; then
    roost_record__put "$ROOST_RECORD_PANE_DIR/nick" "$nick"$'\n'
  fi
)

# Resolve through pane-owned options only. Linked windows can show the same
# pane twice. Two distinct panes claiming an ID must never get a delivery.
roost_pane_id_find() {
  local tmux_call="$1" want="$2" rows pane stored boot
  ROOST_PANE_ID_PANE="" ROOST_PANE_ID_BOOT=""
  rows="$("$tmux_call" list-panes -a -F '#{pane_id} #{@roost-id} #{start_time}-#{pid}' 2>/dev/null)" || return 1
  while IFS=' ' read -r pane stored boot; do
    [ "$stored" = "$want" ] && [ "$pane" != "$ROOST_PANE_ID_PANE" ] || continue
    [ "$("$tmux_call" show-options -pqv -t "$pane" @roost-id 2>/dev/null)" = "$want" ] || continue
    [ -z "$ROOST_PANE_ID_PANE" ] || return 2
    [[ "$boot" =~ ^[0-9]+-[0-9]+$ ]] || continue
    ROOST_PANE_ID_PANE="$pane" ROOST_PANE_ID_BOOT="$boot"
  done <<< "$rows"
  [ -n "$ROOST_PANE_ID_PANE" ]
}

# A move can change the ID while we draw a name. Check ownership on the
# server queue and read back the winner. A failed draw for this same stamp
# already warned once, so leave a retry to the next adoption.
roost_pane_id__nick() {
  local tmux_call="$1" pane="$2" id="$3" failed="${4:-}" ROOST_PANE_ID
  ROOST_PANE_NICK_NEW=0
  ROOST_PANE_NICK="$("$tmux_call" show-options -pqv -t "$pane" @roost-nick 2>/dev/null)" || return 0
  [ -z "$ROOST_PANE_NICK" ] && [ "$failed" != "$id" ] || return 0
  roost_pane_name_for "$id" || return 0
  "$tmux_call" if-shell -F -t "$pane" "#{==:#{@roost-id},$id}" \
    "set-option -po -t $pane @roost-nick $ROOST_PANE_NICK" >/dev/null 2>&1 || true
  ROOST_PANE_NICK="$("$tmux_call" show-options -pqv -t "$pane" @roost-nick 2>/dev/null)" || true
  if [ -n "$ROOST_PANE_NICK" ]; then ROOST_PANE_NICK_NEW=1; fi
}

# Put the duplicate check and stamp on one tmux command queue. The registry
# coordinates new IDs across servers. This check also covers a restore of an
# already issued ID and IDs already on this server from another state root.
# -o makes concurrent adoption of the same pane keep the first stamp.
roost_pane_id__stamp() {
  local tmux_call="$1" pane="$2" id="$3" boot="${4:-}" cond stamp candidate failed=""
  ROOST_PANE_NICK=""
  case "$pane" in %*) ;; *) return 1 ;; esac
  case "${pane#%}" in ''|*[!0123456789]*) return 1 ;; esac
  cond="#{m:* $id *,#{S:#{W:#{P: #{@roost-id} }}}}"
  if [ -n "$boot" ]; then cond="#{||:$cond,#{!=:#{start_time}-#{pid}/#{pane_id},$boot/$pane}}"; fi
  stamp="set-option -po -t $pane @roost-id $id"
  # Measured on tmux 3.6: when -o fails inside an if-shell command list,
  # tmux skips every later command. A losing caller cannot stamp its name
  # over the name belonging to the winning ID.
  # Keep the draw private until tmux accepts it. Only read-back can tell
  # the caller which name won a concurrent adoption.
  if candidate="$(roost_pane_name_for "$id" && printf '%s' "$ROOST_PANE_NICK")"; then
    stamp="$stamp ; set-option -p -t $pane @roost-nick $candidate"
  else
    failed="$id"
  fi
  "$tmux_call" if-shell -F -t "$pane" "$cond" '' "$stamp" >/dev/null 2>&1 || return 1
  ROOST_PANE_ID="$("$tmux_call" show-options -pqv -t "$pane" @roost-id 2>/dev/null)" || return 1
  roost_pane_id__on_boot "$tmux_call" "$pane" "$boot" || return 1
  if [ -n "$ROOST_PANE_ID" ]; then
    roost_pane_id__nick "$tmux_call" "$pane" "$ROOST_PANE_ID" "$failed" || true
  fi
  return 0
}

roost_pane_id__on_boot() {
  [ -z "$3" ] || [ "$("$1" display-message -p -t "$2" '#{start_time}-#{pid} #{pane_id}' 2>/dev/null)" = "$3 $2" ]
}

# Adopt or allocate. A placing placeholder has yet to receive the ID from
# its shape block. Let restore assign it before SessionStart or status can.
roost_pane_id_ensure() {
  local tmux_call="$1" pane="$2" boot="${4:-}" launch id tries=0
  ROOST_PANE_ID="" ROOST_PANE_ID_NEW=0 ROOST_PANE_NICK=""
  [ -n "$pane" ] || return 1
  id="$("$tmux_call" show-options -pqv -t "$pane" @roost-id 2>/dev/null)" || return 1
  if [ -n "$id" ]; then
    roost_pane_id_parse "$id" && [ "$id" = "$ROOST_PANE_ID" ] || return 1
    roost_pane_id__on_boot "$tmux_call" "$pane" "$boot" || return 1
    roost_pane_id__nick "$tmux_call" "$pane" "$id" || true
    # An older record already has its ID. Fill in a late name without
    # requesting a shape save or probing the record on every lookup.
    if [ "$ROOST_PANE_NICK_NEW" = 1 ]; then
      roost_pane_id__backfill_record "$tmux_call" "$pane" "$id" "$boot" || true
    fi
    return 0
  fi
  if [ "${3:-}" != restore ]; then
    if [ -n "$boot" ]; then
      launch="$("$tmux_call" display-message -p -t "$pane" '#{start_time}-#{pid} #{pane_id} #{pane_start_command}' 2>/dev/null)" || return 1
      case "$launch" in "$boot $pane "*) launch="${launch#"$boot $pane "}" ;; *) return 1 ;; esac
    else
      launch="$("$tmux_call" display-message -p -t "$pane" '#{pane_start_command}' 2>/dev/null)" || return 1
    fi
    case "$launch" in *roost-placeholder*' --placing') return 1 ;; esac
  fi
  while [ "$tries" -lt 64 ]; do
    tries=$((tries + 1))
    roost_pane_id__new || return 1
    id="$ROOST_PANE_ID"
    ROOST_PANE_ID=""
    roost_pane_id__bucket "$id" || return 1
    if ! roost_pane_id__reserve "$id"; then
      [ -e "$ROOST_PANE_ID_BUCKET/$id" ] && continue
      return 1
    fi
    if ! roost_pane_id__stamp "$tmux_call" "$pane" "$id" "$boot"; then
      # Lost a race. Another caller stamped the pane between the read above
      # and this stamp, and `set-option -o` kept its ID and failed ours: the
      # creation hook (roost_pane_id_adopt) against `roost whoami` in a pane
      # opened by hand, or `status` against `whoami`. The pane has ONE ID,
      # the winner's, so read that one rather than report none. Our reserved
      # ID stays burned, which is safe. A pane gone or on another boot still
      # fails here, as it did.
      id="$("$tmux_call" show-options -pqv -t "$pane" @roost-id 2>/dev/null)" || return 1
      ROOST_PANE_ID=""
      if [ -n "$id" ] && roost_pane_id_parse "$id" && [ "$id" = "$ROOST_PANE_ID" ] \
        && roost_pane_id__on_boot "$tmux_call" "$pane" "$boot"; then
        roost_pane_id__nick "$tmux_call" "$pane" "$id" || true
        return 0
      fi
      ROOST_PANE_ID=""
      return 1
    fi
    if [ -n "$ROOST_PANE_ID" ]; then
      ROOST_PANE_ID_NEW=1
      roost_pane_id__backfill_record "$tmux_call" "$pane" "$ROOST_PANE_ID" "$boot" || true
      return 0
    fi
  done
  return 1
}

# Adopt one pane a person opened by hand: TMUX_CALL PANE BOOT. The creation
# hooks in tmux/roost.conf call it through `roost save --auto --adopt`, in
# the background, right after the pane opens (#247).
#
# Only a pane that runs the default shell is adopted: no command, or
# default-command as tmux prints it back (bare, or in double quotes when it
# holds a space or a quote; measured on tmux 3.6). Every pane roost makes
# with a command of its own assigns its ID itself, and two of them must not
# get a fresh one first. A pane `roost revive` opens with `exec sleep 60`
# then takes its OLD ID through roost_pane_id_restore, whose `set-option -o`
# would keep a fresh ID this hook had already stamped. A placing placeholder
# from `roost restore` is skipped by roost_pane_id_ensure itself. A
# default-command that tmux escapes ($, a backslash, a double quote) never
# matches, so such a pane waits for `roost status` or `roost whoami`, as
# every pane did before.
#
# One read gives the boot, the pane, the stored ID and that test, so a late
# hook from an earlier server on the same socket, or a pane already stamped
# by `roost spawn` or `roost split`, costs one tmux call and stamps nothing.
# The stamp itself is roost_pane_id_ensure's, with the boot: it re-reads the
# pane's own option and stamps with -o on the server's queue, so a race with
# spawn's own stamping keeps one ID and never reuses one.
roost_pane_id_adopt() {
  local tmux_call="$1" pane="$2" boot="$3" row
  [[ "$pane" =~ ^%[0-9]+$ ]] && [[ "$boot" =~ ^[0-9]+-[0-9]+$ ]] || return 1
  row="$("$tmux_call" display-message -p -t "$pane" \
    '#{start_time}-#{pid} #{pane_id} #{@roost-id}|#{||:#{==:#{pane_start_command},},#{||:#{==:#{pane_start_command},#{default-command}},#{==:#{pane_start_command},"#{default-command}"}}}' \
    2>/dev/null)" || return 1
  [ "$row" = "$boot $pane |1" ] || return 0
  roost_pane_id_ensure "$tmux_call" "$pane" "" "$boot"
}

roost_pane_id_remember() {
  local id="$1"
  roost_pane_id__bucket "$id" || return 1
  roost_pane_id__reserve "$id" || [ -f "$ROOST_PANE_ID_BUCKET/$id" ]
}

roost_pane_id_restore() {
  local tmux_call="$1" pane="$2" id="$3"
  if [ -z "$id" ]; then roost_pane_id_ensure "$tmux_call" "$pane" restore; return; fi
  roost_pane_id_parse "$id" || return 1
  id="$ROOST_PANE_ID"
  roost_pane_id_remember "$id" || return 1
  roost_pane_id__stamp "$tmux_call" "$pane" "$id" && [ "$ROOST_PANE_ID" = "$id" ]
}

# Move the original address in one server queue. A second visit to the same
# pane through a linked window is fine. A distinct claimant or a change of
# boot refuses the move, just as it would refuse a delivery.
roost_pane_id_move() {
  local tmux_call="$1" from="$2" to="$3" id="$4" boot="$5" fresh claims cond n
  for n in "$from" "$to"; do [[ "$n" =~ ^%[0-9]+$ ]] || return 1; done
  [[ "$boot" =~ ^[0-9]+-[0-9]+$ ]] || return 1
  roost_pane_id_parse "$id" && [ "$id" = "$ROOST_PANE_ID" ] || return 1
  for ((n=0; n<64; n++)); do
    roost_pane_id__new || return 1
    fresh="$ROOST_PANE_ID"
    [ "$fresh" != "$id" ] || continue
    roost_pane_id__bucket "$fresh" || return 1
    if roost_pane_id__reserve "$fresh"; then break; fi
    [ -e "$ROOST_PANE_ID_BUCKET/$fresh" ] || return 1
  done
  [ "$n" -lt 64 ] || return 1
  local from_nick="set-option -pu -t $from @roost-nick" to_nick="set-option -pu -t $to @roost-nick"
  # Clear a previous occupant's name when the new ID has none.
  if roost_pane_name_for "$fresh"; then from_nick="set-option -p -t $from @roost-nick $ROOST_PANE_NICK"; fi
  if roost_pane_name_for "$id"; then to_nick="set-option -p -t $to @roost-nick $ROOST_PANE_NICK"; fi
  claims="#{S:#{W:#{P:#{?#{==:#{@roost-id},$id},#{?#{==:#{pane_id},$from},y,x},#{?#{==:#{@roost-id},$fresh},x,}}}}}"
  cond="#{&&:#{==:#{start_time}-#{pid}/#{pane_id},$boot/$to},#{m/r:^y+$,$claims}}"
  [ "$("$tmux_call" if-shell -F -t "$to" "$cond" \
    "set-option -p -t $from @roost-id $fresh ; set-option -p -t $to @roost-id $id ; $from_nick ; $to_nick ; display-message -p moved" '' 2>/dev/null)" = moved ]
}

roost_target_boot_condition() {
  printf '#{==:#{start_time}-#{pid}/#{pane_id},%s/%s}' "$1" "$2"
}

roost_target_condition() {
  local cond="$1"
  if [ -n "${RW_STABLE_ID:-}" ]; then
    cond="#{&&:#{==:#{start_time}-#{pid}/#{pane_id}/#{@roost-id},$RW_STABLE_BOOT/$RW_TARGET/$RW_STABLE_ID},$cond}"
  fi
  printf '%s' "$cond"
}

. "${BASH_SOURCE[0]%/*}/roost-pane-name.sh"
