# roost-adapters.sh — the adapter path table: where each harness keeps its
# configuration, and where roost's symlink-shaped adapters go and must point.
#
# Shared by scripts/roost-validate (report + optional install offer),
# scripts/roost-install (the installer) and scripts/roost-doctor (the report).
# One table, because a tester's report, a doctor report and the installer's
# plan must never disagree about which file any of them means.
#
# opencode has two keys: `opencode` for 1.x (a file symlink at
# plugin/roost.js) and `opencode2` for 2.x (a DIRECTORY symlink at
# plugins/roost). roost_adapter_key, at the bottom, says which one the
# opencode on PATH gets (#150).

# roost_adapter_key needs roost_opencode_v2. Sourced by path relative to THIS
# file rather than from an inherited $ROOST_HOME, for the reason
# _roost_adapter_root below spells out at length: bin/roost exports ROOST_HOME
# into every pane of the session it starts, so a caller running inside a roost
# session would otherwise read the version check out of a DIFFERENT checkout.
# Guarded the way scripts/lib/roost-json.sh guards its own sibling:
# scripts/roost-doctor sources both files, and re-sourcing is wasted work
# rather than a bug.
if ! declare -f roost_opencode_v2 >/dev/null 2>&1; then
  . "$(cd -P "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/roost-opencode.sh"
fi

# roost_adapter_home HARNESS — the directory that harness actually keeps its
# configuration and credentials in. Per harness, and never assumed to be the
# XDG one: AGENTS.md §8 exists because copilot ignores XDG entirely, and pi and
# codex each have their own override too.
roost_adapter_home() {
  case "$1" in
    # opencode 2 keeps the same configuration directory as 1.x; only where
    # the adapter goes inside it changed.
    opencode|opencode2) printf '%s/opencode' "${XDG_CONFIG_HOME:-$HOME/.config}" ;;
    pi)       printf '%s' "${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}" ;;
    copilot)  printf '%s' "${COPILOT_HOME:-$HOME/.copilot}" ;;
    codex)    printf '%s' "${CODEX_HOME:-$HOME/.codex}" ;;
    # Derived from the settings FILE rather than stated independently, so the
    # two can never disagree when $CLAUDE_SETTINGS moves the file somewhere
    # this directory does not contain. claude is the only harness whose
    # override names a file instead of a directory.
    claude)   local cs; cs="$(roost_adapter_settings claude)"; printf '%s' "${cs%/*}" ;;
  esac
}

# roost_adapter_settings HARNESS — the JSON file roost has to edit for the
# harnesses that are configured by JSON rather than by a symlink. Added
# because scripts/roost-install had restated claude's path inline and
# scripts/roost-doctor kept its own copy of the same expression, the
# $CLAUDE_SETTINGS override and all — two definitions of one path, and roost install WRITES to that
# path, which is where a divergence stops being cosmetic. One definition,
# here, for the same reason roost_adapter_path exists for the symlink three.
#
# $CLAUDE_SETTINGS is honoured because roost-doctor honoured it first; a
# report and an installer that disagreed about which file they mean is the
# exact failure this file's header exists to prevent. Both callers are on this
# function FOR CLAUDE — scripts/roost-doctor sources this file and asks it for
# the path it reports on — which is the one that matters most, because it is
# the path `roost install` writes to under an override the user chose.
#
# The rest of the duplication is still here, and this comment used to say it
# was gone. roost-doctor spells copilot's settings.json and codex's hooks.json
# itself, and builds the three adapter paths and their targets from its own
# expressions rather than from roost_adapter_path / roost_adapter_target.
# Pre-existing, and none of those copies honour an override this file does not
# — but "no copy is left to drift" is not true of them, and the next person
# must not read it as an invariant they can lean on.
#
# Named by file and not by line number, because the line number this comment
# used to carry is exactly what went stale first.
#
# Prints nothing for a harness with no JSON config of its own (the symlink
# three), the same way roost_adapter_path prints nothing for codex.
roost_adapter_settings() {
  case "$1" in
    claude)  printf '%s' "${CLAUDE_SETTINGS:-$HOME/.claude/settings.json}" ;;
    copilot) printf '%s/settings.json' "$(roost_adapter_home copilot)" ;;
    codex)   printf '%s/hooks.json' "$(roost_adapter_home codex)" ;;
  esac
}

