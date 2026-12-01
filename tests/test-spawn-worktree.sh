#!/usr/bin/env bash
# tests/test-spawn-worktree.sh — `roost spawn --worktree` and `roost worktree
# list|remove` (#40). The oracle of
# docs/airig/specs/2026-12-01-worktree-spawn-and-fanout-design.md §1, Part 1.
#
# Everything runs in this run's own temp directory: a bare repository as "the
# remote" (a local path, not the network), clones of it, and a throwaway tmux
# server on its own -S socket. git reads no global or system config, so a
# developer's own ignore file cannot hide `.claude/` and make the exclude
# assertions pass for the wrong reason (the first M3 run was wrong exactly
# that way). No test here creates a branch or a worktree in the roost
# repository itself.
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOST="$HERE/bin/roost"

work="$(mktemp -d /tmp/amx.XXXX)"
work="$(cd -P "$work" && pwd)"      # physical: git and tmux print physical paths
s="$work/s"
export HOME="$work/home" XDG_CONFIG_HOME="$work/home/config" XDG_STATE_HOME="$work/home/state" \
       XDG_DATA_HOME="$work/home/data" CODEX_HOME="$work/home/codex" COPILOT_HOME="$work/home/copilot"
mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
# The trust watcher (§4.10) is tested in tests/test-trust-watch.sh. Here it
# would only add a background poller to every spawn with a command.
export ROOST_TRUST_LOOK=0
trap 'tmux -S "$s" kill-server 2>/dev/null; rm -rf "$work"' EXIT

# The first pane, and this file itself, start in the run's own folder. A
# `send-keys -t ""` -- a pane id that was never printed -- goes to the active
# pane, and the first version of this file started that pane wherever the
# test was run from: one run, before spawn knew --worktree, typed `git add &&
# git commit` into it and committed into the roost checkout it was run from.
# require_pane below stops the empty id; this makes the fallback harmless.
cd "$work"
tmux -S "$s" -f /dev/null new-session -d -s main -x 200 -y 50 -c "$work" 'ENV= exec /bin/sh'
tmux -S "$s" set-option -g default-shell /bin/sh
export ROOST_SOCKET="$s"
unset TMUX TMUX_PANE
T() { tmux -S "$s" "$@"; }
windows() { T list-windows -a -F '#{window_id}' | wc -l | tr -d ' '; }

# rr DIR ARGS... — run roost from DIR; sets out, err, rc.
rr() {
  local d="$1"; shift
  rc=0
  out="$(cd "$d" && "$ROOST" "$@" 2>"$work/err")" || rc=$?
  err="$(cat "$work/err")"
}

# The M1 shape: a remote, a clone of it, and then the remote moves on, so the
# clone's main and origin/main are one commit behind.
g() { git -C "$@"; }
mkremote() {   # mkremote NAME -> $work/NAME.git, a clone at $work/NAME
  local n="$1"
  git init -q --bare -b main "$work/$n.git"
  git init -q -b main "$work/seed-$n"
  echo one > "$work/seed-$n/README"
  g "$work/seed-$n" add README && g "$work/seed-$n" commit -qm one
  g "$work/seed-$n" remote add origin "$work/$n.git"
  g "$work/seed-$n" push -q origin main
  git clone -q "$work/$n.git" "$work/$n"
  echo two >> "$work/seed-$n/README"
  g "$work/seed-$n" commit -qam two
  g "$work/seed-$n" push -q origin main
}
mkremote repo
R="$work/repo"
old_main="$(g "$R" rev-parse main)"
new_remote="$(g "$work/repo.git" rev-parse main)"

echo "=== the happy path: base, branch, folder, window, no upstream (M1)"
w0="$(windows)"
rr "$R" spawn --worktree fix-login
assert_eq "$rc" 0 "spawn --worktree exits 0"
pane="${out%% *}"; path="${out#* }"
case "$pane" in %[0-9]*) ok=0 ;; *) ok=1 ;; esac
assert_true "$ok" "the first word printed is the pane id [$out]"
leaf="${path##*/}"
case "$leaf" in fix-login-[0-9a-z][0-9a-z][0-9a-z]) ok=0 ;; *) ok=1 ;; esac
assert_true "$ok" "the folder is NAME-<3 letters> [$leaf]"
assert_eq "$path" "$R/.claude/worktrees/$leaf" "the worktree is under the main checkout's .claude/worktrees"
assert_eq "$(windows)" "$((w0 + 1))" "one window was made"
assert_eq "$(T display-message -p -t "$pane" '#{window_name}')" "$leaf" "the window is named like the folder"
assert_eq "$(g "$path" rev-parse --abbrev-ref HEAD)" "roost/$leaf" "the branch is roost/<folder>"
assert_eq "$(g "$path" rev-parse HEAD)" "$new_remote" "the base is the FETCHED remote default, not the stale local main"
assert_eq "$(g "$R" rev-parse main)" "$old_main" "the local default branch did not move"
g "$R" rev-parse --abbrev-ref "roost/$leaf@{upstream}" >/dev/null 2>&1
assert_eq "$?" 128 "the branch has no upstream (--no-track)"
assert_eq "$(g "$R" for-each-ref --format='%(refname)' refs/roost/)" "" "the private base ref is gone"
assert_eq "$(g "$R" config --get "branch.roost/$leaf.roostBase")" "$new_remote" "the base commit is in git config"
n=0; while [ "$n" -lt 50 ] && [ "$(T display-message -p -t "$pane" '#{pane_current_path}')" != "$path" ]; do sleep 0.1; n=$((n + 1)); done
assert_eq "$(T display-message -p -t "$pane" '#{pane_current_path}')" "$path" "the pane starts in the worktree (a plain shell: no CMD)"
assert_contains "$(cat "$R/.git/info/exclude")" "/.claude/worktrees/" "the exclude line is in the repository's own info/exclude"
assert_contains "$err" "info/exclude" "and stderr says so"
assert_eq "$(g "$R" status --porcelain)" "" "git status in the main checkout is clean"
assert_eq "$(g "$R" ls-files --error-unmatch .gitignore 2>/dev/null)" "" "no .gitignore was committed or made"

