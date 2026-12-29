#!/usr/bin/env bash
# tests/test-session-context.sh — scripts/roost-session-context must tell a
# Claude session it is inside roost, and must say NOTHING anywhere else.
#
# SAFETY, and it is not optional. Two of the things under test here resolve a
# tmux server by NAME when $ROOST_SOCKET is unset, and `-L roost` by name is
# the developer's live server, holding real agents:
#
#   - bin/roost's socket rule falls through to it (that fallthrough is the
#     whole subject of the negative case below)
#   - scripts/roost-doctor reaches a live server through roost_opt/roost_cfg_tmux
#
# `-L NAME` resolves under $TMUX_TMPDIR, so this file points that at a
# throwaway directory before running anything and creates its own inert
# `-L roost` server inside it. A run of this file therefore reaches an empty
# socket dir instead of real work, which is what makes it safe to exercise the
# fallthrough deliberately rather than tiptoeing around it.
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SC="$HERE/scripts/roost-session-context"

# Short dirs — the ~104-char unix socket limit silently corrupts long paths.
tmpdir="$(mktemp -d /tmp/amx.XXXX)"
export TMUX_TMPDIR="$tmpdir"
# ...and refuse to go on if that did not take. This file starts a `-L NAME`
# server, which without the line above would land in the REAL /tmp/tmux-<uid>/
# beside the author's live agents (AGENTS.md §2). The guard exits 1 rather
# than warning, so tests/run.sh reports this file as died-mid-run instead of
# letting a green count hide it. See tests/lib.sh for what it refuses.
roost_test_tmux_named_guard

# The socket path ENDS IN /roost on purpose: that suffix is the rule
# scripts/lib/roost-socket.sh applies to answer "am I inside a roost server",
# so the fixed name roost_test_server gives you (.../s) would not be
# recognised and every assertion below would pass for the wrong reason.
sdir="$(mktemp -d /tmp/amx.XXXX)"; s="$sdir/roost"
# A second server whose socket is NOT named roost — a stand-in for the user's
# ordinary everyday tmux, for the negative case.
ndir="$(mktemp -d /tmp/amx.XXXX)"; n="$ndir/plain"
trap 'tmux -L roost kill-server 2>/dev/null; tmux -S "$s" kill-server 2>/dev/null; tmux -S "$n" kill-server 2>/dev/null; rm -rf "$sdir" "$ndir" "$tmpdir"' EXIT

tmux -S "$s" -f /dev/null new-session -d -x 200 -y 50 'ENV= exec /bin/sh'
tmux -S "$n" -f /dev/null new-session -d -x 200 -y 50 'ENV= exec /bin/sh'
# The inert stand-in for the shared production server. It exists so the
# negative case below has something to WRONGLY find: without a `-L roost`
# server running, `roost whoami` would fail for lack of a server rather than
# for the reason the guard is meant to catch, and the test would pass on
# unfixed code.
tmux -L roost -f /dev/null new-session -d -x 200 -y 50 'ENV= exec /bin/sh'

spane="$(tmux -S "$s" display -p '#{pane_id}')"; spid="$(tmux -S "$s" display -p '#{pid}')"
npane="$(tmux -S "$n" display -p '#{pane_id}')"; npid="$(tmux -S "$n" display -p '#{pid}')"

# `env -u ROOST_SOCKET` rather than merely not setting it: the suite may be run
# from a shell that has it exported, and the whole point of both cases is which
# server gets resolved with NOTHING hand-pointing the way.
in_roost()  { env -u ROOST_SOCKET TMUX="$s,$spid,0" TMUX_PANE="$spane" "$@"; }
in_plain()  { env -u ROOST_SOCKET TMUX="$n,$npid,0" TMUX_PANE="$npane" "$@"; }

ctx() { python3 -c 'import json,sys; print(json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"])'; }

# --- inside roost: the JSON contract -----------------------------------------

out="$(in_roost "$SC" </dev/null 2>/dev/null)"

