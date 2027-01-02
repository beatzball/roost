"""The prompt of a turn from before roost kept prompts (#451).

scripts/roost-thread.py imports this. Section 7 of
docs/airig/specs/2027-01-01-thread-view-design.md is the contract.

Such a turn has a saved reply and the time of its send, and its prompt is only
in the transcript that the harness keeps. A record names the pane's NEWEST
transcript, which can be a different conversation by now. So a wrong answer
here is a private prompt, typed by a person, shown as if another pane had sent
it. No answer is always better: there are two checks, and each of them must
find exactly one row.
"""
import collections
import datetime
import json
import os
import stat

LARGEST = 40 * 1024 * 1024
# A harness writes the prompt first, and `send` writes `sent_by` when it has
# seen the turn start. The half second is for two writers and one clock.
BEFORE, AFTER = 5.0, 0.5
# But no second prompt may come this soon after the send. A person can submit
# at the same moment, and then the sent text gets into the transcript a little
# later, or waits behind the person's: the one user row close to the send is
# the person's.
ALONE = 10.0
# Claude Code says at the submit that a prompt waits. Codex does not: such a
# prompt has its row when Codex uses it, which can be just after the reply. So
# for Codex no second prompt may come before this long after the reply either.
USED = 5.0
# The Stop hook saves the reply just after the harness wrote it.
NEAR = 2.0

# One old turn: when its `sent_by` and its reply were written, and the reply.
Turn = collections.namedtuple("Turn", "sent replied reply")

# What Claude Code writes as the user when somebody interrupts. Its older
# versions did not mark these rows with `rowSource`.
INTERRUPTED = ("[Request interrupted by user]", "[Request interrupted by user for tool use]")


def seconds(stamp):
    """The time of a row, which both harnesses write in UTC, else None."""
    if not isinstance(stamp, str) or not stamp.endswith("Z"):
        return None
    try:
        # Python 3.9 does not read the Z.
        return datetime.datetime.fromisoformat(stamp[:-1] + "+00:00").timestamp()
    except ValueError:
        return None


def joined(parts):
    """The text in a list of content parts. Claude Code writes the type as
    `text`, and Codex as `text` for a user and `Text` for an agent."""
    if not isinstance(parts, list):
        return ""
    return "\n".join(part["text"] for part in parts if isinstance(part, dict)
                     and part.get("type") in ("text", "Text") and isinstance(part.get("text"), str))


def waits(row):
    """Is this a Claude Code row of a prompt that waits for the running turn?

    Such a prompt has no user row. It has an `enqueue` when it is submitted,
    and an attachment when it gets into the turn, at the next tool boundary.
    The end of a background task takes the same way, and only the attachment
    says so. Every `enqueue` counts: its text can look like such an end, and
    still be a prompt.
    """
    if row.get("type") == "queue-operation":
        return row.get("operation") == "enqueue"
    attached = row.get("attachment")
    return (row.get("type") == "attachment" and isinstance(attached, dict)
            and attached.get("type") == "queued_command" and attached.get("commandMode") != "task-notification")


def claude(row):
    """("user" or "assistant", text) of a Claude Code row, or None.

    ("waiting", "") is a prompt that waits. Its text is never an answer here,
    because roost filed a sender only for a prompt that started a turn.
    scripts/lib/roost-interrupt.py has the same kinds of rows, and there it is
    about which of them end a turn.
    """
    if row.get("isSidechain"):
        return None
    if waits(row):
        return "waiting", ""
    kind = row.get("type")
    message = row.get("message")
    if kind not in ("user", "assistant") or not isinstance(message, dict):
        return None
    content = message.get("content")
    text = content if isinstance(content, str) else joined(content)
    if kind == "assistant":
        return kind, text
    if row.get("isMeta") or row.get("isCompactSummary") or row.get("rowSource") in ("local", "harness"):
        return None
    # A row that says who wrote it, and it was not a person at the editor,
    # where `roost send` types as well: the end of a background task.
    origin = row.get("origin")
    if isinstance(origin, dict) and origin.get("kind") != "human":
        return None
    if isinstance(content, list) and any(isinstance(part, dict) and part.get("type") == "tool_result"
                                         for part in content):
        return None
    return None if text in INTERRUPTED else (kind, text)


