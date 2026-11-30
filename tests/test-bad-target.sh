#!/usr/bin/env bash
# tests/test-bad-target.sh — a target that matches nothing exits 2 and reaches
# no pane (#268).
#
# display-message, which every verb used to resolve a target, is allowed to
# FALL BACK: for a window that does not exist tmux answers for the current
# pane, exit 0 (measured on 3.4 and 3.6; see roost_target_lookup in bin/roost).
# So `roost send typo hello` typed into the pane the person was looking at,
# and `roost send $tgt "$msg"` with an empty, unquoted $tgt in zsh, which drops the
# word, sent the message as TGT and a bare Enter to that pane.
#
# Every case here runs from INSIDE a planted pane: TMUX and TMUX_PANE name
# it, as they would for an agent or a person typing roost commands. That pane
# is what a fallback lands on, so each case checks it got nothing: no bytes
# in its log, the same screen, the same @roost-* options, the same record.
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
. "$HERE/scripts/lib/roost-pane-id.sh"
ROOST="$HERE/bin/roost"
HOOK="$HERE/scripts/roost-agent-state"

# A socket PATH ending in /roost: roost-agent-state acts only on those.
work="$(mktemp -d /tmp/amx.XXXX)"; s="$work/roost"
trap 'tmux -S "$s" kill-server 2>/dev/null; rm -rf "$work"' EXIT
export HOME="$work/home" XDG_CONFIG_HOME="$work/config" XDG_DATA_HOME="$work/data" XDG_STATE_HOME="$work/state"
export COPILOT_HOME="$work/copilot" CODEX_HOME="$work/codex" PI_CODING_AGENT_DIR="$work/pi"
export CLAUDE_SETTINGS="$work/claude/settings.json" CLAUDE_CONFIG_DIR="$work/claude"
export OPENCODE_CONFIG_DIR="$work/opencode" ROOST_SOCKET="$s" ROOST_NO_SHIM=1
export ROOST_RECORD_DIR="$work/rec"
unset TMUX TMUX_PANE ZDOTDIR
mkdir -p "$HOME"
T() { tmux -S "$s" "$@"; }

# Each logging pane runs `cat` into its own file: a line typed into it lands
# there once Enter is pressed, and a bare Enter lands as an empty line.
logger() { printf "exec cat > '%s/log.%s'" "$work" "$1"; }
logged() { cat "$work/log.$1" 2>/dev/null; }

T -f /dev/null new-session -d -s main -n planted -x 200 -y 50 "$(logger planted)"
planted="$(T display-message -p -t main:planted '#{pane_id}')"
worker="$(T new-window -d -P -F '#{pane_id}' -t main: -n worker "$(logger worker)")"
alpha0="$(T new-window -d -P -F '#{pane_id}' -t main: -n alpha "$(logger alpha0)")"
alpha1="$(T split-window -d -P -F '#{pane_id}' -t "$alpha0" "$(logger alpha1)")"
T new-session -d -s other -n far "$(logger far)"
far="$(T display-message -p -t other:far '#{pane_id}')"
for p in "$planted" "$worker" "$alpha0" "$alpha1" "$far"; do require_pane "$p" "fixture pane"; done
worker_win="$(T display-message -p -t "$worker" '#{window_id}')"
other_sid="$(T display-message -p -t "$far" '#{session_id}')"
spid="$(T display-message -p '#{pid}')"
boot="$(T display-message -p '#{start_time}-#{pid}')"

# From inside the planted pane: the pane a fallback answers for.
inside() { env TMUX="$s,$spid,0" TMUX_PANE="$planted" "$@"; }

# Give the planted pane and the worker a reply and a record through the real
# hook, so a `read` or `forget` that falls back has something to take.
turn() {
  printf '{"last_assistant_message":"%s"}' "$2" > "$work/payload"
  env TMUX="$s,$spid,0" TMUX_PANE="$1" "$HOOK" working </dev/null
  env TMUX="$s,$spid,0" TMUX_PANE="$1" "$HOOK" done --stop-hook < "$work/payload"
}
turn "$planted" REPLY-PLANTED
turn "$worker" REPLY-WORKER
planted_rec="$work/rec/$boot/${planted#%}"
[ -d "$planted_rec" ]; assert_true $? "fixture: the planted pane has a record"
sleep 0.3