echo "=== a second spawn of the same NAME: a new suffix, the exclude line not added again"
rr "$R" spawn --worktree fix-login
assert_eq "$rc" 0 "second spawn exits 0"
leaf2="${out#* }"; leaf2="${leaf2##*/}"
[ "$leaf2" != "$leaf" ]; assert_true $? "a different suffix [$leaf2]"
assert_eq "$(grep -c '^/.claude/worktrees/$' "$R/.git/info/exclude")" 1 "the exclude line is there once"
case "$err" in *info/exclude*) ok=1 ;; *) ok=0 ;; esac
assert_true "$ok" "no exclude line on stderr the second time"

echo "=== --exact: no suffix, and a refusal on every kind of clash"
rr "$R" spawn --worktree --exact solo
assert_eq "$rc" 0 "--exact solo exits 0"
assert_eq "${out#* }" "$R/.claude/worktrees/solo" "--exact uses NAME as given"
w0="$(windows)"
rr "$R" spawn --worktree --exact solo
assert_eq "$rc" 22 "--exact on an existing branch exits 22"
assert_contains "$err" "roost/solo" "the line names the branch"
mkdir -p "$R/.claude/worktrees/empty"
rr "$R" spawn --worktree --exact empty
assert_eq "$rc" 23 "an EMPTY directory at the path exits 23 (git itself would accept it, M7)"
# control: git does accept it, so the refusal above is roost's own
g "$R" worktree add -q --no-track -b ctl-empty "$R/.claude/worktrees/empty" main >/dev/null 2>&1
assert_eq "$?" 0 "control: git worktree add takes the same empty directory"
g "$R" worktree remove "$R/.claude/worktrees/empty"; g "$R" branch -qD ctl-empty
# The M2 shape: a branch pushed for a pull request, gone locally, still known
# as a remote-tracking ref.
g "$work/seed-repo" push -q origin main:roost/pr
g "$R" fetch -q origin
rr "$R" spawn --worktree --exact pr
assert_eq "$rc" 22 "a remote-tracking roost/pr exits 22"
assert_contains "$err" "remote" "the line says it is on a remote"
g "$R" branch -q roost-ctl main
assert_eq "$(windows)" "$w0" "no window was made by any refusal"

echo "=== usage: exit 2, and nothing made"
before="$(ls "$R/.claude/worktrees" | sort)"
for args in "--worktree fix/login" "--worktree bad..name" "--base main x" "--exact x" \
            "--cwd $work/nowhere x" "--worktree --base"; do
  # shellcheck disable=SC2086
  rr "$R" spawn $args
  assert_eq "$rc" 2 "spawn $args exits 2"
done
assert_eq "$(ls "$R/.claude/worktrees" | sort)" "$before" "no folder was made by a usage refusal"
assert_eq "$(windows)" "$w0" "no window was made by a usage refusal"

echo "=== not a repository (20), bare (21)"
mkdir -p "$work/plain"
rr "$work" spawn --cwd "$work/plain" --worktree x
assert_eq "$rc" 20 "a folder that is not a repository exits 20"
assert_contains "$err" "not inside a git repository" "and says so"
rr "$work" spawn --cwd "$work/repo.git" --worktree x
assert_eq "$rc" 21 "a bare repository exits 21"
assert_contains "$err" "bare" "and says so"
assert_eq "$(windows)" "$w0" "no window was made"

echo "=== no base (24): bad --base, failed fetch, two remotes and no origin"
rr "$R" spawn --worktree --base no-such-ref x
assert_eq "$rc" 24 "--base that resolves to nothing exits 24"
git clone -q "$work/repo.git" "$work/broken"
g "$work/broken" remote set-url origin "$work/missing.git"
g "$work/broken" remote set-head origin -d 2>/dev/null
rr "$work/broken" spawn --worktree x
assert_eq "$rc" 24 "a remote that cannot be reached exits 24"
assert_eq "$(g "$work/broken" for-each-ref --format='%(refname)' refs/roost/)" "" "and leaves no private ref"
[ ! -e "$work/broken/.claude" ]; assert_true $? "and makes no folder"
git init -q -b main "$work/two"
g "$work/two" commit -q --allow-empty -m one
g "$work/two" remote add a "$work/repo.git"; g "$work/two" remote add b "$work/repo.git"
rr "$work/two" spawn --worktree x
assert_eq "$rc" 24 "two remotes and no origin exits 24"
assert_contains "$err" "a b" "the line names both remotes"

