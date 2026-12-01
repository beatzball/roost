#!/usr/bin/env bash
# roost-owned wiring (#58): the claude shim, the generated hooks-only settings
# file, opencode's config directory, and every back-out route.
#
# docs/airig/specs/2026-09-15-roost-owned-settings-design.md is the spec. Its
# "Measured" section is where the facts these tests lean on come from: that a
# client-created pane never gets the server's PATH (M1), that `--settings`
# overrides only the keys it sets and that identical hook commands run once
# (M4, M4b), and that the shim must not need `tmux` on the pane's PATH to read
# the server switch (M3).
#
# No real claude runs here. Every `claude` is a fake that prints the argv it
# was handed, written fresh into a scratch directory — never a symlink to a
# real binary, because `>` onto a symlink writes through it into the real tool.
set -u
. "$(dirname "$0")/lib.sh"
# -P: scripts/roost-wiring keys its directory on its checkout's RESOLVED path,
# so the id computed here has to start from the same spelling.
HERE="$(cd -P "$(dirname "$0")/.." && pwd)"
ROOST="$HERE/bin/roost"
SHIM="$HERE/shims/claude"
WIRING="$HERE/scripts/roost-wiring"
TMUXBIN="$(command -v tmux)"
ID="$(printf '%s' "$HERE" | cksum | cut -d' ' -f1)"

TMP="$(mktemp -d /tmp/amx.XXXX)"
trap 'for s in "$TMP"/*/sock*/roost "$TMP"/*/sock/other; do [ -S "$s" ] && tmux -S "$s" kill-server 2>/dev/null; done; rm -rf "$TMP"' EXIT

# --- the sandbox canary -----------------------------------------------------
# Every home anything in this file could write to, exported at one directory
# nothing may touch. Each case below overrides these for its own box; a case
# that forgets one lands its write here, and the check at the bottom names it.
# Copied in shape from tests/test-install.sh and tests/test-doctor.sh.
CANARY="$TMP/canary"
export HOME="$CANARY/home"
export XDG_CONFIG_HOME="$CANARY/xdg-config"
export CLAUDE_SETTINGS="$CANARY/claude/settings.json"
export CLAUDE_CONFIG_DIR="$CANARY/claude-config"
export COPILOT_HOME="$CANARY/copilot"
export PI_CODING_AGENT_DIR="$CANARY/pi/agent"
export CODEX_HOME="$CANARY/codex"
unset ROOST_NO_SHIM ROOST_TMUX ROOST_WIRING_DIR OPENCODE_CONFIG_DIR TMUX TMUX_PANE ROOST_SOCKET

# --- which opencode this file sees -------------------------------------------
# `roost wiring apply` now asks the opencode on PATH for its version, and sets
# OPENCODE_CONFIG_DIR only when that is not 2.x (#154). Left to the machine,
# every "apply sets OPENCODE_CONFIG_DIR" assertion below would pass on a box
# with opencode 1.x or none (CI has none) and fail on a contributor's box with
# opencode 2 — a red suite that says nothing about the change under test.
#
# So the file runs against a stub that prints what 1.x prints, and the cases
# that are ABOUT 2.x put the other stub in front of it. Scripts that print the
# two real version lines — `1.18.30`, and `opencode v2.0.20` — never symlinks
# to a real binary.
OC1STUB="$TMP/oc1stub"; OC2STUB="$TMP/oc2stub"
mkdir -p "$OC1STUB" "$OC2STUB"
printf '#!/bin/sh\necho "1.18.30"\n' > "$OC1STUB/opencode"; chmod +x "$OC1STUB/opencode"
printf '#!/bin/sh\necho "opencode v2.0.20"\n' > "$OC2STUB/opencode"; chmod +x "$OC2STUB/opencode"
PATH="$OC1STUB:$PATH"; export PATH

# box NAME -> a fresh sandbox: $B/home, $B/xdg, $B/real (a fake claude), $B/sock
box() {
  B="$TMP/$1"
  mkdir -p "$B/home" "$B/xdg" "$B/real" "$B/sock" "$B/out"
  printf '#!/bin/sh\nprintf "REAL"; for a in "$@"; do printf " %%s" "$a"; done; printf "\\n"\n' > "$B/real/claude"
  chmod +x "$B/real/claude"
}

# srv -> start a bare tmux server whose socket path ends in /roost, which is
# the one shape roost's hooks and its shim treat as roost (lib/roost-socket.sh).
srv() { tmux -S "$B/sock/roost" -f /dev/null new-session -d -s main -x 120 -y 30 'sleep 600'; }
g() { tmux -S "$B/sock/roost" "$@"; }

wdir_of() { printf '%s/roost/wiring/%s' "$1" "$ID"; }
settings_of() { printf '%s/claude/settings.json' "$(wdir_of "$1")"; }

# shim_run [VAR=VAL ...] -- ARGS... : run the shim with an empty environment
# plus exactly what the caller names, so nothing from the developer's shell (a
# real TMUX, a real ROOST_NO_SHIM) can decide a case.
shim_run() {
  local envs=()
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  # Under a 10-second watchdog. A shim that finds ITSELF as the real claude
  # execs itself forever, adding --settings each time; without a limit that is
  # a test that hangs rather than one that fails (the marker-skip mutation did
  # exactly that, for 900 seconds, twice). An `alarm` before exec did NOT stop
  # it on macOS, so the limit is a kill of the pid, which every exec in the
  # chain keeps.
  local out="$B/out/shim_run.$$.$RANDOM"
  env -i HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "${envs[@]}" "$SHIM" "$@" >"$out" 2>&1 &
  local pid=$! n=0
  while kill -0 "$pid" 2>/dev/null; do
    n=$((n + 1))
    if [ "$n" -gt 100 ]; then
      kill -9 "$pid" 2>/dev/null
      printf 'SHIM TIMED OUT (a loop)\n' >>"$out"
      break
    fi
    sleep 0.1
  done
  wait "$pid" 2>/dev/null
  local rc=$?
  cat "$out"; rm -f "$out"
  return "$rc"
}

# assert_lacks STRING NEEDLE LABEL — the absence twin of assert_contains.
assert_lacks() {
  case "$1" in
    *"$2"*) ROOST_TESTS_FAIL=$((ROOST_TESTS_FAIL+1)); printf '  FAIL: %s\n       [%s] contains [%s]\n' "$3" "$1" "$2" ;;
    *)      ROOST_TESTS_PASS=$((ROOST_TESTS_PASS+1)); printf '  PASS: %s\n' "$3" ;;
  esac
}

triples() {
  python3 - "$1" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
out = []
for ev, groups in d.get("hooks", {}).items():
    for g in groups:
        for h in g.get("hooks", []):
            out.append("%s\t%s\t%s" % (ev, g.get("matcher"), h.get("command")))
print("\n".join(sorted(out)))
PY
}

# install_claude — `roost install --only claude` into the current box.
#
# The box's own fake claude goes first on PATH, because `roost install` wires
# only a harness it can find with `command -v`. Without it this depended on
# the machine running the suite having a real claude installed: green on a
# developer's laptop, and on a CI runner with no claude the installer wired
# nothing, so every comparison below had nothing to compare (found by CI on
# PR #71). The fake is a file written fresh by box(), never a link to a real
# binary.
install_claude() {
  PATH="$B/real:$PATH" \
  HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" CLAUDE_CONFIG_DIR="$B/home/.claude" CLAUDE_SETTINGS="$B/home/.claude/settings.json" \
  COPILOT_HOME="$B/home/.copilot" PI_CODING_AGENT_DIR="$B/home/.pi/agent" CODEX_HOME="$B/home/.codex" \
    "$ROOST" install --only claude --yes </dev/null >"$B/out/install" 2>&1
}

