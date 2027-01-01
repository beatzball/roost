#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
. tests/lib.sh
roost_test_server roost
trap roost_test_teardown EXIT
d="$ROOST_TEST_SOCKDIR"
# Keep doctor and wiring inside the test server's own home.
export HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_STATE_HOME="$d/state"
export CLAUDE_CONFIG_DIR="$HOME/.claude" CLAUDE_SETTINGS="$HOME/.claude/settings.json"
export CODEX_HOME="$HOME/.codex" COPILOT_HOME="$HOME/.copilot" PI_CODING_AGENT_DIR="$HOME/.pi/agent"
export ROOST_SOCKET="$ROOST_TEST_SOCK" TMUX="$ROOST_TEST_SOCK,1,0"
unset ZDOTDIR ROOST_NO_SHIM ROOST_PANE_REAP ROOST_WIRING_DIR
t() { tmux -S "$ROOST_SOCKET" "$@"; }
pane="$(t display-message -p '#{pane_id}')"
export TMUX_PANE="$pane"
id=abcde123-1234-1234-1234-123456789abc
. scripts/lib/roost-send-guard.sh
. scripts/lib/roost-resume.sh
roost_close_harness "" agy ""
assert_eq "$ROOST_CLOSE_HARNESS" agy "close recognises the client before its first badge"
roost_close_exit_command agy || true
assert_eq "$ROOST_CLOSE_EXIT" /exit "close leaves through the client's own command"
assert_eq "$(roost_send_guard_args "v1/12-34/$pane/56/agy/$id/56-56-56-abc/agy" "$pane" && echo "$GUARD_HARNESS")" agy "send accepts the pinned agy process"
assert_eq "$(roost_resume_command agy "$id")" "$(printf '%s\n' agy --conversation "$id")" "resume argv"
assert_eq "$(roost_resume_env_argv agy)" "$(printf '%s\n' env "HOME=$HOME")" "launch checks and uses the same home"
assert_eq "$(roost_resume_dir agy '' "$d" /)" "$d" "restore in conversation directory"
log="$HOME/.gemini/antigravity-cli/brain/$id/.system_generated/logs/transcript.jsonl"
mkdir -p "$(dirname "$log")"
touch "$log"
roost_resume_store_check agy "$id" || true
assert_eq "$ROOST_RESUME_FILE" "$log" "restore finds the conversation log"
if roost_resume_store_check agy "${id%?}d" "$log"; then echo "FAIL: accepted stale key"; exit 1; fi
for bad in "a-${id#??}" "-${id#?}" ABCDE123-1234-1234-1234-123456789ABC "../$id" "$id-"; do
  if roost_resume_command agy "$bad"; then echo "FAIL: accepted invalid id"; exit 1; fi
done

python3 - <<'PY'
import json
import runpy
from types import SimpleNamespace
from unittest.mock import patch
reader = runpy.run_path("scripts/roost-input.py")
read = reader["composer_input"]
# Only the editor rows survive trimming. Cursor y is rebased to the top rule.
with open("tests/fixtures/agy/editor.json") as captures:
    frames = json.load(captures)
for width in (30, 45, 60, 120):
    for state in ("draft", "cleared", "empty"):
        frame = frames[f"w{width}-{state}"]
        rows, x, y = frame["rows"], frame["x"], frame["y"]
        def classify():
            return read("agy", [row.encode() for row in rows], x, y, width)
        expected = "occupied" if state == "draft" else "empty"
        assert classify() == expected, (width, state, classify())
        if state == "draft":
            message = "human draft that is long enough to wrap in a narrow pane"
            match = reader["own_draft"]
            assert match("agy", rows, x, y, width, message)
            assert not match("agy", rows, x - 1, y, width, message)
            assert not match("agy", rows, x, 0, width, message)
            assert not match("agy", rows, x, y, width, "wrong " + message)
        if state == "empty":
            # Identical words in the default colour, cursor at Home.
            assert not reader["own_draft"]("agy", rows, x, y, width, "Auto mode")
            rows[1] = rows[1].replace("\x1b[90m", "")
            assert classify() == "occupied", width
            rows[1] += " my draft"
            assert classify() == "occupied", width
# Only the two rules and the prompt remain. All themes use 50 columns.
with open("tests/fixtures/agy/themes.json") as captures:
    themes = json.load(captures)
for theme in range(1, 9):
    for state in ("fresh", "cleared", "draft"):
        name = f"{theme}-{state}"
        frame = themes[name]
        rows, x = frame["rows"], frame["x"]
        result = read("agy", [s.encode() for s in rows], x, 1, 50)
        expected = "occupied" if state == "draft" else "empty"
        assert result == expected, (name, result)
        if state == "draft":
            assert reader["own_draft"]("agy", rows, x, 1, 50, "human draft"), name

rule = "─" * 80
def editor(*rows, x=2):
    return read("agy", [s.encode() for s in rows], x, 1, 80)