# _roost_adapter_root — the checkout root, for roost_adapter_target's install
# targets. A lib cannot depend on a caller's variable name (roost-validate
# calls its own copy $HERE; bin/roost calls its own $ROOST_HOME) OR on an
# inherited environment variable of any name: `bin/roost` exports ROOST_HOME
# into every pane of the session it starts (`t set-environment -g ROOST_HOME
# ...`), so a process running inside a roost session — including roost
# validate run by hand from a SECOND checkout, inside a server the FIRST
# checkout started — would otherwise read the wrong checkout's root. Measured
# consequence: with that branch in place, `roost_adapter_state opencode` for
# one unchanged on-disk symlink returned `foreign` outside a roost pane and
# `ok` inside one, and on the write path `offer_adapter_install` would have
# created a symlink pointing at the OTHER checkout while the report claimed it
# linked this one. So this always resolves fresh from this file's own
# location — following symlinks, then two directories up from
# scripts/lib/roost-adapters.sh to the checkout root — the same way bin/roost
# resolves its own, and never reads $ROOST_HOME.
_roost_adapter_root() {
  local source dir root
  source="${BASH_SOURCE[0]}"
  while [ -L "$source" ]; do
    dir="$(cd -P "$(dirname "$source")" && pwd)"
    source="$(readlink "$source")"
    [[ "$source" != /* ]] && source="$dir/$source"
  done
  root="$(cd -P "$(dirname "$source")/../.." && pwd)"
  # Strip a trailing slash so a pathologically-resolved root can never turn
  # the caller's "$root/adapters/..." into "$root//adapters/...".
  printf '%s' "${root%/}"
}

# roost_adapter_path / roost_adapter_target HARNESS — the symlink roost wants,
# and what it must point at. One pair, used by the state check, the install
# offer and the skip text, so those three can never disagree about which file
# they mean.
roost_adapter_path() {
  local home; home="$(roost_adapter_home "$1")"
  case "$1" in
    opencode) printf '%s/plugin/roost.js' "$home" ;;
    # A directory, not a file: 2.x loads a plugin from a folder under
    # plugins/ (plural), and the folder roost links is adapters/opencode/v2.
    opencode2) printf '%s/plugins/roost' "$home" ;;
    pi)       printf '%s/extensions/roost.ts' "$home" ;;
    copilot)  printf '%s/extensions/roost/extension.mjs' "$home" ;;
  esac
}
roost_adapter_target() {
  local here; here="$(_roost_adapter_root)"
  case "$1" in
    opencode) printf '%s/adapters/opencode/roost.js' "$here" ;;
    opencode2) printf '%s/adapters/opencode/v2' "$here" ;;
    pi)       printf '%s/adapters/pi/roost.ts' "$here" ;;
    copilot)  printf '%s/adapters/copilot/extension.mjs' "$here" ;;
  esac
}

# roost_adapter_tail HARNESS -> the path tail every roost checkout's adapter
# for that harness ends in. The one list roost_adapter_target prints from,
# written once more here so a link's TEXT can be matched without resolving
# it (a target under a moved home still names the adapter).
roost_adapter_tail() {
  case "$1" in
    opencode)  printf '/adapters/opencode/roost.js' ;;
    opencode2) printf '/adapters/opencode/v2' ;;
    pi)        printf '/adapters/pi/roost.ts' ;;
    copilot)   printf '/adapters/copilot/extension.mjs' ;;
  esac
}

# roost_adapter_link_names HARNESS PATH — true when the symlink at PATH has
# text ending in HARNESS's adapter tail. A trailing slash is stripped first: a
# directory link may carry one.
roost_adapter_link_names() {
  local text tail; text="$(readlink "$2")" || return 1
  text="${text%/}"
  # A harness with no tail (claude, codex) would make the glob below `*`, which
  # matches every link, so an empty tail must never match.
  tail="$(roost_adapter_tail "$1")"; [ -n "$tail" ] || return 1
  case "$text" in *"$tail") return 0 ;; *) return 1 ;; esac
}

# roost_adapter_state HARNESS -> ok | missing | dangling | other-checkout | foreign | none
#
# Reports what is AT the path. What to do about each value is each caller's
# own policy, not this function's — roost validate currently treats dangling
# exactly like foreign (see h_adapter_fix and offer_adapter_install), but that
# is validate's choice and is not guaranteed to stay true for every caller.
#
#   ok        the symlink is there and points at THIS checkout
#   missing   nothing at that path at all — safe to create
#   dangling  a symlink is there but points at nothing that exists. This is
#             OURS to have broken — the checkout it pointed at moved or was
#             deleted — not a tester's own file, so a caller is free to treat
#             it differently from foreign.
#   other-checkout  a live symlink whose text names a roost adapter in a DIFFERENT checkout — roost's own link, from a second copy of roost
#   foreign   something else occupies the path and is NOT a dangling link:
#             the tester's own extension, or any other file or link that is
#             not roost's.
#             "it is probably ours" is not a good enough reason to delete a
#             file (AGENTS.md §9 — verify, do not assume) — a caller that
#             wants to leave these alone reports the exact fix instead.
#   none      this harness has no symlink-shaped adapter (codex uses a hooks
#             file and a trust prompt, and both are out of scope for
#             installing)
#
# opencode2's adapter is a DIRECTORY symlink where the other three link a
# file, and the four states need no change for it: `-ef` follows a symlink to
# a directory exactly as it does to a file, so it is true for the link and
# its target directory; `-e` and `-L` behave the same for both; and a real
# directory sitting at the path is not `-ef` the target, so it reads foreign.
roost_adapter_state() {
  local h="$1"
  case "$h" in opencode|opencode2|pi|copilot) : ;; *) printf 'none'; return 0 ;; esac
  _roost_link_state "$(roost_adapter_path "$h")" "$(roost_adapter_target "$h")" \
    roost_adapter_link_names "$h"
}

# _roost_link_state PATH WANT NAMES_FN HARNESS -> one of the five words above
# (never `none`). The body roost_adapter_state always had, taken out so the
# skill link below reports the SAME five states by the same tests, in the same
# order. NAMES_FN HARNESS PATH is the one thing the two disagree on: what makes
# a live link "another copy of roost's" rather than a stranger's.
_roost_link_state() {
  local path="$1" want="$2" names="$3" h="$4"
  if [ ! -e "$path" ] && [ ! -L "$path" ]; then printf 'missing'
  elif [ -L "$path" ] && [ ! -e "$path" ]; then printf 'dangling'
  elif [ "$path" -ef "$want" ]; then printf 'ok'
  elif [ -L "$path" ] && "$names" "$h" "$path"; then printf 'other-checkout'
  else printf 'foreign'
  fi
}

# --- the roost skill (#208) --------------------------------------------------
# One symlink per harness, named `roost`, in that harness's own user-level
# skills folder, pointing at this checkout's skills/roost. A link to a
# DIRECTORY, like opencode2's adapter, so the five states need nothing new.
#
# Every folder below was MEASURED for #208, each with a live listing in
# redirected homes (a link to skills/roost beside a real-directory control):
# Claude Code 2.1.312 (its first API request, captured by a local stub),
# codex 0.164.0 (`skills/list` over `codex app-server`), opencode 2.1.3
# (`GET /api/skill` on a private `opencode serve`), Copilot CLI 1.0.103
# (`copilot skill list`) and pi 0.81.1 (`get_commands` in `--mode rpc`). All
# five follow the symlink. opencode 1.x was read from source only
# (v1.19.4, src/skill/index.ts: `{skill,skills}/**/SKILL.md` under each config
# dir, scanned with `symlink: true`), so both versions share one folder and
# one key here, and roost_adapter_key's opencode2 is folded back to opencode.
#
# Not ~/.agents/skills, though codex, opencode and pi read it too: Copilot
# 1.0.103 did not list a skill from it, its help text notwithstanding, and
# nothing but HOME moves it. A per-harness folder is also what makes install,
# doctor and validate speak about one harness at a time.
#
# Duplicates are harmless where measured: opencode also reads
# ~/.claude/skills, and with roost linked in both it listed one `roost`, from
# its own folder; codex with both $CODEX_HOME/skills and ~/.agents/skills
# linked listed one. opencode 1.x logs "duplicate skill name" and keeps one.

# roost_skill_dir HARNESS — the folder that harness reads user skills from.
#
# claude's is $CLAUDE_CONFIG_DIR/skills, and NOT roost_adapter_home claude:
# that is derived from $CLAUDE_SETTINGS, a FILE override roost honours for the
# hooks, and Claude Code does not look for skills beside it. Measured: with
# CLAUDE_CONFIG_DIR set, a skill in $HOME/.claude/skills was not listed. An
# empty CLAUDE_CONFIG_DIR is treated as unset, as `:-` does everywhere here.
roost_skill_dir() {
  case "$1" in
    claude) printf '%s/skills' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" ;;
    opencode|opencode2|codex|copilot|pi)
      printf '%s/skills' "$(roost_adapter_home "$1")" ;;
  esac
}
roost_skill_path() {
  local d; d="$(roost_skill_dir "$1")"
  [ -n "$d" ] && printf '%s/roost' "$d"
}
roost_skill_target() { printf '%s/skills/roost' "$(_roost_adapter_root)"; }

# roost_shell_quote VALUE — VALUE as one POSIX shell word: single quotes, each
# `'` in it written as `'\''`. For every value put into a command roost prints
# for a person to run later (install's undo lines). Double quotes are not
# enough there: `$name`, `$(cmd)` and backticks still expand inside them and
# `"` ends the word, so a folder named `config$slot` made an undo's guard and
# its `rm` act on `config-other`, a link install never made (#208, round 2).
# Pure shell, no sed: a command substitution would also drop a trailing newline.
roost_shell_quote() {
  local rest="$1" out=""
  while :; do
    case "$rest" in
      *"'"*) out="$out${rest%%"'"*}'\\''"; rest="${rest#*"'"}" ;;
      *) break ;;
    esac
  done
  printf "'%s%s'" "$out" "$rest"
}

# roost_skill_link_names HARNESS PATH — true when the live link at PATH is
# another copy of roost's skill. Stricter than roost_adapter_link_names, and
# on purpose: `/skills/roost` is a tail any skill collection named roost
# shares, so a link whose text merely ends in it is not enough to replace it.
# The directory it resolves to must also sit in a roost checkout, two levels
# under a root that carries scripts/lib/roost-adapters.sh. Only a LIVE link
# reaches this (_roost_link_state reports a dangling one first), so the
# resolve can be asked.
roost_skill_link_names() {
  local text root
  text="$(readlink "$2")" || return 1
  text="${text%/}"
  case "$text" in */skills/roost) : ;; *) return 1 ;; esac
  root="$(cd -P "$2/../.." 2>/dev/null && pwd)" || return 1
  [ -f "$root/scripts/lib/roost-adapters.sh" ]
}

