# roost-resume.sh — bringing a conversation back (#57, #191): the per-harness
# resume command, the directory a resume runs in, and the check that the
# harness still holds the conversation before anything is killed or launched.
#
# Sourced by bin/roost's `revive` arm (and, from Part 3, by restore's resume
# engine). The design, and every measurement these rules rest on, is
# docs/airig/specs/2026-10-24-persistent-sessions-design.md: §2.8 the resume
# table, §5.1 which directory, §5.1a the store check, §4.1 `revive`. The plan's
# "Names this plan fixes" table says what else lands here: `claims/` and
# `revive`'s core (Part 2), the printed store listings (Part 6).
#
# NOTHING HERE EVALUATES A VALUE. A session id, a transcript path and a
# directory come from pane options, the pane record or (Part 3) a saved shape —
# files a person may have edited or copied from another machine. So a harness
# is looked up in the table below or refused; an id must pass its adapter's
# shape before it goes anywhere; a command is an argv, one word per line,
# never a string a shell will read; a directory is passed as an argument.
#
# Every function is bash 3.2 safe and `set -u` clean: bin/roost runs on macOS
# /bin/bash.

# roost_have (scripts/lib/roost-have.sh): "is the harness installed?" must not
# be answered by roost's own shims/claude, shims/opencode, shims/agy or
# shims/codex, which are first on
# PATH in a roost pane and have no harness behind them on a machine without
# one. Sourced relative to THIS file, guarded like roost-adapters.sh's sibling.
if ! declare -f roost_have >/dev/null 2>&1; then
  . "$(cd -P "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/roost-have.sh"
fi

# The harness homes, each read the way the harness reads it, so a store check
# looks where the harness itself would. scripts/lib/roost-adapters.sh has the
# same defaults for the install side; these are the store side.
roost_resume__claude_home() { printf '%s' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"; }
roost_resume__codex_home()  { printf '%s' "${CODEX_HOME:-$HOME/.codex}"; }
roost_resume__copilot_home() { printf '%s' "${COPILOT_HOME:-$HOME/.copilot}"; }
roost_resume__pi_home()     { printf '%s' "${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"; }

# roost_resume_env_argv HARNESS -> prints, one word per line, the `env` words
# that go in front of the resume argv so the harness reads the SAME store the
# check read (review round 1, Codex B5). The store check reads the harness's
# home variable in revive's own environment; the respawned process takes its
# environment from the tmux server, which may have been started with another
# home, or none. So the launch says it outright: the home variable as revive
# saw it — `VAR=value` when set, `-u VAR` when not, since then the check read
# the default under HOME and the server's value must not win — and HOME
# itself, which every default is built on.
#
# `env` in the argv rather than tmux's `-e`: `-e` can only SET a variable,
# and the unset case is the one a server-wide value would otherwise win.
roost_resume_env_argv() {
  local v
  case "$1" in
    agy)
      printf '%s\n' env "HOME=$HOME"
      return 0 ;;
    claude) v=CLAUDE_CONFIG_DIR ;;
    codex) v=CODEX_HOME ;;
    copilot) v=COPILOT_HOME ;;
    pi) v=PI_CODING_AGENT_DIR ;;
    *) return 0 ;;
  esac
  printf '%s\n' env
  # `-u` first: `env` reads options only before the first NAME=value, and
  # takes a later `-u` as the command to run (measured on macOS).
  [ -n "${!v+set}" ] || printf -- '-u\n%s\n' "$v"
  [ -n "${HOME:-}" ] && printf 'HOME=%s\n' "$HOME"
  if [ -n "${!v+set}" ]; then printf '%s=%s\n' "$v" "${!v}"; fi
  return 0
}

# roost_resume__uuid ID — a UUID, 8-4-4-4-12 hex digits. Four harnesses use
# one (§2.1–2.4: Claude's session id, codex's rollout uuid, copilot's session,
# pi's UUIDv7). Checked letter by letter: a glob below is built from the id, so
# an id holding `*`, `?`, `[` or `/` must never get that far, and this shape
# admits none of them.
roost_resume__uuid() {
  local id="$1"
  [ "${#id}" -eq 36 ] || return 1
  case "$id" in
    ????????-????-????-????-????????????) ;;
    *) return 1 ;;
  esac
  case "${id//-/}" in
    *[!0-9a-fA-F]*) return 1 ;;
  esac
  return 0
}

# roost_resume__id_ok HARNESS ID — the adapter's own shape for an id.
# opencode's ids are `ses_…`; it gets identity's general rule (letters, digits,
# `. _ : -`, not starting with `-`, at most 128), since its command is only
# ever printed (§2.8: its store check is not measured).
roost_resume__id_ok() {
  case "$1" in
    # agy names its conversation directory with a lowercase UUID.
    agy) [[ "$2" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] ;;
    claude|codex|copilot|pi) roost_resume__uuid "$2" ;;
    opencode)
      [ -n "$2" ] && [ "${#2}" -le 128 ] || return 1
      case "$2" in -*|*[!A-Za-z0-9._:-]*) return 1 ;; esac
      return 0 ;;
    *) return 1 ;;
  esac
}

# roost_resume__path_ok PATH — an absolute path with no control character. A
# transcript is printed one word per line below and read back the same way,
# so a newline would split it into two words.
roost_resume__path_ok() {
  case "$1" in /*) ;; *) return 1 ;; esac
  case "$1" in *[[:cntrl:]]*) return 1 ;; esac
  return 0
}

# roost_resume_command HARNESS ID TRANSCRIPT -> prints the resume argv, one
# word per line (§2.8's "resume by id" column).
#   0  a command to run
#   3  opencode: printed, NOT to be run. `opencode -s ID` creates the session
#      when the id is unknown (§2.5, from its own --help), and its store check
#      is not measured, so a resume of a lost id would "succeed" into an empty
#      conversation. The caller prints it for a person and launches nothing.
#   1  refused, ROOST_RESUME_WHY says why: a harness with no row, or an id that
#      fails its adapter's shape
#
#   claude    claude --resume ID
#   codex     codex resume ID
#   copilot   copilot --resume=ID   (one word: the flag takes `=`)
#   pi        pi --session PATH     when the session file is known — measured
#                                   to resume with no dialog from any directory
#                                   (§2.4) — else pi --session ID
#   opencode  opencode -s ID        (return 3)
roost_resume_command() {
  local h="$1" id="$2" tr="${3:-}"
  ROOST_RESUME_WHY=""
  if ! roost_resume__id_ok "$h" "$id"; then
    case "$h" in
      agy|claude|codex|copilot|pi|opencode) ROOST_RESUME_WHY="'$id' is not a $h session id" ;;
      *) ROOST_RESUME_WHY="no resume command for harness '$h'" ;;
    esac
    return 1
  fi
  case "$h" in
    agy)      printf '%s\n' agy --conversation "$id" ;;
    claude)   printf '%s\n' claude --resume "$id" ;;
    codex)    printf '%s\n' codex resume "$id" ;;
    copilot)  printf '%s\n' copilot "--resume=$id" ;;
    pi)
      if [ -n "$tr" ] && roost_resume__path_ok "$tr"; then
        printf '%s\n' pi --session "$tr"
      else
        printf '%s\n' pi --session "$id"
      fi ;;
    opencode) printf '%s\n' opencode -s "$id"; return 3 ;;
  esac
  return 0
}

# roost_resume_first_cwd FILE -> prints the first `"cwd":"…"` value in a Claude
# transcript; 1 when there is none or it cannot be used.
#
# The spec's read, exactly (§5.1): `grep -m1 -o` stops at the first MATCHING
# LINE but prints every match on it, so `head -n 1` takes the first of two on
# one line. No JSON parser. A value holding a backslash is a JSON escape (`\"`,
# `\\`, `\u…`), and is refused rather than decoded: a decoder written here
# would be a second, untested JSON reader, and a wrong decode resumes in the
# wrong directory, which is what §5.1 exists to stop. The pattern stops at the
# first `"`, so an escaped quote leaves a trailing `\` and is refused too.
roost_resume_first_cwd() {
  local v
  [ -f "$1" ] || return 1
  v="$(grep -m1 -o '"cwd":"[^"]*"' "$1" 2>/dev/null | head -n 1)"
  [ -n "$v" ] || return 1
  v="${v#\"cwd\":\"}"
  v="${v%\"}"
  case "$v" in *\\*) return 1 ;; esac
  roost_resume__path_ok "$v" || return 1
  printf '%s\n' "$v"
}

# roost_resume_dir HARNESS TRANSCRIPT SESSION_CWD CWD -> prints the directory a
# resume runs in (§5.1), and sets ROOST_RESUME_DIR to it, so a caller that
# needs ROOST_RESUME_WHY can call it without a $(...) subshell, which would
# lose the reason; 1, ROOST_RESUME_WHY set, when there is none to use.
# It CHOOSES; it does not ask whether the directory exists — that is the
# caller's exit 15, said in the caller's words.
#
#   SESSION_CWD  the identity's cwd (@roost-cwd, the record's `cwd`)
#   CWD          the pane's own #{pane_current_path}; empty for a gone pane
#
#   claude   the transcript's own first `cwd`. Never a folder name derived
#            from a path (§2.1: the `.` of `.claude` is written `-` too), and
#            NOT required to equal SESSION_CWD or CWD: the transcript is the
#            conversation's own file, so its cwd is the project by definition,
#            and requiring a match refused §2.6's live case — an identity cwd
#            in a removed worktree, the transcript filed under the root.
#            Probe 2.2 (docs/airig/probes/persist-2-refiled-cwd.md): a resume
#            elsewhere leaves the first line as it was. No transcript, or no
#            usable cwd line: refused, never a guess.
#   pi       SESSION_CWD, else CWD: `pi --session PATH` returns to the
#            session's own directory from anywhere (§2.4), so this is only
#            where the process starts.
#   agy, codex, copilot, opencode
#            SESSION_CWD, else CWD.
roost_resume_dir() {
  local h="$1" tr="${2:-}" scwd="${3:-}" cwd="${4:-}" d
  ROOST_RESUME_WHY="" ROOST_RESUME_DIR=""
  case "$h" in
    claude)
      if [ -z "$tr" ]; then
        ROOST_RESUME_WHY="no transcript to read its directory from"; return 1
      fi
      if ! d="$(roost_resume_first_cwd "$tr")"; then
        ROOST_RESUME_WHY="the transcript $tr names no usable directory"; return 1
      fi
      ROOST_RESUME_DIR="$d"; printf '%s\n' "$d" ;;
    agy|pi|codex|copilot|opencode)
      d="$scwd"; [ -n "$d" ] || d="$cwd"
      if [ -z "$d" ] || ! roost_resume__path_ok "$d"; then
        ROOST_RESUME_WHY="no directory recorded"; return 1
      fi
      ROOST_RESUME_DIR="$d"; printf '%s\n' "$d" ;;
    *) ROOST_RESUME_WHY="no resume rule for harness '$h'"; return 1 ;;
  esac
}

# roost_resume__one_file HOME SUBDIR PREFIX SUFFIX — set ROOST_RESUME_FILE to
# the one existing path HOME/SUBDIR/*/PREFIX…SUFFIX names; 1 when there are
# none, or more than one. Exactly one, never "the newest": a key is a
# conversation's own id, so two files carrying it are two conversations roost
# cannot tell apart, and picking one is a guess.
#
# Only the `*` parts are a glob. HOME, SUBDIR and SUFFIX (which holds the id)
# are QUOTED, so they are taken byte for byte: a home with a space was split
# into two words, and one with a `[` read as a character class — either way a
# conversation the store holds read as a miss (review round 1, Codex B6,
# Fable N6). PREFIX is the glob before the id (`*_` for pi, empty for Claude).
roost_resume__one_file() {
  local f n=0
  ROOST_RESUME_FILE=""
  # The one place a glob expands: the two `*`, and PREFIX when it is `*_`.
  for f in "$1/$2"/*/$3"$4"; do
    [ -e "$f" ] || continue
    n=$((n + 1))
    ROOST_RESUME_FILE="$f"
  done
  [ "$n" -eq 1 ] && return 0
  ROOST_RESUME_FILE=""
  return 1
}

# roost_resume_exact_id HARNESS ID -> prints the one store file whose NAME
# carries ID; 1 when there are none or more than one (§4.1 step 1). For a
# pane record written before the record kept `transcript` (Task 2.3): that is
# the key's own file, not the newest file in a directory, so it is not a guess.
#   claude  ${CLAUDE_CONFIG_DIR:-~/.claude}/projects/*/<id>.jsonl
#   pi      ${PI_CODING_AGENT_DIR:-~/.pi/agent}/sessions/*/*_<id>.jsonl
# No folder name is derived from a directory: the `*` stands for it.
roost_resume_exact_id() {
  roost_resume__uuid "$2" || return 1
  case "$1" in
    claude) roost_resume__one_file "$(roost_resume__claude_home)" projects "" "$2.jsonl" || return 1 ;;
    pi)     roost_resume__one_file "$(roost_resume__pi_home)" sessions '*_' "$2.jsonl" || return 1 ;;
    *) return 1 ;;
  esac
  printf '%s\n' "$ROOST_RESUME_FILE"
}

