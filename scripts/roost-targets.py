#!/usr/bin/env python3
"""roost-targets.py COLS ROWS CELL_W CELL_H: the --neru half of `roost targets`.

Reads the list `neru query hints --json` prints on stdin, and roost's targets,
in cells, in $ROOST_TARGETS. Puts them in place of the terminal's text area and
prints the list. Whatever goes wrong, the list is printed as it came, with the
reason on stderr: this sits in a pipe behind a hotkey, and the rest of the
letters must still appear.
"""
import json
import os
import sys


def note(why):
    print(f"roost targets: nothing added: {why}", file=sys.stderr)


def place(area, cols, rows, cell_w, cell_h):
    """Where a cell is on screen: (x of column 0, y of row 0, width, height).

    The terminal gives its cell in pixels and neru its area in points, so one
    has to be found from the other: the scale is the smallest whole number that
    makes the grid fit. What is left over is the padding, taken as even on both
    sides. A terminal puts the part of a cell that does not fit on the right and
    at the bottom, so the true place is off by less than half a cell, and the
    middle of a target is still inside it.
    """
    if cell_w <= 0 or cell_h <= 0:
        return None
    scale = 1
    while cols * cell_w > (area["width"] + 1) * scale or rows * cell_h > (area["height"] + 1) * scale:
        scale += 1
        if scale > 4:
            return None
    w, h = cell_w / scale, cell_h / scale
    return (
        area["x"] + (area["width"] - cols * w) / 2,
        area["y"] + (area["height"] - rows * h) / 2,
        w,
        h,
    )


def merge(doc, lines, cols, rows, cell_w, cell_h):
    hints = doc["hints"]
    areas = [h for h in hints if h.get("role") == "ax:AXTextArea"]
    focused = [h for h in areas if h.get("focused")]
    # A terminal with splits of its own has an area for each, and the client
    # that has focus is in the one that has focus.
    if len(focused) == 1:
        area = focused[0]
    elif len(areas) == 1:
        area = areas[0]
    else:
        return note(f"{len(areas)} text areas in the window, and none has focus")
    at = place(area, cols, rows, cell_w, cell_h)
    if at is None:
        return note("the terminal does not say how big a cell is, or it is not the window in front")
    x0, y0, w, h = at
    added = []
    for line in lines:
        col, row, wide, high, kind, ident, title = line.split("\t", 6)
        added.append({
            "role": "button",
            "title": f"{kind} {title}",
            "identifier": ident,
            "x": round(x0 + int(col) * w),
            "y": round(y0 + int(row) * h),
            "width": max(1, round(int(wide) * w)),
            "height": max(1, round(int(high) * h)),
        })
    if added:
        doc["hints"] = [x for x in hints if x is not area] + added
    return None


def main():
    raw = sys.stdin.buffer.read()
    lines = [x for x in os.environ.get("ROOST_TARGETS", "").split("\n") if x]
    try:
        doc = json.loads(raw)
        merge(doc, lines, *(int(a) for a in sys.argv[1:5]))
        out = json.dumps(doc, ensure_ascii=False).encode() + b"\n"
    except (ValueError, KeyError, TypeError, AttributeError) as err:
        note(f"this is not neru's list ({type(err).__name__})")
        out = raw
    sys.stdout.buffer.write(out)


main()
