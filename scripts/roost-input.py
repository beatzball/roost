#!/usr/bin/env python3
"""Read a visible composer. Unknown renderers pass through the initial gate.

The screen is evidence about an editor, not about the agent's working badge.
An empty cursor line alone is insufficient: a multiline draft can have its
cursor on an empty line, or at Home before the text. Never inspect scrollback.
"""
import re
import subprocess
import sys

ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
SGR = re.compile(r"\x1b\[([0-9;]*)m")


# Codex 0.171.0 paints OSC 8 around URLs in the composer and history.
# Remove the link metadata only, including on wrapped rows. Keep the label,
# all SGR (the empty hint depends on it) and any unrecognized escape intact.
OSC8 = re.compile(rb"\x1b\]8;[^;\x00-\x1f\x7f]*;[^\x00-\x1f\x7f]*(?:\x07|\x1b\\)")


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
                fg = value if mode == 5 else "rgb"
        elif attr in (0, 39):
            fg = None
        elif 30 <= attr <= 37 or 90 <= attr <= 97:
            fg = attr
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
def codex_input(raw_rows, x, y):
    if not 0 <= y < len(raw_rows):
        return "unknown"
    # Inspect text only on the cursor's marker row. A marker in the transcript
    # or a cursor below the marker cannot establish that the composer is occupied.
    # For the initial hold, keep that uncertainty. Only the session path
    # requires a proved empty editor.
    # tmux can carry SGR across a full-width row, so reconstruct the style from
    # the start of the capture even though earlier text is not draft evidence.
    dim = False
    for raw in raw_rows[:y + 1]:
        visible, non_dim, dim = input_row(raw.decode("utf-8"), dim)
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


def agy_editor(raw_rows, rows, x, y, width):
    """Return the focused box's state and all visible draft lines, if any."""
    # capture-pane -pe can omit the first grey escape if the row above
    # already used that colour. The two full-width rules are still visible.
    rule = "─" * width
    if width < 8 or not 0 <= y < len(rows):
        return "unknown", []
    top = next((i for i in range(y - 1, -1, -1) if rows[i] == rule), None)
    bottom = next((i for i in range(y + 1, len(rows)) if rows[i] == rule), None)
    if top is None or bottom is None:
        return "unknown", []
    first = top + 1
    # The marker changes foreground and resets it immediately. A
    # greater-than sign in a transcript or a choice is not an editor.
    marker = re.fullmatch(r"\x1b\[([0-9;]*)m>\x1b\[(?:0|39)?m(?: (.*))?", raw_rows[first])
    if not marker:
        return "unknown", []
    _, _, marker_fg = sgr_style(marker[1], False, False, None)
    if marker_fg is None:
        return "unknown", []

    # A person can type the hint verbatim and move to Home. Follow the
    # foreground through every run, including a reset partway through the
    # line. A background, dim or underline alone cannot establish a hint.
    parts = SGR.split(marker[2] or "")
    fg = None
    colours = set()
    for chunk, sgr in zip(parts[::2], parts[1::2] + [None]):
        if "\x1b" in chunk:
            return "unknown", []
        if chunk:
            colours.add(fg)
        if sgr is not None:
            _, _, fg = sgr_style(sgr, False, False, fg)

    continuation = rows[first + 1:bottom]
    if not continuation and x == 2 and None not in colours:
        return "empty", []
    if None not in colours and not any(row.strip() for row in continuation):
        return "unknown", []
    # Mixed styling proves the presence of a draft, but cannot establish
    # that every visible character belongs to a session-pinned paste.
    if colours - {None} or y != bottom - 1 or any(not row.startswith("  ") for row in continuation):
        return "occupied", []
    return "occupied", [rows[first][2:]] + [row[2:] for row in continuation]


