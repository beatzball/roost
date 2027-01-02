#!/usr/bin/env bash
# tests/test-fanout.sh — `roost fanout` (#288). The oracle of
# docs/airig/specs/2026-12-01-worktree-spawn-and-fanout-design.md §1, Part 2:
# plain-shell workers added with --no-prompt that run `roost fanout done`,
# workers whose panes are killed (`gone` only after the 15 s grace), a worker
# folder left with `claimed` and no `started`, a second waiter after the
# first is killed (the barrier survives a coordinator restart), the done
# marker written atomically, `forget`, and `list --by` / `--open`. Each has a
# control: the same setup with the one thing under test left out.
#
# Everything runs in this run's own temp directory: every home a harness or
# roost reads is redirected there, the server is a throwaway one on its own
# -S socket, and a temp repository with a bare "remote" (a local path, not
# the network) stands in for a project. The "harnesses" are scripts on PATH
# that write the arguments they were started with and sleep. No test needs a
# login or the network, and none touches the roost repository itself.
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOST="$HERE/bin/roost"

work="$(mktemp -d /tmp/amx.XXXX)"
work="$(cd -P "$work" && pwd)"      # physical: git and tmux print physical paths
s="$work/s"
# Every variable that could point a roost call at a LIVE server, or at the
# checkout a live server runs from, is cleared BEFORE the throwaway server
# starts: its panes inherit this environment, and a pane whose roost found the
# live server would type into real work. Then the temp socket is exported, so
# every roost call -- this file's and every worker pane's -- names it.
unset ROOST_SOCKET ROOST_HOME ROOST_TMUX ROOST_WIRING_DIR TMUX TMUX_PANE ROOST_SELF_SOCK
export HOME="$work/home" XDG_CONFIG_HOME="$work/home/config" XDG_STATE_HOME="$work/home/state" \
       XDG_DATA_HOME="$work/home/data" CODEX_HOME="$work/home/codex" COPILOT_HOME="$work/home/copilot" \
       CLAUDE_CONFIG_DIR="$work/home/claude" CLAUDE_SETTINGS="$work/home/claude/settings.json" \
       PI_CODING_AGENT_DIR="$work/home/pi" OPENCODE_CONFIG_DIR="$work/home/opencode"
unset ZDOTDIR
mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
# The fan-outs and the kept replies of this run, here and nowhere else.
# tests/lib.sh turns both off for the suite; this file turns them on.
export ROOST_FANOUT_DIR="$work/fanouts" ROOST_RECORD_DIR="$work/records" ROOST_EVENTS="$work/events"
# The trust watcher (§4.10) has its own test; here it would only add a
# background poller to every worker.
export ROOST_TRUST_LOOK=0
# Stand-ins for the three harnesses with a measured first-prompt form: each
# writes its argument list, one per line, and sleeps, so a test reads exactly
# what `fanout add` handed it.
mkdir -p "$work/bin"
for h in claude codex opencode; do
  cat > "$work/bin/$h" <<'SH'
#!/bin/sh
out="$FAKE_ARGV_DIR/${0##*/}"
: > "$out.tmp"
for a in "$@"; do printf '%s\n' "$a" >> "$out.tmp"; done
mv "$out.tmp" "$out"
exec sleep 600
SH
  chmod +x "$work/bin/$h"
done
export FAKE_ARGV_DIR="$work/argv"
mkdir -p "$FAKE_ARGV_DIR"
export PATH="$work/bin:$PATH"
export ROOST_SOCKET="$s"
trap 'tmux -S "$s" kill-server 2>/dev/null; rm -rf "$work"' EXIT

cd "$work"
tmux -S "$s" -f /dev/null new-session -d -s main -x 200 -y 50 -c "$work" 'ENV= exec /bin/sh'
tmux -S "$s" set-option -g default-shell /bin/sh
T() { tmux -S "$s" "$@"; }

# wait_until SECS CMD... — until CMD succeeds, bounded by the clock (bash's
# SECONDS), never by loop turns (#231, #318). Exit 1 when the time ran out.
wait_until() { local end=$((SECONDS + $1)); shift; while ! "$@"; do [ "$SECONDS" -lt "$end" ] || return 1; sleep 0.1; done; }
file_has() { [ -s "$1" ]; }

# rr ARGS... — run roost from $work; sets out, err, rc.
rr() {
  rc=0
  out="$("$ROOST" "$@" 2>"$work/err")" || rc=$?
  err="$(cat "$work/err")"
}

printf 'task: say ok\n' > "$work/task.md"
# A worker that marks itself done and then stays: the pane is a plain shell
# command, not an agent, and it runs the exact line a first prompt asks for.
done_cmd() { printf '"%s" fanout done %s %s; exec sleep 600' "$ROOST" "$1" "$2"; }

echo "=== the rig: a worker pane sees only this run's server and homes"
rr fanout new
f0="$out"
rr fanout add --no-prompt "$f0" envcheck "$work/task.md" sh -c "env > '$work/pane-env'; exec sleep 600"
assert_eq "$rc" 0 "add a worker that writes its environment"
wait_until 10 file_has "$work/pane-env"
pe="$(cat "$work/pane-env" 2>/dev/null)"
assert_contains "$pe" "ROOST_SOCKET=$s" "the pane's ROOST_SOCKET is this run's socket"
assert_contains "$pe" "TMUX=$s," "the pane's TMUX is this run's server"
assert_contains "$pe" "HOME=$work/home" "the pane's HOME is this run's"
assert_contains "$pe" "XDG_STATE_HOME=$work/home/state" "the pane's XDG_STATE_HOME is this run's"
assert_contains "$pe" "ROOST_FANOUT_DIR=$work/fanouts" "the pane's ROOST_FANOUT_DIR is this run's"
rr fanout forget "$f0"

