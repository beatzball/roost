#!/usr/bin/env bash
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
DOC="$HERE/scripts/roost-doctor"

# roost-doctor now reads the saved glyph config, which means it can also
# reach through roost_opt/roost_cfg_tmux to a LIVE server — and with
# ROOST_CONFIG_SOCK unset, that defaults to `-L roost`, the developer's real,
# possibly-live roost server. It also shells out to roost-notify --which for
# the notify-backend line, which falls back through $TMUX and then to that
# same `-L roost` when ROOST_NOTIFY_SOCK is unset. Pin all three to isolated,
# inert values for every invocation in this file, not just the ones that
# exercise the new check: a real ~/.config/roost/roost.conf existing on the
# machine running this suite must never leak in, and this suite must never
# contact -L roost.
export ROOST_CONFIG_SOCK="/nonexistent/roost-doctor-test-sock"
export ROOST_NOTIFY_SOCK="/nonexistent/roost-doctor-test-sock"
# And a fourth way in, which the three above did not close. doctor's wiring
# rows decide "inside a roost pane" from $TMUX alone, and then ask THAT server
# for @roost-wiring-enabled and @roost-wiring-active. Run from a pane of the
# developer's live roost, every doctor in this file therefore read two options
# from the live server and reported its wiring state — "on" there, "not inside
# a roost pane" in CI. It only read, so nothing was disturbed, but the header
# above says this suite never contacts -L roost, and it did. It came to light
# when a new assertion about the outside-a-pane wording passed in CI's shape
# and failed inside roost (#153).
#
# Unset, as tests/test-wiring.sh unsets them at its top: every doctor here
# then runs as if started outside tmux, on every machine, which is also the
# only state this file has ever been green in on CI. The wiring rows that need
# a server are in tests/test-wiring.sh, against one it starts itself.
unset TMUX TMUX_PANE ROOST_TMUX ROOST_WIRING_DIR ROOST_NO_SHIM OPENCODE_CONFIG_DIR
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# doctor reports on files it finds relative to the CWD as well as to $HOME:
# $PWD/.claude/settings.json, and -- inside a git repository -- the MAIN
# checkout's .claude/settings.local.json, resolved through the linked worktree
# this suite is normally run from. Measured with a `grep` shim logging its
# arguments: run from this checkout with $HOME pointed at a directory that
# does not exist, the one and only file doctor opened was the developer's own
# .claude/settings.local.json in the primary checkout. That file is gitignored
# and is nobody's fixture, and the day it comes to contain the string
# amux-agent-state the three "doctor is silent" cases below start failing on
# that machine and nowhere else. So the whole file runs from an empty scratch
# directory instead; the three cases whose subject IS the cwd cd for
# themselves, in a subshell, and are unaffected.
cd "$TMP"

# --- the sandbox canary -----------------------------------------------------
# Every home `roost doctor` can be steered by, exported here at one directory
# nothing may write to, and overridden by run_doctor below on every single
# invocation. Copied from tests/test-install.sh, which grew it after a test
# about a PATH line rewrote the developer's live agent config: one idiom for
# this hazard, not two.
#
# Two differences from that copy, both because doctor only ever READS:
#
#   - HOME is canaried here, where install.sh could not canary it (the
#     installer writes to $HOME as part of its job, so the canary would trip
#     on its own work). Every other path in this table falls back to $HOME
#     when its own variable is unset, so canarying HOME is what turns a
#     forgotten variable into an empty directory under $TMP rather than the
#     real ~/.copilot.
#   - the `find` at the bottom therefore reports nothing today, and that is
#     expected: it is a WRITE detector on a read-only tool. It stays because
#     it costs one line and it fires the day doctor -- or anything a later
#     case runs through this file -- gains a write. The READ half of the same
#     canary is checked at the bottom too, against the log run_doctor keeps.
#
# Measured before the pinning went in, with a wrapper logging every doctor
# invocation's output and $HOME pointed at a seeded decoy home: 57 report
# lines named that home's .copilot, .pi/agent and .codex, while all 81
# assertions in this file stayed green. Green was never the evidence here.
CANARY="$TMP/canary"
export HOME="$CANARY/home"
export XDG_CONFIG_HOME="$CANARY/xdg-config"
export XDG_DATA_HOME="$CANARY/xdg-data"
export COPILOT_HOME="$CANARY/copilot"
export PI_CODING_AGENT_DIR="$CANARY/pi/agent"
export CODEX_HOME="$CANARY/codex"
export CLAUDE_SETTINGS="$CANARY/claude/settings.json"
export CLAUDE_CONFIG_DIR="$CANARY/claude-config"

# --- which opencode this file sees -------------------------------------------
# doctor now asks the opencode on PATH for its version, where it used to ask
# only whether one was there. Left to the machine, every doctor run in this
# file that does not put a stub of its own first executes the REAL binary —
# 45 times a run, counted in review of #153 with a logging stub — and on a
# contributor's machine with opencode 2 that is the real 2.x, held back from
# their data only by the redirect inside roost_opencode_version.
#
# So where the machine HAS an opencode, a stub that prints what 1.x prints goes
# in front of it. Only there: a machine with none keeps none, because "opencode
# is not installed" is a state this file must still be able to be run in, and
# CI is such a machine. Every case that is about a particular version puts its
# own stub ahead of this one. A script that prints the real 1.x version line,
# never a symlink to a real binary.
if command -v opencode >/dev/null 2>&1; then
  OCSTUB="$TMP/oc-stub"
  mkdir -p "$OCSTUB"
  printf '#!/bin/sh\necho "1.18.30"\n' > "$OCSTUB/opencode"; chmod +x "$OCSTUB/opencode"
  PATH="$OCSTUB:$PATH"; export PATH
fi

# What escaped, if anything. -mindepth 1 so the directory itself is never the
# finding, and the whole listing is printed on failure rather than a count --
# which path leaked names the variable that was missed.
canary_leaks() { find "$CANARY" -mindepth 1 2>/dev/null | sort; }

# run_doctor HOME_DIR [VAR=VAL ...] -- one `roost doctor` run with every home
# it can be steered by pinned under HOME_DIR, and the caller's own assignments
# applied on top of those.
#
# The whole set in ONE place, the way tests/test-install.sh's run_install
# holds it, rather than spelled out at each call site where the next case
# added copies whichever three the line above it happened to carry -- which is
# how a third of this file came to pin no HOME at all and report on the
# developer's real ~/.copilot, ~/.pi and ~/.codex. Per AGENTS.md §8 the XDG
# pair is not enough on its own: copilot, pi and codex each read their own
# variable, and claude's names a FILE.
#
# $CLAUDE_SETTINGS is derived from HOME_DIR rather than left to the canary for
# a measured reason: exporting it at the top redirects every case at one
# stroke, and the four stale-hook cases below (which seed
# $HOME/.claude/settings.json and expect doctor to read that) then fail,
# because doctor had been reading somebody else's file the whole time. Both
# halves hold only if the pin follows HOME, which is what this does. The one
# case that deliberately points it elsewhere passes its own value.
#
# Mutation-tested, one variable removed at a time. Dropping COPILOT_HOME,
# PI_CODING_AGENT_DIR, CODEX_HOME, CLAUDE_SETTINGS or XDG_CONFIG_HOME is
# caught: by three or four of the assertions below in each case, and by the
# read check at the bottom of this file in all five. Two are caught by
# nothing, and are here by intent rather than by measurement -- XDG_DATA_HOME,
# which doctor does not read today, and HOME itself, which doctor only ever
# reaches through the five above. Both are what keeps a check added later from
# reporting on a real dotfile directory before anyone notices.
#
# `env` rather than a bare assignment prefix, so a caller can pass VAR=VAL
# arguments of its own and have them win: env applies assignments left to
# right. stderr is merged in, because every call site below asked for it and
# because the log has to hold the whole report, not the half of it doctor
# happened to print on stdout.
run_doctor() { # run_doctor HOME_DIR [VAR=VAL ...]
  local home="$1" out rc; shift
  out="$(env HOME="$home" \
    XDG_CONFIG_HOME="$home/.config" XDG_DATA_HOME="$home/.local/share" \
    COPILOT_HOME="$home/.copilot" PI_CODING_AGENT_DIR="$home/.pi/agent" \
    CODEX_HOME="$home/.codex" CLAUDE_CONFIG_DIR="$home/.claude" CLAUDE_SETTINGS="$home/.claude/settings.json" \
    "$@" "$DOC" 2>&1)"; rc=$?
  # Every line of every run, for the read half of the canary check at the
  # bottom of this file. A leaked variable does not write anything here -- it
  # produces a REPORT LINE about a path under $CANARY -- so that is what gets
  # looked for.
  printf '%s\n' "$out" >> "$TMP/every-report"
  printf '%s\n' "$out"
  return "$rc"
}

# An empty home for the cases whose subject is something other than a dotfile:
# the tmux version gate, the two PATH checks, and the opencode and codex cases
# that pin one directory of their own on top. Shared, because nothing in this
# file writes to a home, and a case that needs content makes its own.
EMPTY="$TMP/empty-home"; mkdir -p "$EMPTY"

# reports the running tmux version
out="$(run_doctor "$EMPTY" 2>&1 || true)"
assert_contains "$out" "tmux" "doctor reports on tmux"

# a faked old tmux makes the required check fail (non-zero exit)
shimdir="$(mktemp -d /tmp/amx.XXXX)"
cat > "$shimdir/tmux" <<'EOF'
#!/bin/sh
[ "$1" = "-V" ] && { echo "tmux 3.1c"; exit 0; }
exit 0
EOF
chmod +x "$shimdir/tmux"
run_doctor "$EMPTY" PATH="$shimdir:$PATH" >/dev/null 2>&1
assert_eq "$?" "1" "doctor exits non-zero on tmux < 3.2"
rm -rf "$shimdir"

# a faked new tmux passes the version gate
shimdir="$(mktemp -d /tmp/amx.XXXX)"
cat > "$shimdir/tmux" <<'EOF'
#!/bin/sh
[ "$1" = "-V" ] && { echo "tmux 3.4"; exit 0; }
exit 0
EOF
chmod +x "$shimdir/tmux"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor PATH="$shimdir:$PATH" 2>&1)"
assert_contains "$out" "3.4" "doctor accepts tmux 3.4"
rm -rf "$shimdir"

# --- the product version (#47) ----------------------------------------------
# doctor is what a user pastes into a bug report, so it names which roost wrote
# it. Four properties, each pinned separately:
#
#   1. It is the FIRST line (stdout is not a terminal here, so no banner comes
#      before it). A partial paste keeps the top of a report, and a version
#      anywhere else is the line that gets cut off.
#   2. It equals `roost version` byte for byte, so the two cannot drift.
#   3. An unreadable VERSION says "unknown" plainly, and doctor still runs.
#   4. It is context, not a check: doctor's exit code is the same with the
#      version readable or not, for a passing run AND a failing one.
first_line() { local l; IFS= read -r l <<EOF
$1
EOF
  printf '%s' "$l"; }
want_ver="$("$HERE/bin/roost" version)"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor 2>&1)"
assert_eq "$(first_line "$out")" "  roost version: $want_ver" \
  "doctor's first line is the version, and it equals roost version"

# A copy of the tree, so VERSION can be taken away without touching this
# checkout. The tmux shims make both exit codes deterministic: 3.4 passes the
# one required check doctor has, 3.1c fails it.
vtree="$(mktemp -d /tmp/amx.XXXX)"
cp -R "$HERE/bin" "$HERE/scripts" "$HERE/adapters" "$HERE/VERSION" "$vtree/"
vshim_ok="$(mktemp -d /tmp/amx.XXXX)"; vshim_bad="$(mktemp -d /tmp/amx.XXXX)"
printf '#!/bin/sh\n[ "$1" = "-V" ] && { echo "tmux 3.4"; exit 0; }\nexit 0\n'  > "$vshim_ok/tmux"
printf '#!/bin/sh\n[ "$1" = "-V" ] && { echo "tmux 3.1c"; exit 0; }\nexit 0\n' > "$vshim_bad/tmux"
chmod +x "$vshim_ok/tmux" "$vshim_bad/tmux"
# vdoc SHIMDIR -> run the copy's doctor; sets $vout (the report) and $vrc. Not
# called in $(...): a subshell would lose both.
vdoc() { vout="$(run_doctor "$EMPTY" COLORTERM=truecolor PATH="$1:$PATH" 2>&1)"; vrc=$?; }
DOC_SAVED="$DOC"; DOC="$vtree/scripts/roost-doctor"
vdoc "$vshim_ok";  rc_ok_readable=$vrc
vdoc "$vshim_bad"; rc_bad_readable=$vrc
# The control: the copy really does report the version while VERSION is there,
# so "unknown" below is caused by the removal and nothing else.
vdoc "$vshim_ok"
assert_eq "$(first_line "$vout")" "  roost version: $want_ver" "control: the copied tree's doctor reports its version"

