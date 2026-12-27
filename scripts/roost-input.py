#!/usr/bin/env python3
"""Read a visible composer. Unknown renderers pass through the initial gate.

The screen is evidence about an editor, not about the agent's working badge.
An empty cursor line alone is insufficient: a multiline draft can have its
cursor on an empty line, or at Home before the text. Never inspect scrollback.
"""
import datetime
import json
import os
import re
import stat
import subprocess
import sys
import time

ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
SGR = re.compile(r"\x1b\[([0-9;]*)m")


def renderer_borders(harness, raw_rows, width):
    """Only renderer-colored, full-pane rules can delimit an editor.

    Pi reserves a column for its cursor; Claude indents input by two columns.
    Human rules therefore cannot fill a renderer rule's full width. Color is
    checked as well: Pi uses dim borders, Claude the colors measured below.
    Themes/styles that do not match these measured renderings are unreadable.
    """
    # Measured empty and Home-on-text via /theme on private tmux 3.6.
    # Claude Code 2.1.358: dark and dark colorblind 244, light and light
    # colorblind 245, both ANSI-only themes white (37). Auto follows the
    # terminal. Codex 0.171.0: all 38 syntax themes retained the dim hint.
    dim, fg = False, None
    borders = []
    for row_no, raw in enumerate(raw_rows):
        visible, proof, offset = "", True, 0
        for match in ANSI.finditer(raw):
            chunk = raw[offset:match.start()]
            visible += chunk
            if chunk and not (dim if harness == "pi" else fg in (244, 245, "white")):
                proof = False
            seq = match.group()
            if seq.endswith("m"):
                params = [int(v or 0) for v in seq[2:-1].split(";")]
                i = 0
                while i < len(params):
                    v = params[i]
                    if v == 0: dim, fg = False, None
                    elif v == 2: dim = True
                    elif v == 22: dim = False
                    elif v == 39: fg = None
                    elif v == 38 and params[i + 1:i + 2] == [5] and i + 2 < len(params):
                        fg = params[i + 2]; i += 2
                    elif v == 38 and params[i + 1:i + 2] == [2]:
                        fg = None; i += 4
                    elif 30 <= v <= 37 or 90 <= v <= 97: fg = "white" if v == 37 else None
                    i += 1
            offset = match.end()
        chunk = raw[offset:]
        visible += chunk
        if chunk and not (dim if harness == "pi" else fg in (244, 245, "white")): proof = False
        if proof and width and visible == "─" * width:
            borders.append(row_no)
    return borders


def sgr_style(sgr, dim, inverse, fg):
    params = iter(int(value or 0) for value in sgr.split(";"))
    for attr in params:
        if attr in (38, 48, 58):
            # RGB channels and palette indices can have the same numbers as
            # SGR attributes. Consume the color payload before reading more.
            mode = next(params, None)
            if mode not in (2, 5):
                raise ValueError("unsupported SGR color mode")
            for _ in range(3 if mode == 2 else 1):
                value = next(params, -1)
                if not 0 <= value <= 255:
                    raise ValueError("invalid SGR color payload")
            if attr == 38:
                fg = value if mode == 5 else None
        elif attr in (0, 39) or 30 <= attr <= 37 or 90 <= attr <= 97:
            fg = None
        elif attr == 2:
            dim = True
        if attr in (0, 22):
            dim = False
        if attr == 7:
            inverse = True
        elif attr in (0, 27):
            inverse = False
    return dim, inverse, fg


