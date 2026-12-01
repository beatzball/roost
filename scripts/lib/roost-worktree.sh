# roost-worktree.sh — `roost spawn --worktree` and `roost worktree list|remove`
# (#40). The design, every decision and every measurement these functions rest
# on, is docs/airig/specs/2026-12-01-worktree-spawn-and-fanout-design.md,
# Part 1 (§4). Section numbers below are that file's.
#
# Sourced by bin/roost, and only inside the arms that need it (`spawn` with a
# roost flag, `worktree`), so a plain `roost spawn` and every other command
# pay nothing for it. Needs bin/roost's `t`, and ROOST_PANE_ID_ALPHABET from
# scripts/lib/roost-pane-id.sh, which bin/roost sources at the top.
#
# roost is not a git client (§7). Everything here runs `git` and `tmux` and
# nothing else: no hosting provider, no push, no pull request. The one branch
# it ever deletes is the one it made a moment earlier, when the pane for it
# could not be made (§4.5); a worktree it removes keeps its branch (§4.8).
#
# Every refusal prints ONE stderr line naming the thing and returns its own
# code (§4.5). The codes are the exit codes `spawn` and `worktree` exit with:
#
#    2  usage          20  not a git repository   21  no main checkout (bare)
#   22  branch exists  23  path exists            24  no base
#   25  git refused `worktree add`                 26  a live pane is in it
#   27  git refused `worktree remove`
#
# Every path here is PHYSICAL. git prints the main checkout and every worktree
# with symlinks resolved (measured on git 2.50.1: a repository reached through
# macOS's /tmp symlink lists as /private/tmp/...), and tmux's
# #{pane_current_path} is the process's own cwd, also resolved. Comparing a
# logical path with either would call a pane outside a worktree it is in.
#
# bash 3.2, like the rest of roost: no associative arrays, and no expansion of
# an array that may be empty (bash 3.2 calls an empty "${a[@]}" unbound under
# `set -u`, which bin/roost runs with).

# roost_wt_draw N -> ROOST_WT_DRAW, N letters of the stable-ID alphabet from
# /dev/urandom, the way roost_pane_id__new draws a pane ID. 256 is a multiple
# of 32, so `byte % 32` favours no letter.
roost_wt_draw() {
  local bytes byte out=""
  ROOST_WT_DRAW=""
  bytes="$(od -An -N"$1" -tu1 /dev/urandom)" || return 1
  for byte in $bytes; do out="$out${ROOST_PANE_ID_ALPHABET:byte%32:1}"; done
  [ "${#out}" = "$1" ] || return 1
  ROOST_WT_DRAW="$out"
}

# roost_wt_say VERB TEXT — one line on stderr, the shape every roost refusal
# has.
roost_wt_say() { printf 'roost %s: %s\n' "$1" "$2" >&2; }

