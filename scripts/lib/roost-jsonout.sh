# roost-jsonout.sh — the `--json` output of status, read, screen, whoami and
# state (#41). docs/airig/specs/2026-09-15-json-output-design.md is the
# contract: every document, every field, and what counts as a breaking change.
#
# The `read` document is assembled in bin/roost from values that branch has
# already read for the human mode, plus two that come from the pane record
# (scripts/lib/roost-record.sh): `turn`, the kept turn whose file supplied
# `text` (#42), and `sent_by`, the label `send --from` kept beside that turn
# (#56) -- both null when there is no kept turn to point at. Additive fields
# under the schema-1 rule of the design.
#
# Sourced, not executed, `roost_jsonout_*` prefix. Sourced INSIDE each `--json`
# branch of bin/roost, never at the top, the way roost-reply.sh is sourced
# inside `reply`: a command that did not ask for JSON pays nothing, and `roost
# state` on an adapter's path pays nothing at all.
#
# Not roost-json.sh. That file EDITS config files with python3 or jq, and is
# allowed to because it backs a one-off setup command. This file is on the
# commands agents call all day, and neither python3 nor jq may be a runtime
# dependency of those, so it uses neither.
#
# The functions below that talk to tmux (roost_jsonout_list,
# roost_jsonout_screen, roost_jsonout_status) use bin/roost's own `t` wrapper
# and read its SOCKET, _SOCKET_FLAG and ROOST_JSON_SCHEMA, so the socket rule
# stays in one place. roost_jsonout_encode needs nothing but bash and awk, which
# is what lets tests/test-json-output.sh fuzz it on its own.
#
# NO TMUX CALL MAY RUN UNDER `local LC_ALL=C`. Several functions below need that
# local for byte-exact lengths and patterns (see roost_jsonout_encode), but when
# the caller's environment already EXPORTS LC_ALL -- macOS CI does -- the local
# copy is exported too, measured on bash 3.2 and 5.3. A tmux client started
# inside that scope then runs in the C locale, and tmux 3.4, 3.6 and 3.7c all
# replace every tab, newline and non-ASCII byte in what they print to such a
# client with `_`. `status --json` shipped that way first: the names read back
# as `t_x__e` on macOS CI and exactly everywhere LC_ALL was not exported. So
# tmux is called from functions that do not set the local, and the byte work is
# done in helpers that do.

# --- the encoder --------------------------------------------------------------
#
# WHY AWK AND NOT BASH. A pure-bash encoder was built and measured first, and it
# was correct and far too slow: `${s//pattern/rep}` is quadratic in the number
# of matches on bash 3.2, so a 12KB reply holding 2800 characters that need an
# escape took 2.0s (backslash 0.35s, quote 0.69s, newline 0.35s, each measured
# alone). A bash byte walker cost ~1.6s on 12KB of invalid bytes. And `[[ =~ ]]`
# with raw high bytes in the ERE rejected VALID multi-byte strings on macOS bash
# 3.2, so it could not even serve as a fast path. awk is already a dependency
# (`roost help` runs it), so one awk process per command adds nothing new, and
# the same 12KB costs 18-32ms including the fork.
#
# THE RULE, byte by byte:
#   `\` -> `\\`   `"` -> `\"`   BS TAB LF FF CR -> `\b \t \n \f \r`
#   every other byte 0x01-0x1F, and DEL -> `\u00XX`. DEL is legal raw JSON; it
#     is escaped so a document printed to a terminal cannot drive that terminal
#   well-formed UTF-8 (RFC 3629: no overlongs, no surrogates, nothing past
#     U+10FFFF) -> copied through unchanged
#   anything else -> U+FFFD, one per MAXIMAL SUBPART, and the value is marked
#     lossy. That is the Unicode/WHATWG replacement rule, and Python's
#     errors='replace' follows it too, which is what gives the test an oracle.
#     JSON has no byte escape -- \u00FF means U+00FF, not the byte 0xFF -- so a
#     lossless byte round trip is not possible inside a JSON string; replacing
#     and SAYING so is the honest option.
#
# NUL needs no rule: a bash string cannot hold one. bash 3.2 drops it silently
# and bash 5 drops it with a warning on stderr, before any value reaches here.
#
# THE FRAME. bash writes each value as <byte-length>:<bytes>, then one sentinel
# byte. A length prefix cannot be confused by anything a value contains, where
# any delimiter could be. The sentinel is there because awk reads records: a
# value ending in a newline would otherwise lose it at the end of input. awk
# prints one encoded string per line -- an encoded string can never contain a
# raw newline, so a line IS a value -- and then one line of lossy flags.
#
# Output is written piece by piece with printf rather than concatenated into a
# growing string, which keeps the walk linear. Runs of bytes that need nothing
# are copied in one substr.
#
# Fuzzed against Python's json module and strict UTF-8 decoding with every
# single byte 0x01-0xFF and 3000 random mixtures, 0 failures, on: macOS bash
# 3.2 + BSD awk 20200816, Ubuntu 24.04 bash 5.2 + mawk 1.3.4, Debian 11 bash
# 5.1 + mawk, and BusyBox 1.37 awk. gawk was NOT run (no network in the
# containers); tests/test-json-output.sh keeps proving whichever awk CI has.
ROOST_JSONOUT_AWK='
BEGIN {
  for (i = 1; i < 256; i++) {
    c = sprintf("%c", i); ord[c] = i
    if (i < 32 || i >= 127 || i == 34 || i == 92) special[c] = 1
  }
  for (i = 1; i < 32; i++) esc[sprintf("%c", i)] = sprintf("\\u%04x", i)
  esc[sprintf("%c", 127)] = "\\u007f"
  esc[sprintf("%c", 8)] = "\\b"; esc[sprintf("%c", 9)] = "\\t"; esc[sprintf("%c", 10)] = "\\n"
  esc[sprintf("%c", 12)] = "\\f"; esc[sprintf("%c", 13)] = "\\r"
  esc["\""] = "\\\""; esc["\\"] = "\\\\"
  ffd = sprintf("%c%c%c", 239, 191, 189)
}
{ buf = (NR == 1) ? $0 : buf "\n" $0 }
END {
  total = length(buf) - 1; pos = 1; flags = ""
  while (pos <= total) {
    # A frame that is not <digits>: with the bytes it promises EXITS rather than
    # guesses. The first version looped here forever when a length was wrong --
    # found by mutation, when dropping the `local LC_ALL=C` below made bash count
    # characters: every awk hung, and so did the roost command waiting on it.
    # Exiting early leaves too few lines, which roost_jsonout_encode reports.
    len = 0
    while ((d = substr(buf, pos, 1)) != ":") {
      if (pos > total || d !~ /^[0-9]$/) exit 1
      len = len * 10 + ord[d] - 48; pos++
    }
    if (pos + len > total) exit 1
    pos++; i = pos; end = pos + len; lossy = 0
    printf "\""
    while (i < end) {
      start = i
      while (i < end && !(substr(buf, i, 1) in special)) i++
      if (i > start) printf "%s", substr(buf, start, i - start)
      if (i >= end) break
      c = substr(buf, i, 1); b = ord[c]
      if (b < 128) { printf "%s", esc[c]; i++; continue }
      need = 0; lo = 128; hi = 191
      if (b >= 194 && b <= 223) need = 1
      else if (b == 224) { need = 2; lo = 160 }
      else if (b == 237) { need = 2; hi = 159 }
      else if (b >= 225 && b <= 239) need = 2
      else if (b == 240) { need = 3; lo = 144 }
      else if (b == 244) { need = 3; hi = 143 }
      else if (b >= 241 && b <= 243) need = 3
      k = 1
      while (k <= need && i + k < end) {
        cb = ord[substr(buf, i + k, 1)]
        if (cb < lo || cb > hi) break
        lo = 128; hi = 191; k++
      }
      if (need > 0 && k == need + 1) printf "%s", substr(buf, i, k)
      else { printf "%s", ffd; lossy = 1 }
      i += k
    }
    printf "\"\n"; flags = flags lossy; pos = end
  }
  printf "%s\n", flags
}'

