#!/usr/bin/env python3
"""roost-thread.py ROOT [options]: the reader behind `roost thread` (#451).

Joins the prompts that `roost send` and `roost fanout` saved with the replies
that the Stop hook saved, into threads. bin/roost runs it, after it has turned
each target into an end. docs/airig/specs/2027-01-01-thread-view-design.md is
the contract: section 6 for which reply belongs to which message, section 9
for the JSON.

Python, and not bash like the writers in scripts/lib/roost-message.sh, because
the answer is in thousands of small files and bash forks too much to read them.
It only reads. A file that is damaged, half deleted or not a plain file is
passed by: one bad file must not hide every other message.
"""
import argparse
import codecs
import collections
import json
import os
import re
import signal
import stat
import sys
import time

BOOT = re.compile(r"[0-9]+-[0-9]+\Z")
# The alphabet of scripts/lib/roost-pane-id.sh, which has no i, l, o or u.
STABLE_ID = re.compile(r"p-[0-9a-hjkmnp-tv-z]{3}-[0-9a-hjkmnp-tv-z]{3}-[0-9a-hjkmnp-tv-z]\Z")
PANE_NUMBER = re.compile(r"%[0-9]+\Z")
NAME = re.compile(r"[a-z]{3,10}(-[a-z]{3,10}){1,2}\Z")
WORD = re.compile(r"[a-z_]+\Z")
# A header is short, so the list never reads a long prompt to learn who sent
# it. This many bytes hold every header that roost writes.
HEAD = 4096

# The prompt went in while a turn was running or a dialog was open.
QUEUED = ("working", "blocked")

# One end of a thread: kind "id" (a stable pane ID) or "label" (`human`, or
# whatever --from said). The kind is part of it, because a label can be spelled
# like anything.
End = collections.namedtuple("End", "kind value")


def read(path, size=-1):
    """(bytes, seconds of the last change) of a plain file, or None.

    O_NONBLOCK because opening a FIFO would wait for ever, and O_NOFOLLOW
    because roost writes no links here.
    """
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
    except OSError:
        return None
    info = os.fstat(fd)
    # Checked before fdopen, which refuses a directory and leaves fd open.
    if not stat.S_ISREG(info.st_mode):
        os.close(fd)
        return None
    with os.fdopen(fd, "rb") as f:
        try:
            return f.read(size), int(info.st_mtime)
        except OSError:
            return None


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

    def load(self, now, minutes):
        names = frozenset(listing(self.path + "/messages"))
        slots = sorted(n for n in map(slot, names) if n is not None)
        # Most panes never got a message. They cost one failed listing each.
        if not slots or first_line(self.path + "/schema") != "1":
            return
        self.replies = frozenset(listing(self.path + "/replies"))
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
    if record.has(turn, ".message"):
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
    try:
        at = int(os.stat("%s/replies/%06d" % (message.record.path, turn)).st_mtime)
    except OSError:
        # The turn is still running, or its file was pruned.
        return None
    return Reply(message, turn, link, at)