echo "=== off: ROOST_FANOUT_DIR=\"\" refuses every verb with 2"
rc=0; ROOST_FANOUT_DIR="" "$ROOST" fanout new >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 2 "fanout new with fan-outs off exits 2"
rc=0; ROOST_FANOUT_DIR="" "$ROOST" fanout list >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 2 "fanout list with fan-outs off exits 2"
rr fanout new
assert_eq "$rc" 0 "control: with a directory, fanout new exits 0"
case "$out" in f-[0-9a-z][0-9a-z][0-9a-z]-[0-9a-z][0-9a-z][0-9a-z]) ok=0 ;; *) ok=1 ;; esac
assert_true "$ok" "it prints an ID f-xxx-xxx [$out]"
rr fanout forget "$out"
rr fanout frobnicate
assert_eq "$rc" 2 "an unknown fanout verb exits 2"

echo "=== new: the manifest"
rr fanout new --name login-fix
f1="$out"
key="path-$(printf '%s' "$s" | cksum | cut -d' ' -f1)"
D="$work/fanouts/$key/$f1"
assert_eq "$(cat "$D/schema")" 1 "the folder is under <root>/<server key>/<id> with schema 1"
assert_eq "$(cat "$D/name")" login-fix "name is the --name LABEL"
assert_eq "$(cat "$D/dir")" "$work" "dir is the caller's PWD"
assert_eq "$(cat "$D/by")" human "by is human for a caller outside any pane"
[ -d "$D/workers" ]; assert_true $? "workers/ exists"
[ ! -e "$D/worktree" ] && [ ! -e "$D/base" ]; assert_true $? "no worktree or base without --worktree"
rr fanout new --from coord-a --cwd "$work/home"
assert_eq "$(cat "$work/fanouts/$key/$out/by")" coord-a "by is --from LABEL"
assert_eq "$(cat "$work/fanouts/$key/$out/dir")" "$work/home" "dir is --cwd DIR"
rr fanout forget "$out"
rr fanout new --name "two words"
assert_eq "$rc" 2 "a --name with a space exits 2"
rr fanout new --base main
assert_eq "$rc" 2 "--base without --worktree exits 2"

echo "=== add: plain-shell workers that run \`roost fanout done\`, and the barrier"
rr fanout add --no-prompt "$f1" w1 "$work/task.md" sh -c "$(done_cmd "$f1" w1)"
assert_eq "$rc" 0 "add w1 exits 0"
p1="$out"
case "$p1" in %[0-9]*) ok=0 ;; *) ok=1 ;; esac
assert_true "$ok" "add prints the worker's pane [$p1]"
W1="$D/workers/w1"
assert_eq "$(cat "$W1/task.md")" "task: say ok" "task.md is a copy of TASKFILE"
assert_eq "$(cat "$W1/harness")" none "harness is none with --no-prompt"
assert_eq "$(cat "$W1/tmux_pane")" "$p1" "tmux_pane is the pane add printed"
assert_eq "$(cat "$W1/roost_id")" "$(T show-options -pqv -t "$p1" @roost-id 2>/dev/null || cat "$W1/roost_id")" "roost_id is the pane's stable ID"
[ -s "$W1/claimed" ] && [ -s "$W1/started" ]; assert_true $? "claimed and started are written"
assert_eq "$(T display-message -p -t "$p1" '#{window_name}' 2>/dev/null)" w1 "the window is WORKER, without --worktree"
rr fanout add --no-prompt "$f1" w2 "$work/task.md" sh -c "$(done_cmd "$f1" w2)"
assert_eq "$rc" 0 "add w2 exits 0"
rr fanout wait "$f1" 30
assert_eq "$rc" 0 "wait exits 0 once every worker ran \`fanout done\`"
assert_prefix "$(cat "$W1/done")" "$(cut -c1-3 "$W1/started")" "w1's done marker holds an epoch"
case "$(cat "$W1/done")" in *" p-"???-???-?) ok=0 ;; *) ok=1 ;; esac
assert_true "$ok" "the marker's by is the worker pane's stable ID [$(cat "$W1/done")]"
[ -f "$D/sealed" ]; assert_true $? "the first wait sealed the fan-out"
[ -f "$D/finished" ]; assert_true $? "and wrote finished"