# What "nothing reached the planted pane" means: its log, its screen, its
# pane options and its record, all as they were before the case ran.
snap() {
  printf 'log[%s]\n' "$(logged planted | od -c)"
  T capture-pane -p -t "$planted"
  T show-options -p -t "$planted" 2>/dev/null
  ls -R "$planted_rec" 2>/dev/null
}
base="$(snap)"

# miss VERB TGT ARGS... — the verb refuses TGT: exit 2, exactly the one stderr
# line, nothing on stdout, and the planted pane unchanged. wait-done and close
# add why a miss may be a pane that closed, on the same line.
miss() {
  local verb="$1" tgt="$2" out err rc note=""
  shift 2
  case "$verb" in
    wait-done) note=": it is gone, or never existed: roost cannot tell an agent that finished and closed its pane from one that died" ;;
    close) note=": it is gone, or never existed" ;;
  esac
  out="$(inside "$ROOST" "$verb" "$tgt" "$@" 2>"$work/err")"; rc=$?
  err="$(cat "$work/err")"
  sleep 0.2
  assert_eq "$rc" 2 "$verb '$tgt': exit 2"
  assert_eq "$err" "roost $verb: no such target '$tgt'$note" "$verb '$tgt': the one stderr line"
  assert_eq "$out" "" "$verb '$tgt': nothing on stdout"
  assert_eq "$(snap)" "$base" "$verb '$tgt': the planted pane got nothing"
}

# --- 1. misses ---------------------------------------------------------------
# A typo; a name with a trailing period and one with a leading space (both
# parse as a window that does not exist); a missing window or pane in a named
# session; and ids that name nothing. `typo.` is the trailing-period case: a
# REAL window with a trailing period (`worker.`) is that window's active pane
# to tmux itself, and stays a hit (section 3).
for tgt in typo typo. ' worker' main:nosuch main:worker.99 %99999 @99999; do
  miss send "$tgt" hello
  miss read "$tgt"
  miss answer "$tgt" --deny
  miss close "$tgt" 2
  miss wait-done "$tgt" 1
done
for tgt in typo ' worker' main:worker.99 @99999; do
  miss screen "$tgt"
  miss forget "$tgt"
  miss revive "$tgt"
done
[ -d "$planted_rec" ]; assert_true $? "forget of a miss left the planted pane's record alone"

# The empty-variable case: zsh dropped the target, so the message is TGT and
# there is no TEXT. The bare-Enter form stays; the target now matches nothing.
miss send 'hello there friend'
miss send "please review the diff in pane worker"

# --json: wait-done still says `gone` in its document, after the line.
out="$(inside "$ROOST" wait-done --json typo 1 2>"$work/err")"; rc=$?
assert_eq "$rc" 2 "wait-done --json typo: exit 2"
assert_contains "$out" '"outcome":"gone"' "wait-done --json typo: the document says gone"
assert_prefix "$(cat "$work/err")" "roost wait-done: no such target 'typo': it is gone" "wait-done --json typo: the one stderr line"

# --- 2. the controls: every valid form reaches the right pane ---------------
roost_pane_id_ensure T "$worker" || true
worker_id="$(T show-options -pqv -t "$worker" @roost-id)"
roost_pane_id_parse "$worker_id"; assert_true $? "fixture: the worker has a stable id"
base="$(snap)"

# read, wait-done and answer take the same forms (close, below).
assert_eq "$(inside "$ROOST" read worker 2>/dev/null)" REPLY-WORKER "read worker: the worker's reply"
assert_eq "$(inside "$ROOST" read "$worker_win" 2>/dev/null)" REPLY-WORKER "read @N: the worker's reply"
assert_eq "$(inside "$ROOST" read wor 2>/dev/null)" REPLY-WORKER "read by a unique prefix: the worker's reply"
inside "$ROOST" wait-done worker 1 >/dev/null 2>"$work/err"; rc=$?
assert_eq "$rc" 0 "wait-done worker: exit 0 (its turn is done)"
inside "$ROOST" answer worker --deny >/dev/null 2>"$work/err"; rc=$?
err="$(cat "$work/err")"
case "$err" in *"no such target"*) assert_true 1 "answer worker: found [$err]" ;; *) assert_true 0 "answer worker: found (refused as not blocked, rc $rc)" ;; esac
# The worker's badge reads done, so a send would wait for the turn it starts,
# and a cat never starts one. Without a badge a send is typed and returns.
T set-option -pu -t "$worker" @agent_state
T set-option -pu -t "$worker" @agent_since
# A send that goes through stamps the CALLER's stable id on its pane and in
# its record (the sender's own identity, not a delivery). One warm-up send
# makes that happen before the baseline, so the snapshot below is about
# delivery only.
inside "$ROOST" send worker warm-up >/dev/null 2>&1
sleep 0.3
base="$(snap)"