# roost_jsonout_encode VALUE... -> ROOST_JSONOUT_STR[n], each a quoted JSON
# string, and ROOST_JSONOUT_LOSSY, one 0/1 per value. Returns 1 when awk did not
# hand back exactly one line per value plus the flag line, which is what a
# missing or crashed awk looks like; callers must call it inside `if` or `||`,
# because bin/roost runs under `set -e`.
#
# TWO BASH 5 TRAPS, both measured, both found because the fuzz harness fell into
# them before this file did. In a UTF-8 locale on bash 5.1/5.2:
#   1. `IFS= read -r -d ''` DROPS BYTES: a 19-byte value holding \x80\x01-style
#      sequences read back as 18.
#   2. pattern expansions REWRITE invalid bytes: `${t%x}` turned \xe0 into
#      \xc3\xa0 (the UTF-8 for a-grave) and moved a backslash ahead of a \xc2.
# Both were byte-exact under LC_ALL=C, and bash 3.2 showed neither. So every
# length, `read` and pattern in here runs under the `local LC_ALL=C` below --
# ${#v} is a BYTE count only because of it, the reply channel's own rule -- and
# nothing loads a raw value with `read`. Any code added here must keep both.
#
# awk gets its OWN `LC_ALL=C` on the command line. The `local` below switches
# bash's behaviour, but a local is exported to children only if LC_ALL was
# already in the environment, and with just LANG set awk would inherit a UTF-8
# locale. mawk and BSD awk walk bytes whatever the locale, so no test on CI can
# see that mistake; gawk would count characters and corrupt the frame. Keep it.
roost_jsonout_encode() {
  local LC_ALL=C
  local v line n=0
  ROOST_JSONOUT_STR=(); ROOST_JSONOUT_LOSSY=""
  while IFS= read -r line; do
    ROOST_JSONOUT_STR[n]="$line"; n=$((n + 1))
  done < <(
    { for v in "$@"; do printf '%d:%s' "${#v}" "$v"; done; printf 'x'; } \
      | LC_ALL=C awk "$ROOST_JSONOUT_AWK"
  )
  [ "$n" -eq $(($# + 1)) ] || return 1
  n=$((n - 1))
  ROOST_JSONOUT_LOSSY="${ROOST_JSONOUT_STR[n]}"
  unset "ROOST_JSONOUT_STR[n]"
}

# roost_jsonout_int VALUE -> ROOST_JSONOUT_INT: VALUE when it is a plain
# non-negative JSON integer, else the word null. A leading zero is refused
# because `007` is not a JSON number, and @agent_since is an option anyone can
# set to anything.
roost_jsonout_int() {
  local LC_ALL=C
  case "$1" in
    ''|*[!0-9]*|0?*) ROOST_JSONOUT_INT=null ;;
    *) ROOST_JSONOUT_INT="$1" ;;
  esac
}

# roost_hold SINCE RECORD -> 0 when RECORD is a hold (#97) for the stamp
# SINCE, with ROOST_HOLD_COUNT set to its count; 1 for anything else. A hold
# is the WHOLE record "<SINCE> N", N a whole number above zero written with
# no leading zero, or "<SINCE> ?" (a count the hook could not read). No
# count, an empty count, two spaces, 0, 007, junk or a trailing space is no
# hold at all: flock round 1 on #193 found a record with no count (#199's)
# showing the background badge while `status --json` said null. The hook
# never writes such a record (it writes `?` for any count it cannot use), so
# one can only be damage, and damage must not hold a pane's badge or make a
# reply read as this turn's. This is THE held test: `read`, wait-done,
# `status --json`, the Stop hook's release (scripts/roost-agent-state) and
# every badge (@roost-pane-border in tmux/roost.conf, spelled as a format)
# apply this same rule, so no two of them can disagree.
roost_hold() {
  local LC_ALL=C c
  ROOST_HOLD_COUNT=""
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  case "$2" in "$1 "*) c="${2#"$1 "}" ;; *) return 1 ;; esac
  case "$c" in
    '?') ;;
    [1-9]*) case "$c" in *[!0-9]*) return 1 ;; esac ;;
    *) return 1 ;;
  esac
  ROOST_HOLD_COUNT="$c"
}