echo "=== git refused (25): the folder and the exclude line stay"
g "$R" branch -q roost/clash/sub main
rr "$R" spawn --worktree --exact clash
assert_eq "$rc" 25 "a branch git cannot make exits 25"
assert_contains "$err" "git refused" "git's reason is passed through"
[ ! -e "$R/.claude/worktrees/clash" ]; assert_true $? "no worktree folder was made"
assert_eq "$(g "$R" for-each-ref --format='%(refname)' refs/roost/)" "" "the private ref is gone after 25"
g "$R" branch -qD roost/clash/sub

echo "=== the pane cannot be made (1): the worktree and its branch are undone"
w0="$(windows)"
rr "$R" spawn --worktree --exact nopane -t '=no-such-session:'
assert_eq "$rc" 1 "a pane tmux refuses exits 1"
[ ! -e "$R/.claude/worktrees/nopane" ]; assert_true $? "the worktree was removed"
g "$R" show-ref --verify --quiet refs/heads/roost/nopane
assert_eq "$?" 1 "the branch it made was deleted"
assert_eq "$(g "$R" config --get branch.roost/nopane.roostBase)" "" "and its config with it"
assert_eq "$(windows)" "$w0" "no window"

echo "=== no remote: HEAD, with one line; --base HEAD on a dirty folder"
git init -q -b main "$work/local"
g "$work/local" commit -q --allow-empty -m one
rr "$work/local" spawn --worktree x
assert_eq "$rc" 0 "a repository with no remote spawns"
assert_contains "$err" "no remote" "and says the base is HEAD"
assert_eq "$(g "${out#* }" rev-parse HEAD)" "$(g "$work/local" rev-parse HEAD)" "from HEAD"
echo dirty >> "$R/README"
rr "$R" spawn --worktree --base HEAD dirty
assert_eq "$rc" 0 "--base HEAD on a dirty folder spawns"
assert_contains "$err" "uncommitted changes" "and says they stay behind"
assert_eq "$(g "${out#* }" rev-parse HEAD)" "$old_main" "from the caller's own commit"
assert_eq "$(cat "${out#* }/README")" "one" "without the uncommitted change"
assert_eq "$(tail -n 1 "$R/README")" "dirty" "the caller's change is untouched"
g "$R" checkout -q -- README

echo "=== the remote's HEAD ref missing: ls-remote finds the default"
g "$R" remote set-head origin -d
rr "$R" spawn --worktree nohead
assert_eq "$rc" 0 "spawn exits 0 with no refs/remotes/origin/HEAD"
assert_eq "$(g "${out#* }" rev-parse HEAD)" "$new_remote" "and starts at the remote's default"

echo "=== --cwd: from anywhere, and from inside a worktree (never nested)"
rr "$work" spawn --cwd "$R" --worktree fromfar
assert_eq "$rc" 0 "--cwd DIR --worktree from another folder exits 0"
far="${out#* }"
case "$far" in "$R/.claude/worktrees/fromfar-"*) ok=0 ;; *) ok=1 ;; esac
assert_true "$ok" "the worktree is in DIR's repository [$far]"
rr "$work" spawn --cwd "$far" --worktree inner
inner="${out#* }"
case "$inner" in "$R/.claude/worktrees/inner-"*) ok=0 ;; *) ok=1 ;; esac
assert_true "$ok" "a spawn from inside a worktree lands under the main checkout [$inner]"
rr "$work" spawn --cwd "$work/plain" plaincwd
assert_eq "$rc" 0 "--cwd without --worktree exits 0"
p="$out"
n=0; while [ "$n" -lt 50 ] && [ "$(T display-message -p -t "$p" '#{pane_current_path}')" != "$work/plain" ]; do sleep 0.1; n=$((n + 1)); done
assert_eq "$(T display-message -p -t "$p" '#{pane_current_path}')" "$work/plain" "--cwd alone starts the pane there"
assert_eq "$(T display-message -p -t "$p" '#{window_name}')" "plaincwd" "and the window name has no suffix"

echo "=== roost.worktreeCopy: ignored files only, local config only"
printf '.env\nbuild/\n' > "$R/.git/info/exclude.tmp"; cat "$R/.git/info/exclude.tmp" >> "$R/.git/info/exclude"
echo SECRET=1 > "$R/.env"
mkdir -p "$R/build/sub"; echo b > "$R/build/sub/f"
g "$R" config --add roost.worktreeCopy .env
g "$R" config --add roost.worktreeCopy build
g "$R" config --add roost.worktreeCopy README
g "$R" config --add roost.worktreeCopy missing
g "$R" config --add roost.worktreeCopy ../outside
rr "$R" spawn --worktree copies
assert_eq "$rc" 0 "spawn with a copy list exits 0"
cp_path="${out#* }"
assert_eq "$(cat "$cp_path/.env" 2>/dev/null)" "SECRET=1" "an ignored file is copied"
assert_eq "$(cat "$cp_path/build/sub/f" 2>/dev/null)" "b" "an ignored folder is copied whole"
assert_contains "$err" "'README' skipped" "a tracked file is skipped with a line"
assert_contains "$err" "'missing' skipped" "a missing file is skipped with a line"
assert_contains "$err" "'../outside' skipped" "a path that climbs out is skipped with a line"
g "$R" config --unset-all roost.worktreeCopy