# roost_resume_store_check HARNESS ID TRANSCRIPT — does the harness still hold
# this conversation (§5.1a, §2.8's "store check" column)? Asked BEFORE anything
# is killed or launched: every harness measured exits 1 at once on an unknown
# id, and roost-pane-shell `exec`s it, so a resume of a lost conversation
# would kill the pane's shell for nothing. Claude's own 30-day transcript
# cleanup makes that the everyday fate of a pane idle for a month.
#   0  held; ROOST_RESUME_FILE names the file or directory found
#   1  a miss: zero matches, or more than one
#   3  opencode: not checked (its store is a database, the check unmeasured)
#
#   claude   the recorded transcript exists, else exactly one
#            projects/*/<id>.jsonl
#   codex    exactly one $CODEX_HOME/sessions/**/rollout-*-<id>.jsonl, found
#            with `find` (bash 3.2 has no `**`)
#   copilot  $COPILOT_HOME/session-state/<id>/ is a directory
#   pi       the recorded session file exists, else exactly one
#            sessions/*/*_<id>.jsonl
roost_resume_store_check() {
  local h="$1" id="$2" tr="${3:-}" d n
  ROOST_RESUME_FILE=""
  if [ "$h" = opencode ]; then return 3; fi
  roost_resume__id_ok "$h" "$id" || return 1
  case "$h" in
    agy)
      # --conversation looks in this home's brain even if an old pane
      # recorded a readable transcript under a different home.
      d="$HOME/.gemini/antigravity-cli/brain/$id/.system_generated/logs/transcript.jsonl"
      roost_resume__path_ok "$d" && [ -f "$d" ] || return 1
      ROOST_RESUME_FILE="$d" ;;
    claude|pi)
      if [ -n "$tr" ] && roost_resume__path_ok "$tr" && [ -f "$tr" ]; then
        ROOST_RESUME_FILE="$tr"; return 0
      fi
      roost_resume_exact_id "$h" "$id" >/dev/null || return 1 ;;
    codex)
      d="$(roost_resume__codex_home)/sessions"
      [ -d "$d" ] || return 1
      # The id is a checked UUID, so it is safe inside -name's pattern.
      n="$(find "$d" -type f -name "rollout-*-$id.jsonl" 2>/dev/null | head -n 3)"
      case "$n" in
        "") return 1 ;;
        *"
"*) return 1 ;;
      esac
      ROOST_RESUME_FILE="$n" ;;
    copilot)
      d="$(roost_resume__copilot_home)/session-state/$id"
      [ -d "$d" ] || return 1
      ROOST_RESUME_FILE="$d" ;;
    *) return 1 ;;
  esac
  return 0
}

# ---------------------------------------------------------------------------
# The printed store listings (#191 Part 6, §5.6, §2.8's "source if roost has
# no key" column, §9 Q4 = A). For a pane that ran Claude or codex and has no
# usable key — no id recorded (the 13 Claude panes of §2.6, a codex pane on
# codex's shared app-server: one that skipped roost's codex shim, #145), or a
# stale one (§3.2) — every conversation the harness holds
# for the pane's directory, newest first, as ready-to-type resume lines.
#
# PRINTED, NEVER RUN. Several panes share one directory, so the newest
# conversation in it is a guess, and a guessed resume into the wrong pane is
# exactly what §5.1 exists to stop. Nothing here returns an argv, and no
# caller passes these lines to anything but stderr: a person reads them and
# picks one.

# roost_resume__mtime FILE -> prints FILE's mtime in epoch seconds; 1 when it
# cannot be read. stat's two dialects, GNU first and each answer checked to be
# a number: GNU stat ALSO takes `-f %m` (`-f` is its file-system mode) and
# prints something that is not an mtime (found in the container by Part 3's
# --recent, roost_restore__will_resume, which reads it the same way).
roost_resume__mtime() {
  local m
  m="$(stat -c %Y "$1" 2>/dev/null || true)"
  case "$m" in ''|*[!0-9]*) m="$(stat -f %m "$1" 2>/dev/null || true)" ;; esac
  case "$m" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s\n' "$m"
}

# roost_resume__claude_folder DIR -> prints the name Claude gives DIR's
# project folder under projects/, by the rule Probe 6.1 MEASURED
# (docs/airig/probes/persist-6-claude-folders.md, Claude Code 2.1.319): every
# UTF-16 code unit of the path that is not an ASCII letter or digit is `-`.
# So `/`, `.`, `_` and a space are each `-` (`w_1`, `w.1` and `w 1` share one
# folder), a two- or three-byte UTF-8 character is one `-`, and a four-byte
# one — two UTF-16 code units — is `--`.
#
# Read byte by byte under LC_ALL=C, whatever the caller's locale: a bracket
# like `[^A-Za-z0-9]` matches a CHARACTER in a UTF-8 locale and a BYTE in C,
# so the same sed would give `é` one `-` on one machine and two on another. In
# C the UTF-8 shape is spelled out instead: a lead byte and its continuation
# bytes become one `-`, or two for a four-byte lead. A stray continuation byte
# (a path that is not UTF-8, unmeasured) is a `-` of its own; the name may then
# be wrong, and a wrong name only shortens the list (§5.6).
#
# This name only NARROWS which files are opened. It decides nothing: a folder
# holds other directories' conversations too, so each transcript is kept by
# its own first `cwd` (roost_resume_listing). Past 200 characters Claude cuts
# the name and adds `-` and a suffix this probe did not decode; the caller
# globs for that.
roost_resume__claude_folder() {
  local b0 b1 b2 b3 b4
  b0="$(printf '\200')"; b1="$(printf '\277')"
  b2="$(printf '\300')"; b3="$(printf '\357')"; b4="$(printf '\360')"
  printf '%s\n' "$1" | LC_ALL=C sed \
    -e "s/[$b4-$(printf '\367')][$b0-$b1]*/--/g" \
    -e "s/[$b2-$b3][$b0-$b1]*/-/g" \
    -e 's/[^A-Za-z0-9]/-/g'
}

# roost_resume__codex_cwd FILE -> prints the `cwd` of a codex rollout's
# `session_meta`, read from its FIRST LINE only (§2.8, the plan's Task 6.4:
# `grep -o`, no parser); 1 when the first line is not a session_meta or holds
# no usable cwd. Refused, never decoded, when the value holds a backslash —
# roost_resume_first_cwd's rule, for the same reason: a JSON escape decoded
# by a second, untested reader names the wrong directory.
roost_resume__codex_cwd() {
  # `l` starts empty, not merely declared: when the read below fails (an
  # unreadable rollout) it assigns nothing, and bash 5 under `set -u` then
  # stops at `[ -n "$l" ]` with "l: unbound variable" — bash 3.2 reads a
  # declared-only local as empty, so only CI's Ubuntu runner, a normal
  # user who cannot read a mode-000 file, saw it (fix round 3).
  local l="" v
  # The redirection's own error (a rollout no one may read, a file removed
  # since `find` listed it) goes to /dev/null with it: `2>/dev/null` written
  # after `< "$1"` on the `read` silences `read`, not the redirection, and a
  # person saw a raw "Permission denied" (fix round 1).
  { IFS= read -r l < "$1"; } 2>/dev/null || [ -n "$l" ] || return 1
  case "$l" in *'"type":"session_meta"'*) ;; *) return 1 ;; esac
  v="$(printf '%s\n' "$l" | grep -o '"cwd":"[^"]*"' | head -n 1)"
  [ -n "$v" ] || return 1
  v="${v#\"cwd\":\"}"; v="${v%\"}"
  case "$v" in *\\*) return 1 ;; esac
  roost_resume__path_ok "$v" || return 1
  printf '%s\n' "$v"
}