# roost_jsonout_background SINCE RECORD -> ROOST_JSONOUT_INT: the count of a
# hold (roost_hold above) for the stamp SINCE, as a JSON integer; null for
# anything else (no record, another stamp's record, a malformed record, a
# count of `?`). Shared by `status --json` and `wait-done --json`.
roost_jsonout_background() {
  ROOST_JSONOUT_INT=null
  roost_hold "$1" "$2" || return 0
  roost_jsonout_int "$ROOST_HOLD_COUNT"
}

# roost_jsonout_verified SINCE RECORD -> ROOST_JSONOUT_BOOL: what the report
# filter (#105) found for the stamp SINCE, from a @roost-verified record
# "<stamp> 1|0" -- true when the reporter was walked into the pane's process
# tree, false when the walk could not run (the human's Q4: accepted, and
# marked) -- and null for anything else: no record (a stamp from before
# #105, or a pane no report has stamped), or another stamp's record.
roost_jsonout_verified() {
  local LC_ALL=C
  ROOST_JSONOUT_BOOL=null
  case "$1" in ''|*[!0-9]*) return 0 ;; esac
  case "$2" in
    "$1 1") ROOST_JSONOUT_BOOL=true ;;
    "$1 0") ROOST_JSONOUT_BOOL=false ;;
  esac
}

# roost_jsonout_refused RECORD -> ROOST_JSONOUT_INT: the epoch of the last
# report the filter refused (#105), from @roost-refused "<epoch> <state>
# <pid>", or null when there is none or it is not of that shape.
roost_jsonout_refused() {
  local LC_ALL=C rest
  ROOST_JSONOUT_INT=null
  rest="${1#* }"
  [ "$rest" != "$1" ] || return 0
  case "${rest#* }" in ''|*[!0-9]*) return 0 ;; esac
  roost_jsonout_int "${1%% *}"
}

# roost_jsonout_emit COMMAND KEY KIND VALUE [KEY KIND VALUE]...
#
# Prints ONE document on one line: "schema" and "command" first, then each key
# in the order given. Built in full and printed by a single printf, so a failure
# half-way can never leave half a document on stdout. Returns 1, printing
# nothing, when encoding failed.
#
#   s  string
#   z  string, or null when VALUE is empty
#   i  integer, or null when VALUE is not a plain non-negative integer
#   b  true when VALUE is 1, else false
#   n  true when VALUE is 1, false when it is 0, null for anything else -- a
#      yes-or-no that can also be "not known" (`state --json`'s `verified`)
#   t  string, then a "lossy" key saying whether invalid UTF-8 was replaced
#   T  as t, with "lossy" true whatever the encoder found -- for text tmux may
#   r  raw JSON the caller already built from encoded values; "" is null
#      already have rewritten (roost_jsonout_looks_escaped)
#
# Every string value goes through ONE awk call, whatever the number of keys.
roost_jsonout_emit() {
  local LC_ALL=C
  local command="$1"; shift
  local -a keys kinds vals strs
  local i=0 j=0 n doc part
  keys=(); kinds=(); vals=(); strs=("$command")
  while [ "$#" -ge 3 ]; do
    keys[i]="$1"; kinds[i]="$2"; vals[i]="$3"; i=$((i + 1)); shift 3
  done
  n=$i; i=0; j=1
  while [ "$i" -lt "$n" ]; do
    case "${kinds[i]}" in
      s|t|T) strs[j]="${vals[i]}"; j=$((j + 1)) ;;
      z) if [ -n "${vals[i]}" ]; then strs[j]="${vals[i]}"; j=$((j + 1)); fi ;;
    esac
    i=$((i + 1))
  done
  roost_jsonout_encode "${strs[@]}" || return 1
  doc="{\"schema\":$ROOST_JSON_SCHEMA,\"command\":${ROOST_JSONOUT_STR[0]}"
  i=0; j=1
  while [ "$i" -lt "$n" ]; do
    case "${kinds[i]}" in
      s) part="${ROOST_JSONOUT_STR[j]}"; j=$((j + 1)) ;;
      t)
        part="${ROOST_JSONOUT_STR[j]}"
        if [ "${ROOST_JSONOUT_LOSSY:j:1}" = 1 ]; then part="$part,\"lossy\":true"; else part="$part,\"lossy\":false"; fi
        j=$((j + 1)) ;;
      T) part="${ROOST_JSONOUT_STR[j]},\"lossy\":true"; j=$((j + 1)) ;;
      z)
        if [ -n "${vals[i]}" ]; then part="${ROOST_JSONOUT_STR[j]}"; j=$((j + 1)); else part=null; fi ;;
      i) roost_jsonout_int "${vals[i]}"; part="$ROOST_JSONOUT_INT" ;;
      b) if [ "${vals[i]}" = 1 ]; then part=true; else part=false; fi ;;
      n) case "${vals[i]}" in 1) part=true ;; 0) part=false ;; *) part=null ;; esac ;;
      # Already JSON, built by the caller from values that went through
      # roost_jsonout_encode themselves (`spawn --json`'s `copied` list, #40).
      # Empty is null. Never handed a value that did not.
      r) part="${vals[i]:-null}" ;;
    esac
    doc="$doc,\"${keys[i]}\":$part"
    i=$((i + 1))
  done
  printf '%s}\n' "$doc"
}

