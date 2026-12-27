#!/usr/bin/env python3
"""Measured renderer boundaries distinguish drafts from transcript rules."""
import importlib.util
import json
import sys
from pathlib import Path
from subprocess import CompletedProcess
from unittest.mock import patch
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("reader", Path(__file__).resolve().parents[1] / "scripts/roost-input.py")
reader = importlib.util.module_from_spec(spec)
spec.loader.exec_module(reader)
rule = "─" * 70
cases = [
    ("claude", [rule, "❯ ", rule], 2, 1, "empty"),
    ("claude", [rule, "❯ human", rule], 2, 1, "occupied"),
    ("claude", [rule, "❯ human", "", rule], 0, 2, "occupied"),
    ("claude", [rule, "❯ ", "  human", rule], 2, 1, "occupied"),
    ("claude", ["❯ old", "response", ""], 0, 2, "unknown"),
    ("claude", ["❯ ", rule], 2, 0, "unknown"),
    ("pi", [rule, "", rule], 0, 1, "empty"),
    ("pi", [rule, "human", "", rule], 0, 2, "occupied"),
    ("pi", ["─ ↑ 3 lines ─", "", rule], 0, 1, "unknown"),
    ("shell", ["$ human"], 2, 0, "unknown"),
    ("mystery", [rule, "❯ human", rule], 2, 1, "unknown"),
]
for h in ("claude", "pi"):
    prefix = "❯ " if h == "claude" else ""
    for size in (10, 70):
        cases.append((h, [rule, prefix, "─" * size, "human", rule], len(prefix), 1, "occupied"))
        cases.append((h, [rule, prefix + "human", "─" * size, "", rule], len(prefix), 3, "occupied"))
failed = 0
for h, rows, x, y, want in cases:
    raw = list(rows)
    for i in (0, len(raw) - 1):
        if raw[i] == rule:
            raw[i] = ("\x1b[2m" if h == "pi" else "\x1b[38;5;244m") + rule + "\x1b[0m"
    got = reader.classify(h, rows, x, y, reader.renderer_borders(h, raw, 70))
    print("  %s: %s parser case %s (got %s)" % ("PASS" if got == want else "FAIL", h, want, got))
    failed += got != want

# Claude Code 2.1.330 row reported in #258, with its escape codes intact.
claude_hint = 'Try "create a util logging.py that…"'
claude_border = "\x1b[38;5;244m" + rule + "\x1b[0m"
for label, body, x, want in [
    ("dim hint", "❯ \x1b[2m" + claude_hint + "\x1b[0m", 2, "empty"),
    ("hint words typed as a draft", "❯ " + claude_hint, 2, "occupied"),
    ("dim hint with cursor past the marker", "❯ \x1b[2m" + claude_hint + "\x1b[0m", 3, "unknown"),
    ("draft after dim reset", "❯\u00a0\x1b[2mghost\x1b[22m draft", 2, "occupied"),
    ("dim carries onto a continuation row", "❯ \x1b[2m" + "x" * 68 + "\nmore\x1b[0m", 2, "empty"),
]:
    output = f"%0|0|0|{x}|1|claude|claude||1|70|24|idle\n{claude_border}\n{body}\n{claude_border}\n".encode()
    with patch.object(reader.subprocess, "run", return_value=CompletedProcess([], 0, output)):
        got = reader.snapshot(["tmux", "-S", "unused"], "%0")
    print("  %s: claude snapshot %s (got %s)" % ("PASS" if got == want else "FAIL", label, got))
    failed += got != want

queue = "Press up to edit queued messages"
for label, color, body, want in [
    ("queued suggestion", 244, "\x1b[7m\x1b[39mP\x1b[0;2m" + queue[1:], "empty"),
    ("light queue", 245, "\x1b[7m\x1b[39mP\x1b[0m\x1b[38;5;240m" + queue[1:], "empty"),
    ("light human queue at Home", 245, "\x1b[7mP\x1b[0m" + queue[1:], "occupied"),
    ("typed queue words at Home", 244, "\x1b[7mP\x1b[0m" + queue[1:], "occupied"),
    ("ANSI white empty", 37, "", "empty"),
    ("ANSI white draft", 37, "human", "occupied"),
    ("light empty", 245, "", "empty"),
    ("light draft at Home", 245, "human", "occupied"),
    ("unmeasured border", 246, "", "unknown"),
]:
    fg = "37" if color == 37 else f"38;5;{color}"
    border = f"\x1b[{fg}m" + rule + "\x1b[0m"
    output = f"%0|0|0|2|1|claude|claude||1|70|24|working\n{border}\n❯\u00a0{body}\n{border}\n".encode()
    with patch.object(reader.subprocess, "run", return_value=CompletedProcess([], 0, output)):
        got = reader.snapshot(["tmux", "-S", "unused"], "%0")
    print("  %s: claude %s (got %s)" % ("PASS" if got == want else "FAIL", label, got))
    failed += got != want

