# Sourced after roost-record.sh. The receiver owns the prompt and its reply,
# so restoring a pane or deleting its record treats both halves alike.

# Publish the cutoff before delivery. A later writer must never move it past
# a send whose prompt could not be recorded.
roost_message_since() {
  local root="${ROOST_RECORD_ROOT:-}" tmp
  [ -n "$root" ] || return 1
  [ -s "$root/messages-since" ] && return 0
  (umask 077; mkdir -p "$root") || return 1
  tmp="$(mktemp "$root/.tmp.XXXXXX")" || return 1
  if date +%s > "$tmp"; then
    ln "$tmp" "$root/messages-since" 2>/dev/null || true
  fi
  rm -f "$tmp"
  [ -f "$root/messages-since" ] && [ -s "$root/messages-since" ]
}

# DIR SOCKET FROM FROM_SESSION TO TO_SESSION STATE AFTER_TURN TEXT SAVE.
# Count and slice bytes even when the last byte splits a character. The
# builtin printf keeps the prompt out of process arguments.
roost_message_put() {
  local LC_ALL=C dir="$1" m="$1/messages" tmp file text="${9}" save="${10}" at n
  ROOST_MESSAGE_N=""
  roost_record_ensure "$dir" "$2" || return 1
  mkdir -m 700 "$m" 2>/dev/null || [ -d "$m" ] || return 1
  at="$(date +%s)" || return 1
  tmp="$(mktemp "$m/.tmp.XXXXXX")" || return 1
  {
    printf 'schema 1\nat %s\nfrom %s\n' "$at" "$3" &&
    { [ -z "$4" ] || printf 'from_session %s\n' "$4"; } &&
    printf 'to %s\nto_session %s\nstate %s\nafter_turn %s\nbytes %s\n' "$5" "$6" "$7" "$8" "${#text}" &&
    if [ "$save" = off ]; then
      printf 'kept 0\n\n'
    else
      { [ "${#text}" -le 262144 ] || printf 'truncated 1\n'; } &&
      printf '\n%s' "${text:0:262144}"
    fi
  } > "$tmp" || { rm -f "$tmp"; return 1; }

  roost_record_scan "$m"
  n=$((ROOST_RECORD_MAX + 1))
  while :; do
    printf -v file '%s/%06d' "$m" "$n"
    if ln "$tmp" "$file" 2>/dev/null; then break; fi
    [ -f "$file" ] || { rm -f "$tmp"; return 1; }
    n=$((n + 1))
  done
  ROOST_MESSAGE_N="$n"
  rm -f "$tmp"
  roost_record_keep
  roost_record_scan "$m"
  while [ "$ROOST_RECORD_COUNT" -gt "$ROOST_RECORD_KEEP_N" ]; do
    printf -v file '%s/%06d' "$m" "$ROOST_RECORD_MIN"
    rm -f "$file.turn" "$file" || break
    roost_record_scan "$m"
  done
  if [ "$ROOST_RECORD_CREATED" = 1 ]; then roost_record_sweep; fi
  return 0
}

# Keep evidence of a turn even after its reply sidecar disappears.
roost_message_mark_turn() {
  local file
  printf -v file '%s/messages/%06d' "$1" "$2"
  [ -f "$file" ] && roost_record__put "$file.turn" ""
}

# The reply default of 30 days must never silently shorten prompt retention.
roost_message_minutes() {
  local days=90
  case "${ROOST_RECORD_DAYS:-}" in
    ''|*[!0-9]*) ;;
    *) if [ "$ROOST_RECORD_DAYS" -lt 90 ] 2>/dev/null; then days=$((10#$ROOST_RECORD_DAYS)); fi ;;
  esac
  ROOST_MESSAGE_MINUTES=$((days * 1440))
}

# Age every pane, including live ones. Keep a header in the last slot so
# that a new prompt cannot inherit a deleted prompt's exact reply link.
roost_message_clean() {
  local root="${ROOST_RECORD_ROOT:-}" stamp file m name header line expired
  [ -n "$root" ] && [ -d "$root" ] || return 0
  stamp="$root/messages-swept"
  if [ -f "$stamp" ] && [ -z "$(find "$stamp" -mmin +60 -print)" ]; then return 0; fi
  roost_message_minutes
  while IFS= read -r -d '' file; do
    m="${file%/*}"
    # A root component named messages can also satisfy find's -path.
    [ "${m##*/}" = messages ] || continue
    roost_record_is_record "${m%/*}" || continue
    name="${file##*/}"
    case "$name" in
      .tmp.*) rm -f "$file"; continue ;;
      *[!0-9]*) continue ;;
    esac
    [ "${#name}" -le 15 ] || continue
    roost_record_scan "$m"
    if [ "$((10#$name))" -lt "$ROOST_RECORD_MAX" ]; then
      rm -f "$file" "$file.turn"
      continue
    fi
    header="" expired=0
    while IFS= read -r line && [ -n "$line" ]; do
      if [ "$line" = 'expired 1' ]; then expired=1; break; fi
      header="$header$line"$'\n'
    done < "$file"
    [ "$expired" = 0 ] || continue
    roost_record__put "$file" "$header"$'expired 1\n\n' && rm -f "$file.turn"
  done < <(find "$root" -mindepth 4 -maxdepth 4 -type f -path '*/messages/*' \
    \( -name '.tmp.*' -mmin +60 -o -name '[0-9]*' -mmin +"$ROOST_MESSAGE_MINUTES" \) -print0)
  roost_record__put "$stamp" ""
}

# Only inspect headers: a prompt can itself contain the line "expired 1".
roost_message_fresh() {
  local file line
  while IFS= read -r -d '' file; do
    case "${file##*/}" in *[!0-9]*) continue ;; esac
    while IFS= read -r line; do
      [ -n "$line" ] || return 0
      [ "$line" != 'expired 1' ] || break
    done < "$file"
  done < <(find "$1" -maxdepth 1 -type f -name '[0-9]*' ! -mmin +"$ROOST_MESSAGE_MINUTES" -print0)
  return 1
}