# roost_jsonout_fail CMD -> the one new failure line, for an encoder that did not
# answer. Exit 1 with nothing on stdout: it can only happen with --json, so it
# changes no existing exit code.
roost_jsonout_fail() {
  echo "roost $1: could not encode JSON output" >&2
  exit 1
}

# --- text tmux may already have rewritten ------------------------------------
#
# MEASURED (throwaway servers, every single byte 0x01-0xFF): tmux 3.4 and 3.5a
# rewrite every argument a CLIENT sends before the server keeps it. A control
# byte becomes `\a \b \v \f \r` or `\ooo`, DEL becomes `\177`, and each byte of
# invalid UTF-8 becomes `\ooo`. Tab, newline and valid UTF-8 are kept. A
# backslash is NOT escaped. tmux 3.6 and 3.7c keep the bytes as sent.
#
# So on 3.4/3.5a, a reply written with `roost reply` or by a hook through
# `tmux set-option` is stored already rewritten, and every reader -- human
# `roost read` included -- gets the escape text back. It CANNOT be decoded
# exactly: an agent that wrote the ESC byte and an agent that wrote the four
# characters `\033` (any shell snippet in a reply) are stored identically, and
# the second is far commoner. Decoding would corrupt that common case to rescue
# the rare one. So --json leaves the text exactly as tmux holds it, identical to
# what human `roost read` prints, and says "lossy": true whenever the text holds
# a sequence tmux writes and the server is one that writes them.
#
# A non-UTF-8 WRITER is worse and undetectable: tmux 3.4, 3.5a and 3.7c store
# tab, newline and every non-ASCII byte from such a client as `_`, which is an
# ordinary character. docs/known-gaps.md records it.

# roost_jsonout_looks_escaped TEXT -> 0 when TEXT holds `\` followed by three
# octal digits or by one of a b f r v: the sequences the escaper above writes.
# No tmux call, so LC_ALL=C is safe here.
roost_jsonout_looks_escaped() {
  local LC_ALL=C
  case "$1" in
    *\\[0-7][0-7][0-7]*|*\\[abfrv]*) return 0 ;;
  esac
  return 1
}

# roost_jsonout_server_escapes TARGET -> 0 when this tmux server stores
# client-sent control bytes as escape text. Asked of the server itself rather
# than of a version table, so a patched or backported tmux answers for itself.
# display-message only prints; it changes nothing. A server that stores bytes
# echoes the \x01 back (or `_`, to a non-UTF-8 client); an escaping one echoes
# the four characters `\001`. Only called when the text already looks escaped,
# so the common reply costs no extra tmux call. No `local LC_ALL=C`: it runs tmux.
roost_jsonout_server_escapes() {
  [ "$(t display-message -p -t "$1" $'\x01' 2>/dev/null || true)" = '\001' ]
}

# --- reading tmux without trusting a delimiter --------------------------------

# roost_jsonout_list NFIELDS ID-FORMAT ROW-FORMAT TMUX-LIST-ARGS...
#
# Sets ROOST_JSONOUT_IDS (one id per object) and ROOST_JSONOUT_ROWS (one row per
# id, the fields joined by TAB, in the same order). Returns 0 when the one-call
# rows can be trusted, 1 when the caller must read field by field instead --
# ROOST_JSONOUT_IDS is still set then -- and 2 when tmux refused the listing.
#
# WHY THIS EXISTS. Measured on tmux 3.6: #{window_name} and #{session_name} come
# back vis-escaped, but a user option like @roost-name comes back RAW, and a
# newline in it splits a record -- `list-panes -a` printed 4 lines for 3 panes.
# `roost spawn` and `split` refuse such names; any `tmux set -p` does not. A
# tab in it shifts every field after it. Human `roost status` has always
# printed that mangled; a JSON consumer must not get a pane that does not exist.
#
# So the one-call rows are accepted only when all of these hold:
#   - the id list read BEFORE and AFTER the rows is identical
#   - there is exactly one row per id
#   - every row has exactly NFIELDS-1 tabs
#   - row i starts with id i and a tab
# A tab or newline inside any field breaks the count or the tab check. Pane,
# window and session ids are never reused within a server's life, so identical
# before/after lists mean nothing came or went in between -- which closes the
# one forging route, a crafted name plus a pane dying mid-read.
#
# Ids themselves (%N, @N, $N) never contain a tab or a newline.
roost_jsonout_list() {
  # No `local LC_ALL=C` here: this function runs tmux. See the file header.
  local nf="$1" idf="$2" rowf="$3"; shift 3
  local before rows after
  ROOST_JSONOUT_IDS=(); ROOST_JSONOUT_ROWS=()
  before="$(t "$@" -F "$idf" 2>/dev/null)" || return 2
  rows="$(t "$@" -F "$rowf" 2>/dev/null)" || rows=""
  after="$(t "$@" -F "$idf" 2>/dev/null)" || after=""
  roost_jsonout__trust "$nf" "$before" "$rows" "$after"
}

# roost_jsonout__trust NFIELDS BEFORE ROWS AFTER -> the checks above, on text
# already read. Split out of roost_jsonout_list so the byte-exact `read` and
# pattern work runs under LC_ALL=C and no tmux call does.
roost_jsonout__trust() {
  local LC_ALL=C
  local nf="$1" before="$2" rows="$3" after="$4" line n=0 i=0 tabs
  # The fallback reads the LATEST list, so a pane that appeared mid-read is
  # listed and one that vanished is not.
  if [ -n "$after" ]; then
    while IFS= read -r line; do ROOST_JSONOUT_IDS[n]="$line"; n=$((n + 1)); done <<EOF
$after
EOF
  fi
  [ "$before" = "$after" ] || return 1
  [ "$n" -gt 0 ] || return 0
  while IFS= read -r line; do
    [ "$i" -lt "$n" ] || return 1
    tabs="${line//[!$'\t']/}"
    [ "${#tabs}" -eq $((nf - 1)) ] || return 1
    case "$line" in
      "${ROOST_JSONOUT_IDS[i]}"$'\t'*) ;;
      *) return 1 ;;
    esac
    ROOST_JSONOUT_ROWS[i]="$line"; i=$((i + 1))
  done <<EOF