# roost_skill_dangling_names PATH — true when the DANGLING link at PATH is
# provably a roost skill link: its text ends in /skills/roost AND the
# directory that text puts two levels above the skill still carries
# scripts/lib/roost-adapters.sh. The same proof roost_skill_link_names asks of
# a live link, asked of the link's TEXT, because there is nothing to resolve.
# A relative text is read from the link's own directory, as the kernel would.
#
# Anything it cannot prove is not roost's. `dangling` alone says only that the
# target is missing, not whose target it was: a user's own skill on a volume
# that is not mounted, or a broken link to some other tool's skill, reads the
# same, and replacing either loses something that was never roost's to touch.
# A roost checkout that was deleted or moved whole is refused by this too —
# the cost is one printed fix, where the other mistake costs a user's link.
roost_skill_dangling_names() {
  local text root
  text="$(readlink "$1")" || return 1
  text="${text%/}"
  case "$text" in */skills/roost) : ;; *) return 1 ;; esac
  root="${text%/skills/roost}"
  case "$root" in /*) : ;; *) root="$(dirname "$1")/$root" ;; esac
  [ -f "$root/scripts/lib/roost-adapters.sh" ]
}

# roost_skill_state HARNESS -> ok | missing | dangling | other-checkout | foreign | none
# The same five words roost_adapter_state prints, with the same meanings;
# `none` for a name that has no skills folder. One difference, and it makes
# `dangling` mean what its comment above says: a dangling link is `dangling`
# here only when roost_skill_dangling_names proves it is roost's, and
# `foreign` otherwise. Install's plan, its re-check before writing, doctor
# and validate all ask this one function, so all four refuse the same link.
roost_skill_state() {
  local path st; path="$(roost_skill_path "$1")"
  [ -n "$path" ] || { printf 'none'; return 0; }
  st="$(_roost_link_state "$path" "$(roost_skill_target)" roost_skill_link_names "$1")"
  if [ "$st" = dangling ] && ! roost_skill_dangling_names "$path"; then st=foreign; fi
  printf '%s' "$st"
}

# roost_checkout_is_worktree [DIR] — true when DIR (default: this checkout) is
# a linked git worktree and not the primary checkout. In the primary checkout
# --git-common-dir and --git-dir are both `.git`; in a worktree --git-dir is
# `<primary>/.git/worktrees/<name>` while the common dir stays the primary's.
# Each is made absolute against DIR first, because git prints them relative
# in the primary checkout and absolute elsewhere. False, not an error, when
# git is missing or DIR is not in a work tree, EXCEPT when DIR holds a `.git`
# FILE: see _roost_gitfile_says below.
#
# When git cannot answer, a `.git` file (a gitfile, which is what a worktree
# or a submodule has) reads as a worktree. Failing closed matters here: a
# worktree on a machine whose `git` on PATH is a stub, or where git refuses
# the directory with "dubious ownership", must not read as the primary
# checkout and take the primary's links. A `.git` directory, or no `.git` at
# all, still reads as not a worktree.
roost_checkout_is_worktree() {
  local dir="${1:-$(_roost_adapter_root)}" common gitdir
  command -v git >/dev/null 2>&1 || { _roost_gitfile_says "$dir"; return; }
  common="$(git -C "$dir" rev-parse --git-common-dir 2>/dev/null)" || { _roost_gitfile_says "$dir"; return; }
  gitdir="$(git -C "$dir" rev-parse --git-dir 2>/dev/null)" || { _roost_gitfile_says "$dir"; return; }
  common="$(cd -P "$dir" && cd -P "$common" 2>/dev/null && pwd)" || { _roost_gitfile_says "$dir"; return; }
  gitdir="$(cd -P "$dir" && cd -P "$gitdir" 2>/dev/null && pwd)" || { _roost_gitfile_says "$dir"; return; }
  [ "$common" != "$gitdir" ]
}
# _roost_gitfile_says DIR — the fallback when git gives no answer: true when
# DIR/.git is a regular file.
_roost_gitfile_says() { [ -f "$1/.git" ]; }

# roost_adapter_names_1x PATH — true when PATH is a symlink whose text names a
# roost 1.x opencode adapter, in this checkout or any other. The same test
# scripts/roost-doctor applies before it calls a leftover link roost's, so the
# two never disagree about whose link it is. Used for a DANGLING link only:
# with the target gone there is nothing to `-ef` against, and the link's own
# text is all that says whose it was.
#
# It lives here, not in scripts/roost-install, because two scripts must agree
# on it: the installer decides with it whether to remove a dangling
# plugin/roost.js on opencode 2, and scripts/roost-validate's offer predicts
# that removal with it. Two copies drifted once already — validate's offer said
# "will be removed" about a link the installer then refused.
roost_adapter_names_1x() {
  [ -L "$1" ] || return 1
  case "$(readlink "$1" 2>/dev/null)" in
    */adapters/opencode/roost.js) return 0 ;;
    *) return 1 ;;
  esac
}

