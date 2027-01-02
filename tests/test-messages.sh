#!/usr/bin/env bash
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"

work="$(mktemp -d /tmp/amx.XXXX)"; sock="$work/roost"
trap 'tmux -S "$work/roost" kill-server 2>/dev/null; tmux -S "$work/restored/roost" kill-server 2>/dev/null; roost_test_nested_teardown; tmux -S "$work/lasting" kill-server 2>/dev/null; rm -rf "$work"' EXIT
export HOME="$work/home" XDG_CONFIG_HOME="$work/config" XDG_DATA_HOME="$work/data" XDG_STATE_HOME="$work/state"
export COPILOT_HOME="$work/copilot" CODEX_HOME="$work/codex" PI_CODING_AGENT_DIR="$work/pi"
export CLAUDE_SETTINGS="$work/claude/settings.json" CLAUDE_CONFIG_DIR="$work/claude"
export OPENCODE_CONFIG_DIR="$work/opencode" ROOST_SOCKET="$sock" ROOST_NO_SHIM=1
export ROOST_RECORD_DIR="$work/records" ROOST_EVENTS="$work/events"
unset TMUX TMUX_PANE ZDOTDIR
mkdir -p "$HOME"
T() { tmux -S "$sock" "$@"; }
R() { "$ROOST" "$@"; }
. "$HERE/scripts/lib/roost-record.sh"
. "$HERE/scripts/lib/roost-message.sh" || exit 1
unset ROOST_RECORD_DAYS ROOST_RECORD_KEEP
roost_record_root
dir="$ROOST_RECORD_ROOT/1-2/3"
m="$dir/messages"
# Use distinct bodies to catch two concurrent writers taking the same number.
put() { roost_message_put "$dir" "$sock" human "" p-abc-def-1 api none 0 "$1" on; }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
for i in {1..40}; do put "$i" & done
wait
python3 -I - "$m" <<'PYTEST'
from pathlib import Path
import sys
bodies = [p.read_bytes().split(b"\n\n", 1)[1] for p in Path(sys.argv[1]).glob("[0-9]*")]
assert sorted(map(int, bodies)) == list(range(1, 41))
PYTEST
assert_true $? "40 distinct bodies"
assert_eq "$(mode "$m")" 700 "private directory"
assert_eq "$(mode "$m/000001")" 600 "private message"
for i in {41..101}; do put "$i"; done
assert_file_absent "$m/000001" "prune oldest"
roost_record_scan "$m"
assert_eq "$ROOST_RECORD_COUNT" 100 "keep 100"
big="$(printf '%0262145d' 1)"
put "$big"
assert_eq "$(sed '/^$/q' "$m/000102" | tail -3)" $'bytes 262145\ntruncated 1' "original byte count"
assert_eq "$(tail -1 "$m/000102" | wc -c | tr -d ' ')" 262144 "byte cap"
# A component of the configured root can have the same name as the
# prompt directory. A reply in that tree must survive prompt cleanup.
(
  ROOST_RECORD_ROOT="$work/messages/records"
  nested="$ROOST_RECORD_ROOT/3-4/5"
  roost_message_put "$nested" "$sock" human "" p-abc-def-1 api none 0 old on || exit 1
  printf 'still a reply' > "$nested/replies/000001"
  touch -t 200001010000 "$nested/replies/000001" "$nested/messages/000001"
  roost_message_clean
  [ "$(cat "$nested/replies/000001")" = 'still a reply' ] &&
    grep -q '^expired 1$' "$nested/messages/000001"
)
assert_true $? "messages in the root path leaves replies intact"
roost_message_mark_turn "$dir" 102
touch -t 200001010000 "$m"/[0-9]* "$m/.tmp.old" "$dir/replies"
put fresh
roost_record_sweep
test -f "$m/000103"
assert_true $? "closed record survives"
touch -t 200001010000 "$m/000103"
roost_message_clean
assert_file_absent "$m/000102.turn" "expired turn"
assert_file_absent "$m/.tmp.old" "abandoned temp"
assert_contains "$(cat "$m/000103")" 'expired 1' "number retained"
assert_eq "$(tail -1 "$m/000103")" "" "expired text gone"
put next
assert_eq "$ROOST_MESSAGE_N" 104 "never reuse"
touch -t 200001010000 "$m/000104"
roost_message_clean
assert_eq "$(tail -1 "$m/000104")" next "hourly throttle"
for days in unset 200 1; do
  if [ "$days" != unset ]; then export ROOST_RECORD_DAYS="$days"; fi
  touch -t "$(date -d "35 days ago" +%Y%m%d%H%M 2>/dev/null || date -v-35d +%Y%m%d%H%M)" "$m/000104"
  rm -f "$ROOST_RECORD_ROOT/messages-swept"
  roost_message_clean
  expected=next
  if [ "$days" = 1 ]; then expected=""; fi
  assert_eq "$(tail -1 "$m/000104")" "$expected" "days $days"