echo "=== add refusals: 3, 4, 5, 8, 2 -- each with a control"
rr fanout add --no-prompt "$f1" w3 "$work/task.md" sleep 600
assert_eq "$rc" 4 "add to a sealed fan-out exits 4"
[ ! -e "$D/workers/w3" ]; assert_true $? "and claims nothing"
rr fanout new
f2="$out"; D2="$work/fanouts/$key/$f2"
rr fanout add --no-prompt "$f2" w3 "$work/task.md" sleep 600
assert_eq "$rc" 0 "control: the same add to an unsealed fan-out exits 0"
rr fanout add --no-prompt "f-zzz-zzz" w1 "$work/task.md" sleep 600
assert_eq "$rc" 3 "add to no such fan-out exits 3"
rr fanout add --no-prompt "$f2" w3 "$work/task.md" sleep 600
assert_eq "$rc" 5 "a second worker named w3 exits 5"
rr fanout add "$f2" w4 "$work/task.md" sleep 600
assert_eq "$rc" 8 "a command with no measured first-prompt form exits 8 without --no-prompt"
[ ! -e "$D2/workers/w4" ]; assert_true $? "and claims nothing"
rr fanout add "$f2" w4 "$work/task.md" env X=1 claude
assert_eq "$rc" 8 "a wrapper (env X=1 claude) is not matched to claude"
rr fanout add --no-prompt "$f2" w4 "$work/nowhere.md" sleep 600
assert_eq "$rc" 2 "a TASKFILE that is not a file exits 2"
rr fanout add --no-prompt "$f2" "a/b" "$work/task.md" sleep 600
assert_eq "$rc" 2 "a WORKER with a / exits 2"
rr fanout add --no-prompt "$f2" .hid "$work/task.md" sleep 600
assert_eq "$rc" 2 "a WORKER beginning with a dot exits 2"
# F2: the name goes into the done line of the first prompt as one shell word,
# so only [A-Za-z0-9._-] is taken, not first `.` or `-`.
rr fanout new
fnm="$out"
for bad in 'api review' "it's" 'x$HOME' 'a;b' 'a`b`' 'a"b' '-x'; do
  rr fanout add --no-prompt "$fnm" "$bad" "$work/task.md" sleep 600
  assert_eq "$rc" 2 "a WORKER named [$bad] exits 2"
  [ ! -e "$work/fanouts/$key/$fnm/workers/$bad" ]; assert_true $? "and leaves no folder for [$bad]"
done
for good in api-v2 web.1 w_2 W9; do
  rr fanout add --no-prompt "$fnm" "$good" "$work/task.md" sleep 600
  assert_eq "$rc" 0 "control: a WORKER named [$good] is taken"
done
rr fanout add "$fnm" 'api review' "$work/task.md" sleep 600
assert_contains "$err" "A-Z" "the refusal states the rule"

echo "=== done: link(2), the first writer wins; 3 and 6"
rr fanout done "$f2" nobody
assert_eq "$rc" 3 "done for no such worker exits 3"
rr fanout done "f-zzz-zzz" w3
assert_eq "$rc" 3 "done for no such fan-out exits 3"
# Twenty writers at once on one worker: exactly one wins, the marker is one
# whole line, and nothing half-written is left behind.
W3="$D2/workers/w3"
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  ( r=0; "$ROOST" fanout done --note "from $i" "$f2" w3 2>/dev/null || r=$?; echo "$r" > "$work/race.$i" ) &
done
wait
wins=0; sixes=0
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  case "$(cat "$work/race.$i")" in 0) wins=$((wins + 1)) ;; 6) sixes=$((sixes + 1)) ;; esac
done
assert_eq "$wins:$sixes" "1:19" "20 racing done: one exits 0, nineteen exit 6"
assert_eq "$(wc -l < "$W3/done" | tr -d ' ')" 1 "the done marker is one line"
case "$(cat "$W3/done")" in [0-9]*' human') ok=0 ;; *) ok=1 ;; esac
assert_true "$ok" "it reads '<epoch> <by>' [$(cat "$W3/done")]"
assert_eq "$(ls -A "$W3" | grep -c '^\.tmp\.' || true)" 0 "no .tmp.* file is left"
note_n="$(sed -n 's/^from \([0-9]*\)$/\1/p' "$W3/note")"
[ -n "$note_n" ]; assert_true $? "the note is the winner's [$(cat "$W3/note")]"
before="$(cat "$W3/done")"
rr fanout done "$f2" w3
assert_eq "$rc" 6 "a done after done exits 6"
assert_contains "$err" "already done" "and says already done"
assert_eq "$(cat "$W3/done")" "$before" "and changes nothing"
printf 'line one\nline two\n' | "$ROOST" fanout done --note - "$f2" w4 >/dev/null 2>&1
assert_eq "$?" 3 "control: done for a worker that was never added (w4) is 3, not 0"