# The captured 0.167.2 row includes a background before and after the hint.
# Exercise capture decoding and normalization as well as classification.
ghost = json.loads((Path(__file__).parent / "fixtures/codex-ghost.json").read_text())
hint = "Ask Codex to do anything"
pass_through = ("unknown", "empty")
occupied = ("occupied",)
for label, row, x, y, width, tail, want in [
    ("confirmed dim placeholder", ghost, 2, 0, 80, "\n\n? for shortcuts", ("empty",)),
    ("draft on second line", "› first", 8, 1, 80, "\n  second", ("unknown",)),
    ("footer after draft at Home", "› human", 2, 0, 80, "\n  additional", occupied),
    ("full-width dim hint", "› \x1b[2m" + hint, 2, 0, 90, "\n\n? for shortcuts", pass_through),
    ("24-column dim hint", "› \x1b[2m" + hint[:22], 2, 0, 24, "\n" + hint[22:], pass_through),
    ("10-column dim hint", "› \x1b[2m" + hint[:8], 2, 0, 10, "\n" + hint[8:18], pass_through),
    ("captured RGB background", ghost, 2, 0, 80, "\n\n? for shortcuts", pass_through),
    ("dim hint missing its footer", ghost, 2, 0, 80, "", pass_through),
    ("different dim wording with cursor after text", "› \x1b[2mContinue?", 11, 0, 80, "", pass_through),
    ("dim survives foreground and indexed background changes",
     "› \x1b[2;38;2;10;22;30mLook\x1b[48;5;0m here", 2, 0, 80, "", pass_through),
    ("dim survives indexed foreground and RGB background changes",
     "› \x1b[2;38;5;22mLook\x1b[48;2;0;22;2m here", 2, 0, 80, "", pass_through),
    ("non-dim hint words at Home", "› " + hint, 2, 0, 80, "", occupied),
    ("non-dim hint words after foreground changes",
     "› \x1b[90mAsk Codex\x1b[39m to do anything", 2, 0, 80, "", occupied),
    ("non-dim hint words after RGB foreground and background",
     "› \x1b[38;2;10;20;2;48;2;65;69;76m" + hint, 2, 0, 80, "", occupied),
    ("non-dim hint words after indexed foreground and background",
     "› \x1b[38;5;2;48;5;2m" + hint, 2, 0, 80, "", occupied),
    ("SGR0 resets dim before typed text", "› \x1b[2mghost\x1b[0m draft", 2, 0, 80, "", occupied),
    ("SGR22 resets dim before typed text", "› \x1b[2mghost\x1b[22m draft", 2, 0, 80, "", occupied),
    ("empty SGR resets dim before typed text", "› \x1b[2mghost\x1b[m draft", 2, 0, 80, "", occupied),
    ("typed text before dim text", "› draft\x1b[2m ghost", 2, 0, 80, "", occupied),
    ("only non-dim spaces after marker", "\x1b[1m› \x1b[2mghost\x1b[22m  ", 2, 0, 80, "", pass_through),
    ("dim continues from a full-width row", "\x1b[2m0123456789\n› hint", 2, 1, 10, "", pass_through),
    ("dim carried from a full-width row resets after the marker",
     "\x1b[2m0123456789\n› \x1b[0mdraft", 2, 1, 10, "", occupied),
    ("marker-only row", "›", 1, 0, 2, "", pass_through),
    ("cursor below marker row", "› human", 0, 1, 80, "\ncontinuation", pass_through),
    ("cursor outside capture", "› human", 0, 5, 80, "", pass_through),
    ("text without a prompt marker", "some human text", 2, 0, 80, "", pass_through),
    ("incomplete extended colour", "› \x1b[48;2;7mpossible draft", 2, 0, 80, "", pass_through),
    ("invalid UTF-8 on the cursor row", "› \udcff", 2, 0, 80, "", pass_through),
]:
    output = (f"%0|0|0|{x}|{y}|codex|codex||1|{width}|24|idle\n{row}{tail}\n").encode(errors="surrogateescape")
    with patch.object(reader.subprocess, "run", return_value=CompletedProcess([], 0, output)):
        got = reader.snapshot(["tmux", "-S", "unused"], "%0")
    print("  %s: codex snapshot %s (got %s)" % ("PASS" if got in want else "FAIL", label, got))
    failed += got not in want