done
roost_message_since
echo 123 > "$ROOST_RECORD_ROOT/messages-since"
roost_message_since
assert_eq "$(cat "$ROOST_RECORD_ROOT/messages-since")" 123 "first cutoff wins"
ROOST_RECORD_ROOT="$dir/schema" roost_message_since 2>/dev/null
assert_eq "$?" 1 "unwritable cutoff"

# A shell script alone looks like sh to ps. Keep a real foreground agent
# name around the turn fixture, including while its state hook runs.
ROOST="$HERE/bin/roost"
hook="$HERE/scripts/roost-agent-state"
cat > "$work/agent.c" <<'C'
#include <unistd.h>
#include <sys/wait.h>
#include <string.h>
int main(int argc, char **argv) {
    if (fork() == 0) {
        execv(argv[1], argv + 1);
        _exit(1);
    }
    if (wait(NULL) < 0) return 1;
    // The shim survives its child and still accepts input.
    if (strstr(argv[0], "/node")) {
        char byte;
        write(1, "RETURNED\n", 9);
        while (read(0, &byte, 1) == 1)
            if (byte == '\n') write(1, "OK\n", 3);
    }
    return 0;
}
C
cc -o "$work/claude" "$work/agent.c" || exit 1
unset ROOST_RECORD_DAYS
T -f /dev/null new-session -d -s origin 'exec cat'
T set -g @roost-send-enter-delay 0.15
T set -g @roost-send-turn-timeout 2
T set -g @roost-send-idle-timeout 0
T set -g @roost-send-retries 1
a="$(T display -pt origin: '#{pane_id}')"
b="$(T new-session -dP -F '#{pane_id}' -s dest "exec $work/claude /bin/sh $HERE/tests/fixtures/turn-agent.sh $hook 0.5 0")"
boot="$(T display -p '#{start_time}-#{pid}')"
d="$ROOST_RECORD_ROOT/$boot/${b#%}"
md="$d/messages"
# Count only complete numbered files, so markers cannot pass as messages.
count_messages() {
  roost_record_scan "$1/messages"
  assert_eq "$ROOST_RECORD_COUNT" "$2" "$3"
}
send_rc() {
  local want="$1" rc=0
  shift
  R send "$@" > "$work/out" 2> "$work/err" || rc=$?
  assert_eq "$rc" "$want" "send exit $want to $1"
  if [ "$rc" != "$want" ]; then cat "$work/err"; fi
}
for i in {1..80}; do
  T capture-pane -pt "$b" | grep -q READY && break
  sleep 0.05
done
T set -pt "$b" @agent_state idle
send_rc 2 %9999 missing
T set -pt "$b" @agent_state blocked
send_rc 3 "$b" refused
T set -pt "$b" @agent_state working
send_rc 6 --when-idle "$b" busy
send_rc 0 "$b" ""
count_messages "$d" 0 "refusals and bare Enter leave no message"