n=0
# hit TGT WANT — `send TGT ctl-N` lands in WANT's log and nowhere else.
hit() {
  local tgt="$1" want="$2" rc before
  n=$((n + 1))
  before="$(logged "$want")"
  inside "$ROOST" send "$tgt" "ctl-$n" >/dev/null 2>"$work/err"; rc=$?
  sleep 0.3
  assert_eq "$rc" 0 "send '$tgt': exit 0 [$(head -1 "$work/err")]"
  assert_eq "$(logged "$want")" "$before${before:+
}ctl-$n" "send '$tgt': reached $want"
  assert_eq "$(snap)" "$base" "send '$tgt': the planted pane got nothing"
}
hit "$worker" worker
hit "$worker_win" worker
hit "$other_sid" far
hit "$other_sid:" far
hit worker worker
hit 1 worker
hit main:worker worker
hit main:1 worker
hit =main:worker worker
hit =main:=worker worker
hit main:alpha.1 alpha1
hit main:2.1 alpha1
hit alpha alpha0
hit alpha. alpha0
hit other:far far
hit other: far
hit wor worker
hit 'wor*' worker
hit "$worker_id" worker
# The session's own current window is a real target too: the planted pane,
# reached on purpose. Snapshot again afterwards, since it now holds a line.
# Its badge goes first, for the reason the worker's did.
T set-option -pu -t "$planted" @agent_state
out_before="$(logged planted)"
inside "$ROOST" send main: ctl-current >/dev/null 2>&1; rc=$?
sleep 0.3
assert_eq "$rc" 0 "send 'main:': exit 0"
assert_eq "$(logged planted)" "${out_before}ctl-current" "send 'main:': reached the session's current pane"

victim="$(T new-window -d -P -F '#{pane_id}' -t main: -n victim 'ENV= HISTFILE=/dev/null exec /bin/sh -i')"
require_pane "$victim" "close victim"
sleep 0.3
T set-option -p -t "$victim" @agent_state done
T set-option -p -t "$victim" @roost-harness claude
inside "$ROOST" close victim 5 >/dev/null 2>"$work/err"; rc=$?
assert_eq "$rc" 0 "close victim: exit 0 [$(head -1 "$work/err")]"
T list-panes -a -F '#{pane_id}' | grep -qx "$victim"; assert_eq "$?" 1 "close victim: that pane is gone"
T list-panes -a -F '#{pane_id}' | grep -qx "$planted"; assert_true $? "close victim: the planted pane is still there"

# A gone %N still reads its record: the form that names a closed pane.
gone="$(T new-window -d -P -F '#{pane_id}' -t main: 'ENV= exec /bin/sh')"
turn "$gone" REPLY-GONE
T kill-pane -t "$gone"
out="$(inside "$ROOST" read "$gone" 2>"$work/err")"; rc=$?
assert_eq "$rc" 0 "read of a gone %N with a record: exit 0"
assert_eq "$out" REPLY-GONE "read of a gone %N with a record: its last reply"

