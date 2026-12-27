"""Identify the one kept request consistent with the visible Claude or Codex box (M10/M11).

Only the terminal capture travels on stdin. The pane options and arguments
contain identifiers, never a tool input. Do not print diagnostics: even a
decoder's exception can reproduce a line of the request.
"""
import hashlib
import json
import os
import re
import sys
import unicodedata
import zlib


def rule(row, glyph):
    return len(row) >= 20 and row == glyph * len(row)


def compact(text):
    # With exactly one open main request, wrap points and explicit newlines
    # need no disambiguation in labels. Only the comparison loses whitespace.
    # Claude shell commands need the line boundaries too (M14).
    return "".join(text.split())


def numbered(rows, start, end, indent):
    """The focus row is the first. Return the labels with their continuation rows."""
    items = []
    for line in rows[start:end]:
        prefix = indent + ("❯ " if not items else "  ") + str(len(items) + 1) + ". "
        if line.startswith(prefix):
            items.append([line[len(prefix):]])
        elif items and line.startswith(indent + "     "):
            items[-1].append(line[len(indent) + 5:])
        else:
            return []
    return items


def bordered(rows):
    # M14. capture-pane strips the trailing space on an empty logical
    # line, leaving just the border. Keep that row in the comparison.
    if all(row == " │" or row.startswith(" │ ") for row in rows):
        return [row[3:] for row in rows]


def columns(text):
    # M14. Both 🍎 and 茶 used two cells before a tab. Python's
    # expandtabs counts both as one character.
    if text.isascii():
        return len(text)
    return sum(2 if unicodedata.east_asian_width(c) in ("W", "F") else 1 for c in text)


def command_matches(command, rows, width):
    # Every explicit LF needs another screen row. A soft wrap may split
    # one logical line across several rows, even in the middle of a word.
    # Never let a spare or missing blank row stand in for a wrap.
    parts = iter(rows)
    for line in command.split("\n"):
        # M14. Claude expands tabs at eight-column stops from the start
        # of the command text. tmux drops final spaces, including a whole
        # line of them. Tab stops continue across soft wraps.
        fields = line.split("\t")
        # Each tab ends on a multiple of eight, so only the field since
        # the previous tab contributes to the next stop.
        for i in range(len(fields) - 1):
            fields[i] += " " * (8 - columns(fields[i]) % 8)
        remaining = "".join(fields).rstrip(" ")
        part = next(parts, None)
        if part is None:
            return False
        while part != remaining:
            if not part or not remaining.startswith(part):
                return False
            remaining = remaining[len(part):]
            # A run can straddle the break. tmux loses exactly the
            # spaces that filled this row. Require the rest on the next.
            free = width - columns(part)
            if free > 0 and remaining.startswith(" " * (free + 1)):
                remaining = remaining[free:]
            part = next(parts, None)
    return next(parts, None) is None


def permission(rows):
    if len(rows) < 10 or not re.fullmatch(
        r" tab to amend · (?:ctrl\+x ctrl\+k twice to stop background agents · )?esc to cancel", rows[-1]
    ) or rows[-2]:
        return
    # Start at the end. A command quoted in the transcript (and the pending
    # tool list) is outside these rules. Never search the whole pane for it.
    prompt = next((i for i in range(len(rows)-3, 1, -1)
                   if rows[i].startswith(" Do you want to ")), None)
    if prompt is None:
        return
    # M13: Claude drops both spacer rows together below 28 lines at
    # opening. A resize can preserve either layout. Keep both rules and
    # every body row. A lone spacer means an incomplete redraw.
    top = next((i for i in range(3, prompt) if rule(rows[i], "╌")), None)
    if top is None:
        return
    spaced = not rows[top-1]
    header = rows[2:top - int(spaced)]
    bottom = prompt - 2 if spaced else prompt - 1
    if bottom <= top + 1 or (spaced and rows[prompt-1]):
        return
    if rows[bottom] != rows[top] or not header or not header[0].startswith(" "):
        return
    first = next((i for i in range(prompt+1, len(rows)-2) if rows[i].startswith(" ❯ 1. ")), None)
    if first is None:
        return
    choices = numbered(rows, first, len(rows)-2, " ")
    if not 2 <= len(choices) <= 4 or choices[0] != ["Yes"] or choices[-1] != ["No"]:
        return
    if any(not opt[0].startswith("Yes, ") for opt in choices[1:-1]):
        return
    head = re.fullmatch(r" (Bash command|Edit file|Create file|Overwrite file)", rows[1])
    if not head:
        return
    title = head[1]
    body = rows[top+1:bottom]
    if title == "Bash command" and rows[prompt:first] == [" Do you want to proceed?"]:
        description = bordered(header)
        if description is None and len(header) != 1:
            return
        if description is not None and not all(description):
            return
        if len(body) == 1 and body[0].startswith(" "):
            command = [body[0][1:]]
        else:
            # Claude can wrap before a space and carry it to the next
            # line. Only remove the border here. Preserve the original
            # shell whitespace in the private request and public JSON.
            command = bordered(body)
        if command and any(command) and not command[0].startswith("(value cannot be shown in full"):
            # Three gutter cells and one right margin in the measured box.
            return ("Bash", command, description, len(rows[top]) - 4)
        return
    # The filename has a gutter when it wraps. The question wraps without
    # one, either before the name or inside it. Require both copies in full.
    pieces = bordered(header) if len(header) > 1 else [header[0][1:]]
    if not pieces or not all(pieces):
        return
    name = "".join(pieces)
    prompts = {"Edit file": ("Edit", " Do you want to make this edit to"),
               "Overwrite file": ("Write", " Do you want to overwrite"),
               "Create file": ("Write", " Do you want to create")}
    if title not in prompts:
        return
    tool, prefix = prompts[title]
    question = rows[prompt:first]
    if len(question) == 1 and question[0] == prefix + " " + name + "?":
        return (tool, name)
    if len(question) == 2 and question[1].startswith(" "):
        joined = question[0] + (question[1] if question[0] == prefix else question[1][1:])
        if joined == prefix + " " + name + "?":
            return (tool, name)