# roost_adapter_key HARNESS -> the table key that harness gets on this
# machine. Prints `opencode2` when HARNESS is `opencode` and the opencode on
# PATH is 2.x or later (roost_opencode_v2, scripts/lib/roost-opencode.sh);
# otherwise prints HARNESS unchanged.
#
# Every caller that acts on the opencode on PATH asks this, so install, doctor
# and validate cannot disagree about which adapter a machine gets. "Not 2.x"
# includes no opencode at all and one whose version could not be read; those
# keep the 1.x key, for the reasons roost_opencode_v2's own comment gives.
#
# It runs `opencode --version` (bounded, in a throwaway directory -- see
# roost_opencode_version) only when HARNESS is `opencode`.
roost_adapter_key() {
  local h="${1-}"
  if [ "$h" = opencode ] && roost_opencode_v2; then
    printf 'opencode2'
  else
    printf '%s' "$h"
  fi
}

# --- the folder-trust dialogs (#40, decision 5) --------------------------------
#
# The dialog a harness shows, before any hook can fire, when it starts in a
# folder it has never been told to trust. No hook reports it (measured, M5 in
# docs/airig/specs/2026-12-01-worktree-spawn-and-fanout-design.md: no badge,
# no API request), so the trust watcher `roost spawn` starts reads the screen
# for it (scripts/lib/roost-unblock.sh, roost_trust_watch).
#
# ONE TABLE, so a re-measure changes one place. These are the harnesses'
# words, not roost's: a reworded dialog is missed until it is measured again,
# and the version beside each row says when it last was. A row is
#
#   harness|measured on|text|text|...
#
# and the dialog is on screen when EVERY text BEGINS A LINE of it (see
# roost_adapter__heads: after the indent, a selection marker such as `❯` or
# `›`, and a choice number such as `1.`). Not anywhere on the screen (#311,
# fix round 1, found by review): `send` reads the screen after its own paste,
# and a message that QUOTED "Yes, I trust this folder" was refused as a
# dialog, as was a shell command naming the words. Each harness needs more
# than one line: one line is what a single-line message can draw at a line
# start, and a draft is one line. Claude's are its two choices and its footer;
# codex's are its question and its first choice ("Trust this folder?" alone is
# a question a person could have typed, and the choice under it is what makes
# it codex's screen). The two screens, as measured, are
# tests/fixtures/trust-claude.txt and tests/fixtures/trust-codex.txt.
ROOST_TRUST_DIALOGS='claude|Claude Code 2.1.333|No, exit|Yes, I trust this folder|Enter to confirm
codex|codex-cli 0.171.0|Trust this folder?|Trust and continue'

