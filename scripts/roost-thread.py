#!/usr/bin/env python3
"""roost-thread.py ROOT [options]: the reader behind `roost thread` (#451).

Joins the prompts that `roost send` and `roost fanout` saved with the replies
that the Stop hook saved, into threads. A turn from before roost saved prompts
has only its sender, and scripts/roost_thread_old.py looks for its prompt in
the receiver's transcript (section 7). bin/roost runs it, after it has turned
each target into an end. docs/airig/specs/2027-01-01-thread-view-design.md is
the contract: section 6 for which reply belongs to which message, section 9
for the JSON. Section 8 has the form for a person, and section 10 the popup:
scripts/roost-threads asks for it with --rows, --preview and --last.

Python, and not bash like the writers in scripts/lib/roost-message.sh, because
the answer is in thousands of small files and bash forks too much to read them.
It only reads. A file that is damaged, half deleted or not a plain file is
passed by: one bad file must not hide every other message.
"""
import argparse
import codecs
import collections
import functools
import hashlib
import importlib.util
import json
import os
import re
import signal
import stat
import sys
import time
import unicodedata

BOOT = re.compile(r"[0-9]+-[0-9]+\Z")
# The alphabet of scripts/lib/roost-pane-id.sh, which has no i, l, o or u.
STABLE_ID = re.compile(r"p-[0-9a-hjkmnp-tv-z]{3}-[0-9a-hjkmnp-tv-z]{3}-[0-9a-hjkmnp-tv-z]\Z")
PANE_NUMBER = re.compile(r"%[0-9]+\Z")
NAME = re.compile(r"[a-z]{3,10}(-[a-z]{3,10}){1,2}\Z")
WORD = re.compile(r"[a-z_]+\Z")
# What text from another pane may not bring to a terminal: C0 but newline and
# tab, DEL, C1, and the characters that turn the writing direction around.
UNSAFE = re.compile("[\x00-\x08\x0b-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]")
# A header is short, so the list never reads a long prompt to learn who sent
# it. This many bytes hold every header that roost writes.
HEAD = 4096

# The prompt went in while a turn was running or a dialog was open.
QUEUED = ("working", "blocked")

# One end of a thread: kind "id" (a stable pane ID), "label" (`human`, or
# whatever --from said), or "pane" for a pane whose record is from before stable
# IDs, where the value is the ID of that record. The kind is part of it, because
# a label can be spelled like anything.
End = collections.namedtuple("End", "kind value")


def read(path, size=-1):
    """(bytes, seconds of the last change) of a plain file, or None.

    O_NONBLOCK because opening a FIFO would wait for ever, and O_NOFOLLOW
    because roost writes no links here. Without a file object around it: the
    list does this tens of thousands of times, and one costs as much again.
    """
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
    except OSError:
        return None
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode):
            return None
        left = info.st_size if size < 0 else min(size, info.st_size)
        data = b""
        while left > 0:
            part = os.read(fd, left)
            if not part:
                break
            data += part
            left -= len(part)
        return data, int(info.st_mtime)
    except OSError:
        return None
    finally:
        os.close(fd)


def saved_at(path):
    """When a plain file was last written, to a part of a second, or None."""
    try:
        info = os.lstat(path)
    except OSError:
        return None
    return info.st_mtime if stat.S_ISREG(info.st_mode) else None


def first_line(path):
    got = read(path, HEAD)
    return got[0].split(b"\n")[0].decode("utf-8", "replace") if got else ""


def listing(path):
    try:
        return os.listdir(path)
    except OSError:
        return []


def number(text):
    """A number as roost's own files hold it, else None.

    At most 11 digits: a time past the year 5138 is damage, and the calendar
    functions refuse it.
    """
    return int(text) if text.isascii() and text.isdigit() and len(text) <= 11 else None


def slot(name):
    """The number of a message or turn file, else None.

    Only the spelling roost writes. `7` beside `000007` would be two files
    with one number, and then an ID would name two things.
    """
    n = number(name)
    return n if n is not None and name == "%06d" % n else None