rm "$vtree/VERSION"
vdoc "$vshim_ok"; rc_ok_missing=$vrc
assert_contains "$(first_line "$vout")" "roost version: unknown (could not read $vtree/VERSION)" \
  "a missing VERSION: doctor's first line says the version is unknown, and which file it could not read"
assert_contains "$vout" "tmux 3.4" "a missing VERSION: doctor still runs its checks"
assert_eq "$("$vtree/bin/roost" version)" "unknown" "control: roost version itself reads unknown in that tree"
vdoc "$vshim_bad"; rc_bad_missing=$vrc
assert_eq "$rc_ok_readable" "0" "control: the passing doctor run exits 0"
assert_eq "$rc_bad_readable" "1" "control: the failing doctor run exits 1"
assert_eq "$rc_ok_missing" "$rc_ok_readable" "a missing VERSION does not change a passing doctor's exit code"
assert_eq "$rc_bad_missing" "$rc_bad_readable" "a missing VERSION does not change a failing doctor's exit code"

# Unreadable rather than missing: a stray permissions change. Skipped as root,
# which reads a mode 000 file it owns.
if [ "$(id -u)" != "0" ]; then
  cp "$HERE/VERSION" "$vtree/VERSION"; chmod 000 "$vtree/VERSION"
  vdoc "$vshim_ok"
  assert_contains "$(first_line "$vout")" "roost version: unknown" \
    "an unreadable VERSION: doctor's first line says the version is unknown"
  assert_eq "$vrc" "$rc_ok_readable" "an unreadable VERSION does not change doctor's exit code"
  chmod 644 "$vtree/VERSION"
fi

# bin/roost itself missing from the tree: it answers nothing at all, which is
# unknown too, never an empty "roost version: " field. VERSION is readable
# here, so the line must name bin/roost and not blame VERSION. Found by review.
mv "$vtree/bin/roost" "$vtree/bin/roost.gone"
vdoc "$vshim_ok"
assert_eq "$(first_line "$vout")" "  roost version: unknown ($vtree/bin/roost gave no version)" \
  "no bin/roost to ask: doctor's first line says the version is unknown, and names bin/roost, not VERSION"
assert_eq "$vrc" "$rc_ok_readable" "no bin/roost to ask: doctor's exit code is unchanged"
mv "$vtree/bin/roost.gone" "$vtree/bin/roost"
DOC="$DOC_SAVED"
rm -rf "$vtree" "$vshim_ok" "$vshim_bad"

# --- the opencode adapter check ---
# Informational only: most users will not have opencode, and its absence must
# never fail the required-check exit code.
ocdir="$(mktemp -d /tmp/amx.XXXX)"
shimdir="$(mktemp -d /tmp/amx.XXXX)"
printf '#!/bin/sh\nexit 0\n' > "$shimdir/opencode"; chmod +x "$shimdir/opencode"

# opencode present, plugin not linked -> a warning naming the fix
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$shimdir:$PATH" 2>&1)"
assert_contains "$out" "opencode" "doctor mentions opencode when it is installed"
assert_contains "$out" "ln -s" "doctor prints the command that links the plugin"

# ...and it is still only a warning
run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$shimdir:$PATH" >/dev/null 2>&1
assert_eq "$?" "0" "a missing opencode plugin does not fail doctor"

# plugin linked -> reported as linked, with no install command
mkdir -p "$ocdir/opencode/plugin"
ln -s "$HERE/adapters/opencode/roost.js" "$ocdir/opencode/plugin/roost.js"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$shimdir:$PATH" 2>&1)"
assert_contains "$out" "opencode plugin linked" "doctor confirms a correctly linked plugin"

# a link pointing at some OTHER roost checkout is worse than none -- it silently
# runs a different version's plugin
rm "$ocdir/opencode/plugin/roost.js"
printf 'not the real plugin\n' > "$ocdir/opencode/plugin/roost.js"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$shimdir:$PATH" 2>&1)"
assert_contains "$out" "not this install" "doctor flags a plugin that is not this installation"

# a DANGLING symlink (target moved/deleted) must not read as "not installed":
# -e follows symlinks, so it reports absent, and the printed `ln -s` fix then
# fails with "File exists" because the link itself is still there.
rm "$ocdir/opencode/plugin/roost.js"
ln -s "$ocdir/opencode/plugin/nonexistent-target.js" "$ocdir/opencode/plugin/roost.js"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$shimdir:$PATH" 2>&1)"
assert_contains "$out" "dangling" "doctor flags a dangling plugin symlink distinctly"
run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$shimdir:$PATH" >/dev/null 2>&1
assert_eq "$?" "0" "a dangling plugin symlink does not fail doctor"

# --- opencode 2: its own adapter, checked like every other (#150) ---
# roost's 1.x adapter is an opencode 1.x plugin and opencode 2 refuses to load
# it, quietly. Before #150 doctor printed "opencode plugin linked" on such a
# machine: a green tick over something that does nothing. opencode 2 now has
# its own adapter, a directory linked at plugins/roost, so these pin that 2.x
# gets the four link states against THAT link instead of the 1.x one, and that
# 1.x is untouched.
#
# The stubs are scripts that print what each line really prints -- `opencode
# v2.0.20` on 2.x, a bare `1.18.30` on 1.x, both measured -- never symlinks to
# a real binary. The stub every case above uses prints nothing at all, so the
# "version unreadable falls through to the 1.x checks" path is already covered
# by all of them.
oc2shim="$(mktemp -d /tmp/amx.XXXX)"
printf '#!/bin/sh\necho "opencode v2.0.20"\n' > "$oc2shim/opencode"; chmod +x "$oc2shim/opencode"
oc1shim="$(mktemp -d /tmp/amx.XXXX)"
printf '#!/bin/sh\necho "1.18.30"\n' > "$oc1shim/opencode"; chmod +x "$oc1shim/opencode"
oc_has() { case "$1" in *"$2"*) printf yes ;; *) printf no ;; esac; }

# The worst case first: the plugin IS correctly linked. That is the state that
# used to earn the tick.
rm "$ocdir/opencode/plugin/roost.js"
ln -s "$HERE/adapters/opencode/roost.js" "$ocdir/opencode/plugin/roost.js"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc2shim:$PATH" 2>&1)"
assert_eq "$(oc_has "$out" "opencode plugin linked")" "no" "opencode 2: a linked 1.x plugin is NOT reported as linked"
# ...and the link is named as the leftover it now is. opencode 2 shows
# "1 plugin failed" on every start because of it (measured), so the one thing
# doctor can usefully say about it is how to make that stop.
assert_contains "$out" "1 plugin failed" "opencode 2: a linked 1.x plugin is named as the cause of opencode's '1 plugin failed'"
assert_contains "$out" "rm \"$ocdir/opencode/plugin/roost.js\"" "opencode 2: and doctor prints the command that removes it"
run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc2shim:$PATH" >/dev/null 2>&1
assert_eq "$?" "0" "opencode 2: it is a warning, doctor's exit code is unchanged"

# The control. Same link, same everything, only the version differs -- so the
# assertions above are about the version and not about the fixture.
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc1shim:$PATH" 2>&1)"
assert_contains "$out" "opencode plugin linked" "opencode 1.x: a linked plugin is still reported as linked"

# Not linked: 2.x must not be handed the 1.x plugin's `ln -s`, which cannot
# help -- it gets the one for its own adapter directory instead.
rm "$ocdir/opencode/plugin/roost.js"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc2shim:$PATH" 2>&1)"
l="$(printf '%s\n' "$out" | grep 'opencode 2 plugin not installed')"
assert_contains "$l" "opencode 2.0.20 found" "opencode 2, nothing linked: the line names the version it found, without the 'opencode v' prefix twice"
assert_contains "$l" "ln -s \"$HERE/adapters/opencode/v2\" \"$ocdir/opencode/plugins/roost\"" "opencode 2, nothing linked: the printed command links adapters/opencode/v2 at plugins/roost"
assert_contains "$l" "mkdir -p \"$ocdir/opencode/plugins\"" "opencode 2, nothing linked: the printed command creates plugins/ first"
assert_contains "$l" "or run: roost install" "opencode 2, nothing linked: roost install is offered too"
assert_eq "$(oc_has "$out" "roost plugin not installed")" "no" "opencode 2, nothing linked: no advice to link the 1.x plugin"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc1shim:$PATH" 2>&1)"
assert_contains "$out" "roost plugin not installed" "opencode 1.x, nothing linked: the link advice is still printed"

# Something at the plugin path that is NOT a link to a roost adapter is not
# roost's to tell anyone to delete, on 2.x as on 1.x.
printf 'not the real plugin\n' > "$ocdir/opencode/plugin/roost.js"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc2shim:$PATH" 2>&1)"
assert_eq "$(oc_has "$out" "1 plugin failed")" "no" "opencode 2: a file at the plugin path that is not roost's link gets no rm advice"
rm "$ocdir/opencode/plugin/roost.js"

# The other three states, against the 2.x link. Linked: the adapter directory
# at plugins/roost, through a symlink, the way roost install makes it.
mkdir -p "$ocdir/opencode/plugins"
ln -s "$HERE/adapters/opencode/v2" "$ocdir/opencode/plugins/roost"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc2shim:$PATH" 2>&1)"
assert_contains "$out" "opencode 2 plugin linked" "opencode 2, adapter linked: doctor reports it linked"
assert_eq "$(oc_has "$out" "opencode 2 plugin not installed")" "no" "opencode 2, adapter linked: no link advice"
# The control: 1.x does not look at plugins/roost at all.
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc1shim:$PATH" 2>&1)"
assert_eq "$(oc_has "$out" "opencode 2 plugin")" "no" "opencode 1.x, 2.x adapter linked: no opencode 2 line"
rm "$ocdir/opencode/plugins/roost"

# Dangling: a link whose target moved. -e follows the link and says absent,
# so the plain `ln -s` would fail with "File exists"; the fix removes it first.
ln -s "$ocdir/opencode/nonexistent-v2" "$ocdir/opencode/plugins/roost"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc2shim:$PATH" 2>&1)"
l="$(printf '%s\n' "$out" | grep 'opencode 2 plugin')"
assert_contains "$l" "dangling" "opencode 2, dangling adapter link: doctor says so"
assert_contains "$l" "rm \"$ocdir/opencode/plugins/roost\" && ln -s \"$HERE/adapters/opencode/v2\"" "opencode 2, dangling adapter link: the fix removes it, then links"
rm "$ocdir/opencode/plugins/roost"