# --- 3. window names with a dot, and `$` words (fix round 1) -----------------
# roost names a window after its folder, so `next.js` and `roosting.dev` are
# ordinary names. tmux reads `main:next.js` as window `next`, pane `js`, and
# the strict lookup misses it; the exact-name fallback in roost_target_check
# finds the window. A `$` and a digit is a session id; any other `$` word is
# a window name in `main`, and a bare `$` is tmux's "end window".
nextjs="$(T new-window -d -P -F '#{pane_id}' -t main: -n next.js "$(logger nextjs)")"
rdev="$(T new-window -d -P -F '#{pane_id}' -t main: -n roosting.dev "$(logger rdev)")"
md0="$(T new-window -d -P -F '#{pane_id}' -t main: -n multi.dot "$(logger md0)")"
md1="$(T split-window -d -P -F '#{pane_id}' -t "$md0" "$(logger md1)")"
T select-pane -t "$md1"
dup1="$(T new-window -d -P -F '#{pane_id}' -t main: -n dup.x "$(logger dup1)")"
dup2="$(T new-window -d -P -F '#{pane_id}' -t main: -n dup.x "$(logger dup2)")"
money="$(T new-window -d -P -F '#{pane_id}' -t main: -n '$money' "$(logger money)")"
closeme="$(T new-window -d -P -F '#{pane_id}' -t main: -n close.me 'ENV= HISTFILE=/dev/null exec /bin/sh -i')"
# Created last, so it has the highest index: tmux's `$` window.
endwin="$(T new-window -d -P -F '#{pane_id}' -t main: -n endwin "$(logger endwin)")"
for p in "$nextjs" "$rdev" "$md0" "$md1" "$dup1" "$dup2" "$money" "$closeme" "$endwin"; do
  require_pane "$p" "round-1 fixture pane"
done
# A reply for `read roosting.dev`, with no badge left, so a send returns.
turn "$rdev" REPLY-RDEV
T set-option -pu -t "$rdev" @agent_state
T set-option -pu -t "$rdev" @agent_since
sleep 0.3
base="$(snap)"

hit next.js nextjs
hit main:next.js nextjs
hit =main:=next.js nextjs
hit roosting.dev rdev
hit main:roosting.dev rdev
hit multi.dot md1
hit '$' endwin
hit 'main:$' endwin
hit '$money' money
hit "$other_sid" far
hit "$other_sid:" far
assert_eq "$(logged md0)" "" "multi.dot: its other pane got nothing"
assert_eq "$(inside "$ROOST" read roosting.dev 2>/dev/null)" REPLY-RDEV "read roosting.dev: that window's reply"
assert_eq "$(inside "$ROOST" read main:roosting.dev 2>/dev/null)" REPLY-RDEV "read main:roosting.dev: that window's reply"
inside "$ROOST" screen next.js >/dev/null 2>"$work/err"; rc=$?
assert_eq "$rc" 0 "screen next.js: exit 0 [$(head -1 "$work/err")]"

# Two windows with one exact name are a miss, not a guess.
miss send dup.x hello
miss send main:dup.x hello
assert_eq "$(logged dup1)$(logged dup2)" "" "dup.x: neither window got anything"

# close by a dotted window name ends that window's pane and no other.
sleep 0.3
T set-option -p -t "$closeme" @agent_state done
T set-option -p -t "$closeme" @roost-harness claude
inside "$ROOST" close close.me 5 >/dev/null 2>"$work/err"; rc=$?
assert_eq "$rc" 0 "close close.me: exit 0 [$(head -1 "$work/err")]"
T list-panes -a -F '#{pane_id}' | grep -qx "$closeme"; assert_eq "$?" 1 "close close.me: that pane is gone"
T list-panes -a -F '#{pane_id}' | grep -qx "$planted"; assert_true $? "close close.me: the planted pane is still there"

# split -t: a miss makes no pane; a dotted window name splits that window.
npanes() { T list-panes -a -F '#{pane_id}' | wc -l | tr -d ' '; }
before="$(npanes)"
inside "$ROOST" split -t typo sleep 30 >/dev/null 2>"$work/err"; rc=$?
assert_eq "$rc" 2 "split -t typo: exit 2"
assert_eq "$(cat "$work/err")" "roost split: no such target 'typo'" "split -t typo: the one stderr line"
assert_eq "$(npanes)" "$before" "split -t typo: no pane was made"
new="$(inside "$ROOST" split -t next.js sleep 30 2>"$work/err")"; rc=$?
assert_eq "$rc" 0 "split -t next.js: exit 0 [$(head -1 "$work/err")]"
assert_eq "$(T display-message -p -t "$new" '#{window_name}' 2>/dev/null)" next.js "split -t next.js: the new pane is in next.js"