# Valid JSON is the first thing to pin, because invalid JSON here is SILENT:
# Claude Code starts the session with no context and prints nothing about it.
if printf '%s' "$out" | python3 -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null; then
  ROOST_TESTS_PASS=$((ROOST_TESTS_PASS+1)); printf '  PASS: %s\n' "the hook emits parseable JSON"
else
  ROOST_TESTS_FAIL=$((ROOST_TESTS_FAIL+1)); printf '  FAIL: %s\n       [%s]\n' "the hook emits parseable JSON" "$out"
fi

ev="$(printf '%s' "$out" | python3 -c 'import json,sys; print(json.load(sys.stdin)["hookSpecificOutput"]["hookEventName"])' 2>/dev/null)"
# Claude Code matches this string to decide the payload is a SessionStart
# result. Any other value and additionalContext is ignored — again silently.
assert_eq "$ev" "SessionStart" "hookEventName is exactly SessionStart"

text="$(printf '%s' "$out" | ctx 2>/dev/null)"
nick="$(tmux -S "$s" show -pqv -t "$spane" @roost-nick)"
roost_id="$(tmux -S "$s" show -pqv -t "$spane" @roost-id)"
assert_contains "$text" "This pane is $nick ($roost_id, $spane)" "the injected context starts with the name and stable address"
assert_contains "$text" "$spane" "the injected context names this pane's own id"
assert_contains "$text" "roost split" "the injected context steers at roost split"
assert_contains "$text" "roost send" "the injected context steers at roost send"
assert_contains "$text" "kill-server" "the injected context carries the kill-server warning"

# A real newline, not the two characters backslash-n. The text is built by a
# heredoc that writes JSON's own \n escape, so this asserts the escape survived
# as an escape and was not double-written into the literal string.
case "$text" in
  *"$(printf '\n')"*) ROOST_TESTS_PASS=$((ROOST_TESTS_PASS+1)); printf '  PASS: %s\n' "the injected context has real line breaks" ;;
  *) ROOST_TESTS_FAIL=$((ROOST_TESTS_FAIL+1)); printf '  FAIL: %s\n       [%s]\n' "the injected context has real line breaks" "$text" ;;
esac

# No systemMessage. It is a valid field for this event and deliberately unused:
# it prints a line to the USER on every session start, on every machine with
# the hook wired, forever.
has_sm="$(printf '%s' "$out" | python3 -c 'import json,sys; print("yes" if "systemMessage" in json.load(sys.stdin) else "no")' 2>/dev/null)"
assert_eq "$has_sm" "no" "the hook prints no systemMessage at the user"

# --- a restored pane: Claude learns the id it had (#191 Part 3, §5.4 item 3) ---
# SessionStart fires on a resume, so a resumed Claude is told its NEW id
# anyway; with @roost-was set it is told the old one too. Without it, the
# output is byte-identical to the case above.
base="$out"
tmux -S "$s" set-option -p -t "$spane" @roost-was %930
out2="$(in_roost "$SC" </dev/null 2>/dev/null)"
text2="$(printf '%s' "$out2" | ctx 2>/dev/null)"
assert_contains "$text2" "This pane is $nick ($roost_id, $spane) (it was %930 before a restore)" "with @roost-was %930: the context adds the id it had before the restore"
assert_eq "$(printf '%s' "$out2" | sed 's/ (it was %930 before a restore)//')" "$base" "...and nothing else changes"
tmux -S "$s" set-option -pu -t "$spane" @roost-was
out3="$(in_roost "$SC" </dev/null 2>/dev/null)"
assert_eq "$out3" "$base" "without @roost-was: byte-identical"
tmux -S "$s" set-option -p -t "$spane" @roost-was 'x; rm -rf /'
out4="$(in_roost "$SC" </dev/null 2>/dev/null)"
assert_eq "$out4" "$base" "a @roost-was that is not a pane id is ignored"
tmux -S "$s" set-option -pu -t "$spane" @roost-was

# --- outside roost: silence ---------------------------------------------------