def question(rows):
    if len(rows) < 9 or rows[-1] != "  ↑/↓ to navigate · enter to select · esc to cancel":
        return
    if rows[-2] or not rows[1].startswith("  Ask · ") or rows[2] or not rows[3].startswith("  "):
        return
    end = 4
    if rows[3].startswith("  │ "):
        while end < len(rows) and rows[end].startswith("  │ "):
            end += 1
        text = "".join(row[4:] for row in rows[3:end])
    else:
        text = rows[3][2:]
    opts = numbered(rows, end, len(rows)-2, "  ")
    if not 3 <= len(opts) <= 5 or opts[-1] != ["Type something else"]:
        return
    return ("AskUserQuestion", rows[1][8:], text, opts[:-1])


def running_or_idle(rows):
    """M6: an input prompt with either no footer or the running hint."""
    if rows and re.fullmatch(
        r"  (?:⏸ manual mode on · )?esc to interrupt(?: · ← for agents)?", rows[-1]
    ):
        rows = rows[:-1]
    return (len(rows) >= 3 and rows[-2].startswith(("❯\xa0", "❯ "))
            and rule(rows[-3], "─") and rule(rows[-1], "─"))


def visible(rows):
    # A missing header, a partially redrawn pane and copy mode give no
    # evidence. Accept only the final box, never an earlier prompt above it.
    # At 200 columns the transcript sidebar can open partway through
    # the turn. Its vertical divider follows every row of the active box.
    start = next((i for i in range(len(rows)-1, -1, -1)
                  if rule(rows[i].split("│", 1)[0], "─")), None)
    if start is None:
        return
    width = len(rows[start].split("│", 1)[0])
    if rows[start][width:]:
        if not all(row[width:width+1] == "│" for row in rows[start:]):
            return
        rows = [row[:width] for row in rows]
    rows = [row.rstrip(" ") for row in rows[start:]]
    if len(rows) < 2:
        return
    # The header can expose a sibling even if one hook has yet to finish.
    if re.search(r" +\d+ of \d+$", rows[1]):
        return ("multiple_requests",)
    if " · from the " in rows[1]:
        return ("subagent",)
    return question(rows) or permission(rows)


def matches(box, request):
    if box is None or request["tool_name"] != box[0] or request["harness"] != "claude":
        return False
    tool, value = box[:2]
    inp = request["tool_input"]
    if tool == "Bash":
        # An unbordered single row can be Claude's own default label.
        # A bordered description must be complete, even after a resize.
        description = box[2]
        if description is not None and " ".join(description) != inp.get("description"):
            return False
        return command_matches(inp["command"], value, box[3])
    if tool in ("Write", "Edit"):
        path = inp["file_path"]
        if path == value:
            return True
        cwd = request.get("_cwd")
        return bool(cwd and os.path.isabs(cwd) and os.path.isabs(path)
                    and os.path.relpath(path, cwd) == value)
    if request["kind"] != "question":
        return False
    q, = inp["questions"]
    if q["multiSelect"] is not False or compact(q["question"]) != compact(box[2]) or q["header"] != value:
        return False
    opts = [[o["label"]] + ([o["description"]] if o.get("description") else []) for o in q["options"]]
    return [compact("".join(o)) for o in opts] == [compact("".join(o)) for o in box[3]]


