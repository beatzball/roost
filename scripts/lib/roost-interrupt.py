"""Evidence for one Escape. Never return bytes supplied by a pane or a prompt."""
import datetime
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
    rows = [editor.ANSI.sub("", line.decode()).strip() for line in lines]
    # The queue can be folded into the hint on an otherwise empty Claude
    # editor. Codex keeps a dim prompt and inserts the queue above it.
    if harness == "claude" and y == height - 3 and rows[y].startswith("❯"):
        if "Press up to edit queued messages" in rows[y]:
            return "queued"
        # A draft hides the editor hint. The dim queued status follows a
        # shaded prompt, above the active spinner. An ordinary output line
        # spelling the status cannot establish a queued message.
        for i in range(max(1, y - 12), y):
            if (rows[i].startswith("⎿  Queued ·") and rows[i - 1].startswith("❯ ")
                    and b"48;5;" in lines[i - 1] and b"38;5;" in lines[i]):
                return "queued"
    if harness == "codex" and y == height - 4 and "edit last queued message" in rows[y - 3]:
        if b"\x1b[1m" in lines[y - 3] and any(item.endswith("Queued follow-up inputs") for item in rows[:y - 3]):
            return "queued"
    if x != 2:
        return "screen"
    # Anchor the interrupt affordance to the live, styled composer. Model
    # output can print a perfect-looking second status line above a dialog.
    if harness == "claude":
        if y != height - 3 or rows[y] != "❯" or not rows[-1].startswith(("⏵", "?")):
            return "screen"
        if "esc to interrupt" not in rows[-1] or re.search(r"shell|background|agent running|task running", rows[-1]):
            return "screen"
        if not {y - 1, y + 1}.issubset(editor.renderer_borders(harness, [l.decode() for l in lines], width)):
            return "screen"
    else:
        if y != height - 4 or editor.codex_input(lines, x, y) != "empty":
            return "screen"
        if not re.fullmatch(r"[•◦] Working \([^)]+ • esc to interrupt\)", rows[y - 3]):
            return "screen"
        if any(rows[y - 2:y]) or rows[y + 1] or not rows[y + 2] or "esc again" in rows[-1]:
            return "screen"
        if "\x1b[1m›" not in lines[y].decode() or b"\x1b[0;1mesc" not in lines[y - 3]:
            return "screen"
    return proof.decode()


def transcript(path, harness, session, since):
    # A stale badge is possible even after a normal completion. Never infer
    # liveness from the absence of one particular terminal event.
    if not os.path.isabs(path) or not os.path.isfile(path):
        return "unknown", ""
    turn, state = "", "unknown"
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
                elif event in ("task_complete", "turn_aborted"):
                    if data.get("turn_id") != turn:
                        return "unknown", ""
                    state = "stopped" if event == "turn_aborted" and data.get("reason") == "interrupted" else "ended"
                elif event in ("exec_command_begin", "exec_approval_request", "request_user_input"):
                    state = "tool"
                elif event == "exec_command_end" and state == "tool":
                    state = "running"
                else:
                    continue
            else:
                if row.get("isSidechain") or row.get("sessionId") != session:
                    continue
                if kind == "user" and not row.get("isMeta"):
                    content = row["message"]["content"]
                    if isinstance(content, str):
                        turn, state = row["uuid"], "running"
                    elif row.get("rowSource") == "harness" and content in (
                        [{"type": "text", "text": "[Request interrupted by user]"}],
                        [{"type": "text", "text": "[Request interrupted by user for tool use]"}],
                    ):
                        state = "stopped"
                    else:
                        state = "unknown"
                elif kind == "assistant":
                    state = "tool" if row["message"].get("stop_reason") == "tool_use" else "ended"
                elif kind == "system" and row.get("subtype") == "turn_duration":
                    state = "ended"
                elif kind == "api-request" and state == "tool":
                    state = "running"
                else:
                    continue
            if state == "running" and (kind == "user" or (kind == "event_msg" and event == "task_started")):
                stamp = datetime.datetime.fromisoformat(row["timestamp"].replace("Z", "+00:00"))
                if not int(since) - 2 <= stamp.timestamp() <= time.time() + 2:
                    state = "unknown"
    if not re.fullmatch("[A-Za-z0-9_-]{1,100}", turn):
        return "unknown", ""
    return state, turn


def main(mode, harness, session, since, path, *args):
    if mode == "screen":
        print(composer(["tmux", *args[:2]], args[2], harness))
        return
    if mode == "check":
        expected, replies, number = args
        high = max((int(f.name) for f in Path(replies).iterdir()
                    if re.fullmatch("[0-9]{1,15}", f.name) and f.is_file()), default=0)
        if high + 1 != int(number) or transcript(path, harness, session, since) != ("running", expected):
            sys.exit(1)
        return
    if mode == "start":
        state, turn = transcript(path, harness, session, since)
        if state == "running":
            print(turn)
        return
    deadline = time.monotonic() + 3
    while True:
        state, turn = transcript(path, harness, session, since)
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