# A receiver that ignores Enter keeps the draft on the same line. Test
# both plain failure and the uncertain outcome after a guarded paste.
stuck="$(T new-window -dP -F '#{pane_id}' "stty -icanon -echo igncr; exec $work/claude /bin/cat")"
sleep 0.2
send_rc 1 "$stuck" unsubmitted
pid="$(T display -pt "$stuck" '#{pane_pid}')"
. "$HERE/scripts/lib/roost-agent-process.sh"
stamp="$(roost_agent_process_stamp "$pid" claude "$pid")" || exit 1
T set -pt "$stuck" @roost-agent-process "$stamp"
T set -pt "$stuck" @roost-harness claude
T set -pt "$stuck" @roost-session test
token="$(R send --agent-token "$stuck")" || exit 1
send_rc 8 --agent-only "$token" "$stuck" uncertain
count_messages "$ROOST_RECORD_ROOT/$boot/${stuck#%}" 0 "unknown delivery saves nothing"
# The shim leads the group, while the harness runs as a child before
# the first hook. Let that child exit without changing any pane options.
cp "$work/claude" "$work/node"
# Use an executable agent as the launcher's direct child. Its worker
# writes the agent PID so the stamp comes from the same terminal group.
cat > "$work/child.c" <<'C'
#include <unistd.h>
#include <stdio.h>
int main(int argc, char **argv) {
    FILE *pid = fopen(argv[1], "w");
    if (!pid) return 1;
    fprintf(pid, "%d\n", getpid());
    fclose(pid);
    char line[128];
    while (fgets(line, sizeof line, stdin)) {
        puts("accepted");
        fflush(stdout);
        if (line[0] == 'f') break;
    }
    return 0;
}
C
mkdir "$work/child"
cc -o "$work/child/claude" "$work/child.c" || exit 1
launch="$(T new-window -dP -F '#{pane_id}' "exec $work/node $work/child/claude $work/agent-pid")"
launch_dir="$ROOST_RECORD_ROOT/$boot/${launch#%}"
for i in {1..100}; do [ ! -s "$work/agent-pid" ] || break; sleep 0.05; done
owner="$(T display -pt "$launch" '#{pane_pid}')"
agent="$(cat "$work/agent-pid")"
stamp="$(roost_agent_process_stamp "$owner" claude "$agent")" || exit 1
send_rc 0 "$launch" initial
count_messages "$launch_dir" 1 "first send sees an agent under a launcher"
T set -pt "$launch" @roost-agent-process "$stamp"
T set -pt "$launch" @roost-harness claude
T set -pt "$launch" @agent_state working
send_rc 0 "$launch" finish
count_messages "$launch_dir" 2 "later send sees the stamped child"
for i in {1..100}; do
  T capture-pane -pt "$launch" | grep -q RETURNED && break
  sleep 0.05
done
T capture-pane -pt "$launch" | grep -q RETURNED
assert_true $? "the agent has exited and its launcher remains"
send_rc 0 "$launch" stale
count_messages "$launch_dir" 2 "stale stamp and badge cannot authorize storage"

# Stand in only for the process table and the server's format read. An
# authoritative negative never asks tmux, even with a convincing title.
(
  server_title() { echo claude; }
  roost_agent_process_receiver "$owner" claude "$stamp" server_title "$launch"
)
assert_eq "$?" 1 "successful ps rules out a stale title"
(
  roost_agent_process_table() { return 1; }
  server_title() { echo claude; }
  roost_agent_process_receiver "$owner" claude "$stamp" server_title "$launch"
)
assert_true $? "denied ps falls back to server command"
(
  roost_agent_process_table() { return 1; }
  server_title() { echo sh; }
  roost_agent_process_receiver "$owner" claude "$stamp" server_title "$launch"
)
assert_eq "$?" 1 "denied ps still refuses an ordinary shell"
T set -pt "$a" @agent_state working
T set -pt "$a" @roost-harness claude
send_rc 0 "$a" plain
count_messages "$ROOST_RECORD_ROOT/$boot/${a#%}" 0 "plain terminal with stale badge"