def read(directory, record):
    fp, harness, kind, _, digest = record.split()
    if not re.fullmatch("[a-f0-9]{12}", fp):
        raise ValueError
    with open(os.path.join(directory, "dialog." + fp), encoding="ascii") as f:
        data = json.load(f)
    if (data["fingerprint"], data["harness"], data["kind"], data["digest"]) != (fp, harness, kind, digest):
        raise ValueError
    if data["complete"]:
        canon = json.dumps([data["tool_name"], data["tool_input"]], sort_keys=True, separators=(",", ":"))
        if "%08x" % (zlib.crc32(canon.encode()) & 0xffffffff) != digest:
            raise ValueError
    return data


def refuse(reason, mode):
    if mode in ("json", "fingerprint"):
        print(reason)
    return 6


def ended(directory, scope, members):
    """Return just the tokens owned by the actor that definitely ended."""
    event = json.load(sys.stdin)
    if scope == "session":
        if event.get("agent_id"):
            return 6
        field, owner = "_session", event.get("session_id")
    elif scope == "agent":
        field, owner = "_actor", event.get("agent_id")
    else:
        return 6
    if not isinstance(owner, str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", owner):
        return 6
    owner = hashlib.sha256(owner.encode("ascii")).hexdigest()
    # A settings source may supply the same stop twice. Tokens are pane
    # private and random. The hook removes only these keys in one CAS.
    tokens = []
    for entry in members.split("|"):
        if not entry:
            continue
        public, _ = entry.rsplit(" ", 1)
        try:
            request = read(directory, public)
        except (OSError, ValueError, KeyError, TypeError):
            # One missing record should not strand a different, proven
            # member. Leave the unreadable one alone for a lifecycle clear.
            continue
        if request["harness"] == "claude" and request.get(field) == owner:
            tokens.append(request["fingerprint"])
    if tokens:
        print("|" + "|".join(tokens) + "|")
    return 0


def codex_command(rows, request):
    """M12. The hook supplies the bytes. Compare the TUI's wrapped fields."""
    if request["tool_name"] != "Bash" or request["kind"] != "permission":
        return False
    inp = request["tool_input"]
    command = inp.get("command")
    reason = inp.get("description") or ""
    if not isinstance(command, str) or not compact(command) or not isinstance(reason, str):
        return False
    # A model can quote the entire box in its output. Codex draws the
    # approval at the bottom, replacing the composer and status line.
    title = "  Would you like to run the following command?"
    if rows.count(title) != 1:
        return False
    box = rows[rows.index(title):]
    if (box[:4] != [title, "", "  Environment: local", ""]
            or box[-2:] != ["", "  Press enter to confirm or esc to cancel"]):
        return False
    # A word wrap and an explicit line break have the same rendering.
    # Only the comparison discards whitespace. The caller sees the exact
    # command from the one live request, including any interior blank lines.
    i = 4
    if reason:
        if not box[i].startswith("  Reason: "):
            return False
        i += 1
        while i < len(box) and box[i].startswith("  "):
            i += 1
        if i >= len(box) or box[i] or compact("".join(box[4:i])) != compact("Reason:" + reason):
            return False
        i += 1
    if i >= len(box) or not box[i].startswith("  $ "):
        return False
    # Read the numbered rows from the bottom. There are two empty rows
    # after the command, with any additional blank lines belonging to it.
    first = next((k for k in range(i + 1, len(box))
                  if box[k] in ("› 1. Yes, proceed (y)", "  1. Yes, proceed (y)")), None)
    if first is None or first < i + 3 or box[first-2:first] != ["", ""]:
        return False
    if any(row and not row.startswith("  ") for row in box[i+1:first-2]):
        return False
    if compact("".join(box[i:first-2])) != compact("$" + command):
        return False
    # The standing grant can wrap. It repeats a prefix, never proof of
    # the command. A clipped row or an extra choice is not this layout.
    choices = []
    marks = 0
    for row in box[first:-2]:
        if row.startswith(("  ", "› ")) and row[2:].startswith(str(len(choices) + 1) + ". "):
            marks += row.startswith("› ")
            choices.append(row[5:])
        elif choices and row.startswith("     "):
            choices[-1] += row[5:]
        else:
            return False
    if marks != 1 or len(choices) not in (2, 3):
        return False
    if len(choices) == 3:
        standing = "Yes, and don't ask again for commands that start with `"
        if not re.fullmatch(re.escape(compact(standing)) + r".+`\(p\)", compact(choices[1])):
            return False
    return (choices[0] == "Yes, proceed (y)"
            and choices[-1] == "No, and tell Codex what to do differently (esc)")


def codex_composer(rows, x, y):
    """M12. Measure from the live insertion point, not quoted text."""
    if x != 2 or not 1 <= y < len(rows) or not rows[y].startswith("› ") or rows[y-1]:
        return False
    tail = rows[y+1:]
    # A status row and shortcut hint, just the hint, or neither. The
    # pane capture retains every physical row, even an empty final row.
    return (len(tail) <= 3 and all(not row or row.startswith("  ") for row in tail)
            and all("Press enter to confirm" not in row for row in rows[y:]))


def codex_running(rows, request):
    """A busy composer alone cannot prove which tool was approved."""
    command = request["tool_input"]["command"]
    receipt = "✔ You approved codex to run " + command + " this time"
    running = "• Running " + command
    return (rows.count(receipt) == 1 and rows.count(running) == 1
            and rows.index(receipt) < rows.index(running)
            and any(row.startswith("• Working (") and "esc to interrupt" in row
                    for row in rows[rows.index(running) + 1:]))


def main(directory, latest, records, mode="json"):
    if mode == "ended":
        return ended(directory, latest, records)
    if mode == "composer":
        x, y, _, height, cursor_on = map(int, os.environ["ROOST_ANSWER_POSITION"].split("/"))
        rows = sys.stdin.buffer.read().decode("utf-8").splitlines()
        return 0 if cursor_on and len(rows) == height and codex_composer(rows, x, y) else 6
    # The pane is not an address for an individual agent. A local key
    # can advance Claude's queue without any change to the hook records.
    if records and (records.count("|") != 1 or not records.endswith("|")):
        return refuse("multiple_requests", mode)
    if records:
        public, actor = records[:-1].rsplit(" ", 1)
        if public != latest or not re.fullmatch("[a-f0-9]{64}", actor):
            return 6
    request = read(directory, latest)
    # Before the explicit actor bit, only a main call received one of
    # these measured key maps. Older unknown kinds cannot prove ownership.
    if request.get("_subagent"):
        return refuse("subagent", mode)
    if request["harness"] == "codex":
        if not request["complete"]:
            return refuse("incomplete", mode)
        if request["kind"] != "permission":
            return refuse("unsupported_prompt", mode)
    if request["kind"] not in ("permission", "question") or not request["complete"]:
        return 6
    rows = sys.stdin.buffer.read().decode("utf-8").rstrip().split("\n")
    if request["harness"] == "codex":
        session = os.environ.get("ROOST_DIALOG_SESSION", "")
        if (not records or not request.get("_local") or not session
                or request.get("_session") != hashlib.sha256(session.encode()).hexdigest()):
            return refuse("unknown_pane", mode)
        if mode == "closed":
            # The caller separately establishes the composer and requires
            # the same outstanding request. A partial repaint proves nothing.
            return 0 if codex_running(rows, request) else 6
        if not codex_command(rows, request):
            return refuse("screen_mismatch", mode)
        return emit(request, mode)
    if mode == "closed":
        # The input line sits between two rules. A cropped choices list,
        # an empty pane and a redraw do not prove the key landed.
        # A clipped box can be drawn below a previous input line.
        # Only the measured running hint may follow the bottom rule.
        if running_or_idle(rows):
            return 0
    box = visible(rows)
    if not box:
        # M1/M2 predate this reader. Only answer knows their key maps.
        # Old marker words in the transcript must never rescue a cropped
        # current prompt or a sibling whose title lacks a full top rule.
        if mode == "fingerprint" and rows:
            footer = rows[-1].strip()
            if (footer in ("Esc to cancel · Tab to amend",
                           "Enter to select · ↑/↓ to navigate · Esc to cancel")
                    and not any(" · from the " in row or re.search(r"\b\d+ of \d+\b", row)
                                for row in rows)):
                print("legacy")
                return 0
        return 6
    if box[0] in ("subagent", "multiple_requests"):
        return refuse(box[0], mode)
    same = matches(box, request)
    if mode == "closed":
        return 6 if same else 0
    if not same:
        return 6
    return emit(request, mode)


def emit(request, mode):
    request.pop("_local", None)
    request.pop("_cwd", None)
    request.pop("_subagent", None)
    request.pop("_session", None)
    request.pop("_actor", None)
    print(request["fingerprint"] if mode == "fingerprint" else json.dumps(request, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(*sys.argv[1:]))
    except (OSError, ValueError, KeyError, TypeError, IndexError, AttributeError, RecursionError):
        sys.exit(6)
