# Thread view: read the messages between panes

Status: draft for the owner, not built. Issue #451.

Agents in a fleet send each other prompts and replies. Today a person opens
each pane to follow them. This design adds one place to read them, in order:

```sh
roost thread                              # every thread, newest first
roost thread swift-otter brave-heron      # one thread
roost thread --session api                # a channel: every thread of a session
```

`prefix t` opens the same list in a popup.

## Decisions (by the owner, 2027-01-01)

1. **Terminal first.** Roost gets the command, the popup and JSON output.
   Boardwalk can draw the same JSON in a browser later.
2. **A thread is all messages between two panes**, like a direct message. A
   channel is all threads of one roost session.
3. **Roost saves the prompt text at each send.** It is private to the user and
   deleted after 30 days. Older prompts come from the agents' transcripts.

## 1. Size and oracle

**Build.** Boardwalk and scripts will depend on the JSON and on the saved files.

**Oracle: automated** for everything except the popup's look. Section 11 lists
the tests. One human check, at the end: open the popup and read a real thread.

## 2. What exists today

Words used here. The **badge** is the agent's state that roost shows for a pane
(`working`, `done`, `blocked` and so on). A **fan-out** is `roost fanout`: one
pane starts several worker panes, each with a first prompt. **preen** is the
Markdown viewer that `roost do open FILE` uses.

- Each pane has a record directory, `<root>/<boot>/<pane number>/`, written by
  `scripts/lib/roost-record.sh`. `<root>` is
  `${XDG_STATE_HOME:-~/.local/state}/roost/panes`, or `ROOST_RECORD_DIR`.
- `replies/000001` is the reply of turn 1. The newest 100 are kept
  (`ROOST_RECORD_KEEP`).
- `replies/000001.sent_by` is who sent that turn's prompt: `pane:p-…` (the
  sender's stable ID), a `--from` label, or `human`. `roost send` writes it
  only when it knows the turn number. The fan-out writes it for a worker's
  first turn (`scripts/lib/roost-fanout.sh`).
- `roost_record_drop_pending` deletes the side files of a turn that ended
  without a reply, so that they never land on the next turn.
- `roost_id`, `nick`, `harness`, `session_id` and `transcript` are in the
  record. So a closed pane still has a name and a transcript path.
- A record that is gone (pane closed, server stopped) is swept 30 days after
  its last reply (`ROOST_RECORD_DAYS`). A live pane's record is never swept.

**Measured on the owner's machine, 2027-01-01:** 7,485 replies, 1,139 with a
sender. Of the senders that are panes, 1,051 of 1,068 still have a record.

**Two gaps.**

1. Roost keeps no prompt text.
2. A send to a busy pane has no turn number, because the harness queues it. So
   roost keeps nothing at all about that message.

## 3. What one message is

One file per message, in the RECEIVER's record directory, numbered as turn
files are: `messages/000001`, `messages/000002`. It has header lines, one blank
line, then the prompt as it was sent:

```
schema 1
at 1798858925
from pane:p-7ha-81p-3
from_session api
to p-q4n-rev-7
to_session api
state done
after_turn 2
delivery sent
bytes 30

Read the brief and follow it.
```

- `at` is the time of the submit, in epoch seconds.
- `from` has the same spelling as `sent_by`. It is a claim, as `sent_by` is.
- `state` is the receiver's badge just before the send, or `none`. `working`
  means that the harness queued the message.
- `after_turn` is the receiver's newest saved turn at the send, 0 when there is
  none. It gives the order of messages and replies in one pane, also inside one
  second.
- `delivery` is `sent` or `unknown`.
- `from_session` and `to_session` are the tmux session names at the send.
  `from_session` is absent when the sender is not a pane on this server.
- `bytes` is the full length. Text over 256 KB is cut at the last whole
  character before that, and `truncated 1` is added.
- The file is made with mktemp and a hard link, mode 0600, as a turn file is.
  So two writers never take one number. The file never changes after that.

`<root>/messages-since` holds the time when this machine first tried to save a
message. Section 6 uses it to tell an old turn from a new one.

## 4. When it is written

**`roost send`** writes the message after the submit is confirmed, and before
it waits for the turn to start.

| how the send ended | message file |
|---|---|
| nothing was typed | none |
| submitted, also with exit 4 (no turn began) | `delivery sent` |
| text or Enter went out and roost cannot prove the result | `delivery unknown` |

When `send` learns the turn number, it writes `replies/NNNNNN.message`, which
holds the message's number. It is a per-turn side file like `sent_by`, so
`roost_record_drop_pending` already removes it if that turn gives no reply.

**The fan-out** writes one for a worker's first prompt, beside `sent_by`, with
`state none`, `after_turn 0` and turn 1. A worker started with `--no-prompt`
gets no message.