# The regression this file exists for. From a pane in the user's ORDINARY tmux,
# with a roost server running and $ROOST_SOCKET unset, `roost whoami` prints an
# id and exits 0 — it resolves the production server BY NAME and asks it about
# the caller's pane id, which on that server is a real pane belonging to a
# stranger. A hook that trusted whoami alone therefore told an agent in the
# user's everyday tmux that it was inside roost, and handed it another agent's
# address to `roost send` into. Measured, not reasoned about.
out="$(in_plain "$SC" </dev/null 2>&1)"; rc=$?
assert_eq "$out" "" "an ordinary non-roost tmux gets no context injected"
assert_eq "$rc" "0" "an ordinary non-roost tmux gets exit 0"

# Belt and braces: whoami really does answer for that pane, so the assertion
# above is pinning the guard and not an accident of the server being missing.
who="$(in_plain "$HERE/bin/roost" whoami 2>/dev/null)"
assert_prefix "$who" "p-" "roost whoami still resolves an id outside roost (which is why the guard cannot use it alone)"

# No tmux at all — a plain terminal, the ordinary case for anyone who wired the
# hook globally and is not using roost right now.
out="$(env -u TMUX -u TMUX_PANE -u ROOST_SOCKET "$SC" </dev/null 2>&1)"; rc=$?
assert_eq "$out" "" "outside tmux entirely the hook prints nothing"
assert_eq "$rc" "0" "outside tmux entirely the hook exits 0"

# Exit 2 is the one code that must never appear: Claude Code reads it as BLOCK
# and refuses to start the session at all. Assert it explicitly rather than
# leaving it implied by the two exit-0 checks above, because that is the
# failure a future edit would introduce and nothing else would name.
in_roost "$SC" </dev/null >/dev/null 2>&1
assert_eq "$?" "0" "the hook never exits 2 (which would block session start)"

# --- roost hooks claude wires it ----------------------------------------------

hooks="$("$HERE/bin/roost" hooks claude 2>/dev/null | grep -v '^#')"
if printf '%s' "$hooks" | python3 -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null; then
  ROOST_TESTS_PASS=$((ROOST_TESTS_PASS+1)); printf '  PASS: %s\n' "roost hooks claude is still valid JSON"
else
  ROOST_TESTS_FAIL=$((ROOST_TESTS_FAIL+1)); printf '  FAIL: %s\n' "roost hooks claude is still valid JSON"
fi

got="$(printf '%s' "$hooks" | python3 -c '
import json,sys
h = json.load(sys.stdin)["hooks"]["SessionStart"]
print(h[0]["matcher"], h[0]["hooks"][0]["type"], h[0]["hooks"][0]["command"].split("/")[-1])
' 2>/dev/null)"
# The matcher is "*" on purpose: SessionStart fires for startup, resume, clear,
# compact and fork, and not one of those leaves the preamble in the context.
# Naming a subset would also silently skip whichever source is added next.
assert_eq "$got" "* command roost-session-context" \
  "roost hooks claude wires SessionStart to roost-session-context for every source"

# The four state hooks must survive the addition. This is the check that would
# catch an edit to that heredoc that added SessionStart by breaking something.
for ev in UserPromptSubmit Notification PostToolUse Stop; do
  assert_contains "$hooks" "\"$ev\"" "roost hooks claude still wires $ev"
done

# --- doctor names a settings file that is missing it ---------------------------

# Pin doctor's reach at inert values, exactly as tests/test-doctor.sh does: it
# reads saved glyph config and shells out to roost-notify, and both fall back
# to `-L roost` when these are unset.
export ROOST_CONFIG_SOCK="/nonexistent/roost-session-context-test-sock"
export ROOST_NOTIFY_SOCK="/nonexistent/roost-session-context-test-sock"
cfgdir="$(mktemp -d /tmp/amx.XXXX)"
setdir="$(mktemp -d /tmp/amx.XXXX)"

