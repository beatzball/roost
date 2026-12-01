#!/usr/bin/env bash
# tests/test-send-after-spawn.sh — `roost send` right after `roost spawn` must
# not type into a trust dialog that has not drawn yet (#311).
#
# The bug: `p=$(roost spawn N harness); roost send "$p" ...` reached the pane
# before the harness had drawn anything. No badge, an empty screen, so send's
# trust-dialog screen check passed; the text and the Enter waited in the
# terminal, and the dialog took them when it drew. Live, codex 0.171.0 was
# left trusting the folder and Claude Code 2.1.333 exited.
#
# INSTRUMENTED: no real harness runs here. A stand-in draws NOTHING until a
# flag file appears (or for a number of seconds) and then one of the two
# measured dialog screens (tests/fixtures/trust-claude.txt, trust-codex.txt),
# then reads lines from the terminal. Each line it reads goes into its own log
# first, so a test can prove what was typed into it and that no Enter reached
# it: a line is only read once an Enter ends it.
#
# The dialog draws at three moments, set by when the test touches the flag:
# before send's first look, between that look and the Enter, and after the
# Enter would have landed. Each must be refused with exit 3, nothing on the
# screen and nothing in the log. On the code before #311 the second and third
# typed into the dialog. The trust watcher is turned off (ROOST_TRUST_LOOK=0)
# unless a case says so, so that what is pinned is send's own wait and not
# the watcher's badge.
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOST="$HERE/bin/roost"

work="$(mktemp -d /tmp/amx.XXXX)"
work="$(cd -P "$work" && pwd)"
s="$work/s"
export HOME="$work/home" XDG_CONFIG_HOME="$work/home/config" XDG_STATE_HOME="$work/home/state" \
       XDG_DATA_HOME="$work/home/data" CODEX_HOME="$work/home/codex" COPILOT_HOME="$work/home/copilot"
mkdir -p "$HOME"
export ROOST_EVENTS="$work/events" ROOST_SHAPE_DIR="$work/shapes"
export ROOST_TRUST_LOOK=0
trap 'tmux -S "$s" kill-server 2>/dev/null; rm -rf "$work"' EXIT

# The first pane, and this file, start in the run's own folder: a `send-keys
# -t ""` goes to the active pane (see tests/test-trust-watch.sh).
cd "$work"
unset ROOST_HOME ROOST_TMUX ROOST_WIRING_DIR TMUX TMUX_PANE
export ROOST_SOCKET="$s"
tmux -S "$s" -f /dev/null new-session -d -s main -x 200 -y 50 -c "$work" 'ENV= exec /bin/sh'
tmux -S "$s" set-option -g default-shell /bin/sh
T() { tmux -S "$s" "$@"; }
opt() { T show-options -pqv -t "$1" "$2" 2>/dev/null; }
now_ms() { python3 -c 'import time; print(int(time.time() * 1000))'; }
# until_screen PANE TEXT [TENTHS] — wait, bounded, for TEXT on the screen.
until_screen() { local n="${3:-100}"; while [ "$n" -gt 0 ]; do T capture-pane -p -t "$1" | grep -qF -- "$2" && return 0; sleep 0.1; n=$((n - 1)); done; return 1; }
# until_file FILE TEXT — wait, bounded, for TEXT in FILE.
until_file() { local n=100; while [ "$n" -gt 0 ]; do grep -qF -- "$2" "$1" 2>/dev/null && return 0; sleep 0.05; n=$((n - 1)); done; return 1; }