**All of it fails soft.** A message that cannot be saved never fails a send.

Text that a person types into a pane is not a message. Roost does not see it.

## 5. Keep, delete, turn off

- At most the newest 100 messages per pane (`ROOST_RECORD_KEEP`).
- **Older than 30 days: deleted, also for a live pane** (`ROOST_RECORD_DAYS`).
  This is stricter than replies, because a prompt can hold a secret that
  somebody pasted.
- **What deletes them.** The first `roost send` or `roost thread` of each day
  removes every expired message under `<root>`, for all panes. The time of the
  last cleanup is in `<root>/messages-swept`. So a message is gone at the first
  use of roost after its 30th day. If nobody uses roost, the file stays until
  then. `roost thread` never shows an expired message.
- `roost forget TGT` removes the messages sent TO that pane, in every record
  with its stable ID, so also those from before a restore. What it does to
  replies does not change. The messages that the pane SENT are in the other
  panes' records and stay. The command says so.
- `roost forget --all` removes every message.
- `ROOST_RECORD_MESSAGES=0` keeps replies but no prompt text, and
  `roost thread` then reads no transcript. `ROOST_RECORD_DIR=""` turns off all
  of it.

## 6. How a thread is put together

**The ends.** An end is a stable ID, a label, or `human`. A thread goes on after
a restore, when a pane gets a new record directory but keeps its ID. A sender
saved as `pane:%N` is looked up in the record of pane N under the same `<boot>`
as the receiver. With no record there, it is the label `%N`.

**The entries** of thread A and B:

1. every message from A to B, and from B to A;
2. for a message with a turn: that turn's reply;
3. for a queued message: turn `after_turn + 1`, marked `next reply`. That reply
   can answer more than this one message, and two queued messages can share it;
4. for `delivery unknown`: the message, marked `delivery unknown`, and no reply,
   whatever `state` says.

A reply and a later `roost send` from B to A are two entries. B said both.

**The order** is by time. In one pane, a message comes before every reply of a
turn above its `after_turn`. Between two panes, the order inside one second is
not known, and messages come first.

**The prompt of a turn**, when the turn has `sent_by`:

| the turn | what is shown |
|---|---|
| has a message file | the saved text |
| has a `.message` side file, but the message is gone | `prompt deleted` |
| ended after `messages-since`, with no side file | `prompt not kept` |
| ended before `messages-since` | looked up in the transcript |

So a prompt that roost deleted or was told not to keep never comes back from a
transcript.

**The lookup** works for Claude Code and Codex, on transcripts up to 40 MB.

- A prompt is a user entry with text. Tool results, entries marked as meta, and
  subagent entries do not count.
- The turn's reply is the last assistant text before the next prompt. Tool
  output between two texts does not end a turn.
- Both texts are compared without white space at the ends.
- Exactly one turn with that reply: its prompt is shown, marked
  `from transcript`, at the time that the transcript gives.
- No match, or more than one: `prompt not kept`, with no time, placed just
  before its reply. Roost never guesses.

Nothing found this way is saved. Measured with this rule on every old turn with a
sender, 2027-01-01: 964 of 994 gave exactly one prompt (Claude Code 683 of 691,
Codex 281 of 303). 16 had no match and 14 had more than one.

## 7. The command

```
roost thread [--session NAME] [--since TIME] [--json]
roost thread [--limit N] [--json] TGT [TGT2]
```

- No target: one line per thread, newest first: the two names, the number of
  messages, the age, and the start of the newest text that roost itself saved.
  The list reads no transcript.
- One target: every thread of that pane, merged by time.
- Two targets: that thread.
- `--limit N` counts messages, newest first, 50 by default. Each one brings its
  reply.
- `--since TIME` is an age (`30m`, `2h`, `3d`) or epoch seconds, compared with
  the message's time.
- `--session NAME`: the channel. It works on messages, not on whole threads: a
  message is in the channel when either end was in that session at the send.
  Counts, ages and order use only those messages. Old turns have no saved
  session, so they are never in a channel. One note on stderr gives the number
  of old turns on this machine.
- A target is a name, a stable ID, `%N` on the running server, `human`, or a
  label. A pane name wins over a label with the same text; `label:TEXT` always
  means the label. Names are never used again, so a closed pane's name is exact.
- Exit 2: no such target. Exit 0 with a note on stderr: no messages.

Output for a person:

```
swift-otter → brave-heron   14:02
  Read .claude/briefs/part-2.md and follow it.
brave-heron   14:31   turn 3
  DONE. All 12 tests pass.
```

Control characters are removed before text reaches a terminal, because a
prompt or a reply can hold escape codes. `--json` keeps the text as it was.