# doctor reads every harness home, so every doctor call below runs through
# doc(), which redirects them all into $dhome (AGENTS.md section 8); only
# XDG_CONFIG_HOME and CLAUDE_SETTINGS are each case's own. The sandbox canary
# from tests/test-install.sh is exported first: a variable doc() forgets is
# inherited from the canary, not from the developer. CLAUDE_CONFIG_DIR is in
# the set because doctor reads the roost skill link from
# $CLAUDE_CONFIG_DIR/skills (#208); a fake claude on PATH makes that read
# happen here, on CI too, so the check at the end can see which folder it was.
CANARY="$setdir/canary"
export ZDOTDIR="$CANARY/zdot" XDG_CONFIG_HOME="$CANARY/xdg-config" XDG_DATA_HOME="$CANARY/xdg-data" \
  COPILOT_HOME="$CANARY/copilot" PI_CODING_AGENT_DIR="$CANARY/pi/agent" CODEX_HOME="$CANARY/codex" \
  CLAUDE_SETTINGS="$CANARY/claude/settings.json" CLAUDE_CONFIG_DIR="$CANARY/claude-config"
dhome="$setdir/dhome"; mkdir -p "$dhome"
dshim="$setdir/dshim"; mkdir -p "$dshim"; printf "#!/bin/sh\nexit 0\n" > "$dshim/claude"; chmod +x "$dshim/claude"
doc() { # doc XDG_CONFIG_HOME CLAUDE_SETTINGS -- roost-doctor, sandboxed
  env HOME="$dhome" ZDOTDIR="$dhome" XDG_CONFIG_HOME="$1" XDG_DATA_HOME="$dhome/d" \
    COPILOT_HOME="$dhome/c" PI_CODING_AGENT_DIR="$dhome/p" CODEX_HOME="$dhome/cx" \
    CLAUDE_SETTINGS="$2" CLAUDE_CONFIG_DIR="$dhome/cc" PATH="$dshim:$PATH" \
    COLORTERM=truecolor "$HERE/scripts/roost-doctor"
}

# A settings file in the shape someone gets by copying `roost hooks` BEFORE
# this hook existed: the four state hooks, no SessionStart.
# $HERE, not "/x": doctor now compares the wired command against THIS
# checkout's own scripts/roost-agent-state before it checks anything else, so
# a made-up path short-circuits into the different-checkout warning and this
# case stops testing the thing it names.
printf '{"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"%s/scripts/roost-agent-state working"}]}],"Stop":[{"hooks":[{"type":"command","command":"%s/scripts/roost-agent-state done --stop-hook"}]}]}}\n' \
  "$HERE" "$HERE" > "$setdir/old.json"
out="$(doc "$cfgdir" "$setdir/old.json" 2>&1)"
assert_contains "$out" "no SessionStart hook" "doctor names a settings file wired before SessionStart existed"

# ...and it stays a WARNING. Most of doctor's optional checks must never fail
# the required-check exit code, and a missing context hook costs guidance, not
# correctness.
doc "$cfgdir" "$setdir/old.json" >/dev/null 2>&1
assert_eq "$?" "0" "a missing SessionStart hook does not fail doctor"

# The same file with the hook added draws no such warning.
printf '{"hooks":{"SessionStart":[{"matcher":"*","hooks":[{"type":"command","command":"/x/scripts/roost-session-context"}]}],"UserPromptSubmit":[{"hooks":[{"type":"command","command":"/x/scripts/roost-agent-state working"}]}],"Stop":[{"hooks":[{"type":"command","command":"/x/scripts/roost-agent-state done --stop-hook"}]}]}}\n' \
  > "$setdir/new.json"
out="$(doc "$cfgdir" "$setdir/new.json" 2>&1)"
case "$out" in
  *"no SessionStart hook"*) ROOST_TESTS_FAIL=$((ROOST_TESTS_FAIL+1)); printf '  FAIL: %s\n' "doctor is quiet when the SessionStart hook is wired" ;;
  *) ROOST_TESTS_PASS=$((ROOST_TESTS_PASS+1)); printf '  PASS: %s\n' "doctor is quiet when the SessionStart hook is wired" ;;
esac