# NOTMUX_BIN — a PATH folder holding every command in /usr/bin and /bin EXCEPT
# tmux, each one a two-line exec wrapper written fresh into a new directory.
#
# Why wrappers: "a PATH with no tmux on it" cannot be made by leaving tmux's
# directory out, because on Linux tmux sits in /usr/bin beside every core tool
# doctor and the shim need (found by CI on PR #71, where the no-tmux doctor
# case failed on Ubuntu). And never symlinks: a folder of links is a view onto
# the real tools, and writing to an entry in it writes through into the real
# binary. Every file here is created by `>` on a path this function has just
# checked does not exist.
NOTMUX_BIN="$TMP/notmux-bin"
mkdir -p "$NOTMUX_BIN"
for _f in /usr/bin/* /bin/*; do
  _n="${_f##*/}"
  [ "$_n" = tmux ] && continue
  [ -f "$_f" ] && [ -x "$_f" ] || continue
  [ -e "$NOTMUX_BIN/$_n" ] && continue
  printf '#!/bin/sh\nexec %s "$@"\n' "$_f" > "$NOTMUX_BIN/$_n"
done
chmod +x "$NOTMUX_BIN"/*
unset _f _n

# =============================================================================
printf '\n== generated settings: hooks only, and the same commands as roost install ==\n'
box gen
srv
ROOST_SOCKET="$B/sock/roost" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" \
  "$WIRING" apply >"$B/out/apply" 2>&1
assert_eq "$?" "0" "roost wiring apply exits 0 on a roost server"
gen="$(settings_of "$B/xdg")"
[ -f "$gen" ]; assert_true $? "apply writes wiring/<checkout id>/claude/settings.json under XDG_CONFIG_HOME"

keys="$(python3 -c 'import json,sys; print(",".join(sorted(json.load(open(sys.argv[1])).keys())))' "$gen" 2>&1)"
assert_eq "$keys" "hooks" "the generated file has exactly one top-level key, hooks — it overrides no user setting"

# The upgrade path from a machine that already ran `roost install`: the same
# eight (event, matcher, command) triples, byte for byte. Claude runs an
# identical command once when it appears in two sources (design M4b), so this
# equality is what makes "hooks fire once" true — a single differing byte
# makes every hook run twice.
#
# The COUNT is asserted as well as the equality, and it is a literal on
# purpose: two empty lists are equal too, and a `roost hooks claude` that
# silently stopped emitting an event would keep this pair green. It moved from
# six to seven with #91's PermissionRequest entry, to eight with the
# PostToolUseFailure entry that round 1 of #91's flock review added beside
# PostToolUse, to ten with the SubagentStart and SubagentStop pair
# (Phase 0 lane D: a subagent count on the pane), to eleven with the
# SessionEnd entry (#188: a held pane released when Claude exits), and to
# thirteen with the Elicitation and ElicitationResult pair (#106: an MCP
# server's form badges blocked, and back to working when it closes).
install_claude
want="$(triples "$B/home/.claude/settings.json")"
got="$(triples "$gen")"
[ -n "$want" ]; assert_true $? "roost install wrote claude hooks into the sandbox (the comparison below is not two empty strings)"
assert_eq "$got" "$want" "upgrade: every generated hook command is identical to the one roost install wrote, so each runs once"
assert_eq "$(printf '%s\n' "$got" | grep -c .)" "13" "the generated file carries all thirteen roost hook entries"
# The pair by name, not only by count: `roost install` and this generated file
# both come from roost_hooks_claude by construction, and this is the line that
# says the construction still includes them. A tab-separated triple, as
# triples() prints one; the matcher is None because the pair has none.
assert_contains "$got" "SubagentStart"$'\t'"None"$'\t'"$HERE/scripts/roost-agent-state --subagent-hook start" \
  "the generated settings carry the SubagentStart entry"
assert_contains "$got" "SubagentStop"$'\t'"None"$'\t'"$HERE/scripts/roost-agent-state --subagent-hook stop" \
  "the generated settings carry the SubagentStop entry"
assert_contains "$got" "SessionEnd"$'\t'"None"$'\t'"$HERE/scripts/roost-agent-state --session-end-hook" \
  "the generated settings carry the SessionEnd entry"
assert_contains "$got" "Elicitation"$'\t'"None"$'\t'"$HERE/scripts/roost-agent-state blocked --elicitation-hook" \
  "the generated settings carry the Elicitation entry"
assert_contains "$got" "ElicitationResult"$'\t'"None"$'\t'"$HERE/scripts/roost-agent-state working --elicitation-result-hook" \
  "the generated settings carry the ElicitationResult entry"
assert_contains "$got" "Notification"$'\t'"permission_prompt|elicitation_dialog|elicitation_url_dialog"$'\t'"$HERE/scripts/roost-agent-state blocked --notification-hook" \
  "the generated settings carry the widened Notification matcher"

oc="$(wdir_of "$B/xdg")/opencode/plugin/roost.js"
[ -L "$oc" ] && [ "$oc" -ef "$HERE/adapters/opencode/roost.js" ]
assert_true $? "apply links wiring/<checkout id>/opencode/plugin/roost.js to this checkout's adapter"

assert_eq "$(g show-environment -g OPENCODE_CONFIG_DIR 2>/dev/null)" \
  "OPENCODE_CONFIG_DIR=$(wdir_of "$B/xdg")/opencode" "apply sets OPENCODE_CONFIG_DIR on the server"
assert_eq "$(g show-environment -g ROOST_TMUX 2>/dev/null)" "ROOST_TMUX=$TMUXBIN" \
  "apply exports the absolute tmux path as ROOST_TMUX, so the shim can read the switch without tmux on PATH"
assert_eq "$(g show-environment -g ROOST_WIRING_DIR 2>/dev/null)" "ROOST_WIRING_DIR=$(wdir_of "$B/xdg")" \
  "apply exports this checkout's own ROOST_WIRING_DIR"
assert_contains "$(g show-options -gqv default-command)" "$HERE/scripts/roost-pane-shell" \
  "apply sets default-command to roost-pane-shell"
assert_eq "$(g show-options -gqv @roost-wiring-active)" "on" "apply marks the server wired"

# =============================================================================
printf '\n== apply: an old plugin link to a directory is replaced, not moved into ==\n'
box symdir
srv
mkdir -p "$(wdir_of "$B/xdg")/opencode/plugin" "$B/somedir"
ln -s "$B/somedir" "$(wdir_of "$B/xdg")/opencode/plugin/roost.js"
ROOST_SOCKET="$B/sock/roost" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" apply >/dev/null 2>&1
[ "$(wdir_of "$B/xdg")/opencode/plugin/roost.js" -ef "$HERE/adapters/opencode/roost.js" ]
assert_true $? "a roost.js that was a symlink to a directory now points at the adapter"
assert_eq "$(ls -A "$B/somedir")" "" "nothing was moved into the directory the old link named"

# =============================================================================
printf '\n== apply: a relative XDG_CONFIG_HOME is ignored ==\n'
box relxdg
srv
( cd "$B" && ROOST_SOCKET="$B/sock/roost" HOME="$B/home" XDG_CONFIG_HOME=rel "$WIRING" apply >/dev/null 2>&1 )
[ ! -e "$B/rel" ]; assert_true $? "nothing is written under a relative XDG_CONFIG_HOME"
[ -f "$(settings_of "$B/home/.config")" ]; assert_true $? "a relative XDG_CONFIG_HOME falls back to HOME/.config"

# =============================================================================
printf '\n== two checkouts, two servers: neither overwrites the other ==\n'
box two
srv
copy="$B/copyB"
mkdir -p "$copy"
( cd "$HERE" && tar cf - --exclude=.git --exclude=site --exclude=.claude . ) | ( cd "$copy" && tar xf - )
copy="$(cd -P "$copy" && pwd)"
IDB="$(printf '%s' "$copy" | cksum | cut -d' ' -f1)"
mkdir -p "$B/sockB"
tmux -S "$B/sockB/roost" -f /dev/null new-session -d -s main 'sleep 600'
ROOST_SOCKET="$B/sock/roost" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" apply >/dev/null 2>&1
ROOST_SOCKET="$B/sockB/roost" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$copy/scripts/roost-wiring" apply >/dev/null 2>&1
[ "$IDB" != "$ID" ]; assert_true $? "a second checkout has a different id"
assert_contains "$(cat "$(settings_of "$B/xdg")")" "\"$HERE/scripts/roost-agent-state working --prompt-hook\"" \
  "after the second checkout's server starts, the first checkout's file still names the first checkout"
assert_contains "$(cat "$B/xdg/roost/wiring/$IDB/claude/settings.json")" "\"$copy/scripts/roost-agent-state working --prompt-hook\"" \
  "the second checkout writes its own directory"
assert_eq "$(g show-environment -g ROOST_WIRING_DIR)" "ROOST_WIRING_DIR=$(wdir_of "$B/xdg")" \
  "the first server still names the first checkout's directory"
tmux -S "$B/sockB/roost" kill-server 2>/dev/null

# =============================================================================
printf '\n== apply leaves a non-roost socket, a user default-command and a user OPENCODE_CONFIG_DIR alone ==\n'
box notroost
tmux -S "$B/sock/other" -f /dev/null new-session -d -s main 'sleep 600'
ROOST_SOCKET="$B/sock/other" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" apply >/dev/null 2>&1
[ ! -e "$B/xdg/roost/wiring" ]; assert_true $? "a socket not named roost gets no wiring and no files"
assert_eq "$(tmux -S "$B/sock/other" show-options -gqv default-command)" "" "a socket not named roost keeps an empty default-command"
out="$(ROOST_SOCKET="$B/sock/other" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" off 2>&1)"; rc=$?
assert_eq "$rc" "1" "roost wiring off on a socket not named roost refuses"
assert_contains "$out" "is not a roost server" "and says why"
assert_eq "$(tmux -S "$B/sock/other" show-options -gqv @roost-wiring-enabled)" "" "and sets nothing on that server"
ROOST_SOCKET="$B/sock/other" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" remove >/dev/null 2>&1
assert_eq "$(tmux -S "$B/sock/other" show-options -gqv @roost-wiring-enabled)" "" \
  "roost wiring remove against a socket not named roost changes nothing on that server"
tmux -S "$B/sock/other" kill-server 2>/dev/null

box userdc2
srv
# A user's own command that merely CONTAINS roost's script name. Round 2 of
# review found a substring match reading this as roost's own.
g set-option -g default-command "/opt/user/roost-pane-shell-wrapper"
ROOST_SOCKET="$B/sock/roost" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" apply >/dev/null 2>&1
assert_eq "$(g show-options -gqv default-command)" "/opt/user/roost-pane-shell-wrapper" \
  "a user default-command that only contains roost-pane-shell is not replaced by apply"
ROOST_SOCKET="$B/sock/roost" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" off >/dev/null 2>&1
assert_eq "$(g show-options -gqv default-command)" "/opt/user/roost-pane-shell-wrapper" \
  "and is not removed by off"

box userdc
srv
g set-option -g default-command "exec /bin/sh"
g set-environment -g OPENCODE_CONFIG_DIR /users/own/dir
ROOST_SOCKET="$B/sock/roost" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" apply >/dev/null 2>&1
assert_eq "$(g show-options -gqv default-command)" "exec /bin/sh" "a default-command the user set is never replaced"
assert_eq "$(g show-environment -g OPENCODE_CONFIG_DIR)" "OPENCODE_CONFIG_DIR=/users/own/dir" \
  "an OPENCODE_CONFIG_DIR the user set is never replaced"

# =============================================================================
printf '\n== apply: opencode 2 is never pointed at the wiring folder (#154) ==\n'
# opencode 1.x reads OPENCODE_CONFIG_DIR as well as the user's config; 2.x
# reads it INSTEAD, so setting it made every opencode 2 in a roost pane drop
# the user's model, providers and permission rules. These pin that apply
# leaves the variable unset for 2.x, removes one it set earlier, still never
# touches the user's own, and still wires everything else.
box oc2fresh
srv
PATH="$OC2STUB:$PATH" ROOST_SOCKET="$B/sock/roost" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" apply >/dev/null 2>&1
g show-environment -g OPENCODE_CONFIG_DIR >/dev/null 2>&1
assert_eq "$?" "1" "opencode 2: apply does not set OPENCODE_CONFIG_DIR"
assert_eq "$(g show-options -gqv @roost-wiring-active)" "on" "opencode 2: the server is still marked wired"
assert_eq "$(g show-environment -g ROOST_WIRING_DIR 2>/dev/null)" "ROOST_WIRING_DIR=$(wdir_of "$B/xdg")" \
  "opencode 2: claude's half of the wiring is untouched — ROOST_WIRING_DIR is still exported"
assert_contains "$(g show-options -gqv default-command)" "$HERE/scripts/roost-pane-shell" \
  "opencode 2: default-command is still roost-pane-shell"

# The control, and the upgrade path in one box. Wired under 1.x the variable is
# there — so the assertion above is about the version and not about the box —
# and the same server wired again under 2.x loses it. Without the removal a
# server started before opencode was upgraded would hand it to every new pane
# for as long as it ran.
box ocupgrade
srv
ROOST_SOCKET="$B/sock/roost" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" apply >/dev/null 2>&1
assert_eq "$(g show-environment -g OPENCODE_CONFIG_DIR 2>/dev/null)" \
  "OPENCODE_CONFIG_DIR=$(wdir_of "$B/xdg")/opencode" "opencode 1.x, same box: apply sets OPENCODE_CONFIG_DIR (the control)"
PATH="$OC2STUB:$PATH" ROOST_SOCKET="$B/sock/roost" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" apply >/dev/null 2>&1
g show-environment -g OPENCODE_CONFIG_DIR >/dev/null 2>&1
assert_eq "$?" "1" "opencode upgraded to 2 on a wired server: apply REMOVES the value roost set earlier"
ROOST_SOCKET="$B/sock/roost" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" apply >/dev/null 2>&1
assert_eq "$(g show-environment -g OPENCODE_CONFIG_DIR 2>/dev/null)" \
  "OPENCODE_CONFIG_DIR=$(wdir_of "$B/xdg")/opencode" "and back on 1.x it is set again — the version is what decides"

# `roost wiring on` is the command doctor sends an opencode 2 user to, so it
# has to be the thing that clears it.
out="$(PATH="$OC2STUB:$PATH" ROOST_SOCKET="$B/sock/roost" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$ROOST" wiring on 2>&1)"; rc=$?
assert_eq "$rc" "0" "opencode 2: roost wiring on succeeds"
g show-environment -g OPENCODE_CONFIG_DIR >/dev/null 2>&1
assert_eq "$?" "1" "opencode 2: roost wiring on clears roost's OPENCODE_CONFIG_DIR"

# The user's own directory is theirs under either version. On 2.x it is doing
# exactly what they asked for.
box oc2user
srv
g set-environment -g OPENCODE_CONFIG_DIR /users/own/dir
PATH="$OC2STUB:$PATH" ROOST_SOCKET="$B/sock/roost" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" apply >/dev/null 2>&1
assert_eq "$(g show-environment -g OPENCODE_CONFIG_DIR)" "OPENCODE_CONFIG_DIR=/users/own/dir" \
  "opencode 2: an OPENCODE_CONFIG_DIR the user set is neither replaced nor removed"

# An opencode that is THERE but will not say which it is. Wiring does not guess
# 1.x for it: set for a 2.x it failed to recognise, the variable silently
# replaces the user's configuration, and that cannot be seen; a missing badge
# can. Two ways to be unreadable, and both are pinned.
#
# It prints nothing.
OCMUTE="$TMP/ocmute"; mkdir -p "$OCMUTE"
printf '#!/bin/sh\nexit 0\n' > "$OCMUTE/opencode"; chmod +x "$OCMUTE/opencode"
box ocmute
srv
ROOST_SOCKET="$B/sock/roost" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" apply >/dev/null 2>&1
PATH="$OCMUTE:$PATH" ROOST_SOCKET="$B/sock/roost" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" apply >/dev/null 2>&1
g show-environment -g OPENCODE_CONFIG_DIR >/dev/null 2>&1
assert_eq "$?" "1" "an opencode that prints no version: apply does not set OPENCODE_CONFIG_DIR, and removes the one it set under 1.x"
assert_eq "$(g show-options -gqv @roost-wiring-active)" "on" "an opencode that prints no version: the server is still marked wired"

# It never answers. `apply` runs while a roost server is starting, so before
# the bound this was a roost that never started (found in review of #153).
# The stub records its pid and then sleeps for ten minutes; apply has to come
# back anyway, the variable has to stay unset, and the stub has to be DEAD
# afterwards — a bound that returns and leaves the process running has only
# moved the problem.
#
# The clock is perl's, not a count of sleeps: a loaded runner undercounts a
# loop. The limit is 20 s against a 6 s worst case, so a slow CI machine does
# not turn a correct bound into a red test.
OCHANG="$TMP/ochang"; mkdir -p "$OCHANG"
printf '#!/bin/sh\necho $$ > "%s/pid"\nexec sleep 600\n' "$OCHANG" > "$OCHANG/opencode"; chmod +x "$OCHANG/opencode"
box ochang
srv
t0="$(perl -MTime::HiRes=time -e 'printf "%.0f", time')"
PATH="$OCHANG:$PATH" ROOST_SOCKET="$B/sock/roost" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" apply >/dev/null 2>&1
t1="$(perl -MTime::HiRes=time -e 'printf "%.0f", time')"
[ "$((t1 - t0))" -lt 20 ]
assert_true $? "an opencode that never answers: apply still returns (took $((t1 - t0))s, limit 20)"
[ "$((t1 - t0))" -ge 4 ]
assert_true $? "…and it did wait for the bound first, so the stub really was hanging (took $((t1 - t0))s)"
g show-environment -g OPENCODE_CONFIG_DIR >/dev/null 2>&1
assert_eq "$?" "1" "an opencode that never answers: apply does not set OPENCODE_CONFIG_DIR"
assert_eq "$(g show-options -gqv @roost-wiring-active)" "on" "an opencode that never answers: the rest of the wiring is still applied"
hpid="$(cat "$OCHANG/pid" 2>/dev/null)"
[ -n "$hpid" ]; assert_true $? "the hanging stub was started (it recorded its pid)"
sleep 2
kill -0 "$hpid" 2>/dev/null
assert_eq "$?" "1" "an opencode that never answers: the process is killed, not left running"

# =============================================================================
printf '\n== @roost-wiring-enabled off and the wiring.off marker stop apply entirely ==\n'
box cfgoff
srv
g set-option -g @roost-wiring-enabled off
ROOST_SOCKET="$B/sock/roost" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" apply >/dev/null 2>&1
[ ! -e "$B/xdg/roost/wiring" ]; assert_true $? "@roost-wiring-enabled off: apply writes nothing"
assert_eq "$(g show-options -gqv default-command)" "" "@roost-wiring-enabled off: no default-command — today's behaviour"
g show-environment -g OPENCODE_CONFIG_DIR >/dev/null 2>&1; assert_eq "$?" "1" "@roost-wiring-enabled off: no OPENCODE_CONFIG_DIR"

box marker
srv
mkdir -p "$B/xdg/roost"; : > "$B/xdg/roost/wiring.off"
ROOST_SOCKET="$B/sock/roost" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" apply >/dev/null 2>&1
[ ! -e "$B/xdg/roost/wiring" ]; assert_true $? "wiring.off marker: apply writes nothing"
assert_eq "$(g show-options -gqv default-command)" "" "wiring.off marker: no default-command"

# =============================================================================
printf '\n== the shim: scope, recursion, and the per-run bypass ==\n'
box shim
W="$(wdir_of "$B/xdg")"
mkdir -p "$W/claude"; echo '{"hooks":{}}' > "$W/claude/settings.json"
set_ok="--settings $W/claude/settings.json"
P="$HERE/shims:$B/real:/usr/bin:/bin"

assert_eq "$(shim_run PATH="$P" TMUX="/x/roost,1,0" ROOST_WIRING_DIR="$W" -- -p hi)" "REAL $set_ok -p hi" \
  "inside a roost server the shim adds --settings"
assert_eq "$(shim_run PATH="$P" ROOST_WIRING_DIR="$W" -- -p hi)" "REAL -p hi" "outside tmux the argv is untouched"
assert_eq "$(shim_run PATH="$P" TMUX="/x/default,1,0" ROOST_WIRING_DIR="$W" -- -p hi)" "REAL -p hi" \
  "inside some other tmux server the argv is untouched"
assert_eq "$(shim_run PATH="$P" TMUX="/x/roost,1,0" ROOST_WIRING_DIR="$W" ROOST_NO_SHIM=1 -- -p hi)" "REAL -p hi" \
  "ROOST_NO_SHIM=1 runs the real claude with no roost settings"
assert_eq "$(shim_run PATH="$P" TMUX="/x/roost,1,0" ROOST_WIRING_DIR="$W" ROOST_NO_SHIM= -- -p hi)" "REAL $set_ok -p hi" \
  "an EMPTY ROOST_NO_SHIM is not a request to bypass"
assert_eq "$(shim_run PATH="$HERE/shims:$HERE/shims:$B/real:/usr/bin:/bin" TMUX="/x/roost,1,0" ROOST_WIRING_DIR="$W" -- hi)" \
  "REAL $set_ok hi" "the shim directory twice on PATH: no recursion, one --settings"
out="$(shim_run PATH="$HERE/shims:/usr/bin:/bin" TMUX="/x/roost,1,0" ROOST_WIRING_DIR="$W" -- hi; echo "rc=$?")"
assert_contains "$out" "roost: no claude found on PATH after roost's shim" "no real claude on PATH: the shim says so"
assert_contains "$out" "rc=127" "no real claude on PATH: exit 127, never a loop"
assert_eq "$(shim_run PATH="$P" TMUX="/x/roost,1,0" -- hi)" "REAL hi" \
  "no ROOST_WIRING_DIR: argv untouched — the shim never guesses a shared directory"
rm "$W/claude/settings.json"
assert_eq "$(shim_run PATH="$P" TMUX="/x/roost,1,0" ROOST_WIRING_DIR="$W" -- hi)" "REAL hi" "settings file missing: argv untouched"
echo '{"hooks":{}}' > "$W/claude/settings.json"

# =============================================================================
printf '\n== the shim: the server switch, read through ROOST_TMUX ==\n'
srv
S="$B/sock/roost"
g set-option -g @roost-wiring-enabled off
assert_eq "$(shim_run PATH="$HERE/shims:$B/real:$(dirname "$TMUXBIN"):/usr/bin:/bin" TMUX="$S,1,0" ROOST_WIRING_DIR="$W" -- hi)" "REAL hi" \
  "@roost-wiring-enabled off: the shim runs the real claude with no settings"
PNT="$HERE/shims:$B/real:$NOTMUX_BIN"
# The positive control: what `command -v tmux` PRINTS on that PATH, not its
# exit status — a missing command is status 1 in bash and 127 in dash, which
# is /bin/sh on Debian and Ubuntu.
assert_eq "$(env -i PATH="$PNT" /bin/sh -c 'command -v tmux' 2>/dev/null)" "" \
  "the curated no-tmux PATH really has no tmux on it (on Linux too, where tmux is in /usr/bin)"
assert_eq "$(shim_run PATH="$PNT" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN" ROOST_WIRING_DIR="$W" -- hi)" "REAL hi" \
  "the switch is read through ROOST_TMUX when tmux is not on the pane's PATH"
g set-option -gu @roost-wiring-enabled
assert_eq "$(shim_run PATH="$P" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN" ROOST_WIRING_DIR="$W" -- hi)" "REAL $set_ok hi" \
  "switch cleared: --settings again"

# =============================================================================
printf '\n== panes: the first pane, default-command and spawn all put the shim first ==\n'
box panes
# A stand-in login shell: tmux runs default-command through it with -c, and
# roost-pane-shell execs it with -l. The -l call records, per pane, what claude
# resolves to, then waits.
cat > "$B/recsh" <<EOF
#!/bin/sh
case "\$1" in
  -c) exec /bin/sh -c "\$2" ;;
  -l) printf '%s\n' "\$(command -v claude)" > "$B/out/login-\$TMUX_PANE"; exec sleep 600 ;;
esac
exec /bin/sh "\$@"
EOF
chmod +x "$B/recsh"
S="$B/sock/roost"
PATH_BOX="$B/real:/usr/bin:/bin:$(dirname "$TMUXBIN")"
env PATH="$PATH_BOX" SHELL="$B/recsh" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" ROOST_SOCKET="$S" \
  "$ROOST" spawn first 'sleep 600' >/dev/null 2>&1
assert_eq "$(tmux -S "$S" show-options -gqv @roost-wiring-active)" "on" "a server started by roost spawn is wired"
# The first pane of the first session: created by ensure_session's new-session,
# BEFORE apply ran, and the pane `roost up` attaches a human to.
first="$(tmux -S "$S" list-panes -t main:1 -F '#{pane_id}' | head -1)"
for _ in $(seq 1 40); do [ -s "$B/out/login-$first" ] && break; sleep 0.1; done
assert_eq "$(cat "$B/out/login-$first" 2>/dev/null)" "$HERE/shims/claude" \
  "the FIRST pane of a server roost started resolves claude to roost's shim"
# A window from a client with no command — the prefix-c shape.
newp="$(env PATH="$PATH_BOX" tmux -S "$S" new-window -P -F '#{pane_id}' -t main: 2>/dev/null)"
for _ in $(seq 1 40); do [ -s "$B/out/login-$newp" ] && break; sleep 0.1; done
assert_eq "$(cat "$B/out/login-$newp" 2>/dev/null)" "$HERE/shims/claude" \
  "a client-created pane with no command resolves claude to roost's shim"
env PATH="$PATH_BOX" SHELL="$B/recsh" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" ROOST_SOCKET="$S" \
  "$ROOST" spawn second "command -v claude > '$B/out/spawn-claude'; sleep 600" >/dev/null 2>&1
for _ in $(seq 1 40); do [ -s "$B/out/spawn-claude" ] && break; sleep 0.1; done
assert_eq "$(cat "$B/out/spawn-claude" 2>/dev/null)" "$HERE/shims/claude" \
  "roost spawn NAME CMD resolves claude to roost's shim"
env PATH="$PATH_BOX" SHELL="$B/recsh" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" ROOST_SOCKET="$S" \
  TMUX_PANE="$first" "$ROOST" split -t "$first" \
  "command -v claude > '$B/out/split-claude'; sleep 600" >/dev/null 2>&1
for _ in $(seq 1 40); do [ -s "$B/out/split-claude" ] && break; sleep 0.1; done
assert_eq "$(cat "$B/out/split-claude" 2>/dev/null)" "$HERE/shims/claude" \
  "roost split CMD resolves claude to roost's shim"
env PATH="$PATH_BOX" SHELL="$B/recsh" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" ROOST_SOCKET="$S" \
  "$ROOST" spawn argv /bin/sh -c "command -v claude > '$B/out/argv-claude'; sleep 600" >/dev/null 2>&1
for _ in $(seq 1 40); do [ -s "$B/out/argv-claude" ] && break; sleep 0.1; done
assert_eq "$(cat "$B/out/argv-claude" 2>/dev/null)" "$HERE/shims/claude" \
  "roost spawn NAME with a multi-word argv still runs it, with the shim first"
# A client whose PATH already starts with the shim directory — an agent in a
# wired pane running `roost spawn` — gets it once, not twice.
env PATH="$HERE/shims:$PATH_BOX" SHELL="$B/recsh" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" ROOST_SOCKET="$S" \
  "$ROOST" spawn nested "printf '%s' \"\$PATH\" > '$B/out/nested-path'; sleep 600" >/dev/null 2>&1
for _ in $(seq 1 40); do [ -s "$B/out/nested-path" ] && break; sleep 0.1; done
assert_eq "$(tr ':' '\n' < "$B/out/nested-path" 2>/dev/null | grep -cxF "$HERE/shims")" "1" \
  "a nested spawn does not put the shim directory on PATH twice"

# =============================================================================
printf '\n== roost wiring off / on, for the server and for one session ==\n'
w() { env HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" PATH="$PATH" ROOST_SOCKET="$S" "$ROOST" wiring "$@" 2>&1; }
tmux -S "$S" new-session -d -s other 'sleep 600'

w off -t other >/dev/null; assert_eq "$?" "0" "roost wiring off -t SESSION exits 0"
assert_eq "$(tmux -S "$S" show-environment -t other ROOST_NO_SHIM 2>/dev/null)" "ROOST_NO_SHIM=1" \
  "off -t SESSION sets ROOST_NO_SHIM in that session's environment"
assert_eq "$(tmux -S "$S" show-environment -t other OPENCODE_CONFIG_DIR 2>/dev/null)" "-OPENCODE_CONFIG_DIR" \
  "off -t SESSION removes OPENCODE_CONFIG_DIR for that session"
tmux -S "$S" show-environment -t main ROOST_NO_SHIM >/dev/null 2>&1
assert_eq "$?" "1" "off -t SESSION leaves other sessions alone"
# A NEW pane in that session, created by a client, really carries the opt-out
# into its environment — which is what the shim reads.
env PATH="$PATH_BOX" tmux -S "$S" new-window -t other: "printf '%s' \"\${ROOST_NO_SHIM:-unset}\" > '$B/out/other-noshim'; sleep 600" 2>/dev/null
for _ in $(seq 1 40); do [ -s "$B/out/other-noshim" ] && break; sleep 0.1; done
assert_eq "$(cat "$B/out/other-noshim" 2>/dev/null)" "1" "a new pane in an opted-out session sees ROOST_NO_SHIM=1"
w on -t other >/dev/null
tmux -S "$S" show-environment -t other ROOST_NO_SHIM >/dev/null 2>&1
assert_eq "$?" "1" "on -t SESSION clears ROOST_NO_SHIM there"
tmux -S "$S" show-environment -t other OPENCODE_CONFIG_DIR >/dev/null 2>&1
assert_eq "$?" "1" "on -t SESSION clears the session's OPENCODE_CONFIG_DIR override"

w off >/dev/null; assert_eq "$?" "0" "roost wiring off exits 0"
assert_eq "$(tmux -S "$S" show-options -gqv @roost-wiring-enabled)" "off" "off sets @roost-wiring-enabled off"
assert_eq "$(tmux -S "$S" show-options -gqv default-command)" "" "off removes roost's default-command"
tmux -S "$S" show-environment -g OPENCODE_CONFIG_DIR >/dev/null 2>&1
assert_eq "$?" "1" "off removes roost's OPENCODE_CONFIG_DIR"
env -i PATH="$PATH_BOX" SHELL="$B/recsh" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" ROOST_SOCKET="$S" \
  "$ROOST" spawn third "printf '%s' \"\$PATH\" > '$B/out/off-path'; sleep 600" >/dev/null 2>&1
for _ in $(seq 1 40); do [ -e "$B/out/off-path" ] && break; sleep 0.1; done
case "$(cat "$B/out/off-path" 2>/dev/null)" in *"$HERE/shims"*) r=1 ;; '') r=2 ;; *) r=0 ;; esac
assert_eq "$r" "0" "while off, roost spawn does not put the shim on PATH"

out="$(w on -t other)"
assert_contains "$out" "wiring is off for this server" "on -t SESSION while the server is off says it is still off"
tmux -S "$S" set-environment -g ROOST_NO_SHIM 1
w on >/dev/null; assert_eq "$?" "0" "roost wiring on exits 0"
tmux -S "$S" show-environment -g ROOST_NO_SHIM >/dev/null 2>&1
assert_eq "$?" "1" "server-wide on clears a global ROOST_NO_SHIM the server was started with"
tmux -S "$S" show-options -gq @roost-wiring-enabled | grep -q .
assert_eq "$?" "1" "on clears @roost-wiring-enabled"
assert_contains "$(tmux -S "$S" show-options -gqv default-command)" "roost-pane-shell" "on restores default-command"
assert_eq "$(tmux -S "$S" show-environment -g OPENCODE_CONFIG_DIR 2>/dev/null)" \
  "OPENCODE_CONFIG_DIR=$(wdir_of "$B/xdg")/opencode" "on restores OPENCODE_CONFIG_DIR"

# =============================================================================
printf '\n== roost wiring remove, then on ==\n'
w remove >"$B/out/remove"; assert_eq "$?" "0" "roost wiring remove exits 0"
[ ! -e "$B/xdg/roost/wiring" ]; assert_true $? "remove deletes the wiring directory"
[ -e "$B/xdg/roost/wiring.off" ]; assert_true $? "remove writes the wiring.off marker"
assert_eq "$(tmux -S "$S" show-options -gqv default-command)" "" "remove turns the running server off too"
mkdir -p "$B/xdg/roost"; echo "# the user's own conf" > "$B/xdg/roost/roost.conf"
w remove >/dev/null
assert_eq "$(cat "$B/xdg/roost/roost.conf")" "# the user's own conf" "remove never touches the user's roost.conf"
w on >/dev/null
[ ! -e "$B/xdg/roost/wiring.off" ]; assert_true $? "on after remove deletes the marker"
[ -f "$(settings_of "$B/xdg")" ]; assert_true $? "on after remove regenerates the settings file"

# =============================================================================
printf '\n== a checkout path with a space ==\n'
# Its own box, AFTER the off/on and remove sections: those keep using the
# panes box's $B and $S, and a `box` call in the middle of them re-pointed $B
# at this one.
box spacepath
cat > "$B/recsh" <<EOF
#!/bin/sh
case "\$1" in
  -c) exec /bin/sh -c "\$2" ;;
  -l) printf '%s\n' "\$(command -v claude)" > "$B/out/login-\$TMUX_PANE"; exec sleep 600 ;;
esac
exec /bin/sh "\$@"
EOF
chmod +x "$B/recsh"
CP="$B/with space/roost"
mkdir -p "$CP"
( cd "$HERE" && tar cf - --exclude=.git --exclude=site --exclude=.claude . ) | ( cd "$CP" && tar xf - )
# Resolved, as roost-wiring resolves its own checkout: /tmp is /private/tmp
# on macOS.
CP="$(cd -P "$CP" && pwd)"
env PATH="$B/real:/usr/bin:/bin:$(dirname "$TMUXBIN")" SHELL="$B/recsh" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" \
  ROOST_SOCKET="$B/sock/roost" "$CP/bin/roost" spawn first 'sleep 600' >/dev/null 2>&1
assert_eq "$(g show-options -gqv default-command)" "'$CP/scripts/roost-pane-shell'" \
  "a checkout path with a space is written as one single-quoted default-command"
sp_first="$(g list-panes -t main:1 -F '#{pane_id}' | head -1)"
for _ in $(seq 1 40); do [ -s "$B/out/login-$sp_first" ] && break; sleep 0.1; done
assert_eq "$(cat "$B/out/login-$sp_first" 2>/dev/null)" "$CP/shims/claude" \
  "with a space in the checkout path, the first pane still resolves claude to that checkout's shim"

# =============================================================================
printf '\n== doctor: a row for every wiring state ==\n'
box doc
srv
S="$B/sock/roost"
doc() { env -i PATH="$1" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" CLAUDE_CONFIG_DIR="$B/home/.claude" CLAUDE_SETTINGS="$B/home/.claude/settings.json" \
  COPILOT_HOME="$B/home/.copilot" PI_CODING_AGENT_DIR="$B/home/.pi/agent" CODEX_HOME="$B/home/.codex" \
  ROOST_CONFIG_SOCK=/nonexistent ROOST_NOTIFY_SOCK=/nonexistent "${@:2}" "$HERE/scripts/roost-doctor" 2>&1; }
# The 1.x stub goes on this PATH too. `doc` starts doctor under `env -i`, so
# the stub exported at the top of this file does not reach it, and the
# directory that holds tmux is very often the one that holds a real opencode
# (Homebrew puts both in one bin). Without the stub every doctor row below
# would run that binary for its version.
DP="$HERE/shims:$B/real:$OC1STUB:$(dirname "$TMUXBIN"):/usr/bin:/bin"
NOTMUX="$HERE/shims:$B/real:$NOTMUX_BIN"
# Both halves, so the empty answer below cannot come from a probe that failed
# to run at all: the same probe on a PATH that DOES hold tmux has to find it.
assert_eq "$(env -i PATH="$DP" /bin/sh -c 'command -v tmux' 2>/dev/null)" "$TMUXBIN" \
  "the tmux probe finds tmux on a PATH that holds it (the control for the next check)"
assert_eq "$(env -i PATH="$NOTMUX" /bin/sh -c 'command -v tmux' 2>/dev/null)" "" \
  "doctor's no-tmux PATH really has no tmux on it"
W="$(wdir_of "$B/xdg")"
ROOST_SOCKET="$S" HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" apply >/dev/null 2>&1

out="$(doc "$DP" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN" ROOST_WIRING_DIR="$W")"
assert_contains "$out" "✓ claude in this pane runs through roost's shim" "doctor: on, shim first → ok"
out="$(doc "$B/real:$(dirname "$TMUXBIN"):/usr/bin:/bin" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN" ROOST_WIRING_DIR="$W")"
assert_contains "$out" "! claude in this pane resolves to $B/real/claude, not roost's shim" "doctor: on, shim bypassed → warn with the path that won"
# The codex row (#145): asked only when a real codex is installed. A fake one
# in its own directory, so the claude rows above keep their PATHs.
mkdir -p "$B/cxreal"; printf '#!/bin/sh\nexit 0\n' > "$B/cxreal/codex"; chmod +x "$B/cxreal/codex"
out="$(doc "$HERE/shims:$B/cxreal:$B/real:$OC1STUB:$(dirname "$TMUXBIN"):/usr/bin:/bin" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN" ROOST_WIRING_DIR="$W")"
assert_contains "$out" "✓ codex in this pane runs through roost's shim" "doctor: codex resolves to roost's shim → ok"
assert_lacks "$out" "starts with --no-daemon" \
  "doctor: ...and the ✓ does not promise --no-daemon (the shim passes an older codex through)"
out="$(doc "$B/cxreal:$HERE/shims:$B/real:$OC1STUB:$(dirname "$TMUXBIN"):/usr/bin:/bin" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN" ROOST_WIRING_DIR="$W")"
assert_contains "$out" "! codex in this pane resolves to $B/cxreal/codex, not roost's shim — it uses codex's shared server" \
  "doctor: a codex ahead of the shim (a login shell's Homebrew line) → warn with the path that won"
assert_contains "$out" "start codex with --no-daemon" "doctor: ...and the warning says how to fix it"
out="$(doc "$HERE/shims:$B/cxreal:$B/real:$OC1STUB:$(dirname "$TMUXBIN"):/usr/bin:/bin" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN" ROOST_NO_SHIM=1 ROOST_WIRING_DIR="$W")"
assert_contains "$out" "· ROOST_NO_SHIM is set here — a codex started from this shell uses codex's shared server" \
  "doctor: codex through the shim but ROOST_NO_SHIM set → a note that it uses the shared server"
assert_lacks "$out" "✓ codex in this pane runs through roost's shim" "doctor: ...and no ✓ for the codex shim then"
# No real codex: tmux's own directory is left off, because Homebrew keeps a
# real codex beside tmux; doctor reads the switch through ROOST_TMUX.
out="$(doc "$HERE/shims:$B/real:$OC1STUB:/usr/bin:/bin" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN" ROOST_WIRING_DIR="$W")"
assert_eq "$(env -i PATH="$HERE/shims:$B/real:$OC1STUB:/usr/bin:/bin" /bin/sh -c '. "$1"; roost_which codex' _ "$HERE/scripts/lib/roost-have.sh")" "" \
  "the no-codex PATH really has no real codex on it (the control for the next check)"
assert_lacks "$out" "codex in this pane" "doctor: no real codex installed → no codex shim row"
out="$(doc "$DP" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN" ROOST_NO_SHIM=1 ROOST_WIRING_DIR="$W")"
assert_contains "$out" "· ROOST_NO_SHIM is set here" "doctor: ROOST_NO_SHIM → info"
assert_lacks "$out" "claude in this pane runs through roost's shim" "doctor: with ROOST_NO_SHIM set, no ✓ says the shim adds roost's hooks"
out="$(doc "$DP" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN")"
assert_contains "$out" "! this pane has no ROOST_WIRING_DIR" "doctor: a pane opened before wiring was on → warn, open a new pane"
assert_lacks "$out" "claude in this pane runs through roost's shim" "doctor: no ✓ for a pane whose shim has no settings to add"
out="$(doc "$NOTMUX" TMUX="$S,1,0" ROOST_WIRING_DIR="$W")"
assert_contains "$out" "! the claude shim cannot read the server switch here" "doctor: no ROOST_TMUX and no tmux on PATH → warn"
out="$(doc "$DP" TMUX="$S,1,0" ROOST_WIRING_DIR="$W")"
assert_lacks "$out" "cannot read the server switch" "doctor: no ROOST_TMUX but tmux on PATH → no warning, the shim reads it"
mv "$W/claude/settings.json" "$B/out/held"
out="$(doc "$DP" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN" ROOST_WIRING_DIR="$W")"
assert_contains "$out" "! wiring is on but" "doctor: settings file missing → warn"
mv "$B/out/held" "$W/claude/settings.json"
out="$(doc "$DP" OPENCODE_CONFIG_DIR=/users/own/dir)"
assert_contains "$out" "· OPENCODE_CONFIG_DIR is /users/own/dir, not roost's" "doctor: a user OPENCODE_CONFIG_DIR → info"
out="$(doc "$DP" OPENCODE_CONFIG_DIR="$W/opencode")"
assert_lacks "$out" "OPENCODE_CONFIG_DIR is" "doctor: roost's own OPENCODE_CONFIG_DIR → no note"
# opencode 2 in a pane that still has roost's OPENCODE_CONFIG_DIR (#154). What
# doctor says about NEW panes follows the wiring state, and it needs a real
# server to have one. On: `roost wiring on` is the command that clears it.
out="$(doc "$OC2STUB:$DP" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN" ROOST_WIRING_DIR="$W" OPENCODE_CONFIG_DIR="$W/opencode")"
assert_contains "$out" "INSTEAD of your own configuration" "doctor, opencode 2, wiring on: the pane's OPENCODE_CONFIG_DIR is reported"
assert_contains "$out" "For new panes run: roost wiring on" "doctor, opencode 2, wiring on: new panes are fixed by roost wiring on"
out="$(doc "$DP" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN" ROOST_WIRING_DIR="$W" OPENCODE_CONFIG_DIR="$W/opencode")"
assert_lacks "$out" "INSTEAD of your own configuration" "doctor, opencode 1.x, same pane: no warning (the control)"
g set-option -g @roost-wiring-enabled off
# Off: the user switched wiring off, and `off` already unset the variable on
# the server. Sending them to `roost wiring on` would turn claude's wiring
# back on to fix something that is not broken (found in review of #153).
out="$(doc "$OC2STUB:$DP" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN" OPENCODE_CONFIG_DIR="$W/opencode")"
assert_contains "$out" "New panes already start without it" "doctor, opencode 2, wiring off: says new panes are already fine"
assert_lacks "$out" "new panes run: roost wiring on" "doctor, opencode 2, wiring off: does not send the user to roost wiring on"
out="$(doc "$DP" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN")"
assert_contains "$out" "· wiring is off for this roost server" "doctor: server switch off → info"
out="$(doc "$NOTMUX" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN")"
assert_contains "$out" "· wiring is off for this roost server" "doctor reads the switch through ROOST_TMUX, as the shim does"
g set-option -gu @roost-wiring-enabled
: > "$B/xdg/roost/wiring.off"
out="$(doc "$DP" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN")"
assert_contains "$out" "· wiring is removed" "doctor: wiring.off marker → info"
rm "$B/xdg/roost/wiring.off"
install_claude
out="$(doc "$DP" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN" ROOST_WIRING_DIR="$W")"
assert_contains "$out" "✓ the global Claude hooks and roost's wiring name the same commands, so each hook runs once" \
  "doctor: global install for the server's checkout → ok, runs once"
out="$(doc "$DP")"
assert_contains "$out" "· not inside a roost pane — the claude shim check was skipped" "doctor: outside roost → info"
assert_lacks "$out" "runs once" "doctor outside roost claims nothing about hooks running once"
cp "$W/claude/settings.json" "$B/out/gen-held"
sed -i.bak "s#$HERE/scripts/#/other/checkout/scripts/#g" "$W/claude/settings.json"
out="$(doc "$DP" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN" ROOST_WIRING_DIR="$W")"
assert_contains "$out" "! the global Claude hooks name a different checkout than this server's wiring" \
  "doctor compares the global install with the server's generated file, not with doctor's own checkout"
cp "$B/out/gen-held" "$W/claude/settings.json"
sed -i.bak "s#$HERE/scripts/#/some/other/checkout/scripts/#g" "$B/home/.claude/settings.json"
out="$(doc "$DP" TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN" ROOST_WIRING_DIR="$W")"
assert_contains "$out" "! the global Claude hooks name a different checkout than this server's wiring, so every roost hook runs twice" \
  "doctor: global install for another checkout → warn, runs twice"
out="$(doc "$DP")"
assert_lacks "$out" "runs twice" "doctor outside roost claims nothing about hooks running twice"
# A roost server that was never wired.
mkdir -p "$B/sockU"
tmux -S "$B/sockU/roost" -f /dev/null new-session -d -s main 'sleep 600'
out="$(doc "$DP" TMUX="$B/sockU/roost,1,0" ROOST_TMUX="$TMUXBIN")"
assert_contains "$out" "· this roost server is not wired" "doctor: a roost server that was never wired → info, not 'wiring is on'"
assert_lacks "$out" "wiring is on but" "doctor does not claim wiring is on for a server that was never wired"
tmux -S "$B/sockU/roost" kill-server 2>/dev/null

# =============================================================================
printf '\n== a -L roost socket, by name ==\n'
# tmux takes -L for a socket NAME and resolves it under TMUX_TMPDIR; the real
# user's socket is the name `roost`, so the name form has to be exercised. The
# guard and the throwaway TMUX_TMPDIR are mandatory (AGENTS.md §2): with
# TMUX_TMPDIR unset, `-L roost` IS the live server. Every command below that
# names the socket uses the resolved PATH with -S, never -L, except the one
# roost-wiring call whose subject is the name form.
box lroost
LTMP="$(mktemp -d /tmp/amx.XXXX)"
export TMUX_TMPDIR="$LTMP"
roost_test_tmux_named_guard
LSOCK="$LTMP/tmux-$(id -u)/roost"
tmux -L roost -f /dev/null new-session -d -s main 'sleep 600'
[ -S "$LSOCK" ]; assert_true $? "the -L roost test server landed in the throwaway TMUX_TMPDIR"
ROOST_SOCKET=roost HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" apply >/dev/null 2>&1
assert_eq "$(tmux -S "$LSOCK" show-options -gqv @roost-wiring-active)" "on" "a -L roost server (by name) is wired"
ROOST_SOCKET=roost HOME="$B/home" XDG_CONFIG_HOME="$B/xdg" "$WIRING" off >/dev/null 2>&1
assert_eq "$(tmux -S "$LSOCK" show-options -gqv @roost-wiring-enabled)" "off" "roost wiring off reaches a -L roost server by name"
tmux -S "$LSOCK" kill-server 2>/dev/null
unset TMUX_TMPDIR
rm -rf "$LTMP"

# =============================================================================
printf '\n== the opencode shim: mini is refused in a roost pane, nothing else is touched ==\n'
# shims/opencode exists because `opencode mini` does not load terminal-side
# plugins, so roost's opencode 2 adapter never runs there and the pane never
# badges (measured on 2.1.3; scripts/lib/roost-have.sh). Every `opencode` here
# is a fake that prints the argv it got, like the fake claude above.
box ocshim
printf '#!/bin/sh\nprintf "REAL"; for a in "$@"; do printf " %%s" "$a"; done; printf "\\n"\n' > "$B/real/opencode"
chmod +x "$B/real/opencode"
P="$HERE/shims:$B/real:/usr/bin:/bin"
OCSHIM="$HERE/shims/opencode"
in_roost="TMUX=/x/roost,1,0"

out="$(SHIM="$OCSHIM" shim_run PATH="$P" "$in_roost" -- mini; echo "rc=$?")"
assert_contains "$out" "roost: opencode mini does not report to roost yet" "in a roost pane, opencode mini is refused with roost's reason"
assert_contains "$out" "ROOST_ALLOW_MINI=1 opencode mini" "the refusal names the way past it"
assert_contains "$out" "rc=2" "the refusal exits 2 — not 127, which would read as opencode missing"
assert_lacks "$out" "REAL" "a refused mini never starts the real opencode"
out="$(SHIM="$OCSHIM" shim_run PATH="$P" "$in_roost" -- mini --standalone -c; echo "rc=$?")"
assert_contains "$out" "rc=2" "mini with its own flags after it is refused too"
out="$(SHIM="$OCSHIM" shim_run PATH="$P" "$in_roost" -- --log-level debug mini; echo "rc=$?")"
assert_contains "$out" "rc=2" "a global flag's VALUE before mini does not hide it"

assert_eq "$(SHIM="$OCSHIM" shim_run PATH="$P" "$in_roost" -- -c --prompt hi)" "REAL -c --prompt hi" \
  "plain opencode in a roost pane: the argv is handed over exactly"
assert_eq "$(SHIM="$OCSHIM" shim_run PATH="$P" "$in_roost" --)" "REAL" "bare opencode in a roost pane runs"
assert_eq "$(SHIM="$OCSHIM" shim_run PATH="$P" "$in_roost" -- run mini)" "REAL run mini" \
  "mini as an argument of another subcommand is not mini"
assert_eq "$(SHIM="$OCSHIM" shim_run PATH="$P" "$in_roost" -- -s mini)" "REAL -s mini" \
  "a session NAMED mini is not mini"
assert_eq "$(SHIM="$OCSHIM" shim_run PATH="$P" "$in_roost" -- --prompt mini)" "REAL --prompt mini" \
  "a prompt that says mini is not mini"
assert_eq "$(SHIM="$OCSHIM" shim_run PATH="$P" "$in_roost" -- -- mini)" "REAL -- mini" "nothing after -- is looked at"
assert_eq "$(SHIM="$OCSHIM" shim_run PATH="$P" "$in_roost" -- --version)" "REAL --version" \
  "opencode --version passes through, which roost's version probe relies on"

assert_eq "$(SHIM="$OCSHIM" shim_run PATH="$P" -- mini)" "REAL mini" "outside tmux, mini runs"
assert_eq "$(SHIM="$OCSHIM" shim_run PATH="$P" TMUX="/x/default,1,0" -- mini)" "REAL mini" \
  "inside some other tmux server, mini runs"
assert_eq "$(SHIM="$OCSHIM" shim_run PATH="$P" "$in_roost" ROOST_ALLOW_MINI=1 -- mini)" "REAL mini" \
  "ROOST_ALLOW_MINI=1 runs mini anyway"
out="$(SHIM="$OCSHIM" shim_run PATH="$P" "$in_roost" ROOST_ALLOW_MINI= -- mini; echo "rc=$?")"
assert_contains "$out" "rc=2" "an EMPTY ROOST_ALLOW_MINI is not a request"
assert_eq "$(SHIM="$OCSHIM" shim_run PATH="$P" "$in_roost" ROOST_NO_SHIM=1 -- mini)" "REAL mini" \
  "ROOST_NO_SHIM=1 runs mini, as it bypasses the claude shim"

# The server switch. A live server whose socket ends in /roost: off lets mini
# through; on (the default, unset) keeps the refusal. The fake TMUX above names
# no server at all, which is the "cannot read the switch" case — refused.
srv
assert_eq "$(SHIM="$OCSHIM" shim_run PATH="$P" TMUX="$B/sock/roost,1,0" ROOST_TMUX="$TMUXBIN" -- mini; echo "rc=$?")" \
  "$(printf 'roost: opencode mini does not report to roost yet — this pane would show no badge, and roost read and roost wait-done could not see its turns.\nroost: run plain opencode instead (the full interface badges).\nroost: to run mini anyway, with no badge: ROOST_ALLOW_MINI=1 opencode mini\nrc=2')" \
  "a live roost server with wiring on: refused, the whole message on stderr"
g set-option -g @roost-wiring-enabled off
assert_eq "$(SHIM="$OCSHIM" shim_run PATH="$P" TMUX="$B/sock/roost,1,0" ROOST_TMUX="$TMUXBIN" -- mini)" "REAL mini" \
  "roost wiring off on the server: mini runs"
g kill-server 2>/dev/null

assert_eq "$(SHIM="$OCSHIM" shim_run PATH="$HERE/shims:$HERE/shims:$B/real:/usr/bin:/bin" "$in_roost" -- -c)" "REAL -c" \
  "the shim directory twice on PATH: no recursion"
out="$(SHIM="$OCSHIM" shim_run PATH="$HERE/shims:/usr/bin:/bin" "$in_roost" -- -c; echo "rc=$?")"
assert_contains "$out" "roost: no opencode found on PATH after roost's shim" "no real opencode on PATH: the shim says so"
assert_contains "$out" "rc=127" "no real opencode on PATH: exit 127, never a loop"

# A broken lib must never stop opencode starting. dash, /bin/sh on Ubuntu,
# exits at a `.` of a file with a syntax error and skips the `||` after it, so
# the shim is run under dash here when the machine has one (macOS and Ubuntu
# both do), and under its own /bin/sh otherwise.
OCB="$B/ocbroken"; mkdir -p "$OCB/shims" "$OCB/scripts/lib"
: > "$OCB/shims/.roost-shim"
if [ -x /bin/dash ]; then
  sed '1s|.*|#!/bin/dash|' "$OCSHIM" > "$OCB/shims/opencode"
else
  cp "$OCSHIM" "$OCB/shims/opencode"
fi
chmod +x "$OCB/shims/opencode"
printf 'roost_which() {\nif then fi\n' > "$OCB/scripts/lib/roost-have.sh"
out="$(SHIM="$OCB/shims/opencode" shim_run PATH="$OCB/shims:$B/real:/usr/bin:/bin" "$in_roost" -- -c --prompt hi; echo "rc=$?")"
assert_contains "$out" "REAL -c --prompt hi" "a lib with a syntax error: the shim still runs the real opencode"
assert_contains "$out" "rc=0" "...and exits as the real opencode did"

# =============================================================================
printf '\n== roost_have: roost'"'"'s own shims are not an installed harness ==\n'
# The side effect a shim named opencode would have had without this: in a
# roost pane `command -v opencode` finds the shim, so a machine with NO
# opencode reads as having one. Each case runs the lib in a clean bash with
# exactly the PATH named. The control is `command -v`, which must still find
# the shim — or these cases prove nothing about the helper.
lib_q() { env -i PATH="$1" /bin/bash -c ". '$HERE/scripts/lib/roost-opencode.sh'; $2" 2>&1; }
NOOC="$HERE/shims:/usr/bin:/bin"
assert_eq "$(lib_q "$NOOC" 'command -v opencode')" "$HERE/shims/opencode" \
  "control: with only roost's shims, command -v opencode finds the shim"
assert_eq "$(lib_q "$NOOC" 'roost_have opencode; echo $?')" "1" "roost_have opencode: no, with only roost's shim on PATH"
assert_eq "$(lib_q "$NOOC" 'roost_have claude; echo $?')" "1" "roost_have claude: no, with only roost's shim on PATH"
assert_eq "$(lib_q "$HERE/shims:$B/real:/usr/bin:/bin" 'roost_which opencode')" "$B/real/opencode" \
  "roost_which opencode names the real one behind the shim"
assert_eq "$(lib_q "$NOOC" 'v=$(roost_opencode_version); echo "[$v]"')" "[]" \
  "no real opencode: the version probe reads nothing, not the shim's error"
assert_eq "$(lib_q "$NOOC" 'roost_opencode_takes_config_dir; echo $?')" "0" \
  "no real opencode: wiring still reads it as absent (safe), not as an unreadable one"
assert_eq "$(lib_q "$HERE/shims:$OC2STUB:/usr/bin:/bin" 'roost_opencode_version')" "2.0.20" \
  "a real opencode behind the shim: the probe asks the real one"
assert_eq "$(lib_q "$NOOC" 'set -f; roost_have opencode; case $- in *f*) echo kept;; *) echo lost;; esac')" "kept" \
  "roost_which leaves a caller's noglob on"
assert_eq "$(lib_q "$NOOC" 'roost_have opencode; case $- in *f*) echo on;; *) echo off;; esac')" "off" \
  "roost_which turns its own noglob back off"

# =============================================================================
printf '\n== sandbox ==\n'
leaks="$(find "$CANARY" -mindepth 1 2>/dev/null | sort)"
assert_eq "$leaks" "" "nothing in this file wrote to the canary homes"