# A link to ANOTHER copy of roost (a second checkout) is named as one, and
# every relink line carries the command. The control is a link to a stranger's
# directory, which gets "look at it first" instead of an offer of roost install.
#
# Which line an other-checkout link gets depends on whether the checkout doctor
# RUNS FROM is a git worktree: from one, the link is left alone and no rm is
# printed, because a link pointed at a worktree dangles once it is removed. So
# the other-checkout cases run a doctor from a checkout built here, never
# "$DOC": this suite is often run from a worktree itself and on CI from a plain
# clone, and its own answer would differ by machine. The same pair as
# tests/test-adapter-install.sh case 3b: a plain copy, which is no git
# repository at all, and a linked worktree of a throwaway repository, with the
# runner's global git config and hooks shut out.
co2="$(mktemp -d /tmp/amx.XXXX)"
cp -R "$HERE/adapters" "$co2/"
stranger="$(mktemp -d /tmp/amx.XXXX)"
# -P: doctor names its own checkout by its physical path (/tmp is a link on macOS).
dco="$(cd -P "$(mktemp -d /tmp/amx.XXXX)" && pwd)"
dplain="$dco/plain"; drepo="$dco/repo"; dwt="$dco/repo-wt"
copy_checkout() { mkdir -p "$1" && cp -R "$HERE/scripts" "$HERE/bin" "$HERE/adapters" "$HERE/tmux" "$HERE/VERSION" "$1/"; }
dgit() { GIT_CONFIG_GLOBAL=/dev/null git -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.name=t -c user.email=t@t.example "$@"; }
copy_checkout "$dplain"
copy_checkout "$drepo"
( cd "$drepo" && dgit init -q -b main && dgit add -A && dgit commit -q -m one && dgit worktree add -q "$dwt" -b wt ) >/dev/null 2>&1
# The harness checks itself first: a worktree that was never made, or a plain
# copy that git reads as one, would make every assertion below pass or fail for
# the wrong reason.
[ -x "$dwt/scripts/roost-doctor" ]; assert_true $? "other-checkout setup: the worktree carries doctor"
bash -c '. "$1/scripts/lib/roost-adapters.sh"; roost_checkout_is_worktree "$1"' _ "$dwt"
assert_eq "$?" "0" "other-checkout setup: the worktree reads as a worktree"
bash -c '. "$1/scripts/lib/roost-adapters.sh"; roost_checkout_is_worktree "$1"' _ "$dplain"
assert_eq "$?" "1" "other-checkout setup: the plain copy does not"
P="$ocdir/opencode/plugins/roost"
ln -s "$co2/adapters/opencode/v2" "$P"
out="$(DOC="$dplain/scripts/roost-doctor" run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc2shim:$PATH" 2>&1)"
l="$(printf '%s\n' "$out" | grep 'opencode 2 plugin')"
assert_contains "$l" "points at another copy of roost" "opencode 2, other checkout: doctor names it"
assert_contains "$l" "run: roost install" "opencode 2, other checkout: roost install is offered"
assert_contains "$l" "$co2/adapters/opencode/v2" "opencode 2, other checkout: the line shows where the link points"
assert_contains "$l" "rm \"$P\" && ln -s \"$dplain/adapters/opencode/v2\" \"$P\"" "opencode 2, other checkout: the exact relink command is printed"
# From a git worktree, the same link: named, left alone, and no command that
# would point it at the worktree.
out="$(DOC="$dwt/scripts/roost-doctor" run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc2shim:$PATH" 2>&1)"
l="$(printf '%s\n' "$out" | grep 'opencode 2 plugin')"
assert_contains "$l" "points at another copy of roost, $co2/adapters/opencode/v2" "opencode 2, other checkout, from a worktree: doctor names it and where it points"
assert_contains "$l" "$dwt is a git worktree" "opencode 2, other checkout, from a worktree: the line names the worktree"
assert_contains "$l" "run roost install from the primary checkout" "opencode 2, other checkout, from a worktree: it says where to run install"
assert_eq "$(oc_has "$l" "rm \"")" "no" "opencode 2, other checkout, from a worktree: no rm is printed"
assert_eq "$(oc_has "$l" "ln -s")" "no" "opencode 2, other checkout, from a worktree: no ln -s is printed"
rm "$P"
ln -s "$stranger" "$P"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc2shim:$PATH" 2>&1)"
l="$(printf '%s\n' "$out" | grep 'opencode 2 plugin')"
assert_contains "$l" "is not this install" "opencode 2, stranger's link: doctor says it is not this install"
assert_contains "$l" "look at it first" "opencode 2, stranger's link: the user is told to look first"
assert_eq "$(oc_has "$l" "another copy of roost")" "no" "opencode 2, stranger's link: it is not called another copy of roost"
assert_contains "$l" "rm \"$P\" && ln -s \"$HERE/adapters/opencode/v2\" \"$P\"" "opencode 2, stranger's link: the same relink command is printed"
rm "$P"

# The same pair for a file-shaped adapter, pi.
pihome2="$(mktemp -d /tmp/amx.XXXX)"
pishim="$(mktemp -d /tmp/amx.XXXX)"
printf '#!/bin/sh\nexit 0\n' > "$pishim/pi"; chmod +x "$pishim/pi"
P="$pihome2/.pi/agent/extensions/roost.ts"
mkdir -p "$(dirname "$P")"
ln -s "$co2/adapters/pi/roost.ts" "$P"
out="$(DOC="$dplain/scripts/roost-doctor" run_doctor "$pihome2" COLORTERM=truecolor PATH="$pishim:$PATH" 2>&1)"
l="$(printf '%s\n' "$out" | grep 'pi extension at')"
assert_contains "$l" "points at another copy of roost" "pi, other checkout: doctor names it"
assert_contains "$l" "run: roost install" "pi, other checkout: roost install is offered"
assert_contains "$l" "$co2/adapters/pi/roost.ts" "pi, other checkout: the line shows where the link points"
assert_contains "$l" "rm \"$P\" && ln -s \"$dplain/adapters/pi/roost.ts\" \"$P\"" "pi, other checkout: the exact relink command is printed"
out="$(DOC="$dwt/scripts/roost-doctor" run_doctor "$pihome2" COLORTERM=truecolor PATH="$pishim:$PATH" 2>&1)"
l="$(printf '%s\n' "$out" | grep 'pi extension at')"
assert_contains "$l" "points at another copy of roost, $co2/adapters/pi/roost.ts" "pi, other checkout, from a worktree: doctor names it and where it points"
assert_contains "$l" "$dwt is a git worktree" "pi, other checkout, from a worktree: the line names the worktree"
assert_contains "$l" "run roost install from the primary checkout" "pi, other checkout, from a worktree: it says where to run install"
assert_eq "$(oc_has "$l" "rm \"")" "no" "pi, other checkout, from a worktree: no rm is printed"
assert_eq "$(oc_has "$l" "ln -s")" "no" "pi, other checkout, from a worktree: no ln -s is printed"
rm "$P"
printf 'x\n' > "$stranger/roost.ts"
ln -s "$stranger/roost.ts" "$P"
out="$(run_doctor "$pihome2" COLORTERM=truecolor PATH="$pishim:$PATH" 2>&1)"
l="$(printf '%s\n' "$out" | grep 'pi extension at')"
assert_contains "$l" "is not this install" "pi, stranger's link: doctor says it is not this install"
assert_contains "$l" "look at it first" "pi, stranger's link: the user is told to look first"
assert_eq "$(oc_has "$l" "another copy of roost")" "no" "pi, stranger's link: it is not called another copy of roost"
assert_contains "$l" "rm \"$P\" && ln -s \"$HERE/adapters/pi/roost.ts\" \"$P\"" "pi, stranger's link: the same relink command is printed"
# A regular file where the link belongs: no rm is ever printed for it.
rm "$P"
printf 'mine\n' > "$P"
out="$(run_doctor "$pihome2" COLORTERM=truecolor PATH="$pishim:$PATH" 2>&1)"
l="$(printf '%s\n' "$out" | grep 'pi extension at')"
assert_contains "$l" "it is not a symlink" "pi, a regular file: doctor says it is not a symlink"
assert_eq "$(oc_has "$out" "rm \"$P\"")" "no" "pi, a regular file: no rm is printed for it"
assert_contains "$l" "ln -s \"$HERE/adapters/pi/roost.ts\" \"$P\"" "pi, a regular file: the ln -s is still printed"

# copilot: a folder link made by hand. rm of the file would delete the other
# copy's tracked extension.mjs, so doctor names the folder instead.
cpshim="$(mktemp -d /tmp/amx.XXXX)"
printf '#!/bin/sh\nexit 0\n' > "$cpshim/copilot"; chmod +x "$cpshim/copilot"
cphome2="$(mktemp -d /tmp/amx.XXXX)"
CP="$cphome2/.copilot/extensions/roost/extension.mjs"
mkdir -p "$cphome2/.copilot/extensions"
ln -s "$co2/adapters/copilot" "$cphome2/.copilot/extensions/roost"
out="$(run_doctor "$cphome2" COLORTERM=truecolor PATH="$cpshim:$PATH" 2>&1)"
l="$(printf '%s\n' "$out" | grep 'copilot extension at')"
assert_contains "$l" "reached through a symlinked folder" "copilot, a folder link: doctor names the folder"
assert_contains "$l" "$co2/adapters/copilot" "copilot, a folder link: the line shows where the folder points"
assert_eq "$(oc_has "$out" "rm \"$CP\"")" "no" "copilot, a folder link: no rm of the file inside the other copy"
rm "$cphome2/.copilot/extensions/roost"

# The other two arms, copilot (a file link, the way roost install makes it)
# and opencode 1.x, from a plain copy and from a worktree, with the same
# assertions as opencode 2 and pi above.
# wt_pair LABEL GREP P WANT_TAIL OLD HOME_DIR [VAR=VAL ...]
wt_pair() {
  local label="$1" pat="$2" p="$3" tail="$4" old="$5" home="$6" l; shift 6
  l="$(DOC="$dplain/scripts/roost-doctor" run_doctor "$home" COLORTERM=truecolor "$@" 2>&1 | grep "$pat")"
  assert_contains "$l" "points at another copy of roost, $old — run: roost install, or: rm \"$p\" && ln -s \"$dplain$tail\" \"$p\"" \
    "$label, other checkout, from a plain copy: the exact relink command is printed"
  l="$(DOC="$dwt/scripts/roost-doctor" run_doctor "$home" COLORTERM=truecolor "$@" 2>&1 | grep "$pat")"
  assert_contains "$l" "$dwt is a git worktree" "$label, other checkout, from a worktree: the line names the worktree"
  assert_contains "$l" "run roost install from the primary checkout" "$label, other checkout, from a worktree: it says where to run install"
  assert_eq "$(oc_has "$l" "rm \"")" "no" "$label, other checkout, from a worktree: no rm is printed"
  assert_eq "$(oc_has "$l" "ln -s")" "no" "$label, other checkout, from a worktree: no ln -s is printed"
}
mkdir -p "$(dirname "$CP")"
ln -s "$co2/adapters/copilot/extension.mjs" "$CP"
wt_pair copilot 'copilot extension at' "$CP" /adapters/copilot/extension.mjs "$co2/adapters/copilot/extension.mjs" \
  "$cphome2" PATH="$cpshim:$PATH"
OP="$ocdir/opencode/plugin/roost.js"
mkdir -p "$(dirname "$OP")"
ln -s "$co2/adapters/opencode/roost.js" "$OP"
wt_pair "opencode 1.x" 'opencode plugin at' "$OP" /adapters/opencode/roost.js "$co2/adapters/opencode/roost.js" \
  "$EMPTY" XDG_CONFIG_HOME="$ocdir" PATH="$oc1shim:$PATH"
rm "$OP"
rm -rf "$cphome2" "$cpshim"
rm -rf "$pihome2" "$pishim" "$co2" "$stranger" "$dco"

# A real directory at the path -- the user's own plugin, or a copy -- is not
# this install, and doctor names where it should point rather than deleting.
mkdir "$ocdir/opencode/plugins/roost"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc2shim:$PATH" 2>&1)"
l="$(printf '%s\n' "$out" | grep 'opencode 2 plugin')"
assert_contains "$l" "not this install" "opencode 2, a real directory at the adapter path: not this install"
assert_contains "$l" "ln -s \"$HERE/adapters/opencode/v2\" \"$ocdir/opencode/plugins/roost\"" "opencode 2, a real directory at the adapter path: doctor names the target"
assert_contains "$l" "it is not a symlink" "opencode 2, a real directory at the adapter path: doctor says it is not a symlink"
assert_eq "$(oc_has "$out" "rm \"$ocdir/opencode/plugins/roost\"")" "no" "opencode 2, a real directory at the adapter path: no rm is printed"
run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc2shim:$PATH" >/dev/null 2>&1
assert_eq "$?" "0" "opencode 2, not this install: a warning, doctor's exit code is unchanged"
rmdir "$ocdir/opencode/plugins/roost" "$ocdir/opencode/plugins"

# --- opencode 2 and roost's own OPENCODE_CONFIG_DIR (#154) ---
# roost's wiring exports OPENCODE_CONFIG_DIR to every pane. opencode 1.x reads
# that directory as well as the user's; 2.x reads it INSTEAD, so the user's
# model, providers and permission rules are dropped. `roost wiring` no longer
# sets it for 2.x, but a shell that was already open keeps the variable, and
# doctor run from that shell is the only thing that can say so.
#
# The wiring root doctor matches against follows XDG_CONFIG_HOME, so the value
# below is built from the same $ocdir it is given -- the shape `roost wiring`
# writes, <config>/roost/wiring/<checkout id>/opencode.
ocwire="$ocdir/roost/wiring/12345/opencode"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc2shim:$PATH" OPENCODE_CONFIG_DIR="$ocwire" 2>&1)"
assert_contains "$out" "INSTEAD of your own configuration" "opencode 2 + roost's OPENCODE_CONFIG_DIR: doctor says the user's configuration is being ignored"
assert_contains "$out" "unset OPENCODE_CONFIG_DIR" "opencode 2 + roost's OPENCODE_CONFIG_DIR: the fix for this shell is named"
assert_contains "$out" "issues/154" "opencode 2 + roost's OPENCODE_CONFIG_DIR: the line points at the issue"
# What it says about NEW panes depends on the wiring state, and outside a roost
# pane -- which is where this file runs doctor -- there is no server to speak
# for. `roost wiring on` there would be advice about a server doctor never
# asked. The on and off states need a real server and are pinned in
# tests/test-wiring.sh, beside the other wiring rows.
assert_eq "$(oc_has "$out" "new panes run: roost wiring on")" "no" "opencode 2 + roost's OPENCODE_CONFIG_DIR, outside a roost pane: no advice about a server's new panes"
# Wiring REMOVED: the user took it out on purpose. `roost wiring on` would put
# claude's wiring back and delete their marker, to fix a variable `remove`
# already stopped handing out (found in review of #153).
mkdir -p "$ocdir/roost"; : > "$ocdir/roost/wiring.off"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc2shim:$PATH" OPENCODE_CONFIG_DIR="$ocwire" 2>&1)"
assert_contains "$out" "unset OPENCODE_CONFIG_DIR" "opencode 2, wiring removed: the fix for this shell is still named"
assert_contains "$out" "New panes already start without it" "opencode 2, wiring removed: doctor says new panes are already fine"
# Matched without its first word, so the sentence is caught however it is
# capitalised: the wording this replaced began "for new panes run", and an
# assertion spelled with a capital F passed against that old code too.
assert_eq "$(oc_has "$out" "new panes run: roost wiring on")" "no" "opencode 2, wiring removed: doctor does NOT send the user to roost wiring on"
rm "$ocdir/roost/wiring.off"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc2shim:$PATH" OPENCODE_CONFIG_DIR="$ocwire" 2>&1)"
run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc2shim:$PATH" OPENCODE_CONFIG_DIR="$ocwire" >/dev/null 2>&1
assert_eq "$?" "0" "opencode 2 + roost's OPENCODE_CONFIG_DIR: still a warning, the exit code is unchanged"