# roost_resume_listing HARNESS DIR [STALE_ID] -> prints one resume line per
# conversation of DIR, newest first; exit 1, printing nothing, when there is
# none (or HARNESS has no listing, or DIR is not an absolute path).
#
#   claude  `claude --resume <id>` for every projects/<folder>/<id>.jsonl
#           whose own first `cwd` (roost_resume_first_cwd, §5.1's read) is
#           DIR byte for byte. <folder> is roost_resume__claude_folder DIR,
#           or, past 200 characters, its first 200 and `-*`.
#   codex   `codex resume <id>` for every $CODEX_HOME/sessions/**/
#           rollout-*-<id>.jsonl whose session_meta `cwd` is DIR byte for
#           byte. No folder narrows it: codex files by date, not directory.
#
# STALE_ID, when it is a session id, is printed FIRST and only once (§5.6:
# "A pane with `stale_reason exited` gets the same line with its own stale id
# first, so a person who wants it back types one command") — whether or not
# the store still holds it: it is the pane's own, and the line is only
# printed. pi, copilot and opencode have no listing in §5.6.
#
# Newest first is by each file's mtime, sorted numerically by `sort`, with
# the id as the tie-break, so GNU and BSD give the same order (an `ls -t`
# tie is broken differently by each).
roost_resume_listing() {
  local h="$1" dir="$2" st="${3:-}" root folder f d id m rows="" n=0
  roost_resume__path_ok "$dir" || return 1
  case "$h" in claude|codex) ;; *) return 1 ;; esac
  roost_resume__uuid "$st" || st=""
  case "$h" in
    claude)
      root="$(roost_resume__claude_home)/projects"
      folder="$(roost_resume__claude_folder "$dir")"
      # Only the trailing `*` is a glob: root and folder are quoted, so a
      # home holding a space or a `[` is taken byte for byte
      # (roost_resume__one_file's rule).
      if [ "${#folder}" -gt 200 ]; then set -- "$root/${folder:0:200}"-*/*.jsonl
      else set -- "$root/$folder"/*.jsonl; fi
      for f in "$@"; do
        [ -f "$f" ] || continue
        id="${f##*/}"; id="${id%.jsonl}"
        roost_resume__uuid "$id" || continue
        d="$(roost_resume_first_cwd "$f")" || continue
        [ "$d" = "$dir" ] || continue
        m="$(roost_resume__mtime "$f")" || m=0
        rows="$rows$m $id"$'\n'
      done ;;
    codex)
      root="$(roost_resume__codex_home)/sessions"
      if [ -d "$root" ]; then
        while IFS= read -r f; do
          [ -n "$f" ] || continue
          id="${f##*/}"; id="${id%.jsonl}"; id="${id: -36}"
          roost_resume__uuid "$id" || continue
          d="$(roost_resume__codex_cwd "$f")" || continue
          [ "$d" = "$dir" ] || continue
          m="$(roost_resume__mtime "$f")" || m=0
          rows="$rows$m $id"$'\n'
        # -H: follow `root` itself when it is a symbolic link (a store kept on
        # another disk), which `find` otherwise lists as one link and never
        # enters (fix round 1). Links below it are still not followed, so a
        # link loop inside the store cannot run away. Claude's side needs
        # nothing: a glob resolves a linked projects/ like any path.
        done <<< "$(find -H "$root" -type f -name 'rollout-*.jsonl' 2>/dev/null || true)"
      fi ;;
  esac
  if [ -n "$st" ]; then
    roost_resume__listing_line "$h" "$st"; n=1
  fi
  while IFS=' ' read -r m id; do
    [ -n "$id" ] || continue
    [ "$id" = "$st" ] && continue
    roost_resume__listing_line "$h" "$id"; n=$((n + 1))
  done <<< "$(printf '%s' "$rows" | LC_ALL=C sort -k1,1nr -k2,2)"
  [ "$n" -gt 0 ]
}

# roost_resume_print_listing PREFIX HARNESS DIR [STALE_ID] — §5.6's line for a
# person, on stdout (each caller sends it to stderr, beside its other words):
#
#   PREFIX: HARNESS holds these conversations for DIR, newest first (printed, not run; pick one):
#     claude --resume <id>
#     ...
#
# or `PREFIX: HARNESS holds no conversation for DIR` when there is none. The
# lines are indented two spaces and hold nothing but the command, so a person
# copies one whole; "printed, not run" says why roost did not pick. One
# function for `revive` and the restore report, so the two never word it
# differently. Prints nothing for a harness with no listing.
roost_resume_print_listing() {
  case "$2" in claude|codex) ;; *) return 0 ;; esac
  # DIR is printed in both lines, so it must be a path roost would use: a
  # newline in it would print a line of its own that looks like roost's
  # (fix round 1). roost_resume_listing refuses such a DIR too; this keeps
  # the "holds no conversation" line from naming it.
  roost_resume__path_ok "$3" || return 0
  local out
  if out="$(roost_resume_listing "$2" "$3" "${4:-}")"; then
    printf '%s: %s holds these conversations for %s, newest first (printed, not run; pick one):\n' "$1" "$2" "$3"
    printf '%s\n' "$out" | sed 's/^/  /'
  else
    printf '%s: %s holds no conversation for %s\n' "$1" "$2" "$3"
  fi
  return 0
}

# roost_resume__listing_line HARNESS ID — one printed line, §2.8's "resume by
# id" column as a person types it.
roost_resume__listing_line() {
  case "$1" in
    claude) printf 'claude --resume %s\n' "$2" ;;
    codex)  printf 'codex resume %s\n' "$2" ;;
  esac
}

# ---------------------------------------------------------------------------
# Claims (§4.1 step 5a, §4.6): one per conversation being launched, by ANY
# launcher — `revive` in place, `revive` of a gone pane or into a new window,
# and from Part 3 a hand restore and the first-attach worker. A store check
# only LOOKS for another owner; revision 2 stopped there, and two revives of
# one gone record — the second while the first sat in a trust dialog with no
# identity yet — both launched. So every launcher takes this claim before it
# launches, and releases only a claim it took itself.
#
#   ${XDG_STATE_HOME:-~/.local/state}/roost/launch-claims/<server>/claims/<boot>/<harness>-<session_id>/
#     owner   a symbolic link to "PID LSTART": the launcher's pid and start
#             time, exactly Part 1's owner record (roost-shape.sh,
#             roost_shape__claim)
#     pane    two lines: the pane the launch is aimed at (empty until the
#             launcher knows it: a new window's id exists only once
#             `new-window` has made it), then the owner record it was
#             written under. A reader uses the pane only when that second
#             line is the CURRENT owner link; any other pane file is a
#             previous owner's and names nothing (review round 1, B1)
#
# WHY A LINK AND NOT `pid` AND `lstart` FILES. The plan names two files, and
# that is mkdir-then-write: between the two a second launcher finds a claim
# with no owner in it, and has to guess whether it is being written or was
# left by a launcher that died between the steps. Part 1 met exactly this in
# its owner record and replaced it with one `ln -s`, which exists with its
# content or not at all (review round 1, Codex B2). The claim reuses that
# record and its takeover of a dead holder, which nine review rounds tested,
# rather than writing a second one. The `pane` file is written after the link,
# so a reader that sees a link with no pane yet judges by the owner's
# liveness — and that owner is live, which is the right answer.
#
# WHY THE PANE FILE NAMES ITS OWNER (review round 1, B1, both reviewers,
# reproduced: two launches of one conversation). A takeover of a stale claim
# links its owner record first and writes its pane after; in between, the
# PREVIOUS owner's pane file — naming a gone pane — sat beside the new live
# link, and a second launcher read the pair as "stale, take it over", removed
# the new link and launched too. Deleting the old pane file first (the
# reviewer's fix) narrows that but still lets a slow launcher delete the new
# owner's fresh pane file. So the pane file is tagged with the owner record
# it was written under, and a mismatched tag is simply not a pane: the new
# owner reads as "no pane yet", and its liveness refuses the second
# launcher. And every write is checked afterwards: a launcher that no longer
# holds the owner link stops before it launches anything.
#
# Needs roost-shape.sh (the owner record) and ROOST_RESUME_TFLAG /
# ROOST_RESUME_TSOCK, bin/roost's own pair, for the server the panes are on.
. "$(cd -P "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/roost-shape.sh"

roost_resume__t() { tmux -u "$ROOST_RESUME_TFLAG" "$ROOST_RESUME_TSOCK" "$@"; }

roost_resume__read() {
  if [ -n "${RW_STABLE_ID:-}" ]; then
    roost_tmux_bound roost_resume__t "$RW_TARGET" "$(roost_target_condition 1)" "$@"
  else
    roost_resume__t "$@"
  fi
}

# Act on a window this revive opened only on its original server boot.
roost_resume__new_action() {
  local pane="$1" boot="$2" action="$3"
  [ "$(roost_resume__t if-shell -F -t "$pane" "$(roost_target_boot_condition "$boot" "$pane")" \
    "$action ; display-message -p acted" '' 2>/dev/null)" = acted ]
}

# roost_resume__me -> this run's owner record, "PID LSTART".
roost_resume__me() { printf '%s %s' "$$" "$(roost_shape__lstart "$$")"; }

# roost_resume__pane_exists %N — the pane is on this server now. Asked of tmux,
# never of a record: a claim's pane is judged by whether it still exists.
roost_resume__pane_exists() {
  case "$1" in %[0-9]*) ;; *) return 1 ;; esac
  case "${1#%}" in *[!0-9]*) return 1 ;; esac
  [ "$(roost_resume__t display -p -t "$1" '#{pane_id}' 2>/dev/null)" = "$1" ]
}

# roost_resume__put_pane CLAIM %N — the pane file, whole or not at all, tagged
# with this run's owner record; then the claim is checked to be still this
# run's. Exit 1 when the write failed or the owner link is no longer this
# run's — the caller must not launch.
roost_resume__put_pane() {
  local tmp="$1/.pane.$$" me
  me="$(roost_resume__me)"
  ( umask 077; printf '%s\n%s\n' "$2" "$me" > "$tmp" ) 2>/dev/null \
    && mv -f "$tmp" "$1/pane" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
  roost_resume_claim_held "$1"
}

# roost_resume__pane_of CLAIM OWNER -> ROOST_RESUME_P, the pane the claim names
# for that owner record; empty when there is no pane file, it names none, or
# it was written under another owner (a previous holder's leftover).
roost_resume__pane_of() {
  local p="" g=""
  ROOST_RESUME_P=""
  [ -f "$1/pane" ] || return 0
  { IFS= read -r p; IFS= read -r g; } < "$1/pane" 2>/dev/null || true
  [ "$g" = "$2" ] && ROOST_RESUME_P="$p"
  return 0
}