# A line reader would start a turn for each embedded newline. Use a
# passive receiver for the byte comparison, and the hook for turn links.
multi="$(T new-window -dt dest: -P -F '#{pane_id}' "exec $work/claude /bin/cat")"
multi_dir="$ROOST_RECORD_ROOT/$boot/${multi#%}"
text=$'quotes " and tab\t café\nsecond line\n'
TMUX="$sock,$(T display -p '#{pid}'),0" TMUX_PANE="$a" send_rc 0 "$multi" "$text"
sender="$(T show -pqvt "$a" @roost-id)"
receiver="$(T show -pqvt "$multi" @roost-id)"
first="$multi_dir/messages/000001"
count_messages "$multi_dir" 1 "one message for multiline send"
if [ ! -f "$first" ]; then exit 1; fi
assert_contains "$(cat "$first")" "from pane:$sender
from_session origin
to $receiver
to_session dest
state none
after_turn 0" "both stable ends and sessions"
printf '%s' "$text" > "$work/expected"
sed '1,/^$/d' "$first" > "$work/body"
cmp "$work/expected" "$work/body"
assert_true $? "exact prompt bytes"
T set -pt "$b" @agent_state done
send_rc 0 "$b" linked
assert_eq "$(cat "$work/out")" "$b 1" "delivery still prints pane and turn"
assert_eq "$(cat "$d/replies/000001.message")" 1 "exact message link"
test -f "$md/000001.turn"
assert_true $? "numbered turn is marked"
T set -g @roost-send-turn-timeout 0
T set -s @roost-save-messages off
send_rc 0 --from coordinator "$b" private
assert_contains "$(cat "$md/000002")" 'kept 0' "server opt out"
assert_eq "$(tail -1 "$md/000002")" "" "private text omitted"
# Timeout 0 returns before Stop. Let that hook finish before setting
# a synthetic busy baseline, or it can overwrite the badge under test.
wait_reply() {
  local i
  for i in {1..100}; do
    [ -f "$1" ] && [ "$(T display -pt "$b" '#{@agent_state}')" = done ] && return 0
    sleep 0.05
  done
  return 1
}
wait_reply "$d/replies/000002"
assert_true $? "opted-out turn finished"
T set -pt "$b" @roost-save-messages on
T set -pt "$b" @agent_state working
# The hook needs the reservation file as well as the pane option to
# leave this slot free when it numbers the next reply.
touch "$d/replies/.reserving.test"
T set -pt "$b" @roost-turn-reserved 9
send_rc 0 --from "pane:$sender" "$b" queued
assert_contains "$(cat "$md/000003")" 'from_session origin' "explicit sender session"
assert_contains "$(cat "$md/000003")" $'state working\nafter_turn 9' "busy baseline includes reservation"
assert_eq "$(tail -1 "$md/000003")" queued "pane overrides server"
assert_file_absent "$md/000003.turn" "queued prompt has no known turn"
wait_reply "$d/replies/000010"
assert_true $? "busy delivery settled"
rm -f "$d/replies/.reserving.test"
T set -pu -t "$b" @roost-turn-reserved
T set -su @roost-save-messages
T set -pt "$b" @roost-save-messages off
TMUX="$sock,$(T display -p '#{pid}'),0" TMUX_PANE="$a" send_rc 0 --from label "$b" hidden
assert_eq "$(grep -c '^from_session ' "$md/000004")" 0 "label cannot borrow caller's session"
assert_eq "$(tail -1 "$md/000004")" "" "pane opt out"
# A file where the root directory should be fails even for privileged CI.
ROOST_RECORD_DIR="$dir/schema" send_rc 0 "$b" storage
count_messages "$d" 4 "failed storage does not redirect text"
# cat echoes the submit but never starts a turn. The outcome is known
# before the timeout, so the prompt must already be on disk at exit 4.
T set -g @roost-send-turn-timeout 1
late="$(T new-window -dP -F '#{pane_id}' "exec $work/claude /bin/cat")"
T set -pt "$late" @agent_state idle
late_dir="$ROOST_RECORD_ROOT/$boot/${late#%}"
send_rc 4 "$late" submitted
count_messages "$late_dir" 1 "timeout after submission keeps exactly one"
assert_file_absent "$late_dir/messages/000001.turn" "timeout predicts no turn"
# Change only the badge at submit, before any reply can be filed.
cat > "$work/badge" <<'SH'
read -r draft
tmux -S "$ROOST_SOCKET" set -pt "$TMUX_PANE" @agent_state "$1"
exec cat
SH
errpane="$(T new-window -dP -F '#{pane_id}' "exec $work/claude /bin/sh $work/badge error")"
T set -pt "$errpane" @agent_state done
error_dir="$ROOST_RECORD_ROOT/$boot/${errpane#%}"
send_rc 0 "$errpane" doomed
test -f "$error_dir/messages/000001.turn"
assert_true $? "failed turn leaves a mark"
assert_file_absent "$error_dir/replies/000001.message" "error cannot link to a future reply"
# A started turn with no Stop gets its sidecars swept by the next
# working hook. The retained prompt must still show it had a turn.
empty="$(T new-window -dP -F '#{pane_id}' "exec $work/claude /bin/sh $work/badge working")"
T set -pt "$empty" @agent_state done
empty_dir="$ROOST_RECORD_ROOT/$boot/${empty#%}"
send_rc 0 "$empty" unanswered
assert_eq "$(cat "$empty_dir/replies/000001.message")" 1 "started without a reply"
roost_record_drop_pending "$empty_dir"
assert_file_absent "$empty_dir/replies/000001.message" "next turn drops pending link"
test -f "$empty_dir/messages/000001.turn"
assert_true $? "unanswered prompt retains its mark"
# Move both ends. A stable --from override must track the named pane
# even if send is run in the receiver itself.
T new-session -d -s moved 'exec cat'
T move-window -s "$a" -t moved:
T rename-session -t dest renamed
T set -g @roost-send-turn-timeout 0
TMUX="$sock,$(T display -p '#{pid}'),0" TMUX_PANE="$b" send_rc 0 --from "$sender" "$receiver" moved
assert_contains "$(cat "$multi_dir/messages/000002")" "from_session moved
to $receiver
to_session renamed" "sessions follow the named panes after moving"
assert_contains "$(cat "$first")" "from_session origin" "previous delivery keeps its old session"