# roost_wt_name_ok NAME EXACT — 0 when NAME can become a folder and the branch
# `roost/NAME-xxx` (`roost/NAME` with --exact); else one line and 2 (§4.2).
#
# A `/` is refused before git sees the name: git would accept `fix/login`, and
# then the folder would be two folders and the window name would not be the
# folder's. `xxx` stands for the suffix: three letters of the alphabet can
# never make a valid name invalid, so checking with a stand-in answers for
# every draw at once.
roost_wt_name_ok() {
  local probe
  case "$1" in
    */*) roost_wt_say spawn "NAME '$1' may not contain '/' with --worktree: it becomes one folder"; return 2 ;;
  esac
  if [ "$2" = 1 ]; then probe="roost/$1"; else probe="roost/$1-xxx"; fi
  if ! git check-ref-format --branch "$probe" >/dev/null 2>&1; then
    roost_wt_say spawn "NAME '$1' cannot be a branch name: git refuses '$probe'"
    return 2
  fi
  return 0
}

# roost_wt_repo VERB DIR -> ROOST_WT_MAIN (the main checkout) and
# ROOST_WT_COMMON (the common git dir), both absolute and physical; else one
# line and 20 (not a repository) or 21 (bare: no main checkout).
#
# The main checkout is the FIRST entry of `git worktree list --porcelain`,
# which git documents as the main worktree. The spec words it as the dirname
# of `--git-common-dir` (§3.3, §4.4); the two agree for every ordinary
# repository, and only the listing is right for one made with
# `--separate-git-dir`, whose common dir sits somewhere else entirely. It is
# also how a bare repository is told apart: its first entry is `bare`, even
# when DIR is a worktree added to it, so a spawn from such a worktree is
# refused too (it has no main checkout to put a new worktree under).
roost_wt_repo() {
  local verb="$1" dir="$2" inside list first
  ROOST_WT_MAIN="" ROOST_WT_COMMON=""
  inside="$(git -C "$dir" rev-parse --is-inside-work-tree 2>/dev/null || true)"
  if [ "$inside" != true ]; then
    if [ "$(git -C "$dir" rev-parse --is-bare-repository 2>/dev/null || true)" = true ]; then
      roost_wt_say "$verb" "'$dir' is a bare repository: it has no main checkout to put a worktree under"
      return 21
    fi
    roost_wt_say "$verb" "'$dir' is not inside a git repository"
    return 20
  fi
  list="$(git -C "$dir" worktree list --porcelain 2>/dev/null || true)"
  # The FIRST entry alone: entries are separated by a blank line, and a `bare`
  # line inside it is what marks a bare main repository.
  first="${list%%$'\n\n'*}"
  case "$first" in
    *$'\nbare'|*$'\nbare\n'*)
      roost_wt_say "$verb" "'$dir' belongs to a bare repository: it has no main checkout to put a worktree under"
      return 21 ;;
  esac
  first="${first%%$'\n'*}"
  case "$first" in
    'worktree /'*) ROOST_WT_MAIN="${first#worktree }" ;;
    *) roost_wt_say "$verb" "'$dir': git did not name the main checkout"; return 20 ;;
  esac
  ROOST_WT_COMMON="$(git -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
  case "$ROOST_WT_COMMON" in
    /*) ;;
    *) roost_wt_say "$verb" "'$dir': git did not name the repository's git dir"; return 20 ;;
  esac
  return 0
}

# roost_wt_clash MAIN BRANCH LEAF -> 0 when all three names are free; 22 when
# BRANCH is a local branch or a remote-tracking ref of ANY remote; 23 when
# MAIN/.claude/worktrees/LEAF exists. Prints nothing: the caller draws again,
# or refuses with its own line.
#
# The remote-tracking check is what a number-on-clash scheme lacked (M2): the
# local branch and the path both said "free" for a branch still open in a
# pull request. It sees only what this clone has fetched; the random suffix
# is what covers the rest (decision 2).
#
# Any path, even an EMPTY directory, is a clash: git accepts an empty
# directory as a new worktree's path (M7), and #40 asks for a refusal.
roost_wt_clash() {
  local main="$1" branch="$2" leaf="$3" r
  ROOST_WT_CLASH_WITH=""
  if git -C "$main" show-ref --verify --quiet "refs/heads/$branch"; then
    ROOST_WT_CLASH_WITH="the branch '$branch' exists"
    return 22
  fi
  for r in $(git -C "$main" remote 2>/dev/null || true); do
    if git -C "$main" show-ref --verify --quiet "refs/remotes/$r/$branch"; then
      ROOST_WT_CLASH_WITH="the branch '$branch' exists on the remote '$r' (refs/remotes/$r/$branch)"
      return 22
    fi
  done
  if [ -e "$main/.claude/worktrees/$leaf" ] || [ -L "$main/.claude/worktrees/$leaf" ]; then
    ROOST_WT_CLASH_WITH="the path '$main/.claude/worktrees/$leaf' exists"
    return 23
  fi
  return 0
}

# roost_wt_base VERB DIR REF GIVEN -> ROOST_WT_BASE (what the base was asked
# as: REF, `<remote>/<branch>`, or HEAD), ROOST_WT_BASE_COMMIT (its full
# hash) and ROOST_WT_BASE_TMPREF (the private ref the fetch wrote, which the
# caller deletes on every way out, or ""); else one line and 24 (§4.3,
# decision 1).
#
# The fetch goes into a private ref named for this fetch alone, with no
# remote-tracking update (`--refmap=`) and no FETCH_HEAD: five plain fetches
# of one ref at once failed 20 times in 25 on `cannot lock ref`, and five of
# these failed 0 times in 25 (M6). The local default branch is never
# touched.
#
# GIT_TERMINAL_PROMPT=0 on the two commands that reach the network: a spawn is
# often run by a program with no person at a terminal (a board, an agent),
# and a remote that wants a password must fail at once with git's own
# message, not wait for ever on a prompt nobody sees. An ssh key is not
# affected: ssh asks through its own agent or askpass, not git's prompt.
roost_wt_base() {
  local verb="$1" dir="$2" ref="$3" given="$4" remotes r remote="" n=0 def="" sym err rc
  ROOST_WT_BASE="" ROOST_WT_BASE_COMMIT="" ROOST_WT_BASE_TMPREF=""
  if [ "$given" = 1 ]; then
    ROOST_WT_BASE_COMMIT="$(git -C "$dir" rev-parse --verify --quiet "$ref^{commit}" 2>/dev/null || true)"
    if [ -z "$ROOST_WT_BASE_COMMIT" ]; then
      roost_wt_say "$verb" "--base '$ref' does not name a commit in '$dir'"
      return 24
    fi
    ROOST_WT_BASE="$ref"
    return 0
  fi
  remotes="$(git -C "$dir" remote 2>/dev/null || true)"
  for r in $remotes; do
    n=$((n + 1))
    [ "$r" = origin ] && remote=origin
  done
  if [ -z "$remote" ] && [ "$n" = 1 ]; then remote="$remotes"; fi
  if [ -z "$remote" ] && [ "$n" -gt 1 ]; then
    roost_wt_say "$verb" "no base: the repository has $n remotes and none is named origin ($(printf '%s' "$remotes" | tr '\n' ' ' | sed 's/ $//')); pass --base REF"
    return 24
  fi
  if [ -z "$remote" ]; then
    ROOST_WT_BASE_COMMIT="$(git -C "$dir" rev-parse --verify --quiet 'HEAD^{commit}' 2>/dev/null || true)"
    if [ -z "$ROOST_WT_BASE_COMMIT" ]; then
      roost_wt_say "$verb" "no base: the repository has no remote and HEAD names no commit yet"
      return 24
    fi
    ROOST_WT_BASE=HEAD
    roost_wt_say "$verb" "the repository has no remote, so the worktree starts from HEAD (${ROOST_WT_BASE_COMMIT:0:7})"
    return 0
  fi
  # The remote's default branch: its local HEAD ref when the clone has one,
  # else ask the remote (M1: a repository made with `git init` + `git remote
  # add` may have no refs/remotes/<remote>/HEAD).
  sym="$(git -C "$dir" symbolic-ref --quiet "refs/remotes/$remote/HEAD" 2>/dev/null || true)"
  case "$sym" in refs/remotes/"$remote"/?*) def="${sym#refs/remotes/"$remote"/}" ;; esac
  if [ -z "$def" ]; then
    sym="$(GIT_TERMINAL_PROMPT=0 git -C "$dir" ls-remote --symref "$remote" HEAD 2>/dev/null || true)"
    sym="${sym%%$'\n'*}"
    case "$sym" in
      'ref: refs/heads/'*) def="${sym#ref: refs/heads/}"; def="${def%%$'\t'*}" ;;
    esac
  fi
  if [ -z "$def" ]; then
    roost_wt_say "$verb" "no base: could not learn the default branch of the remote '$remote'; pass --base REF"
    return 24
  fi
  roost_wt_draw 6 || { roost_wt_say "$verb" "no base: could not read /dev/urandom"; return 24; }
  ROOST_WT_BASE_TMPREF="refs/roost/base/$ROOST_WT_DRAW"
  rc=0
  err="$(GIT_TERMINAL_PROMPT=0 git -C "$dir" fetch --quiet --refmap= --no-write-fetch-head \
    "$remote" "+refs/heads/$def:$ROOST_WT_BASE_TMPREF" 2>&1)" || rc=$?
  if [ "$rc" != 0 ]; then
    roost_wt_say "$verb" "no base: fetching '$def' from '$remote' failed: $(printf '%s' "$err" | tr '\n' ' ' | sed 's/ *$//')"
    roost_wt_drop_tmpref "$dir"
    return 24
  fi
  ROOST_WT_BASE_COMMIT="$(git -C "$dir" rev-parse --verify --quiet "$ROOST_WT_BASE_TMPREF^{commit}" 2>/dev/null || true)"
  if [ -z "$ROOST_WT_BASE_COMMIT" ]; then
    roost_wt_say "$verb" "no base: the fetch of '$def' from '$remote' left no commit"
    roost_wt_drop_tmpref "$dir"
    return 24
  fi
  ROOST_WT_BASE="$remote/$def"
  return 0
}

# roost_wt_drop_tmpref DIR — delete the private base ref, if one was made.
# Safe to call twice.
roost_wt_drop_tmpref() {
  [ -n "${ROOST_WT_BASE_TMPREF:-}" ] || return 0
  git -C "$1" update-ref -d "$ROOST_WT_BASE_TMPREF" >/dev/null 2>&1 || true
  ROOST_WT_BASE_TMPREF=""
}

# roost_wt_exclude VERB MAIN COMMON LEAF -> ROOST_WT_EXCLUDED 1 when this call
# added the line, else 0 (decision 4, §4.4).
#
# Asked of git, not of the file: a repository may already ignore `.claude/`
# in a committed .gitignore, and a person may ignore it in their global
# excludes file. Either way git says ignored and nothing is written. The
# line goes in the repository's OWN info/exclude, which is local and never
# committed — never .gitignore. Without it `git status` in the main checkout
# shows `?? .claude/`, and a `git add -A` there commits the other agents'
# checkouts as gitlinks (M3).
#
# Called after `mkdir -p .claude/worktrees`, so git sees a directory, and asked
# about the leaf that is about to be made: git answers for a path that does
# not exist yet from its leading directories (measured on git 2.50.1).
roost_wt_exclude() {
  local verb="$1" main="$2" common="$3" leaf="$4" f last=""
  ROOST_WT_EXCLUDED=0
  git -C "$main" check-ignore -q ".claude/worktrees/$leaf" 2>/dev/null && return 0
  f="$common/info/exclude"
  mkdir -p "$common/info" 2>/dev/null || return 0
  # A file that does not end in a newline would glue the new line onto its
  # last pattern.
  if [ -s "$f" ]; then last="$(tail -c 1 "$f" 2>/dev/null || true)"; fi
  {
    [ -z "$last" ] || printf '\n'
    printf '/.claude/worktrees/\n'
  } >> "$f" 2>/dev/null || return 0
  ROOST_WT_EXCLUDED=1
  roost_wt_say "$verb" "added /.claude/worktrees/ to $f, so git status in the main checkout does not list the worktrees (a local file, never committed)"
}

# roost_wt_copy VERB MAIN WT -> ROOST_WT_COPIED, the paths it copied, one per
# line (§4.4).
#
# The list is `roost.worktreeCopy` in the repository's LOCAL git config only,
# never a committed file: a cloned repository must not be able to make roost
# copy anything, so the person who cloned it has to set it themselves. Each
# value is a path relative to the main checkout, copied only when it exists
# there and git says it is ignored: a tracked file is already in the worktree,
# and an untracked one that is not ignored is somebody's work, not
# configuration. Plain files and folders, `cp -pR`, no globs, no sync.
#
# A value that is absolute or climbs out with `..` is skipped: relative to the
# main checkout means inside it.
roost_wt_copy() {
  local verb="$1" main="$2" wt="$3" list v why
  ROOST_WT_COPIED=""
  list="$(git -C "$main" config --local --get-all roost.worktreeCopy 2>/dev/null || true)"
  [ -n "$list" ] || return 0
  while IFS= read -r v; do
    [ -n "$v" ] || continue
    while [ "${v%/}" != "$v" ]; do v="${v%/}"; done
    why=""
    case "/$v/" in
      //*) why="it is not a path relative to the main checkout" ;;
      */../*|*/./*) why="it may not contain '.' or '..'" ;;
    esac
    # Never the worktrees folder, a folder that holds it, or anything in it
    # (fix round 1, found by review). `.claude` is the natural value for a
    # person who wants .claude/settings.local.json in every worktree, and it
    # copied every older worktree into the new one: each copy keeps a `.git`
    # FILE naming the ORIGINAL worktree's git dir, so a `git add` inside the
    # copy writes into another agent's index -- the hazard #40 exists to end.
    if [ -z "$why" ]; then
      case "$v" in
        .claude|.claude/worktrees|.claude/worktrees/*)
          why="it is or holds .claude/worktrees, where the other worktrees live; name the files inside .claude instead" ;;
      esac
    fi
    if [ -z "$why" ] && [ ! -e "$main/$v" ] && [ ! -L "$main/$v" ]; then
      why="it does not exist in the main checkout"
    fi
    if [ -z "$why" ] && ! git -C "$main" check-ignore -q -- "$v" 2>/dev/null; then
      why="git does not ignore it (a tracked file is already in the worktree)"
    fi
    if [ -z "$why" ] && { [ -e "$wt/$v" ] || [ -L "$wt/$v" ]; }; then
      why="it already exists in the worktree"
    fi
    if [ -z "$why" ]; then
      case "$v" in */*) mkdir -p "$wt/${v%/*}" 2>/dev/null || why="could not make its folder in the worktree" ;; esac
    fi
    if [ -z "$why" ] && ! cp -pR "$main/$v" "$wt/$v" 2>/dev/null; then
      why="cp failed"
    fi
    if [ -n "$why" ]; then
      roost_wt_say "$verb" "roost.worktreeCopy '$v' skipped: $why"
      continue
    fi
    ROOST_WT_COPIED="$ROOST_WT_COPIED$v"$'\n'
  done <<EOF