class Store:
    """Every message under a root, each with its ends and its reply."""

    def __init__(self, root, names, now, minutes):
        self.root = root
        self.names = names
        self.nicks = {}
        self.records = {}
        for boot in listing(root):
            if not BOOT.match(boot):
                continue
            for pane in listing(os.path.join(root, boot)):
                if pane.isascii() and pane.isdigit():
                    record = Record("%s/%s/%s" % (root, boot, pane), boot, pane)
                    record.load(now, minutes)
                    self.records[record.id] = record
        self.messages = []
        for record in self.records.values():
            shown = [m for m in record.messages if not m.expired]
            for message in shown:
                message.ends = (self.sender(message), End("id", message.to))
                message.reply = find_reply(message)
            self.messages += shown
            put_in_order(shown)
        self.messages.sort(key=lambda m: m.key)

    def pane_id(self, record):
        """The stable ID of a record. Its agent's hook may not have run.

        Then the messages it received say who it is, as `roost forget` reads
        them too.
        """
        known = first_line(record.path + "/roost_id")
        if STABLE_ID.match(known):
            return known
        return record.messages[-1].to if record.messages else None

    def sender(self, message):
        claim = message.sender
        if claim.startswith("pane:"):
            pane = claim[len("pane:"):]
            if STABLE_ID.match(pane):
                return End("id", pane)
            if PANE_NUMBER.match(pane):
                # tmux counts panes from %0 again on every server, so this
                # number means a pane of the receiver's own server only.
                record = self.records.get("%s/%d" % (message.record.boot, int(pane[1:])))
                known = self.pane_id(record) if record else None
                return End("id", known) if known else End("label", pane)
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
    """Give every message of ONE record directory its place in time.

    By time, but a message goes before each reply of a turn above its
    after_turn, whatever the clock said: `send` saves the message after it has
    seen the submit, and a fast agent can have answered by then. So a message
    moves back to the earliest of those replies. Turn numbers start again in
    the next directory, which is why this never looks there.
    """
    replies = [m.reply for m in messages if m.reply]
    for message in messages:
        later = [r.at for r in replies if r.turn > message.after_turn]
        message.key = (min([message.at] + later), 0, message.record.id, message.n)
        if message.reply:
            message.reply.key = (message.reply.at, 1, message.record.id, message.reply.turn)


def in_order(messages):
    """The entries: these messages and their replies, oldest first."""
    return sorted(messages + [m.reply for m in messages if m.reply], key=lambda entry: entry.key)


# --- JSON (spec, section 9) ---------------------------------------------------

def end_json(store, end):
    return {"id": end.value if end.kind == "id" else None, "nick": store.nick(end),
            "label": end.value if end.kind == "label" else None}


def entry_json(store, entry):
    message = entry if isinstance(entry, Message) else entry.message
    ends = [end_json(store, end) for end in message.ends]
    if entry is message:
        for end, session in zip(ends, message.sessions):
            end["session"] = session
        text = message.text()
        return {"kind": "message", "id": message.id, "at": message.at, "from": ends[0], "to": ends[1],
                "text": text, "source": "none" if text is None else "saved", "bytes": message.size,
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


# --- the command --------------------------------------------------------------

def parse(argv):
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("root")
    parser.add_argument("--names", help="the directory of issued pane names")
    parser.add_argument("--minutes", type=int, default=90 * 1440, help="hide a message older than this")
    parser.add_argument("--session")
    parser.add_argument("--limit", type=int, default=50)
    parser.add_argument("--json", action="store_true")
    # known: roost issued or runs this pane, so it can be there and have no
    # messages. maybe: it exists only when a saved message has it.
    parser.add_argument("--end", nargs=4, action="append", default=[], metavar=("known|maybe", "KIND", "VALUE", "TYPED"))
    return parser.parse_args(argv)


def main(argv, now=None, out=None, err=None):
    args = parse(argv)
    now = time.time() if now is None else now
    out = out or sys.stdout.buffer
    err = err or sys.stderr
    store = Store(args.root, args.names, now, args.minutes)

    wanted = []
    for sure, kind, value, typed in args.end:
        end = End(kind, value)
        if sure != "known" and not any(end in message.ends for message in store.messages):
            print("roost thread: no such target '%s'" % typed, file=err)
            return 2
        wanted.append(end)

    messages = store.messages
    if args.session is not None:
        messages = [m for m in messages if args.session in m.sessions]
    if len(wanted) == 1:
        messages = [m for m in messages if wanted[0] in m.ends]
    elif wanted:
        messages = [m for m in messages if sorted(m.ends) == sorted(wanted)]
    if not messages:
        between = " and ".join("'%s'" % typed for _, _, _, typed in args.end)
        print("roost thread: no messages%s%s" % (
            " for " + between if len(wanted) == 1 else " between " + between if wanted else "",
            " in session '%s'" % args.session if args.session is not None else ""), file=err)

    if wanted:
        dump(out, entries=[entry_json(store, entry) for entry in in_order(messages[-args.limit:])])
    else:
        dump(out, threads=[thread_json(store, ends, entries) for ends, entries in threads(messages)])
    return 0


if __name__ == "__main__":
    # `roost thread | head` ends like any other command, with no traceback.
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)
    sys.exit(main(sys.argv[1:]))