echo "=== roost.worktreeCopy never copies the worktrees folder (fix round 1)"
mkremote cl
C="$work/cl"
printf '/.claude/\n' >> "$C/.git/info/exclude"
mkdir -p "$C/.claude"; echo '{}' > "$C/.claude/settings.local.json"
rr "$C" spawn --worktree --exact older
g "$C" config --add roost.worktreeCopy .claude
g "$C" config --add roost.worktreeCopy .claude/worktrees
g "$C" config --add roost.worktreeCopy .claude/worktrees/older
g "$C" config --add roost.worktreeCopy .claude/settings.local.json
rr "$C" spawn --worktree --exact newer
assert_eq "$rc" 0 "spawn with .claude in the copy list exits 0"
assert_contains "$err" "'.claude' skipped" "the value .claude is skipped with a line"
assert_contains "$err" "'.claude/worktrees' skipped" "the value .claude/worktrees is skipped with a line"
assert_contains "$err" "'.claude/worktrees/older' skipped" "a path under .claude/worktrees is skipped with a line"
[ ! -e "$C/.claude/worktrees/newer/.claude/worktrees" ]; assert_true $? "no worktree was copied into the new one"
assert_eq "$(cat "$C/.claude/worktrees/newer/.claude/settings.local.json" 2>/dev/null)" "{}" \
  "control: .claude/settings.local.json is copied"

echo "=== two panes commit without touching each other's index (#40)"
rr "$R" spawn --worktree --exact ia
pa="${out%% *}"; wa="${out#* }"
rr "$R" spawn --worktree --exact ib
pb="${out%% *}"; wb="${out#* }"
require_pane "$pa" "worktree pane A"; require_pane "$pb" "worktree pane B"
[ -d "$wa" ] && [ -d "$wb" ] || { printf '  FAIL: no worktree for pane A or B [%s] [%s]\n' "$wa" "$wb"; exit 1; }
# Each command names its own worktree, so even a key sent to the wrong pane
# could only ever commit there.
T send-keys -t "$pa" "cd '$wa' && echo a > a.txt && git add a.txt && git commit -qm from-a && echo DONE-A" Enter
T send-keys -t "$pb" "cd '$wb' && echo b > b.txt && git add b.txt && git commit -qm from-b && echo DONE-B" Enter
n=0; while [ "$n" -lt 100 ]; do
  T capture-pane -p -t "$pa" | grep -q '^DONE-A' && T capture-pane -p -t "$pb" | grep -q '^DONE-B' && break
  sleep 0.1; n=$((n + 1))
done
assert_eq "$(g "$wa" show --name-only --format= HEAD)" "a.txt" "pane A's commit holds only its own file"
assert_eq "$(g "$wb" show --name-only --format= HEAD)" "b.txt" "pane B's commit holds only its own file"
assert_eq "$(g "$wa" status --porcelain)" "" "pane A's index is clean after B committed"
assert_eq "$(g "$R" status --porcelain)" "" "the main checkout's status is still clean"

echo "=== five spawns at once in one repository (M6)"
for i in 1 2 3 4 5; do
  ( cd "$R" && "$ROOST" spawn --worktree par >"$work/par.$i" 2>"$work/par.$i.err"; echo $? >"$work/par.$i.rc" ) &
done
wait
fails=0; paths=""
for i in 1 2 3 4 5; do
  [ "$(cat "$work/par.$i.rc")" = 0 ] || { fails=$((fails + 1)); cat "$work/par.$i.err"; }
  pp="$(cut -d' ' -f2- "$work/par.$i")"; paths="$paths$pp"$'\n'
  [ "$(g "$pp" rev-parse HEAD 2>/dev/null)" = "$new_remote" ] || fails=$((fails + 1))
done
assert_eq "$fails" 0 "five parallel spawns all exit 0 and all start at the fetched commit"
assert_eq "$(printf '%s' "$paths" | sort -u | grep -c .)" 5 "five distinct worktrees"
assert_eq "$(g "$R" for-each-ref --format='%(refname)' refs/roost/)" "" "no private ref is left behind"

