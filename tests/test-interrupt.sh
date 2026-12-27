#!/usr/bin/env bash
set -u
. "$(dirname "$0")/lib.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d /tmp/ri.XXXXXX)"
export HOME="$work" ROOST_RECORD_DIR="$work/records"
unset TMUX TMUX_PANE
roost_test_server || exit 1
trap 'roost_test_teardown; rm -rf "$work"' EXIT
export ROOST_SOCKET="$ROOST_TEST_SOCK"
# A real foreground process with a raw PTY. Every byte is a receipt, even
# when the fake harness deliberately withholds its transcript acknowledgement.
cc -x c -o "$work/codex" - <<'C' || exit 1
#include <stdio.h>
#include <unistd.h>
#include <termios.h>
int main(void) {
    struct termios tty;
    tcgetattr(0, &tty);
    cfmakeraw(&tty);
    tcsetattr(0, TCSANOW, &tty);
    printf("\033[2J\033[44;1H\033[1m•\033[0m \033[2mWorking (1s • \033[0;1mesc\033[0;2m to interrupt)\033[0m\033[47;1H\033[1m›\033[0m \033[2mAsk Codex to do anything\033[0m\033[49;1H  gpt-5.4 default · ~\033[47;3H");
    fflush(stdout);
    char key;
    while (read(0, &key, 1) == 1) {
        FILE *log = fopen("keys", "a");
        fputc(key, log);
        fclose(log);
        if (access("successor", F_OK) == 0) {
            FILE *f = fopen("session.jsonl", "a");
            fprintf(f, "{\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\",\"turn_id\":\"second\"},\"timestamp\":\"2001-01-01T00:00:00Z\"}\n");
            fprintf(f, "{\"type\":\"event_msg\",\"payload\":{\"type\":\"turn_aborted\",\"turn_id\":\"second\",\"reason\":\"interrupted\"}}\n");
            fclose(f);
        }
        if (access("prove", F_OK) == 0) {
            FILE *f = fopen("session.jsonl", "a");
            fprintf(f, "{\"type\":\"event_msg\",\"payload\":{\"type\":\"turn_aborted\",\"turn_id\":\"first\",\"reason\":\"interrupted\"}}\n");
            fclose(f);
        }
    }
}
C
p="$(T new-window -dP -F '#{pane_id}' -c "$work" "exec $work/codex")"
for ((i=0;i<100;i++)); do
  T capture-pane -pt "$p" | grep -q 'esc to interrupt' && break
  sleep .05
done
. "$root/scripts/lib/roost-identity.sh"
. "$root/scripts/lib/roost-record.sh"
roost_record_root
roost_record_pane_dir "$(T display -p '#{start_time}-#{pid}')" "$p"
roost_record_ensure "$ROOST_RECORD_PANE_DIR" "$ROOST_TEST_SOCK" || exit 1
tr="$work/session.jsonl"
roost_identity_stamp "$ROOST_TEST_SOCK" "$p" session "$work" codex "$tr" || exit 1
. "$root/scripts/lib/roost-agent-process.sh"
pid="$(T display -pt "$p" "#{pane_pid}")"
T set -p -t "$p" @roost-agent-process "$(roost_agent_process_stamp "$pid" codex "$pid")"
T set -p -t "$p" @agent_since "$(date +%s)"
T set -p -t "$p" @agent_state working
echo '{"type":"session_meta","payload":{"id":"session"}}' > "$tr"
echo "{\"timestamp\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\",\"turn_id\":\"first\"}}" >> "$tr"
call() {
  out="$("$root/bin/roost" interrupt --json --expect-session session --turn "${1:-1}" "$p")"
  rc=$?
}
refuse() {
  call "${2:-1}"
  assert_eq "$rc" "${3:-3}" "$1 refused"
  assert_contains "$out" '"delivery":"none"' "$1 delivery"
  assert_file_absent "$work/keys" "$1 no key"
}
python3 -B "$root/tests/test-interrupt-reader.py" || exit 1
# Exercise the real hook. The test socket is a path in the private
# server directory and the hook deliberately requires its /roost suffix.
ln -s "$ROOST_TEST_SOCK" "$ROOST_TEST_SOCKDIR/roost"
report() {
  env TMUX="$ROOST_TEST_SOCKDIR/roost,0,0" TMUX_PANE="$p" "$root/scripts/roost-agent-state" "$@" < /dev/null
}
report working --tool-hook
assert_eq "$(T show-options -pqv -t "$p" @roost-turn-uncertain)" "" "a tool report stays on the same number"
report working --prompt-hook
refuse "working to working submission"
assert_contains "$out" '"reason":"uncertain_turn"' "an aborted predecessor cannot name its successor"
report working --tool-hook
assert_eq "$(T show-options -pqv -t "$p" @roost-turn-uncertain)" 1 "a tool cannot rebind an uncertain number"
T set -p -t "$p" @agent_state blocked
report working --tool-hook
assert_eq "$(T show-options -pqv -t "$p" @roost-turn-uncertain)" 1 "dialog resume retains the veto"
# Accepting a command can advance @agent_since well after the actual user
# row. It is still the foreground prompt until its terminal record appears.
T set -p -t "$p" @agent_state idle
report working --prompt-hook
assert_eq "$(T show-options -pqv -t "$p" @roost-turn-uncertain)" "" "a new working turn clears the veto"
stamp="$(T show-options -pqv -t "$p" @roost-prompt-since)"
assert_eq "$stamp" "$(T show-options -pqv -t "$p" @agent_since)" "new number pins the original prompt time"
T set -p -t "$p" @agent_state blocked
report working --tool-hook
assert_eq "$(T show-options -pqv -t "$p" @roost-prompt-since)" "$stamp" "tool resume keeps the original lower bound"
for badge in idle blocked 'done'; do
  T set -p -t "$p" @agent_state "$badge"
  refuse "$badge"
