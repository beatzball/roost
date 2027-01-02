# Thread view: read the messages between panes

Status: agreed by the owner 2027-01-01, not built. Issue #451.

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
   deleted after 90 days (the owner chose 90 in place of 30). Prompts from before this feature come from the agents'
   transcripts.

## 1. Size and oracle

**Build.** Boardwalk and scripts will depend on the JSON and on the saved files.

**Oracle: automated** for everything except the popup's look. Section 12 lists
the tests. One human check, at the end: open the popup and read a real thread.

## 2. What exists today

Words used here. The **badge** is the agent's state that roost shows for a pane
(`working`, `done`, `blocked` and so on). A **fan-out** is `roost fanout`: one
pane starts several worker panes, each with a first prompt.

- Each pane has a record directory, `<root>/<boot>/<pane number>/`, written by
  `scripts/lib/roost-record.sh`. `<root>` is
  `${XDG_STATE_HOME:-~/.local/state}/roost/panes`, or `ROOST_RECORD_DIR`.
  `<boot>` names one run of one tmux server.
- `replies/000001` is the reply of turn 1. The newest 100 are kept
  (`ROOST_RECORD_KEEP`). `replies/000001.outcome` marks a turn that was
  interrupted or died; its reply file is empty.
- `replies/000001.sent_by` is who sent that turn's prompt: `pane:p-…` (the
  sender's stable ID), a `--from` label, or `human`.
- `roost_record_drop_pending` deletes the side files of the next turn when a turn
  starts, so that they never land on the wrong turn.
- `roost_id`, `nick`, `harness`, `session_id`, `cwd` and `transcript` are in a
  record only after the agent's identity hook ran. About 2% of records have no
  `roost_id`. Names issued to panes are also in `<state>/roost/names/ids/`. Panes
  from before names existed have none, and show their ID.
- The record sweep removes a record when its pane is gone and its `replies/` did
  not change for 30 days (`ROOST_RECORD_DAYS`). A live pane is never swept.

**Measured on the owner's machine, 2027-01-01:** 7,485 replies, 1,139 with a
sender. Of the senders that are panes, 1,051 of 1,068 still have a record.

**Two gaps.** Roost keeps no prompt text. And a send that gets no turn number
leaves nothing at all: a send to a busy pane, and the first send to a new pane,
which has no badge yet.

## 3. What one message is

One file per message, in the RECEIVER's record directory, numbered as turn files
are: `messages/000001`, `messages/000002`. Header lines, one blank line, then the
prompt as it was sent:

```
schema 1
at 1798858925
from pane:p-7ha-81p-3
from_session api
to p-q4n-rev-7
to_session api
state done
after_turn 2
bytes 30

Read the brief and follow it.
```

- `at` is the time of the submit, in epoch seconds.
- `from` has the same spelling as `sent_by`. It is a claim, as `sent_by` is.
- `to` is the receiver's stable ID. `send` gives the receiver an ID first if it
  has none, as it does for the sender today.
- `state` is the receiver's badge just before the send, or `none`.
- `after_turn` is the receiver's newest turn at the send: the newest saved one, or
  a reserved one that is over but not on disk yet. It is the baseline that `send`
  already computes for a finished pane. The writer computes it for every pane.
- `to_session` and `from_session` are the tmux session names at the send.
  `from_session` is the session of the pane in `from`. It is absent when `from`
  is not a pane on this server, also when `--from` named somebody else.
- `bytes` is the full length. Text over 256 KB is cut there, and `truncated 1` is
  added. The reader drops a half character at the cut.

`messages/` has mode 0700 and each file 0600. A file is made with mktemp and a
hard link, as a turn file is, so two writers never take one number.

**A number is never used twice.** When the newest message expires, its file stays
with `expired 1` and no text. So the next number is always higher.

## 4. When it is written

**`roost send`** writes the message at the point where the submit is confirmed,
before it waits for the turn to start. So a send with exit 0 or exit 4 (submitted,
but no turn began) has a message. Every other exit has none. A send whose result
is unknown is not in the thread. That is a known gap, and the command's own exit
code and text still report it.

A bare Enter (`roost send TGT ""`) writes nothing.

When `send` learns the turn number, it writes `replies/NNNNNN.message`, which
holds the message's number, beside `sent_by`. It also writes an empty
`messages/NNNNNN.turn`: this message had a turn number once. When `send` sees the
turn fail at once (the badge goes to `error`), it writes only the `.turn` file.

**The fan-out** writes the worker's first prompt with `state none` and
`after_turn 0`, and no side file: the first `working` hook would delete it. With
`--no-prompt` it writes nothing.

**Only for agents.** A message is saved only when a known agent process holds the
receiver's terminal at the send (`scripts/lib/roost-agent-process.sh`). A badge
alone is not enough: an agent that exits can leave its badge on a plain shell.
Text sent to a shell, a log tail or a pager is never saved.