# The two controls. The same variable under 1.x is how wiring is MEANT to work,
# and a directory the user chose is theirs under either version.
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc1shim:$PATH" OPENCODE_CONFIG_DIR="$ocwire" 2>&1)"
assert_eq "$(oc_has "$out" "INSTEAD of your own configuration")" "no" "opencode 1.x + roost's OPENCODE_CONFIG_DIR: no warning — 1.x merges it"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc2shim:$PATH" OPENCODE_CONFIG_DIR=/users/own/dir 2>&1)"
assert_eq "$(oc_has "$out" "INSTEAD of your own configuration")" "no" "opencode 2 + the USER's own OPENCODE_CONFIG_DIR: not called a fault"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc2shim:$PATH" 2>&1)"
assert_eq "$(oc_has "$out" "INSTEAD of your own configuration")" "no" "opencode 2, OPENCODE_CONFIG_DIR unset: nothing to warn about"

# --- opencode 2: the two older lines that still spoke as if it were 1.x ---
# Both were printed ABOVE the point where doctor first read the version, so on
# an opencode 2 machine they contradicted the "not supported yet" line a few
# rows below them (found in review of #153, by two reviewers independently).
#
# 1. The user's own OPENCODE_CONFIG_DIR. The note promised badges "only from
#    roost install"; on 2.x, before #150, none came from there either, so the
#    2.x note left that out. Now roost install links the 2.x adapter, and roost
#    wiring never reaches opencode 2 at all, so the sentence is true on 2.x
#    exactly as on 1.x and both print it.
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc2shim:$PATH" OPENCODE_CONFIG_DIR=/users/own/dir 2>&1)"
assert_contains "$out" "OPENCODE_CONFIG_DIR is /users/own/dir, not roost's" "opencode 2 + the user's own OPENCODE_CONFIG_DIR: the note is still printed"
assert_contains "$out" "badges come only from roost install" "opencode 2 + the user's own OPENCODE_CONFIG_DIR: badges come only from roost install, as on 1.x"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc1shim:$PATH" OPENCODE_CONFIG_DIR=/users/own/dir 2>&1)"
assert_contains "$out" "badges come only from roost install" "opencode 1.x + the user's own OPENCODE_CONFIG_DIR: the note is unchanged (the control)"

# 2. A leftover amux.js. On 1.x it "still works" and the fix is rm-then-link.
#    On 2.x it does not work, and the link half would create the very file the
#    2.x branch tells the user to remove.
ln -s "$HERE/adapters/opencode/roost.js" "$ocdir/opencode/plugin/amux.js"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc2shim:$PATH" 2>&1)"
l="$(printf '%s\n' "$out" | grep 'amux.js still exists')"
assert_contains "$l" "opencode 2 cannot load" "opencode 2 + a leftover amux.js: doctor says 2.x cannot load it"
assert_contains "$l" "rm \"$ocdir/opencode/plugin/amux.js\"" "opencode 2 + a leftover amux.js: the rm is still named"
assert_eq "$(oc_has "$l" "it still works")" "no" "opencode 2 + a leftover amux.js: doctor does not say it still works"
assert_eq "$(oc_has "$l" "ln -s")" "no" "opencode 2 + a leftover amux.js: no ln -s for a plugin opencode 2 cannot load"
out="$(run_doctor "$EMPTY" COLORTERM=truecolor XDG_CONFIG_HOME="$ocdir" PATH="$oc1shim:$PATH" 2>&1)"
l="$(printf '%s\n' "$out" | grep 'amux.js still exists')"
assert_contains "$l" "it still works" "opencode 1.x + a leftover amux.js: the line is unchanged (the control)"
assert_contains "$l" "ln -s" "opencode 1.x + a leftover amux.js: the rm-then-link command is still printed"
rm "$ocdir/opencode/plugin/amux.js"

rm -rf "$oc2shim" "$oc1shim"
rm -rf "$ocdir" "$shimdir"

# --- roost itself must be on PATH ---
# Adapters (the opencode plugin, and any future one) shell out to `roost
# state ...` by bare name, so a pane goes silently unbadged if roost is not
# reachable that way. Informational only.
noroostdir="$(mktemp -d /tmp/amx.XXXX)"
cat > "$noroostdir/tmux" <<'EOF'
#!/bin/sh
[ "$1" = "-V" ] && { echo "tmux 3.4"; exit 0; }
exit 0
EOF
chmod +x "$noroostdir/tmux"
# A minimal, explicit PATH (not $PATH-prepended): this machine's real PATH
# has a real `roost` on it, and prepending would never exercise the "absent"
# branch. /usr/bin:/bin carries bash/env/grep/sed/etc; $noroostdir carries
# only the tmux shim, so no roost is reachable.
out="$(run_doctor "$EMPTY" PATH="$noroostdir:/usr/bin:/bin" COLORTERM=truecolor 2>&1)"
assert_contains "$out" "roost not found on PATH" "doctor warns when roost is not on PATH"
run_doctor "$EMPTY" PATH="$noroostdir:/usr/bin:/bin" COLORTERM=truecolor >/dev/null 2>&1
assert_eq "$?" "0" "roost missing from PATH does not fail doctor (informational only)"

printf '#!/bin/sh\nexit 0\n' > "$noroostdir/roost"; chmod +x "$noroostdir/roost"
out="$(run_doctor "$EMPTY" PATH="$noroostdir:/usr/bin:/bin" COLORTERM=truecolor 2>&1)"
assert_contains "$out" "roost is on PATH" "doctor confirms roost is on PATH"
rm -rf "$noroostdir"

# --- the saved error glyph does not match the saved glyph set ---
# Two different situations reach this check and they need two different
# messages, because the single old message ("your saved set predates the error
# state") asserted a cause that is simply false for the second:
#
#   1. No @roost-glyph-error LINE at all. The config was written before the
#      `error` state existed, so the bar falls back to tmux/roost.conf's
#      global 💥 -- an emoji in a bar the user chose not to have emoji in.
#   2. An @roost-glyph-error line holding a value the set does not use. The
#      user set a custom error glyph on purpose; nothing is wrong.
#
# So each case below asserts the message names what was OBSERVED -- and
# asserts the actual glyph VALUES it printed, not just that a warning fired.
# The process lesson in docs/known-gaps.md is that the init test asserted an
# option NAME only, so a bug that shifted every glyph by one position passed
# throughout; a message naming the wrong set's glyph would do the same here.
#
# HOME is pinned to a throwaway dir for every invocation, alongside the
# XDG_CONFIG_HOME each case sets: doctor reads $HOME/.claude/settings.json,
# and this suite must never touch the real one. run_doctor is what pins it --
# and the other five homes with it, which spelling HOME and XDG_CONFIG_HOME
# out here did not.
gchome="$(mktemp -d /tmp/amx.XXXX)"
gcdir="$(mktemp -d /tmp/amx.XXXX)"
mkdir -p "$gcdir/roost"
cat > "$gcdir/roost/roost.conf" <<EOF
set -g @roost-glyph-blocked "[!]"
set -g @roost-glyph-working "[~]"
set -g @roost-glyph-done    "[+]"
set -g @roost-glyph-idle    "[·]"
EOF
out="$(run_doctor "$gchome" COLORTERM=truecolor XDG_CONFIG_HOME="$gcdir" 2>&1)"
assert_contains "$out" "has no @roost-glyph-error line" "doctor reports the missing line as missing, rather than asserting a cause"
assert_contains "$out" "'ascii'" "doctor names the set it actually matched (ascii)"
assert_contains "$out" "falls back to the built-in '💥'" "doctor names the exact glyph being inherited, not just 'the default'"
run_doctor "$gchome" COLORTERM=truecolor XDG_CONFIG_HOME="$gcdir" >/dev/null 2>&1
assert_eq "$?" "0" "a missing error glyph does not fail doctor (informational only)"

# once @roost-glyph-error is added and matches, the warning goes away
printf 'set -g @roost-glyph-error   "[x]"\n' >> "$gcdir/roost/roost.conf"
out="$(run_doctor "$gchome" COLORTERM=truecolor XDG_CONFIG_HOME="$gcdir" 2>&1)"
case "$out" in
  *"@roost-glyph-error"*) assert_eq "warned" "silent" "doctor is silent once the error glyph matches its set" ;;
  *) assert_eq ok ok "doctor is silent once the error glyph matches its set" ;;
esac
rm -rf "$gcdir"

# Case 2: a deliberate custom error glyph on an otherwise-standard set. The
# old message told this user their config "predates the error state", which is
# false -- they wrote that line themselves. The new one states both values and
# leaves the cause to the person who knows it.
cudir="$(mktemp -d /tmp/amx.XXXX)"
mkdir -p "$cudir/roost"
cat > "$cudir/roost/roost.conf" <<EOF
set -g @roost-glyph-error   "(X)"
set -g @roost-glyph-blocked "[!]"
set -g @roost-glyph-working "[~]"
set -g @roost-glyph-done    "[+]"
set -g @roost-glyph-idle    "[·]"
EOF
out="$(run_doctor "$gchome" COLORTERM=truecolor XDG_CONFIG_HOME="$cudir" 2>&1)"
assert_contains "$out" "sets @roost-glyph-error to '(X)'" "doctor quotes the custom error glyph the config actually holds"
assert_contains "$out" "the 'ascii' set's own error glyph is '[x]'" "doctor quotes the set's own error glyph for comparison"
assert_contains "$out" "if you chose that yourself there is nothing to fix" "doctor offers the deliberate-choice reading instead of asserting a cause"
case "$out" in
  *"has no @roost-glyph-error line"*) assert_eq "claimed-missing" "described-mismatch" "doctor does not tell a user with a custom error glyph that the line is missing" ;;
  *) assert_eq ok ok "doctor does not tell a user with a custom error glyph that the line is missing" ;;
esac
run_doctor "$gchome" COLORTERM=truecolor XDG_CONFIG_HOME="$cudir" >/dev/null 2>&1
assert_eq "$?" "0" "a custom error glyph does not fail doctor (informational only)"

# The held-by-background glyph (#193) opens the same gap for every config
# written before it: no @roost-glyph-background line, so the bar inherits the
# global 🔄. $cudir is an ascii config with no such line.
assert_contains "$out" "has no @roost-glyph-background line" "doctor reports a missing background glyph line on the ascii set"
assert_contains "$out" "falls back to the built-in '🔄' for a pane held by background work" "...naming the glyph it inherits"
printf 'set -g @roost-glyph-background "[&]"\n' >> "$cudir/roost/roost.conf"
out="$(run_doctor "$gchome" COLORTERM=truecolor XDG_CONFIG_HOME="$cudir" 2>&1)"
case "$out" in
  *"@roost-glyph-background"*) assert_eq "warned" "silent" "doctor is silent once the background glyph line is there" ;;
  *) assert_eq ok ok "doctor is silent once the background glyph line is there" ;;
esac
# The emoji set's own glyph IS the global default, so a missing line there
# changes nothing a person sees, and is not warned about.
cat > "$cudir/roost/roost.conf" <<EOF
set -g @roost-glyph-error   "💥"
set -g @roost-glyph-blocked "🛑"
set -g @roost-glyph-working "⏳"
set -g @roost-glyph-done    "✅"
set -g @roost-glyph-idle    "💤"
EOF
out="$(run_doctor "$gchome" COLORTERM=truecolor XDG_CONFIG_HOME="$cudir" 2>&1)"
case "$out" in
  *"@roost-glyph-background"*) assert_eq "warned" "silent" "doctor does not warn the emoji set about the background line" ;;
  *) assert_eq ok ok "doctor does not warn the emoji set about the background line" ;;