$rows
EOF
  [ "$i" -eq "$n" ] || return 1
  return 0
}

# roost_jsonout_split ROW -> ROOST_JSONOUT_F[0..], split on TAB. Not `IFS=$'\t'
# read`: tab is IFS whitespace, so runs of tabs collapse and every empty field
# -- an unset @agent_state, an unset @roost-name -- would vanish and shift the
# rest left.
roost_jsonout_split() {
  local LC_ALL=C
  local rest="$1" k=0
  ROOST_JSONOUT_F=()
  while :; do
    case "$rest" in
      *$'\t'*) ROOST_JSONOUT_F[k]="${rest%%$'\t'*}"; rest="${rest#*$'\t'}"; k=$((k + 1)) ;;
      *) ROOST_JSONOUT_F[k]="$rest"; return 0 ;;
    esac
  done
}

# --- screen -------------------------------------------------------------------

# roost_jsonout_screen TARGET LINES -> ROOST_JSONOUT_TEXT, the same lines
# bin/roost's screen_dump prints, without the final newline.
#
# It fails exactly where screen_dump fails -- a target tmux cannot find, a LINES
# tail refuses -- with the same message from the same program on stderr, with
# ONE exception: a blank screen. screen_dump's `grep -v` selects nothing there
# and exits 1, and under `pipefail` the command exits 1 with no output at all.
# The design settled that JSON mode answers that case with exit 0 and an empty
# "text": an idle pane is a result, not a failure. The human mode's exit 1 is
# untouched and tracked as its own bug.
roost_jsonout_screen() {
  local raw kept
  raw="$(t capture-pane -p -t "$1")" || return 1
  kept="$(printf '%s\n' "$raw" | grep -v '^[[:space:]]*$')" || kept=""
  ROOST_JSONOUT_TEXT="$(printf '%s\n' "$kept" | tail -n "$2")" || return 1
}

# --- status -------------------------------------------------------------------