# Codex 0.171.0, capture-pane -pe on tmux 3.6. The hyperlink URI is
# metadata. The label inside it can be a human draft, including at Home.
url = "https://example.org/" + "x" * 179
for name, stop in (("BEL", "\x07"), ("ST", "\x1b\\")):
    link = "\x1b]8;id=42;" + url + stop
    close = "\x1b]8;;" + stop
    for label, text, draft, cursor, expected in [
        ("short", "› " + link + "abc" + close, "abc", "5|0", "matched"),
        ("two rows", "› " + link + url[:78] + close + "\n  " + link + url[78:100] + close,
         url[:100], "24|1", "matched"),
        ("wrapped", "› " + link + url[:78] + "\n  " + url[78:156] + "\n  " + url[156:] + close,
         url, "45|2", "matched"),
        ("label differs", "› " + link + "abc" + close, url, "5|0", "unknown"),
        ("occupied at Home", "› " + link + "abc" + close, None, "2|0", "occupied"),
        ("link above empty composer", link + "read me" + close + "\n› \x1b[2mHint", None, "2|1", "empty"),
        ("unsupported OSC", "› \x1b]2;title" + stop + "abc", None, "2|0", "unknown"),
    ]:
        output = f"%0|0|0|{cursor}|codex|codex||1|80|24|idle\n{text}\n\n".encode()
        with patch.object(reader.subprocess, "run", return_value=CompletedProcess([], 0, output)):
            got = reader.snapshot(["tmux", "-S", "unused"], "%0", pasted=draft)
        if expected == "matched":
            expected += " " + cursor.replace("|", "/") + "/80/24"
        print("  %s: codex %s %s (got %s)" % ("PASS" if got == expected else "FAIL", name, label, got))
        failed += got != expected


# Pre-Enter evidence is tied to the live cursor, even when the pane keeps
# showing our reply behind a question. Both examples are from the loopback
# run. A matching choice label, footer or transcript is not editor evidence.
def proof(label, harness, rows, x, y, draft, want):
    global failed
    got = reader.own_draft(harness, rows, x, y, 70, draft)
    print("  %s: %s (got %s)" % ("PASS" if got == want else "FAIL", label, got))
    failed += got != want


words = "Go over the current settings and explain the fallback"
proof("complete short draft", "codex", ["› Blue", ""], 6, 0, "Blue", True)
proof("Claude text past the cursor", "claude", [claude_border, "❯ Blue", claude_border], 2, 1, "Blue", False)
proof("Codex marker and size", "codex", ["› [Pasted Content 1800 chars]", ""], 29, 0, "x" * 1800, True)
proof("Claude folded line count", "claude", [claude_border, "❯ [Pasted text #7 +3 lines]", claude_border],
      27, 1, "one\ntwo\nthree\n", True)
proof("same words off cursor", "codex", ["› Blue", ""], 2, 0, "Blue", False)
proof("same tail inside another draft", "codex", ["› other Blue", ""], 12, 0, "Blue", False)
proof("question with working badge", "codex", ["› " + words, "", "  › 1. Blue", "    2. Red", "",
      "  tab to add notes | enter to submit answer", ""], 40, 5, words, False)
proof("choice named like our text", "codex", ["  › 1. Blue", ""], 11, 0, "1. Blue", False)
proof("question above Claude composer", "claude",
      ["  Send or clear your message to answer · ctrl+s to stash", claude_border, "❯ Blue", claude_border],
      6, 2, "Blue", False)
proof("cursor after a blank continuation", "codex", ["› one", "  two", "", "", ""], 2, 2, "one\ntwo\n", True)
proof("short unmatched suffix", "codex", ["  Blue", ""], 6, 0, words + " Blue", False)
proof("no known composer", "codex", ["status " + words, ""], 9, 0, words, False)
proof("wrong folded count", "codex", ["› [Pasted Content 1899 chars]", ""], 29, 0, "x" * 1800, False)
pi_rule = "\x1b[2m" + rule + "\x1b[0m"
proof("Pi paste line count", "pi", [pi_rule, "[paste #1 +16 lines]", pi_rule],
      len("[paste #1 +16 lines]"), 1, "alpha\n" * 15, True)
proof("Pi paste character count", "pi", [pi_rule, "[paste #2 1400 chars]", pi_rule],
      len("[paste #2 1400 chars]"), 1, "a" * 1400, True)
proof("Pi unrelated chip", "pi", [pi_rule, "[paste #2 1500 chars]", pi_rule],
      len("[paste #2 1500 chars]"), 1, "a" * 1400, False)
proof("different folded lines", "claude", [claude_border, "❯ [Pasted text #7 +33 lines]", claude_border],
      28, 1, "one\ntwo\nthree\n", False)


raise SystemExit(bool(failed))