echo "=== spawn --json, the pane options, the kept record, status --json (§4.6, §4.7)"
export ROOST_RECORD_DIR="$work/rec"
# jget JSON EXPR — one value of a JSON document, printed the way python3's
# json module prints it: a string bare, null as None, a list as a list.
jget() { python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(eval(sys.argv[2], {"d": d}))' "$1" "$2" 2>&1; }
mkremote fresh
printf '.env\n' >> "$work/fresh/.git/info/exclude"; echo K=v > "$work/fresh/.env"
g "$work/fresh" config roost.worktreeCopy .env
rr "$work/fresh" spawn --worktree --json js
assert_eq "$rc" 0 "spawn --worktree --json exits 0"
doc="$out"
assert_eq "$(printf '%s' "$doc" | grep -c .)" 1 "one document, one line"
assert_eq "$(jget "$doc" 'd["schema"], d["command"]')" "(1, 'spawn')" "schema 1, command spawn"
jpane="$(jget "$doc" 'd["pane"]')"; jpath="$(jget "$doc" 'd["worktree"]')"
case "$jpane" in %[0-9]*) ok=0 ;; *) ok=1 ;; esac
assert_true "$ok" "pane is a %N [$jpane]"
assert_eq "$(jget "$doc" 'd["roost_id"]')" "$(T show-options -pqv -t "$jpane" @roost-id)" "roost_id is the pane's stable ID"
assert_eq "$(jget "$doc" 'd["name"]')" "${jpath##*/}" "name is the settled name"
assert_eq "$(jget "$doc" 'd["branch"]')" "roost/${jpath##*/}" "branch"
assert_eq "$(jget "$doc" 'd["base"]')" "origin/main" "base says what it was asked as"
assert_eq "$(jget "$doc" 'd["base_commit"]')" "$(g "$work/fresh.git" rev-parse main)" "base_commit is the full fetched commit"
assert_eq "$(jget "$doc" 'd["excluded"]')" "True" "excluded is true on the spawn that added the line"
assert_eq "$(jget "$doc" 'd["copied"]')" "['.env']" "copied lists what was copied"
assert_eq "$(T show-options -pqv -t "$jpane" @roost-worktree)" "$jpath" "@roost-worktree on the pane"
assert_eq "$(T show-options -pqv -t "$jpane" @roost-worktree-branch)" "roost/${jpath##*/}" "@roost-worktree-branch on the pane"
assert_eq "$(T show-options -pqv -t "$jpane" @roost-worktree-base)" "$(jget "$doc" 'd["base_commit"]')" "@roost-worktree-base on the pane"
rdir="$work/rec/$(T display-message -p -t "$jpane" '#{start_time}-#{pid}')/${jpane#%}"
assert_eq "$(cat "$rdir/worktree" 2>/dev/null)" "$jpath" "the kept record has worktree"
assert_eq "$(cat "$rdir/branch" 2>/dev/null)" "roost/${jpath##*/}" "the kept record has branch"
assert_eq "$(cat "$rdir/base" 2>/dev/null)" "$(jget "$doc" 'd["base_commit"]')" "the kept record has base"
rr "$work/fresh" spawn --worktree --json js2
assert_eq "$(jget "$out" 'd["excluded"]')" "False" "excluded is false once the line is there"
g "$work/fresh" config --unset roost.worktreeCopy
rr "$work/fresh" spawn --worktree --json js3
assert_eq "$(jget "$out" 'd["copied"]')" "[]" "copied is an empty list when nothing is configured"
rr "$work/plain" spawn --json plainjs sleep 600
assert_eq "$rc" 0 "spawn --json without --worktree exits 0"
assert_eq "$(jget "$out" '[d[k] for k in ("worktree","branch","base","base_commit","excluded","copied")]')" \
  "[None, None, None, None, None, None]" "without --worktree the six worktree keys are null"
assert_eq "$(jget "$out" 'd["name"]')" "plainjs" "and name is NAME, no suffix"
plainjs="$(jget "$out" 'd["pane"]')"
st="$("$ROOST" status --json)"
assert_eq "$(jget "$st" '[(p["worktree"], p["branch"]) for p in d["panes"] if p["id"] == "'"$jpane"'"][0]')" \
  "('$jpath', 'roost/${jpath##*/}')" "status --json has worktree and branch for a worktree pane"
assert_eq "$(jget "$st" '[(p["worktree"], p["branch"]) for p in d["panes"] if p["id"] == "'"$plainjs"'"][0]')" \
  "(None, None)" "and null for a plain pane"
export ROOST_RECORD_DIR=""

echo "=== roost worktree list (§4.8)"
mkremote lr
L="$work/lr"
rr "$L" spawn --worktree --exact listed
lpane="${out%% *}"; lpath="${out#* }"
g "$L" worktree add -q --no-track -b by-hand "$L/.claude/worktrees/byhand" main
g "$L" worktree add -q --no-track -b beside "$work/beside" main
rr "$work" worktree list --cwd "$L"
assert_eq "$rc" 0 "worktree list exits 0"
assert_contains "$out" "$lpane	roost/listed	$(g "$L" config --get branch.roost/listed.roostBase | cut -c1-12)	$lpath" \
  "a roost worktree lists its pane, branch, base and path"
assert_contains "$out" "-	by-hand	-	$L/.claude/worktrees/byhand" "a worktree roost did not make lists with no base and no pane"
case "$out" in *"$work/beside"*) ok=1 ;; *) ok=0 ;; esac
assert_true "$ok" "a worktree outside .claude/worktrees is not listed"
rr "$L" worktree list --json
assert_eq "$(jget "$out" 'd["command"], d["repository"]')" "('worktree-list', '$L')" "worktree list --json: command and repository"
assert_eq "$(jget "$out" '[(w["path"], w["branch"], w["pane"]) for w in d["worktrees"]]')" \
  "[('$L/.claude/worktrees/byhand', 'by-hand', None), ('$lpath', 'roost/listed', '$lpane')]" "and one entry per worktree"
assert_eq "$(jget "$out" '[w["base"] for w in d["worktrees"]][0]')" "None" "base is null for one roost did not make"
rr "$work/plain" worktree list
assert_eq "$rc" 20 "worktree list outside a repository exits 20"

echo "=== roost worktree remove: the refusals (§4.8)"
rr "$work" worktree remove "$work/beside"
assert_eq "$rc" 2 "a worktree outside .claude/worktrees exits 2"
[ -d "$work/beside" ]; assert_true $? "and is not removed"
rr "$work" worktree remove "$L"
assert_eq "$rc" 2 "the main checkout itself exits 2"
rr "$work" worktree remove "$L/.claude/worktrees/nothing-here"
assert_eq "$rc" 2 "a path that does not exist exits 2"
mkdir -p "$L/.claude/worktrees/stray"
rr "$work" worktree remove "$L/.claude/worktrees/stray"
assert_eq "$rc" 2 "a folder git does not list exits 2"
rr "$work" worktree remove "$lpath"
assert_eq "$rc" 26 "a worktree a live pane is in exits 26"
assert_contains "$err" "$lpane" "and names the pane"
assert_contains "$err" "roost close" "and says to close it first"
[ -d "$lpath" ]; assert_true $? "the worktree is still there"
require_pane "$lpane" "the listed pane"
T kill-pane -t "$lpane"
echo new > "$lpath/untracked.txt"
rr "$work" worktree remove "$lpath"
assert_eq "$rc" 27 "an untracked file exits 27"
assert_contains "$err" "untracked" "git's own line is passed through"
[ -f "$lpath/untracked.txt" ]; assert_true $? "nothing was removed"
rm "$lpath/untracked.txt"; echo changed >> "$lpath/README"
rr "$work" worktree remove "$lpath"
assert_eq "$rc" 27 "a modified tracked file exits 27"
g "$lpath" checkout -q -- README