**All of it fails soft.** A message that cannot be saved never fails a send.

Text that a person types into a pane is not a message. Roost does not see it.

## 5. Keep, delete, turn off

- At most the newest 100 messages per pane (`ROOST_RECORD_KEEP`).
- **90 days, also for a live pane.** A prompt can hold a secret that somebody
  pasted, so the age counts for a live pane too, which it does not for replies. A
  `ROOST_RECORD_DAYS` that the user set below 90 lowers it. Its default (30) does
  not, and a higher one does not raise it.
- **What deletes them.** `send`, `fanout` and `thread` remove every expired
  message under `<root>`, for all panes. The first of them that runs more than one
  hour after the last cleanup (`<root>/messages-swept`) does it. If roost is not
  used, an expired file stays until then. `thread` never shows one.
- The cleanup also removes `messages/.tmp.*` files older than one hour. A send
  that was killed can leave one, with the prompt in it.
- The record sweep also looks at `messages/`, so a closed pane's record is not
  removed while it holds a message that is not expired. Its replies stay with it,
  so a thread does not lose its answers first.
- **`roost forget TGT`** removes every record of that stable ID: replies and
  messages, also from before a restore, also for a closed pane by ID or name.
  Today it takes one record and refuses a closed pane's name. A record with no
  `roost_id` is found by the `to` line of its messages. Messages that the pane
  SENT are in the other panes' records and stay. The command says so.
- `roost forget --all` removes every message.
- **Turn it off:** `@roost-save-messages off`, a tmux option for the server or
  for one pane. `send` reads the RECEIVER's value, so one pane that handles
  secrets can be left out whoever writes to it. The message file then has its
  header with `kept 0` and no text, so the thread shows who wrote and when, and
  `prompt not kept`. `ROOST_RECORD_DIR=""` for the sender saves no file at all.

## 6. How a thread is put together

**The ends.** An end is a stable ID, a label, or `human`. A thread goes on after a
restore, because the pane keeps its ID. A sender saved as `pane:%N` is looked up
in the record of pane N under the same `<boot>` as the receiver. With no record
there, it is the label `%N`.

**The entries** of thread A and B are every message between them, and for each
message at most one reply:

| the message | the reply shown | `link` |
|---|---|---|
| has a `.message` side file | that turn's | `exact` |
| `state` is `working` or `blocked` | none: `answer not known` | `none` |
| any other, when every rule for `next` below holds | turn `after_turn + 1` | `next` |
| any other | none | `none` |

`next` covers the first send to a new pane, a fan-out worker, and a turn that
started late. The rules, all inside one record directory:

- The message has no `.turn` file. With one, its turn failed or ended without a
  reply, and the next number belongs to a later turn.
- It is the only message with that `after_turn`, apart from queued ones from the
  same sender. With two, roost cannot tell which one the reply answers, so
  neither gets it.
- The turn has no `.message`. It has no `sent_by`, or its `sent_by` is this
  message's `from`.

It is shown as `next reply`, because a person can have typed something in between.

**Why a queued message gets no reply.** Measured with Claude Code 2.1.358 on
2027-01-01: a message sent during a command was answered by the running turn. A
message sent during plain text was answered by the turn after it. The prompt hook
ran at once in both cases, with the running turn's `prompt_id`. So neither
`after_turn + 1` nor `after_turn + 2` is right, and a wrong one would show another
pane's answer. #452 is the work to close this. A worker that reports
back with `roost send` is in the thread in any case.

A reply and a later `roost send` from B to A are two entries. B said both.

**The order** is by time. Inside one record directory, a message comes before
every reply of a turn above its `after_turn`, and after the reply of every turn
up to it, because `send` saw that turn finished before it pasted. These rules win
over the clock. They do not cross directories, because turn numbers start again
there. Between two directories the order inside one second is not known, and
messages come first where these rules allow it.

## 7. Turns from before this feature

They have `sent_by` and no prompt text. `send` wrote `sent_by` when the turn
started, so the time of that file says when the prompt was sent. Roost shows a
prompt from the receiver's transcript when all of these are true:

- The reply was saved before `<root>/messages-since`. The first `send`, `fanout`
  or `thread` of the new version writes that file, also when saving is off. With
  no such file, nothing is looked up. If `send` cannot write it, that send writes
  no `sent_by` either, so its turn can never look like an old one. With no such
  file, no turn can be told to be old, so none is shown.
- The reply is at most 90 days old, and `@roost-save-messages` is not `off` for
  the server or for the receiver. A closed pane has only the server's value. With
  no server to ask, nothing is looked up.