def input_row(raw, dim, claude_cursor=False):
    parts = SGR.split(raw)
    chunks = parts[::2]
    if any("\x1b" in chunk for chunk in chunks):
        raise ValueError("unsupported input escape sequence")
    non_dim = []
    inverse, fg = False, None
    cursor = None
    for chunk, sgr in zip(chunks, parts[1::2] + [None]):
        # Dim runs keep their character positions so the marker is always excluded.
        non_dim.append(" " * len(chunk) if dim else chunk)
        if claude_cursor and chunk:
            if inverse and len(chunk) == 1 and "".join(non_dim[:-1]) in ("❯ ", "❯\u00a0"):
                cursor = len(non_dim) - 1
            elif cursor is not None:
                # A typed hint at Home also has an inverse first letter.
                # Only the real suggestion continues in dim after the cell.
                # The light renderer substitutes fg240 for dim. Restrict
                # that treatment to the measured queue hint on this row.
                light_queue = fg == 240 and chunks[cursor] + chunk == "Press up to edit queued messages"
                if not inverse and (dim or light_queue):
                    non_dim[cursor] = " "
                    if light_queue:
                        non_dim[-1] = " " * len(chunk)
                cursor = None
        if sgr is not None:
            dim, inverse, fg = sgr_style(sgr, dim, inverse, fg)
    return "".join(chunks), "".join(non_dim), dim


# 2026-12-27, macOS, detached private 120x40 tmux servers. Recorded raw
# output with pipe-pane before exec, compared DECSET/DECRST 2004 to capture
# -pe and the cursor at first prompt, after a dialog, after closing slash
# completion and after one local mock turn. Claude Code 2.1.358 (folder
# trust) emitted h,l,h before the first editor. Codex 0.171.0 (/model)
# emitted h. No reset spanned a visible empty composer at any checkpoint.
# Each harness on each of 3.4 and 3.6 sent one three-line user message to
# the loopback server after one paste-buffer -p -r and one Enter. The older
# server fallback in roost-send-guard.sh depends on these renderings.
def codex_input(raw_rows, x, y, after_paste=False):
    if not 0 <= y < len(raw_rows):
        return "unknown"
    # Inspect text only on the cursor's marker row. A marker in the transcript
    # or a cursor below the marker cannot establish that the composer is occupied.
    # For the initial hold, keep that uncertainty. Only the session path
    # requires a proved empty editor.
    # tmux can carry SGR across a full-width row, so reconstruct the style from
    # the start of the capture even though earlier text is not draft evidence.
    dim = False
    marker = None
    for index, raw in enumerate(raw_rows[:y + 1]):
        visible, non_dim, dim = input_row(raw.decode("utf-8"), dim)
        if visible.startswith("› "):
            marker = index
    # Codex 0.167.2 draws its ghost text in DIM. Use the cell styling even
    # when the hint is clipped or changed, and when a draft's cursor is at Home.
    if visible.startswith("› "):
        if non_dim[2:].strip():
            return "occupied"
        # The dim hint is drawn only in the empty composer. Require an
        # actual hint at its origin. A blank line after a draft, a marker
        # with no hint and a cursor on another row are inconclusive.
        if x == 2 and visible[2:].strip():
            return "empty"
    elif after_paste and marker is not None and visible.startswith("  ") and non_dim.strip():
        # A pasted block puts the cursor on the final indented continuation.
        # Only use this to recognize the draft, never to infer emptiness.
        return "occupied"
    return "unknown"


def classify(harness, rows, x, y, borders, draft_rows=None):
    if not 0 <= y < len(rows):
        return "unknown"
    if harness in ("claude", "pi"):
        # Claude's composer and pi's editor are enclosed by horizontal rules.
        # pi's editor.js render() puts scroll indicators IN those rules: a
        # rule with an arrow/count deliberately fails this pattern, because
        # offscreen draft text cannot be proved empty.
        # A draft may contain short OR full-width rules. Only rules proved
        # by the raw renderer attributes, width and margins are candidates.
        trusted = borders or []
        top = next((i for i in range(y - 1, -1, -1) if i in trusted), None)
        bottom = next((i for i in range(y + 1, len(rows)) if i in trusted), None)
        if top is None or bottom is None:
            return "unknown"
        body = rows[top + 1:bottom]
        if harness == "claude":
            if not body or not body[0].startswith("❯ "):
                return "unknown"
            if draft_rows is not None:
                body = draft_rows[top + 1:bottom]
            body[0] = body[0][2:]
        if any(s.strip() for s in body):
            return "occupied"
        # A cursor after spaces, on a continuation line, or inside a menu
        # does not prove an empty editor even if capture trimmed the spaces.
        want_x = 2 if harness == "claude" else 0
        return "empty" if y == top + 1 and x == want_x else "unknown"
    return "unknown"


