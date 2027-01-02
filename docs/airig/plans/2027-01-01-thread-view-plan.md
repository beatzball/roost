# Thread view — Plan

Design:     docs/airig/specs/2027-01-01-thread-view-design.md (agreed 2027-01-01;
            the owner approved this plan the same day and set 90 days)
Repository: the worktree that the brief names, under `<roost>/.claude/worktrees/`.
            The coordinator writes the absolute path into each brief, never here
Branch:     part 1 `thread-save`, part 2 `thread-read`, part 3 `thread-old`,
            part 4 `thread-popup`. Each starts from `origin/main` after the part
            before it is merged
Base:       b564a3a (0.21.0). The spec and this plan are the first commits of
            part 1
Oracle:     automated (one human-eye check, at the end)
Unattended: no
Push:       after-review

Nine tasks in four parts. One part is one pull request. The spec is the authority
for what a rule means. This plan says where the code goes and how each task
proves itself.

**Four points where this plan is more exact than the spec.** None changes a rule
that the owner agreed to.

1. **Old turns are part 3 and the popup is part 4** (spec §13 has them the other
   way round). Old turns are worth less each day after part 1 is installed.
2. **The fan-out does not check for an agent process** (spec §4). Its worker
   starts at that moment, so the process may not be there yet. `fanout add` was
   told to start an agent with a brief, and that is proof enough.
3. **`messages-since` and the cleanup also run when saving is off** for the
   receiver. Only the text is left out.
4. **No part changes `VERSION`.** The release is cut after part 4, so that all four
   parts ship together (spec §13).

## Global constraints

Every task follows these. A brief can add to them, not remove them.

- **Where to work.** Only in the worktree the brief names. Before each commit,
  check `git -C <worktree> rev-parse --abbrev-ref HEAD` prints the part's branch.
  Never `git stash`. Commit and stop: no push, merge, pull request or tag.
- **Tests.** Write the test first and see it fail. Run only the test files that
  your task names: `bash tests/<file>`. Never `bash tests/run.sh`; the full suite
  runs in CI. A file passes when it exits 0 and prints no `FAIL:` line.
- **Test isolation.** Copy the setup of `tests/test-pane-ids.sh` (lines 8 to 16):
  a `mktemp -d` directory, a tmux socket in it, and every home and state variable
  pointed into it. `tests/lib.sh` turns records off with `ROOST_RECORD_DIR=""`, so
  set it to a directory in your test. Never `tmux kill-server` without `-S` and
  the test socket: this machine has a live roost server with real agents.
- **Fixture agents.** `tests/fixtures/turn-agent.sh` runs the real
  `scripts/roost-agent-state`. Roost saves a message only when a known agent
  process holds the terminal, so the fixture must run under an agent's name.
  `tests/test-shape-resume.sh` shows how to build a stand-in named `claude`.
- **Never read real messages.** `~/.local/state/roost/panes` and the agents'
  transcripts belong to the owner. Use fixtures only.
- **bash 3.2.** No `mapfile`, `declare -A`, `${x,,}` and no expansion of an empty
  array under `set -u`.
- **Python.** Python 3 standard library only. Run it with `python3 -I`.
- **Comments are the product** (AGENTS.md §5). When you move a line, move its
  comment. Each new function says why it works the way it does.
- **Public repository.** No user names, home paths, competitor names or agent
  attribution in any file or commit message.
- **Docs.** `CHANGELOG.md` and `site/content/docs/changelog.md` stay the same text.

---

## Part 1 — Save, delete and forget (`thread-save`)

### Task 1 — The message store

Spec §3, §5 (limits and cleanup).

**Files:** create `scripts/lib/roost-message.sh`, `tests/test-messages.sh`; modify
`scripts/lib/roost-record.sh` (`roost_record_sweep`).
**Depends on:** nothing

**Do:**
1. `roost_message_put DIR SOCKET` with the header values and the text: call
   `roost_record_ensure`, make `messages/` 0700, write a mktemp file, and link it to
   the next number, as `roost_record_append` does. Set `ROOST_MESSAGE_N`.
2. Cut text over 256 KB at that byte and add `truncated 1`. `bytes` is the full
   length. Pass the text to `printf` only, never to a command's arguments.
3. Keep the newest 100 (`roost_record_keep`).
4. `roost_message_mark_turn DIR N` writes the empty `messages/NNNNNN.turn`.
5. `roost_message_since` writes `<root>/messages-since` once, with a link, so that
   the first writer wins. It returns 1 when the file is missing and cannot be
   written.
6. `roost_message_clean`: when `<root>/messages-swept` is over one hour old or
   missing, remove every message older than 90 days, or than `ROOST_RECORD_DAYS`
   when the user set it below 90 (its default of 30 does not count), its `.turn` file, and every `messages/.tmp.*` older
   than one hour. Use `find -mmin`. The highest number in a directory is not
   removed: replace it with its header plus `expired 1`, written to a temp file and
   renamed.
7. `roost_record_sweep` keeps a record that has a message which is not expired.