echo "=== gone: never before the grace; then pane closed, never started"
rr fanout new --name gone-case
f3="$out"; D3="$work/fanouts/$key/$f3"
rr fanout add --no-prompt "$f3" killed "$work/task.md" sleep 600
pk="$out"
rr fanout add --no-prompt "$f3" alive "$work/task.md" sleep 600
pa="$out"
# A folder `add` died in: `claimed` and no `started`.
mkdir "$D3/workers/stuck"; date +%s > "$D3/workers/stuck/claimed"
T kill-pane -t "$pk"
t_kill="$SECONDS"
rr fanout status "$f3"
assert_contains "$out" "killed" "status lists the killed worker"
[ ! -e "$D3/workers/killed/gone" ] && [ ! -e "$D3/workers/stuck/gone" ]; assert_true $? "inside the grace, neither is gone"
rr fanout status --json "$f3"
assert_contains "$out" '"worker":"stuck","pane":null,"roost_id":null,"harness":null,"state":"unstarted"' "the claimed-only worker is unstarted"
# The barrier: alive is done by hand; killed and stuck must become gone, and
# not before 15 s after each started (or was claimed).
"$ROOST" fanout done "$f3" alive
rc=0; "$ROOST" fanout wait "$f3" 60 2>"$work/err" || rc=$?
t_end="$SECONDS"
assert_eq "$rc" 7 "wait exits 7: every worker done or gone, at least one gone"
assert_contains "$(cat "$D3/workers/killed/gone")" "pane closed" "the killed pane's reason is pane closed"
assert_contains "$(cat "$D3/workers/stuck/gone")" "never started" "the claimed-only folder's reason is never started"
gk="$(cut -d' ' -f1 "$D3/workers/killed/gone")"; sk="$(cat "$D3/workers/killed/started")"
[ $((gk - sk)) -ge 15 ]; assert_true $? "killed was called gone at least 15 s after it started [$((gk - sk)) s]"
gs="$(cut -d' ' -f1 "$D3/workers/stuck/gone")"; cs="$(cat "$D3/workers/stuck/claimed")"
[ $((gs - cs)) -ge 15 ]; assert_true $? "stuck was called gone at least 15 s after it was claimed [$((gs - cs)) s]"
[ $((t_end - t_kill)) -lt 40 ]; assert_true $? "and soon after the grace, not much later [$((t_end - t_kill)) s]"
[ ! -e "$D3/workers/alive/gone" ]; assert_true $? "control: the live worker marked done is not gone"
rr fanout done "$f3" killed
assert_eq "$rc" 6 "done on a gone worker exits 6"
assert_contains "$err" "already gone" "and says already gone"
T kill-pane -t "$pa" 2>/dev/null

echo "=== control: a live, unbadged worker past the grace is not gone"
rr fanout new
f4="$out"; D4="$work/fanouts/$key/$f4"
rr fanout add --no-prompt "$f4" slow "$work/task.md" sleep 600
ps4="$out"
echo 1 > "$D4/workers/slow/started"     # started long ago: the grace is past
rr fanout status "$f4"
[ ! -e "$D4/workers/slow/gone" ]; assert_true $? "a live pane past the grace is not gone"
assert_contains "$out" "unbadged" "it reads unbadged"
T kill-pane -t "$ps4"
rr fanout status "$f4"
assert_contains "$(cat "$D4/workers/slow/gone" 2>/dev/null)" "pane closed" "once its pane closes, status writes gone at once"

echo "=== a second waiter after the first is killed: the barrier survives a restart"
rr fanout new --from coord-b
f5="$out"; D5="$work/fanouts/$key/$f5"
rr fanout add --no-prompt "$f5" r1 "$work/task.md" sleep 600
rr fanout add --no-prompt "$f5" r2 "$work/task.md" sleep 600
"$ROOST" fanout wait "$f5" >/dev/null 2>&1 &
waiter=$!
wait_until 10 [ -f "$D5/sealed" ]
kill "$waiter" 2>/dev/null; wait "$waiter" 2>/dev/null
[ -f "$D5/sealed" ]; assert_true $? "the killed waiter had sealed the fan-out"
rr fanout add --no-prompt "$f5" r3 "$work/task.md" sleep 600
assert_eq "$rc" 4 "so add is refused after it (4)"
rr fanout list --by coord-b --open
assert_contains "$out" "$f5" "the lost id is found again with list --by --open"
"$ROOST" fanout done "$f5" r1
"$ROOST" fanout done "$f5" r2
rr fanout wait --json "$f5" 10
assert_eq "$rc" 0 "a second waiter, started fresh, exits 0"
assert_contains "$out" '"command":"fanout-status"' "--json prints the status document"
assert_contains "$out" '"state":"done","dir":' "with the fan-out done"
assert_contains "$out" '"counts":{"done":2,"gone":0,"other":0}' "and its counts"
rr fanout wait "$f5" 10
assert_eq "$rc" 0 "a third waiter gets the same answer"

echo "=== wait: the timeout, and the zero-worker case"
rr fanout new
f6="$out"
rr fanout add --no-prompt "$f6" t1 "$work/task.md" sleep 600
pt1="$out"
t0="$SECONDS"
rr fanout wait "$f6" 2
assert_eq "$rc" 1 "a wait whose T passes exits 1"
[ $((SECONDS - t0)) -lt 8 ]; assert_true $? "and returns near T"
rr fanout wait "$f6" abc
assert_eq "$rc" 2 "a T that is not a whole number exits 2"
rr fanout new
rr fanout wait "$out" 5
assert_eq "$rc" 0 "a sealed fan-out with no workers is done at once"
assert_contains "$err" "no workers" "and says so"
T kill-pane -t "$pt1" 2>/dev/null

echo "=== idle and blocked: one line the first time a waiter sees each"
rr fanout new
f7="$out"
rr fanout add --no-prompt "$f7" idler "$work/task.md" sleep 600
pi7="$out"
rr fanout add --no-prompt "$f7" blk "$work/task.md" sleep 600
pb7="$out"
T set-option -p -t "$pi7" @agent_state done
T set-option -p -t "$pb7" @agent_state blocked
T set-option -p -t "$pb7" @roost-blocked-on "trust dialog: /x"
rr fanout wait "$f7" 3
assert_contains "$err" "'idler' is idle" "a worker whose turn ended without done is named"
assert_contains "$err" "'blk' is blocked: trust dialog: /x" "a blocked worker is named with what blocks it"
assert_eq "$(printf '%s\n' "$err" | grep -c "'idler' is idle")" 1 "once, not every second"
rr fanout status --json "$f7"
assert_contains "$out" '"state":"blocked","blocked_on":"trust dialog: /x"' "status --json shows blocked_on"
T kill-pane -t "$pi7"; T kill-pane -t "$pb7"