esac
rm -rf "$cudir" "$gchome"

# === roost doctor: stale-hook check (Phase 5 trigger) ===
# roost doctor warns when a settings file still references the old
# amux-agent-state hook path. This is the ONLY signal the author uses to know
# it is safe to delete the amux compatibility shims later, so it must fire
# reliably on a stale reference and stay silent on an absent or migrated one.
# A false negative here is the expensive direction (it green-lights deleting
# a live shim), so these cases lean toward over-covering rather than under.
#
# Claude Code merges hooks from three files, not just $HOME/.claude/settings.json
# (https://code.claude.com/docs/en/settings): user (~/.claude/settings.json),
# project (.claude/settings.json, read from the directory the session runs
# in), and local (.claude/settings.local.json, read from the git repository
# root and resolved through worktrees to the MAIN checkout). roost-doctor's
# stale-hook check now covers all three, so the cases below do too.
#
# roost-doctor's config-socket lookup falls back to `-L roost` (a real,
# possibly-live named server on this machine) when ROOST_CONFIG_SOCK is
# unset, and its notify-backend line (scripts/roost-notify --which) falls
# back through $TMUX and then to that same `-L roost` when ROOST_NOTIFY_SOCK
# is unset -- the same hazard already pinned above, at the top of this file.
# Every case below therefore goes through run_doctor, which pins HOME and the
# five paths derived from it to a fresh temp dir (never the real $HOME), and
# cds to that same dir where a case needs project/local resolution -- both
# socket variables are already inert, set at the top -- so this suite never
# reads the real settings.json, the real opencode plugin directory, or
# contacts -L roost.

# stale: settings.json still names the old amux-agent-state hook command
stalehome="$(mktemp -d /tmp/amx.XXXX)"
mkdir -p "$stalehome/.claude"
cat > "$stalehome/.claude/settings.json" <<'EOF'
{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/path/to/amux/scripts/amux-agent-state done"}]}]}}
EOF
out="$(run_doctor "$stalehome" COLORTERM=truecolor 2>&1)"
assert_contains "$out" "amux-agent-state" "roost doctor warns when settings.json still references amux-agent-state"
assert_contains "$out" "roost-agent-state" "roost doctor names the roost-agent-state fix"
assert_contains "$out" "user settings" "roost doctor labels which settings file is stale (user)"
run_doctor "$stalehome" COLORTERM=truecolor >/dev/null 2>&1
assert_eq "$?" "0" "a stale hook reference does not fail doctor (warning only)"
rm -rf "$stalehome"

# clean: settings.json present and already migrated -> silent.
# The command path deliberately still contains the substring "amux" (the
# checkout directory itself is named amux) even though the HOOK COMMAND is
# roost-agent-state -- pinning that a sloppy `grep -q amux` implementation
# (which would match on the directory name alone) fails this case, where the
# correct `grep -q amux-agent-state` stays silent.
cleanhome="$(mktemp -d /tmp/amx.XXXX)"
mkdir -p "$cleanhome/.claude"
cat > "$cleanhome/.claude/settings.json" <<'EOF'
{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/path/to/amux/scripts/roost-agent-state done"}]}]}}
EOF
out="$(run_doctor "$cleanhome" COLORTERM=truecolor 2>&1)"
case "$out" in
  *"amux-agent-state"*) assert_eq "warned" "silent" "roost doctor is silent once settings.json is migrated, even with 'amux' in the checkout path" ;;
  *) assert_eq ok ok "roost doctor is silent once settings.json is migrated, even with 'amux' in the checkout path" ;;
esac
rm -rf "$cleanhome"

# other checkout: settings.json wires a roost-agent-state that belongs to a
# DIFFERENT checkout. Doctor's codex branch has always compared the wired path
# against this checkout's own; its claude branch tested only `grep -q
# roost-agent-state`, a substring match that is true for anybody's roost. So a
# hook pointing at a checkout that has been moved, renamed or deleted was
# reported as "wired" -- the pane never badges, and the one command written to
# fix it (roost install) refuses because it sees another checkout's hook. The
# user is told everything is fine while nothing works.
#
# Two cases, because they want different advice. A checkout that still EXISTS
# is somebody's deliberate second checkout and roost must not touch it. One
# that is GONE is a dead hook, and saying so is the whole point.
otherhome="$(mktemp -d /tmp/amx.XXXX)"
mkdir -p "$otherhome/.claude" "$otherhome/live-checkout/scripts"
: > "$otherhome/live-checkout/scripts/roost-agent-state"
cat > "$otherhome/.claude/settings.json" <<EOF
{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"$otherhome/live-checkout/scripts/roost-agent-state done"}]}]}}
EOF
out="$(run_doctor "$otherhome" COLORTERM=truecolor 2>&1)"
case "$out" in
  *"Claude hooks wired"*) assert_eq "said wired" "warned" \
    "roost doctor does not call a hook from another checkout 'wired'" ;;
  *) assert_eq ok ok "roost doctor does not call a hook from another checkout 'wired'" ;;
esac
assert_contains "$out" "different checkout" \
  "roost doctor says the claude hook points at a different checkout"

# ...and the same file, with that checkout deleted. This is the case the
# multi-model review of #27 found: it must still not read as healthy.
rm -rf "$otherhome/live-checkout"
out="$(run_doctor "$otherhome" COLORTERM=truecolor 2>&1)"
case "$out" in
  *"Claude hooks wired"*) assert_eq "said wired" "warned" \
    "roost doctor does not call a hook pointing at a DELETED checkout 'wired'" ;;
  *) assert_eq ok ok "roost doctor does not call a hook pointing at a DELETED checkout 'wired'" ;;
esac
run_doctor "$otherhome" COLORTERM=truecolor >/dev/null 2>&1
assert_eq "$?" "0" "a hook from another checkout does not fail doctor (warning only)"
rm -rf "$otherhome"

# absent: no settings.json at all -> silent, not a crash
absenthome="$(mktemp -d /tmp/amx.XXXX)"
out="$(run_doctor "$absenthome" COLORTERM=truecolor 2>&1)"
case "$out" in
  *"amux-agent-state"*) assert_eq "warned" "silent" "roost doctor is silent when settings.json is absent" ;;
  *) assert_eq ok ok "roost doctor is silent when settings.json is absent" ;;
esac
rm -rf "$absenthome"

# unreadable: a permission error must not read as "absent" (grep -q exits 2
# with stderr already discarded, so a naive check would silently miss a
# stale hook it could not even open -- the exact false negative this whole
# check exists to avoid). Skipped as root, which can read mode 000 files it
# owns and so cannot exercise this branch.
if [ "$(id -u)" = "0" ]; then
  echo "  SKIP: unreadable-settings.json case skipped when running as root"
else
  unreadhome="$(mktemp -d /tmp/amx.XXXX)"
  mkdir -p "$unreadhome/.claude"
  printf '{"hooks":{}}' > "$unreadhome/.claude/settings.json"
  chmod 000 "$unreadhome/.claude/settings.json"
  out="$(run_doctor "$unreadhome" COLORTERM=truecolor 2>&1)"
  # The specific phrase from the STALE-hook check's own unreadable branch,
  # not just "not readable" generically -- the pre-existing "Claude hooks
  # wired" check also says "not readable" for the same file, so a looser
  # assertion here would pass even if only THAT check were fixed and the new
  # stale-hook check still silently swallowed the permission error.
  assert_contains "$out" "could not check it for a stale amux-agent-state hook" "roost doctor's stale-hook check distinguishes an unreadable settings.json from an absent one"
  chmod 600 "$unreadhome/.claude/settings.json"
  rm -rf "$unreadhome"
fi

# --- roost doctor: project settings (.claude/settings.json, cwd-relative) ---
# Claude Code reads project settings from the directory the session runs in,
# not from $HOME, so this check must too -- a hook only ever set in the
# project's checked-in .claude/settings.json is otherwise invisible to it.
projhome="$(mktemp -d /tmp/amx.XXXX)"
mkdir -p "$projhome/.claude"
cat > "$projhome/.claude/settings.json" <<'EOF'
{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/path/to/amux/scripts/amux-agent-state done"}]}]}}
EOF
out="$(cd "$projhome" && run_doctor "$projhome" COLORTERM=truecolor 2>&1)"
assert_contains "$out" "project settings" "roost doctor warns on a stale project .claude/settings.json (cwd-relative, not just \$HOME)"
rm -rf "$projhome"

# --- roost doctor: local settings (.claude/settings.local.json) ---
# Outside a git repository, Claude Code resolves the local file to the
# starting directory too (same as project settings above).
localhome="$(mktemp -d /tmp/amx.XXXX)"
mkdir -p "$localhome/.claude"
cat > "$localhome/.claude/settings.local.json" <<'EOF'
{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/path/to/amux/scripts/amux-agent-state done"}]}]}}
EOF
out="$(cd "$localhome" && run_doctor "$localhome" COLORTERM=truecolor 2>&1)"
assert_contains "$out" "local settings" "roost doctor warns on a stale local .claude/settings.local.json"
rm -rf "$localhome"

# --- roost doctor: local settings resolve through a worktree to the MAIN checkout ---
# The subtlest part of the merge rule: inside a git repository,
# .claude/settings.local.json lives at the git root and, for a linked
# worktree, resolves to the MAIN checkout's copy -- not a (nonexistent) copy
# inside the worktree itself. A session started in a worktree must still see
# the one real file. This repo is entirely fake and thrown away (git init in
# a temp dir), never the real checkout this suite runs from.
if command -v git >/dev/null 2>&1; then
  wtroot="$(mktemp -d /tmp/amx.XXXX)"
  git -C "$wtroot" init -q -b main main >/dev/null 2>&1
  ( cd "$wtroot/main" && git -c user.email=t@t.example -c user.name=t commit -q --allow-empty -m init )
  mkdir -p "$wtroot/main/.claude"
  cat > "$wtroot/main/.claude/settings.local.json" <<'EOF'
{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/path/to/amux/scripts/amux-agent-state done"}]}]}}
EOF
  git -C "$wtroot/main" worktree add -q "$wtroot/wt" -b wtbranch >/dev/null 2>&1
  out="$(cd "$wtroot/wt" && run_doctor "$wtroot" COLORTERM=truecolor 2>&1)"
  assert_contains "$out" "local settings" "roost doctor resolves local settings through a worktree to the main checkout"
  rm -rf "$wtroot"
else
  echo "  SKIP: worktree local-settings resolution case skipped — git not found"
fi

# --- roost doctor: stale opencode plugin file (amux.js) still present ---
# Same Phase 5 trigger, for the other artifact a stale install can leave
# behind: an opencode plugin directory still holding the OLD amux.js after
# the user meant to move to roost.js.
ocstale="$(mktemp -d /tmp/amx.XXXX)"
mkdir -p "$ocstale/.config/opencode/plugin"
printf 'not the real plugin\n' > "$ocstale/.config/opencode/plugin/amux.js"
out="$(run_doctor "$ocstale" COLORTERM=truecolor 2>&1)"
assert_contains "$out" "opencode/plugin/amux.js" "roost doctor warns when the old opencode plugin file still exists"
assert_contains "$out" "no reason to keep the old name around" "roost doctor names the exact fix and frames it as a harmless leftover, not a coexistence need"
assert_contains "$out" "rm \"" "roost doctor prints an exact rm command for the stale plugin file"
assert_contains "$out" "ln -s \"" "roost doctor prints an exact ln -s command naming roost.js, not just 'relink'"

# and once it's gone, silent
rm "$ocstale/.config/opencode/plugin/amux.js"
out="$(run_doctor "$ocstale" COLORTERM=truecolor 2>&1)"
case "$out" in
  *"opencode/plugin/amux.js"*) assert_eq "warned" "silent" "roost doctor is silent once the old opencode plugin file is gone" ;;
  *) assert_eq ok ok "roost doctor is silent once the old opencode plugin file is gone" ;;
esac
rm -rf "$ocstale"

# --- roost doctor: the codex adapter, and its consent gate ---
#
# The codex check does one thing the opencode and copilot checks do not: it
# reads the TRUST entries out of config.toml, because codex skips an untrusted
# hook in total silence and nothing else on the machine will ever say so (spec
# §5 T6). "Installed" and "will run" are different claims, so both are asserted
# here, separately.
#
# A fake `codex` on PATH, because the checks are gated on the binary existing
# and most machines running this suite will not have it — the same shape as the
# faked-tmux cases at the top of this file.
cxshim="$(mktemp -d /tmp/amx.XXXX)"
printf '#!/bin/sh\nexit 0\n' > "$cxshim/codex"
chmod +x "$cxshim/codex"
cxhome="$(mktemp -d /tmp/amx.XXXX)"
HOOK="$HERE/adapters/codex/roost-codex-hook"
rdoctor() { run_doctor "$EMPTY" PATH="$cxshim:$PATH" CODEX_HOME="$cxhome" COLORTERM=truecolor 2>&1; }

# 1. codex present, nothing written
out="$(rdoctor)"
assert_contains "$out" "roost hooks codex" "doctor names the exact command when codex hooks are not written"

# 1b. roost's own shims/codex is not codex (#145 review round 1): a PATH that
# holds the shim directory and no real codex gets no codex row at all. Before,
# `command -v codex` found the shim and doctor said "codex found, roost hooks
# not written" on a machine with no codex. The same PATH plus the fake codex
# is the control: the row is back.
out="$(run_doctor "$EMPTY" PATH="$HERE/shims:/usr/bin:/bin" CODEX_HOME="$cxhome" COLORTERM=truecolor 2>&1)"
assert_eq "$(printf '%s\n' "$out" | grep -c 'codex found')" "0" "doctor: only roost's codex shim on PATH, no real codex -> no codex row"
out="$(run_doctor "$EMPTY" PATH="$HERE/shims:$cxshim:/usr/bin:/bin" CODEX_HOME="$cxhome" COLORTERM=truecolor 2>&1)"
assert_contains "$out" "codex found, roost hooks not written" "(control) the same PATH with a real codex behind the shim -> the row is back"

# 2. a hooks.json that wires some other tool
printf '{"hooks":{}}\n' > "$cxhome/hooks.json"
out="$(rdoctor)"
assert_contains "$out" "does not reference roost-codex-hook" "doctor spots a hooks.json that is not roost's"

# 3. a hooks.json wiring a DIFFERENT checkout's shim. This is the codex
# equivalent of the opencode "not this install" case, and it matters more here:
# the trust entry is keyed by the hooks.json path, so a stale checkout path
# fails at the exec rather than at the trust prompt.
# The other checkout EXISTS. Doctor now separates "a different checkout" from
# "a checkout that no longer exists", because the second sends the reader
# looking for something that is not there -- and scripts/roost-install draws
# the same distinction in the same words. Case 3b below is the other half.
cxother="$(mktemp -d /tmp/amx.XXXX)"
mkdir -p "$cxother/adapters/codex"
: > "$cxother/adapters/codex/roost-codex-hook"
printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"%s/adapters/codex/roost-codex-hook Stop","timeout":10}]}]}}\n' \
  "$cxother" > "$cxhome/hooks.json"