**Check:** `bash tests/test-messages.sh` passes with spec tests 7, 8, 10 and 11, the
limit of 100, the cut at 256 KB, `ROOST_RECORD_DAYS` unset, 1 and 200, and a cleanup
that does not run twice in one hour. `bash tests/test-reply-record.sh` still passes.
**Commit:** `messages: a store for the prompts roost sends (#451)`

### Task 2 — `roost send` saves each message

Spec §4, §5 (turn it off).

**Files:** modify `bin/roost` (`send)`), `tmux/roost.conf` (say that the option
exists), `tests/test-messages.sh`.
**Depends on:** Task 1

**Do:**
1. Work out `after_turn` and the record directory for EVERY receiver, in
   `send_turn_baseline`. Today it does so only when `turn_watch` is 1. Do not change
   what is watched, and do not read `@roost-reply` for the other states.
2. Give the receiver a stable ID with `roost_pane_id_ensure`. Read both session
   names. `from_session` comes from the pane that `from` names, not from
   `$TMUX_PANE`.
3. Check that a known agent process holds the terminal
   (`scripts/lib/roost-agent-process.sh`, `roost_close_harness`). No such process: save
   nothing.
4. Call `roost_message_since` before the paste. If it fails, this send writes no
   `sent_by`.
5. Save the message after the `pending` check that follows the Enter loop, and
   before the turn watch. With `@roost-save-messages off` on the receiver (pane,
   then server), write the header with `kept 0` and no text.
6. When the turn number is known, write `replies/NNNNNN.message` beside `sent_by`,
   and the `.turn` file. When `turn_errored` is 1, write only the `.turn` file.
7. Run `roost_message_clean` last. Nothing here can change the exit code or the
   output of `send`.

**Check:** `bash tests/test-messages.sh` passes with spec tests 1, 4, 5 (the files),
6, 13 and 17 (the sessions). `bash tests/test-send-input.sh`,
`bash tests/test-send-expect.sh` and `bash tests/test-json-output.sh` still pass with
no change to them.
**Commit:** `send: keep the text of each prompt, for 90 days (#451)`

### Task 3 — The fan-out, `forget`, and the docs

Spec §4 (fan-out), §5 (forget).

**Files:** modify `scripts/lib/roost-fanout.sh` (after the `sent_by` write),
`bin/roost` (`forget)` and its help), `tests/test-fanout.sh`,
`tests/test-messages.sh`, `docs/known-gaps.md`, `site/content/docs/driving-a-fleet.md`,
both changelogs.
**Depends on:** Task 2

**Do:**
1. `fanout add` saves the worker's brief with `state none` and `after_turn 0`. With
   `--no-prompt` it saves nothing. It also runs the cleanup.
2. `forget TGT` finds every record of the pane: by `roost_id`, and by the `to` line
   of its messages when a record has no `roost_id`. It removes each one.
3. `forget` takes a closed pane's stable ID or name. Look up the name in the name
   registry (`scripts/lib/roost-pane-name.sh`). A name or ID that was never issued
   still exits 2.
4. It prints how many records it removed, and that messages which the pane sent to
   others stay.
5. `forget --all` also removes `messages-since` and `messages-swept`, and writes
   `messages-since` again at once, so that forgotten turns are never looked up.