# roost_adapter__heads SCREEN -> ROOST_ADAPTER_HEADS: every line of SCREEN
# with its indent, one leading token with no letter or digit in it (a
# selection marker, a box glyph, `>_`; tmux 3.4 and a C-locale client draw a
# non-ASCII one as `_`), and a choice number (`1.`) taken off, each line led by
# a newline. So `case "$ROOST_ADAPTER_HEADS" in *"$NL$text"*)` asks "does a
# line begin with TEXT", with no fork: this runs ten times a second while
# `send` waits. Plain parameter expansion, no regex: the texts stay literal.
roost_adapter__heads() {
  local line tok nl='
'
  ROOST_ADAPTER_HEADS=""
  while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"
    tok="${line%%[[:space:]]*}"
    case "$tok" in
      ''|*[[:alnum:]]*) ;;
      *) line="${line#"$tok"}"; line="${line#"${line%%[![:space:]]*}"}" ;;
    esac
    tok="${line%%[[:space:]]*}"
    case "$tok" in
      [0-9].|[0-9][0-9].) line="${line#"$tok"}"; line="${line#"${line%%[![:space:]]*}"}" ;;
    esac
    ROOST_ADAPTER_HEADS="$ROOST_ADAPTER_HEADS$nl$line"
  done <<SCREEN