class Message:
    """One file of messages/. Only its header is in memory."""

    source = "saved"

    def __init__(self, record, n, fields, offset):
        self.record = record
        self.n = n
        self.offset = offset
        self.at = number(fields["at"])
        self.sender = fields["from"]
        self.to = fields["to"]
        self.sessions = (fields.get("from_session"), fields["to_session"])
        self.queued = fields["state"] in QUEUED
        self.after_turn = number(fields["after_turn"])
        self.size = number(fields["bytes"])
        self.truncated = "truncated" in fields
        self.kept = "kept" not in fields
        self.expired = "expired" in fields
        self.had_turn = False
        self.ends = ()

    @property
    def id(self):
        return "%s/m%d" % (self.record.id, self.n)

    def text(self):
        """The prompt as it was sent, or None when roost did not keep it."""
        got = read(self.path) if self.kept else None
        if got is None:
            return None
        body = got[0][self.offset:]
        if self.truncated:
            # The writer cuts at a byte, which can be inside a character. A
            # decoder that still waits for more drops the unfinished one.
            return codecs.getincrementaldecoder("utf-8")("replace").decode(body)
        return body.decode("utf-8", "replace")

    @property
    def path(self):
        return "%s/messages/%06d" % (self.record.path, self.n)


class OldPrompt(Message):
    """The prompt of a turn from before roost kept prompts (spec, section 7).

    All that roost saved of it is who sent it and when. look_up() can find the
    text, and until then it is not known. That is how the list stays away from
    the transcripts: it never asks for the text.
    """

    source = "transcript"

    def __init__(self, record, turn, sender, at, replied):
        self.record = record
        self.turn = turn
        self.sender = sender
        self.at = at
        self.replied = replied
        # put_in_order says why.
        self.after_turn = turn - 1
        self.n = 0
        # Roost saved no session, and it filed a sender only for a prompt that
        # started a turn.
        self.sessions = (None, None)
        self.queued = self.truncated = False
        self.size = self.found = None

    @property
    def id(self):
        return "%s/p%d" % (self.record.id, self.turn)

    def text(self):
        return self.found


def read_message(record, n, now, minutes):
    """The Message in one file, or None for damage and for a newer format."""
    path = "%s/messages/%06d" % (record.path, n)
    got = read(path, HEAD)
    if got is None:
        return None
    data, changed = got
    if b"\n\n" not in data and len(data) == HEAD:
        got = read(path, HEAD * 16)
        data = got[0] if got else b""
    # The first blank line ends the header. A prompt can hold any line that a
    # header can, so nothing after it is ever read as one.
    header, blank, _ = data.partition(b"\n\n")
    if not blank:
        return None
    fields = {}
    for line in header.decode("utf-8", "replace").split("\n"):
        key, _, value = line.partition(" ")
        fields.setdefault(key, value)
    if fields.get("schema") != "1" or not fields.get("from") or not STABLE_ID.match(fields.get("to", "")):
        return None
    if "state" not in fields or "to_session" not in fields:
        return None
    if None in [number(fields.get(key, "")) for key in ("at", "after_turn", "bytes")]:
        return None
    message = Message(record, n, fields, len(header) + 2)
    # The cleanup runs once an hour and goes by the file's time. The header's
    # time counts as well: a copied state directory has new files.
    if now - min(changed, message.at) > minutes * 60:
        message.expired = True
    return message