6. Docs: what is saved, where, for how long, `@roost-save-messages off`, `forget`.
   Known gaps: a send with an unknown result is not saved (#453).

**Check:** `bash tests/test-messages.sh` passes with spec test 12, with the
fan-out's brief and `--no-prompt`, and `forget` on a mistyped name exits 2 and
removes nothing. `bash tests/test-fanout.sh` and `bash tests/test-pane-name-address.sh`
pass.
**Commit:** `forget: remove a pane's messages too, also after it closed (#451)`

---

## Part 2 — Read (`thread-read`)

### Task 4 — The reader: entries, links and order

Spec §6, §9.

**Files:** create `scripts/roost-thread.py`, `tests/test-thread.py`,
`tests/fixtures/thread/` (made-up records).
**Depends on:** Task 1 (the file format)

**Do:**
1. Read every record under a root given as an argument. Skip a damaged file and go
   on. Never show an expired message, also when its file is still there.
2. Build the entries with the link table and all the rules for `next` in spec §6.
   Write each rule as its own small function.
3. Order them as spec §6 says, inside one record directory and between two.
4. Print the two JSON shapes of spec §9.
5. Look up `pane:%N` under the receiver's own `<boot>`.

**Check:** `python3 -I tests/test-thread.py` passes, and `tests/test-thread.sh` (Task
5) runs it in CI. It covers spec tests 2, 3, 5, 14, 17 and 18 on fixtures, each
table row in §6, and two senders with one `after_turn`.
**Commit:** `thread: join messages and replies into threads (#451)`

### Task 5 — `roost thread`

Spec §8.

**Files:** modify `bin/roost` (a `thread)` case and the help), create
`tests/test-thread.sh`; modify `site/content/docs/driving-a-fleet.md`,
`skills/roost/SKILL.md` (two lines at most, see #440), both changelogs.
**Depends on:** Tasks 2, 3 and 4

**Do:**
1. Resolve each target in bash, as the other commands do: a name, a stable ID,
   `%N`, `human`, or a label that a saved message has. No match exits 2.
2. Run `python3 -I -c ''` once. If it fails, say that Python 3 is needed and exit 1.
3. Add `--session`, `--limit` and `--json`. Print the list and the thread as in
   spec §8.
4. Remove C0 (not newline or tab), DEL, C1 and the direction overrides from text
   for a person.
5. Call the cleanup from Task 1.

**Check:** `bash tests/test-thread.sh` passes: a real exchange between two fixture
agents, a fan-out worker, a queued message, `--session`, `--limit 1`, spec tests 19
and 20, and a stand-in `python3` that fails. It counts opened files with a fixture
of 6,000 records and checks that the list opens no transcript. The report gives the
time of that list on the development machine; it must be at most 1 second.
**Commit:** `roost thread: read the messages between panes (#451)`

---

## Part 3 — Turns from before (`thread-old`)

### Task 6 — Read one prompt from a transcript

Spec §7.

**Files:** create `scripts/roost_thread_old.py`, `tests/fixtures/thread/old/`
(made-up Claude Code and Codex transcripts); modify `tests/test-thread.py`.
**Depends on:** Task 4

**Do:**
1. Read user and assistant entries with their times. Leave out each row kind that
   spec §7 names. `scripts/lib/roost-interrupt.py` has the rules for Claude's rows.
2. Return a prompt only when the prompt check and the reply check both pass.
3. Skip a file over 40 MB. Skip a line that is not JSON.

**Check:** `python3 -I tests/test-thread.py` passes with every case of spec test 15
that is about a transcript.
**Commit:** `thread: find an old prompt in the transcript (#451)`

### Task 7 — Use it in `roost thread`

Spec §7 (the cutoff, the age and the option).

**Files:** modify `scripts/roost-thread.py`, `bin/roost` (`thread)`),
`tests/test-thread.sh`, `docs/known-gaps.md`, the docs page, both changelogs.
**Depends on:** Tasks 5 and 6

**Do:**
1. Look up a turn only when it has `sent_by`, has no message, ended before
   `messages-since`, and is at most 90 days old. No `messages-since`: look up
   nothing.
2. Look up nothing when `@roost-save-messages` is `off` for the server or for the
   receiver.
3. Read each transcript once per call. The list reads none.
4. Mark the entry `from transcript`, with `"source":"transcript"` and its `p` ID.

**Check:** `bash tests/test-thread.sh` passes with the rest of spec test 15 and with
16. The coordinator then counts matches on the owner's machine, and prints only the
counts: at least 95% of the turns must match.
**Commit:** `thread: show prompts from before this feature (#451)`

---

## Part 4 — The popup (`thread-popup`)

### Task 8 — `prefix t`

Spec §10.

**Files:** create `scripts/roost-threads`, `tests/test-thread-popup.sh`; modify
`tmux/roost.conf`.
**Depends on:** Task 5

**Do:**
1. Build it as `scripts/roost-switch` is built: the same socket rules,
   `scripts/lib/roost-fzf.sh`, and helper modes `--rows` and `--preview`.
2. The preview never reads a transcript and never runs the cleanup.
3. Enter goes to the pane that spoke last, or to the other end when that one is not
   live. With neither live, it says so and stays open.
4. With no fzf, print what the switcher prints.

**Check:** `bash tests/test-thread-popup.sh` passes on `--rows`, `--preview` and the
choice of pane for each case in step 3. `bash tests/test-switcher.sh` still passes.
**Commit:** `prefix t: a popup of the threads between panes (#451)`

### Task 9 — Docs for the whole feature

**Files:** modify `site/content/docs/using-roost.md` (keys),
`site/content/docs/driving-a-fleet.md`, `README.md`, both changelogs.
**Depends on:** Tasks 7 and 8

**Do:**
1. One section, "Read what your agents said to each other": the command, the popup,
   what is saved and for how long, and how to turn it off.
2. Add `prefix t` wherever the keys are listed.

**Check:** `pnpm -C site build` exits 0. `grep -rn "prefix t"` finds the key in
`README.md` and `using-roost.md`.
**Commit:** `docs: read what your agents said to each other (#451)`

---

## Deferred checks — one pass at the end

1. Task 8 — press `prefix t` in the live roost. Read one real thread. Check that the
   text is easy to read, that the newest message is at the bottom, and that Enter
   goes to the right pane.

## How each part is reviewed and merged

1. One builder pane per part. A builder that cannot commit leaves the commit to the
   coordinator.
2. The coordinator runs the part's tests, then tries it with real Claude Code, Codex
   and Antigravity panes on a private roost server.
3. A flock: the standard jury and one Antigravity reviewer. Fable joins once, for
   part 4, and reads all four parts.
4. P0 and P1 are fixed. P2 and P3 get an issue.
5. Push, open the pull request, wait for green tests, and merge with a squash. Then
   watch the run on `main`.
6. After part 4: one pull request for the release.