out="$(rdoctor)"
assert_contains "$out" "different checkout" "doctor spots a roost-codex-hook from another checkout"

# 3b. the same wiring, with that checkout deleted. Still a warning, and still
# not repaired (rewriting a codex handler re-hashes it and silently un-badges
# a machine that had already granted trust) -- but the REASON has to be true.
rm -rf "$cxother"
out="$(rdoctor)"
assert_contains "$out" "no longer exists" \
  "doctor says a codex hook's checkout is gone, not merely 'different'"
case "$out" in
  *"roost-codex-hook from a different checkout"*) s=misleading ;;
  *) s=honest ;;
esac
assert_eq "$s" "honest" "doctor does not blame a different checkout when it is deleted"

# 4. wired to THIS checkout, but never trusted — the silent-failure case
"$HERE/bin/roost" hooks codex | sed -n '/^{/,$p' > "$cxhome/hooks.json"
out="$(rdoctor)"
assert_contains "$out" "codex hooks wired in" "doctor confirms roost's own hooks.json"
assert_contains "$out" "trusted NONE" "doctor reports untrusted hooks rather than inferring consent from the file"
assert_contains "$out" "Trust all and continue" "doctor prints the exact answer the user has to give"

# 5. partially trusted. Real trust entries are keyed
# "<hooks.json path>:<snake_case event>:<group>:<handler>" — captured live from
# codex-cli 0.151.0's config.toml.
{
  printf '[hooks.state."%s:stop:0:0"]\n' "$cxhome/hooks.json"
  printf 'trusted_hash = "sha256:0000"\n'
} > "$cxhome/config.toml"
out="$(rdoctor)"
assert_contains "$out" "only 1 of the five" "doctor counts partially-granted trust instead of calling it done"

# 5b. the four handlers roost registered before #38, and not Interrupt. This is
# every machine that trusted roost's hooks before Interrupt was added, and its
# fix is one more "Trust all and continue", not a hand-edit hunt.
{
  for ev in user_prompt_submit post_tool_use permission_request stop; do
    printf '[hooks.state."%s:%s:0:0"]\n' "$cxhome/hooks.json" "$ev"
    printf 'trusted_hash = "sha256:0000"\n'
  done
} > "$cxhome/config.toml"
out="$(rdoctor)"
assert_contains "$out" "but not Interrupt" "doctor names the one new handler a pre-#38 trust is missing"
assert_contains "$out" "once more" "...and says the fix is to trust once more"

# 6. fully trusted
{
  for ev in user_prompt_submit post_tool_use permission_request stop interrupt; do
    printf '[hooks.state."%s:%s:0:0"]\n' "$cxhome/hooks.json" "$ev"
    printf 'trusted_hash = "sha256:0000"\n'
  done
} > "$cxhome/config.toml"
out="$(rdoctor)"
assert_contains "$out" "trusted all five" "doctor confirms a fully trusted codex install"
case "$out" in
  *"still asks for a timeout codex will not honour"*) s=cries ;;
  *) s=quiet ;;
esac
assert_eq "$s" "quiet" "a current hooks.json draws no timeout warning"

# 6b. the pre-fix hooks.json — roost's own handlers, but Interrupt still asking
# for the 10 that codex clamps to 3. This is every machine installed before the
# timeout moved, and it is the one upgrade that leaves a handler codex has
# already hashed out of step with the file. The config.toml from step 6 is left
# in place on purpose: five trust entries and a stale timeout is exactly the
# state that otherwise reports as healthy.
sed 's/Interrupt", "timeout": 3/Interrupt", "timeout": 10/' \
  "$cxhome/hooks.json" > "$cxhome/hooks.old" && mv "$cxhome/hooks.old" "$cxhome/hooks.json"
out="$(rdoctor)"
assert_contains "$out" "still asks for a timeout codex will not honour" \
  "doctor spots an Interrupt handler left on the old timeout"
assert_contains "$out" "roost install" "...and names the command that rewrites it"
assert_contains "$out" "Trust all and continue" "...and the trust answer, for a codex version that asks for one"
assert_contains "$out" "0.154.0 does not ask" \
  "...and says which version does not ask, so no prompt is not read as a failed install"

# 6c. the same file as the INSTALLER writes it — one handler over five indented
# lines rather than one. Both layouts are legitimate (the merge runs the JSON
# through jq or python3, `roost hooks codex` prints it flat), so a check that
# only read the flat one would miss every machine that ran `roost install`.
{
  printf '{\n  "hooks": {\n    "Interrupt": [\n      {\n        "hooks": [\n          {\n'
  printf '            "type": "command",\n'
  printf '            "command": "%s Interrupt",\n' "$HERE/adapters/codex/roost-codex-hook"
  printf '            "timeout": 10\n'
  printf '          }\n        ]\n      }\n    ]\n  }\n}\n'
} > "$cxhome/hooks.json"
out="$(rdoctor)"
assert_contains "$out" "still asks for a timeout codex will not honour" \
  "doctor spots the old timeout in the installer's indented layout too"

# ...and a 30 is not a 3: the terminator is part of the needle, so a number
# that merely starts with 3 must still be reported.
sed 's/"timeout": 10/"timeout": 30/' \
  "$cxhome/hooks.json" > "$cxhome/hooks.new" && mv "$cxhome/hooks.new" "$cxhome/hooks.json"
out="$(rdoctor)"
assert_contains "$out" "still asks for a timeout codex will not honour" \
  "a timeout of 30 is not mistaken for the 3 codex allows"

# Put the current file back, so the closing exit-status check below runs
# against a healthy install rather than this deliberately broken one.
"$HERE/bin/roost" hooks codex | sed -n '/^{/,$p' > "$cxhome/hooks.json"

# ...and none of it is ever a hard failure: most users do not have codex, and a
# missing adapter for a harness you do not run is not a broken roost.
run_doctor "$EMPTY" PATH="$cxshim:$PATH" CODEX_HOME="$cxhome" COLORTERM=truecolor >/dev/null 2>&1
assert_eq "$?" "0" "the codex checks never fail doctor"

rm -rf "$cxshim" "$cxhome"

# === roost doctor: the adapter advice points at `roost install` ===
# `roost install` performs all five of these fixes in one go, so every warn
# that hands the user a command to paste now names it too.
#
# The paste-command STAYS. The installer cannot run everywhere doctor can:
# the two hook files need python3 or jq to edit, a foreign file at an adapter
# path is left alone rather than replaced, and a read-only home cannot be
# written at all. On any of those machines the pasted command is the only fix
# there is, so the tail is an addition to it and never a replacement -- both
# halves are asserted below, on the same line, for that reason.

# doc_line NEEDLE REPORT -> the first line of REPORT containing NEEDLE, or the
# empty string.
#
# Every assertion in this section is pinned to ONE line through this rather
# than run against the whole report, because "roost install" now appears in
# five separate lines: a whole-output assert_contains would go green on any of
# them, including with the line it names deleted. That exact false pass has
# already happened twice in this plan.
#
# bash's own parameter expansion and `read`, with no `tr` and no `cut`: the
# thin PATHs this file builds elsewhere carry neither, and a silently absent
# `tr` in a pipeline is a no-op that makes the filter match everything.
doc_line() {
  local needle="$1" hay="$2" line found=""
  while IFS= read -r line; do
    case "$line" in
      *"$needle"*) [ -z "$found" ] && found="$line" ;;
    esac
  done <<EOF
$hay
EOF
  printf '%s' "$found"
}

# All four optional harnesses faked onto PATH at once, each pointed at an
# empty home of its own, so one run produces all five "not installed" lines --
# the claude one comes for free, since an empty HOME has no settings.json.
insthome="$(mktemp -d /tmp/amx.XXXX)"
instshim="$(mktemp -d /tmp/amx.XXXX)"
for _h in opencode copilot pi codex; do
  printf '#!/bin/sh\nexit 0\n' > "$instshim/$_h"; chmod +x "$instshim/$_h"
done
out="$(run_doctor "$insthome" COLORTERM=truecolor PATH="$instshim:$PATH" 2>&1)"

l="$(doc_line "opencode found, roost plugin not installed" "$out")"
assert_contains "$l" "ln -s " "doctor still prints the opencode symlink command"
assert_contains "$l" "or run: roost install" "the opencode not-installed line also points at roost install"

l="$(doc_line "copilot found, roost extension not installed" "$out")"
assert_contains "$l" "ln -s " "doctor still prints the copilot symlink command"
assert_contains "$l" "or run: roost install" "the copilot not-installed line also points at roost install"

l="$(doc_line "pi found, roost extension not installed" "$out")"
assert_contains "$l" "ln -s " "doctor still prints the pi symlink command"
assert_contains "$l" "or run: roost install" "the pi not-installed line also points at roost install"

l="$(doc_line "codex found, roost hooks not written" "$out")"
assert_contains "$l" "run: roost hooks codex," "doctor still prints the codex hooks command"
assert_contains "$l" "or run: roost install" "the codex hooks line also points at roost install"

l="$(doc_line "Claude hooks not found in" "$out")"
assert_contains "$l" "run: roost hooks," "doctor still prints the claude hooks command"
assert_contains "$l" "or run: roost install" "the claude hooks line also points at roost install"

# and none of this is a failure: advice is advice
run_doctor "$insthome" COLORTERM=truecolor PATH="$instshim:$PATH" >/dev/null 2>&1
assert_eq "$?" "0" "the adapter advice never fails doctor"
rm -rf "$insthome" "$instshim"

# --- ...and every OTHER state roost install resolves says so too ---
# The five lines above were the "not installed" ones. `roost install` also
# relinks a dangling adapter, merges the codex hooks into a file that has none
# of roost's, sets copilot's EXTENSIONS flag, and rewrites a Claude Stop hook
# that predates --stop-hook -- verified against the real installer, not
# inferred: seeded into one box, `roost install --yes` turned all six warnings
# below into ✓ lines. So each of them carries the tail as well, and
# site/content/docs says every state the installer can resolve does.
fixhome="$(mktemp -d /tmp/amx.XXXX)"
fixshim="$(mktemp -d /tmp/amx.XXXX)"
for _h in opencode copilot pi codex; do
  printf '#!/bin/sh\nexit 0\n' > "$fixshim/$_h"; chmod +x "$fixshim/$_h"