echo "=== read: the note, else the newest kept reply"
rr fanout new
f8="$out"; D8="$work/fanouts/$key/$f8"
rr fanout add --no-prompt "$f8" noted "$work/task.md" sleep 600
pn="$out"
rr fanout add --no-prompt "$f8" replied "$work/task.md" sleep 600
pr="$out"
rr fanout add --no-prompt "$f8" silent "$work/task.md" sleep 600
pq="$out"
"$ROOST" fanout done --note "the note text" "$f8" noted
# A kept reply, filed the way the Stop hook files one (scripts/lib/roost-record.sh).
boot="$(T display-message -p -t "$pr" '#{start_time}-#{pid}')"
( . "$HERE/scripts/lib/roost-record.sh"; roost_record_root; roost_record_pane_dir "$boot" "$pr" \
  && roost_record_append "$ROOST_RECORD_PANE_DIR" "$s" "first reply" \
  && roost_record_append "$ROOST_RECORD_PANE_DIR" "$s" "newest reply" )
rr fanout read "$f8" noted
assert_eq "$out" "the note text" "read ID WORKER prints the note"
rr fanout read "$f8" replied
assert_eq "$out" "newest reply" "with no note, the newest kept reply"
rr fanout read "$f8" silent
assert_eq "$rc" 1 "a worker with neither exits 1"
rr fanout read "$f8"
assert_contains "$out" "== noted (done) — note" "read ID heads each worker"
assert_contains "$out" "== replied (unbadged) — reply, turn 2" "with the source and the turn"
rr fanout read --json "$f8"
assert_contains "$out" '{"worker":"replied","state":"unbadged","source":"reply","turn":2,"text":"newest reply","lossy":false}' "read --json"
# A closed pane's last reply still reads, from the boot and %N it started with.
T kill-pane -t "$pr"
rr fanout read "$f8" replied
assert_eq "$out" "newest reply" "after its pane closed, the kept reply still reads"
# G3: an empty note, or one of only whitespace, is not written, so `read`
# falls back to the kept reply as if no note was given.
for nw in blank spaces; do
  rr fanout add --no-prompt "$f8" "$nw" "$work/task.md" sleep 600
  pnw="$out"; bnw="$(T display-message -p -t "$pnw" '#{start_time}-#{pid}')"
  ( . "$HERE/scripts/lib/roost-record.sh"; roost_record_root; roost_record_pane_dir "$bnw" "$pnw" \
    && roost_record_append "$ROOST_RECORD_PANE_DIR" "$s" "the $nw reply" )
done
"$ROOST" fanout done --note - "$f8" blank </dev/null
assert_eq "$?" 0 "done --note - with an empty stdin still marks the worker done"
printf ' \n\t\n' | "$ROOST" fanout done --note - "$f8" spaces
[ ! -e "$D8/workers/blank/note" ] && [ ! -e "$D8/workers/spaces/note" ]
assert_true $? "an empty or whitespace-only note writes no note file"
rr fanout read "$f8" blank
assert_eq "$rc/$out" "0/the blank reply" "read falls back to the kept reply after an empty note"
rr fanout read "$f8" spaces
assert_eq "$rc/$out" "0/the spaces reply" "and after a whitespace-only one"
rr fanout status --json "$f8"
assert_eq "$(printf '%s' "$out" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(" ".join("%s:%s:%s" % (w["worker"], w["state"], w["note"]) for w in d["workers"] if w["worker"] in ("blank","spaces","noted")))')" \
  "blank:done:False noted:done:True spaces:done:False" "status: all three done; only the real note counts as a note"
T kill-pane -t "$pn"; T kill-pane -t "$pq"

echo "=== the first prompt, in the form each harness takes"
rr fanout new --name prompts
f9="$out"; D9="$work/fanouts/$key/$f9"
rr fanout add --json "$f9" cl "$work/task.md" claude --permission-mode default
assert_eq "$rc" 0 "add a claude worker exits 0"
assert_contains "$out" '"command":"fanout-add"' "add --json prints its document"
wait_until 10 file_has "$FAKE_ARGV_DIR/claude"
av="$(cat "$FAKE_ARGV_DIR/claude")"
sess="$(cat "$D9/workers/cl/session")"
case "$sess" in ????????-????-4???-????-????????????) ok=0 ;; *) ok=1 ;; esac
assert_true "$ok" "roost chose a session id for claude [$sess]"
# fp TASK ID WORKER -> the first prompt add must give: the report goes in the
# note, through a quoted heredoc, so `read` has it the moment `wait` ends.
fp() {
  printf '%s' "Read $1 and follow it. When you have finished, run this, with your report as the heredoc's body (quoted, so no quote or \$ in it can break the command), and end the body with a line that is exactly ROOST_REPORT_END: roost fanout done --note - $2 $3 <<'ROOST_REPORT_END'"
}
assert_contains "$av" "--permission-mode
default
--session-id
$sess
--name
$f9-cl
$(fp "$D9/workers/cl/task.md" "$f9" cl)" \
  "claude gets its own words, then --session-id, --name ID-WORKER, and the prompt last"
assert_eq "$(tail -n 1 "$FAKE_ARGV_DIR/claude")" "$(fp "$D9/workers/cl/task.md" "$f9" cl)" \
  "the prompt ends with the exact done line"