class Record:
    """One pane directory, <root>/<boot>/<pane number>."""

    def __init__(self, path, boot, pane):
        self.path = path
        self.id = "%s/%s" % (boot, pane)
        self.boot = boot
        self.messages = []
        self.replies = frozenset()
        # {turn: when its reply was saved}, for the turns from before roost
        # kept prompts.
        self.old = {}

    def load(self, now, minutes, since):
        names = frozenset(listing(self.path + "/messages"))
        slots = sorted(n for n in map(slot, names) if n is not None)
        # Most panes never got a message. They cost a listing or two each.
        if not slots and since is None:
            return
        replies = frozenset(listing(self.path + "/replies"))
        sent = [name for name in replies if name.endswith(".sent_by")] if since is not None else []
        if not (slots or sent) or first_line(self.path + "/schema") != "1":
            return
        self.replies = replies
        for n in slots:
            message = read_message(self, n, now, minutes)
            if message:
                message.had_turn = "%06d.turn" % n in names
                self.messages.append(message)
        # {message number: turn}, from the side files that `send` wrote.
        self.exact = {}
        for name in sorted(self.replies):
            base, _, field = name.partition(".")
            if field == "message" and slot(base) is not None:
                n = number(first_line("%s/replies/%s" % (self.path, name)))
                self.exact.setdefault(n, slot(base))
        # A turn with a sender and no message is from before roost kept
        # prompts. Since then that means a message that could not be written,
        # perhaps when the person had turned saving off, so the time decides.
        for name in sent:
            base = name.partition(".")[0]
            if slot(base) is None or base not in replies or base + ".message" in replies:
                continue
            at = saved_at("%s/replies/%s" % (self.path, base))
            if at is not None and at < since:
                self.old[slot(base)] = at

    def has(self, turn, field=""):
        return "%06d%s" % (turn, field) in self.replies

    def side(self, turn, field):
        return first_line("%s/replies/%06d.%s" % (self.path, turn, field))


# --- which reply belongs to which message (spec, section 6) -------------------
#
# A wrong reply is worse than none: it shows one pane's answer under another
# pane's prompt. So every rule below says no when it cannot tell.

def ended_without_reply(message):
    """`send` named this message's turn, and no side file links it to one.

    The turn failed or said nothing, so its number went to the turn after it.
    """
    return message.had_turn


def shares_its_baseline(message):
    """Another prompt went in before the same turn, and could own the reply.

    A queued one from the same sender does not count: it came after this one,
    from somebody who reads the reply anyway. A message whose text expired or
    was never kept counts like any other.
    """
    return any(other is not message and other.after_turn == message.after_turn
               and not (other.queued and other.sender == message.sender)
               for other in message.record.messages)


def belongs_to_another(message, turn):
    """The turn says itself that a different prompt started it."""
    record = message.record
    # A reply from before roost kept any message cannot answer one.
    if record.has(turn, ".message") or turn in record.old:
        return True
    return record.has(turn, ".sent_by") and record.side(turn, "sent_by") != message.sender


def find_turn(message):
    """(turn, link) of the one reply to show, or (None, "none")."""
    record = message.record
    turn = record.exact.get(message.n)
    if turn is not None:
        return turn, "exact"
    turn = message.after_turn + 1
    # A harness gives a queued prompt to the running turn or to the one after
    # it, and roost cannot see which (#452).
    if (message.queued or ended_without_reply(message) or shares_its_baseline(message)
            or not record.has(turn) or belongs_to_another(message, turn)):
        return None, "none"
    return turn, "next"


class Reply:
    def __init__(self, message, turn, link, at):
        self.message = message
        self.turn = turn
        self.link = link
        self.at = at

    @property
    def id(self):
        return "%s/t%d" % (self.message.record.id, self.turn)

    def text(self):
        got = read("%s/replies/%06d" % (self.message.record.path, self.turn))
        return got[0].decode("utf-8", "replace") if got else ""

    def outcome(self):
        """`interrupted`, `died`, or None for a turn that ended by itself."""
        word = ""
        if self.message.record.has(self.turn, ".outcome"):
            word = self.message.record.side(self.turn, "outcome")
        return word if WORD.match(word) else None


def find_reply(message):
    turn, link = find_turn(message)
    if turn is None:
        return None
    at = saved_at("%s/replies/%06d" % (message.record.path, turn))
    # None: the turn is still running, or its file was pruned.
    return None if at is None else Reply(message, turn, link, int(at))


