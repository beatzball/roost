#!/usr/bin/env python3
"""Editor with an external draft control and a byte receipt."""
import json
import os
import select
import subprocess
import sys
import termios
import tty
from pathlib import Path

path = sys.argv[1]
harness = os.environ.get("ROOST_TEST_INPUT_HARNESS")
if harness == "codex":
    ghost = json.loads(Path(__file__).with_name("codex-ghost.json").read_text())
fd = sys.stdin.fileno()
old = termios.tcgetattr(fd)
tty.setraw(fd)
line, carry, previous = "human draft", b"", None


def draw():
    width = os.get_terminal_size(fd).columns
    border = "\x1b[38;5;244m" + "─" * width + "\x1b[0m"
    # Large pastes may collapse. The receipt, rather than this screen, proves
    # that the existing transport delivered every byte exactly once.
    visible = line
    if len(line) > 1000:
        if harness == "codex":
            visible = f"[Pasted Content {len(line)} chars]"
        else:
            lines = line.count("\n")
            visible = f"[Pasted text #1 +{lines} lines]" if lines else "[Pasted text #1]"
    if harness == "codex":
        row = "› " + visible.replace("\n", "\r\n  ") if visible else ghost
        screen = row + "\x1b[0m\r\n\r\n? for shortcuts"
        cursor = str(visible.count("\n") + 1) + ";"
    else:
        row = "❯ " + visible.replace("\n", "\r\n  ")
        if harness == "claude" and not visible:
            row += '\x1b[2mTry "create a util logging.py that…"\x1b[0m'
        screen = border + "\r\n" + row + "\r\n" + border
        cursor = str(visible.count("\n") + 2) + ";"
    if harness == "agy":
        marker = "\x1b[94m>\x1b[39m "
        hint = "\x1b[90mAuto mode: edits & safe commands auto-approved (shift+tab to cycle)\x1b[39m"
        screen = border + "\r\n" + marker + (visible or hint) + "\r\n" + border
        cursor = "2;"
    if visible and Path(path + ".scroll").exists():
        last = visible[-(width - 5):]
        if harness == "claude":
            top = border.replace("─" * width, "─── ↑ 4 more " + "─" * (width - 13))
            screen = top + "\r\n  " + last + "\r\n" + border
        else:
            height = os.get_terminal_size(fd).lines
            prev = visible[-2 * (width - 5):-(width - 5)]
            screen = "\r\n" * (height - 5) + "  " + prev + "\r\n  " + last + "\r\n\r\n? for shortcuts"
        cursor = "2;" if harness == "claude" else str(height - 3) + ";"
        visible = last
    if Path(path + ".links").exists():
        # Reproduce OSC 8 in capture-pane -pe when tmux preserves links.
        def hyperlink(uri, label):
            return "\x1b]8;;" + uri + "\x1b\\" + label + "\x1b]8;;\x1b\\"

        history = hyperlink("https://example.org/short", "the earlier link")
        rows = [visible[i:i + width - 2] for i in range(0, len(visible), width - 2)]
        if visible.startswith("https://"):
            screen = history + "\r\n" + "\r\n".join(
                ("› " if i == 0 else "  ") + hyperlink(visible, row) for i, row in enumerate(rows))
            screen += "\r\n\r\n? for shortcuts"
            cursor = str(len(rows) + 1) + ";"
            visible = rows[-1]
        else:
            screen = history + "\r\n" + screen
            cursor = "2;"
    if visible and Path(path + ".ask").exists():
        screen = "Which color?\r\n› 1. Blue\r\n  2. Red\r\n\r\n› " + visible
        cursor = str(visible.count("\n") + 2) + ";"
    if harness == "agy" and visible and Path(path + ".focus").exists():
        # Leave the entire matching paste on screen behind a focused chooser.
        screen = "Allow?\r\n" + screen
        cursor = "1;"
    if visible and Path(path + ".replace").exists():
        screen = "› other draft"
    if Path(path + ".queue").exists() and line == "queued":
        hint = "\x1b[7m\x1b[39mP\x1b[0m\x1b[38;5;240mress up to edit queued messages\x1b[0m"
        light = border.replace("244", "245")
        screen = light + "\r\n❯ " + hint + "\r\n" + light
        visible = ""
    if Path(path + ".dialog").exists():
        screen = Path(__file__).with_name("trust-codex.txt").read_text().replace("\n", "\r\n")
    if Path(path + ".unknown").exists() or (visible and Path(path + ".obscured").exists()):
        screen = "unreadable editor"
    sys.stdout.write("\x1b[2J\x1b[H" + screen + "\x1b[" + cursor + str(len(visible.split("\n")[-1]) + 3) + "H")
    sys.stdout.flush()


try:
    if os.environ.get("ROOST_TEST_INPUT_BRACKETS") != "0":
        sys.stdout.write("\x1b[?2004h")
    while True:
        control = open(path + ".draft").read()
        if control != previous:
            line, previous = control, control
            draw()
        if not select.select([fd], [], [], 0.05)[0]:
            continue
        raw = os.read(fd, 65536)
        with open(path + ".keys", "ab") as receipt:
            receipt.write(raw)
        carry += raw
        # Bracketed paste is one block; its embedded newlines are text.
        while carry:
            if carry.startswith(b"\x1b[200~"):
                end = carry.find(b"\x1b[201~")
                if end < 0:
                    break
                if not Path(path + ".discard").exists():
                    if line == "queued" and Path(path + ".queue").exists():
                        line = ""
                    line += carry[6:end].decode().replace("\r", "\n")
                carry = carry[end + 6:]
            elif carry[0] == 27 and len(carry) < 6:
                break
            else:
                ch, carry = carry[:1], carry[1:]
                if ch == b"\x15":
                    line = ""
                elif ch in (b"\r", b"\n"):
                    if Path(path + ".swallow").exists():
                        continue
                    with open(path, "a") as receipt:
                        receipt.write(json.dumps(line) + "\n")
                    if Path(path + ".followup").exists():
                        Path(path + ".dialog").touch()
                    if len(sys.argv) > 2:
                        # Optional real hooks let the receipts and turn records
                        # independently prove which prompt this fixture ran.
                        subprocess.run([sys.argv[2], "working"], stdin=subprocess.DEVNULL, check=True)
                        subprocess.run([sys.argv[2], "done", "--stop-hook"], input=json.dumps(
                            {"last_assistant_message": "REPLY-TO[" + line + "]"}).encode(), check=True)
                    line = ""
                else:
                    line += ch.decode()
            draw()
finally:
    termios.tcsetattr(fd, termios.TCSADRAIN, old)