- The harness is Claude Code or Codex, and the transcript is at most 40 MB.
- **The prompt fits:** exactly one user entry with text was written from 5 seconds
  before to 10 seconds after the `sent_by` file, and it is at most half a second
  after it. A person can submit at the same moment as a send, and the sent text
  then comes into the transcript a little later. So a second prompt just after
  the send means: not known. A prompt that waits for the running turn counts as
  a second one, and is never the one shown. Claude Code writes no user entry for
  it, but a `queue-operation` `enqueue` at the submit and a `queued_command`
  attachment later. An attachment for a task notification does not count, and
  every `enqueue` does. Codex says nothing at the submit: the prompt gets its user
  entry when Codex uses it, which can be just after the reply. So for Codex the
  10 seconds go on to 5 seconds after the reply file, when that is later.
- **The reply fits:** exactly one assistant text in the same transcript equals the
  saved reply and was written at most 2 seconds from the reply file. Only
  newlines at the end do not count. It is below the prompt in the file.

Both are needed. A record names only the pane's newest transcript. After `/clear`,
a short reply such as `Done.` can be there too, after somebody's private prompt.
That prompt is later than `sent_by`, so it does not fit. And the nearest prompt
before a reply is often not the one that started the turn: a person can type
while the agent works. That simple rule was wrong for 116 of 984 turns.

Tool results, meta entries, subagent entries, compaction summaries and the
harness's own rows (`rowSource`, see `scripts/lib/roost-interrupt.py`) are not
user entries here.

It is marked `from transcript`. In every other case the entry says `prompt not
kept`. Nothing found this way is saved.

**Its place.** The prompt of turn N comes after the reply of turn N - 1 and just
before its own, as a message with `after_turn` N - 1 does. Its `link` is `exact`:
`sent_by` is filed under the turn that the prompt started.

**The list** counts an old turn as a message and shows the last saved reply. With
no saved text at all it says `no saved text`, because it did not look.

**A pane from before stable IDs** is an end of its own. Its label is `%N`, and two
servers' panes N are two ends.

**Measured** on every such turn, 2027-01-02: 882 of 916 passed both checks.

## 8. The command

```
roost thread [--session NAME] [--limit N] [--json] [TGT [TGT2]]
```

- No target: one line per thread, newest first: the two names, the number of
  messages, the age, and the start of the newest saved text. The list reads no
  transcript.
- One target: every thread of that pane, merged by time.
- Two targets: that thread.
- `--limit N` counts messages, newest first, 50 by default. Each one brings its
  reply.
- `--session NAME`: the channel. A message is in it when either end was in that
  session at the send. Counts, ages and order use only those messages. Turns from
  before this feature have no saved session. One note on stderr gives their
  number.
- A target is a name, a stable ID, `%N` on the running server, `human`, or a label
  that a saved message has. A pane name wins over a label with the same text.
  Names are never used again, so a closed pane's name is exact.
- Exit 2: no such target, also for a mistyped name. Exit 0 with a note on stderr:
  the target exists and has no messages.

```
swift-otter → brave-heron   14:02
  Read .claude/briefs/part-2.md and follow it.
brave-heron   14:31   turn 3
  DONE. All 12 tests pass.
```

An interrupted or dead turn shows `interrupted` or `died` in place of a reply.

Before text reaches a terminal, these are removed: C0 controls except newline and
tab, DEL, C1 controls (U+0080 to U+009F) and the Unicode direction overrides.
`--json` keeps the text as it was.

The reader is one Python 3 file, `scripts/roost-thread.py`. Reading thousands of
small files in bash forks too much. Roost runs `python3` once to see that it
works, because the macOS stub exists and cannot run. Without it, the command says
so and exits 1. Saving messages needs no Python.

**Speed:** the list takes at most 1 second with 6,000 pane directories and 7,500
turns. Opening a thread reads each transcript that it needs once.

## 9. JSON

With a target:

```json
{"schema":1,"command":"thread","entries":[
  {"kind":"message","id":"1798837326-68579/163/m1","at":1798858925,
   "from":{"id":"p-7ha-81p-3","nick":"swift-otter","label":null,"session":"api"},
   "to":{"id":"p-q4n-rev-7","nick":"brave-heron","label":null,"session":"api"},
   "text":"Read the brief.","source":"saved","bytes":15,"truncated":false,
   "queued":false,"reply":"1798837326-68579/163/t3","link":"exact"},
  {"kind":"reply","id":"1798837326-68579/163/t3","at":1798860660,
   "from":{"id":"p-q4n-rev-7","nick":"brave-heron","label":null,"session":null},
   "to":{"id":"p-7ha-81p-3","nick":"swift-otter","label":null,"session":null},
   "text":"DONE.","turn":3,"outcome":null,
   "answers":"1798837326-68579/163/m1","link":"exact"}]}
```

With no target:

```json
{"schema":1,"command":"thread","threads":[
  {"ends":[{"id":"p-7ha-81p-3","nick":"swift-otter","label":null},
           {"id":"p-q4n-rev-7","nick":"brave-heron","label":null}],
   "messages":12,"last_at":1798860660,"last_text":"DONE."}]}
```

- An ID is `<boot>/<pane number>/` and `m` with the message number, or `t` with the
  turn number. The prompt of a turn from before this feature has `p` with the turn
  number. An ID never names two things, unless `roost forget` removed the record.
- A reply answers one message, and a message has at most one reply.
- `source` is `saved`, `transcript` or `none`. With `none`, `text` is null.
- `bytes` is null for an old turn whose prompt was not found.
- `link` is `exact`, `next` or `none`, as in section 6.
- A label or `human` has `"id":null` and its text in `label`.

## 10. The popup

`prefix t` opens an fzf popup, built as the switcher (`prefix a`) is: threads on
the left, the thread on the right, newest message at the bottom. It replaces
tmux's clock on that key.

- Enter goes to the pane that spoke last: the sender of the newest entry, a reply
  included. If that end is not a live pane on this server, it goes to the other
  one. If neither is, it says so and the popup stays. Only a stable ID finds a
  live pane.
- The preview shows only text that roost saved, and replies. It reads no
  transcript, because it runs at each cursor move. So it does not call an old
  prompt lost: it says `from before roost kept prompts`, and `roost thread` looks
  for it.
- No other pane's text is in a command line. fzf gets a key for each thread: the
  kind of each end with its ID, or with a digest of a label.
- The list does not reload by itself.
- It is read only. You answer with `roost send`.

With no fzf, it says so, as the switcher does.

## 11. Not in this design

- **The reply to a queued message.** Claude's `Stop` carries a `prompt_id`, and
  its transcript says if a queued message went into the running turn
  (`queued_command`) or became a turn of its own. Each other harness must be
  measured first (#452).
- Opening a file that a message names, a time filter, a reply box in the popup,
  and sends with an unknown result (#453).
- Threads for one job with many panes.
- Messages on other machines (#85), and personas.
- The browser view. That is boardwalk's work, on the JSON in section 9.

## 12. Tests

On a private server with fixture agents that run the real `roost-agent-state`:

1. A send from pane A to pane B saves one message with A's ID, both sessions and
   the exact bytes: quotes, newlines, tabs, non-ASCII, a last newline.
2. The first send to a new agent pane, and each fan-out worker, show their reply
   with `link next`. The `working` hook runs in this test.
3. A message to a working pane shows `answer not known`. The running turn's reply
   stays with the message that started it, and is in no other thread.
4. Exits 1, 2, 3, 6 and 8 save nothing. Exit 4 saves one.
5. A turn that ends with no reply does not give its `.message` to the next turn,
   and its message does not take the next turn's reply as `next`. Two messages
   with one `after_turn`, from two senders, get no reply.
6. Text sent to a plain shell is not saved, also when the shell still has the
   badge of an agent that exited.
7. `messages/` is 0700 and files are 0600. 40 sends at once lose none.
8. A full disk or a read-only directory does not fail the send.
9. Message 101 removes message 1. An expired message is not shown. The next send
   to any pane removes it when the last cleanup is over an hour old.
10. After every message of a live pane expires, the next one has a new number,
    and an old turn does not show its text.
11. An abandoned `.tmp.*` file is removed. A closed pane's fresh message survives
    the record sweep.
12. `forget` by name and by ID, for a live, a closed and a restored pane, leaves no
    message in any of its records.
13. `@roost-save-messages off` on the receiver saves no text, whoever sends. Its
    message still counts in the rules for `next`.
14. A thread continues across a restore, in the right order. A prompt sent in the
    same second as the reply it followed comes after that reply, and the order is
    the same however the files are listed.
15. Old turns: a match; `/clear`, then a new prompt with the same reply; text typed
    during the turn; older than 90 days; no `messages-since`; the option `off`;
    each row kind in section 7. Claude Code
    and Codex.
16. A turn from a time when saving was off never shows a prompt.
17. Two panes that move to another session: each channel has only its own
    messages. `--from` with another name saves no wrong session.
18. `pane:%N` finds its own boot's pane, never a later server's pane N.
19. Escape codes, C1 controls and direction overrides do not reach the terminal.
20. A mistyped name exits 2.
21. The speed in section 8, on the development machine. CI checks only that the
    list and the preview open no transcript, and that a thread opens each once.

## 13. Build order

One pull request each, all in one release. `messages-since` starts the 90 days of
section 7, so part 4 is worth little if it ships later.

1. Save, delete and forget messages (sections 3 to 5), and write
   `messages-since` (section 7). History starts to collect.
2. The command and the JSON (sections 6, 8 and 9).
3. The popup and the docs (section 10).
4. Turns from before this feature (section 7).