def old_prompts(record):
    """The turns of a record from before roost kept prompts, with their replies.

    The link is exact: `send` filed the sender under the number of the turn
    that its prompt started.
    """
    found = []
    for turn, replied in record.old.items():
        got = read("%s/replies/%06d.sent_by" % (record.path, turn), HEAD)
        sender = got[0].split(b"\n")[0].decode("utf-8", "replace") if got else ""
        if sender:
            prompt = OldPrompt(record, turn, sender, got[1], replied)
            prompt.reply = Reply(prompt, turn, "exact", int(replied))
            found.append(prompt)
    return found


class Store:
    """Every message under a root, each with its ends and its reply."""

    def __init__(self, root, names, now, minutes):
        self.root = root
        self.names = names
        self.nicks = {}
        self.ids = {}
        self.records = {}
        # When this root first saw a roost that keeps prompts. Without it no
        # turn can be told to be from before.
        since = number(first_line(root + "/messages-since"))
        for boot in listing(root):
            if not BOOT.match(boot):
                continue
            for pane in listing(os.path.join(root, boot)):
                if pane.isascii() and pane.isdigit():
                    record = Record("%s/%s/%s" % (root, boot, pane), boot, pane)
                    record.load(now, minutes, since)
                    self.records[record.id] = record
        self.messages = []
        for record in self.records.values():
            shown = [m for m in record.messages if not m.expired]
            for message in shown:
                message.ends = (self.sender(message.sender, record), End("id", message.to))
                message.reply = find_reply(message)
            old = old_prompts(record)
            for prompt in old:
                prompt.ends = (self.sender(prompt.sender, record), self.end(record))
            shown += old
            self.messages += shown
            put_in_order(shown)
        self.messages.sort(key=lambda m: m.key)

    def pane_id(self, record):
        """The stable ID of a record. Its agent's hook may not have run.

        Then the messages it received say who it is, as `roost forget` reads
        them too.
        """
        if record.id not in self.ids:
            known = first_line(record.path + "/roost_id")
            if not STABLE_ID.match(known):
                known = record.messages[-1].to if record.messages else None
            self.ids[record.id] = known
        return self.ids[record.id]

    def end(self, record):
        """A record as an end. Without an ID it is that one pane and no other:
        a label `%5` would join the panes 5 of every server there ever was."""
        known = self.pane_id(record)
        return End("id", known) if known else End("pane", record.id)

    def sender(self, claim, receiver):
        """The end that a `from` line or a `sent_by` file names."""
        if claim.startswith("pane:"):
            pane = claim[len("pane:"):]
            if STABLE_ID.match(pane):
                return End("id", pane)
            if PANE_NUMBER.match(pane):
                # tmux counts panes from %0 again on every server, so this
                # number means a pane of the receiver's own server only.
                n = number(pane[1:])
                record = None if n is None else self.records.get("%s/%d" % (receiver.boot, n))
                return self.end(record) if record else End("label", pane)
        return End("label", claim)

    def nick(self, end):
        """The name issued to a pane, or None for one from before names."""
        if end.kind != "id" or not self.names:
            return None
        if end.value not in self.nicks:
            name = first_line(os.path.join(self.names, "ids", end.value[2:4], end.value))
            self.nicks[end.value] = name if NAME.match(name) else None
        return self.nicks[end.value]


def put_in_order(messages):
    """Give every entry of ONE record directory its place, as `key`.

    Inside the directory the turn numbers say it all, and the clock is not
    asked. A message comes after the reply of every turn up to its after_turn,
    because `send` saw that turn finished before it pasted, and before the
    reply of every later turn. Turn numbers start again in the next directory,
    so between two of them there is only the time.

    The prompt of an old turn has the number of the turn it started, and no
    after_turn. `send` files the sender only when it sees that turn begin, and
    by then the turn before it has ended. So its after_turn is its turn less
    one: after the reply of the turn before it, and just before its own.

    The times can disagree with that sequence: `send` saves a message after it
    has seen the submit, and a fast agent can have answered by then. So an
    entry counts as no later than any entry behind it.

    Whole seconds leave ties between directories, and there messages come
    first. But that cannot be a rule for each pair: with a reply and then a
    message in both of two directories, it would send the order in a circle.
    So each entry gets a step inside its second, which goes up where a reply
    follows a message or a message a reply. Steps never go down along a
    directory, and one sort by (time, step) then keeps every sequence whole.
    """
    entries = [((m.after_turn, 1, m.at, m.n), m) for m in messages]
    entries += [((m.reply.turn, 0), m.reply) for m in messages if m.reply]
    entries.sort(key=lambda pair: pair[0])
    times = [entry.at for _, entry in entries]
    for i in range(len(times) - 2, -1, -1):
        times[i] = min(times[i], times[i + 1])
    step = 0
    for i, (_, entry) in enumerate(entries):
        is_reply = isinstance(entry, Reply)
        if i == 0 or times[i] != times[i - 1]:
            step = 0
        # Even steps are for messages, odd ones for replies.
        if step % 2 != is_reply:
            step += 1
        record = entry.message.record if is_reply else entry.record
        entry.key = (times[i], step, record.id, i)