assert_eq "$(cat "$D9/workers/cl/harness")" claude "harness is claude"
assert_eq "$(cat "$D9/workers/cl/cmd")" "'claude' '--permission-mode' 'default'" "cmd is the command as handed"
rm -f "$FAKE_ARGV_DIR/claude"
# A launch is also subject to the receiver's server text policy.
T set -s @roost-save-messages off
rr fanout add "$f9" cl2 "$work/task.md" "$work/bin/claude" --session-id 11111111-2222-4333-8444-555555555555 --name mine
T set -su @roost-save-messages
cl2="$(cat "$D9/workers/cl2/tmux_pane")"
cl2_boot="$(cat "$D9/workers/cl2/boot")"
private="$work/records/$cl2_boot/${cl2#%}/messages/000001"
assert_contains "$(cat "$private")" 'kept 0' "worker respects server opt out"
assert_eq "$(tail -1 "$private")" "" "worker saves no private prompt text"
wait_until 10 file_has "$FAKE_ARGV_DIR/claude"
assert_eq "$(cat "$D9/workers/cl2/session")" 11111111-2222-4333-8444-555555555555 "a CMD that names its session id keeps it, and it is recorded"
assert_eq "$(grep -c -- '--session-id' "$FAKE_ARGV_DIR/claude")" 1 "no second --session-id is added"
assert_eq "$(grep -c -- '--name' "$FAKE_ARGV_DIR/claude")" 1 "no second --name is added"
rr fanout add "$f9" cx "$work/task.md" codex -c check_for_update_on_startup=false
wait_until 10 file_has "$FAKE_ARGV_DIR/codex"
assert_eq "$(cat "$FAKE_ARGV_DIR/codex")" "-c
check_for_update_on_startup=false
$(fp "$D9/workers/cx/task.md" "$f9" cx)" \
  "codex gets the prompt as its last argument"
[ ! -e "$D9/workers/cx/session" ]; assert_true $? "no session id is recorded for codex"
rr fanout add "$f9" oc "$work/task.md" opencode
wait_until 10 file_has "$FAKE_ARGV_DIR/opencode"
assert_eq "$(cat "$FAKE_ARGV_DIR/opencode")" "--prompt
$(fp "$D9/workers/oc/task.md" "$f9" oc)" \
  "opencode gets --prompt TEXT"
# F1: run the done line exactly as the prompt gives it, the way an agent's
# shell tool would, and `read` has the report at once -- no turn has ended.
dl="$(tail -n 1 "$FAKE_ARGV_DIR/codex")"; dl="roost fanout done${dl#*: roost fanout done}"
assert_contains "$dl" "roost fanout done --note - $f9 cx <<'ROOST_REPORT_END'" "the prompt's done line keeps the report in the note"
# Run it only when it IS the done line (else a prompt's words would run as
# commands), and never with this test's stdin.
case "$dl" in
  "roost fanout done "*)
    # G2: a body line that is exactly REPORT is part of the report; the
    # line after it must not run as a command.
    (cd "$work" && PATH="$HERE/bin:$PATH" sh -c "$dl
it's done: \$HOME and \`x\` stay as typed
REPORT
touch '$work/ran-as-shell'
ROOST_REPORT_END" </dev/null)
    assert_true $? "the prompt's done line runs as given" ;;
  *) assert_true 1 "the prompt's done line runs as given" ;;