$list
EOF
}

# roost_wt_copied_json -> ROOST_WT_COPIED_JSON, ROOST_WT_COPIED as a JSON
# list of strings, each through roost_jsonout_encode. Built BEFORE
# roost_jsonout_emit runs, because the encoder's output array is shared.
roost_wt_copied_json() {
  local -a items
  local v k=0 sep="" doc="["
  items=()
  while IFS= read -r v; do
    [ -n "$v" ] && items+=("$v")
  done <<EOF
$ROOST_WT_COPIED
EOF
  if [ "${#items[@]}" -gt 0 ]; then
    roost_jsonout_encode "${items[@]}" || return 1
    while [ "$k" -lt "${#items[@]}" ]; do
      doc="$doc$sep${ROOST_JSONOUT_STR[k]}"; sep=","; k=$((k + 1))
    done
  fi
  ROOST_WT_COPIED_JSON="$doc]"
}

# roost_wt_create VERB DIR NAME EXACT BASE BASE_GIVEN — everything `spawn
# --worktree` does before the pane: the checks of §4.5 in their order, then
# the base, the folder, the exclude line, `git worktree add`, the copies and
# the base in git config. Returns 0 or a refusal code (one line already
# printed). On 0 it sets:
#
#   ROOST_WT_MAIN ROOST_WT_COMMON   the repository
#   ROOST_WT_LEAF                   NAME-SFX, or NAME with --exact: the window,
#                                   the folder, and the branch after `roost/`
#   ROOST_WT_PATH ROOST_WT_BRANCH   the worktree and its branch
#   ROOST_WT_BASE ROOST_WT_BASE_COMMIT
#   ROOST_WT_EXCLUDED ROOST_WT_COPIED
#
# Before every check passes, the only thing made is the private base ref, and
# it is deleted on every way out. After them, in order: the folder, the
# exclude line, the worktree. The folder and the line stay when `git worktree
# add` then fails (25): both are harmless and the next spawn wants them.
roost_wt_create() {
  local verb="$1" dir="$2" name="$3" exact="$4" base="$5" base_given="$6"
  local rc=0 draws=0 err dirty
  ROOST_WT_LEAF="" ROOST_WT_PATH="" ROOST_WT_BRANCH="" ROOST_WT_EXCLUDED=0 ROOST_WT_COPIED=""
  ROOST_WT_BASE_TMPREF=""
  roost_wt_name_ok "$name" "$exact" || return $?
  roost_wt_repo "$verb" "$dir" || return $?
  # A branch named exactly `roost` is a file where git needs a folder: no
  # `roost/…` branch can exist beside it (decision 3). Refused as "the branch
  # exists", 22, because that is what is in the way.
  if git -C "$ROOST_WT_MAIN" show-ref --verify --quiet refs/heads/roost; then
    roost_wt_say "$verb" "the repository has a branch named 'roost', so git cannot make a 'roost/…' branch beside it"
    return 22
  fi
  while :; do
    if [ "$exact" = 1 ]; then
      ROOST_WT_LEAF="$name"
    else
      roost_wt_draw 3 || { roost_wt_say "$verb" "could not read /dev/urandom"; return 1; }
      ROOST_WT_LEAF="$name-$ROOST_WT_DRAW"
    fi
    ROOST_WT_BRANCH="roost/$ROOST_WT_LEAF"
    rc=0
    roost_wt_clash "$ROOST_WT_MAIN" "$ROOST_WT_BRANCH" "$ROOST_WT_LEAF" || rc=$?
    [ "$rc" = 0 ] && break
    draws=$((draws + 1))
    if [ "$exact" = 1 ]; then
      roost_wt_say "$verb" "$ROOST_WT_CLASH_WITH (--exact takes no suffix)"
      return "$rc"
    fi
    if [ "$draws" -ge 5 ]; then
      roost_wt_say "$verb" "$ROOST_WT_CLASH_WITH, after 5 draws of a suffix for '$name'"
      return "$rc"
    fi
  done
  ROOST_WT_PATH="$ROOST_WT_MAIN/.claude/worktrees/$ROOST_WT_LEAF"
  roost_wt_base "$verb" "$dir" "$base" "$base_given" || return $?
  # Uncommitted changes in DIR are never carried and never touched (§4.3).
  # Nothing is lost, so this is a line, not a refusal. Said whenever the base
  # IS the caller's own commit -- `--base HEAD`, or no remote -- because that
  # is when a person would expect them to come along.
  case "$ROOST_WT_BASE" in
    HEAD|@)
      dirty="$(git -C "$dir" status --porcelain 2>/dev/null | head -n 1 || true)"
      if [ -n "$dirty" ]; then
        roost_wt_say "$verb" "'$dir' has uncommitted changes; they stay there and are not in the new worktree"
      fi ;;
  esac
  if ! mkdir -p "$ROOST_WT_MAIN/.claude/worktrees" 2>/dev/null; then
    roost_wt_say "$verb" "could not make '$ROOST_WT_MAIN/.claude/worktrees'"
    roost_wt_drop_tmpref "$dir"
    return 25
  fi
  roost_wt_exclude "$verb" "$ROOST_WT_MAIN" "$ROOST_WT_COMMON" "$ROOST_WT_LEAF"
  rc=0
  err="$(git -C "$ROOST_WT_MAIN" worktree add --quiet --no-track -b "$ROOST_WT_BRANCH" "$ROOST_WT_PATH" "$ROOST_WT_BASE_COMMIT" 2>&1)" || rc=$?
  roost_wt_drop_tmpref "$dir"
  if [ "$rc" != 0 ]; then
    roost_wt_say "$verb" "git refused to make the worktree: $(printf '%s' "$err" | tr '\n' ' ' | sed 's/ *$//')"
    return 25
  fi
  roost_wt_copy "$verb" "$ROOST_WT_MAIN" "$ROOST_WT_PATH"
  # The base outlives the pane record's 30 days here (§4.7). A failure costs
  # `worktree list` its base column and nothing else.
  git -C "$ROOST_WT_MAIN" config "branch.$ROOST_WT_BRANCH.roostBase" "$ROOST_WT_BASE_COMMIT" >/dev/null 2>&1 || true
  return 0
}