def look_up(messages, now, minutes, refused):
    """Find the text of the old prompts among these messages.

    Each transcript is read once, for all its turns together. Several records
    can name the same one, because a restored pane goes on with it.
    """
    wanted = {}
    for message in messages:
        if not isinstance(message, OldPrompt) or now - message.replied > minutes * 60:
            continue
        record = message.record
        if record.id in refused or message.ends[1].value in refused:
            continue
        sent = saved_at("%s/replies/%06d.sent_by" % (record.path, message.turn))
        if sent is not None:
            wanted.setdefault(record, []).append((message, sent))
    files = {}
    for record, turns in wanted.items():
        path, harness = first_line(record.path + "/transcript"), first_line(record.path + "/harness")
        if path and harness:
            files.setdefault((path, harness), []).extend(turns)
    if not files:
        return
    # By its path, because `python3 -I` does not look beside the script. And
    # no cache file: roost can be installed where this user may not write.
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location(
        "roost_thread_old", os.path.join(os.path.dirname(os.path.abspath(__file__)), "roost_thread_old.py"))
    old = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(old)
    for (path, harness), turns in files.items():
        found = old.find_prompts(path, harness, [
            old.Turn(sent, message.replied, message.reply.text()) for message, sent in turns])
        for (message, _), text in zip(turns, found):
            if text is not None:
                message.found, message.size = text, len(text.encode("utf-8", "replace"))


def in_order(messages):
    """The entries: these messages and their replies, oldest first."""
    return sorted(messages + [m.reply for m in messages if m.reply], key=lambda entry: entry.key)


# --- JSON (spec, section 9) ---------------------------------------------------

def label(end):
    """An end in words, when it has no name. A pane from before stable IDs has
    only its number, which says little once its server is gone."""
    return "%" + end.value.rpartition("/")[2] if end.kind == "pane" else end.value


def end_json(store, end):
    return {"id": end.value if end.kind == "id" else None, "nick": store.nick(end),
            "label": None if end.kind == "id" else label(end)}


def entry_json(store, entry):
    message = entry if isinstance(entry, Message) else entry.message
    ends = [end_json(store, end) for end in message.ends]
    if entry is message:
        for end, session in zip(ends, message.sessions):
            end["session"] = session
        text = message.text()
        return {"kind": "message", "id": message.id, "at": message.at, "from": ends[0], "to": ends[1],
                "text": text, "source": "none" if text is None else message.source, "bytes": message.size,
                "truncated": message.truncated, "queued": message.queued,
                "reply": message.reply.id if message.reply else None,
                "link": message.reply.link if message.reply else "none"}
    # Roost saves no session with a reply.
    for end in ends:
        end["session"] = None
    return {"kind": "reply", "id": entry.id, "at": entry.at, "from": ends[1], "to": ends[0],
            "text": entry.text(), "turn": entry.turn, "outcome": entry.outcome(),
            "answers": message.id, "link": entry.link}


def threads(messages):
    """[(ends, entries)], the thread with the newest entry first."""
    groups = {}
    for message in messages:
        groups.setdefault(tuple(sorted(message.ends)), []).append(message)
    found = [(ends, in_order(group)) for ends, group in groups.items()]
    return sorted(found, key=lambda thread: thread[1][-1].key, reverse=True)