# roost_resume_claims_dir FLAG SOCKET BOOT -> sets ROOST_RESUME_CLAIMS to the
# directory this boot's claims live in, made 0700 (and prints it); exit 1,
# ROOST_RESUME_WHY naming the directory and what failed, when there is none
# to use. Call it without a $(...) so the reason reaches the caller.
#
# CLAIMS LIVE IN ONE PLACE, WHATEVER THE SAVING SETTING (coordinator ruling,
# review round 2, Opus R2-N1 and Fable N2):
#
#   ${XDG_STATE_HOME:-~/.local/state}/roost/launch-claims/<server>/claims/<boot>/
#
# Round 1 kept them in the shape directory, `<shape dir>/claims/<boot>/` as
# §3.1 laid out, and moved them here only when saving was off (before that,
# saving off took no claim at all: Codex B4). But the place then followed the
# CALLER's ROOST_SHAPE_DIR, so two launchers with different settings — a
# person who turned saving off in one shell, a revive started in another, or
# from Part 3 a worker running with the server's environment beside a hand
# `revive` with the person's — did not see each other's claims, and one gone
# record launched twice, measured. A claim is keyed by server and boot, not by
# a shape, so it needs no shape directory: always here, under the state
# directory beside the pane records, so `rm -rf ~/.local/state/roost` still
# forgets them. When it cannot be made or secured, the caller REFUSES (exit
# 1): launching with no claim is what this exists to stop, and the message
# names the storage error, never "saving is off".
roost_resume_claims_dir() {
  local base st key d
  ROOST_RESUME_WHY="" ROOST_RESUME_CLAIMS=""
  st="${XDG_STATE_HOME:-}"
  case "$st" in
    /*) ;;
    *) case "${HOME:-}" in
         /*) st="$HOME/.local/state" ;;
         *) ROOST_RESUME_WHY="no state directory for launch claims (neither XDG_STATE_HOME nor HOME is an absolute path)"; return 1 ;;
       esac ;;
  esac
  key="$(roost_shape_key "$1" "$2")"
  base="$st/roost/launch-claims/$key"
  if ! ( umask 077; mkdir -p "$base" ) 2>/dev/null || ! chmod go-rwx "$base" 2>/dev/null; then
    ROOST_RESUME_WHY="cannot make or secure $base"
    return 1
  fi
  d="$base/claims/$3"
  if ! ( umask 077; mkdir -p "$d" ) 2>/dev/null; then
    ROOST_RESUME_WHY="cannot make $d"
    return 1
  fi
  ROOST_RESUME_CLAIMS="$d"
  printf '%s\n' "$d"
}

# roost_resume_claim_held CLAIM — the owner link is this run's.
roost_resume_claim_held() {
  [ -n "${1:-}" ] && [ "$(readlink "$1/owner" 2>/dev/null)" = "$(roost_resume__me)" ]
}

# roost_resume__stale CLAIM OWNER PANE -> exit 0 when the claim's pane file,
# written under OWNER, names a pane that makes the claim stale: this run's
# own PANE (an in-place revive whose earlier launch never identified), or a
# pane that is gone.
roost_resume__stale() {
  roost_resume__pane_of "$1" "$2"
  [ -n "$ROOST_RESUME_P" ] || return 1
  [ -n "$3" ] && [ "$ROOST_RESUME_P" = "$3" ] && return 0
  ! roost_resume__pane_exists "$ROOST_RESUME_P"
}

# roost_resume__take_stale CLAIM OWNER PANE — remove the owner link judged
# stale, and only that one; then link this run's, unless another launcher
# links first. Exit 0 to judge the claim again (whoever holds it now), 1 when
# another launcher kept the takeover of this record for too long (the caller
# refuses), 3 when it cannot be taken at all (ROOST_SHAPE_OWNER_FAULT).
#
# NEVER MOVE OR REMOVE A LINK THAT HAS NOT BEEN JUDGED (review round 2, Opus
# R2-B1). The round-1 version moved the link aside in one rename and read it
# after. Between that rename and its put-back there was no owner link at all,
# and a third launcher arriving then linked and launched while the put-back
# failed: two launches, measured. So it uses Part 1's sub-claim instead, the
# one roost_shape__claim takes for a dead record: a claim on a name derived
# from exactly this (path, record) pair (roost_shape__takeover). Only its
# holder may remove the record, and it judges again WHILE it holds it — the
# link is still that record, and its pane file still names a pane that makes
# it stale. A launcher that judged the same record and comes later finds the
# link changed and removes nothing. The one gap left is between the `rm` and
# this run's `ln -s`, and it is safe: whoever links there owns the claim and
# this run judges it like any other (Opus R2-N2 goes with it: no run loses
# its link to a takeover that never judged it).
roost_resume__take_stale() {
  local path="$1/owner" sub me r i=0
  me="$(roost_resume__me)"
  sub="$(roost_shape__takeover "$path" "$2")"
  while :; do
    r=0; roost_shape__claim "$sub" "$me" || r=$?
    [ "$r" = 1 ] || break
    # Another launcher holds the takeover of this same record. When the link
    # is no longer that record, there is nothing left here to take; else wait
    # for it, bounded.
    [ "$(readlink "$path" 2>/dev/null)" = "$2" ] || return 0
    i=$((i + 1))
    [ "$i" -ge 40 ] && return 1
    sleep 0.05
  done
  [ "$r" = 3 ] && return 3
  if [ "$(readlink "$path" 2>/dev/null)" = "$2" ] && roost_resume__stale "$1" "$2" "$3"; then
    rm -f "$path"
    roost_shape__seam ROOST_TEST_CLAIM_PAUSE_TAKEN
    # Linked here, the pane file still the previous owner's: the same point
    # the fresh-claim path holds at (the round-1 two-launcher test's seam).
    ln -s "$me" "$path" 2>/dev/null && roost_shape__seam ROOST_TEST_CLAIM_HOLD_AFTER_LINK
  fi
  rm -f "$sub"
  return 0
}

# roost_resume_claim DIR HARNESS ID PANE — claim the conversation.
#   DIR    roost_resume_claims_dir's directory for this boot
#   PANE   the target pane, or empty when it does not exist yet
#   0  claimed: fresh, or a stale claim taken over. ROOST_RESUME_CLAIM is its
#      path, for roost_resume_claim_pane and roost_resume_release
#   1  refused: ROOST_RESUME_HOLDER is the other pane (`%M`), or `pid N` for a
#      claimer that names no pane yet. The claim found is not touched. Or
#      ROOST_RESUME_HOLDER is empty and ROOST_RESUME_BUSY says, as the end of
#      a sentence about the conversation, that other launchers are changing
#      the claim right now (a takeover held too long, or the loop's bound).
#      These were once squeezed into HOLDER and printed as "already being
#      launched in the claim ... kept changing" (review round 2, Fable N3)
#   3  cannot claim at all: ROOST_RESUME_HOLDER says why
#
# A claim found is judged in TWO STAGES (§4.1 step 5a):
#   it names a pane   the same pane as this claim -> taken over (an in-place
#                     revive of a pane whose earlier launch never identified);
#                     another pane that EXISTS -> refused, whatever the
#                     claimer's liveness: the claimer is usually a short-lived
#                     `revive` that has already exited while its pane sits in
#                     a dialog; a pane that is gone -> stale, taken over
#   it names none     the claimer's liveness decides: a live owner (pid
#                     running with its recorded start time) -> refused; a dead
#                     one, or its pid reused -> taken over
roost_resume_claim() {
  local dir="$1" h="$2" id="$3" pane="${4:-}" c me cur p r try=0
  ROOST_RESUME_CLAIM="" ROOST_RESUME_HOLDER="" ROOST_RESUME_BUSY=""
  if ! roost_resume__id_ok "$h" "$id"; then
    ROOST_RESUME_HOLDER="'$id' is not a $h session id"; return 3
  fi
  c="$dir/$h-$id"
  if ! ( umask 077; mkdir -p "$c" ) 2>/dev/null; then
    ROOST_RESUME_HOLDER="cannot create $c"; return 3
  fi
  me="$(roost_resume__me)"
  # Bounded: each turn either claims, refuses, or saw the claim change under
  # it (another launcher linked or released in between) and judges again.
  while [ "$try" -lt 5 ]; do
    try=$((try + 1))
    if ! cur="$(readlink "$c/owner" 2>/dev/null)"; then
      # No claim, or a fault roost_shape__claim names (a plain file there).
      r=0; roost_shape__claim "$c/owner" "$me" || r=$?
      case "$r" in
        0|2) roost_shape__seam ROOST_TEST_CLAIM_HOLD_AFTER_LINK
             if roost_resume__put_pane "$c" "$pane"; then ROOST_RESUME_CLAIM="$c"; return 0; fi ;;
        3) ROOST_RESUME_HOLDER="$ROOST_SHAPE_OWNER_FAULT"; return 3 ;;
      esac
      continue
    fi
    if [ "$cur" = "$me" ]; then
      # This run's own claim — but for WHICH pane? A loop over many panes
      # (Part 3's resume engine) is one process, so its owner record is the
      # same for every launch it makes, and two pending files carrying one
      # key both found "my claim" and both launched (found by Task 3.5's
      # duplicate case). A claim this run already holds for ANOTHER pane
      # that still exists is that pane's: refused, the same answer another
      # launcher's claim gets. One that names this pane, none, or a gone pane
      # is taken as before.
      roost_resume__pane_of "$c" "$cur"; p="$ROOST_RESUME_P"
      if [ -n "$p" ] && [ "$p" != "$pane" ] && roost_resume__pane_exists "$p"; then
        ROOST_RESUME_HOLDER="$p"; return 1
      fi
      if roost_resume__put_pane "$c" "$pane"; then ROOST_RESUME_CLAIM="$c"; return 0; fi
      continue
    fi
    roost_resume__pane_of "$c" "$cur"; p="$ROOST_RESUME_P"
    if [ -n "$p" ]; then
      # Another pane that exists: refused, whatever its claimer's liveness.
      if ! roost_resume__stale "$c" "$cur" "$pane"; then
        ROOST_RESUME_HOLDER="$p"; return 1
      fi
      # This pane's own earlier launch, or a gone pane: stale whatever its
      # claimer's liveness. Remove that record — only that one, judged again
      # under its takeover claim (roost_resume__take_stale) — and link this
      # run's; a launcher that linked first wins, and this one judges what
      # it left.
      roost_shape__seam ROOST_TEST_CLAIM_PAUSE_STALE
      r=0; roost_resume__take_stale "$c" "$cur" "$pane" || r=$?
      case "$r" in
        1) ROOST_RESUME_BUSY="is being taken over by another launcher right now"
           return 1 ;;
        3) ROOST_RESUME_HOLDER="$ROOST_SHAPE_OWNER_FAULT"; return 3 ;;
      esac
      continue
    fi
    # No pane named: the owner's liveness decides. roost_shape__claim does
    # exactly that — refuses a live owner, takes over a dead or reused one.
    r=0; roost_shape__claim "$c/owner" "$me" || r=$?
    case "$r" in
      0|2) if roost_resume__put_pane "$c" "$pane"; then ROOST_RESUME_CLAIM="$c"; return 0; fi
           continue ;;
      3) ROOST_RESUME_HOLDER="$ROOST_SHAPE_OWNER_FAULT"; return 3 ;;
    esac
    # A live owner. If it has named a pane since, judge that instead.
    cur="$(readlink "$c/owner" 2>/dev/null || true)"
    roost_resume__pane_of "$c" "$cur"
    [ -n "$ROOST_RESUME_P" ] && continue
    ROOST_RESUME_HOLDER="pid ${ROOST_SHAPE_OWNER_PID:-?}"
    return 1
  done
  ROOST_RESUME_BUSY="is being claimed by other launchers right now, and its claim kept changing"
  return 1
}

# roost_resume_claim_pane CLAIM %N — name the pane once it exists (a new
# window). Only on a claim this run holds; exit 1 when it is not (any more),
# and the caller stops before launching.
roost_resume_claim_pane() {
  roost_resume_claim_held "$1" || return 1
  roost_resume__put_pane "$1" "$2"
}

# roost_resume_release CLAIM — remove a claim, only when its owner record is
# this run's (§4.1 step 5a, "release only what this run took"). A claim found
# and refused is never touched; neither is one another launcher took over
# after this run's pane went away. Renamed aside first (roost_shape_owner_drop),
# so a reader never finds half of it.
roost_resume_release() {
  [ -n "${1:-}" ] || return 0
  [ "$(readlink "$1/owner" 2>/dev/null)" = "$(roost_resume__me)" ] || return 0
  roost_shape_owner_drop "$1"
}

# ---------------------------------------------------------------------------
# `roost revive` (§4.1): the verb's core. bin/roost's arm parses the flags and
# calls roost_revive; everything it decides is here.

# roost_resume__opt PANE OPTION -> ROOST_RESUME_V, one PANE-scope option as the
# person set it; exit 1 when it holds a control character (then
# ROOST_RESUME_V is empty). `show-options -p`, never a #{@…} format: a format
# falls back to window and global scope, and a global value is not this pane's
# key. Read the way Part 1's writer reads (roost_shape__clean): ruling R6's
# `\$` undone on a server that prints it, and a control byte refused.
roost_resume__opt() {
  local v
  v="$(roost_resume__read show-options -pqv -t "$1" "$2" 2>/dev/null; printf .)"
  v="${v%.}"; v="${v%$'\n'}"
  ROOST_RESUME_V=""
  roost_shape__clean "$v" octal || return 1
  ROOST_RESUME_V="$ROOST_SHAPE_V"
}

# roost_resume__fmt PANE FORMAT -> ROOST_RESUME_V, a pane format (not an
# option), cleaned the same way.
roost_resume__fmt() {
  ROOST_SHAPE_D="$(roost_resume__read display-message -p -t "$1" "$2" 2>/dev/null; printf .)"
  ROOST_SHAPE_D="${ROOST_SHAPE_D%.}"
  ROOST_SHAPE_D="${ROOST_SHAPE_D%$'\n'}"
  ROOST_RESUME_V=""
  roost_shape__clean "$ROOST_SHAPE_D" octal || return 1
  ROOST_RESUME_V="$ROOST_SHAPE_V"
}

# roost_resume__row PANE -> 0 when PANE is on the server now. Matched by id
# out of `list-panes -a`, the way `close` does and for its reason: tmux 3.6
# answers display-message for a gone pane with exit 0 and every format empty.
roost_resume__row() {
  local all r
  all="$(roost_resume__read list-panes -a -F '#{pane_id}' 2>/dev/null)" || return 1
  while IFS= read -r r; do [ "$r" = "$1" ] && return 0; done <<< "$all"
  return 1
}

# roost_resume__dup PANE ID -> 0 and ROOST_RESUME_HOLDER=%M when ANOTHER live
# pane on this server carries ID in its own @roost-session (§4.1 step 5): one
# conversation is never open in two panes. PANE is exempt — the in-place
# target, which step 7 ends before the resume starts — and empty for none.
# Pane scope is read per pane with show-options, for roost_resume__opt's
# reason; a pane carrying no id costs one call, so the listing first narrows
# to the panes whose format value (which may fall back) holds the id at all.
roost_resume__dup() {
  local all p v
  ROOST_RESUME_HOLDER=""
  all="$(roost_resume__read list-panes -a -F '#{pane_id} #{@roost-session}' 2>/dev/null)" || return 1
  while read -r p v; do
    [ "$v" = "$2" ] || continue
    [ "$p" = "$1" ] && continue
    roost_resume__opt "$p" @roost-session || continue
    [ "$ROOST_RESUME_V" = "$2" ] || continue
    ROOST_RESUME_HOLDER="$p"
    return 0
  done <<< "$all"
  return 1
}

# The options the old process owned, cleared before a respawn (§4.1 step 7):
# `respawn-pane` keeps pane options (§2.7), and a resume into a trust dialog
# fires no hook that would overwrite an old `done` — so without this the pane
# would read as the old agent's last turn, under the old identity, while the
# new one sits in a dialog. The identity four; @agent_state; the reply, turn,
# dialog and background options roost-agent-state and roost-unblock.sh write
# (the set roost_unblock_pane clears when a turn is abandoned); the job the
# hook recorded; the turn's `roost ask` mark (#345), which belonged to the old
# agent's turn. @roost-name is KEPT: it is the person's name for the pane.
# @agent_since and @roost-turn-reserved are kept too: the badge's stamp, and a
# turn number already promised to a `send` (roost-record.sh, line "the release
# writes @roost-turn-reserved"), are not the old process's to take away.
ROOST_RESUME_CLEAR="@roost-session @roost-cwd @roost-harness @roost-transcript-path @agent_state @roost-reply @roost-reply-turn @roost-transcript @roost-blocked-on @roost-stop-swallowed @roost-dialog @roost-dialogs @roost-dialog-admissions @roost-answered @roost-answer-nonce @roost-background @roost-background-types @roost-background-session @roost-agent-job @roost-ask"

# roost_resume__record_get FILE -> ROOST_RESUME_V, the first line of one
# record file, cleaned; empty when it is missing or holds a control byte.
roost_resume__record_get() {
  local v=""
  ROOST_RESUME_V=""
  [ -f "$1" ] || return 0
  IFS= read -r v < "$1" 2>/dev/null || true
  roost_shape__clean "$v" octal || return 0
  ROOST_RESUME_V="$ROOST_SHAPE_V"
}

# roost_resume__home_session PANE -> prints the session a gone pane's new
# window goes into (§4.1 step 7): the record's reserved `session` when it is
# written and still exists, else the caller's own session when the caller is
# a pane on this server, else `main` (bin/roost's DEFAULT_SESSION) when it
# exists, else the first session tmux lists. A session that does not exist is
# never made: a revive does not start sessions.
roost_resume__home_session() {
  local s cpid
  s="${1:-}"
  if [ -n "$s" ] && roost_resume__read has-session -t "=$s" 2>/dev/null; then printf '%s\n' "$s"; return 0; fi
  # The caller's pane counts only when the caller IS a pane of this server:
  # $TMUX's pid is this server's and $TMUX_PANE is a pane it has — the two
  # checks `reply` and `send --from` make before they trust $TMUX_PANE. The
  # user's everyday tmux sets both variables too, and its %N may exist here
  # as a stranger's pane in another session (review round 1, Fable N5).
  case "${TMUX_PANE:-}" in
    %[0-9]*)
      if [ -n "${TMUX:-}" ]; then
        cpid="${TMUX#*,}"; cpid="${cpid%%,*}"
        s="$(roost_resume__read display -p -t "$TMUX_PANE" '#{pid} #{pane_id} #{session_name}' 2>/dev/null || true)"
        case "$s" in
          "$cpid $TMUX_PANE "?*) printf '%s\n' "${s#"$cpid $TMUX_PANE "}"; return 0 ;;
        esac
      fi ;;
  esac
  if roost_resume__read has-session -t "=${DEFAULT_SESSION:-main}" 2>/dev/null; then printf '%s\n' "${DEFAULT_SESSION:-main}"; return 0; fi
  roost_resume__read list-sessions -F '#{session_name}' 2>/dev/null | head -n 1
}

# roost_resume__pend_back — T8 for `revive` (§4.7): a refusal after this run
# renamed a pending file to %N.launching puts it back to the name it came
# from — %N (waiting), %N.failed with its old first line, or %N.taken —
# with the `origin` line removed first (roost_pending_leave_launching), and
# releases this run's claim. Reads roost_revive's ROOST_RESUME_P* state.
roost_resume__pend_back() {
  roost_resume_release "${1:-}"
  case "$ROOST_RESUME_PST" in
    waiting) roost_pending_leave_launching "$ROOST_RESUME_PL.launching" "$ROOST_RESUME_PL" || true ;;
    taken) roost_pending_leave_launching "$ROOST_RESUME_PL.launching" "$ROOST_RESUME_PL.taken" || true ;;
    *) roost_pending_leave_launching "$ROOST_RESUME_PL.launching" "$ROOST_RESUME_PL.failed" "$ROOST_RESUME_PFIRST" || true ;;
  esac
}

# roost_resume__pend_changed — T9 for `revive`: the check before `-k` failed
# from waiting, failed, waiting or failed, dead: %N.failed pane changed,
# this run's claim released, the pane untouched.
roost_resume__pend_changed() {
  roost_resume_release "${1:-}"
  roost_pending_leave_launching "$ROOST_RESUME_PL.launching" "$ROOST_RESUME_PL.failed" "pane changed" || true
}

# roost_revive RAW TGT FORCE JSON NEWWIN — the verb. Returns its exit code:
#   0  launched (NOT resumed: §4.1 step 8 — roost does not wait for the
#      harness's prompt and answers nothing it opens)
#   1  refused by step 7's checks (a working or blocked agent, a shell running
#      a person's job), or tmux failed
#   2  the target is gone and nothing records it
#  13  not resumed, the reason printed: no key, a stale key, the store does
#      not hold it, another pane holds it, opencode (printed, not run)
#  14  the harness is not on PATH
#  15  the directory is gone
#
# THREE WAYS IT LAUNCHES (§4.1 step 7):
#   in place     a live pane: its process is ended and the resume respawned
#                in it, the same %N
#   gone         a %N that is gone, on this boot, whose pane record (#74)
#                still names its harness and id: a new window, `@roost-was
#                %OLD` on its pane
#   --new-window a live pane, left running: a new window beside it. With no
#                exemption from step 5 — the target keeps running, so its own
#                key counts as another owner — which is 13 for any pane whose
#                key is its own @roost-session (Part 3's pending record is the
#                case this exists for)
# Needs ROOST_RESUME_TFLAG / ROOST_RESUME_TSOCK and ROOST_HOME; `t`,
# `pane_cmd_wired`, `roost_unblock_pane` and `record_for` come from bin/roost.
# roost_resume__exited_file %N -> exit 0 and ROOST_RESUME_XF when this
# server's pending/<boot>/%N.failed exists with first line `exited` (§4.7
# failed, exited). Read in the shape directory, where restore wrote it.
roost_resume__exited_file() {
  local root boot f line
  ROOST_RESUME_XF=""
  root="$(roost_shape_saving 2>/dev/null)" || return 1
  boot="$(roost_resume__t display-message -p '#{start_time}-#{pid}' 2>/dev/null)" || return 1
  [ -n "$boot" ] || return 1
  f="$root/$(roost_shape_key "$ROOST_RESUME_TFLAG" "$ROOST_RESUME_TSOCK")/pending/$boot/$1.failed"
  [ -f "$f" ] || return 1
  IFS= read -r line < "$f" || return 1
  [ "$line" = exited ] || return 1
  ROOST_RESUME_XF="$f"
}

roost_revive() {
  local raw="$1" tgt="$2" force="$3" json="$4" newwin="${5:-0}"
  local pane panes n h sid scwd tr pcwd cmd ppid dead state agree dir rc
  local sd boot claim="" kid kids o n mode=place rsess="" rname="" exempt new sess lh ld
  local pane_id="" moved=0 launch command
  ROOST_RESUME_XF=""
  local -a argv clear
  ROOST_SHAPE_TFLAG="$ROOST_RESUME_TFLAG" ROOST_SHAPE_TSOCK="$ROOST_RESUME_TSOCK"
  local -a read_rules=()
  if [ -n "$RW_STABLE_ID" ]; then read_rules=("$RW_TARGET" "$(roost_target_condition 1)"); fi
  if ! roost_shape__read_rules ${read_rules[@]+"${read_rules[@]}"}; then
    roost_target_require revive
    echo "roost revive: no roost server is running" >&2; return 1
  fi
  # Step 1: one pane. A window with more than one pane is refused, `close`'s
  # rule: guessing its active pane would replace the wrong agent.
  case "$tgt" in
    %*) pane="$tgt" ;;
    *)
      panes="$(roost_resume__t list-panes -t "$tgt" -F '#{pane_id}' 2>/dev/null || true)"
      if [ -z "$panes" ]; then
        echo "roost revive: '$raw' is gone: no such pane or window" >&2; return 2
      fi
      case "$panes" in
        *$'\n'*)
          n="$(printf '%s\n' "$panes" | grep -c .)"
          echo "roost revive: '$raw' names a window with $n panes, and revive takes one — pass the %N of the pane (roost status lists them)" >&2
          return 1 ;;
      esac
      pane="$panes" ;;
  esac
  if ! roost_resume__row "$pane"; then
    [ -z "$RW_STABLE_ID" ] || roost_target_lost revive
    # A gone pane: only a %N can name one (a window id or name of a window
    # that is gone names no pane), and only on this boot (pane ids restart at
    # %0, so a %N of an earlier boot is another pane — record_for's rule).
    case "$pane" in %[0-9]*) ;; *)
      echo "roost revive: '$raw' is gone: no such pane or window" >&2; return 2 ;;
    esac
    # FAILED, EXITED (§4.7 row, T13b; §4.1 steps 1 and 7): a resume that
    # quit with status 0 before identity landed left no pane, and the saver
    # renamed its file `%N.failed exited`, keeping the key for exactly this.
    # Its key is the file's, it launches in a new window as for any gone
    # pane, and the file is removed once launched (ROOST_RESUME_XF). Built in
    # Part 4, with T13b: no such file existed before.
    ROOST_RESUME_XF=""
    if roost_resume__exited_file "$pane"; then
      mode=gone
      roost_pending__get "$ROOST_RESUME_XF" harness; h="$ROOST_PENDING_V"
      roost_pending__get "$ROOST_RESUME_XF" session_id; sid="$ROOST_PENDING_V"
      roost_pending__get "$ROOST_RESUME_XF" session_cwd; scwd="$ROOST_PENDING_V"
      [ -n "$scwd" ] || { roost_pending__get "$ROOST_RESUME_XF" cwd; scwd="$ROOST_PENDING_V"; }
      roost_pending__get "$ROOST_RESUME_XF" transcript; tr="$ROOST_PENDING_V"
      roost_pending__get "$ROOST_RESUME_XF" roost_id; pane_id="$ROOST_PENDING_V"
      roost_pending__get "$ROOST_RESUME_XF" session; rsess="$ROOST_PENDING_V"
      rname=""
      pcwd="" cmd="" ppid="" dead=0 state=""
    elif ! record_for "$pane" "$pane" || [ "$RF_STATE" != 0 ]; then
      [ "${RF_STATE:-1}" -ge 2 ] && record_warn revive "$raw"
      echo "roost revive: '$raw' is gone, and no record of it is kept on this boot" >&2; return 2
    else
      mode=gone
      roost_resume__record_get "$RF_DIR/harness"; h="$ROOST_RESUME_V"
      roost_resume__record_get "$RF_DIR/session_id"; sid="$ROOST_RESUME_V"
      roost_resume__record_get "$RF_DIR/cwd"; scwd="$ROOST_RESUME_V"
      roost_resume__record_get "$RF_DIR/transcript"; tr="$ROOST_RESUME_V"
      roost_resume__record_get "$RF_DIR/roost_id"; pane_id="$ROOST_RESUME_V"
      # The reserved `session` and `name` (§1), read when a later part writes
      # them; today they are absent and the fallbacks below apply.
      roost_resume__record_get "$RF_DIR/session"; rsess="$ROOST_RESUME_V"
      roost_resume__record_get "$RF_DIR/name"; rname="$ROOST_RESUME_V"
      pcwd="" cmd="" ppid="" dead=0 state=""
    fi
  fi
  [ "$mode" = place ] && [ "$newwin" = 1 ] && mode=newwin
  # A PANE WITH A PENDING FILE (#191 Part 3, §4.1 steps 1 and 5a, §4.7): a
  # pane a restore placed and has not resumed. Its key is its pending
  # record's, not its options' (a placeholder has none), and it is claimed
  # by the `revive` arrow for the state its file is in — waiting (T5),
  # failed, waiting or dead (T14, T16), failed, interrupted (T8c), taken
  # (T17) — the pane first, then the conversation, the worker's order. A
  # file `.launching` is another launcher's; a placing pane is restore's.
  # failed, changed and failed, replaced have no revive arrow: the pane runs
  # a person's command or another conversation, and is revived as a pane
  # with no file. roost_pane__owner reads it (scripts/lib/roost-pending.sh).
  ROOST_RESUME_PST="" ROOST_RESUME_PL="" ROOST_RESUME_PFIRST=""
  if [ "$mode" != gone ]; then
    roost_pane__owner "$pane" 2>/dev/null || true
    case "$ROOST_PENDING_STATE" in
      waiting|failed-waiting|failed-dead|failed-interrupted|taken)
        if [ "$mode" = newwin ]; then
          # Refused before any rename (revision 5, F N2): the agent would land
          # elsewhere, and %N.launching would wait for an identity that never
          # lands on %N.
          echo "roost revive: '$raw' has a pending resume; revive it in place" >&2
          return 13
        fi
        ROOST_RESUME_PST="$ROOST_PENDING_STATE"
        ROOST_RESUME_PL="$ROOST_PENDING_FILE"
        case "$ROOST_RESUME_PL" in *.failed|*.taken) ROOST_RESUME_PL="${ROOST_RESUME_PL%.*}" ;; esac
        if [ "$ROOST_PENDING_STATE" != waiting ] && [ "$ROOST_PENDING_STATE" != taken ]; then
          IFS= read -r ROOST_RESUME_PFIRST < "$ROOST_PENDING_FILE" 2>/dev/null || true
        fi ;;
      launching|launched)
        echo "roost revive: '$raw' is already being resumed" >&2
        return 13 ;;
      placing|placing-claimed)
        echo "roost revive: '$raw' is being placed by roost restore; revive it once restore is done" >&2
        return 13 ;;
    esac
  fi
  if [ "$mode" != gone ]; then
    roost_resume__opt "$pane" @roost-harness; h="$ROOST_RESUME_V"
    roost_resume__opt "$pane" @roost-session; sid="$ROOST_RESUME_V"
    roost_resume__opt "$pane" @roost-cwd; scwd="$ROOST_RESUME_V"
    roost_resume__opt "$pane" @roost-transcript-path; tr="$ROOST_RESUME_V"
    roost_resume__opt "$pane" @agent_state; state="$ROOST_RESUME_V"
    roost_resume__fmt "$pane" '#{pane_current_path}'; pcwd="$ROOST_RESUME_V"
    roost_resume__fmt "$pane" '#{pane_current_command}'; cmd="$ROOST_RESUME_V"
    roost_resume__fmt "$pane" '#{pane_pid}'; ppid="$ROOST_RESUME_V"
    roost_resume__fmt "$pane" '#{pane_dead}'; dead="$ROOST_RESUME_V"
    roost_resume__opt "$pane" @roost-name; rname="$ROOST_RESUME_V"
    rsess="$(roost_resume__read display -p -t "$pane" '#{session_name}' 2>/dev/null || true)"
    # A DEAD pane with no key (review round 2, Fable N1). A revive clears the
    # pane's identity before its respawn, so when that resume exits non-zero
    # the dead pane it leaves has no key, and §4.1 step 7's "the next revive
    # on it clears it" could not happen: exit 13, "no recorded conversation".
    # The pane's own record on this boot still holds the key (revive never
    # touches records), so it is read as the gone path reads it — all four
    # fields from the record, never mixed with what the options still hold.
    if [ "$dead" = 1 ] && { [ -z "$h" ] || [ -z "$sid" ]; }; then
      if record_for "$pane" "$pane" && [ "$RF_STATE" = 0 ]; then
        roost_resume__record_get "$RF_DIR/harness"; h="$ROOST_RESUME_V"
        roost_resume__record_get "$RF_DIR/session_id"; sid="$ROOST_RESUME_V"
        roost_resume__record_get "$RF_DIR/cwd"; scwd="$ROOST_RESUME_V"
        roost_resume__record_get "$RF_DIR/transcript"; tr="$ROOST_RESUME_V"
      else
        [ "${RF_STATE:-1}" -ge 2 ] && record_warn revive "$raw"
      fi
    fi
  fi

  if [ -n "$ROOST_RESUME_PST" ]; then
    # The pending record's resume block (§4.6). The pane's own directory
    # does not count: a placeholder runs where restore put it, and §5.1
    # reads the saved `cwd`.
    roost_pending__get "$ROOST_PENDING_FILE" harness; h="$ROOST_PENDING_V"
    roost_pending__get "$ROOST_PENDING_FILE" session_id; sid="$ROOST_PENDING_V"
    roost_pending__get "$ROOST_PENDING_FILE" session_cwd; scwd="$ROOST_PENDING_V"
    roost_pending__get "$ROOST_PENDING_FILE" transcript; tr="$ROOST_PENDING_V"
    roost_pending__get "$ROOST_PENDING_FILE" cwd; pcwd="$ROOST_PENDING_V"
  fi
  # Step 2: does the identity agree with what the pane runs (§3.2's rule)?
  # A dead pane (remain-on-exit: an earlier revive whose resume exited
  # non-zero) runs nothing, so there is nothing to disagree; its last screen
  # said why, and this revive replaces it.
  #
  # A live pane is judged by roost_shape_agree_pane (scripts/lib/roost-shape.sh),
  # the ONE table save's writer asks too (Part 3's header, from Part 2's
  # review round 1, Fable N3), so a restore never refuses a pane revive would
  # resume. It carries the addition for a SHELL pane that this step first
  # made: a shell running a job (`sleep 60` reads `sleep`) is `exited`, not
  # `other`, and step 7's shell check decides; the pane's own process is
  # asked first, for every harness (review round 1, Codex B2). Its comment
  # has the whole why.
  agree=dead
  [ "$mode" = gone ] && agree=gone
  if [ -n "$ROOST_RESUME_PST" ]; then
    # Nothing to agree with: the key is the pending record's, and the pane
    # is checked by its state's column in step 7.
    agree=pending
  elif [ "$mode" != gone ] && [ "$dead" != 1 ] && [ -n "$h" ]; then
    agree="$(roost_shape_agree_pane "$h" "$cmd" "$ppid")"
  fi
  case "$agree" in
    nested|other)
      echo "roost revive: '$raw' runs '$cmd', not $h: its $h key ${sid:-(none)} is stale — nothing resumed" >&2
      # §9 Q4, revision 1: a stale key counts as none, so the same §5.6
      # listing as the no-key branch below follows (fix round 1). Its
      # harness is the one the pane's OWN command names, never the stale
      # key's: a Claude pane carrying a nested codex key lists Claude's
      # store, as restore does (roost_restore__listing_of). A command that
      # names no harness (`other`: an editor) has nothing to list.
      roost_close_harness "" "$cmd" ""; lh="$ROOST_CLOSE_HARNESS"
      ld="$pcwd"; [ -n "$ld" ] || ld="$scwd"
      [ -n "$lh" ] && [ -n "$ld" ] && roost_resume_print_listing "roost revive" "$lh" "$ld" >&2
      return 13 ;;
  esac
  if [ -z "$h" ] || [ -z "$sid" ]; then
    if [ -n "$h" ]; then
      echo "roost revive: '$raw' has no recorded conversation (harness $h, no session id)" >&2
    else
      echo "roost revive: '$raw' has no recorded conversation (no harness, no session id)" >&2
    fi
    # §5.6, after the exit-13 line (#191 Part 6): what the store holds for
    # the pane's directory, printed and never run — there is no key, so any
    # one of them is a guess, and a person picks. The harness is the
    # identity's, or for a pane with none (the 13 Claude panes of §2.6, a
    # codex pane on codex's shared app-server, #145) the one its own command
    # names, by close's table
    # (Claude runs as its version string). The directory is where the pane
    # is now, else the record's.
    lh="$h"
    if [ -z "$lh" ]; then roost_close_harness "" "$cmd" ""; lh="$ROOST_CLOSE_HARNESS"; fi
    ld="$pcwd"; [ -n "$ld" ] || ld="$scwd"
    [ -n "$ld" ] && roost_resume_print_listing "roost revive" "$lh" "$ld" >&2
    return 13
  fi
  rc=0; roost_resume_command "$h" "$sid" "$tr" >/dev/null || rc=$?
  if [ "$rc" != 0 ] && [ "$rc" != 3 ]; then
    echo "roost revive: '$raw': $ROOST_RESUME_WHY — nothing resumed" >&2; return 13
  fi
  # Step 3.
  if ! roost_have "$h"; then
    echo "roost revive: '$raw' ran $h, and $h is not on PATH — nothing resumed" >&2; return 14
  fi
  # Step 4 (§5.1). A Claude or pi pane whose transcript option is unset gets
  # the exact-id lookup, the one store file whose NAME carries the id (§4.1
  # step 1): the key's own file, not a guess.
  #
  # A recorded transcript that no longer exists gets the same lookup: Claude
  # deletes a transcript after 30 days, and a person may delete one. Found by
  # the live smoke (tests/live/revive-smoke.sh): a deleted transcript reached
  # step 4 as "names no usable directory" instead of the store miss it is.
  if [ -z "$tr" ] || [ ! -f "$tr" ]; then
    case "$h" in claude|pi) tr="$(roost_resume_exact_id "$h" "$sid" || true)" ;; esac
  fi
  # A Claude pane with no transcript recorded and none in the store under its
  # id: that is the store check's miss (step 5) reached early — Claude's
  # directory comes from the transcript, so there is nothing to choose from —
  # and it is said in step 5's words.
  if [ "$h" = claude ] && [ -z "$tr" ]; then
    echo "roost revive: $h no longer holds $sid; the pane is untouched" >&2; return 13
  fi
  if ! roost_resume_dir "$h" "$tr" "$scwd" "$pcwd" >/dev/null; then
    echo "roost revive: '$raw': $ROOST_RESUME_WHY — $h $sid not resumed" >&2; return 13
  fi
  dir="$ROOST_RESUME_DIR"
  if [ ! -d "$dir" ]; then
    echo "roost revive: '$raw': directory $dir no longer exists; not resuming elsewhere" >&2; return 15
  fi
  # Step 5 (§5.1a): the store, then another live pane carrying the key.
  rc=0; roost_resume_store_check "$h" "$sid" "$tr" || rc=$?
  if [ "$rc" = 3 ]; then
    argv=(); while IFS= read -r o; do argv+=("$o"); done < <(roost_resume_command "$h" "$sid" "$tr")
    echo "roost revive: '$raw': opencode resume is not checked (it creates a session it does not find); run: cd $(roost_sq "$dir") && ${argv[*]}" >&2
    return 13
  fi
  if [ "$rc" != 0 ]; then
    echo "roost revive: $h no longer holds $sid; the pane is untouched" >&2; return 13
  fi
  # The target itself is exempt only in place: there step 7 ends its process
  # before the resume starts. With --new-window it keeps running.
  exempt=""; [ "$mode" = place ] && exempt="$pane"
  if roost_resume__dup "$exempt" "$sid"; then
    echo "roost revive: $h $sid is open in $ROOST_RESUME_HOLDER; one conversation is never open in two panes — nothing resumed" >&2
    return 13
  fi
  # Step 5a: claim, before anything is launched — always, saving on or off
  # (roost_resume_claims_dir says where, and why there is no exemption).
  roost_target_require revive
  boot="${RW_STABLE_BOOT:-$(roost_resume__t display -p '#{start_time}-#{pid}' 2>/dev/null || true)}"
  if [ -z "$boot" ]; then
    echo "roost revive: cannot read the server's boot key, so no launch claim can be taken — nothing resumed" >&2
    return 1
  fi
  if ! roost_resume_claims_dir "$ROOST_RESUME_TFLAG" "$ROOST_RESUME_TSOCK" "$boot" >/dev/null; then
    echo "roost revive: no launch claim can be taken: $ROOST_RESUME_WHY — nothing resumed" >&2
    return 1
  fi
  # In place the claim names the pane now; a new window's pane is named
  # once `new-window` has made it (roost_resume_claim_pane, below).
  sd="$ROOST_RESUME_CLAIMS"
  # Step 5a, the PANE first (a pending pane): its rename to %N.launching,
  # then at once its `origin` line (roost_pending_take; the
  # ROOST_TEST_REVIVE_HOLD_BEFORE_ORIGIN seam sits between the two). Lost:
  # the worker or a key got there first, nothing touched.
  if [ -n "$ROOST_RESUME_PST" ]; then
    roost_target_require revive
    case "$ROOST_RESUME_PST" in
      waiting) o="$ROOST_RESUME_PL"; n=waiting ;;
      taken) o="$ROOST_RESUME_PL.taken"; n=taken ;;
      *) o="$ROOST_RESUME_PL.failed"; n="failed $ROOST_RESUME_PFIRST" ;;
    esac
    if ! ROOST_PENDING_SEAM=ROOST_TEST_REVIVE_HOLD_BEFORE_ORIGIN roost_pending_take "$o" "$ROOST_RESUME_PL.launching" "$n"; then
      if [ -e "$ROOST_RESUME_PL.taken" ] && [ "$ROOST_RESUME_PST" != taken ]; then
        echo "roost revive: '$raw' was taken by a key; roost revive it again to resume" >&2
      else
        echo "roost revive: '$raw' is already being resumed" >&2
      fi
      return 13
    fi
  fi
  rc=0; roost_resume_claim "$sd" "$h" "$sid" "$exempt" || rc=$?
  # A refused conversation claim puts back this run's pane claim (T8).
  if [ "$rc" != 0 ] && [ -n "$ROOST_RESUME_PST" ]; then roost_resume__pend_back ""; fi
  case "$rc" in
    0) claim="$ROOST_RESUME_CLAIM" ;;
    1) if [ -n "$ROOST_RESUME_BUSY" ]; then
         echo "roost revive: $h $sid $ROOST_RESUME_BUSY. Nothing was resumed; try again." >&2
       else
         echo "roost revive: $h $sid is already being launched in $ROOST_RESUME_HOLDER — nothing resumed" >&2
       fi
       return 13 ;;
    *) echo "roost revive: cannot claim $h $sid: $ROOST_RESUME_HOLDER" >&2; return 1 ;;
  esac
  # The plan's seam (its table, ROOST_TEST_REVIVE_HOLD): hold here, after the
  # claim and before step 7, so a test can change the pane in between.
  roost_shape__seam ROOST_TEST_REVIVE_HOLD
  # Step 7's checks, from here on every refusal releases this run's claim.
  # Only in place: a gone pane runs nothing, and --new-window leaves the
  # target running.
  #
  # READ AGAIN HERE, not at the start (review round 1, Codex B3): between the
  # first read and this point revive checked the PATH, the store, every other
  # pane and took its claim, and an agent that started a turn meanwhile was
  # replaced without --force on the strength of an `idle` read long before.
  # So the badge, the pane's process and its foreground are read again now;
  # a process or foreground that changed is a pane that is no longer the one
  # judged, refused like a busy one. What remains is the instant between this
  # read and the respawn, which no check can close.
  if [ -n "$ROOST_RESUME_PST" ]; then
    # Step 7's check for the state step 5a renamed FROM (§4.7's last column;
    # revision 4 item 1) — never the badge or the foreground, which a
    # placeholder's wait changes every five seconds:
    #   waiting, failed, waiting   the placeholder line written for this
    #                              file, and alive; no shell check, the
    #                              rename proved no key arrived. Fails: T9
    #   failed, dead               pane_dead 1. Fails: T9
    #   taken, failed, interrupted the shell checks: no child process, else
    #                              T8 back, exit 1, unless --force (a
    #                              placeholder's own wait has a child, so an
    #                              interrupted placeholder is refused too)
    roost_resume__fmt "$pane" '#{pane_dead}'; dead="$ROOST_RESUME_V"
    roost_resume__fmt "$pane" '#{pane_pid}'; ppid="$ROOST_RESUME_V"
    case "$ROOST_RESUME_PST" in
      waiting|failed-waiting)
        o="$(roost_resume__read display -p -t "$pane" '#{pane_start_command}' 2>/dev/null || true)"
        if [ "$dead" != 0 ] || ! roost_pending__is_placeholder "$o" "$ROOST_RESUME_PL" "$h"; then
          roost_resume__pend_changed "$claim"
          echo "roost revive: '$raw' no longer runs its placeholder — someone replaced it; nothing resumed" >&2
          return 1
        fi ;;
      failed-dead)
        if [ "$dead" != 1 ]; then
          roost_resume__pend_changed "$claim"
          echo "roost revive: '$raw' is no longer the dead pane it was; nothing resumed" >&2
          return 1
        fi ;;
      *)
        if [ "$force" != 1 ] && [ "$dead" != 1 ]; then
          kids="$(pgrep -P "$ppid" 2>/dev/null || true)"
          if [ -n "$kids" ]; then
            kid="$(ps -o comm= -p "${kids%%$'\n'*}" 2>/dev/null | sed 's/^ *//' || true)"
            roost_resume__pend_back "$claim"
            echo "roost revive: '$raw' is a shell running ${kid:-a job}; that is a person's work — pass --force to replace it" >&2
            return 1
          fi
        fi ;;
    esac
  elif [ "$mode" = place ]; then
    o="$dead|$ppid|$cmd"
    roost_resume__opt "$pane" @agent_state; state="$ROOST_RESUME_V"
    roost_resume__fmt "$pane" '#{pane_dead}'; dead="$ROOST_RESUME_V"
    roost_resume__fmt "$pane" '#{pane_pid}'; ppid="$ROOST_RESUME_V"
    roost_resume__fmt "$pane" '#{pane_current_command}'; cmd="$ROOST_RESUME_V"
    if [ "$o" != "$dead|$ppid|$cmd" ] && [ "$force" != 1 ]; then
      roost_resume_release "$claim"
      echo "roost revive: '$raw' changed while revive checked it (now running '$cmd') — nothing resumed; run it again, or pass --force" >&2
      return 1
    fi
  fi
  if [ "$mode" = place ] && [ "$dead" != 1 ] && [ -z "$ROOST_RESUME_PST" ]; then
    case "$state" in
      working|blocked)
        if [ "$state" = blocked ] && roost_unblock_pane "$pane"; then
          :
        elif [ "$force" != 1 ]; then
          roost_resume_release "$claim"
          echo "roost revive: '$raw' is $state — replacing it now would end its agent mid-turn; wait for it, or pass --force" >&2
          return 1
        fi ;;
    esac
    # A shell pane whose shell has a child is running a person's job.
    if [ "$agree" = exited ] && [ "$force" != 1 ]; then
      kids="$(pgrep -P "$ppid" 2>/dev/null || true)"
      if [ -n "$kids" ]; then
        kid="$(ps -o comm= -p "${kids%%$'\n'*}" 2>/dev/null | sed 's/^ *//' || true)"
        roost_resume_release "$claim"
        echo "roost revive: '$raw' is a shell running ${kid:-a job}; that is a person's work — pass --force to replace it" >&2
        return 1
      fi
    fi
  fi
  # Step 6: the argv, never a string for a shell; through roost-pane-shell on
  # a wired server, so roost's shim directory is first on PATH (#58).
  # The harness's home goes with it (roost_resume_env_argv): the store just
  # checked is the store it is launched with.
  argv=(); while IFS= read -r o; do argv+=("$o"); done < <(roost_resume_env_argv "$h"; roost_resume_command "$h" "$sid" "$tr")
  if pane_cmd_wired; then argv=("$ROOST_HOME/scripts/roost-pane-shell" "${argv[@]}"); fi
  if [ -n "$RW_STABLE_ID" ]; then
    # Quote for tmux's command parser so respawn-pane still receives argv.
    # No shell evaluates the resumed command or its directory.
    launch="-c $(roost_sq "$dir")"
    for o in "${argv[@]}"; do launch="$launch $(roost_sq "$o")"; done
  fi
  if [ "$mode" != place ]; then
    # A new window, `new-window -d` so no client's focus moves, in the old
    # pane's session (roost_resume__home_session). Made holding a `sleep`,
    # then given `remain-on-exit failed`, then respawned with the resume: set
    # on a pane already running the resume, the option would come too late
    # for a resume that exits non-zero at once — the case it is the net for.
    if [ "$mode" = newwin ]; then
      if [ -n "$RW_STABLE_ID" ]; then
        pane_id="$RW_STABLE_ID"
      elif roost_pane_id_ensure roost_resume__t "$pane"; then
        pane_id="$ROOST_PANE_ID"
      else
        roost_resume_release "$claim"
        echo "roost revive: could not read the original pane's ID" >&2
        return 2
      fi
    fi
    sess="$(roost_resume__home_session "$rsess")"
    new=""
    if [ -n "$sess" ]; then
      if [ -n "$RW_STABLE_ID" ]; then
        command="new-window -d -P -F '#{pane_id}' -t $(roost_sq "=$sess:") -c $(roost_sq "$dir") 'exec sleep 60'"
        new="$(roost_resume__t if-shell -F -t "$pane" "$(roost_target_condition 1)" \
          "$command" 'display-message -p refused' 2>/dev/null || true)"
        if [ "$new" = refused ] || { [ -z "$new" ] && ! roost_target_matches; }; then
          roost_resume_release "$claim"
          roost_target_lost revive
        fi
      else
        new="$(roost_resume__t new-window -d -P -F '#{pane_id}' -t "=$sess:" -c "$dir" 'exec sleep 60' 2>/dev/null || true)"
      fi
    fi
    if [ -z "$new" ]; then
      roost_resume_release "$claim"
      roost_target_require revive
      echo "roost revive: tmux could not open a window for '$raw'" >&2
      return 1
    fi
    if [ -n "$claim" ] && ! roost_resume_claim_pane "$claim" "$new"; then
      # Another launcher took the claim over: it launches, this one does not.
      roost_resume__new_action "$new" "$boot" "kill-pane -t $new" || true
      echo "roost revive: $h $sid was claimed by another launcher meanwhile — nothing resumed" >&2
      return 13
    fi
    roost_resume__new_action "$new" "$boot" "set-option -p -t $new remain-on-exit failed" || true
    roost_resume__new_action "$new" "$boot" "set-option -p -t $new @roost-was $(roost_sq "$pane")" || true
    if [ -n "$rname" ]; then roost_resume__new_action "$new" "$boot" "set-option -p -t $new @roost-name $(roost_sq "$rname")" || true; fi
    if [ "$mode" = newwin ]; then
      if ! roost_pane_id_move roost_resume__t "$pane" "$new" "$pane_id" "$boot"; then
        roost_resume__new_action "$new" "$boot" "kill-pane -t $new" || true
        roost_resume_release "$claim"
        echo "roost revive: could not move pane id '$pane_id' into the new window" >&2
        return 2
      fi
      moved=1
    elif ! roost_pane_id_restore roost_resume__t "$new" "$pane_id"; then
      roost_pane_id_ensure roost_resume__t "$new" || true
    fi
    rc=0
    if [ -n "$RW_STABLE_ID" ]; then
      roost_resume__new_action "$new" "$boot" "respawn-pane -k -t $new $launch" || rc=1
    else
      roost_resume__t respawn-pane -k -t "$new" -c "$dir" "${argv[@]}" 2>/dev/null || rc=1
    fi
    if [ "$rc" != 0 ]; then
      if [ "$moved" = 1 ] && ! roost_pane_id_move roost_resume__t "$new" "$pane" "$pane_id" "$boot"; then
        printf "roost revive: could not return pane id '%s' to %s\n" "$pane_id" "$pane" >&2
      fi
      roost_resume__new_action "$new" "$boot" "kill-pane -t $new" || true
      roost_resume_release "$claim"
      echo "roost revive: tmux could not start the resume for '$raw'" >&2
      return 1
    fi
  else
    # Step 7: clear, keep the pane on a failed exit, respawn with the command
    # always passed (a bare respawn-pane re-runs the pane's creation command,
    # §1). `-k` ends what runs there; the pane keeps its %N (§2.7).
    new="$pane"
    if [ -n "$claim" ] && ! roost_resume_claim_held "$claim"; then
      [ -n "$ROOST_RESUME_PST" ] && roost_resume__pend_back ""
      echo "roost revive: $h $sid was claimed by another launcher meanwhile — the pane is untouched" >&2
      return 13
    fi
    clear=()
    for o in $ROOST_RESUME_CLEAR; do clear+=(set-option -pu -t "$pane" "$o" ';'); done
    local old_dialog
    old_dialog="$(roost_resume__read display -p -t "$pane" '#{start_time}-#{pid} #{@roost-dialog}|#{@roost-dialogs}' 2>/dev/null || true)"
    # A roost command pane may have the reap hook's empty banner. Hand its
    # remain-on-exit options back to resume, with the normal failed-exit
    # banner. Leave format overrides on other panes alone.
    local reap_test='#{==:#{@roost-reap},1}' reap_clear
    reap_clear="set-option -pqu -t $pane @roost-reap ; set-option -pqu -t $pane remain-on-exit-format"
    # One tmux call for all of them; the list ends in a no-op so the last `;`
    # has a command after it.
    rc=0
    if [ -n "$RW_STABLE_ID" ]; then
      command="${clear[*]} set-option -p -t $pane remain-on-exit failed ; if-shell -F -t $pane '$reap_test' '$reap_clear' ; respawn-pane -k -t $pane $launch"
      if ! roost_target_action "$command" roost_resume__t; then
        if ! roost_target_matches; then
          if [ -n "$ROOST_RESUME_PST" ]; then roost_resume__pend_back ""; fi
          roost_resume_release "$claim"
          roost_target_lost revive
        fi
        rc=1
      fi
    else
      roost_resume__t "${clear[@]}" display -p -t "$pane" '' >/dev/null 2>&1 || true
      # Its own call, as restore sets it: a tmux that refuses `failed`
      # refuses only this, and the resume still runs, without the net.
      roost_resume__t set-option -p -t "$pane" remain-on-exit failed \; \
        if-shell -F -t "$pane" "$reap_test" "$reap_clear" 2>/dev/null || true
      roost_resume__t respawn-pane -k -t "$pane" -c "$dir" "${argv[@]}" 2>/dev/null || rc=1
    fi
    if [ -n "${old_dialog#* }" ]; then
      . "$ROOST_HOME/scripts/lib/roost-record.sh"
      roost_record_dialog_cleared "$pane" "$old_dialog"
    fi
    if [ "$rc" != 0 ]; then
      if [ -n "$ROOST_RESUME_PST" ]; then roost_resume__pend_changed "$claim"; else roost_resume_release "$claim"; fi
      echo "roost revive: tmux could not respawn '$raw'" >&2
      return 1
    fi
  fi
  # A failed, exited file is the person's to settle by revive: launched,
  # it goes (§4.7, the row's "removes the file once launched").
  [ -n "${ROOST_RESUME_XF:-}" ] && rm -f "$ROOST_RESUME_XF"
  # The respawn fired no hook (§2.7): save it (#51, §3.4, `--trigger
  # respawn`), so a revive into a dialog is on disk before identity lands.
  roost_shape_save_now "$ROOST_RESUME_TFLAG" "$ROOST_RESUME_TSOCK" respawn "$RW_STABLE_BOOT"
  # Step 8.
  argv=(); while IFS= read -r o; do argv+=("$o"); done < <(roost_resume_command "$h" "$sid" "$tr")
  if [ "$json" = 1 ]; then
    . "$ROOST_HOME/scripts/lib/roost-jsonout.sh"
    roost_jsonout_emit revive pane s "$new" was s "$pane" harness s "$h" \
      session_id s "$sid" command s "${argv[*]}" cwd s "$dir" || roost_jsonout_fail revive
  else
    printf '%s\n' "$new"
  fi
  if [ "$new" = "$pane" ]; then
    echo "roost revive: $new: launched ${argv[*]} in $dir" >&2
  else
    echo "roost revive: $new (was $pane): launched ${argv[*]} in $dir" >&2
  fi
  return 0
}