done
mkdir -p "$fixhome/.config/opencode/plugin" "$fixhome/.pi/agent/extensions" \
         "$fixhome/.copilot/extensions/roost" "$fixhome/.codex" "$fixhome/.claude"
ln -s /nonexistent/gone.js  "$fixhome/.config/opencode/plugin/roost.js"
ln -s /nonexistent/gone.ts  "$fixhome/.pi/agent/extensions/roost.ts"
ln -s /nonexistent/gone.mjs "$fixhome/.copilot/extensions/roost/extension.mjs"
printf '%s' '{"theme":"dark"}' > "$fixhome/.copilot/settings.json"
printf '%s' '{"hooks":{"stop":[{"hooks":[{"type":"command","command":"/somebody/else"}]}]}}' \
  > "$fixhome/.codex/hooks.json"
# A Claude Stop hook from before the reply channel existed: roost's own script,
# no --stop-hook. The installer replaces it with the current shape.
#
# $HERE, not "/old/checkout": the subject of this case is the MISSING
# --stop-hook, and doctor now compares the wired command against this
# checkout's own path first. A foreign path would short-circuit into the
# different-checkout warning and this case would stop testing what it names.
printf '%s' '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"'"$HERE"'/scripts/roost-agent-state done"}]}]}}' \
  > "$fixhome/.claude/settings.json"
fixout="$(run_doctor "$fixhome" COLORTERM=truecolor PATH="$fixshim:$PATH" 2>&1)"

for _needle in "opencode plugin symlink at" "copilot extension symlink at" \
               "pi extension symlink at" "copilot extensions are off by default" \
               "does not reference roost-codex-hook" "has no --stop-hook on the Stop hook" \
               "has no StopFailure hook"; do
  l="$(doc_line "$_needle" "$fixout")"
  # That the line fired at all, before asking what it ends with: a needle that
  # matched nothing would make the tail assertion below pass on an empty
  # string in every shell, which is the false pass doc_line already exists for.
  [ -n "$l" ]; assert_true $? "doctor still reports: $_needle"
  assert_contains "$l" "or run: roost install" \
    "the line for '$_needle' points at roost install"
done

run_doctor "$fixhome" COLORTERM=truecolor PATH="$fixshim:$PATH" >/dev/null 2>&1
assert_eq "$?" "0" "the resolvable-state advice never fails doctor"
rm -rf "$fixhome"

# --- a Claude settings.json wired before StopFailure (#55) ---
# Exactly what `roost hooks` prints today, minus the one StopFailure entry: the
# file every machine wired before #55 has. It badges everything else correctly,
# so the only symptom is a failed turn left ⏳ working, which nobody connects
# to a hook that is not there. doctor names it; the installer adds it.
# python3 builds the pre-#55 file; without it that file cannot be made, and the
# warning assertions would fail for the fixture, not for doctor (found by review).
if command -v python3 >/dev/null 2>&1; then
  sfhome="$(mktemp -d /tmp/amx.XXXX)"
  mkdir -p "$sfhome/.claude"
  "$HERE/bin/roost" hooks claude | sed -n '/^{/,$p' > "$sfhome/.claude/settings.json"
  sfout="$(run_doctor "$sfhome" COLORTERM=truecolor 2>&1)"
  case "$sfout" in *"has no StopFailure hook"*) s=warned ;; *) s=quiet ;; esac
  assert_eq "$s" "quiet" "doctor does not warn about StopFailure on a settings.json roost wires today"
  python3 -c 'import json,sys
d=json.load(open(sys.argv[1])); del d["hooks"]["StopFailure"]
json.dump(d, open(sys.argv[1], "w"), indent=2)' "$sfhome/.claude/settings.json"
  sfout="$(run_doctor "$sfhome" COLORTERM=truecolor 2>&1)"
  assert_contains "$sfout" "Claude hooks wired in" "a pre-#55 settings.json is still reported as wired"
  l="$(doc_line "has no StopFailure hook" "$sfout")"
  [ -n "$l" ]; assert_true $? "doctor warns about a settings.json with no StopFailure hook"
  assert_contains "$l" "working" "...saying a failed turn stays working"
  assert_contains "$l" "or run: roost install" "...and pointing at roost install, which adds it"
  rm -rf "$sfhome"
fi

# --- and the states roost install REFUSES must NOT claim it ---
# The installer's second load-bearing property is that a path which is not
# ours is never replaced, and a hook pointing at a different checkout is a hard
# refusal. Telling a user `roost install` fixes either would be a lie, and the
# tail is exactly the kind of thing that gets pasted onto a whole block of
# similar-looking lines. Pinned here so it cannot be.
refhome="$(mktemp -d /tmp/amx.XXXX)"
mkdir -p "$refhome/.config/opencode/plugin" "$refhome/.pi/agent/extensions" \
         "$refhome/.copilot/extensions/roost" "$refhome/.codex"
printf 'somebody else\n' > "$refhome/.config/opencode/plugin/roost.js"
printf 'somebody else\n' > "$refhome/.pi/agent/extensions/roost.ts"
printf 'somebody else\n' > "$refhome/.copilot/extensions/roost/extension.mjs"
# A checkout that EXISTS, so the wording under test is the one this case
# names. A deleted checkout gets a different (and equally install-free)
# warning, covered in case 3b above.
mkdir -p "$refhome/another-checkout/adapters/codex"
: > "$refhome/another-checkout/adapters/codex/roost-codex-hook"
printf '%s' '{"hooks":{"stop":[{"hooks":[{"type":"command","command":"'"$refhome"'/another-checkout/adapters/codex/roost-codex-hook"}]}]}}' \
  > "$refhome/.codex/hooks.json"
refout="$(run_doctor "$refhome" COLORTERM=truecolor PATH="$fixshim:$PATH" 2>&1)"
for _needle in "opencode plugin at" "copilot extension at" "pi extension at" \
               "wires a roost-codex-hook from a different checkout"; do
  l="$(doc_line "$_needle" "$refout")"
  [ -n "$l" ]; assert_true $? "doctor still reports: $_needle"
  case "$l" in
    *"or run: roost install"*) tail_claimed=1 ;;
    *) tail_claimed=0 ;;
  esac
  assert_eq "$tail_claimed" "0" \
    "the line for '$_needle' does NOT point at roost install, which refuses it"
done
rm -rf "$refhome" "$fixshim"

# === roost doctor honours $CLAUDE_SETTINGS ===
# doctor takes this path from roost_adapter_settings (scripts/lib/roost-adapters.sh)
# rather than spelling ${CLAUDE_SETTINGS:-...} out itself, so doctor's report
# and roost install's write can never disagree about which file they mean --
# the divergence that file's header exists to prevent. Nothing covered the
# override before this: every case above exercises the default.
cshome="$(mktemp -d /tmp/amx.XXXX)"
mkdir -p "$cshome/.claude" "$cshome/elsewhere"
# The DEFAULT location is deliberately populated, and with a STALE hook, so
# that an implementation which ignored $CLAUDE_SETTINGS would not merely look
# similar -- it would name this path and warn about amux-agent-state, and both
# assertions below would catch it.
cat > "$cshome/.claude/settings.json" <<'EOF'
{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/path/to/amux/scripts/amux-agent-state done"}]}]}}
EOF
# $HERE, not a made-up path: doctor now compares the wired command against
# THIS checkout's own scripts/roost-agent-state, so a fixture naming somebody
# else's checkout would be warned about rather than reported as wired -- which
# is a different case, tested above, and not what this one is about.
cat > "$cshome/elsewhere/settings.json" <<EOF
{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"$HERE/scripts/roost-agent-state done --stop-hook"}]}]}}
EOF
out="$(run_doctor "$cshome" CLAUDE_SETTINGS="$cshome/elsewhere/settings.json" COLORTERM=truecolor 2>&1)"
assert_contains "$out" "Claude hooks wired in $cshome/elsewhere/settings.json" \
  "doctor checks the file \$CLAUDE_SETTINGS names, not \$HOME/.claude/settings.json"
case "$out" in *"$cshome/.claude/settings.json"*) csleak=1 ;; *) csleak=0 ;; esac
[ "$csleak" -eq 0 ]
assert_true $? "doctor never reads \$HOME/.claude/settings.json when \$CLAUDE_SETTINGS names another file"
rm -rf "$cshome"

# --- a pane running `opencode mini` is named -----------------------------------
# opencode mini never loads roost's opencode 2 plugin (scripts/lib/roost-have.sh
# has the measurement), so its pane never badges and nothing else in the report
# would say why. doctor finds it by the pane's terminal in `ps`.
#
# The stand-in has to LOOK like opencode to ps: its program word must end in
# /opencode and its next word be `mini` — the shape measured for the real
# 2.1.3, `/opt/homebrew/bin/opencode mini --standalone`. perl rewrites its own
# $0, and ps then prints exactly that string (checked on macOS 26 and in
# ubuntu:24.04, where perl is part of the base system). Not a copy of a shell
# named opencode: macOS kills a copied system binary at exec (exit 137, even
# re-signed). The control pane is `opencode -s mini` — a session NAMED mini,
# which must not be flagged.
MN_D="$(mktemp -d /tmp/amx.XXXX)"; MSOCK="$MN_D/s"
tmux -S "$MSOCK" -f /dev/null new-session -d -s mn -c "$MN_D" "perl -e '\$0=\"$MN_D/opencode mini --standalone\"; sleep 600'"
tmux -S "$MSOCK" new-window -d -t mn: -c "$MN_D" "perl -e '\$0=\"$MN_D/opencode -s mini\"; sleep 600'"
mini_pane="$(tmux -S "$MSOCK" list-panes -t mn:0 -F '#{pane_id}')"
ctl_pane="$(tmux -S "$MSOCK" list-panes -t mn:1 -F '#{pane_id}')"
# Wait for both to show in ps, so a slow start reads as a skip, not a pass.
mn_t0="$(tmux -S "$MSOCK" display-message -p -t "$mini_pane" '#{pane_tty}')"; mn_t0="${mn_t0#/dev/}"
n=0; until ps -A -o tty=,args= 2>/dev/null | grep -q "^$mn_t0 .*opencode mini" || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done
out="$(run_doctor "$EMPTY" ROOST_CONFIG_SOCK="$MSOCK" COLORTERM=truecolor 2>&1 || true)"
assert_contains "$out" "$mini_pane (mn:0) is running opencode mini, which does not load roost's opencode plugin" \
  "doctor names a pane running opencode mini"
case "$out" in *"$ctl_pane (mn:1) is running opencode mini"*) r=1 ;; *) r=0 ;; esac
assert_true $r "...and not a pane running opencode -s mini (a session named mini)"
tmux -S "$MSOCK" kill-server 2>/dev/null
rm -rf "$MN_D"