# A competing empty cutoff prevents publication. sent_by would make this
# turn eligible for later recovery if a future cutoff were to succeed.
: > "$ROOST_RECORD_ROOT/messages-since"
T set -g @roost-send-turn-timeout 2
T set -pt "$empty" @agent_state done
T respawn-pane -kt "$empty" "exec $work/claude /bin/sh $work/badge working"
send_rc 0 "$empty" cutoff
assert_eq "$(cat "$work/out")" "$empty 1" "cutoff failure keeps the turn number"
assert_file_absent "$empty_dir/replies/000001.sent_by" "cutoff failure suppresses attribution"

# A restored pane has several boot keys. Seed one pre-identity record
# and one identified record beside today's real deliveries.
. "$HERE/scripts/lib/roost-pane-id.sh"
nick="$(T show -pqvt "$multi" @roost-nick)"
old="$ROOST_RECORD_ROOT/101-102/7"
older="$ROOST_RECORD_ROOT/201-202/8"
other="$ROOST_RECORD_ROOT/301-302/9"
seed_history() {
  roost_message_put "$old" "$sock" human "" "$receiver" dest none 0 restored on || exit 1
  roost_record_ensure "$older" "$sock" || exit 1
  printf '%s\n' "$receiver" > "$older/roost_id"
}
seed_history
roost_message_put "$other" "$sock" "pane:$receiver" dest "$sender" moved none 0 "to $receiver" on
# No identity file: a forged destination in the body cannot authorize
# deletion, even when the real sender is the target.
roost_message_put "$other" "$sock" "pane:$receiver" dest "$sender" moved none 0 "body
to $receiver" on
R forget "${nick}x" > "$work/out" 2>&1
assert_eq "$?" 2 "mistyped name refused"
roost_pane_id__new
R forget "$ROOST_PANE_ID" > "$work/out" 2>&1
assert_eq "$?" 2 "valid but never issued ID refused"
test -f "$first"
assert_true $? "typos leave receiver intact"
# Exercise each spelling both while live and after closure. Only the
# first pass has today's record. Later passes still find both old boots.
for state in live closed; do
  if [ "$state" = closed ]; then T kill-pane -t "$multi"; fi
  for target in "$nick" "$receiver"; do
    seed_history
    out="$(R forget "$target")"
    assert_true $? "forget $state $target"
    expected_count=2
    if [ "$state" = live ] && [ "$target" = "$nick" ]; then expected_count=3; fi
    assert_contains "$out" "$expected_count records" "both previous boots counted ($state $target)"
    assert_contains "$out" 'Outgoing messages stay' "explains outgoing messages"
    assert_file_absent "$old" "receiver header without identity"
    assert_file_absent "$older" "restored identity record"
    assert_file_absent "$multi_dir" "current record gone"
    test -f "$other/messages/000001" && test -f "$other/messages/000002"
    assert_true $? "outgoing message and matching text survive"
  done