def last_text(entries):
    """The newest text in a thread. An interrupted turn or a prompt that was
    not kept has none, so the one before it is the answer."""
    for entry in reversed(entries):
        text = entry.text()
        if text:
            return text
    return None


def thread_json(store, ends, entries):
    return {"ends": [end_json(store, end) for end in ends],
            "messages": sum(isinstance(entry, Message) for entry in entries),
            "last_at": max(entry.at for entry in entries), "last_text": last_text(entries)}


def dump(out, **document):
    """One line of plain ASCII: json escapes every other byte, so a document
    that a person prints cannot drive their terminal."""
    line = json.dumps(dict(schema=1, command="thread", **document), separators=(",", ":"))
    out.write(line.encode("ascii") + b"\n")


# --- for a person (spec, section 8) -------------------------------------------

def one_line(text):
    return " ".join(UNSAFE.sub("", text).split())


def clip(text, most):
    return text if len(text) <= most else text[:most - 1] + "\u2026"


def called(store, end):
    return one_line(store.nick(end) or label(end))


def clock(at, now):
    """The time of day, with the date when it was not today."""
    then, today = time.localtime(at), time.localtime(now)
    return time.strftime("%H:%M" if then[:3] == today[:3] else "%Y-%m-%d %H:%M", then)


def age(seconds):
    for size, unit in ((86400, "d"), (3600, "h"), (60, "m")):
        if seconds >= size:
            return "%d%s" % (seconds // size, unit)
    return "%ds" % max(seconds, 0)


def entry_lines(store, entry, now, looked=True):
    """A heading, then the text two spaces in.

    What roost says about an entry is in the heading, and no line of text can
    look like one: text is always indented. `looked` is false when nobody
    opened the transcripts: an old prompt may be there, so it is not called
    lost.
    """
    if isinstance(entry, Message):
        text = entry.text()
        head = [" \u2192 ".join(called(store, end) for end in entry.ends), clock(entry.at, now)]
        if text is None:
            unknown = isinstance(entry, OldPrompt) and not looked
            head.append("from before roost kept prompts" if unknown else "prompt not kept")
        elif entry.source == "transcript":
            head.append("from transcript")
        elif entry.truncated:
            head.append("cut: %d bytes were sent" % entry.size)
        if entry.queued and not entry.reply:
            head.append("answer not known")
    else:
        text = entry.text()
        head = [called(store, entry.message.ends[1]), clock(entry.at, now), "turn %d" % entry.turn]
        if entry.link == "next":
            head.append("next reply")
        if entry.outcome():
            head.append(entry.outcome())
    yield "   ".join(head)
    body = UNSAFE.sub("", text or "").rstrip()
    for line in body.split("\n") if body else ():
        yield ("  " + line).rstrip()


def list_lines(store, found, now, widest=None):
    """One line for each thread. `widest` cuts long names: each column is as
    wide as its widest cell, and a label can be as long as its sender likes."""
    rows = []
    for ends, entries in found:
        thread = thread_json(store, ends, entries)
        # The list did not look for the prompt of an old turn, so it cannot
        # say that it is gone.
        old = any(isinstance(entry, OldPrompt) for entry in entries)
        text = one_line(thread["last_text"] or ("no saved text" if old else "prompt not kept"))
        names = [called(store, end) for end in ends]
        rows.append((" \u2194 ".join(clip(name, widest) for name in names) if widest else " \u2194 ".join(names),
                     "%d message%s" % (thread["messages"], "" if thread["messages"] == 1 else "s"),
                     age(int(now) - thread["last_at"]), clip(text, 60)))
    widths = [max(len(row[i]) for row in rows) for i in range(3)] if rows else []
    for row in rows:
        yield "   ".join([cell.ljust(width) for cell, width in zip(row, widths)] + [row[3]]).rstrip()


def show(out, lines):
    """UTF-8 whatever the locale says, because the text is."""
    for line in lines:
        out.write(line.encode("utf-8", "replace") + b"\n")


# --- the popup (spec, section 10) ----------------------------------------------
#
# scripts/roost-threads is the popup, and fzf is its screen. fzf starts a
# preview at each cursor move, so nothing here opens a transcript.

# A preview is for the newest messages. This many lines are more than a person
# scrolls back in a popup, and a long thread still draws at once.
PREVIEW_LINES = 1000


@functools.lru_cache(maxsize=None)
def handle(end):
    """An end as one word that fzf can put into a shell's command line.

    A label is another pane's text, so its digest stands in for it: the digest
    has no character that a shell, or the tab between fields, gives a meaning,
    and it has one length. An ID and a record name are plain by themselves.
    """
    if end.kind == "label":
        return "label:" + hashlib.sha256(end.value.encode("utf-8", "replace")).hexdigest()[:32]
    return "%s:%s" % end


def thread_key(ends):
    return ",".join(handle(end) for end in sorted(ends))


def popup_rows(store, now):
    """KEY, a tab, and the line that the list shows. 21 holds a name of two
    words, and leaves room in half a popup. The preview has each name whole."""
    found = threads(store.messages)
    for (ends, _), line in zip(found, list_lines(store, found, now, widest=21)):
        yield "%s\t%s" % (thread_key(ends), line)


def spoke_last(entries):
    """The two ends, the sender of the newest entry first."""
    entry = entries[-1]
    if isinstance(entry, Message):
        return entry.ends
    return tuple(reversed(entry.message.ends))


def columns(char):
    """How many cells of a terminal a character takes."""
    if char < "\x7f":
        return 1
    if char == "\ufe0f":
        return 1  # it makes the character before it an emoji, one cell wider
    if unicodedata.category(char) in ("Mn", "Me", "Cf"):
        return 0
    return 2 if unicodedata.east_asian_width(char) in "WF" else 1


def fold(line, width):
    """The line in pieces that fit, cut at a space where there is one.

    fzf can wrap too, but it starts the rest of a line at the left edge, where
    only a heading may start, and before 0.77 it can lose the end of a preview
    that has wrapped lines. The end is the newest message.
    """
    while True:
        used = space = 0
        for i, char in enumerate(line):
            used += columns(char)
            if used > width:
                break
            if char == " " and i and line[i - 1] != " ":
                space = i
        else:
            yield line
            return
        cut = i if line[i] == " " or not line[:space].strip() else space
        # A character wider than the whole line still has to go somewhere.
        cut = max(cut, 1)
        yield line[:cut]
        line = line[cut:].lstrip(" ")


def preview_lines(store, entries, now, width, bold):
    """The newest lines of a thread, the newest at the end, all of them fitted."""
    on, off = ("\x1b[1m", "\x1b[0m") if bold else ("", "")
    blocks, room = [], PREVIEW_LINES
    for entry in reversed(entries):
        if room <= 0:
            break
        lines = entry_lines(store, entry, now, looked=False)
        block = [on + piece + off for piece in fold(next(lines), width)]
        for line in lines:
            block += ["  " + piece for piece in fold(line[2:].expandtabs(4), width - 2)]
        block = block[-room:]
        room -= len(block) + 1
        blocks.append(block)
    if room <= 0:
        yield from fold("(only the newest lines: roost thread shows the rest)", width)
        yield ""
    for i, block in enumerate(reversed(blocks)):
        if i:
            yield ""
        yield from block


# --- the command --------------------------------------------------------------

def parse(argv):
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("root")
    parser.add_argument("--names", help="the directory of issued pane names")
    parser.add_argument("--minutes", type=int, default=90 * 1440, help="hide a message older than this")
    parser.add_argument("--session")
    parser.add_argument("--limit", type=int, default=50)
    parser.add_argument("--json", action="store_true")
    # Without the first, no transcript is opened: bin/roost has to ask tmux for
    # @roost-save-messages, and only it knows that the answer was not `off`.
    parser.add_argument("--transcripts", action="store_true", help="look for prompts from before roost kept them")
    parser.add_argument("--no-transcript", action="append", default=[], metavar="BOOT/N|ID",
                        help="but not for this receiver")
    # known: roost issued or runs this pane, so it can be there and have no
    # messages. maybe: it exists only when a saved message has it.
    parser.add_argument("--end", nargs=4, action="append", default=[], metavar=("known|maybe", "KIND", "VALUE", "TYPED"))
    popup = parser.add_mutually_exclusive_group()
    popup.add_argument("--rows", action="store_true", help="every thread as KEY, a tab and its line")
    popup.add_argument("--preview", metavar="KEY", help="the newest lines of one thread")
    popup.add_argument("--last", metavar="KEY", help="the ends of one thread, who spoke last first")
    parser.add_argument("--width", type=int, default=80, help="the columns of the preview")
    parser.add_argument("--bold", action="store_true", help="bold headings in the preview")
    return parser.parse_args(argv)


def among(wanted, ends):
    """One end asks for each of its threads, two for the one between them."""
    if len(wanted) == 1:
        return wanted[0] in ends
    return not wanted or sorted(wanted) == sorted(ends)


def popup(args, store, now, out):
    if args.rows:
        show(out, popup_rows(store, now))
        return
    key = args.preview if args.last is None else args.last
    entries = in_order([m for m in store.messages if thread_key(m.ends) == key])
    if args.last is not None:
        show(out, map(handle, spoke_last(entries)) if entries else ())
    elif entries:
        show(out, preview_lines(store, entries, now, max(args.width, 20), args.bold))
    else:
        # `roost forget` ran, or they became too old, after the list was made.
        show(out, ["These messages are gone."])


def main(argv, now=None, out=None, err=None):
    args = parse(argv)
    now = time.time() if now is None else now
    out = out or sys.stdout.buffer
    err = err or sys.stderr
    store = Store(args.root, args.names, now, args.minutes)
    if args.rows or args.preview is not None or args.last is not None:
        popup(args, store, now, out)
        return 0

    wanted = []
    for sure, kind, value, typed in args.end:
        if kind == "pane":
            # A closed pane, or a live one with no ID, by the directory of its
            # record. A live pane is never the label `%N`, which an earlier
            # server's pane of that number can have.
            if value in store.records:
                kind, value = store.end(store.records[value])
                sure = "known" if kind == "id" else sure
            elif sure != "known":
                kind, value = "label", typed
        end = End(kind, value)
        if sure != "known" and not any(end in message.ends for message in store.messages):
            print("roost thread: no such target '%s'" % one_line(typed), file=err)
            return 2
        wanted.append(end)

    messages = [m for m in store.messages if among(wanted, m.ends)]
    if args.session is not None:
        before = sum(isinstance(m, OldPrompt) for m in messages)
        messages = [m for m in messages if args.session in m.sessions]
        if before:
            print("roost thread: %d turn%s from before roost kept prompts: no session is known, so not shown here"
                  % (before, "" if before == 1 else "s"), file=err)
    if not messages:
        between = " and ".join("'%s'" % one_line(typed) for _, _, _, typed in args.end)
        print("roost thread: no messages%s%s" % (
            " for " + between if len(wanted) == 1 else " between " + between if wanted else "",
            " in session '%s'" % one_line(args.session) if args.session is not None else ""), file=err)

    if wanted:
        messages = messages[-args.limit:]
        if args.transcripts:
            look_up(messages, now, args.minutes, args.no_transcript)
        entries = in_order(messages)
        if args.json:
            dump(out, entries=[entry_json(store, entry) for entry in entries])
        else:
            show(out, (line for entry in entries for line in entry_lines(store, entry, now)))
    elif args.json:
        dump(out, threads=[thread_json(store, ends, entries) for ends, entries in threads(messages)])
    else:
        show(out, list_lines(store, threads(messages), now))
    return 0


if __name__ == "__main__":
    # `roost thread | head` ends like any other command, with no traceback.
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)
    sys.exit(main(sys.argv[1:]))