esac
rr fanout read "$f9" cx
assert_eq "$rc" 0 "read ID WORKER right after done exits 0"
assert_contains "$out" 'it'"'"'s done: $HOME and `x` stay as typed' "read gives the report straight away, quotes and \$ intact"
assert_contains "$out" "stay as typed
REPORT
touch '$work/ran-as-shell'" "a line that is exactly REPORT does not end the report: the whole body comes back"
[ ! -e "$work/ran-as-shell" ]; assert_true $? "and no line of the report ran as a command"
# The first turn's sent_by, what `send --from` writes (#56).
pcl="$(cat "$D9/workers/cl/tmux_pane")"; bcl="$(cat "$D9/workers/cl/boot")"
assert_eq "$(cat "$work/records/$bcl/${pcl#%}/replies/000001.sent_by" 2>/dev/null)" human "turn 1's sent_by is the fan-out's by"
# The command-line brief belongs to the worker before its first hook.
brief="$work/records/$bcl/${pcl#%}/messages/000001"
assert_eq "$(sed '1,/^$/d' "$brief")" "$(fp "$D9/workers/cl/task.md" "$f9" cl)" "keeps the exact first prompt"
assert_contains "$(cat "$brief")" "to $(cat "$D9/workers/cl/roost_id")" "brief addresses the stable worker"
assert_contains "$(cat "$brief")" $'state none\nafter_turn 0' "first prompt precedes all turns"
assert_file_absent "$brief.turn" "first prompt has no predicted link"
assert_file_absent "$work/records/$bcl/${pcl#%}/replies/000001.message" "no first-turn link to sweep"
rr fanout new --from "pane:%7"
f10="$out"
rr fanout add --no-prompt "$f10" lb "$work/task.md" sleep 600
plb="$out"; blb="$(T display-message -p -t "$plb" '#{start_time}-#{pid}')"
assert_eq "$(cat "$work/fanouts/$key/$f10/by")" "pane:%7" "a --from label is kept as given"
assert_eq "$(cat "$work/records/$blb/${plb#%}/replies/000001.sent_by" 2>/dev/null)" "pane:%7" "and is the worker's turn-1 sent_by"
assert_file_absent "$work/records/$blb/${plb#%}/messages" "--no-prompt has no message"
T kill-pane -t "$plb"

echo "=== events: one line each for new, add, done, gone and finish"
ev="$("$ROOST" events 2>/dev/null)"
assert_contains "$ev" "\"pane\":null,\"window\":null,\"session_id\":null,\"event\":\"fanout-new\",\"from\":null,\"to\":\"adding\",\"turn\":null,\"reason\":\"$f1\"" "fanout-new: pane and window null"
assert_contains "$ev" "\"pane\":\"$p1\"" "fanout-add names the worker's pane"
assert_contains "$ev" "\"event\":\"fanout-add\",\"from\":null,\"to\":\"unbadged\",\"turn\":null,\"reason\":\"$f1 w1\"" "fanout-add: to unbadged, reason ID WORKER"
assert_contains "$ev" "\"event\":\"fanout-done\"" "fanout-done"
assert_contains "$ev" "\"event\":\"fanout-gone\",\"from\":\"unbadged\",\"to\":\"gone\",\"turn\":null,\"reason\":\"$f3 killed\"" "fanout-gone"
assert_contains "$ev" "\"pane\":\"$pk\",\"window\":null,\"session_id\":null,\"event\":\"fanout-gone\"" "fanout-gone names the closed pane the worker had"
assert_contains "$ev" "\"event\":\"fanout-finish\",\"from\":\"running\",\"to\":\"done\",\"turn\":null,\"reason\":\"$f1\"" "fanout-finish"
assert_contains "$ev" "\"session_id\":\"$sess\",\"event\":\"fanout-add\"" "a claude worker's line carries its session id"
"$ROOST" fanout done "$f9" cl
ev="$("$ROOST" events 2>/dev/null)"
assert_contains "$ev" "\"session_id\":\"$sess\",\"event\":\"fanout-done\"" "and so does its fanout-done line"

echo "=== list: --by and --open, each with a control"
rr fanout list
assert_contains "$out" "$f1" "list shows a done fan-out"
assert_contains "$out" "$f9" "and an adding one"
rr fanout list --open
case "$out" in *"$f1"*) ok=1 ;; *) ok=0 ;; esac
assert_true "$ok" "--open leaves the done one out"
assert_contains "$out" "$f9" "--open keeps one still adding"
rr fanout list --by coord-b
assert_contains "$out" "$f5" "--by LABEL shows that caller's"
case "$out" in *"$f1"*) ok=1 ;; *) ok=0 ;; esac
assert_true "$ok" "and nobody else's"
rr fanout list --by human --json
assert_contains "$out" "\"fanout\":\"$f1\",\"name\":\"login-fix\"" "list --json has the top-level fields"
case "$out" in *'"workers"'*) ok=1 ;; *) ok=0 ;; esac
assert_true "$ok" "and no workers"
rr fanout list --by "p-$(printf 'x')"
assert_eq "$out" "" "a label nobody used lists nothing"

echo "=== forget: one, and every finished one"
rr fanout forget "$f9"
assert_eq "$rc" 0 "forget ID exits 0"
[ ! -e "$D9" ]; assert_true $? "and removes the folder"
rr fanout status "$f9"
assert_eq "$rc" 3 "status of a forgotten fan-out exits 3"
rr fanout forget --done
assert_eq "$rc" 0 "forget --done exits 0"
[ ! -e "$D" ] && [ ! -e "$D5" ]; assert_true $? "it removed the finished fan-outs"
[ -e "$D2" ]; assert_true $? "control: it kept one not finished"
rr fanout forget f-zzz-zzz
assert_eq "$rc" 3 "forget of no such fan-out exits 3"
rc=0; "$ROOST" forget --all >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 0 "roost forget --all exits 0"
assert_eq "$(ls "$work/fanouts/$key" 2>/dev/null | grep -c '^f-' || true)" 0 "and clears every fan-out"

echo "=== gone: agent died -- the pane check wait-done makes (roost_died_pane)"
# The #64 death, staged: an interactive shell holds its terminal, and its
# badge says working for a job whose process group no longer exists. No
# harness is needed; job_gone reads both facts from the kernel.
rr fanout new
f11="$out"; D11="$work/fanouts/$key/$f11"
rr fanout add --no-prompt "$f11" dies "$work/task.md" env ENV= /bin/sh -i
pd="$out"
rr fanout add --no-prompt "$f11" lives "$work/task.md" env ENV= /bin/sh -i
pl="$out"
shell_fg() { [ "$(ps -o tpgid= -p "$(T display-message -p -t "$1" '#{pane_pid}')" | tr -d ' ')" = "$(T display-message -p -t "$1" '#{pane_pid}')" ]; }
wait_until 10 shell_fg "$pd"; wait_until 10 shell_fg "$pl"
sleep 0 & deadpg=$!; wait "$deadpg"
for p in "$pd" "$pl"; do
  T set-option -p -t "$p" @agent_state working
  T set-option -p -t "$p" @agent_since "$(date +%s)"