# Nothing read or written through an inherited home: the last doctor run named
# the sandbox's claude skill folder and never the canary's, and the canary
# is still empty.
assert_contains "$out" "$dhome/cc/skills/roost" "doctor reads the claude skill folder in the sandbox"
case "$out" in *"$CANARY"*) r=leaked ;; *) r=sandboxed ;; esac
assert_eq "$r" "sandboxed" "doctor read nothing through an inherited home"
assert_eq "$(find "$CANARY" -mindepth 1 2>/dev/null)" "" "doctor wrote nothing outside its sandbox"

rm -rf "$cfgdir" "$setdir"

# --- R4: a headless Claude in the pane's own shell keeps out of its key ------
# Probe 1.5 (docs/airig/probes/persist-1-nested-claude.md, Claude Code
# 2.1.312, measured once): a `claude -p` the pane's own Claude ran through its
# Bash tool fired this same SessionStart hook in the same pane, and the pane's
# @roost-session moved to the child's throwaway id. The child's environment
# had CLAUDE_CODE_ENTRYPOINT=sdk-cli and CLAUDE_CODE_SESSION_ATTENDED=0; the
# interactive session's had cli and 1. Records are on for these cases, so the
# pane record is checked as well as the option.
recdir="$(mktemp -d)"
sboot="$(tmux -S "$s" display -p '#{start_time}-#{pid}')"
payload() { printf '{"hook_event_name":"SessionStart","source":"%s","session_id":"%s","transcript_path":"/tmp/r4/%s.jsonl","cwd":"/tmp"}' "$1" "$2" "$2"; }
hook() { # ENV... -- SOURCE ID : runs the hook in the roost pane with that environment
  local -a e=(); while [ "$1" != -- ]; do e+=("$1"); shift; done; shift
  payload "$1" "$2" | in_roost env -u CLAUDE_CODE_ENTRYPOINT -u CLAUDE_CODE_SESSION_ATTENDED \
    ROOST_RECORD_DIR="$recdir" ${e[@]+"${e[@]}"} "$SC" 2>/dev/null
}
sess() { tmux -S "$s" show -pqv -t "$spane" @roost-session; }
recsess() { cat "$recdir/$sboot/${spane#%}/session_id" 2>/dev/null; }
hook CLAUDE_CODE_ENTRYPOINT=cli CLAUDE_CODE_SESSION_ATTENDED=1 -- startup aaaa-1 >/dev/null
assert_eq "$(sess)|$(recsess)" "aaaa-1|aaaa-1" "(control) the interactive session identifies the pane as A"
out="$(hook CLAUDE_CODE_ENTRYPOINT=sdk-cli CLAUDE_CODE_SESSION_ATTENDED=0 -- startup bbbb-2)"; rc=$?
assert_eq "$(sess)|$(recsess)" "aaaa-1|aaaa-1" "R4: a headless child (sdk-cli, unattended) does not take over the pane's key or its record"
assert_eq "$rc" "0" "...the hook still exits 0"
assert_contains "$out" "additionalContext" "...and still gives the child its context"
hook CLAUDE_CODE_ENTRYPOINT=sdk-cli -- resume bbbb-2 >/dev/null
assert_eq "$(sess)" "aaaa-1" "R4: CLAUDE_CODE_ENTRYPOINT=sdk-cli alone is enough (a child's --resume)"
hook CLAUDE_CODE_SESSION_ATTENDED=0 -- startup bbbb-2 >/dev/null
assert_eq "$(sess)" "aaaa-1" "R4: CLAUDE_CODE_SESSION_ATTENDED=0 alone is enough"
hook CLAUDE_CODE_ENTRYPOINT=cli CLAUDE_CODE_SESSION_ATTENDED=1 -- clear cccc-3 >/dev/null
assert_eq "$(sess)|$(recsess)" "cccc-3|cccc-3" "the interactive values still re-identify (a /clear or a resume)"
hook -- startup dddd-4 >/dev/null
assert_eq "$(sess)" "dddd-4" "neither variable set (an older Claude): today's behaviour, it re-identifies"
rm -rf "$recdir"
exit 0
