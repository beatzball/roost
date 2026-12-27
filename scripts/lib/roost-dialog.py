"""Identify the one kept request consistent with the visible Claude box (M10).

Only the terminal capture travels on stdin. The pane options and arguments
contain identifiers, never a tool input. Do not print diagnostics: even a
decoder's exception can reproduce a line of the request.
"""
import json
import os
import re
import sys
import zlib


def rule(row, glyph):
    return len(row) >= 20 and row == glyph * len(row)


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


def permission(rows):
    if len(rows) < 10 or not re.fullmatch(
        r" tab to amend · (?:ctrl\+x ctrl\+k twice to stop background agents · )?esc to cancel", rows[-1]
    ) or rows[-2]:
        return
    # Start at the end. A command quoted in the transcript (and the pending
    # tool list) is outside these rules. Never search the whole pane for it.
    prompt = next((i for i in range(len(rows)-3, 1, -1)
                   if rows[i].startswith(" Do you want to ")), None)
    if prompt is None or rows[prompt-1] or not rule(rows[prompt-2], "╌"):
        return
    choices = numbered(rows, prompt+1, len(rows)-2, " ")
    if not 2 <= len(choices) <= 4 or choices[0] != ["Yes"] or choices[-1] != ["No"]:
        return
    if any(not opt[0].startswith("Yes, ") for opt in choices[1:-1]):
        return
    head = re.fullmatch(r" (Bash command|Edit file|Create file)( · from the .+ agent)?(?: +\d+ of \d+)?", rows[1])
    if not head or rows[3] or not rule(rows[4], "╌"):
        return
    title, question = head[1], rows[prompt]
    body = rows[5:prompt-2]
    if not body:
        return
    if title == "Bash command" and question == " Do you want to proceed?":
        if len(body) == 1 and body[0].startswith(" "):
            command = body[0][1:]
        elif body[0].startswith(" │ ") and all(row.startswith(" │ ") for row in body):
            # Claude wraps before the space and carries that space to the
            # next line. Only remove the border. Shell whitespace is data.
            command = "".join(row[3:] for row in body)
        else:
            return
        if command and not command.startswith("(value cannot be shown in full"):
            return ("Bash", command)
    if not rows[2].startswith(" "):
        return
    name = rows[2][1:]
    if title == "Edit file" and question == " Do you want to make this edit to " + name + "?":
        return ("Edit", name)
    if title == "Create file" and question == " Do you want to create " + name + "?":
        return ("Write", name)


def question(rows):
    if len(rows) < 9 or rows[-1] != "  ↑/↓ to navigate · enter to select · esc to cancel":
        return
    if rows[-2] or not rows[1].startswith("  Ask · ") or rows[2] or not rows[3].startswith("  "):
        return
    opts = numbered(rows, 4, len(rows)-2, "  ")
    if not 3 <= len(opts) <= 5 or opts[-1] != ["Type something else"]:
        return
    return ("AskUserQuestion", rows[1][8:], rows[3][2:], opts[:-1])


def visible():
    rows = sys.stdin.buffer.read().decode("utf-8").rstrip().split("\n")
    # A missing header, a partially redrawn pane and copy mode give no
    # evidence. Accept only the final box, never an earlier prompt above it.
    # At 200 columns the transcript sidebar can open partway through
    # the turn. Its vertical divider follows every row of the active box.
    start = max(i for i, row in enumerate(rows) if rule(row.split("│", 1)[0], "─"))
    width = len(rows[start].split("│", 1)[0])
    if rows[start][width:]:
        if not all(row[width:width+1] == "│" for row in rows[start:]):
            return
        rows = [row[:width] for row in rows]
    rows = [row.rstrip(" ") for row in rows[start:]]
    return question(rows) or permission(rows)


def matches(box, request):
    if box is None or request["tool_name"] != box[0] or request["harness"] != "claude":
        return False
    tool, value = box[:2]
    inp = request["tool_input"]
    if tool == "Bash":
        return inp.get("command") == value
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
    if q["multiSelect"] is not False or q["question"] != box[2] or q["header"] != value:
        return False
    opts = [[o["label"]] + ([o["description"]] if o.get("description") else []) for o in q["options"]]
    return opts == box[3]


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


def main(directory, latest, records, mode="json"):
    box = visible()
    if not box:
        return 6
    candidates = []
    for entry in records.split("|"):
        if not entry:
            continue
        public, actor = entry.rsplit(" ", 1)
        if not re.fullmatch("[0-9a-f]{64}", actor):
            return 6
        candidates.append(public)
    if not records:
        candidates.append(latest)
    if latest not in candidates:
        return 6
    winner = None
    for record in candidates:
        request = read(directory, record)
        if matches(box, request):
            if winner is not None:
                return 6
            winner = request
    if not winner or not winner["complete"]:
        return 6
    winner.pop("_cwd", None)
    print(winner["fingerprint"] if mode == "fingerprint" else json.dumps(winner, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(*sys.argv[1:]))
    except (OSError, ValueError, KeyError, TypeError, IndexError, AttributeError, RecursionError):
        sys.exit(6)