The reader is one Python 3 file, `scripts/roost-thread.py`. Reading thousands
of small files in bash forks too much. With no Python 3, the command says what
is missing and exits 1. Saving messages needs no Python.

**Speed:** the list takes at most 1 second with 6,000 pane directories and 7,500
turns. Opening a thread reads each transcript that it needs once.

## 8. JSON

With one or two targets:

```json
{"schema":1,"command":"thread","entries":[
  {"kind":"message","id":"1798837326-68579/163/m1","at":1798858925,
   "from":{"id":"p-7ha-81p-3","nick":"swift-otter","label":null,"session":"api"},
   "to":{"id":"p-q4n-rev-7","nick":"brave-heron","label":null,"session":"api"},
   "text":"Read the brief.","source":"saved","bytes":15,"truncated":false,
   "delivery":"sent","queued":false,"turn":3},
  {"kind":"reply","id":"1798837326-68579/163/t3","at":1798860660,
   "from":{"id":"p-q4n-rev-7","nick":"brave-heron","label":null,"session":null},
   "to":{"id":"p-7ha-81p-3","nick":"swift-otter","label":null,"session":null},
   "text":"DONE.","turn":3,
   "answers":["1798837326-68579/163/m1"],"exact":true}]}
```

With no target:

```json
{"schema":1,"command":"thread","threads":[
  {"ends":[{"id":"p-7ha-81p-3","nick":"swift-otter","label":null,"live":true},
           {"id":"p-q4n-rev-7","nick":"brave-heron","label":null,"live":false}],
   "messages":12,"last_at":1798860660,"last_text":"DONE."}]}
```

- An ID is `<boot>/<pane number>/` and `m` with the message number, or `t` with
  the turn number. A message from an old turn has the ID `…/p3`: the prompt of
  turn 3. IDs stay the same between calls.
- `source` is `saved`, `transcript`, `deleted` or `none`. With the last two,
  `text` is null. `at` is null when no time is known.
- `answers` lists every message that the reply belongs to. `exact` is false for
  a `next reply`.
- A label or `human` has `"id":null` and its text in `label`.

## 9. The popup

`prefix t` opens an fzf popup, built as the switcher (`prefix a`) is: threads
on the left, the thread on the right, newest message at the bottom.

- Enter goes to the pane that spoke last, if it is live.
- `ctrl-o` opens a file named in the thread, in preen. Fleets often send "Read
  FILE and follow it", so the real words are in the file. Roost takes the newest
  entry that names a plain file that exists, and the last such path in it. A
  relative path starts at the receiver's saved `cwd`.
- It is read only. You answer with `roost send`.

With no fzf, it says so, as the switcher does.

## 10. Not in this design

- A reply box in the popup.
- Threads for one job with many panes. The fan-out knows its workers, so this
  can come later.
- Messages on other machines (#85).
- Personas.
- The browser view. That is boardwalk's work, on the JSON in section 8.

## 11. Tests

On a private server with fixture agents:

1. A send from pane A to pane B saves one message with A's ID, both sessions
   and the exact bytes: quotes, newlines, non-ASCII, a last newline.
2. A send to a working pane saves a message with `state working` and no turn.
3. A refused send saves nothing. An exit 4 send saves one.
4. The turn's reply is joined to its message. A turn that ends with no reply
   does not give its message to the next turn.
5. Files are 0600. 40 sends at once lose none.
6. A full disk or a read-only directory does not fail the send.
7. Message 101 removes message 1. A message past the day limit is not shown,
   and the next send to any pane removes it, also from a live pane.
8. `forget TGT`, `forget --all`, `ROOST_RECORD_MESSAGES=0` and
   `ROOST_RECORD_DIR=""` each do what section 5 says.
9. A thread continues across a restore.
10. Old turns: one match shows the prompt; two matches and no match show "not
    kept". Fixtures for Claude Code and Codex, with tool output between two
    texts.
11. Each row of the prompt table in section 6. Above all: a deleted prompt that
    is still in the transcript is not shown.
12. Two queued messages in one second share one reply, with `exact: false`.
13. An uncertain send on a `working` pane shows `delivery unknown` and no reply.
14. Two panes that move to another session: each channel has only its own
    messages.
15. `pane:%N` finds its own boot's pane, never a later server's pane N.
16. `forget` of a restored pane removes messages from both record directories.
17. An escape code in a prompt does not reach the terminal.
18. The fan-out's first prompt is saved; `--no-prompt` saves nothing.
19. The speed in section 7, on the development machine. CI checks only that the
    list opens no transcript, and that a thread opens each one once.

## 12. Build order

1. Save messages (sections 3 to 5). Useful alone: history starts to collect.
2. The command and JSON (sections 6 to 8).
3. The popup and the docs (section 9).

One pull request each.