# roost_wt_undo — the pane could not be made (§4.5, "No half-made pane"):
# remove the worktree made a moment ago, and delete its branch, which points
# at the base and holds nothing. Without --force: a fresh worktree holds only
# the ignored copies, which `git worktree remove` takes with it (M7). The one
# place roost deletes a branch. `git branch -D` also drops the branch's config
# section, the roostBase line with it.
roost_wt_undo() {
  [ -n "${ROOST_WT_PATH:-}" ] || return 0
  if git -C "$ROOST_WT_MAIN" worktree remove "$ROOST_WT_PATH" >/dev/null 2>&1; then
    git -C "$ROOST_WT_MAIN" branch -D "$ROOST_WT_BRANCH" >/dev/null 2>&1 || true
    roost_wt_say spawn "the pane was not made, so the worktree '$ROOST_WT_PATH' and its branch '$ROOST_WT_BRANCH' were removed"
  else
    roost_wt_say spawn "the pane was not made, and the worktree '$ROOST_WT_PATH' could not be removed; remove it with: git -C '$ROOST_WT_MAIN' worktree remove '$ROOST_WT_PATH'"
  fi
  ROOST_WT_PATH=""
}

# roost_wt_record PANE — the three facts on the pane and in its kept record
# (§4.7). Options through bin/roost's roost_placement_option, so a stable
# placement keeps its guard; the record the way scripts/lib/roost-identity.sh
# writes `cwd`, so the files sit beside the names roost-record.sh reserves and
# outlive the pane. Both fail soft: the printed path and the git config are
# the contract, and a pane that already closed must not turn a made worktree
# into an error.
roost_wt_record() {
  local pane="$1" boot sock dir
  roost_placement_option "$pane" @roost-worktree "$ROOST_WT_PATH" 2>/dev/null || true
  roost_placement_option "$pane" @roost-worktree-branch "$ROOST_WT_BRANCH" 2>/dev/null || true
  roost_placement_option "$pane" @roost-worktree-base "$ROOST_WT_BASE_COMMIT" 2>/dev/null || true
  . "$ROOST_HOME/scripts/lib/roost-record.sh"
  roost_record_root
  [ -n "$ROOST_RECORD_ROOT" ] || return 0
  boot="$(t display-message -p -t "$pane" '#{start_time}-#{pid}|#{socket_path}' 2>/dev/null || true)"
  sock="${boot#*|}"; boot="${boot%%|*}"
  case "$boot" in [0-9]*-[0-9]*) ;; *) return 0 ;; esac
  roost_record_pane_dir "$boot" "$pane" || return 0
  dir="$ROOST_RECORD_PANE_DIR"
  roost_record_ensure "$dir" "$sock" || return 0
  roost_record__put "$dir/worktree" "$ROOST_WT_PATH