def codex(row):
    """The same for a Codex row.

    Codex has two forms of history, and a file has one of them: an event for
    each message, or `item_completed` events (rollout/src/policy.rs in its
    source). Each message is there a second time as a `response_item`. Those
    do not count, because the instructions that Codex adds look the same.
    """
    event = row.get("payload")
    if row.get("type") != "event_msg" or not isinstance(event, dict):
        return None
    kind, text = event.get("type"), event.get("message")
    if kind == "item_completed" and isinstance(event.get("item"), dict):
        kind, text = event["item"].get("type"), joined(event["item"].get("content"))
    if not isinstance(text, str):
        return None
    if kind in ("user_message", "UserMessage"):
        return "user", text
    return ("assistant", text) if kind in ("agent_message", "AgentMessage") else None


# For each harness: how to read a row, and words of which a useful line has at
# least one. Most of a transcript is tool output, and parsing it costs the most.
HARNESSES = {"claude": (claude, (b'"user"', b'"assistant"', b'"queue-operation"', b'"queued_command"')),
             "codex": (codex, (b'_message"', b'"item_completed"'))}


def entries(path, harness):
    """(kind, time, text) of every message in a transcript, line by line."""
    reads, words = HARNESSES[harness]
    try:
        # O_NONBLOCK because opening a FIFO would wait for ever.
        fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
    except (OSError, ValueError):
        return
    info = os.fstat(fd)
    if not stat.S_ISREG(info.st_mode) or info.st_size > LARGEST:
        os.close(fd)
        return
    with open(fd, "rb") as stream:
        for line in stream:
            if not any(word in line for word in words):
                continue
            try:
                row = json.loads(line)
            except (ValueError, RecursionError):
                # Damage, or the line that the harness is writing now.
                continue
            if not isinstance(row, dict):
                continue
            found, at = reads(row), seconds(row.get("timestamp"))
            if found and at is not None and (found[1].strip() or found[0] == "waiting"):
                yield found[0], at, found[1]


def find_prompts(path, harness, turns):
    """The prompt of each turn, or None, in one reading of the file."""
    if harness not in HARNESSES:
        return [None for _ in turns]
    # For each turn, (place in the file, time, text) of the prompts near the
    # send, with None as the text of one that waits, and the places of the
    # replies that fit.
    prompts = [[] for _ in turns]
    until = [turn.sent + ALONE for turn in turns]
    if harness == "codex":
        until = [max(end, turn.replied + USED) for end, turn in zip(until, turns)]
    replies = [[] for _ in turns]
    # The hook's shell drops the newlines at the end of a reply. Any other
    # difference, a space as well, makes it another reply.
    wanted = [turn.reply.rstrip("\n") for turn in turns]
    try:
        for place, (kind, at, text) in enumerate(entries(path, harness)):
            trimmed = text.rstrip("\n") if kind == "assistant" else None
            for i, turn in enumerate(turns):
                if kind != "assistant":
                    if turn.sent - BEFORE <= at <= until[i]:
                        prompts[i].append((place, at, text if kind == "user" else None))
                elif trimmed == wanted[i] and abs(at - turn.replied) <= NEAR:
                    replies[i].append(place)
    except OSError:
        # Half a file cannot say that there was only one.
        return [None for _ in turns]
    found = []
    for turn, near, answers in zip(turns, prompts, replies):
        text = None
        if len(near) == len(answers) == 1:
            place, at, prompt = near[0]
            # A reply above the prompt answers the prompt before it.
            if at <= turn.sent + AFTER and place < answers[0]:
                text = prompt
        found.append(text)
    return found