echo "=== roost worktree remove: success keeps the branch and counts ignored files"
printf 'out/\n*.log\n' >> "$L/.git/info/exclude"
mkdir -p "$lpath/out"; echo x > "$lpath/out/a"; echo y > "$lpath/out/b"; echo z > "$lpath/run.log"
echo work > "$lpath/w.txt"; g "$lpath" add w.txt; g "$lpath" commit -qm unpushed
tip="$(g "$lpath" rev-parse HEAD)"
rr "$work" worktree remove "$lpath"
assert_eq "$rc" 0 "a clean worktree with an unpushed commit is removed"
assert_eq "$out" "$lpath" "stdout is the path removed"
[ ! -e "$lpath" ]; assert_true $? "the folder is gone"
assert_eq "$(g "$L" rev-parse roost/listed)" "$tip" "the branch is kept, with its commit"
assert_contains "$err" "2 ignored path(s)" "the ignored paths that went with it are counted (out/ is one)"
assert_contains "$err" "branch -d 'roost/listed'" "the next step for a person is printed"
assert_eq "$(g "$L" config --get branch.roost/listed.roostBase)" "$(g "$work/lr.git" rev-parse main)" "the base in git config is kept with the branch"

echo "=== roost worktree remove never loses work git does not report (fix rounds 1 and 2)"
# Under a UTF-8 locale from here on: bash 3.2 in a UTF-8 locale reads a
# bracket range like [a-z] by collation, so it matches capitals too (fix
# round 2, found by review). The first locale of these that this machine has.
utf8=""
for u in en_US.UTF-8 C.UTF-8 C.utf8 en_US.utf8; do
  if locale -a 2>/dev/null | grep -qx "$u"; then utf8="$u"; break; fi
done
[ -n "$utf8" ] || { printf '  FAIL: no UTF-8 locale on this machine to run the removal cases under\n'; exit 1; }
echo "    (locale: $utf8)"
export LANG="$utf8" LC_ALL="$utf8"
# wtadd NAME [git worktree add flags...] — a worktree under .claude/worktrees
# made by git itself, so no pane is in it.
wtadd() { local n="$1"; shift; g "$L" worktree add -q "$@" "$L/.claude/worktrees/$n" "${WTBASE:-main}"; }
# (a) status.showUntrackedFiles=no hides a new file from git's own check.
g "$L" config status.showUntrackedFiles no
wtadd ua -b roost/ua --no-track; echo new > "$L/.claude/worktrees/ua/new.txt"
rr "$work" worktree remove "$L/.claude/worktrees/ua"
assert_eq "$rc" 27 "an untracked file under status.showUntrackedFiles=no exits 27"
[ -f "$L/.claude/worktrees/ua/new.txt" ]; assert_true $? "and the file is still there"
wtadd ub -b roost/ub --no-track
rr "$work" worktree remove "$L/.claude/worktrees/ub"
assert_eq "$rc" 0 "control: the same config with no new file is removed"
g "$L" config --unset status.showUntrackedFiles
# (b) an edit hidden by --assume-unchanged or --skip-worktree.
wtadd au -b roost/au --no-track
g "$L/.claude/worktrees/au" update-index --assume-unchanged README; echo edit >> "$L/.claude/worktrees/au/README"
rr "$work" worktree remove "$L/.claude/worktrees/au"
assert_eq "$rc" 27 "an edited --assume-unchanged file exits 27"
assert_contains "$err" "README" "and names the file"
assert_eq "$(tail -n 1 "$L/.claude/worktrees/au/README" 2>/dev/null)" "edit" "and the edit is still there"
wtadd sw -b roost/sw --no-track
g "$L/.claude/worktrees/sw" update-index --skip-worktree README; echo edit >> "$L/.claude/worktrees/sw/README"
rr "$work" worktree remove "$L/.claude/worktrees/sw"
assert_eq "$rc" 27 "an edited --skip-worktree file exits 27"
# Round 2: any --assume-unchanged entry refuses, edited or not (git does not
# look at it, so roost cannot tell an edit from none without hashing every
# file), and the line says how to clear the flag.
wtadd au2 -b roost/au2 --no-track
g "$L/.claude/worktrees/au2" update-index --assume-unchanged README
rr "$work" worktree remove "$L/.claude/worktrees/au2"
assert_eq "$rc" 27 "an UNCHANGED --assume-unchanged file also refuses"
assert_contains "$err" "update-index --no-assume-unchanged" "and the line says how to clear the flag"
wtadd au3 -b roost/au3 --no-track
g "$L/.claude/worktrees/au3" update-index --assume-unchanged README; rm "$L/.claude/worktrees/au3/README"
rr "$work" worktree remove "$L/.claude/worktrees/au3"
assert_eq "$rc" 27 "a DELETED --assume-unchanged file refuses"
wtadd sw2 -b roost/sw2 --no-track
g "$L/.claude/worktrees/sw2" update-index --skip-worktree README
rr "$work" worktree remove "$L/.claude/worktrees/sw2"
assert_eq "$rc" 27 "a --skip-worktree file present on disk refuses, edited or not"
wtadd sw3 -b roost/sw3 --no-track
g "$L/.claude/worktrees/sw3" update-index --skip-worktree README; rm "$L/.claude/worktrees/sw3/README"
rr "$work" worktree remove "$L/.claude/worktrees/sw3"
assert_eq "$rc" 0 "a --skip-worktree file absent from disk (a sparse checkout) does not block"
# (c) a worktree inside the worktree: roost's own exclude line hides it.
wtadd nest -b roost/nest --no-track
g "$L/.claude/worktrees/nest" worktree add -q --no-track -b inner "$L/.claude/worktrees/nest/.claude/worktrees/inner" main
echo work > "$L/.claude/worktrees/nest/.claude/worktrees/inner/w.txt"
rr "$work" worktree remove "$L/.claude/worktrees/nest"
assert_eq "$rc" 27 "a worktree with another worktree inside it exits 27"
assert_contains "$err" "nest/.claude/worktrees/inner" "and names the inner worktree"
[ -f "$L/.claude/worktrees/nest/.claude/worktrees/inner/w.txt" ]; assert_true $? "and the inner worktree's work is still there"
rm "$L/.claude/worktrees/nest/.claude/worktrees/inner/w.txt"
g "$L" worktree remove "$L/.claude/worktrees/nest/.claude/worktrees/inner"
rr "$work" worktree remove "$L/.claude/worktrees/nest"
assert_eq "$rc" 0 "control: once the inner worktree is gone the outer one is removed"
# (d) a commit on a detached HEAD that no branch or tag holds.
wtadd det --detach; g "$L/.claude/worktrees/det" commit -q --allow-empty -m lost
lost="$(g "$L/.claude/worktrees/det" rev-parse HEAD)"
rr "$work" worktree remove "$L/.claude/worktrees/det"
assert_eq "$rc" 27 "a detached HEAD on no branch or tag exits 27"
assert_contains "$err" "$lost" "and prints the commit"
assert_contains "$err" "git -C '$L' branch NAME $lost" "and the line that keeps it"
[ -d "$L/.claude/worktrees/det" ]; assert_true $? "and the worktree is still there"
wtadd det2 --detach
rr "$work" worktree remove "$L/.claude/worktrees/det2"
assert_eq "$rc" 0 "control: a detached HEAD that a branch holds is removed"