# late FIXTURE LOG WHEN — nothing on screen until WHEN, then FIXTURE, then
# each line read goes to LOG. WHEN is a number of seconds, or a flag file
# (a path) whose appearance draws it.
cat > "$work/late" <<'EOF'
#!/bin/sh
case "$3" in
  /*) while [ ! -f "$3" ]; do sleep 0.05; done ;;
  *) sleep "$3" ;;
esac
cat "$1"
while IFS= read -r line; do printf '%s\n' "$line" >> "$2"; done
EOF
# prompt LOG DELAY [FLAG FIXTURE] — nothing for DELAY seconds, then an input
# prompt; each line read goes to LOG. With FLAG, FIXTURE is drawn below the
# prompt the moment FLAG exists: a dialog that opens mid-send.
cat > "$work/prompt" <<'EOF'
#!/bin/sh
sleep "$2"
printf 'ready> '
if [ -n "${3:-}" ]; then
  ( while [ ! -f "$3" ]; do sleep 0.05; done; printf '\n'; cat "$4" ) &
fi
while IFS= read -r line; do printf '%s\n' "$line" >> "$1"; done
EOF
# rawlog LOG — a raw-mode input box that echoes what it is given and logs
# each Enter as a line, drawing nothing for it: an Enter it swallows leaves
# the screen exactly as it was, so send's retry loop runs.
cat > "$work/rawlog" <<'EOF'
#!/usr/bin/env python3
import sys, tty, termios
fd = sys.stdin.fileno(); old = termios.tcgetattr(fd); tty.setraw(fd)
sys.stdout.write("box> "); sys.stdout.flush()
try:
    while True:
        ch = sys.stdin.read(1)
        if not ch: break
        if ch in ("\r", "\n"):
            with open(sys.argv[1], "a") as f: f.write("ENTER\n")
            continue
        sys.stdout.write(ch); sys.stdout.flush()
finally:
    termios.tcsetattr(fd, termios.TCSADRAIN, old)
EOF
# twostep FIRST NEXT LOG FLAG — FIRST at once, then, when FLAG exists, a clear
# screen and NEXT; each line read goes to LOG. Codex's start: its banner,
# then its trust dialog or its ready screen.
cat > "$work/twostep" <<'EOF'
#!/bin/sh
cat "$1"
while [ ! -f "$4" ]; do sleep 0.05; done
printf '\033[2J\033[H'
cat "$2"
while IFS= read -r line; do printf '%s\n' "$line" >> "$3"; done
EOF
# modal LOG KEYLOG FLAG FIXTURE — a raw-mode input box that echoes what it is
# given and logs each Enter to LOG; once FLAG exists it draws FIXTURE (a
# dialog, which takes the keys from then on) and logs every byte it gets, as
# hex, to KEYLOG. What a real TUI's modal does: it keeps the draft in the box
# underneath and answers keys itself.
cat > "$work/modal" <<'EOF'
#!/usr/bin/env python3
import os, select, sys, tty, termios
log, keylog, flag, fixture = sys.argv[1:5]
fd = sys.stdin.fileno(); old = termios.tcgetattr(fd); tty.setraw(fd)
out = sys.stdout
out.write("box> "); out.flush()
modal = False
try:
    while True:
        if not modal and os.path.exists(flag):
            modal = True
            out.write("\r\n" + open(fixture).read().replace("\n", "\r\n")); out.flush()
        r, _, _ = select.select([fd], [], [], 0.05)
        if not r:
            continue
        ch = os.read(fd, 1)
        if not ch:
            break
        if modal:
            with open(keylog, "a") as f: f.write(ch.hex() + "\n")
            continue
        if ch in (b"\r", b"\n"):
            with open(log, "a") as f: f.write("ENTER\n")
            continue
        out.write(ch.decode("latin-1")); out.flush()
finally:
    termios.tcsetattr(fd, termios.TCSADRAIN, old)
EOF
chmod +x "$work/late" "$work/prompt" "$work/rawlog" "$work/twostep" "$work/modal"
# rid PANE — the stable roost_id `spawn --json` would print for PANE.
rid() { T show-options -pqv -t "$1" @roost-id; }
mkdir -p "$work/plain"
sp() { (cd "$work/plain" && "$ROOST" spawn "$@"); }

echo "=== spawn and split stamp a pane that has a command, and only that pane"
before="$(date +%s)"
pa="$(sp stamped "$work/late" "$HERE/tests/fixtures/trust-claude.txt" "$work/log.stamp" 0)"
require_pane "$pa" "the stamped pane"
st="$(opt "$pa" @roost-started)"
case "$st" in ''|*[!0-9]*) ok=1 ;; *) [ "$st" -ge "$before" ] && [ "$st" -le "$(date +%s)" ]; ok=$? ;; esac
assert_true "$ok" "spawn with a command stamps @roost-started with the time it started [$st]"
pn="$(sp nocmd)"
require_pane "$pn" "the no-command pane"
assert_eq "$(opt "$pn" @roost-started)" "" "spawn with no command stamps nothing"
ps_="$("$ROOST" split -t "$pn" "$work/late" "$HERE/tests/fixtures/trust-claude.txt" "$work/log.split" 0)"
require_pane "$ps_" "the split pane"
st="$(opt "$ps_" @roost-started)"
case "$st" in ''|*[!0-9]*) ok=1 ;; *) ok=0 ;; esac
assert_true "$ok" "split with a command stamps it too [$st]"
pn2="$("$ROOST" split -t "$pn")"
require_pane "$pn2" "the split shell"
assert_eq "$(opt "$pn2" @roost-started)" "" "split with no command stamps nothing"

echo "=== a dialog that draws late is refused, whenever it draws"
# The three moments, set by send's own progress where it can be seen, so they
# hold on a slow machine too:
#   first  drawn before send runs, so before its first look;
#   mid    drawn the moment the pasted text shows on the screen, which is
#          after send's first look and, with @roost-send-enter-delay 1.5,
#          well before its Enter. A young pane that never draws holds the
#          new send until its bound, so the bound is 2 s here: what is pinned
#          is the look before the Enter, after the wait gave up;
#   after  3 s after send starts: the old send had pressed Enter and returned
#          by then (about 1.5 s), and the dialog read the line waiting for it.
for which in claude codex; do
  case "$which" in claude) mark="Yes, I trust this folder" ;; codex) mark="Trust and continue" ;; esac
  for when in first mid after; do
    log="$work/log.$which.$when" flag="$work/flag.$which.$when"
    p="$(sp "late-$which" "$work/late" "$HERE/tests/fixtures/trust-$which.txt" "$log" "$flag")"
    require_pane "$p" "the late $which pane ($when)"
    if [ "$when" = first ]; then touch "$flag"; until_screen "$p" "$mark"; fi
    if [ "$when" = mid ]; then
      T set-option -g @roost-send-enter-delay 1.5
      T set-option -g @roost-send-start-timeout 2
    fi
    "$ROOST" send "$p" "hello-311" >/dev/null 2>"$work/err" & sp_pid=$!
    case "$when" in
      mid) until_screen "$p" hello-311 150; touch "$flag" ;;
      after) sleep 3; touch "$flag" ;;
    esac
    rc=0; wait "$sp_pid" || rc=$?
    T set-option -gu @roost-send-enter-delay
    T set-option -gu @roost-send-start-timeout
    assert_eq "$rc" 3 "$which, dialog $when: send exits 3"
    assert_contains "$(cat "$work/err")" "trust dialog" "$which, dialog $when: and says trust dialog"
    sleep 0.5
    # In `mid` the text WAS pasted (that is the moment) and then cleared on
    # the way out; the log is what says whether an Enter got through.
    if [ "$when" != mid ]; then
      case "$(T capture-pane -p -t "$p")" in *hello-311*) ok=1 ;; *) ok=0 ;; esac
      assert_true "$ok" "$which, dialog $when: nothing was typed (the text is not on the screen)"
    fi
    assert_eq "$(cat "$log" 2>/dev/null)" "" "$which, dialog $when: no Enter reached it (nothing read)"
  done
done

echo "=== codex's banner is not ready, however long it holds still"
# tests/fixtures/codex-banner.txt and codex-ready.txt are codex-cli 0.171.0's
# real screens at 80 columns, captured in the #311 live pass with the rig's
# path replaced. The banner has codex's input line on it and comes BEFORE
# the trust dialog: 40 ms to 4.4 s before it, measured. Held 3 s here, three
# times the settle that any other screen gets. The first cut of the wait took
# this banner for ready, and the live pass caught it typing into the dialog.
pb="$(sp banner "$work/twostep" "$HERE/tests/fixtures/codex-banner.txt" "$HERE/tests/fixtures/trust-codex.txt" "$work/log.bn" "$work/flag.bn")"
require_pane "$pb" "the codex banner pane"
until_screen "$pb" "Ask Codex to do anything"
"$ROOST" send "$pb" "hello-311" >/dev/null 2>"$work/err" & sp_pid=$!
sleep 3; touch "$work/flag.bn"
rc=0; wait "$sp_pid" || rc=$?
assert_eq "$rc" 3 "codex banner, then its dialog 3 s later: send exits 3"
assert_contains "$(cat "$work/err")" "trust dialog" "and says trust dialog"
sleep 0.5
assert_eq "$(cat "$work/log.bn" 2>/dev/null)" "" "and nothing was read"
# control: the banner, then codex's ready screen. The text goes in once it
# is there, and not before.
pr_="$(sp bannerok "$work/twostep" "$HERE/tests/fixtures/codex-banner.txt" "$HERE/tests/fixtures/codex-ready.txt" "$work/log.br" "$work/flag.br")"
require_pane "$pr_" "the codex ready pane"
until_screen "$pr_" "Ask Codex to do anything"
t0="$(now_ms)"
"$ROOST" send "$pr_" "hello-311" >/dev/null 2>"$work/err" & sp_pid=$!
sleep 2; touch "$work/flag.br"
rc=0; wait "$sp_pid" || rc=$?
t1="$(now_ms)"
assert_eq "$rc" 0 "codex banner, then its ready screen: send exits 0"
until_file "$work/log.br" hello-311
assert_eq "$(cat "$work/log.br" 2>/dev/null)" "hello-311" "and the text and one Enter reached it"
el=$((t1 - t0)); [ "$el" -ge 2000 ]; assert_true $? "and it waited for the ready screen, past the 1 s settle [$el ms]"

echo "=== a banner whose folder name holds the ready text is still starting (fix round 1)"
sed 's#/path/to/repo#/tmp/for agents/repo#' "$HERE/tests/fixtures/codex-banner.txt" > "$work/banner-fa.txt"
grep -q 'for agents' "$work/banner-fa.txt"; assert_true $? "control: the banner now has the words 'for agents' on it"
pa2="$(sp bannerfa "$work/twostep" "$work/banner-fa.txt" "$HERE/tests/fixtures/trust-codex.txt" "$work/log.fa" "$work/flag.fa")"
require_pane "$pa2" "the for-agents banner pane"
until_screen "$pa2" "Ask Codex to do anything"
"$ROOST" send "$pa2" "hello-311" >/dev/null 2>"$work/err" & sp_pid=$!
sleep 3; touch "$work/flag.fa"
rc=0; wait "$sp_pid" || rc=$?
assert_eq "$rc" 3 "banner naming 'for agents' in its path, then the dialog: send exits 3"
sleep 0.5
assert_eq "$(cat "$work/log.fa" 2>/dev/null)" "" "and nothing was read"

echo "=== by roost_id, as spawn --json prints it (fix round 1)"
# A stable target goes through a wrapper that ran the first cut's one-command
# badge+screen read as a failed command; the wait ended at once and the
# dialog took the text.
pj="$(cd "$work/plain" && "$ROOST" spawn --json json-check "$work/late" /dev/null "$work/log.json" 0)"
jid="$(printf '%s' "$pj" | python3 -c 'import json,sys; print(json.load(sys.stdin)["roost_id"] or "")')"
case "$jid" in p-*) ok=0 ;; *) ok=1 ;; esac
assert_true "$ok" "control: spawn --json prints a roost_id [$jid]"
for which in claude codex; do
  for when in mid after; do
    log="$work/log.s$which.$when" flag="$work/flag.s$which.$when"
    p="$(sp "stable-$which" "$work/late" "$HERE/tests/fixtures/trust-$which.txt" "$log" "$flag")"
    require_pane "$p" "the stable $which pane ($when)"
    id="$(rid "$p")"
    case "$id" in p-*) ;; *) printf '  FAIL: no roost_id on %s\n' "$p"; exit 1 ;; esac
    if [ "$when" = mid ]; then
      T set-option -g @roost-send-enter-delay 1.5
      T set-option -g @roost-send-start-timeout 2
    fi
    "$ROOST" send "$id" "hello-311" >/dev/null 2>"$work/err" & sp_pid=$!
    case "$when" in
      mid) until_screen "$p" hello-311 150; touch "$flag" ;;
      after) sleep 3; touch "$flag" ;;
    esac
    rc=0; wait "$sp_pid" || rc=$?
    T set-option -gu @roost-send-enter-delay
    T set-option -gu @roost-send-start-timeout
    assert_eq "$rc" 3 "by roost_id, $which, dialog $when: send exits 3"
    sleep 0.5
    assert_eq "$(cat "$log" 2>/dev/null)" "" "by roost_id, $which, dialog $when: no Enter reached it"
  done
done

echo "=== a message that QUOTES a dialog's words is delivered (fix round 1)"
# send reads the screen after its own paste. The draft is one line, and a
# dialog is matched only by several lines that each begin with its words.
for which in claude codex; do
  case "$which" in
    claude) msg='why does roost refuse on "Yes, I trust this folder" and "No, exit"?' ;;
    codex) msg='Trust this folder? then 1. Trust and continue' ;;
  esac
  for age in young old; do
    pq2="$(sp "quote-$which-$age" "$work/prompt" "$work/log.q$which$age" 0)"
    require_pane "$pq2" "the quoting pane"
    until_screen "$pq2" "ready>"
    [ "$age" = old ] && T set-option -pu -t "$pq2" @roost-started
    rc=0; "$ROOST" send "$pq2" "$msg" >/dev/null 2>"$work/err" || rc=$?
    assert_eq "$rc" 0 "$which's words in the message, $age pane: send exits 0"
    until_file "$work/log.q$which$age" "$msg"
    assert_eq "$(cat "$work/log.q$which$age" 2>/dev/null)" "$msg" "$which's words in the message, $age pane: delivered whole"
  done
done
# A message that is exactly one of the lines, too: one line is never a dialog.
pq3="$(sp quote-exact "$work/prompt" "$work/log.qx" 0)"
require_pane "$pq3" "the exact-line pane"
until_screen "$pq3" "ready>"
rc=0; "$ROOST" send "$pq3" "Yes, I trust this folder" >/dev/null 2>"$work/err" || rc=$?
assert_eq "$rc" 0 "a message that is exactly 'Yes, I trust this folder': send exits 0"

echo "=== with the trust watcher on, the same send is refused by the badge"
pw="$(cd "$work/plain" && ROOST_TRUST_LOOK=8 "$ROOST" spawn watched "$work/late" "$HERE/tests/fixtures/trust-codex.txt" "$work/log.w" "$work/flag.w")"
require_pane "$pw" "the watched pane"
"$ROOST" send "$pw" "hello-311" >/dev/null 2>"$work/err" & sp_pid=$!
sleep 0.5; touch "$work/flag.w"
rc=0; wait "$sp_pid" || rc=$?
assert_eq "$rc" 3 "watcher on: send exits 3"
assert_contains "$(cat "$work/err")" "trust dialog" "watcher on: and says trust dialog"
sleep 0.5
assert_eq "$(cat "$work/log.w" 2>/dev/null)" "" "watcher on: nothing read"

echo "=== controls: a prompt that draws late gets the text and the Enter"
for delay in 0 1.5; do
  log="$work/log.prompt.$delay"
  p="$(sp "prompt-$delay" "$work/prompt" "$log" "$delay")"
  require_pane "$p" "the prompt pane ($delay s)"
  t0="$(now_ms)"
  rc=0; "$ROOST" send "$p" "hello-311" >/dev/null 2>"$work/err" || rc=$?
  t1="$(now_ms)"
  assert_eq "$rc" 0 "prompt after $delay s: send exits 0"
  until_file "$log" hello-311
  assert_eq "$(cat "$log" 2>/dev/null)" "hello-311" "prompt after $delay s: the whole text and one Enter reached it"
  # The wait is for the prompt plus the settle (1 s): it did wait, and no
  # longer than a few seconds.
  el=$((t1 - t0)); want=$(awk "BEGIN { print int(($delay + 1) * 1000) }")
  [ "$el" -ge "$want" ] && [ "$el" -lt 9000 ]; assert_true $? "prompt after $delay s: send waited for the screen to settle [$el ms, at least $want]"
done

echo "=== controls: an old pane is sent to at once, as before"
# A pane with no stamp is every pane made before #311 (and by restore, new or
# tmux). Its program draws nothing for 1.5 s; the old send typed into the
# terminal at once and the program read the line when it woke, and so it
# still does. (A DIALOG drawing there is now caught by the look before the
# Enter, which is not limited to young panes; that is pinned further down.)
pu="$(sp unstamped "$work/late" /dev/null "$work/log.u" 1.5)"
require_pane "$pu" "the unstamped pane"
T set-option -pu -t "$pu" @roost-started
t0="$(now_ms)"
rc=0; "$ROOST" send "$pu" "hello-311" >/dev/null 2>"$work/err" || rc=$?
t1="$(now_ms)"
assert_eq "$rc" 0 "unstamped: send exits 0, as today"
el=$((t1 - t0)); [ "$el" -lt 6000 ]; assert_true $? "unstamped: no wait (a wait would run to the 15 s bound) [$el ms]"
until_file "$work/log.u" hello-311
assert_eq "$(cat "$work/log.u" 2>/dev/null)" "hello-311" "unstamped: the text reached the program, as today"
po="$(sp older "$work/late" /dev/null "$work/log.o" 1.5)"
require_pane "$po" "the old pane"
T set-option -p -t "$po" @roost-started "$(( $(date +%s) - 60 ))"
t0="$(now_ms)"
rc=0; "$ROOST" send "$po" "hello-311" >/dev/null 2>"$work/err" || rc=$?
t1="$(now_ms)"
assert_eq "$rc" 0 "older than the bound: send exits 0"
el=$((t1 - t0)); [ "$el" -lt 6000 ]; assert_true $? "older than the bound: no wait [$el ms]"
until_file "$work/log.o" hello-311
assert_eq "$(cat "$work/log.o" 2>/dev/null)" "hello-311" "older than the bound: the text reached the program"

echo "=== controls: --force types at once"
# Into a dialog already on the screen: typed and submitted, as --force means.
pf="$(sp forced "$work/late" "$HERE/tests/fixtures/trust-claude.txt" "$work/log.f" 0)"
require_pane "$pf" "the forced pane"
until_screen "$pf" "Yes, I trust this folder"
rc=0; "$ROOST" send --force "$pf" "hello-311" >/dev/null 2>"$work/err" || rc=$?
assert_eq "$rc" 0 "--force: send exits 0 on a dialog"
until_file "$work/log.f" hello-311
assert_eq "$(cat "$work/log.f" 2>/dev/null)" "hello-311" "--force: the text was typed and submitted"
# And with no wait: a young pane that never draws holds a plain send for the
# whole 15 s bound; --force returns in about 1.5 s, as on main.
pg="$(sp forced2 "$work/late" /dev/null "$work/log.g" 0)"
require_pane "$pg" "the forced quiet pane"
t0="$(now_ms)"
rc=0; "$ROOST" send --force "$pg" "hello-311" >/dev/null 2>"$work/err" || rc=$?
t1="$(now_ms)"
el=$((t1 - t0)); [ "$rc" = 0 ] && [ "$el" -lt 6000 ]; assert_true $? "--force: no wait [rc $rc, $el ms]"

echo "=== the bound: a pane that never draws is sent to once it runs out"
T set-option -g @roost-send-start-timeout 2
pq="$(sp quiet "$work/late" /dev/null "$work/log.q" 0)"
require_pane "$pq" "the quiet pane"
t0="$(now_ms)"
rc=0; "$ROOST" send "$pq" "hello-311" >/dev/null 2>"$work/err" || rc=$?
t1="$(now_ms)"
assert_eq "$rc" 0 "never drew: send exits 0 at the bound"
el=$((t1 - t0)); [ "$el" -ge 900 ] && [ "$el" -lt 4500 ]; assert_true $? "never drew: it waited for the 2 s bound and no longer [$el ms]"
until_file "$work/log.q" hello-311
assert_eq "$(cat "$work/log.q" 2>/dev/null)" "hello-311" "never drew: the text reached the program"
T set-option -g @roost-send-start-timeout 0
p0="$(sp off "$work/late" /dev/null "$work/log.0" 1.5)"
require_pane "$p0" "the bound-0 pane"
t0="$(now_ms)"
rc=0; "$ROOST" send "$p0" "hello-311" >/dev/null 2>"$work/err" || rc=$?
t1="$(now_ms)"
el=$((t1 - t0)); [ "$rc" = 0 ] && [ "$el" -lt 6000 ]; assert_true $? "@roost-send-start-timeout 0: no wait, as before [rc $rc, $el ms]"
T set-option -gu @roost-send-start-timeout

echo "=== --when-idle on a cold pane waits the same way"
pi="$(sp idlewait "$work/late" "$HERE/tests/fixtures/trust-codex.txt" "$work/log.i" "$work/flag.i")"
require_pane "$pi" "the --when-idle pane"
"$ROOST" send --when-idle "$pi" "hello-311" >/dev/null 2>"$work/err" & sp_pid=$!
sleep 0.5; touch "$work/flag.i"
rc=0; wait "$sp_pid" || rc=$?
assert_eq "$rc" 3 "--when-idle: send exits 3 on the late dialog"
sleep 0.5
assert_eq "$(cat "$work/log.i" 2>/dev/null)" "" "--when-idle: nothing read"

echo "=== a dialog that opens after the paste stops the Enter (the look before each key)"
# @roost-send-enter-delay holds the send between its paste and its Enter, so
# the test can open the dialog there. Old panes take this path too: the look
# before the Enter is not limited to young ones.
T set-option -g @roost-send-enter-delay 2
# (a) a badge: what #294's MCP form does through the Elicitation hook
pb="$(sp formed "$work/prompt" "$work/log.b" 0)"
require_pane "$pb" "the form pane"
until_screen "$pb" "ready>"
T set-option -pu -t "$pb" @roost-started
"$ROOST" send "$pb" "hello-311" >/dev/null 2>"$work/err.b" & sp_pid=$!
until_screen "$pb" "hello-311"
T set-option -p -t "$pb" @agent_state blocked
rc=0; wait "$sp_pid" || rc=$?
assert_eq "$rc" 3 "blocked between the paste and the Enter: send exits 3"
assert_contains "$(cat "$work/err.b")" "no Enter was sent" "and says no Enter was sent"
assert_contains "$(cat "$work/err.b")" "may still be in its input box" "and that the draft may still be in the input box"
# No C-u either (fix round 1): the dialog has the keys, not the box. Here the
# "box" is the terminal's line, so a C-u would have emptied it; a person's
# Enter after the dialog shows what is still there.
T set-option -pu -t "$pb" @agent_state
T send-keys -t "$pb" Enter
until_file "$work/log.b" hello-311
assert_eq "$(cat "$work/log.b" 2>/dev/null)" "hello-311" "no C-u was sent: the draft is still there for a person to clear"
# (b) a trust dialog on the screen, with no badge
pd="$(sp dialoged "$work/prompt" "$work/log.d" 0 "$work/flag.d" "$HERE/tests/fixtures/trust-claude.txt")"
require_pane "$pd" "the mid-send dialog pane"
until_screen "$pd" "ready>"
"$ROOST" send "$pd" "hello-311" >/dev/null 2>"$work/err.d" & sp_pid=$!
until_screen "$pd" "hello-311"
touch "$work/flag.d"
until_screen "$pd" "Yes, I trust this folder"
rc=0; wait "$sp_pid" || rc=$?
assert_eq "$rc" 3 "a trust dialog between the paste and the Enter: send exits 3"
assert_contains "$(cat "$work/err.d")" "trust dialog" "and says trust dialog"
sleep 0.5
assert_eq "$(cat "$work/log.d" 2>/dev/null)" "" "no Enter reached it"
# control: the same pane shape with no dialog gets its Enter
pc="$(sp calm "$work/prompt" "$work/log.c" 0 "$work/flag.never" "$HERE/tests/fixtures/trust-claude.txt")"
require_pane "$pc" "the calm pane"
until_screen "$pc" "ready>"
rc=0; "$ROOST" send "$pc" "hello-311" >/dev/null 2>"$work/err" || rc=$?
assert_eq "$rc" 0 "control: no dialog, send exits 0"
until_file "$work/log.c" hello-311
assert_eq "$(cat "$work/log.c" 2>/dev/null)" "hello-311" "control: and the text was submitted"
# (d) a modal that takes the keys gets NONE: no Enter and no C-u, for a badge
# (#294's form) and for a trust dialog drawn on the screen.
for kind in badge dialog; do
  pm="$(sp "modal-$kind" "$work/modal" "$work/log.m$kind" "$work/keys.m$kind" "$work/flag.m$kind" "$HERE/tests/fixtures/trust-claude.txt")"
  require_pane "$pm" "the $kind modal pane"
  until_screen "$pm" "box>"
  "$ROOST" send "$pm" "hello-311" >/dev/null 2>"$work/err.m" & sp_pid=$!
  until_screen "$pm" "hello-311"
  if [ "$kind" = badge ]; then T set-option -p -t "$pm" @agent_state blocked; fi
  touch "$work/flag.m$kind"
  rc=0; wait "$sp_pid" || rc=$?
  sleep 0.5
  assert_eq "$rc" 3 "modal ($kind) between the paste and the Enter: send exits 3"
  assert_eq "$(cat "$work/keys.m$kind" 2>/dev/null)" "" "modal ($kind): it received no key at all, no Enter and no C-u"
  assert_eq "$(cat "$work/log.m$kind" 2>/dev/null)" "" "modal ($kind): no Enter reached the box under it"
done
# (c) blocked after the first Enter, before a retry Enter
T set-option -g @roost-send-enter-delay 1
pr="$(sp retried "$work/rawlog" "$work/log.r")"
require_pane "$pr" "the retry pane"
until_screen "$pr" "box>"
"$ROOST" send "$pr" "hello-311" >/dev/null 2>"$work/err.r" & sp_pid=$!
until_file "$work/log.r" ENTER
T set-option -p -t "$pr" @agent_state blocked
rc=0; wait "$sp_pid" || rc=$?
assert_eq "$rc" 3 "blocked before a retry Enter: send exits 3"
assert_contains "$(cat "$work/err.r")" "one Enter was already sent" "and says one Enter was already sent"
assert_eq "$(grep -c ENTER "$work/log.r")" 1 "exactly one Enter reached the pane"
T set-option -pu -t "$pr" @agent_state
T set-option -gu @roost-send-enter-delay
