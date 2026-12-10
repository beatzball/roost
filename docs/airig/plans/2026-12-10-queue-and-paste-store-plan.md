# Queue and paste store (#85 Part 0) — Plan

- **Design** [Cross-machine link, Part 0](../specs/2026-12-10-cross-machine-link-design.md#part-0--queue-and-paste-store)
- **Repository** `.claude/worktrees/cross-machine-design`, relative to the primary checkout
- **Branch** `cross-machine-design` for this plan. Use the implementation worktree and branch in each PR heading below.
- **Base** `e56ee71` for the design branch. Start each implementation PR from the then-current `origin/main`, after the preceding PR lands.
- **Oracle** Instrumented, with one throwaway tmux server, real roost commands and inert panes. The Claude fixture calls generated hooks directly.
- **Unattended** Yes for the tasks below, subject to any later ruling on decisions 7–9.

On 2026-12-10 the owner chose to ship the local queue and paste store before transport. Decisions 2–9 are open. This plan uses the recommended outcomes, reply note and human mailbox from decisions 7–9. Tasks 2.4, 2.5 and 2.7 contain those choices. Keep outcome labels separate from receipt states, the reply note separate from dispatch, and the mailbox separate from pane identity. The transport, peer ledger, switcher and board are later parts.

## Worktree and checks for every task

- Work in the PR's worktree and verify it with `git -C "$worktree" rev-parse --show-toplevel` and `git -C "$worktree" rev-parse --abbrev-ref HEAD`. Use `git -C "$worktree"` for every git command. Make one path-scoped commit per task. The coordinator owns publishing, `VERSION` and `CHANGELOG.md`. Keep existing comments with their code.
- Write the red case first, then show it passes and fails under the named mutation. Revert the mutation before committing. Run the single named test from the worktree root and require its exit 0 and zero FAIL lines. CI runs the full suite. Read `site/AGENTS.md` before editing the existing docs pages and use the site's build check for those edits.
- Use Bash 3.2 and tmux 3.1 as floors. On CI Ubuntu expect Bash plus dash as `sh`, tmux 3.4 and no installed Claude. Use `sha256sum` there and `shasum -a 256` on macOS. Keep shell syntax valid under the file's shebang. Use portable coreutils invocations and the established roost or test helpers for tmux output.
- Source `tests/lib.sh` and the Part 0 fixture from Task 1.1. Clear `ROOST_SOCKET`, `ROOST_HOME`, `ROOST_TMUX`, `ROOST_WIRING_DIR`, `TMUX`, `TMUX_PANE` and `ZDOTDIR` before starting tmux. Redirect `HOME`, `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, `XDG_STATE_HOME`, `XDG_CACHE_HOME`, `CODEX_HOME`, `COPILOT_HOME`, `PI_CODING_AGENT_DIR`, `OPENCODE_CONFIG_DIR`, `CLAUDE_CONFIG_DIR` and the `CLAUDE_SETTINGS` file. Point state overrides at private fixture paths. Export the disposable `ROOST_SOCKET` before starting the server. Confirm the isolation from a pane once. Use only `tmux -S` with a short private socket and clean up that socket. Tests needing the hook's real roost socket check use a socket path ending in `/roost`, as the fixture in `tests/test-session-context.sh:24` does. Keep the installed hook path and live tmux server out of the test.
- For a task marked **Ubuntu**, export a clean snapshot of its worktree to a temp directory and run its one named test file there in an `ubuntu:24.04` container with Bash, tmux, coreutils, procps, Python 3 and the task's existing fixture dependencies. Verify tmux 3.4 and dash as `sh`, with Claude absent. Keep the same environment and socket isolation. The task reports the versions and the test result.

## PR 1 — Private local pastes

**Worktree and branch** `.claude/worktrees/queue-paste` and `worktree-queue-paste`. **References** #85 and #100. Ships a local byte-preserving paste store with an independent CLI.

### Task 1.1 — Publish and verify a paste by its bytes

**Files** `scripts/lib/roost-paste.sh`, `tests/lib-part0.sh`, `tests/test-paste-store.sh`. **Depends on** none.

**Do** Build the fixture using the temporary home wrapper and tmux helpers at `tests/lib.sh:5` and `tests/lib.sh:72` and the canary pattern at `tests/test-install.sh:55`. Let paste-only tests use the fixture's state and home setup without starting tmux. Derive the paste root using the absolute path and fallback rules at `scripts/lib/roost-record.sh:78`. Hash the staged bytes without shell variables, create only a 0700 owned directory and 0600 files, validate the full lowercase SHA-256 before forming a path, and publish a same-directory temporary file with the create-only link used for turns at `scripts/lib/roost-record.sh:545`. If the hard link loses a race, recheck the winner's bytes against the digest. Refuse symlinks and non-regular objects. Verify the bytes before producing output on read, so a corrupt copy emits no partial body.

**Red first** Round-trip binary bytes and trailing line breaks. Race two identical writes and assert one blob. Assert modes and refuse a corrupted blob, symlink and abbreviated ID.

- **Mutation** Skip verification on read. The corrupt-copy test must fail.
- **Check** `bash tests/test-paste-store.sh`. **Ubuntu** coreutils digest and file handling.
- **Commit** `Store local pastes by content hash`.

### Task 1.2 — Cap storage and expire unpinned blobs

**Files** `scripts/lib/roost-paste.sh`, `tests/test-paste-retention.sh`. **Depends on** 1.1.

**Do** Read at most 16 MiB plus one byte into staging and refuse before publishing if oversized. Serialize the duplicate check, expiry, quota check and publication under a private store lock. Reuse owner-checked bounded acquisition and cleanup from `scripts/lib/roost-panelock.sh:272` and `scripts/lib/roost-panelock.sh:330` in a subshell with its own lock state. Check 256 MiB against committed blobs, counting each hash once. Store last-use metadata alongside blobs. Use integer epoch timestamps and the 30-day retention pattern at `scripts/lib/roost-record.sh:113`. Purge expired unpinned blobs on writes, preserve hashes with item pins and return a clear quota error. Seed pin markers directly in this test. Task 2.1 adds the code that publishes them. Stage cleanup must survive an interrupted put. Drive smaller limits and a controlled clock through library arguments in the test.

**Red first** Reject a body one byte over the cap, race two distinct writes for one remaining quota slot, retain an old pinned blob and delete it when released past expiry. A duplicate hash at capacity still succeeds.

- **Mutation** Move the quota check outside the lock. The synchronized quota race must exceed the limit and fail.
- **Check** `bash tests/test-paste-retention.sh`. **Ubuntu** bounded read, locking and quota.
- **Commit** `Bound and prune the local paste store`.

### Task 1.3 — Publish the paste CLI

**Files** `bin/roost`, `site/content/docs/driving-a-fleet.md`, `tests/test-paste-cli.sh`. **Depends on** 1.2.

**Do** Add `roost paste put -` and `roost paste read paste:HASH` using Task 1.1's library and the argument-refusal pattern at `bin/roost:1024`. Put prints exactly the prefixed ID. Read writes the original bytes. Use exit 2 for bad arguments or an invalid hash and exit 1 for missing, corrupt, oversized or unwritable data. Add both commands to the help header in `bin/roost` and to Driving a Fleet's command list and reply section. Document local visibility, limits, retention and the distinction between a paste and a kept turn.

**Red first** Exercise both commands without tmux, including stdin with multiple trailing newlines, bad hash, missing blob, an oversized input and `roost help`.

- **Mutation** Use command substitution for the paste body. The byte comparison must fail.
- **Check** `bash tests/test-paste-cli.sh`.
- **Commit** `Expose local paste put and read`.

## PR 2 — Durable local requests and manual receipts

**Worktree and branch** `.claude/worktrees/local-queue` and `worktree-local-queue`. **References** #85, #52 and #100. Ships request tracking for `send`, a local queue and explicit receipt commands. A recipient can finish an item without an automatic observation.

### Task 2.1 — Allocate identity and append immutable revisions

**Files** `scripts/lib/roost-queue.sh`, `scripts/lib/roost-paste.sh`, `tests/test-queue-store.sh`. **Depends on** 1.2 and PR 1 landing.

**Do** Store a 128-bit random machine ID in the private roost state root using a create-only link. Draw another 128 bits for each item and use `q-<32 hex machine ID>-<32 hex nonce>`. Keep an item directory with fixed-width numbered, schema-1 revision files under `roost/queue/items`. Publish the initial revision last, so a reader ignores a half-created item. Include canonical sender and recipient, kind, time, body reference, delivery evidence, turn and boot, state and result, using a validated fixed field format and private body files. Keep result and receipt metadata independent of the body. The pane record's numbered hard-link loop at `scripts/lib/roost-record.sh:545` is the model. On a collision reload the winning revision and revalidate. Surface hard-link or storage failure. Keep active items until explicit forget and completed items for 30 days. Serialize expiry/forget with publication and retain item tombstones as the design says. Publish a pin keyed by validated item ID under the paste lock before publishing an item revision that cites the blob. Release the pin after a forgotten or expired item ceases to be readable. Recover abandoned staging and pins with the retention rule.

**Red first** Race two creators for the first machine ID and two writers for the same next revision. Kill a writer before publishing revision 1, read during another write, and age completed and active items past 30 days. Assert private paths, final state and pins.

- **Mutation** Replace create-only revision publication with overwrite. The race must lose an observable receipt and fail.
- **Check** `bash tests/test-queue-store.sh`. **Ubuntu** hard links, modes and expiry.
- **Commit** `Persist local queue items and revisions`.

### Task 2.2 — Claim a request before delivery

**Files** `scripts/lib/roost-queue.sh`, `tests/test-queue-claim.sh`. **Depends on** 2.1.

**Do** Add a create-only dispatch claim per item and durable delivery evidence revisions. Follow the mutually exclusive result marker pattern at `scripts/lib/roost-fanout.sh:50`. Keep the claim on a crash, including one after a side effect and before the result revision. A read distinguishes unclaimed, refused, submitted and possibly delivered. An item with an existing claim returns existing evidence or uncertainty. Allow one call only to execute the dispatch path for that item. Expiry or explicit forget must preserve replay refusal while a claim or tombstone is retained.

**Red first** Two workers contest one item using a barrier and a counter as the side effect. Kill the winner after the counter increments and before it reports. A retry returns uncertainty and the counter remains 1.

- **Mutation** Release an abandoned claim on retry. The side effect runs twice and the test must fail.
- **Check** `bash tests/test-queue-claim.sh`. **Ubuntu** process death and file publication.
- **Commit** `Claim each queue dispatch once`.

### Task 2.3 — Read and list local queue items

**Files** `bin/roost`, `scripts/lib/roost-queue.sh`, `site/content/docs/driving-a-fleet.md`, `tests/test-queue-cli.sh`. **Depends on** 2.1.

**Do** Add `roost queue list [--json] [--from SENDER | --to RECIPIENT]`, `roost queue read ID` and `roost queue forget ID`. Resolve caller identity on the actual roost server using the socket guard at `scripts/lib/roost-socket.sh:24`, the caller path in `bin/roost:1745` and the stable-ID parser at `scripts/lib/roost-pane-id.sh:26`. Treat a pane actor as its canonical stable ID. A supplied sender label is display data. Keep the human mailbox actor in a separate matcher reserved for Task 2.7. Follow `scripts/lib/roost-jsonout.sh:276` for schema-first JSON, with item IDs, state/outcome, receipt evidence, turn, result references and counts by state. List and filters do not mutate. Read advances `read` after successful recipient output, while a sender opening its own result leaves the recipient's receipts alone. Forget is explicit and uses 2.1's tombstone and pin cleanup. Pass text as data and emit terminal-safe labels. Add usage to roost help and Driving a Fleet's commands and queue subsection.

**Red first** Seed items for two panes. Assert filtering, JSON and counts. Show list leaves revisions untouched, successful recipient read sets one receipt, and a reader whose output is closed before the write, a different pane or a sender read cannot set it. Force a restore-style stable-ID mapping with the old numeric ID on a different pane.

- **Mutation** Key recipient authorization on `%N` instead of the stable ID. The reuse case must fail.
- **Check** `bash tests/test-queue-cli.sh`. **Ubuntu** pipe failure and stable-ID fixture.
- **Commit** `List and read the local queue`.

### Task 2.4 — Record recipient milestones and completion outcomes

**Files** `bin/roost`, `scripts/lib/roost-queue.sh`, `site/content/docs/driving-a-fleet.md`, `tests/test-queue-receipts.sh`. **Depends on** 2.3.

**Do** Add `queue seen ID`, `queue ack ID`, `queue start ID` and `queue complete ID [--outcome done|declined|failed] [--result TEXT|-]`. Use the authenticated local actor path from 2.3 and the guarded transition plus create-only publication from 2.1. Model the terminal CAS after `scripts/lib/roost-fanout.sh:1043`. Explicit transitions may skip milestones. A later earlier milestone records the actual fact without lowering the displayed state. Completed is terminal. Keep outcome validation in one mapping for decision 7. Commit the result before completing, using a bounded inline result or Task 1.1–1.2's paste storage above 8 KiB. A failed paste write leaves the item open with an error. Add these actions, stdin behavior and outcomes to help and Driving a Fleet. Use exit 2 for malformed input or actor refusal, and exit 1 for a storage or output failure.

**Red first** Race competing completion commands, add an acknowledgement after work begins, and check each outcome and long-result reference. An unrelated actor and a second completion cannot overwrite the first. Verify no fabricated intermediate receipts.

- **Mutation** Unconditionally write a later attempt's completion. The concurrent completion test must fail.
- **Check** `bash tests/test-queue-receipts.sh`.
- **Commit** `Record recipient milestones and results`.

### Task 2.5 — Attach one reply note to an item

**Files** `bin/roost`, `scripts/lib/roost-queue.sh`, `site/content/docs/driving-a-fleet.md`, `tests/test-queue-reply-note.sh`. **Depends on** 2.4.

**Do** Isolate decision 8 in `queue reply ID [TEXT|-]`, a recipient-only attachment using 2.1's create-only revision and 2.4's short-body/paste handling. Surface it to the sender through 2.3's `queue read`. Follow the create-only sidecar write for `sent_by` at `scripts/lib/roost-record.sh:756`. Accept one reply note whether the item is active or completed. A second attempt leaves the first note intact. Keep the original state and result and use no dispatch path. Add the command and its scope to help and Driving a Fleet.

**Red first** Race two attachments against a completed item. The sender can explicitly read the one winner, the state and result are unchanged, and a capture of both panes shows no input.

- **Mutation** Allow the second attachment to replace the first. The race must fail.
- **Check** `bash tests/test-queue-reply-note.sh`.
- **Commit** `Attach one reply note to a queue item`.

### Task 2.6 — Track the normal send path without changing its output

**Files** `bin/roost`, `scripts/lib/roost-queue.sh`, `tests/lib.sh`, `site/content/docs/driving-a-fleet.md`, `tests/test-queue-send.sh`. **Depends on** 2.2 and 2.3.

**Do** After `resolve_was` (`bin/roost:612`) and before any terminal input, pin the target using `scripts/lib/roost-pane-id.sh:96` and `scripts/lib/roost-pane-id.sh:132`, and commit a request to the local queue. Bind delivery to the existing lock at `bin/roost:2920` and its final identity checks. Use 2.2's claim under that lock before the first key or paste. Reuse the exit trap at `bin/roost:2666` without replacing send cleanup. Record delivery evidence from the existing paste/Enter flags and turn watch at `bin/roost:3655`, `bin/roost:4011` and `bin/roost:4090`, so an exit 3 after an Enter and exit 8 can report uncertainty, while exit 4 records a submit with no confirmed turn. Preserve stdout, stderr on prior paths, exit codes and the input bytes, including blank input and long prompts. `--agent-token` only checks eligibility. A failed initial queue write exits 1 before keys. A post-dispatch store failure leaves the claim and must never advertise retry. Store prompt text only where manual pickup needs it. For old canary fixtures, set the queue test root under `ROOST_TEST_HOME` in `tests/lib.sh`, separate from the HOME/XDG paths those tests assert clean. Keep production state selection independent of that test seam. Document the local item, uncertainty and private retention alongside the existing send help, exit codes and privacy paragraph.

**Red first** Use the inert recording pane pattern at `tests/test-send-lock.sh:59`. Send concurrently, block and readdress a pane, exercise 4 and 8, and interrupt after a recorded paste. Compare ordinary and JSON stdout with their existing shapes. A write refusal before claim yields no paste. Existing-fixture canaries remain untouched.

- **Mutation** Move the claim after the initial paste. Killing after paste must leave a replayable item and fail the claim/uncertainty assertions.
- **Check** `bash tests/test-queue-send.sh`. **Ubuntu** tmux 3.4 targeting, guarded input and signals.
- **Commit** `Track requests through the existing send path`.

### Task 2.7 — Add the human mailbox as a separate recipient

**Files** `bin/roost`, `scripts/lib/roost-queue.sh`, `site/content/docs/driving-a-fleet.md`, `tests/test-queue-human.sh`. **Depends on** 2.3, 2.4 and 2.6.

**Do** Isolate decision 9 in an explicit `human` recipient arm that commits to the same queue and returns success without terminal input. Use the own-server guard at `scripts/lib/roost-socket.sh:24` to distinguish an outside-shell human from a pane actor. An agent sender can address the mailbox, but a pane actor cannot act as the recipient through a label or target alias. The outside-shell user lists `queue list --to human` and reads and acts explicitly on an ID. Preserve access to a tmux window named human through an explicit `session:window` target, using `bin/roost:537`. Add the mailbox, commands and target spelling to help and Driving a Fleet.

**Red first** Send to the mailbox with no server, then repeat with a live same-name inert window. The mailbox changes and the pane sees no keys. A qualified window target still reaches the pane. A pane actor cannot acknowledge the mailbox item.

- **Mutation** Resolve the mailbox through the default window target. The no-server and no-keys assertions must fail.
- **Check** `bash tests/test-queue-human.sh`.
- **Commit** `Add an explicit human queue mailbox`.

## PR 3 — Next-prompt notes and proven results

**Worktree and branch** `.claude/worktrees/queue-notes` and `worktree-queue-notes`. **References** #85, #94 and #289. Ships the Claude next-prompt core of #289. Leave #289 open for delivery within a running turn and the other adapters.

### Task 3.1 — Summarize the exact saved turn

**Files** `scripts/lib/roost-queue-observe.sh`, `tests/test-queue-turn-result.sh`. **Depends on** 2.1 and PR 2 landing.

**Do** Add a private result helper for a proven boot, pane and positive turn. Use `roost_record_turn_file` at `scripts/lib/roost-record.sh:216` and `read --turn`'s exact-turn path at `bin/roost:4769` to find the original reply file. Follow `scripts/lib/roost-record.sh:704` for short text and stream long bodies directly from the file. Return a short body or publish a paste above 8 KiB before publishing its ID. Surface missing or pruned records and cap failures without substituting a different turn or screen. Leave the original record available to `roost read --turn` byte for byte. Use Task 2.1's pin handling for a published reference.

**Red first** Save distinct short and long turns, with a newer turn after both. Ask for each exact result, then prune one. Assert the long paste bytes, unchanged full `read --turn`, and no fallback to the newer turn or screen.

- **Mutation** Select the newest reply instead of the requested turn. The exact-turn assertion must fail.
- **Check** `bash tests/test-queue-turn-result.sh`.
- **Commit** `Summarize exact queue turn results`.

### Task 3.2 — Bind an observed turn to one dispatch

**Files** `bin/roost`, `scripts/lib/roost-queue-observe.sh`, `scripts/lib/roost-events.sh`, `tests/test-queue-observe-start.sh`. **Depends on** 2.6.

**Do** Record the server boot, stable ID and pane, evidence of submit, turn baseline and pre-dispatch event watermark under the existing send lock. Reuse `bin/roost:3655`'s baseline and the event cursor format and reader at `scripts/lib/roost-events.sh:1079` and `scripts/lib/roost-events.sh:1205`. Snapshot a complete-line watermark from the current log even when it has no event for the target yet. After the existing submit proof, examine following state events for that boot and pane. Read the fixed control fields emitted by `roost_events_line` at `scripts/lib/roost-events.sh:267` through the cursor reader. Leave free-form event reasons out of correlation. Claim the earliest uniquely bound fresh working occurrence by cursor for this item, using a create-only owner file so two sent requests cannot claim it. Recheck the target identity. Record `acted upon` only if the item can be tied to that occurrence. A queued mid-turn, unnumbered, ambiguous or gap case keeps observation and outcome separate. Use explicit `queue start` if the exact occurrence cannot be established.

**Red first** Seed a previous done/working pair, verify a fast valid send, and then stage two sends, repeated turn numbers, a foreign boot and a pruned cursor. Only the uniquely associated item advances, once.

- **Mutation** Ignore the pre-dispatch watermark. A previous working event must advance the wrong request and fail the test.
- **Check** `bash tests/test-queue-observe-start.sh`. **Ubuntu** event offsets and concurrent sends.
- **Commit** `Bind queue requests to observed turn starts`.

### Task 3.3 — Record proven turn ends without polling a list command

**Files** `bin/roost`, `scripts/lib/roost-events.sh`, `scripts/lib/roost-queue-observe.sh`, `tests/test-queue-observe-end.sh`. **Depends on** 3.1 and 3.2.

**Do** After the existing event publication at `scripts/lib/roost-events.sh:454` and `scripts/lib/roost-events.sh:984`, notify the queue observer if a private active-item index exists for that boot/pane. Invoke the same observer from the send result path for fast turns that finish before send returns. Pass validated event identifiers, reuse the bounded cursor reader and use the exact occurrence claimed in 3.2. Consume events idempotently and use Task 3.1 before committing a result. A proven done can complete the item. Show asking, blocked, error and closed as observations, and record a failed completion only with conclusive evidence for that occurrence. A background-held or interrupted turn and a reused turn number cannot inherit a later result. A shell with no verified task completion remains observable and can be completed explicitly. #360's closed evidence and #75's eventual job result feed the later peer ledger. Keep the event and hook paths best-effort, without a daemon, callbacks into the event writer, or side effects on list. Follow the record-before-state and turn rules at `scripts/lib/roost-events.sh:484` and in the linked turn-over design.

**Red first** Finish a numbered request with a long reply, then repeat the event, end another attempt with no numbered reply and reuse its turn number. Check that blocked, held, error and closed never acquire the later reply, and a past gap stays uncertain. Include a fast turn that ends during send and a queue store write failure that leaves the existing event and badge intact.

- **Mutation** Match result on number alone. The reused-turn test must assign the later reply and fail.
- **Check** `bash tests/test-queue-observe-end.sh`. **Ubuntu** event replay and end-state fixtures.
- **Commit** `Record proven queue completion receipts`.

### Task 3.4 — Queue a note for next-turn or manual pickup

**Files** `bin/roost`, `scripts/lib/roost-queue.sh`, `site/content/docs/driving-a-fleet.md`, `tests/test-queue-note.sh`. **Depends on** 2.3 and PR 2 landing.

**Do** Add `roost queue note TGT [TEXT|-]` with the existing stable-ID lookup at `bin/roost:612` and `scripts/lib/roost-pane-id.sh:96`. Reuse the separate human recipient if Task 2.7 ships. Create an attributed `note` item in `new`. Route it only into the recipient inbox, even while the recipient is blocked or has no hook. Stage newline-safe bytes from stdin and use the store for bodies above 8 KiB. Give plain panes and unhooked recipients explicit `queue list` and `queue read` pickup. Keep an inbox index keyed by stable ID for the next task's empty check. Fill it only after durable publication, with idempotent repair from committed items if needed. Add the command, manual fallback and no-keystroke behavior to help and Driving a Fleet.

**Red first** Note a blocked pane with shell metacharacters and trailing newlines, watch that its screen and captured input stay the same, and read the exact bytes manually by stable ID. Include a mailbox variant if Task 2.7 ships.

- **Mutation** Route a note through `send` when hooks are unavailable. The blocked or unhooked pickup test must fail.
- **Check** `bash tests/test-queue-note.sh`.
- **Commit** `Queue local notes without terminal input`.

### Task 3.5 — Offer notes in Claude's next-prompt hook

**Files** `scripts/roost-agent-state`, `scripts/lib/roost-queue-inbox.sh`, `site/content/docs/driving-a-fleet.md`, `tests/test-queue-note-hook.sh`. **Depends on** 3.4.

**Do** Use the existing `UserPromptSubmit` wiring at `scripts/lib/roost-hooks.sh:228` and the `--prompt-hook` payload read at `scripts/roost-agent-state:1648`. Preserve existing stamps and hook ownership checks. Before offering anything, verify the payload and current stable pane/server and check the entry state before a working stamp can hide a blocked dialog. Outside a valid next-prompt call, return without output or mutation. Leave PostToolUse's fast path alone. Use the inbox presence check, then prepare one JSON `hookSpecificOutput` with `hookEventName` `UserPromptSubmit` and attributed `additionalContext`, using the format precedent at `scripts/roost-session-context:195` and escaping at `scripts/lib/roost-jsonout.sh:165`. Cap context at 8 KiB including attribution. Use a paste ID for a long body, or an item ID and `queue read` when an inline body plus its attribution would exceed the cap. Leave entries beyond the batch cap pending. Make one create-only offer per item using a queue revision, independent of the pane's send lock, so simultaneous prompt hooks cannot both offer it or deadlock an in-flight send. An offer is evidence of attempted delivery. The recipient uses `queue seen` or `queue read` to record seeing it. An offered item remains readable if the hook is interrupted. Keep store and output failures non-blocking. Document the next-prompt path and manual fallback in Driving a Fleet.

**Red first** Invoke the command from generated hook JSON around an inert pane. Assert one attributed context on a real prompt-hook payload, no keys, safe quoting, and no duplicate offer under two concurrent hooks. A blocked dialog, nested foreign caller, malformed payload, tool hook or missing inbox produces no context. Force a writer failure and verify the next prompt stays usable and manual pickup works.

- **Mutation** Remove the pre-stamp blocked check. The blocked fixture must receive context and fail.
- **Check** `bash tests/test-queue-note-hook.sh`. **Ubuntu** generated hook, dash dispatch and no installed Claude.
- **Commit** `Offer pending notes at the next Claude prompt`.

### Task 3.6 — Tell a new session where to find its queue

**Files** `scripts/roost-session-context`, `tests/test-session-context.sh`. **Depends on** 2.3 and 3.5.

**Do** Add one short sentence to the existing SessionStart note explaining `roost queue list --to ID` and `roost queue read ID`. Reuse its validated stable address and existing no-output guard at `scripts/roost-session-context:64` and `scripts/roost-session-context:103`, and keep the generator at `scripts/lib/roost-hooks.sh:209` pointed at the same sibling script. The SessionStart note reads no inbox body and creates no receipts. Use the existing test's guarded named socket, adding the full home and XDG isolation for cases touching the queue.

**Red first** A roost SessionStart payload returns valid JSON with the current stable ID in the queue instruction. Outside roost it stays silent. Compare test queue revisions before and after SessionStart.

- **Mutation** Use the numeric pane handle for the queue instruction. The stable-ID assertion must fail.
- **Check** `bash tests/test-session-context.sh`. **Ubuntu** current hook installation/config fixture without a real harness.
- **Commit** `Point new agent sessions to their local queue`.

## Deferred checks — one human pass after PR 3

1. On a throwaway local fleet, send a request between two panes, find it by stable ID, record read and ack, and check that its exact finished turn supplies the result. Run a second request that ends asking or is blocked and verify that reading the observation leaves the dialog alone.
2. With a Claude session on that same isolated fleet, queue a note while it is idle. Confirm no prompt input or wake occurs. Submit the next ordinary prompt yourself and confirm the note is attributed and appears once, with manual queue pickup still available. Repeat with an open dialog and confirm the note waits.
3. Complete an item with a long reply. Follow the paste ID, compare the fetched bytes with the complete turn, and read a short result without a paste. Check file privacy, the displayed state and the explicit read and expiry diagnostics.
4. From outside tmux, read and acknowledge a human mailbox item and open one reply note. Verify the existing item gains one attachment and another request never appears.