$1
SCREEN
}

# roost_adapter_trust_dialog SCREEN -> 0 and ROOST_TRUST_HARNESS when SCREEN
# shows a dialog in the table; 1 otherwise. The texts are quoted in the
# patterns, so the `?` in codex's is a question mark, not a wildcard.
roost_adapter_trust_dialog() {
  local row rest h text nl='
' ok
  ROOST_TRUST_HARNESS=""
  roost_adapter__heads "$1"
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    h="${row%%|*}"; rest="${row#*|}"; rest="${rest#*|}"
    ok=1
    while :; do
      text="${rest%%|*}"
      case "$ROOST_ADAPTER_HEADS" in *"$nl$text"*) ;; *) ok=0; break ;; esac
      [ "$rest" != "$text" ] || break
      rest="${rest#*|}"
    done
    [ "$ok" = 1 ] || continue
    ROOST_TRUST_HARNESS="$h"
    return 0
  done <<ROWS
$ROOST_TRUST_DIALOGS
ROWS
  return 1
}

# --- a harness that has drawn but is not ready yet (#311) ----------------------
#
# `send` waits for a pane that `spawn` started a moment ago to draw something
# it can judge (bin/roost, send_start_wait). Most screens are judged by
# holding still for a second. One is not safe to judge that way: codex draws
# its banner, WITH its input line (`› Ask Codex to do anything`), before it
# has decided whether to ask about trust, and then replaces it with the trust
# dialog. Measured on codex-cli 0.171.0: 40-80 ms later on a quiet machine,
# and up to 4.4 s later at a load average of about 400, the banner unchanged
# all that time. Only once trust is settled does codex add its status line and
# the hint `← for agents · ? for shortcuts` (also at 80 columns), so a banner
# without that hint is still starting, however long it holds still.
#
# A row is
#
#   harness|measured on|text that says it is this harness's start|ready text
#
# and a screen where a line begins with the first text, and none with the
# second, is still starting. Line starts as in roost_adapter_trust_dialog
# (#311, fix round 1, found by review): anywhere on the screen, a folder
# named `/tmp/for agents/repo` in the banner made it ready, and the dialog
# took the text. ASCII only, for the reason given at placeholder_count in
# bin/roost: tmux 3.4 and a C-locale client rewrite other bytes.
#
# Claude Code 2.1.333 has no row: in a folder it has not trusted its dialog is
# its FIRST screen (every cold start measured, alone and six at a time), so a
# screen that has drawn and held still is enough there. A reworded codex
# screen is missed until it is measured again; then send falls back to
# waiting for the bound, which is slow, not unsafe.
ROOST_START_SCREENS='codex|codex-cli 0.171.0|OpenAI Codex (v|for agents'

