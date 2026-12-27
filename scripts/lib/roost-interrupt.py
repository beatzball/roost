"""Evidence for one Escape. Never return bytes supplied by a pane or a prompt."""
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

spec = importlib.util.spec_from_file_location("editor", Path(__file__).parents[1] / "roost-input.py")
editor = importlib.util.module_from_spec(spec)
spec.loader.exec_module(editor)


def composer(tmux, pane, harness):
    geometry = "#{cursor_x}/#{cursor_y}/#{pane_width}/#{pane_height}"
    raw = subprocess.check_output(tmux + ["display-message", "-pt", pane, geometry,
                                         ";", "capture-pane", "-pet", pane], timeout=3)
    proof, *lines = raw.split(b"\n")[:-1]
    x, y, width, height = map(int, proof.split(b"/"))
    if width < 80 or height < 12 or len(lines) != height or not 0 <= y < height:
        return "screen"
    if harness == "codex":
        lines = [editor.OSC8.sub(b"", line) for line in lines]
    rows = [editor.ANSI.sub("", line.decode()).strip() for line in lines]
    # The queue can be folded into the hint on an otherwise empty Claude
    # editor. Codex keeps a dim prompt and inserts the queue above it.
    if harness == "claude":
        if "Press up to edit queued messages" in rows[y] and rows[y].startswith("❯"):
            return "queued"
        # A draft can hide the dim queue hint. A queued entry is a shaded
        # prompt followed by its own dim status, outside the active editor.
        for i in range(max(1, y - 12), y):
            if (rows[i].startswith("⎿  Queued ·") and rows[i - 1].startswith("❯ ")
                    and b"48;5;" in lines[i - 1] and b"38;5;" in lines[i]):
                return "queued"
    elif y >= 3 and "edit last queued message" in rows[y - 3]:
        if b"\x1b[1m" in lines[y - 3] and any(r.endswith("Queued follow-up inputs") for r in rows[:y - 3]):
            return "queued"
    # The spinner can vanish during streaming. Anchor to the actual empty
    # editor at the live cursor, then exclude overlays at its boundaries.
    # The mode name and optional status line do not identify a prompt.
    if editor.composer_input(harness, lines, x, y, width) != "empty":
        return "screen"
    if harness == "codex":
        if not height - 5 <= y <= height - 2 or any(rows[y - 2:y]) or rows[y + 1]:
            return "screen"
        if "\x1b[1m›" not in lines[y].decode():
            return "screen"
    else:
        if not height - 5 <= y <= height - 2:
            return "screen"
        # Claude can leave a working badge and no stop row after a manual
        # pre-text Escape. The active footer distinguishes the idle editor.
        # Both local commands below also offer Escape. Look only in the
        # current activity block, bounded by the last submitted prompt.
        if not any("esc to interrupt" in line.lower() for line in rows[y + 1:]):
            return "screen"
        for line in reversed(rows[:y]):
            if line.startswith("❯ "):
                if line.startswith(("❯ /compact", "❯ !")):
                    return "screen"
                break
            if re.match(r"^⎿\s+Running…", line) or "Compacting conversation…" in line:
                return "screen"
    # A modal surface may leave a copy of the editor visible. Only inspect
    # the UI immediately next to the prompt, never arbitrary earlier output.
    modal = re.compile(
        r"^(?:[❯›] )?[1-9][.)] |^(?:Allow |Do you want to |Would you like to "
        r"|Esc to cancel|Select an option|Browsing transcript|esc again to edit)"
    )
    if any(modal.match(line) for line in rows[y - 2:y] + rows[y + 1:]):
        return "screen"
    return proof.decode()