done
T set -p -t "$p" @agent_state working
refuse stale 2
refuse zero 0 1
for opt in @roost-ask @roost-dialog-writer @roost-dialog @roost-dialogs @roost-dialog-admissions @roost-background @roost-ended @roost-ended-turn; do
  T set -p -t "$p" "$opt" '111 1'
  refuse "$opt"
  T set -pu -t "$p" "$opt"
done
T copy-mode -t "$p"
refuse copy
T send-keys -t "$p" -X cancel
T set -p -t "$p" @roost-harness pi
refuse unmeasured
T set -p -t "$p" @roost-harness codex
T set -p -t "$p" @roost-session changed
refuse session
T set -p -t "$p" @roost-session session
# A queue, draft or menu with the same final cursor as the empty composer.
tty="$(T display -pt "$p" '#{pane_tty}')"
printf '\033[42;1H• Queued follow-up inputs\033[43;1H  ↳ second\033[44;1H    \033[1m⇧←\033[0;2m edit last queued message\033[0m\033[47;3H' > "$tty"
sleep .05
refuse queue
assert_contains "$out" '"reason":"queued"' "queue has its own reason"
printf '\033[42;1H\033[K\033[43;1H\033[K\033[44;1H\033[K\033[47;3H' > "$tty"
# Restore the real styled working row from the fixture. A permission menu
# can leave a fake working row in scrollback and an empty prompt below it.
working='\033[1m•\033[0m \033[2mWorking (1s • \033[0;1mesc\033[0;2m to interrupt)\033[0m'
printf '\033[44;1H%b\033[47;3H' "$working" > "$tty"
for row in 'Allow this command?' '1. Yes' '› draft'; do
  printf '\033[45;1H%s\033[47;3H' "$row" > "$tty"
  sleep .06
  refuse "$row"
  printf '\033[45;1H\033[K\033[47;3H' > "$tty"
done
# History containing a fake header and status is not the queue or composer.
printf '\033[31;1H• Queued follow-up inputs\033[34;1H%b\033[47;3H' "$working" > "$tty"
cp "$tr" "$work/start"
# The fake harness shows no progress line during streaming. A mock footer
# in old output is insufficient when the live marker is gone.
printf '\033[47;1H\033[K\033[47;3H' > "$tty"
sleep .05
refuse "false interrupt prompt in history"
printf '\033[47;1H\033[1m›\033[0m \033[2mAsk Codex to do anything\033[0m\033[47;3H' > "$tty"
for event in task_complete turn_aborted; do
  echo "{\"type\":\"event_msg\",\"payload\":{\"type\":\"$event\",\"turn_id\":\"first\"}}" >> "$tr"
  refuse "$event"
  cp "$work/start" "$tr"
done
mv "$ROOST_RECORD_PANE_DIR/schema" "$work/schema"
refuse unnumbered
mv "$work/schema" "$ROOST_RECORD_PANE_DIR/schema"
T set -p -t "$p" @roost-interrupt session/1
refuse claimed
T set -pu -t "$p" @roost-interrupt
# The spinner, badge and editor can all stay put across a tool request.
echo '{"type":"event_msg","payload":{"type":"exec_approval_request"}}' >> "$tr"
refuse permission
cp "$work/start" "$tr"
# The last tmux command, after a clean sample and transcript check.
mkdir "$work/shim"
INTERRUPT_TMUX="$(command -v tmux)"
export INTERRUPT_TMUX INTERRUPT_PANE="$p"
cat > "$work/shim/tmux" <<'SH2'
#!/bin/bash
case "$*" in
  *"send-keys -t $INTERRUPT_PANE Escape"*)
    case "${CHANGE:-}" in
      sync) "$INTERRUPT_TMUX" "$1" "$2" set-window-option -t "$INTERRUPT_PANE" synchronize-panes on ;;
      uncertain) "$INTERRUPT_TMUX" "$1" "$2" set -p -t "$INTERRUPT_PANE" @roost-turn-uncertain 1 ;;
      badge) "$INTERRUPT_TMUX" "$1" "$2" set -p -t "$INTERRUPT_PANE" @agent_state idle ;;
      turn) "$INTERRUPT_TMUX" "$1" "$2" set -p -t "$INTERRUPT_PANE" @roost-reply-turn 1 ;;
      cursor) printf '\033[47;4H' > "$INTERRUPT_TTY" ;;
      resize) "$INTERRUPT_TMUX" "$1" "$2" resize-window -t "$INTERRUPT_PANE" -x 190 ;;
      transcript) echo '{"type":"event_msg","payload":{"type":"task_complete","turn_id":"first"}}' >> "$INTERRUPT_LOG" ;;
      lost) "$INTERRUPT_TMUX" "$@" >/dev/null; exit 1 ;;
    esac ;;