def own_draft(harness, raw_rows, x, y, width, text):
    """The active editor must end at the cursor with our text.

    Measured at 80x24 and 38x12. The start can scroll away. Claude Code
    replaces the top rule with an up count, while Codex keeps the continuation
    indent and a blank row below. A question can leave the entire paste on
    screen elsewhere. Never search outside the focused block for a match.
    """
    rows = [ANSI.sub("", row).rstrip() for row in raw_rows]
    if not 0 <= y < len(rows) or not 0 <= x < width:
        return False
    if harness == "agy":
        # A modal can leave the entire editor painted behind it. Require
        # the cursor at the visible end, and account for every wrapped row.
        _, body = agy_editor(raw_rows, rows, x, y, width)
        if not body or x != len(body[-1]) + 2:
            return False
        # agy wraps at a word boundary and can consume one separator.
        remaining = text
        for i, line in enumerate(body):
            if i and remaining.startswith((" ", "\\n")):
                remaining = remaining[1:]
            if not line or not remaining.startswith(line):
                return False
            remaining = remaining[len(line):]
        return not remaining
    if harness == "codex":
        if y + 1 >= len(rows) or rows[y + 1]:
            return False
        # A choice also uses ›. Codex indents choices and puts the cursor
        # on its answer controls. Only a composer has this left margin.
        start = y
        while start >= 0 and not rows[start].startswith("› "):
            if rows[start] and not rows[start].startswith("  "):
                break
            start -= 1
        clipped = start < 0 or not rows[start].startswith("› ")
        if clipped:
            start += 1
    else:
        if harness not in ("claude", "pi"):
            return False
        rules = renderer_borders(harness, raw_rows, width)
        if y + 1 not in rules:
            return False
        start = y
        while start > 0 and start - 1 not in rules:
            top = rows[start - 1]
            if harness == "claude" and len(top) == width and re.fullmatch(r"─── ↑ [1-9][0-9]* more ─+", top):
                break
            start -= 1
        if not start:
            return False
        clipped = start - 1 not in rules
        if harness == "claude" and not clipped and not rows[start].startswith(("❯ ", "❯\u00a0")):
            return False

    margin = 0 if harness == "pi" else 2
    if x < margin or start > y:
        return False
    body = rows[start:y + 1]
    if margin:
        if any(row and not row.startswith("  ") for row in body[0 if clipped else 1:]):
            return False
        body = [row[margin:] for row in body]
    # Codex 0.171.0 puts the viewport arrow in the last column of
    # the first input row when a block of short lines overflows vertically.
    if harness == "codex" and len(rows[start]) == width and body[0].endswith("  ↑"):
        body[0] = body[0][:-1].rstrip()
        clipped = True
    # The last row must finish at the cursor. A Home cursor in front of
    # the same words is not evidence of this paste. tmux trims the final
    # blank cell. Columns differ from character counts for tabs and wide
    # Unicode, so leave those to the full text and frame checks below.
    if body[-1].isascii() and "\t" not in text:
        end = margin + len(body[-1])
        if x - end not in (0, len(text) - len(text.rstrip(" "))):
            return False
    # Wraps and expanded tabs can move or add whitespace. Require
    # all available text, including the last cursor row, not just a keyword.
    tail = "".join("".join(body).split())
    wanted = "".join(text.split())
    if not tail or not wanted:
        return False
    if clipped and harness == "codex" and (len(body) < 2 or y < len(rows) - 6):
        return False
    if harness == "claude":
        if any("Send or clear your message to answer" in row for row in rows[:start]):
            return False
    # Measured chips at the live cursor. Claude displays the LF count and
    # a harness-assigned serial. Codex reports the character count. Pi's
    # editor.js uses the line count (LFs + 1) or the size in UTF-16 units.
    if not clipped:
        count = text.count("\n")
        if harness == "claude" and (count or len(text) > 1000):
            suffix = re.escape(f"+{count}lines") if count else ""
            if re.fullmatch(r"\[Pastedtext#[1-9][0-9]*" + suffix + r"\]", tail):
                return True
        if harness == "codex" and len(text) > 1000 and tail == f"[PastedContent{len(text)}chars]":
            return True
        if harness == "pi" and (count >= 10 or len(text) > 1000):
            units = len(text.encode("utf-16-le")) // 2
            size = f"+{count + 1}lines" if count >= 10 else f"{units}chars"
            if re.fullmatch(r"\[paste#[1-9][0-9]*" + re.escape(size) + r"\]", tail):
                return True
    if clipped:
        # Do not let a footer or choice prove a one-word reply. Short
        # replies need their complete marker and the entire literal text.
        return len(tail) >= 16 and wanted.endswith(tail)
    return tail == wanted


def composer_input(harness, raw_lines, x, y, width):
    """Classify the editor in the same styled frame that supplied its cursor."""
    if harness == "codex":
        return codex_input(raw_lines, x, y)
    raw_rows = [line.decode("utf-8", "replace") for line in raw_lines]
    rows = [ANSI.sub("", s).rstrip() for s in raw_rows]
    if harness == "agy":
        return agy_editor(raw_rows, rows, x, y, width)[0]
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
                _, non_dim, dim = input_row(raw, dim, claude_cursor=True)
            except ValueError:
                # With uncertain styling, keep visible text as draft evidence.
                non_dim, dim = visible, False
            draft_rows.append(non_dim)
    result = classify(harness, rows, x, y, borders, draft_rows)
    return result


def snapshot(tmux, pane, pasted=None, outside_draft=False):
    fmt = "#{pane_id}|#{pane_dead}|#{pane_in_mode}|#{cursor_x}|#{cursor_y}|#{pane_current_command}|#{@roost-harness}|#{@roost-name}|#{pane_pid}|#{pane_width}|#{pane_height}|#{@agent_state}"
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
        ident, dead, in_mode, sx, sy, command, harness, name, pid, swidth, sheight, state = fields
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
            if command in ("claude", "codex", "opencode", "copilot", "pi", "agy"):
                harness = command
            elif re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", command):
                harness = "claude"
            elif name in ("claude", "codex", "opencode", "copilot", "pi", "agy"):
                harness = name
        x, y, width = int(sx), int(sy), int(swidth)
        if harness == "codex":
            lines[1:] = [OSC8.sub(b"", row) for row in lines[1:]]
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
        if pasted is not None:
            raw_rows = [line.decode("utf-8") for line in lines[1:]]
            if own_draft(harness, raw_rows, x, y, width, pasted):
                # Use the cursor and size from this very capture. Fetching
                # them again could bind Enter to a question drawn meanwhile.
                return f"matched {x}/{y}/{width}/{int(sheight)}"
            return "unknown"
        return composer_input(harness, lines[1:], x, y, width)
    except (ValueError, IndexError, OSError, subprocess.SubprocessError):
        return "" if outside_draft else "unknown"


if __name__ == "__main__":
    # Explicit flag and socket: never fall back to the production server.
    tmux = ["tmux", sys.argv[1], sys.argv[2]]
    pasted = sys.stdin.buffer.read().decode() if "--after-paste" in sys.argv[4:] else None
    print(snapshot(tmux, sys.argv[3], pasted=pasted, outside_draft="--outside-draft" in sys.argv[4:]))
