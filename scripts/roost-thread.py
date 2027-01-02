#!/usr/bin/env python3
"""roost-thread.py ROOT [options]: the reader behind `roost thread` (#451).

Joins the prompts that `roost send` and `roost fanout` saved with the replies
that the Stop hook saved, into threads. bin/roost runs it, after it has turned
each target into an end. docs/airig/specs/2027-01-01-thread-view-design.md is
the contract: section 6 for which reply belongs to which message, section 9
for the JSON. Section 8 has the form for a person.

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
# What text from another pane may not bring to a terminal: C0 but newline and
# tab, DEL, C1, and the characters that turn the writing direction around.
UNSAFE = re.compile("[\x00-\x08\x0b-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]")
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
        self.ids = {}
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
                message.ends = (self.sender(message.sender, message.record), End("id", message.to))
                message.reply = find_reply(message)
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

    def sender(self, claim, receiver):
        """The end that a `from` line or a `sent_by` file names."""
        if claim.startswith("pane:"):
            pane = claim[len("pane:"):]
            if STABLE_ID.match(pane):
                return End("id", pane)
            if PANE_NUMBER.match(pane):
                # tmux counts panes from %0 again on every server, so this
                # number means a pane of the receiver's own server only.
                record = self.records.get("%s/%d" % (receiver.boot, int(pane[1:])))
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
    """Give every entry of ONE record directory its place, as `key`.

    Inside the directory the turn numbers say it all, and the clock is not
    asked. A message comes after the reply of every turn up to its after_turn,
    because `send` saw that turn finished before it pasted, and before the
    reply of every later turn. Turn numbers start again in the next directory,
    so between two of them there is only the time.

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


# --- for a person (spec, section 8) -------------------------------------------

def one_line(text):
    return " ".join(UNSAFE.sub("", text).split())


def called(store, end):
    return one_line(store.nick(end) or end.value)


def clock(at, now):
    """The time of day, with the date when it was not today."""
    then, today = time.localtime(at), time.localtime(now)
    return time.strftime("%H:%M" if then[:3] == today[:3] else "%Y-%m-%d %H:%M", then)


def age(seconds):
    for size, unit in ((86400, "d"), (3600, "h"), (60, "m")):
        if seconds >= size:
            return "%d%s" % (seconds // size, unit)
    return "%ds" % max(seconds, 0)


def entry_lines(store, entry, now):
    """A heading, then the text two spaces in.

    What roost says about an entry is in the heading, and no line of text can
    look like one: text is always indented.
    """
    if isinstance(entry, Message):
        text = entry.text()
        head = [" \u2192 ".join(called(store, end) for end in entry.ends), clock(entry.at, now)]
        if text is None:
            head.append("prompt not kept")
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


def list_lines(store, found, now):
    rows = []
    for ends, entries in found:
        thread = thread_json(store, ends, entries)
        text = one_line(thread["last_text"] or "prompt not kept")
        rows.append((" \u2194 ".join(called(store, end) for end in ends),
                     "%d message%s" % (thread["messages"], "" if thread["messages"] == 1 else "s"),
                     age(int(now) - thread["last_at"]), text if len(text) <= 60 else text[:59] + "\u2026"))
    widths = [max(len(row[i]) for row in rows) for i in range(3)] if rows else []
    for row in rows:
        yield "   ".join([cell.ljust(width) for cell, width in zip(row, widths)] + [row[3]]).rstrip()


def show(out, lines):
    """UTF-8 whatever the locale says, because the text is."""
    for line in lines:
        out.write(line.encode("utf-8", "replace") + b"\n")


def turns_before(store, wanted):
    """How many turns are from before roost kept prompts.

    They have a sender and no message, and nothing says which session they
    were in. A turn saved since then can look the same, when its message could
    not be written, so the time of its reply decides.
    """
    since = number(first_line(store.root + "/messages-since"))
    if since is None:
        return 0
    count = 0
    for record in store.records.values():
        names = frozenset(listing(record.path + "/replies"))
        for name in names:
            turn, _, field = name.partition(".")
            if field != "sent_by" or slot(turn) is None or turn not in names or turn + ".message" in names:
                continue
            reply = "%s/replies/%s" % (record.path, turn)
            try:
                if os.stat(reply).st_mtime >= since:
                    continue
            except OSError:
                continue
            if wanted:
                ends = [store.sender(first_line(reply + ".sent_by"), record), End("id", store.pane_id(record) or "")]
                if not among(wanted, ends):
                    continue
            count += 1
    return count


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


def among(wanted, ends):
    """One end asks for each of its threads, two for the one between them."""
    if len(wanted) == 1:
        return wanted[0] in ends
    return not wanted or sorted(wanted) == sorted(ends)


def main(argv, now=None, out=None, err=None):
    args = parse(argv)
    now = time.time() if now is None else now
    out = out or sys.stdout.buffer
    err = err or sys.stderr
    store = Store(args.root, args.names, now, args.minutes)

    wanted = []
    for sure, kind, value, typed in args.end:
        if kind == "pane":
            # A closed pane, by the directory of its record.
            known = store.pane_id(store.records[value]) if value in store.records else None
            kind, value, sure = ("id", known, "known") if known else ("label", typed, sure)
        end = End(kind, value)
        if sure != "known" and not any(end in message.ends for message in store.messages):
            print("roost thread: no such target '%s'" % one_line(typed), file=err)
            return 2
        wanted.append(end)

    messages = [m for m in store.messages if among(wanted, m.ends)]
    if args.session is not None:
        messages = [m for m in messages if args.session in m.sessions]
        before = turns_before(store, wanted)
        if before:
            print("roost thread: %d turn%s from before roost kept prompts: no session is known, so not shown here"
                  % (before, "" if before == 1 else "s"), file=err)
    if not messages:
        between = " and ".join("'%s'" % one_line(typed) for _, _, _, typed in args.end)
        print("roost thread: no messages%s%s" % (
            " for " + between if len(wanted) == 1 else " between " + between if wanted else "",
            " in session '%s'" % one_line(args.session) if args.session is not None else ""), file=err)

    if wanted:
        entries = in_order(messages[-args.limit:])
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