esac
exec "$INTERRUPT_TMUX" "$@"
SH2
chmod +x "$work/shim/tmux"
export INTERRUPT_TTY="$tty" INTERRUPT_LOG="$tr"
# Log keys on a sibling as well. It must get nothing even when the
# window becomes synchronized immediately before the final command.
sibling="$(T split-window -hdP -F '#{pane_id}' -t "$p" "stty raw -echo; exec cat > '$work/sibling'")"
T resize-window -t "$p" -x 401
T resize-pane -t "$p" -x 200
T set-window-option -t "$p" synchronize-panes on
refuse synchronized
T set-window-option -t "$p" synchronize-panes off
for change in sync uncertain; do
  PATH="$work/shim:$PATH" CHANGE="$change" refuse "last gate $change"
  T set-window-option -t "$p" synchronize-panes off
  T set -pu -t "$p" @roost-turn-uncertain
done
assert_eq "$(cat "$work/sibling")" "" "no broadcast to the sibling"
T kill-pane -t "$sibling"
T resize-window -t "$p" -x 200
T set -p -t "$p" @roost-turn-uncertain 1
refuse ambiguous
assert_contains "$out" '"reason":"uncertain_turn"' "an unnumbered successor has its own refusal"
T set -pu -t "$p" @roost-turn-uncertain
for change in badge turn cursor resize transcript; do
  PATH="$work/shim:$PATH" CHANGE="$change" refuse "last gate $change"
  T set -p -t "$p" @agent_state working
  T set -pu -t "$p" @roost-reply-turn
  T resize-window -t "$p" -x 200
  printf '\033[47;3H' > "$tty"
  cp "$work/start" "$tr"
done
# Remove the scaffold that recording creates only on the first reply.
rmdir "$ROOST_RECORD_PANE_DIR/replies" || exit 1
printf '\033[44;1H\033[K\033[47;3H' > "$tty"
# No visible progress row or footer on this control. The badge clock
# moved during an approval but the prompt still belongs to the original turn.
T set -p -t "$p" @agent_since "$((stamp+20))"
touch "$work/prove"
call
assert_eq "$rc" 0 "running turn stops"
assert_contains "$out" '"delivery":"sent"' "proved delivery"
assert_eq "$(cat "$work/keys")" $'\033' "one Escape"
call
assert_eq "$rc" 3 "repeat refused"
assert_eq "$(cat "$work/keys")" $'\033' "no second Escape"
# Withhold the receipt. A caller that loses the race to the first sender
# cannot send a second Escape into a resting editor, even on stale metadata.
rm "$work/prove" "$work/keys"
touch "$work/successor"
cp "$work/start" "$tr"
T set -pu -t "$p" @roost-interrupt
call
assert_eq "$rc" 4 "another turn's abort cannot prove the requested one"
assert_contains "$out" '"reason":"turn_changed"' "report a successor"
assert_eq "$(cat "$work/keys")" $'\033' "no follow-up key for a successor"
rm "$work/successor" "$work/keys"
cp "$work/start" "$tr"
T set -pu -t "$p" @roost-interrupt
PATH="$work/shim:$PATH" CHANGE=lost call
assert_eq "$rc" 5 "lost acknowledgement is uncertain"
assert_contains "$out" '"delivery":"maybe"' "lost acknowledgement delivery"
assert_eq "$(cat "$work/keys")" $'\033' "uncertain action ran once"
rm "$work/keys"
cp "$work/start" "$tr"
T set -pu -t "$p" @roost-interrupt
call_one() {
  "$root/bin/roost" interrupt --json --expect-session session --turn 1 "$p" > "$work/$1"
  echo "$?" > "$work/$1.rc"
}
call_one a &
first=$!
for ((i=0;i<100;i++)); do [ ! -f "$work/keys" ] || break; sleep .02; done
call_one b
wait "$first"
assert_eq "$(cat "$work/a.rc")" 4 "missing proof has its own exit"
assert_contains "$(cat "$work/a")" '"delivery":"sent"' "sent without proof"
assert_eq "$(cat "$work/b.rc")" 3 "concurrent caller refused"
call
assert_eq "$rc" 3 "same turn refused after deadline"
assert_eq "$(cat "$work/keys")" $'\033' "unproved turn also gets one key"
[ "$ROOST_TESTS_FAIL" -eq 0 ]