# --- persistent sessions: what saving does (#51, #191 Part 4, spec §4.5, R3) ---
# A throwaway -S server of this file's own, named to doctor through
# ROOST_CONFIG_SOCK (the server doctor reads); the shape directory is keyed
# by that path (§3.1). Saving is on only where a case passes ROOST_SHAPE_DIR.
PS_D="$(mktemp -d /tmp/amx.XXXX)"; PSOCK="$PS_D/s"
. "$HERE/scripts/lib/roost-shape.sh"
PSHAPES="$TMP/shapes"; PSD="$PSHAPES/$(roost_shape_key -S "$PSOCK")"
pdoc() { run_doctor "$EMPTY" ROOST_CONFIG_SOCK="$PSOCK" "$@" 2>&1 || true; }
out="$(run_doctor "$EMPTY" ROOST_SHAPE_DIR= 2>&1 || true)"
assert_contains "$out" "persist: saving off (ROOST_SHAPE_DIR is empty); login restore off" "ROOST_SHAPE_DIR empty: saving off, said with both halves"
out="$(run_doctor "$EMPTY" ROOST_SHAPE_DIR="$PSHAPES" 2>&1 || true)"
assert_contains "$out" "persist: saving on; login restore off (" "saving on: both halves named"
tmux -S "$PSOCK" -f /dev/null new-session -d -s d 'ENV= exec /bin/sh'
out="$(pdoc ROOST_SHAPE_DIR="$PSHAPES")"
assert_contains "$out" "no save since this server started" "a running server with no save of its own boot: warned"
out="$(pdoc ROOST_SHAPE_DIR=)"
case "$out" in *"no save since"*) r=1 ;; *) r=0 ;; esac
assert_true $r "...but not with saving off (off by choice)"
env -u TMUX -u TMUX_PANE ROOST_SOCKET="$PSOCK" ROOST_SHAPE_DIR="$PSHAPES" "$HERE/bin/roost" save >/dev/null 2>&1
out="$(pdoc ROOST_SHAPE_DIR="$PSHAPES")"
case "$out" in *"no save since"*) r=1 ;; *) r=0 ;; esac
assert_true $r "a server whose newest save is its own: no such line"
assert_contains "$out" "last save " "...and the line names the last save"
printf 'saved 2026-11-02T10:00:00Z\nstep publish\nexit 7\n' > "$PSD/save.err"
out="$(pdoc ROOST_SHAPE_DIR="$PSHAPES")"
assert_contains "$out" "the last save failed at step 'publish' with exit 7" "a planted save.err: warned, quoting its step and exit code"
rm -f "$PSD/save.err"
sleep 600 & PLIVE=$!
mkdir -p "$PSD/lock"; ln -s "$PLIVE $(roost_shape__lstart "$PLIVE")" "$PSD/lock/owner"; touch -h -t 202001010000 "$PSD/lock/owner"
mkdir -p "$PSD/restoring"; ln -s "$PLIVE $(roost_shape__lstart "$PLIVE")" "$PSD/restoring/owner"; touch -h -t 202001010000 "$PSD/restoring/owner"
out="$(pdoc ROOST_SHAPE_DIR="$PSHAPES")"
assert_contains "$out" "lock/ has been held by pid $PLIVE" "a lock/ with one live owner over 60 s: warned, its pid named"
assert_contains "$out" "restoring/ has been held by pid $PLIVE" "...and a restoring/ likewise"
kill "$PLIVE" 2>/dev/null; wait "$PLIVE" 2>/dev/null; rm -rf "$PSD/lock" "$PSD/restoring"
if [ "$(id -u)" != 0 ]; then
  tmux -S "$PSOCK" kill-server; sleep 0.3
  tmux -S "$PSOCK" -f /dev/null new-session -d -s d 'ENV= exec /bin/sh'
  chmod 500 "$PSD"
  env -u TMUX -u TMUX_PANE ROOST_SOCKET="$PSOCK" ROOST_SHAPE_DIR="$PSHAPES" "$HERE/bin/roost" save --auto --trigger save >/dev/null 2>&1
  out="$(pdoc ROOST_SHAPE_DIR="$PSHAPES")"
  assert_contains "$out" "no save since this server started" "a read-only shape directory: the no-save line shows it"
  case "$out" in *"the last save failed"*) r=1 ;; *) r=0 ;; esac
  assert_true $r "...with no save.err line (none can be written there)"
  chmod 700 "$PSD"
else
  printf '  SKIP: a read-only shape directory (running as root)\n'
fi
# A harness with no recorded conversation, and a disagreeing identity. The
# "harness" is a process NAMED claude, built the way tests/lib-shape.sh builds
# its stub (stub_build_bin uses roost_test_named_sleep: tmux reads the
# executable's own name, and on macOS a link or a copy of /bin/sleep reads
# `sleep` or is killed at exec).
mkdir -p "$TMP/fakebin"
roost_test_named_sleep "$TMP/fakebin/claude" || exit 1
tmux -S "$PSOCK" new-window -d -t '=d:' "$TMP/fakebin/claude 600"
q="$(tmux -S "$PSOCK" new-window -d -P -F '#{pane_id}' -t '=d:' 'ENV= exec /bin/sh')"
tmux -S "$PSOCK" set -p -t "$q" @roost-harness claude \; set -p -t "$q" @roost-session 3fa3c0de-0000-4abc-8def-000000000001
sleep 0.5
out="$(pdoc ROOST_SHAPE_DIR=)"
assert_contains "$out" "1 pane(s) run a harness with no recorded conversation (claude)" "N panes run a harness with no recorded conversation"
assert_contains "$out" "1 pane(s) carry an identity that disagrees with what they run (claude)" "M carry a disagreeing identity"
# The login half (#192, Task 5.9). `persist on`, write-only, for the server
# name this shape directory is keyed by, with the same homes run_doctor
# gives doctor, so the roots match; uname and launchctl are the recording
# stubs of tests/lib-shape.sh (no real launchctl, ever).
. "$HERE/tests/lib-shape.sh"
PSTUBS="$TMP/persist-stubs"; persist_stubs "$PSTUBS"
export PERSIST_LOG="$TMP/persist.log"
PNAME="${PSD##*/}"
penv() { env HOME="$EMPTY" XDG_CONFIG_HOME="$EMPTY/.config" XDG_DATA_HOME="$EMPTY/.local/share" \
  COPILOT_HOME="$EMPTY/.copilot" PI_CODING_AGENT_DIR="$EMPTY/.pi/agent" CODEX_HOME="$EMPTY/.codex" \
  CLAUDE_CONFIG_DIR="$EMPTY/.claude" CLAUDE_SETTINGS="$EMPTY/.claude/settings.json" \
  ROOST_SHAPE_DIR="$PSHAPES" STUB_UNAME=Darwin PATH="$PSTUBS:$PATH" "$@"; }
pdoc2() { run_doctor "$EMPTY" ROOST_CONFIG_SOCK="$PSOCK" ROOST_SHAPE_DIR="$PSHAPES" STUB_UNAME=Darwin PATH="$PSTUBS:$PATH" "$@" 2>&1 || true; }
penv env -u TMUX -u TMUX_PANE ROOST_PERSIST_WRITE_ONLY=1 "$HERE/bin/roost" persist on --name "$PNAME" >/dev/null 2>&1
env -u TMUX -u TMUX_PANE ROOST_SOCKET="$PSOCK" ROOST_SHAPE_DIR="$PSHAPES" "$HERE/bin/roost" save >/dev/null 2>&1
out="$(pdoc2)"
assert_contains "$out" "persist: saving on; login restore on for '$PNAME' (launchd, unit names this checkout; roots match; last save " \
  "persist on: the line names the unit, this checkout, the roots and the last save"
assert_contains "$out" "; 0 pending)" "...and the pending count"
case "$out" in *"login unit runs"*|*"roots you do not have"*|*"not resumed yet"*) r=1 ;; *) r=0 ;; esac
assert_true $r "...and no persist warning while all of it holds"
PUNIT="$EMPTY/Library/LaunchAgents/dev.roosting.roost.$PNAME.plist"
cp "$PUNIT" "$TMP/unit.keep"
sed "s|$(cd -P "$HERE" && pwd)/bin/roost|/elsewhere/bin/roost|" "$TMP/unit.keep" > "$PUNIT"
out="$(pdoc2)"
assert_contains "$out" "unit names another checkout" "a unit that runs another checkout: said in the line"
assert_contains "$out" "the login unit runs /elsewhere/bin/roost, not this checkout" "...and warned"
cp "$TMP/unit.keep" "$PUNIT"
cp "$PSD/service.env" "$TMP/env.keep"
sed "s|^CODEX_HOME=.*|CODEX_HOME=/nowhere/codex|;s|^PATH=.*|PATH=/nonexistent|" "$TMP/env.keep" > "$PSD/service.env"
cp "$PSD/service.env" "$TMP/env.edited"
printf '\npane d:9.0\nid %%99\ncwd /\nharness claude\nsession_id 3fa3c0de-0000-4abc-8def-000000000009\n' >> "$PSD/shape"
out="$(pdoc2)"
assert_contains "$out" "service.env names roots you do not have: CODEX_HOME (unit: /nowhere/codex" "service.env with a root the caller lacks: warned, naming it"
assert_contains "$out" "the login unit's PATH has no claude, which the newest save names" "its PATH lacks a harness the newest save names: warned"
cmp -s "$TMP/env.edited" "$PSD/service.env"; assert_true $? "an edited service.env is byte for byte the same after roost doctor"
cp "$TMP/env.keep" "$PSD/service.env"
pb="$(tmux -S "$PSOCK" display -p '#{start_time}-#{pid}')"
mkdir -p "$PSD/pending/$pb"; printf 'was %%1\nharness claude\n' > "$PSD/pending/$pb/%5"
printf 'store miss\nwas %%2\nharness claude\n' > "$PSD/pending/$pb/%6.failed"
out="$(pdoc2)"
assert_contains "$out" "; 2 pending)" "this boot's pending record: counted in the line"
assert_contains "$out" "2 agent(s) of this server are not resumed yet (1 waiting, 1 failed)" "...and warned, waiting and failed apart"
rm -rf "$PSD/pending"
sleep 600 & PLIVE=$!
mkdir -p "$PSD/resuming"; ln -s "$PLIVE $(roost_shape__lstart "$PLIVE")" "$PSD/resuming/owner"; touch -h -t 202001010000 "$PSD/resuming/owner"
out="$(pdoc2)"
assert_contains "$out" "resuming/ has been held by pid $PLIVE" "a resuming/ held over 60 s: warned, its pid named"
kill "$PLIVE" 2>/dev/null; wait "$PLIVE" 2>/dev/null; rm -rf "$PSD/resuming"
assert_eq "$(cat "$PERSIST_LOG" 2>/dev/null)" "" "doctor called no launchctl or systemctl"
penv ROOST_PERSIST_WRITE_ONLY=1 "$HERE/bin/roost" persist off --name "$PNAME" >/dev/null 2>&1
out="$(pdoc2)"
assert_contains "$out" "persist: saving on; login restore off (roost persist on restores the fleet at login" "persist off: login restore off, and how to turn it on"
# A decline at the restore offer (#191 Part 7, §4.5, §4.8): `declined` is a
# hard link to the save a person turned down, and the persist line names it
# by STAMP-GEN, with the command that brings it back.
case "$out" in *"declined at the restore offer"*) r=1 ;; *) r=0 ;; esac
assert_true $r "no declined file: the persist line names no decline"
ln "$PSD/shape" "$PSD/declined"
dsg="$(sed -n 's/^saved //p;/^$/q' "$PSD/declined" | tr -d ':-')-$(sed -n 's/^gen //p;/^$/q' "$PSD/declined")"
out="$(pdoc2)"
pl="$(printf '%s\n' "$out" | grep 'persist: saving on' | head -1)"
case "$pl" in *"; declined at the restore offer: $dsg (roost restore --from $dsg)") r=0 ;; *) r=1 ;; esac
assert_true $r "a declined save: the persist line ends naming it and the way back ($pl)"
# #234: the save starts with `#` notes; the same save without them (a save an
# older roost wrote) — as shape and as declined — gives the same persist line.
assert_eq "$(head -c 1 "$PSD/shape")" "#" "(the control) the save doctor read starts with its notes"
grep -v '^#' "$PSD/shape" > "$PSD/shape.old"; chmod 600 "$PSD/shape.old"
rm -f "$PSD/declined"; mv -f "$PSD/shape.old" "$PSD/shape"; ln "$PSD/shape" "$PSD/declined"
out="$(pdoc2)"
assert_eq "$(printf '%s\n' "$out" | grep 'persist: saving on' | head -1)" "$pl" "doctor: the same persist line for a save with notes and without"
rm -f "$PSD/declined"
tmux -S "$PSOCK" kill-server 2>/dev/null; rm -rf "$PS_D"

# --- nothing escaped the sandbox --------------------------------------------
# Last, because both halves have to see every invocation above. Same shape,
# and the same order of operations, as tests/test-install.sh's: check the
# detector, then ask it about the real thing. "Found nothing" is exactly what
# a detector aimed at the wrong path also says, and this suite has been fooled
# by that shape more than once -- a probe pointed at a filename the code never
# reads, a `tr` that silently deleted its own input.
#
# The read half first, because it is the one that fires here. doctor never
# writes, so a variable this file forgot does not leave a file behind; it
# produces a REPORT LINE naming a path under $CANARY. run_doctor logged every
# line of every run for this.
#
# The detector's own check is one deliberately unpinned run -- exactly the bug
# this file had -- which must name the canary in its own report. It is kept
# out of the log on purpose: it does not go through run_doctor.
leak="$("$DOC" 2>&1 || true)"
assert_contains "$leak" "$CANARY" \
  "an unpinned roost doctor run names the canary (the read detector can see a leak)"

case "$(cat "$TMP/every-report" 2>/dev/null)" in
  *"$CANARY"*) named=1 ;;
  *)           named=0 ;;
esac
assert_eq "$named" "0" "no roost doctor invocation read outside its own sandbox"

# The write half. It reports nothing today and is expected to: doctor is
# read-only. It is here because the canary is one guard, not two, and because
# the first thing that ever writes through this file -- doctor gaining a
# cache, a later case reaching for `roost install` -- lands in it.
mkdir -p "$CANARY"; : > "$CANARY/detector-check"
assert_contains "$(canary_leaks)" "detector-check" \
  "the sandbox canary reports a file when there is one"
rm -f "$CANARY/detector-check"

assert_eq "$(canary_leaks)" "" \
  "no roost doctor invocation wrote outside its sandbox"