def snapshot(tmux, pane, after_paste=False, session=False, outside_draft=False):
    fmt = "#{pane_id}|#{pane_dead}|#{pane_in_mode}|#{cursor_x}|#{cursor_y}|#{pane_current_command}|#{@roost-harness}|#{@roost-name}|#{pane_pid}|#{pane_width}|#{@agent_state}"
    try:
        # Compare like-for-like with send's plain trust capture. The ANSI
        # capture can retain trailing spaces dropped by capture-pane -p.
        capture = ["capture-pane", "-p", "-t", pane]
        if not outside_draft:
            capture.append("-e")
        r = subprocess.run(tmux + ["display-message", "-p", "-t", pane, fmt, ";"] + capture,
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=5)
        # Only LF separates terminal rows. str.splitlines() also splits a
        # person's literal Unicode line-separator characters, shifting the
        # cursor index onto a different row and potentially hiding a draft.
        lines = r.stdout.split(b"\n")
        fields = lines[0].decode("utf-8", "replace").split("|")
        ident, dead, in_mode, sx, sy, command, harness, name, pid, swidth, state = fields
        if r.returncode or ident != pane or dead != "0":
            return "unknown"
        if in_mode != "0":
            return "unknown"
        # Identity options survive an agent leaving its shell. Prefer a
        # proved bare foreground shell over that stale harness name. A sh
        # tool running inside an agent is NOT that shell: its pane process
        # either has script arguments or does not own the foreground group.
        if command.lstrip("-") in ("sh", "bash", "dash", "zsh", "ksh", "fish"):
            args = subprocess.check_output(["ps", "-o", "args=", "-p", pid], timeout=5).decode().split()
            foreground = subprocess.check_output(["ps", "-o", "tpgid=", "-p", pid], timeout=5).decode().strip()
            if foreground == pid and args and all(a.startswith("-") and a not in ("-c", "-s") for a in args[1:]):
                harness = "shell"
        if not harness:
            if command in ("claude", "codex", "opencode", "copilot", "pi"):
                harness = command
            elif re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", command):
                harness = "claude"
            elif name in ("claude", "codex", "opencode", "copilot", "pi"):
                harness = name
        x, y, width = int(sx), int(sy), int(swidth)
        if outside_draft:
            # A dialog choice starts with a marker too. Require the entire
            # block at the cursor, including the two-column continuation
            # margin, and leave any other matching rows for the adapter.
            if harness != "codex":
                return ""
            original, text = sys.stdin.buffer.read().decode().split("\0", 1)
            draft = text.split("\n")
            wanted = ["› " + draft[0]] + ["  " + line for line in draft[1:]]
            start = y + 1 - len(wanted)
            if start < 0 or x != 2 + len(draft[-1]):
                return ""
            screen = [row.decode() for row in lines[1:]]
            if "\n".join(screen).rstrip("\n") != original or screen[start:y + 1] != wanted:
                return ""
            return "\n".join(screen[:start] + ["[composer]"] + screen[y + 1:])
        if harness == "codex":
            return codex_input(lines[1:], x, y, after_paste)
        raw_rows = [line.decode("utf-8", "replace") for line in lines[1:]]
        rows = [ANSI.sub("", s).rstrip() for s in raw_rows]
        # Claude Code 2.1.322 draws a non-breaking space after its marker
        # (measured in an isolated home). It separates the marker from text
        # just like an ordinary space; it is not itself a human draft.
        rows = ["❯ " + s[2:] if s.startswith("❯\u00a0") else s for s in rows]
        # capture-pane strips trailing spaces, including the one after ❯.
        rows = [s + " " if s == "❯" else s for s in rows]
        borders = renderer_borders(harness, raw_rows, width)
        draft_rows = None
        if harness == "claude":
            # Claude Code 2.1.330 shows `❯ ESC[2mTry "create a util logging.py
            # that…"ESC[0m` in the measured empty editor row (#258).
            draft_rows = []
            dim = False
            for raw, visible in zip(raw_rows, rows):
                # In 2.1.358 the inverse cursor cell can cover the first
                # letter of a dim suggestion. Only remove that one letter
                # when the remaining hint is visibly dim.
                # The queued hint has an intervening foreground reset.
                try:
                    _, non_dim, dim = input_row(raw, dim, session)
                except ValueError:
                    # With uncertain styling, keep visible text as draft evidence.
                    non_dim, dim = visible, False
                draft_rows.append(non_dim)
        result = classify(harness, rows, x, y, borders, draft_rows)
        return result
    except (ValueError, IndexError, OSError, subprocess.SubprocessError):
        return "" if outside_draft else "unknown"