done
touch "$ROOST_RECORD_ROOT/messages-swept"
echo 123 > "$ROOST_RECORD_ROOT/messages-since"
R forget --all > "$work/out"
assert_true $? "forget all"
assert_file_absent "$other" "all deletes remaining receiver"
assert_file_absent "$ROOST_RECORD_ROOT/messages-swept" "all resets cleanup clock"
cutoff="$(cat "$ROOST_RECORD_ROOT/messages-since")"
[ "$cutoff" -gt 123 ]
assert_true $? "forget all immediately establishes a new cutoff"

# The way to turn saving off for good that the docs give: one line in the
# user's roost.conf. On a server that roost itself starts, because roost reads
# that file there. A running server takes the line with `prefix r`, and a new
# one at its start.
export ROOST_SOCKET="$work/lasting"
L() { tmux -S "$ROOST_SOCKET" "$@"; }
# start — a new server with one agent in $agent. `roost session` ends in an
# attach, which needs a terminal and fails here: the server stays.
start() {
  R session api </dev/null >/dev/null 2>&1
  L set -g @roost-send-enter-delay 0.15
  L set -g @roost-send-turn-timeout 2
  agent="$(L new-window -dP -F '#{pane_id}' -t api: "exec $work/claude /bin/sh $HERE/tests/fixtures/turn-agent.sh $hook 0.5 0")"
  for i in {1..200}; do L capture-pane -pt "$agent" | grep -q READY && break; sleep 0.05; done
  saved_in="$ROOST_RECORD_ROOT/$(L display -p '#{start_time}-#{pid}')/${agent#%}/messages"
}
start
send_rc 0 "$agent" "open words"
assert_eq "$(tail -1 "$saved_in/000001")" "open words" "control: without the line the text is saved"
mkdir -p "$XDG_CONFIG_HOME/roost"
echo "set -s @roost-save-messages off" > "$XDG_CONFIG_HOME/roost/roost.conf"
roost_test_nested_client "$ROOST_SOCKET" api || { echo "  FAIL: no client attached"; exit 1; }
tmux -S "$ROOST_TEST_OUTER_SOCK" send-keys -t outer:0 C-s r
for i in {1..200}; do [ "$(L show -sqv @roost-save-messages)" = off ] && break; sleep 0.05; done
send_rc 0 "$agent" "hushed words"
assert_contains "$(cat "$saved_in/000002")" "kept 0" "prefix r reads the line on a running server"
L kill-server
for i in {1..200}; do L list-sessions >/dev/null 2>&1 || break; sleep 0.05; done
start
send_rc 0 "$agent" "hushed words"
assert_contains "$(cat "$saved_in/000001")" "kept 0" "a new server starts with the line"
grep -rq "open words" "$ROOST_RECORD_ROOT"; assert_true $? "control: the search finds saved text"
grep -rq "hushed words" "$ROOST_RECORD_ROOT" --include='00000[0-9]' --exclude-dir=replies
assert_eq "$?" 1 "no text is saved after the line is there"
exit "$ROOST_TESTS_FAIL"