echo "=== roost worktree remove: a clean worktree is not refused for what its files are (fix round 2)"
git init -q -b main "$work/sy"
echo r > "$work/sy/README"; ln -s README "$work/sy/link"
g "$work/sy" add README link; g "$work/sy" commit -qm one
g "$work/sy" -c protocol.file.allow=always submodule --quiet add "$work/repo.git" sub
g "$work/sy" commit -qm sub
g "$work/sy" worktree add -q --no-track -b roost/clean "$work/sy/.claude/worktrees/clean" main
[ -L "$work/sy/.claude/worktrees/clean/link" ] && [ -d "$work/sy/.claude/worktrees/clean/sub" ]
assert_true $? "control: the worktree has a tracked symlink and a submodule that is not checked out"
rr "$work" worktree remove "$work/sy/.claude/worktrees/clean"
assert_eq "$rc" 0 "a clean worktree with a tracked symlink and a submodule is removed"
git init -q -b main "$work/big"
i=0; while [ "$i" -lt 2000 ]; do printf '%s\n' "$i" > "$work/big/f$i"; i=$((i + 1)); done
g "$work/big" add -A; g "$work/big" commit -qm big
g "$work/big" worktree add -q --no-track -b roost/big "$work/big/.claude/worktrees/big" main
t0="$(date +%s)"
rr "$work" worktree remove "$work/big/.claude/worktrees/big"
t1="$(date +%s)"
assert_eq "$rc" 0 "a worktree of 2000 tracked files is removed"
[ "$((t1 - t0))" -le 10 ]; assert_true $? "within 10 s (took $((t1 - t0)) s)"

echo "=== roost worktree remove: nothing under <worktree>/.claude/worktrees is deleted (fix round 2)"
wtadd host -b roost/host --no-track
mkdir -p "$L/.claude/worktrees/host/.claude/worktrees"
git clone -q "$work/repo.git" "$L/.claude/worktrees/host/.claude/worktrees/other"
echo mine > "$L/.claude/worktrees/host/.claude/worktrees/other/untracked.txt"
rr "$work" worktree remove "$L/.claude/worktrees/host"
assert_eq "$rc" 27 "another repository's checkout under .claude/worktrees refuses"
assert_contains "$err" "other" "and names what is there"
[ -f "$L/.claude/worktrees/host/.claude/worktrees/other/untracked.txt" ]; assert_true $? "and its untracked file is still there"
rm -rf "$L/.claude/worktrees/host/.claude/worktrees/other"
wtadd pipe -b roost/pipe --no-track
g "$L/.claude/worktrees/pipe" worktree add -q --no-track -b 'in|ner' "$L/.claude/worktrees/pipe/.claude/worktrees/in|ner" main
rr "$work" worktree remove "$L/.claude/worktrees/pipe"
assert_eq "$rc" 27 "a same-repository worktree whose name holds '|' refuses"
[ -d "$L/.claude/worktrees/pipe/.claude/worktrees/in|ner" ]; assert_true $? "and it is still there"
rr "$work" worktree remove "$L/.claude/worktrees/host"
assert_eq "$rc" 0 "an EMPTY .claude/worktrees folder does not block"