def user_record(record, harness, session):
    """Return the first submitted user text, ignoring reply and tool records."""
    if harness == "claude" and record.get("type") == "user":
        message = record["message"]
        if record.get("toolUseResult") or record.get("isMeta") or record.get("isSidechain"):
            return None
        if record["sessionId"] != session or message["role"] != "user":
            raise ValueError("wrong conversation")
        return message["content"]
    if harness == "codex" and record.get("type") == "event_msg":
        event = record["payload"]
        if event["type"] == "item_completed" and event["item"]["type"] == "UserMessage":
            content = event["item"]["content"]
            if event["thread_id"] != session or len(content) != 1 or content[0]["type"] != "text":
                raise ValueError("wrong thread or mixed content")
            return content[0]["text"]
    return None


def submission(tmux, pane, guard, guard_format, baseline=None):
    """Bound the fallback to this pane incarnation and an append-only JSONL tail.

    A busy agent may finish a different turn during paste. Neither its state
    nor a new reply counts. Take the offset immediately before the one guarded
    Enter and check only the first new user record, including its session and
    full text. Never search backwards for a match or print conversation data.
    """
    harness, session = guard.split("/")[4:6]
    if harness not in ("claude", "codex"):
        return ""
    current = subprocess.check_output(tmux + ["display-message", "-pt", pane,
                                      guard_format + "|#{@roost-transcript-path}"], timeout=3)
    token, path = current.rstrip(b"\n").decode().split("|", 1)
    if token != guard or not os.path.isabs(path) or not path.endswith(".jsonl"):
        return ""
    fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as log:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode):
            return ""
        identity = [path, info.st_dev, info.st_ino]
        if baseline is None:
            if info.st_size and os.pread(fd, 1, info.st_size - 1) != b"\n":
                return ""
            return json.dumps([identity, info.st_size, time.time()])
        previous, offset, started = json.loads(baseline)
        if identity != previous or not 0 < info.st_size - offset <= 4194304:
            return ""
        log.seek(offset)
        data = log.read(info.st_size - offset)
        for line in data.split(b"\n")[:-1]:
            record = json.loads(line)
            text = user_record(record, harness, session)
            if text is not None:
                # A buffered write can append an old, identical prompt.
                # Both measured records carry a UTC submission timestamp.
                stamp = datetime.datetime.strptime(record["timestamp"], "%Y-%m-%dT%H:%M:%S.%fZ")
                when = stamp.replace(tzinfo=datetime.timezone.utc).timestamp()
                if not started <= when <= time.time():
                    return ""
                # The two measured TUIs strip trailing newlines on submission.
                expected = sys.stdin.buffer.read().decode()
                if text and text in (expected, expected.rstrip("\n")):
                    return "matched"
                break
    return ""


if __name__ == "__main__":
    # Explicit flag and socket: never fall back to the production server.
    tmux = ["tmux", sys.argv[1], sys.argv[2]]
    if "--receipt" in sys.argv[4:]:
        try:
            print(submission(tmux, sys.argv[3], *sys.argv[sys.argv.index("--receipt") + 1:]))
        except (OSError, ValueError, KeyError, IndexError, TypeError, AttributeError, OverflowError, subprocess.SubprocessError):
            pass
    else:
        print(snapshot(tmux, sys.argv[3], after_paste="--after-paste" in sys.argv[4:],
                       session="--session" in sys.argv[4:], outside_draft="--outside-draft" in sys.argv[4:]))