" || true
  roost_record__put "$dir/branch" "$ROOST_WT_BRANCH
" || true
  roost_record__put "$dir/base" "$ROOST_WT_BASE_COMMIT
" || true
  [ "$ROOST_RECORD_CREATED" != 1 ] || roost_record_sweep
}

# roost_wt_physical PATH -> ROOST_WT_PHYS, PATH with every symlink resolved,
# or 1 when it is not a directory that can be entered.
roost_wt_physical() {
  ROOST_WT_PHYS="$(cd -P -- "$1" 2>/dev/null && pwd -P)" || { ROOST_WT_PHYS=""; return 1; }
  [ -n "$ROOST_WT_PHYS" ]
}

# roost_wt_pane_in PATH -> ROOST_WT_IN, the first live pane on THIS server
# whose directory is PATH or below it, or whose @roost-worktree names PATH
# (§4.8 step 2); "" when none, or when no server runs. Panes of other roost
# servers are not looked at: git's own refusals still guard their work.
roost_wt_pane_in() {
  local want="$1" rows row id cur wt
  ROOST_WT_IN=""
  # `|` between the fields: a pane id cannot hold one, and the two paths are
  # last and second to last, split from the front, so a `|` inside a path
  # can only mis-split @roost-worktree, which is compared whole anyway.
  rows="$(t list-panes -a -F '#{pane_id}|#{@roost-worktree}|#{pane_current_path}' 2>/dev/null || true)"
  [ -n "$rows" ] || return 0
  while IFS= read -r row; do
    id="${row%%|*}"; row="${row#*|}"
    wt="${row%%|*}"; cur="${row#*|}"
    case "$cur/" in "$want"/*) ROOST_WT_IN="$id"; return 0 ;; esac
    if [ "$wt" = "$want" ]; then ROOST_WT_IN="$id"; return 0; fi
  done <<EOF
$rows
EOF
}

# roost_wt_list_entries MAIN -> ROOST_WT_ROWS, one line per worktree under
# MAIN/.claude/worktrees/: "<path>|<branch or empty>". From git's own
# porcelain listing, so a folder there that git does not know is not listed,
# and a worktree git knows but whose folder is gone is.
roost_wt_list_entries() {
  local main="$1" line path="" branch="" under="$1/.claude/worktrees/" list
  ROOST_WT_ROWS=""
  list="$(git -C "$main" worktree list --porcelain 2>/dev/null || true)"
  while IFS= read -r line; do
    case "$line" in
      'worktree '*) path="${line#worktree }"; branch="" ;;
      'branch refs/heads/'*) branch="${line#branch refs/heads/}" ;;
      '')
        case "$path" in "$under"?*) ROOST_WT_ROWS="$ROOST_WT_ROWS$path|$branch"$'\n' ;; esac
        path="" ;;
    esac
  done <<EOF
$list

EOF
}

# roost_wt_list DIR JSON — `roost worktree list` (§4.8): every worktree under
# the repository's .claude/worktrees/, its branch, its base from
# branch.<branch>.roostBase (empty for one roost did not make), and the live
# pane on this server whose directory is in it.
roost_wt_list() {
  local dir="$1" json="$2" rc=0 row path branch base doc sep="" n=0
  local -a strs
  roost_wt_repo worktree "$dir" || return $?
  roost_wt_list_entries "$ROOST_WT_MAIN"
  if [ "$json" = 1 ]; then
    . "$ROOST_HOME/scripts/lib/roost-jsonout.sh"
    strs=(worktree-list "$ROOST_WT_MAIN")
  fi
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    path="${row%%|*}"; branch="${row#*|}"
    base=""
    [ -z "$branch" ] || base="$(git -C "$ROOST_WT_MAIN" config --get "branch.$branch.roostBase" 2>/dev/null || true)"
    roost_wt_pane_in "$path"
    if [ "$json" = 1 ]; then
      strs+=("$path" "$branch" "$base" "$ROOST_WT_IN")
      n=$((n + 1))
    else
      [ -n "$base" ] || base=-
      printf '%s\t%s\t%s\t%s\n' "${ROOST_WT_IN:--}" "${branch:--}" "${base:0:12}" "$path"
    fi
  done <<EOF
$ROOST_WT_ROWS
EOF
  [ "$json" = 1 ] || return 0
  roost_jsonout_encode "${strs[@]}" || roost_jsonout_fail worktree
  doc="{\"schema\":$ROOST_JSON_SCHEMA,\"command\":${ROOST_JSONOUT_STR[0]},\"repository\":${ROOST_JSONOUT_STR[1]},\"worktrees\":["
  local k=0 j=2 b p
  while [ "$k" -lt "$n" ]; do
    b=null; [ -z "${strs[j + 1]}" ] || b="${ROOST_JSONOUT_STR[j + 1]}"
    p=null; [ -z "${strs[j + 3]}" ] || p="${ROOST_JSONOUT_STR[j + 3]}"
    doc="$doc$sep{\"path\":${ROOST_JSONOUT_STR[j]},\"branch\":$b"
    if [ -n "${strs[j + 2]}" ]; then doc="$doc,\"base\":${ROOST_JSONOUT_STR[j + 2]}"; else doc="$doc,\"base\":null"; fi
    doc="$doc,\"pane\":$p}"
    sep=","; j=$((j + 4)); k=$((k + 1))
  done
  printf '%s]}\n' "$doc"
}

# roost_wt_remove_guard PATH MAIN BRANCH -> 0 when nothing below is true;
# else one line and 27. The cases git's own refusal misses (fix rounds 1 and
# 2, every one found by review and reproduced on git 2.50.1):
#
#   anything in PATH/.claude/worktrees: roost's own `/.claude/worktrees/`
#     line in info/exclude applies inside every worktree too, so whatever
#     sits there is IGNORED, and `git worktree remove` deletes ignored files
#     without a word. That was an agent's own nested worktree, and another
#     repository's checkout with its untracked work. Round 1 looked for
#     nested worktrees in git's listing; round 2 refuses on the folder
#     itself, which also covers another repository's checkout there. An
#     EMPTY folder is not in the way.
#   another worktree of this repository anywhere inside PATH (round 1,
#     dropped in round 2, back in round 3): a nested worktree in any ignored
#     folder is invisible to status the same way.
#   a detached HEAD that no branch, tag or remote-tracking ref holds: the
#     removal left the commit reachable from nothing. The hash and the
#     `git branch` line that keeps it are printed.
#   an index entry flagged --assume-unchanged (ls-files -v tags it in lower
#     case): git does not look at that file, so an edit, a deletion or a
#     mode change is invisible to it, and was deleted. Refused edited or not:
#     telling an edit from none meant hashing files, which round 1 did and
#     round 2 dropped (a tracked symlink or a submodule read as "changed",
#     and 2000 files took 49 s). The line says how to clear the flag.
#   an index entry flagged --skip-worktree (tag `S`) whose path is on disk.
#     Absent from disk is what a sparse checkout looks like, and loses
#     nothing.
#   an untracked file under status.showUntrackedFiles=no: checked by the
#     removal itself, which runs with that setting overridden (below).
#
# THE TAG IS MATCHED WITH [[:lower:]], NEVER [a-z]. In bash 3.2 under a
# UTF-8 locale a bracket range is read by collation and [a-z] matches
# capitals too, so every tracked file (`H`) was taken for a flagged one --
# the round-2 P0. One `ls-files` call, and no git call per file.
roost_wt_remove_guard() {
  local path="$1" main="$2" branch="$3" head kept e tag f what au="" sw="" nau=0 nsw=0 roost_wt_nested
  if [ -d "$path/.claude/worktrees" ]; then
    # Full paths, at most three, so the line names exactly what would go.
    what="$(ls -A "$path/.claude/worktrees" 2>/dev/null | head -n 3 | while IFS= read -r e; do printf "'%s/.claude/worktrees/%s' " "$path" "$e"; done | sed 's/ *$//')"
    if [ -n "$what" ]; then
      roost_wt_say worktree "'$path/.claude/worktrees' holds $what; git ignores that folder there (roost's exclude line), so removing '$path' would delete it unseen. Move or remove what is there first. Nothing was removed"
      return 27
    fi
  fi
  # Any worktree of this repository inside PATH, wherever it sits: a nested
  # worktree in ANY folder git ignores (.worktrees/, scratch/, tmp/) is as
  # invisible to status as one in .claude/worktrees, and was deleted with
  # the outer one (fix round 3; the .claude/worktrees rule above alone did not
  # cover it, and round 2 had dropped this check on the wrong brief). Read
  # with -z (git 2.36 or later), so a path holding `|`, a space or a newline is
  # one record and is compared whole. A git without -z gets whole `worktree `
  # lines instead, which only a path with a newline in it can defeat.
  roost_wt_nested=""
  if git -C "$main" worktree list --porcelain -z >/dev/null 2>&1; then
    while IFS= read -r -d '' e; do
      case "$e" in "worktree $path"/*) [ -e "${e#worktree }" ] && { roost_wt_nested="${e#worktree }"; break; } ;; esac
    done < <(git -C "$main" worktree list --porcelain -z 2>/dev/null)
  else
    while IFS= read -r e; do
      case "$e" in "worktree $path"/*) [ -e "${e#worktree }" ] && { roost_wt_nested="${e#worktree }"; break; } ;; esac
    done < <(git -C "$main" worktree list --porcelain 2>/dev/null)
  fi
  if [ -n "$roost_wt_nested" ]; then
    roost_wt_say worktree "'$path' holds another worktree, '$roost_wt_nested'; remove that one first (git -C '$main' worktree remove '$roost_wt_nested'). Nothing was removed"
    return 27
  fi
  if [ -z "$branch" ]; then
    head="$(git -C "$path" rev-parse --verify --quiet HEAD 2>/dev/null || true)"
    if [ -n "$head" ]; then
      kept="$(git -C "$main" for-each-ref --count=1 --format='%(refname)' --contains "$head" refs/heads refs/tags refs/remotes 2>/dev/null || true)"
      if [ -z "$kept" ]; then
        roost_wt_say worktree "'$path' is on a detached HEAD, $head, that no branch or tag holds; removing it would lose that commit. Nothing was removed"
        roost_wt_say worktree "to keep it: git -C '$main' branch NAME $head"
        return 27
      fi
    fi
  fi
  # -z: a path with a space, a quote or a newline stays one entry. The tag is
  # one letter and a space.
  while IFS= read -r -d '' e; do
    tag="${e%% *}"; f="${e#* }"
    case "$tag" in
      [[:lower:]])
        nau=$((nau + 1)); [ "$nau" -gt 3 ] || au="$au '$f'" ;;
      S)
        if [ -e "$path/$f" ] || [ -L "$path/$f" ]; then
          nsw=$((nsw + 1)); [ "$nsw" -gt 3 ] || sw="$sw '$f'"
        fi ;;
    esac
  done < <(git -C "$path" ls-files -v -z 2>/dev/null || true)
  if [ "$nau" -gt 0 ]; then
    roost_wt_say worktree "'$path' has $nau file(s) marked --assume-unchanged, which git does not check:$au. Nothing was removed"
    roost_wt_say worktree "to clear the flag: git -C '$path' update-index --no-assume-unchanged FILE"
    return 27
  fi
  if [ "$nsw" -gt 0 ]; then
    roost_wt_say worktree "'$path' has $nsw file(s) marked --skip-worktree that are on disk, which git does not check:$sw. Nothing was removed"
    roost_wt_say worktree "to clear the flag: git -C '$path' update-index --no-skip-worktree FILE"
    return 27
  fi
  return 0
}

# roost_wt_remove PATH JSON — `roost worktree remove` once the caller has
# turned a TGT into a PATH (§4.8). Never `--force`, and the branch is KEPT:
# its commits are the work. roost prints the `git branch -d` a person may run
# next, and never runs it.
roost_wt_remove() {
  local arg="$1" json="$2" path main branch count rc err leaf
  if ! roost_wt_physical "$arg"; then
    roost_wt_say worktree "'$arg' is not a folder roost can find"
    return 2
  fi
  path="$ROOST_WT_PHYS"
  roost_wt_repo worktree "$path" >/dev/null 2>&1 || {
    roost_wt_say worktree "'$arg' is not a git worktree"
    return 2
  }
  main="$ROOST_WT_MAIN"
  leaf="${path#"$main"/.claude/worktrees/}"
  case "$leaf" in
    "$path"|''|*/*)
      roost_wt_say worktree "'$path' is not a worktree under '$main/.claude/worktrees/'; roost removes only those"
      return 2 ;;
  esac
  roost_wt_list_entries "$main"
  case "$ROOST_WT_ROWS" in
    "$path|"*|*$'\n'"$path|"*) ;;
    *) roost_wt_say worktree "git does not list '$path' as a worktree of '$main'"; return 2 ;;
  esac
  branch="$(printf '%s' "$ROOST_WT_ROWS" | grep -F -- "$path|" | head -n 1)"
  branch="${branch#*|}"
  roost_wt_pane_in "$path"
  if [ -n "$ROOST_WT_IN" ]; then
    roost_wt_say worktree "the pane $ROOST_WT_IN is in '$path'; roost close it first (roost never closes a pane to remove a worktree)"
    return 26
  fi
  # Work git's own check does not see (fix round 1, every case found by
  # review and reproduced on git 2.50.1). `git worktree remove` without
  # --force refuses modified and untracked files, but it judges them the way
  # `git status` does, so each of these passed it and the work was deleted.
  # roost refuses them itself, with 27, and names what is in the way.
  roost_wt_remove_guard "$path" "$main" "$branch" || return $?
  # Counted BEFORE the removal: `git worktree remove` deletes ignored files
  # without a word (M7), so this count is the only trace of them. A folder
  # git ignores whole counts once (--directory), so a node_modules is one
  # path, not thirty thousand files.
  count="$(git -C "$path" ls-files --others --ignored --exclude-standard --directory 2>/dev/null | grep -c . || true)"
  rc=0
  # status.showUntrackedFiles=no (the repository's config or a person's own)
  # makes git's check blind to a new file, and it was deleted with the folder.
  # Overridden for this one command; never --force.
  err="$(git -c status.showUntrackedFiles=normal -C "$main" worktree remove "$path" 2>&1)" || rc=$?
  if [ "$rc" != 0 ]; then
    printf '%s\n' "$err" >&2
    roost_wt_say worktree "git refused to remove '$path' (nothing was removed; roost has no --force: a person who wants to discard the work runs git worktree remove --force)"
    return 27
  fi
  if [ "$json" = 1 ]; then
    . "$ROOST_HOME/scripts/lib/roost-jsonout.sh"
    roost_jsonout_emit worktree-remove worktree s "$path" branch z "$branch" repository s "$main" ignored_removed i "$count" \
      || roost_jsonout_fail worktree
  else
    printf '%s\n' "$path"
  fi
  roost_wt_say worktree "removed '$path' and $count ignored path(s) in it; the branch '${branch:-(none)}' is kept"
  [ -z "$branch" ] || roost_wt_say worktree "to delete the branch once its work is merged: git -C '$main' branch -d '$branch'"
  return 0
}