done
T set-option -p -t "$pd" @roost-agent-job "$deadpg:$(T display-message -p -t "$pd" '#{pane_pid}')"
# control: the live one's job is a process group that exists -- a sleep
# started with job control on, so it leads a group of its own.
set -m; sleep 600 & livepg=$!; set +m
T set-option -p -t "$pl" @roost-agent-job "$livepg:$(T display-message -p -t "$pl" '#{pane_pid}')"
echo 1 > "$D11/workers/dies/started"; echo 1 > "$D11/workers/lives/started"
rr fanout status "$f11"
assert_contains "$(cat "$D11/workers/dies/gone" 2>/dev/null)" "agent died" "a pane whose agent job is gone is gone: agent died"
assert_eq "$(T show-options -pqv -t "$pd" @agent_state)" "" "and its badge was cleared, as wait-done clears it"
assert_contains "$(T show-options -pqv -t "$pd" @roost-ended)" " died" "and the turn's outcome is died"
[ ! -e "$D11/workers/lives/gone" ]; assert_true $? "control: a working pane whose job exists is not gone"
assert_eq "$(T show-options -pqv -t "$pl" @agent_state)" working "control: and keeps its badge"
T kill-pane -t "$pd"; T kill-pane -t "$pl"; kill "$livepg" 2>/dev/null

echo "=== worktrees: one base per fan-out, a worktree per worker"
g() { git -C "$@"; }
git init -q --bare -b main "$work/repo.git"
git init -q -b main "$work/seed"
echo one > "$work/seed/README"; g "$work/seed" add README; g "$work/seed" commit -qm one
g "$work/seed" remote add origin "$work/repo.git"; g "$work/seed" push -q origin main
git clone -q "$work/repo.git" "$work/repo"
echo two >> "$work/seed/README"; g "$work/seed" commit -qam two; g "$work/seed" push -q origin main
fetched="$(g "$work/repo.git" rev-parse main)"
rc=0; fw="$(cd "$work/repo" && "$ROOST" fanout new --worktree --name best 2>"$work/err")" || rc=$?
assert_eq "$rc" 0 "new --worktree exits 0"
DW="$work/fanouts/$key/$fw"
assert_eq "$(cat "$DW/base")" "$fetched" "the base is the fetched remote default, resolved once"
assert_eq "$(cat "$DW/worktree")" "origin/main" "worktree says what the base was asked as"
assert_eq "$(g "$work/repo" for-each-ref --format='%(refname)' refs/roost/)" "" "the private base ref is gone"
# The remote moves on after `new`: every worker still starts from the one base.
echo three >> "$work/seed/README"; g "$work/seed" commit -qam three; g "$work/seed" push -q origin main
rr fanout add --no-prompt "$fw" alpha "$work/task.md" sleep 600
assert_eq "$rc" 0 "add alpha exits 0"
pal="${out%% *}"; wal="${out#* }"
rr fanout add --no-prompt "$fw" beta "$work/task.md" sleep 600
pbe="${out%% *}"; wbe="${out#* }"
case "${wal##*/}" in alpha-[0-9a-z][0-9a-z][0-9a-z]) ok=0 ;; *) ok=1 ;; esac
assert_true "$ok" "alpha's worktree is alpha-<suffix> [${wal##*/}]"
assert_eq "$(g "$wal" rev-parse HEAD)" "$fetched" "alpha starts at the fan-out's base, not the newer remote"
assert_eq "$(g "$wbe" rev-parse HEAD)" "$fetched" "beta starts at the same base"
[ "$wal" != "$wbe" ]; assert_true $? "each worker has its own worktree"
assert_eq "$(cat "$DW/workers/alpha/worktree")" "$wal" "the manifest has alpha's worktree"
assert_eq "$(cat "$DW/workers/alpha/branch")" "roost/${wal##*/}" "and its branch"
rr fanout status --json "$fw"
assert_contains "$out" "\"worktree\":\"$wal\",\"branch\":\"roost/${wal##*/}\"" "status --json has worktree and branch per worker"
assert_contains "$out" "\"base\":\"$fetched\"" "and the fan-out's base"
# control: without --worktree every worker shares dir's checkout
rc=0; fp="$(cd "$work/repo" && "$ROOST" fanout new 2>/dev/null)" || rc=$?
rr fanout add --no-prompt "$fp" plain "$work/task.md" sh -c "pwd -P > '$work/plain-pwd'; exec sleep 600"
pp="$out"
wait_until 10 file_has "$work/plain-pwd"
assert_eq "$(cat "$work/plain-pwd" 2>/dev/null)" "$work/repo" "control: without --worktree the worker starts in dir"
rc=0; (cd "$work/home" && "$ROOST" fanout new --worktree >/dev/null 2>&1) || rc=$?
assert_eq "$rc" 20 "new --worktree outside a repository passes spawn's 20 through"
T kill-pane -t "$pal"; T kill-pane -t "$pbe"; T kill-pane -t "$pp"

echo "=== the server is down: reported, and nothing is written"
rr fanout new
f12="$out"; D12="$work/fanouts/$key/$f12"
rr fanout add --no-prompt "$f12" orphan "$work/task.md" sleep 600
echo 1 > "$D12/workers/orphan/started"
T kill-server
rr fanout status --json "$f12"
assert_eq "$rc" 0 "status with the server down exits 0"
assert_contains "$out" '"state":"server down"' "the worker reads server down"
[ ! -e "$D12/workers/orphan/gone" ]; assert_true $? "and no gone marker is written: a restart is not a death"
rr fanout wait "$f12" 2
assert_eq "$rc" 1 "wait times out rather than call it gone"
assert_contains "$err" "server is not running" "and says the server is not running"