marker = "\x1b[38;2;39;0;90m>\x1b[39m "
assert editor(rule, marker + "\x1b[33mChoose a workflow", rule) == "empty"
assert editor(rule, marker + "\x1b[33mChoose\x1b[31m a workflow", rule) == "empty"
assert editor(rule, marker + "\x1b[33mChoose\x1b[0m a workflow", rule) == "occupied"
assert editor(rule, marker + "\x1b[48;5;90mChoose a workflow", rule) == "occupied"
assert editor(rule, marker + "\x1b[38;2;0;39;0mOther mode", rule) == "empty"
assert editor(rule, marker + "\x1b[32mHint\x1b[39m draft", rule) == "occupied"
assert editor(rule, marker + "\x1b[32mHint", rule, x=3) == "unknown"
assert editor(rule, marker + "\x1b[4mmy draft", rule) == "occupied"
assert editor(rule, marker + "text", "  continuation", rule) == "occupied"
assert editor(rule, "> my draft", rule) == "unknown"
assert editor(rule, "\x1b[90m> my draft", rule) == "unknown"
assert editor(rule, "> ", rule) == "unknown"
assert editor("────────", marker + "my draft", "────────") == "unknown"
assert editor(rule, marker + "my draft") == "unknown"
# Before the title script publishes identity, the foreground command alone
# must be enough to hold a draft, even with terminal colour escapes.
frame = f"%1|0|0|3|1|agy|||123|80|3|idle\n{rule}\n{marker}text\n{rule}\n"
with patch("subprocess.run", return_value=SimpleNamespace(returncode=0, stdout=frame.encode())):
    assert reader["snapshot"](["tmux"], "%1") == "occupied"
PY
# Codex file edits share agy's JSON refusal reason, but have their own UI.
export ROOST_RECORD_DIR="$d/records"
t set -p -t "$pane" @roost-session main
ROOST_CODEX_TUI=$$ adapters/codex/roost-codex-hook PermissionRequest <<<'{"session_id":"main","tool_name":"Edit","tool_input":{"file_path":"sample"}}'
rc=0
bin/roost dialog --json "$pane" >"$d/dialog" 2>"$d/guidance" || rc=$?
assert_eq "$rc" 6 "Codex edit refusal"
assert_contains "$(cat "$d/dialog")" unsupported_prompt "Codex edit reason"
assert_contains "$(cat "$d/guidance")" "roost dialog: request unknown" "Codex edit gets generic guidance"
scripts/roost-agent-state working <<<'{}'
t set -p -t "$pane" @roost-harness agy
t set -p -t "$pane" @roost-session "$id"
roost_target_tmux() { t "$@"; }
expect_session="$id" expect_turn=""
roost_send_expect_pin "$pane"
assert_contains "$guard_token" "/agy/$id/" "session send pins the conversation"
expect_session=old
rc=0
roost_send_expect_pin "$pane" || rc=$?
assert_eq "$rc" 11 "session send rejects a replaced conversation"
t set -p -t "$pane" @agent_state blocked
for cmd in dialog answer; do
  args=(--json "$pane")
  if [ "$cmd" = answer ]; then args=(--json --force "$pane" --deny); fi
  rc=0
  out="$(bin/roost "$cmd" "${args[@]}" </dev/null 2>&1)" || rc=$?
  assert_contains "$out" "agy prompts in the pane" "$cmd explains the refusal"
  assert_contains "$out" unsupported_prompt "$cmd returns a structured reason"
  if [ "$cmd" = dialog ]; then assert_eq "$rc" 6 "dialog refusal"; else assert_eq "$rc" 8 "answer refusal"; fi
done
export ROOST_WIRING_DIR="$d/wiring"
mkdir -p "$ROOST_WIRING_DIR/agy"
t set -g @roost-wiring-active on
# A local stand-in is the only client used in this test.
echo '#!/bin/sh' > "$d/agy"
echo 'printf "%s\n" "$@"' >> "$d/agy"
chmod +x "$d/agy"
doctor() { PATH="$PWD/shims:$d:$PATH" scripts/roost-doctor 2>&1 || true; }
assert_contains "$(doctor)" "agy title settings missing" "doctor detects stale wiring"
touch "$ROOST_WIRING_DIR/agy/settings.json"
assert_contains "$(doctor)" "agy title command missing" "doctor detects a settings file without the adapter"
bin/roost wiring apply
export ROOST_WIRING_DIR="$(t show-environment -g ROOST_WIRING_DIR | cut -d= -f2-)"
[ -f "$ROOST_WIRING_DIR/agy/settings.json" ]
# Resolve the resume argv through the same PATH wrapper as restore.
argv=()
while IFS= read -r word; do argv+=("$word"); done < <(roost_resume_env_argv agy; roost_resume_command agy "$id")
# Keep the search path private even if the fixture disappears.
for tool in dirname env tmux; do ln -s "$(command -v "$tool")" "$d/$tool"; done
assert_eq "$(PATH="$d" scripts/roost-pane-shell "${argv[@]}")" \
  "$(printf '%s\n' --settings "$ROOST_WIRING_DIR/agy/settings.json" --conversation "$id")" "restore passes through the shim"
assert_contains "$(doctor)" "agy title wired" "doctor recognises active wiring"
[ "$ROOST_TESTS_FAIL" -eq 0 ]