# roost_jsonout_status -> the whole `roost status --json` document.
#
# Pane fields are read by format, exactly as the human `roost status` reads them
# (#{@agent_state}, #{@roost-name}), in both the one-call path and the fallback,
# so the two modes can never disagree about a value.
roost_jsonout_status() {
  # No `local LC_ALL=C` here: this function runs tmux. See the file header.
  # Nothing below needs it -- the byte work happens in roost_jsonout__trust,
  # roost_jsonout_split, roost_jsonout_int and roost_jsonout_encode, which set
  # it themselves.
  local kind=path trusted id k doc sep alive
  local -a strs s_name s_win s_att p_id p_sess p_wid p_widx p_wname p_pidx p_state p_since p_cmd p_name
  local -a p_sid p_cwd p_harness p_tr p_sub p_dialog p_answered p_bg p_ver p_ref p_was p_roost_id p_role p_wt p_wtb
  local -a p_process p_alive p_nick
  p_process=()
  p_alive=()
  local ns=0 np=0 j
  # The dialog record's reader (#142). Sourced here, where it is used, so no
  # other roost command pays for it; it runs nothing at source time.
  . "${BASH_SOURCE[0]%/*}/roost-answer.sh"
  case "$_SOCKET_FLAG" in -L) kind=name ;; esac
  strs=(status "$SOCKET" "$kind")

  if ! server_running; then
    roost_jsonout_encode "${strs[@]}" || roost_jsonout_fail status
    printf '{"schema":%s,"command":%s,"running":false,"socket":%s,"socket_kind":%s,"sessions":[],"panes":[]}\n' \
      "$ROOST_JSON_SCHEMA" "${ROOST_JSONOUT_STR[0]}" "${ROOST_JSONOUT_STR[1]}" "${ROOST_JSONOUT_STR[2]}"
    return 0
  fi

  # Sessions: id, name, windows, attached clients.
  trusted=0
  roost_jsonout_list 4 '#{session_id}' $'#{session_id}\t#{session_name}\t#{session_windows}\t#{session_attached}' list-sessions && trusted=1 || true
  k=0
  while [ "$k" -lt "${#ROOST_JSONOUT_IDS[@]}" ]; do
    id="${ROOST_JSONOUT_IDS[k]}"
    if [ "$trusted" -eq 1 ]; then
      roost_jsonout_split "${ROOST_JSONOUT_ROWS[k]}"
    else
      # One field per call. A session that vanished between the listing and
      # here is dropped rather than reported with empty fields.
      ROOST_JSONOUT_F=("$(t display-message -p -t "$id" '#{session_id}' 2>/dev/null || true)")
      if [ "${ROOST_JSONOUT_F[0]}" != "$id" ]; then k=$((k + 1)); continue; fi
      ROOST_JSONOUT_F[1]="$(t display-message -p -t "$id" '#{session_name}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[2]="$(t display-message -p -t "$id" '#{session_windows}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[3]="$(t display-message -p -t "$id" '#{session_attached}' 2>/dev/null || true)"
    fi
    s_name[ns]="${ROOST_JSONOUT_F[1]}"; s_win[ns]="${ROOST_JSONOUT_F[2]}"; s_att[ns]="${ROOST_JSONOUT_F[3]}"
    ns=$((ns + 1)); k=$((k + 1))
  done

  # Panes: the ten fields of the design, in its order, then the agent's
  # identity (#141). The free-form ones -- state, command, name and the four
  # identity values -- sit at the end only for readability; the tab check
  # guards every field wherever it is.
  #
  # The identity is read from @roost-transcript-path, NOT @roost-transcript:
  # the second is "<stamp> <path>", owned by the dialog hooks and removed after
  # every declined dialog (scripts/lib/roost-identity.sh's header says why the
  # two cannot be one option).
  #
  # Then @roost-subagents, the count Claude's SubagentStart and SubagentStop
  # keep (scripts/roost-agent-state, --subagent-hook). It rides in the same
  # list-panes call as the rest: a fifteenth field costs nothing, and a second
  # call would read the pane at a different instant from its state.
  #
  # Then @roost-dialog and @roost-answered (#142): which dialog a blocked pane
  # is showing, and whether `roost answer` has answered it. In the same call
  # for the same reason: `dialog` is null unless `state` says blocked, and the
  # two must be read at one instant for that to mean anything.
  #
  # Then @roost-background (#97): "<@agent_since> N" while a Claude pane is
  # held at working by background work still running in it, written by its
  # Stop hook. Same call, same reason as the dialog: it means something only
  # beside the @agent_since read in the same instant.
  #
  # Then @roost-verified and @roost-refused (#105): what the report filter
  # found for the stamp, and the last report it refused. The first is tied to
  # @agent_since like the hold record, so it rides in the same call for the
  # same reason; the second is not tied to a stamp and only comes along.
  #
  # Then @roost-was (#191 Part 3, spec §5.4): the pane id a restored pane had
  # before the reboot, so a person or a coordinator who knows the old id finds
  # the pane. It only comes along.
  #
  # Then @roost-worktree and @roost-worktree-branch (#40,
  # docs/airig/specs/2026-12-01-worktree-spawn-and-fanout-design.md §4.7):
  # the worktree `spawn --worktree` made for the pane, and its branch. They
  # only come along.
  # Then @roost-agent-process (#361), the identity stamp used to look up
  # all recorded agent processes in one process-table snapshot.
  trusted=0
  roost_jsonout_list 27 '#{pane_id}' $'#{pane_id}\t#{session_name}\t#{window_id}\t#{window_index}\t#{window_name}\t#{pane_index}\t#{@agent_state}\t#{@agent_since}\t#{pane_current_command}\t#{@roost-name}\t#{@roost-session}\t#{@roost-cwd}\t#{@roost-harness}\t#{@roost-transcript-path}\t#{@roost-subagents}\t#{@roost-dialog}\t#{@roost-answered}\t#{@roost-background}\t#{@roost-verified}\t#{@roost-refused}\t#{@roost-was}\t#{@roost-id}\t#{@roost-role}\t#{@roost-worktree}\t#{@roost-worktree-branch}\t#{@roost-agent-process}\t#{@roost-nick}' list-panes -a && trusted=1 || true
  k=0
  while [ "$k" -lt "${#ROOST_JSONOUT_IDS[@]}" ]; do
    id="${ROOST_JSONOUT_IDS[k]}"
    if [ "$trusted" -eq 1 ]; then
      roost_jsonout_split "${ROOST_JSONOUT_ROWS[k]}"
    else
      ROOST_JSONOUT_F=("$(t display-message -p -t "$id" '#{pane_id}' 2>/dev/null || true)")
      if [ "${ROOST_JSONOUT_F[0]}" != "$id" ]; then k=$((k + 1)); continue; fi
      ROOST_JSONOUT_F[1]="$(t display-message -p -t "$id" '#{session_name}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[2]="$(t display-message -p -t "$id" '#{window_id}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[3]="$(t display-message -p -t "$id" '#{window_index}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[4]="$(t display-message -p -t "$id" '#{window_name}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[5]="$(t display-message -p -t "$id" '#{pane_index}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[6]="$(t display-message -p -t "$id" '#{@agent_state}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[7]="$(t display-message -p -t "$id" '#{@agent_since}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[8]="$(t display-message -p -t "$id" '#{pane_current_command}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[9]="$(t display-message -p -t "$id" '#{@roost-name}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[10]="$(t display-message -p -t "$id" '#{@roost-session}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[11]="$(t display-message -p -t "$id" '#{@roost-cwd}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[12]="$(t display-message -p -t "$id" '#{@roost-harness}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[13]="$(t display-message -p -t "$id" '#{@roost-transcript-path}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[14]="$(t display-message -p -t "$id" '#{@roost-subagents}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[15]="$(t display-message -p -t "$id" '#{@roost-dialog}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[16]="$(t display-message -p -t "$id" '#{@roost-answered}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[17]="$(t display-message -p -t "$id" '#{@roost-background}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[18]="$(t display-message -p -t "$id" '#{@roost-verified}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[19]="$(t display-message -p -t "$id" '#{@roost-refused}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[20]="$(t display-message -p -t "$id" '#{@roost-was}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[21]="$(t display-message -p -t "$id" '#{@roost-id}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[22]="$(t display-message -p -t "$id" '#{@roost-role}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[23]="$(t display-message -p -t "$id" '#{@roost-worktree}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[24]="$(t display-message -p -t "$id" '#{@roost-worktree-branch}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[25]="$(t display-message -p -t "$id" '#{@roost-agent-process}' 2>/dev/null || true)"
      ROOST_JSONOUT_F[26]="$(t display-message -p -t "$id" '#{@roost-nick}' 2>/dev/null || true)"
    fi
    p_id[np]="${ROOST_JSONOUT_F[0]}"; p_sess[np]="${ROOST_JSONOUT_F[1]}"; p_wid[np]="${ROOST_JSONOUT_F[2]}"
    p_widx[np]="${ROOST_JSONOUT_F[3]}"; p_wname[np]="${ROOST_JSONOUT_F[4]}"; p_pidx[np]="${ROOST_JSONOUT_F[5]}"
    p_state[np]="${ROOST_JSONOUT_F[6]}"; p_since[np]="${ROOST_JSONOUT_F[7]}"; p_cmd[np]="${ROOST_JSONOUT_F[8]}"
    p_name[np]="${ROOST_JSONOUT_F[9]}"
    p_sid[np]="${ROOST_JSONOUT_F[10]}"; p_cwd[np]="${ROOST_JSONOUT_F[11]}"
    p_harness[np]="${ROOST_JSONOUT_F[12]}"; p_tr[np]="${ROOST_JSONOUT_F[13]}"
    p_sub[np]="${ROOST_JSONOUT_F[14]}"
    p_dialog[np]="${ROOST_JSONOUT_F[15]}"; p_answered[np]="${ROOST_JSONOUT_F[16]}"
    p_bg[np]="${ROOST_JSONOUT_F[17]}"
    p_ver[np]="${ROOST_JSONOUT_F[18]}"; p_ref[np]="${ROOST_JSONOUT_F[19]}"
    p_was[np]="${ROOST_JSONOUT_F[20]:-}"
    p_roost_id[np]="${ROOST_JSONOUT_F[21]:-}"; p_role[np]="${ROOST_JSONOUT_F[22]:-}"
    p_wt[np]="${ROOST_JSONOUT_F[23]:-}"; p_wtb[np]="${ROOST_JSONOUT_F[24]:-}"
    p_process[np]="${ROOST_JSONOUT_F[25]:-}"
    p_nick[np]="${ROOST_JSONOUT_F[26]:-}"
    np=$((np + 1)); k=$((k + 1))
  done

  if [ "$np" -gt 0 ]; then
    . "${BASH_SOURCE[0]%/*}/roost-agent-process.sh"
    if alive="$(roost_agent_process_alive "${p_process[@]}")"; then
      IFS=' ' read -r -a p_alive <<< "$alive"
    fi
  fi

  # Every string in the document, in document order, through ONE awk call.
  k=0; while [ "$k" -lt "$ns" ]; do strs+=("${s_name[k]}"); k=$((k + 1)); done
  k=0
  while [ "$k" -lt "$np" ]; do
    strs+=("${p_id[k]}" "${p_sess[k]}" "${p_wid[k]}" "${p_wname[k]}" "${p_state[k]}" "${p_cmd[k]}" "${p_name[k]}"
      "${p_sid[k]}" "${p_cwd[k]}" "${p_harness[k]}" "${p_tr[k]}" "${p_roost_id[k]}" "${p_role[k]}"
      "${p_wt[k]}" "${p_wtb[k]}" "${p_nick[k]}")
    k=$((k + 1))
  done
  roost_jsonout_encode "${strs[@]}" || roost_jsonout_fail status

  doc="{\"schema\":$ROOST_JSON_SCHEMA,\"command\":${ROOST_JSONOUT_STR[0]},\"running\":true,\"socket\":${ROOST_JSONOUT_STR[1]},\"socket_kind\":${ROOST_JSONOUT_STR[2]},\"sessions\":["
  j=3; k=0; sep=""
  while [ "$k" -lt "$ns" ]; do
    doc="$doc$sep{\"name\":${ROOST_JSONOUT_STR[j]}"; j=$((j + 1))
    roost_jsonout_int "${s_win[k]}"; doc="$doc,\"windows\":$ROOST_JSONOUT_INT"
    roost_jsonout_int "${s_att[k]}"; doc="$doc,\"attached_clients\":$ROOST_JSONOUT_INT}"
    sep=","; k=$((k + 1))
  done
  doc="$doc],\"panes\":["
  k=0; sep=""
  while [ "$k" -lt "$np" ]; do
    doc="$doc$sep{"
    if [ -n "${p_roost_id[k]}" ]; then doc="$doc\"roost_id\":${ROOST_JSONOUT_STR[j + 11]}"; else doc="$doc\"roost_id\":null"; fi
    if [ -n "${p_role[k]}" ]; then doc="$doc,\"role\":${ROOST_JSONOUT_STR[j + 12]}"; else doc="$doc,\"role\":null"; fi
    doc="$doc,\"id\":${ROOST_JSONOUT_STR[j]},\"session\":${ROOST_JSONOUT_STR[j + 1]},\"window_id\":${ROOST_JSONOUT_STR[j + 2]}"
    roost_jsonout_int "${p_widx[k]}"; doc="$doc,\"window_index\":$ROOST_JSONOUT_INT"
    doc="$doc,\"window_name\":${ROOST_JSONOUT_STR[j + 3]}"
    roost_jsonout_int "${p_pidx[k]}"; doc="$doc,\"pane_index\":$ROOST_JSONOUT_INT"
    # name is null when unset OR empty: the human line treats both alike.
    if [ -n "${p_name[k]}" ]; then doc="$doc,\"name\":${ROOST_JSONOUT_STR[j + 6]}"; else doc="$doc,\"name\":null"; fi
    doc="$doc,\"command\":${ROOST_JSONOUT_STR[j + 5]}"
    doc="$doc,\"agent_alive\":${p_alive[k]:-null}"
    if [ -n "${p_state[k]}" ]; then doc="$doc,\"state\":${ROOST_JSONOUT_STR[j + 4]}"; else doc="$doc,\"state\":null"; fi
    roost_jsonout_int "${p_since[k]}"; doc="$doc,\"since\":$ROOST_JSONOUT_INT"
    # The agent's identity (#141): always present, null when unknown -- a plain
    # shell pane has four nulls. `session_id`, not `session`: `session` above
    # is the TMUX session's name and has been since schema 1, so reusing the
    # key would change a field's meaning, which is a schema bump by the rule
    # in docs/airig/specs/2026-09-15-json-output-design.md. The record file
    # carries the same name.
    if [ -n "${p_sid[k]}" ]; then doc="$doc,\"session_id\":${ROOST_JSONOUT_STR[j + 7]}"; else doc="$doc,\"session_id\":null"; fi
    if [ -n "${p_cwd[k]}" ]; then doc="$doc,\"cwd\":${ROOST_JSONOUT_STR[j + 8]}"; else doc="$doc,\"cwd\":null"; fi
    if [ -n "${p_harness[k]}" ]; then doc="$doc,\"harness\":${ROOST_JSONOUT_STR[j + 9]}"; else doc="$doc,\"harness\":null"; fi
    if [ -n "${p_tr[k]}" ]; then doc="$doc,\"transcript\":${ROOST_JSONOUT_STR[j + 10]}"; else doc="$doc,\"transcript\":null"; fi
    # How many subagents a Claude pane is running (Phase 0 lane D): an integer,
    # 0 once every subagent has stopped, and null for a pane that has never
    # seen a subagent event -- which is every pane of every other harness,
    # since only Claude's hooks keep the count. Through roost_jsonout_int like
    # `since`, so a value that is not a plain integer is null rather than
    # invalid JSON. Additive under the schema-1 rule. It is a count, not a
    # badge: `state` says whether the agent is busy, this says how many
    # helpers it has out, and the turn-over design (#97) owns the relation
    # between the two.
    roost_jsonout_int "${p_sub[k]}"; doc="$doc,\"subagents\":$ROOST_JSONOUT_INT"
    # How many background tasks hold a Claude pane at working (#97): the
    # count from @roost-background, only while that record's first word is
    # the pane's @agent_since (a record from an earlier stamp says nothing
    # about this turn), else null. null, never 0, is also what a count of
    # `?` gives -- a list roost could not read, so a pane held without a
    # number -- and what every pane that is not held reads, including an
    # older Claude that sends no list at all (the design's Q5 limits: a
    # caller can tell "none running" from "could not see" only because 0
    # is never made up here). Additive under the schema-1 rule.
    roost_jsonout_background "${p_since[k]}" "${p_bg[k]}"; doc="$doc,\"background\":$ROOST_JSONOUT_INT"
    # Whether the report that made this stamp came from inside the pane's
    # process tree (#105, step 4 of the turn-over design): true when the
    # filter walked it there, false when the walk could not run and the
    # report was accepted unverified (the human's Q4 -- a container, a
    # failing `ps`), null before any report and for a stamp from before the
    # filter. Then `refused`: the epoch of the last report the filter turned
    # away, or null. Both are additive under the schema-1 rule.
    #
    # `verified` is null too on a pane with NO badge (fix round 1, found by
    # review): a refused report that unsets a done badge leaves @agent_since,
    # so the record still matched it and read `state: null, verified: true`,
    # which a reader can take for a checked badge. The mark describes a
    # badge, and there is none.
    roost_jsonout_verified "${p_state[k]:+${p_since[k]}}" "${p_ver[k]}"; doc="$doc,\"verified\":$ROOST_JSONOUT_BOOL"
    roost_jsonout_refused "${p_ref[k]}"; doc="$doc,\"refused\":$ROOST_JSONOUT_INT"
    # Which dialog a blocked pane shows, and whether it was answered (#142,
    # docs/airig/specs/2026-09-30-roost-answer-design.md §4.3): always present,
    # null unless the pane reads blocked AND carries a record whose every word
    # checks out. `fingerprint` is what `roost answer --expect` takes.
    # `answered` is how a reader tells "a dialog is open" from "blocked, and
    # the approved tool is still running" -- a pane reads blocked for the whole
    # run of an approved tool (M6 there), so a board that shows "needs you"
    # from `state` alone will show it for a pane that needs nothing. Every word
    # is hex, a fixed word or a digit, checked by the parser, so it needs no
    # trip through the encoder. Additive under the schema-1 rule.
    roost_answer_dialog_json "${p_state[k]}" "${p_dialog[k]}" "${p_answered[k]}"
    doc="$doc,\"dialog\":$ROOST_ANSWER_JSON"
    # The pane id it had before a restore (#191 Part 3, §5.4), or null. Only
    # a `%` and digits ever stand: anything else a person set by hand is null,
    # so it needs no trip through the encoder. Additive under the schema-1
    # rule, last so every field before it keeps its place.
    case "${p_was[k]}" in
      %[0-9]*) case "${p_was[k]#%}" in *[!0-9]*) doc="$doc,\"was\":null" ;; *) doc="$doc,\"was\":\"${p_was[k]}\"" ;; esac ;;
      *) doc="$doc,\"was\":null" ;;
    esac
    # The worktree `spawn --worktree` made for this pane and its branch (#40,
    # §4.7), or null for a pane it did not make. Additive under the schema-1
    # rule, after `was` so every field before them keeps its place.
    if [ -n "${p_wt[k]}" ]; then doc="$doc,\"worktree\":${ROOST_JSONOUT_STR[j + 13]}"; else doc="$doc,\"worktree\":null"; fi
    if [ -n "${p_wtb[k]}" ]; then doc="$doc,\"branch\":${ROOST_JSONOUT_STR[j + 14]}"; else doc="$doc,\"branch\":null"; fi
    if [ -n "${p_nick[k]}" ]; then doc="$doc,\"nick\":${ROOST_JSONOUT_STR[j + 15]}}"; else doc="$doc,\"nick\":null}"; fi
    j=$((j + 16)); sep=","; k=$((k + 1))
  done
  printf '%s]}\n' "$doc"
}

# Failure reporting must work even if the ordinary string encoder failed.
# All three words come from send's delivery tracker, never from the target.
roost_jsonout_send_failure() {
  printf '{"schema":%s,"command":"send","delivery":"%s"}\n' "$ROOST_JSON_SCHEMA" "$1"
}