def transcript(path, harness, session):
    # A stale badge is possible even after a normal completion. Never infer
    # liveness from the absence of one particular terminal event.
    if not os.path.isabs(path) or not os.path.isfile(path):
        return "unknown", ""
    turn, state = "", "unknown"
    # Tool calls are children of one prompt. Their results and the next
    # request do not end or renumber it, even when several calls overlap.
    pending = set()
    questions = set()
    bound = False
    with open(path, "rb") as stream:
        for line in stream:
            if not line.endswith(b"\n"):
                return "unknown", ""
            row = json.loads(line)
            kind = row["type"]
            if harness == "codex":
                data = row.get("payload", {})
                if kind == "session_meta":
                    if data.get("session_id", data.get("id")) != session:
                        return "unknown", ""
                    bound = True
                if kind != "event_msg":
                    continue
                event = data.get("type")
                if event == "task_started":
                    if not bound:
                        return "unknown", ""
                    turn, state = data["turn_id"], "running"
                    pending.clear()
                elif event in ("task_complete", "turn_aborted"):
                    if data.get("turn_id") != turn:
                        return "unknown", ""
                    state = "stopped" if event == "turn_aborted" and data.get("reason") == "interrupted" else "ended"
                elif event in ("exec_approval_request", "request_user_input"):
                    state = "tool"
                elif event == "exec_command_begin":
                    pending.add(data["call_id"])
                elif event == "exec_command_end":
                    pending.discard(data["call_id"])
                else:
                    continue
            else:
                if row.get("isSidechain") or row.get("sessionId") != session:
                    continue
                # Manual and automatic compaction both end the visible
                # history. An automatic summary can even carry the old ID.
                # A model-backed skill starts with a human command row and
                # may then expand into local meta rows. Keep its prompt ID.
                if kind == "system" and row.get("subtype") == "compact_boundary":
                    turn, state = "", "ended"
                    pending.clear()
                    questions.clear()
                elif kind == "user" and not row.get("isMeta"):
                    if row.get("isCompactSummary") or row.get("rowSource") == "local":
                        turn, state = "", "ended"
                        continue
                    content = row["message"]["content"]
                    if isinstance(content, str):
                        turn = row.get("promptId") or ""
                        state = "running"
                        pending.clear()
                        questions.clear()
                    elif row.get("rowSource") == "harness" and content in (
                        [{"type": "text", "text": "[Request interrupted by user]"}],
                        [{"type": "text", "text": "[Request interrupted by user for tool use]"}],
                    ):
                        # A delayed marker can appear below a newer user row.
                        # An unbound marker ends our confidence, never the turn.
                        state = "stopped" if turn and row.get("promptId") == turn else "unknown"
                    elif isinstance(content, list):
                        for part in content:
                            if part.get("type") != "tool_result" or part.get("tool_use_id") not in pending:
                                state = "unknown"
                                break
                            pending.remove(part["tool_use_id"])
                            questions.discard(part["tool_use_id"])
                    else:
                        state = "unknown"
                elif kind == "assistant":
                    message = row["message"]
                    for block in message.get("content", []):
                        if block.get("type") == "tool_use":
                            pending.add(block["id"])
                            if block.get("name") == "AskUserQuestion":
                                questions.add(block["id"])
                    if not pending and message.get("stop_reason") not in (None, "tool_use"):
                        state = "ended"
                elif kind == "system" and row.get("subtype") == "turn_duration":
                    state = "ended"
                else:
                    continue
    if not re.fullmatch("[A-Za-z0-9_-]{1,100}", turn):
        return "unknown", ""
    if state == "running" and questions:
        return "tool", turn
    return state, turn


def main(mode, harness, session, path, *args):
    if mode == "screen":
        print(composer(["tmux", *args[:2]], args[2], harness))
        return
    if mode == "check":
        if transcript(path, harness, session) != ("running", args[0]):
            sys.exit(1)
        return
    if mode == "start":
        state, turn = transcript(path, harness, session)
        if state == "running":
            print(turn)
        return
    deadline = time.monotonic() + 3
    while True:
        state, turn = transcript(path, harness, session)
        if turn != args[0]:
            print("turn_changed")
            return
        if state == "stopped":
            print("stopped")
            return
        if time.monotonic() >= deadline:
            print("unproved")
            return
        time.sleep(.08)


if __name__ == "__main__":
    try:
        main(*sys.argv[1:])
    except (OSError, ValueError, TypeError, KeyError, IndexError, AttributeError, subprocess.SubprocessError):
        sys.exit(1)