# roost_adapter_starting SCREEN -> 0 when SCREEN is a harness's start screen
# that is not ready yet (ROOST_START_HARNESS names it); 1 otherwise, with
# ROOST_START_READY naming the harness when SCREEN is its READY screen (both
# texts on it), and empty for a screen the table knows nothing about.
roost_adapter_starting() {
  local row rest h a b nl='
'
  ROOST_START_HARNESS="" ROOST_START_READY=""
  roost_adapter__heads "$1"
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    h="${row%%|*}"; rest="${row#*|}"; rest="${rest#*|}"
    a="${rest%%|*}"; b="${rest#*|}"
    case "$ROOST_ADAPTER_HEADS" in *"$nl$a"*) ;; *) continue ;; esac
    case "$ROOST_ADAPTER_HEADS" in *"$nl$b"*) ROOST_START_READY="$h"; return 1 ;; esac
    ROOST_START_HARNESS="$h"
    return 0
  done <<ROWS
$ROOST_START_SCREENS
ROWS
  return 1
}

# --- the first prompt a fan-out worker is started with (#288) ------------------
#
# `roost fanout add` puts a worker's first prompt on its command line, not
# through `send`: a fresh pane has no badge, so `send` could print no turn, and
# an Enter typed into a pane that is on a trust dialog either exits Claude or
# trusts the whole repository for codex (M5 in
# docs/airig/specs/2026-12-01-worktree-spawn-and-fanout-design.md, §5.3). The
# command line has neither problem. Each harness takes the prompt in its own
# form, and this is the ONE table of them, so a re-measure changes one place.
# A row is
#
#   harness|form|where the form comes from
#
# with form `arg` (the prompt is the last positional argument) or `flag NAME`
# (the prompt follows the flag NAME). A harness with no row is refused by
# `fanout add` (exit 8) until its form is measured; `--no-prompt` starts any
# command as handed. Claude's row is measured (M4: `claude --session-id U
# --name N 'say ok'` filed the prompt in U's transcript). codex's is measured
# too: in the #288 live pass, `codex -c check_for_update_on_startup=false
# PROMPT` in a trusted folder put PROMPT in its input box and submitted it
# (`codex [OPTIONS] [PROMPT]` in its `--help`); in an untrusted one the trust
# dialog came first and the prompt waited behind it. opencode's is read from
# its `--help` (`--prompt string`) and not yet run.
ROOST_FIRST_PROMPTS='claude|arg|measured, M4, Claude Code 2.1.333
codex|arg|measured, #288 live pass, codex-cli 0.171.0
opencode|flag --prompt|opencode 2.1.3 --help: --prompt string'

# roost_adapter_first_prompt HARNESS -> 0 and ROOST_FIRST_PROMPT_FORM (`arg`
# or `flag NAME`) when the table has a row for HARNESS; 1 otherwise.
roost_adapter_first_prompt() {
  local row rest
  ROOST_FIRST_PROMPT_FORM=""
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    [ "${row%%|*}" = "$1" ] || continue
    rest="${row#*|}"
    ROOST_FIRST_PROMPT_FORM="${rest%%|*}"
    return 0
  done <<ROWS
$ROOST_FIRST_PROMPTS
ROWS
  return 1
}