echo "=== roost worktree remove: a nested worktree in any ignored folder is not deleted (fix round 3)"
# The .claude/worktrees rule alone did not cover these: a worktree an agent
# made in another ignored folder was deleted with the outer one, rc 0.
printf '/.worktrees/\nscratch/\n' >> "$L/.git/info/exclude"
for spot in .worktrees/inner scratch/inner 'scratch/in|ner'; do
  wtadd nw -b roost/nw --no-track
  g "$L/.claude/worktrees/nw" worktree add -q --no-track -b "nested-${spot##*/}" "$L/.claude/worktrees/nw/$spot" main
  echo mine > "$L/.claude/worktrees/nw/$spot/untracked.txt"
  [ -z "$(g "$L/.claude/worktrees/nw" status --porcelain)" ]
  assert_true $? "control: git status in the outer worktree does not show $spot"
  rr "$work" worktree remove "$L/.claude/worktrees/nw"
  assert_eq "$rc" 27 "a nested worktree at $spot refuses"
  assert_contains "$err" "nw/$spot" "and names it"
  [ -f "$L/.claude/worktrees/nw/$spot/untracked.txt" ]; assert_true $? "and its untracked file is kept ($spot)"
  rm "$L/.claude/worktrees/nw/$spot/untracked.txt"
  g "$L" worktree remove "$L/.claude/worktrees/nw/$spot"
  g "$L" branch -qD "nested-${spot##*/}"
  rr "$work" worktree remove "$L/.claude/worktrees/nw"
  assert_eq "$rc" 0 "control: once $spot is gone the outer worktree is removed"
  g "$L" branch -qD roost/nw
done

echo "=== roost worktree remove TGT: a live pane refuses, a gone pane's record names it"
export ROOST_RECORD_DIR="$work/rec"
rr "$L" spawn --worktree --exact bytgt
tpane="${out%% *}"; tpath="${out#* }"
rr "$work" worktree remove "$tpane"
assert_eq "$rc" 26 "remove of a live pane's own worktree by its target exits 26"
require_pane "$tpane" "the bytgt pane"
T kill-pane -t "$tpane"
rr "$work" worktree remove --json "$tpane"
assert_eq "$rc" 0 "remove of a GONE pane's worktree, found through its kept record, exits 0"
assert_eq "$(jget "$out" '(d["command"], d["worktree"], d["branch"], d["ignored_removed"])')" \
  "('worktree-remove', '$tpath', 'roost/bytgt', 0)" "worktree remove --json: one document"
[ ! -e "$tpath" ]; assert_true $? "the folder is gone"
rr "$work" worktree remove "%9999"
assert_eq "$rc" 2 "a target with no worktree exits 2"
export ROOST_RECORD_DIR=""
rr "$work" worktree frobnicate
assert_eq "$rc" 2 "an unknown worktree verb exits 2"
echo "=== without a roost flag, spawn is unchanged: stdout, stderr, exit, and tmux's argument list"
# A tmux on PATH in front of the real one logs every argument list it is
# handed. The expected values below are what main's bin/roost prints for the
# same input; the report for #40 runs this block against main as the control.
real_tmux="$(command -v tmux)"
mkdir -p "$work/shim"
cat > "$work/shim/tmux" <<EOF
#!/bin/sh
for a in "\$@"; do printf '[%s]' "\$a"; done >> "$work/tmux.log"
printf '\n' >> "$work/tmux.log"
exec "$real_tmux" "\$@"
EOF
chmod +x "$work/shim/tmux"
: > "$work/tmux.log"
rc=0; out="$(cd "$work/plain" && PATH="$work/shim:$PATH" "$ROOST" spawn plainwin sleep 600 2>"$work/err")" || rc=$?
assert_eq "$rc" 0 "plain spawn exits 0"
case "$out" in %[0-9]*) ok=0 ;; *) ok=1 ;; esac
assert_true "$ok" "plain spawn prints only the pane id [$out]"
assert_eq "$(cat "$work/err")" "" "plain spawn prints nothing on stderr"
assert_eq "$(grep '\[new-window\]' "$work/tmux.log")" "[-S][$s][new-window][-d][-P][-F][#{pane_id}][-t][=main:][-n][plainwin][-c][$work/plain][sleep][600]" \
  "plain spawn hands tmux the same new-window argument list"
rc=0; out="$("$ROOST" spawn 2>"$work/err")" || rc=$?
assert_eq "$rc:$out:$(cat "$work/err")" "1::usage: roost spawn NAME [CMD...]" "spawn with no NAME: same exit and usage line"
rc=0; out="$("$ROOST" spawn "$(printf 'a\tb')" 2>"$work/err")" || rc=$?
assert_eq "$rc:$out:$(cat "$work/err")" "2::roost spawn: NAME may not contain a tab or newline" "a NAME with a tab: same exit and line"
rc=0; out="$(cd "$work/plain" && "$ROOST" spawn -dash sleep 600 2>"$work/err")" || rc=$?
assert_eq "$rc" 0 "a NAME that begins with a dash is still a NAME"
assert_eq "$(T display-message -p -t "$out" '#{window_name}')" "-dash" "and names the window"
