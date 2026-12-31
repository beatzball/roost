# Friendly pane names — Plan

Design:     docs/airig/specs/2026-12-29-friendly-names-design.md (agreed
            2026-12-29; decisions D1 to D4 all A)
Repository: the `friendly-names` worktree of this checkout
            (`<roost>/.claude/worktrees/friendly-names`, where `<roost>` is the
            primary checkout). The coordinator writes the absolute path into
            each brief, never into this file
Branch:     worktree-friendly-names
Base:       a3e5781 (origin/main, 2026-12-29). The spec and this plan are the
            first commit on the branch
Oracle:     automated (one optional human-eye check, deferred to the end)
Unattended: no
Push:       no

Six tasks, in order. Each task names the spec sections it builds. The spec
is the authority for what a rule means. This plan says where the code goes
and how each task proves itself.

**Three points where this plan is more exact than the spec.** None of them
changes a rule the owner agreed to.

1. **Name files are created with `ln`, not `noclobber`** (spec §5). Both
   create a file only when it is absent. But `noclobber` creates the file
   first and writes it after, so another process can read it empty for a
   moment. `ln` from a full temporary file makes the file appear whole. Test 8
   (two callers for one ID) needs that.
2. **Test 5 uses 2 adjectives and 1 noun, not 2 and 2** (spec §10). With 2
   and 2, the last free two-word name is one of four, and 32 random tries
   miss it about once in 10,000 runs. With 2 and 1, each last free name is one
   of two, and 32 tries miss it about once in four billion runs. The test still
   shows two-word names, then three-word names, then the end.
3. **`roost whoami --nick` on a pane with no name prints what `roost whoami`
   prints** (the stable ID, or `%N`). So `me="$(roost whoami --nick)"` is always
   an address. The spec does not say what it prints in that case.

## Global constraints

Every task follows these. A brief can add to them, not remove them.

- **Where to work.** Only in the worktree the brief names. Before each commit,
  check `git -C <worktree> rev-parse --abbrev-ref HEAD` prints
  `worktree-friendly-names`. Never `git stash`. Do not push, merge, open a pull
  request or tag. Commit and stop.
- **Tests.** Run only the test files your task changes or names in its Check:
  `bash tests/<file>`. Do not run `bash tests/run.sh`. The full suite runs in
  CI. A test file passes when it prints no `FAIL:` line and exits 0.
- **Test isolation.** Copy the setup block of `tests/test-pane-ids.sh`
  (lines 8 to 16): a `mktemp -d` work directory, a throwaway tmux socket
  under it, and `HOME`, `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, `XDG_STATE_HOME`,
  `COPILOT_HOME`, `CODEX_HOME`, `PI_CODING_AGENT_DIR`, `CLAUDE_SETTINGS`,
  `CLAUDE_CONFIG_DIR`, `OPENCODE_CONFIG_DIR`, `ROOST_SOCKET`, `ROOST_RECORD_DIR`
  and `ROOST_EVENTS` all pointed into it. Never run `tmux kill-server` without
  `-S` naming the test socket. A live roost server on this machine holds real
  agents.
- **Small word lists in tests.** A test that needs known words writes its own
  `adjectives` and `nouns` files into a temp directory and exports
  `ROOST_NAME_WORDS` to that directory. Only the lint test (Task 1) reads the
  shipped lists.
- **bash 3.2.** roost runs on macOS's bash 3.2. Do not use `mapfile`,
  `readarray`, `declare -A`, `local -A`, `${x,,}` or `${x^^}`. Fold case with
  `tr`, as `roost_pane_id_parse` does.
- **Comments are the product** (AGENTS.md §5). When you move a line, move its
  comment. Never shorten or drop a comment. Each new function gets a comment
  that says why it works the way it does.
- **Public repository.** No user names, home paths, competitor product names
  or agent attribution in any file or commit message.
- **Commit message.** Use the subject the task gives. Add a body only if it
  says something the subject does not.

---

### Task 1 — The word lists and their lint test

Spec: §3 (shapes and list rules), §4 (sizes), §10 test 17.

**Files:**
- create `scripts/lib/roost-names/adjectives`
- create `scripts/lib/roost-names/nouns`
- create `tests/test-name-words.sh`

**Depends on:** nothing

**Do:**
1. Write `tests/test-name-words.sh` first. It sources `tests/lib.sh`, unsets
   `ROOST_NAME_WORDS`, and reads the two shipped files. It asserts:
   - `adjectives` has at least 800 lines and `nouns` at least 600, and each
     has at most 65,536 lines (the random draw in Task 2 uses 16-bit values);
   - every line matches `^[a-z]{3,10}$`: no blank line, no space, no
     capital, no digit, and the file ends with a newline;
   - no word is twice in one file;
   - no word is in both files;
   - no word is a roost verb. Get the verbs from the help text:
     `bin/roost help | grep -oE '^ *roost [a-z-]+' | awk '{print $2}'`. Also,
     no word is `p`;
   - no two words in one file are one letter apart: one letter changed
     (`bear`/`boar`, `mild`/`wild`), added or removed (`otter`/`otters`). Do
     this in one `awk` pass, not by comparing every pair. For each word,
     make each key that has one letter deleted, with the position in the key
     (`2:bar` from `bear`). Two words that share such a key differ by one
     changed letter. A word that equals a deleted-letter form of another word
     (without the position) is one letter shorter than it. Print each pair
     that is found, so a failure says which words to change.
2. Run the test and see it fail, because the files do not exist.
3. Write the two lists. One word per line, sorted, lowercase. Follow every rule
   in spec §3, including the ones no script can check:
   - every word is common, and easy to say and to spell;
   - nouns are creatures, real or from stories (`otter`, `heron`,
     `jackalope`). Use plants and places in nature (`cedar`, `fjord`) only to
     make up the size;
   - adjectives are kind or neutral. No words about a body, a mind, a group of
     people, illness or death. Leave out any word you are not sure of.
4. Run the test until it passes. When it reports a one-letter pair, remove one
   of the two words, then add another word to keep the size.

**Check:** `bash tests/test-name-words.sh; echo "exit $?"` prints only `PASS:`
lines, then `exit 0`.
**Commit:** `names: add the word lists for pane names, and their lint`

---

### Task 2 — The name library

Spec: §3 (shape), §4 (draw and the end), §5 (the two files and
`roost_pane_name_for`), §6 (how a name resolves to its ID). §10 tests 5, 6, 8
and 9 at library level, and the shape part of test 12.

**Files:**
- create `scripts/lib/roost-pane-name.sh`
- modify `scripts/lib/roost-pane-id.sh`
- create `tests/test-pane-names.sh`

**Depends on:** Task 1 (the shipped lists are the default)

**Do:**
1. Write `tests/test-pane-names.sh` first, with the assertions in step 4. It
   needs no tmux server. Run it and see it fail.
2. In `scripts/lib/roost-pane-id.sh`, move the state-root rule out of
   `roost_pane_id__bucket` into a new `roost_pane_id__state_root`. It sets
   `ROOST_PANE_ID_STATE_ROOT` to `$XDG_STATE_HOME` when that is an absolute
   path, else `$HOME/.local/state` when `HOME` is absolute, else it fails.
   `roost_pane_id__bucket` calls it and keeps its own comment. At the end of
   the file, source the new library:
   `. "${BASH_SOURCE[0]%/*}/roost-pane-name.sh"`. Then every script that
   sources `roost-pane-id.sh` also has the name functions.
3. In `scripts/lib/roost-pane-name.sh`, write these functions:
   - `roost_pane_name__words` sets `ROOST_PANE_NAME_WORDS_DIR` to
     `$ROOST_NAME_WORDS` when it is set and not empty, else to the
     `roost-names` folder beside this file (`${BASH_SOURCE[0]%/*}/roost-names`).
   - `roost_pane_name__root` sets `ROOST_PANE_NAME_ROOT` to
     `$ROOST_PANE_ID_STATE_ROOT/roost/names`.
   - `roost_pane_name_shape TEXT` returns 0 when TEXT, folded to lowercase, is
     two or three words joined by `-`, each word 3 to 10 letters `a` to `z`,
     and in the three-word form the first two words differ. It sets
     `ROOST_PANE_NAME_TEXT` to the folded text. It reads no file. Fold only
     when TEXT has a capital letter, so the common case starts no process.
   - `roost_pane_name_listed TEXT` returns 0 when every word but the last is
     a line of `adjectives` and the last word is a line of `nouns`
     (`grep -qxF`). TEXT has already passed the shape check.
   - `roost_pane_name_known NAME` returns 0 when the name file exists. The
     name file is `$ROOST_PANE_NAME_ROOT/<first two letters>/<NAME>`.
   - `roost_pane_name_is TEXT` returns 0 when TEXT has a name shape and the
     name is known or listed, in that order. Task 4 uses it for targets and for
     `spawn`. The order keeps the common case to one file check (spec §6,
     "Cost").
   - `roost_pane_name__create PATH LINE` creates PATH holding LINE and a
     newline, only if PATH does not exist. Make the folder (`umask 077`), write
     a temporary file in the same folder, `ln` it to PATH, then remove the
     temporary file. Return 0 when PATH was created, 1 when PATH existed, 2 for
     any other failure. Write in a comment why this is `ln` and not
     `noclobber` (see point 1 at the top of this plan).
   - `roost_pane_name__random N` sets `ROOST_PANE_NAME_RANDOM` to a number from
     0 to N−1, with no bias. Read 2 bytes with `od -An -N2 -tu2 /dev/urandom`.
     Throw away a value that is not below `65536 - 65536 % N`, and read again.
   - `roost_pane_name__draw WORDS` sets `ROOST_PANE_NAME_DRAWN` to a random
     name of 2 or 3 words: random adjectives and a random noun, picked by line
     number. In the three-word form, draw the second adjective again until it
     differs from the first. With fewer than 2 adjectives there are no
     three-word names: return 1.
   - `roost_pane_name_for ID` gives the stable ID its name and sets
     `ROOST_PANE_NICK`. Check ID first with
     `roost_pane_id_parse "$ID" && [ "$ID" = "$ROOST_PANE_ID" ]`. Then follow
     the four steps in spec §5:
     1. If the ID file `$ROOST_PANE_NAME_ROOT/ids/<${ID:2:2}>/<ID>` exists,
        its first line is the name. Return 0. If that line has no name shape,
        return 1, and issue no second name for the ID.
     2. Draw a name and create its name file holding ID. If the name file
        exists, draw again. Draw two-word names for 32 tries, then three-word
        names for 32 more tries.
     3. Create the ID file holding the name.
     4. If the ID file exists already, another process named the ID first.
        Read the ID file and use that name. The name from step 2 is burned.
     When all 64 tries fail, set `ROOST_PANE_NICK=""`, print
     `roost: no free pane names; add words to the lists` on stderr, and return
     1. When a list cannot be read, print
     `roost: cannot read the pane name lists in <dir>` on stderr and return 1.
   - `roost_pane_name_resolve NAME` returns 0 and sets `ROOST_PANE_ID` only when
     the two files agree. The name file's first line is a valid stable ID (it
     passes the `roost_pane_id_parse` check above), and that ID's file holds
     exactly NAME. Otherwise it sets `ROOST_PANE_ID=""` and returns 1.
4. The test asserts these, each with its own temp `ROOST_NAME_WORDS` and its
   own `XDG_STATE_HOME`:
   - **Shape.** `brave-otter`, `Brave-Otter` (folded to `brave-otter`) and
     `quiet-brave-otter` have a name shape. `brave-brave-otter`, `otter`,
     `brave_otter`, `br-otter`, `brave-abcdefghijk` (11 letters),
     `brave-otter2` and `brave-otter-heron-cedar` do not.
   - **Word order** (shape part of test 12). With adjectives `brave quiet` and
     nouns `otter heron`: `brave-otter` and `quiet-brave-otter` are listed.
     `otter-brave` and `map-mockup` are not.
   - **Never twice, and the end** (test 5). With adjectives `brave quiet` and
     the noun `otter`: four new IDs from `roost_pane_id__new` get four
     different names. Two are `brave-otter` and `quiet-otter`, and two are
     `brave-quiet-otter` and `quiet-brave-otter`. A fifth ID returns 1, leaves
     `ROOST_PANE_NICK` empty, and stderr is exactly the line from step 3.
   - **Three words** (test 6). With adjectives `brave quiet` and the noun
     `otter`: create the name files for `brave-otter` and `quiet-otter` by
     hand. The next ID gets `brave-quiet-otter` or `quiet-brave-otter`.
   - **Same ID, same name.** Calling `roost_pane_name_for` twice for one ID
     gives the same name, and `roost_pane_name_resolve` of that name gives the
     ID back.
   - **One ID, two callers** (test 8). With 20 adjectives and 20 nouns: for
     50 fresh IDs, start two background subshells that each call
     `roost_pane_name_for` for the same ID and write the name to a file.
     Each time, both files hold the same name, and that name resolves to the
     ID. Any other name file that holds that ID does not resolve.
   - **A crash between the two files** (test 9). Create the name file for
     `brave-otter` holding an ID X, with no ID file. `brave-otter` does not
     resolve. `roost_pane_name_for X` then gives a different name, and that
     name resolves to X.
   - **Folders.** A name file is under `names/<first two letters>/`, and an ID
     file is under `names/ids/<first two digits>/`, below `XDG_STATE_HOME`.
5. Run `bash tests/test-pane-ids.sh` too. It must still pass, because step 2
   changed `roost_pane_id__bucket`.

**Check:** `bash tests/test-pane-names.sh; echo "exit $?"` and
`bash tests/test-pane-ids.sh; echo "exit $?"` each print only `PASS:` lines,
then `exit 0`.
**Commit:** `names: issue a pane name for a stable ID, once, from two files that agree`

---

### Task 3 — Give each pane its name with its ID

Spec: §5 ("Where the pane option is set", "The record", "Panes from before
this change"). §10 tests 5 (pane part), 7, 10 and 11.

**Files:**
- modify `scripts/lib/roost-pane-id.sh` (`roost_pane_id__stamp`,
  `roost_pane_id_ensure`, `roost_pane_id_move`,
  `roost_pane_id__backfill_record`)
- modify `scripts/lib/roost-record.sh` (`roost_record_identity_pane_id` and
  the comment that lists reserved names, near line 37)
- modify `bin/roost` (the adoption loop at the top of `status`, near line
  6956)
- create `tests/test-pane-name-stamp.sh`

**Depends on:** Task 2

**Do:**
1. Write `tests/test-pane-name-stamp.sh` first, with the assertions in step 7.
   Run it and see it fail.
2. Add `roost_pane_id__nick TMUX_CALL PANE ID`. It makes sure the pane has the
   name of ID, and sets `ROOST_PANE_NICK` to the pane's `@roost-nick`.
   - Read `@roost-nick` with `show-options -pqv`. If it is set, stop.
   - Otherwise call `roost_pane_name_for ID`. If that fails, leave the option
     unset and return 0.
   - Otherwise set the option only while the pane still holds ID, on the
     server's queue:
     `if-shell -F -t PANE '#{==:#{@roost-id},ID}' 'set-option -po -t PANE @roost-nick NICK'`.
     Then read `@roost-nick` back into `ROOST_PANE_NICK`.
   A failure to name a pane never makes the caller fail. The stable ID is the
   contract.
3. In `roost_pane_id__stamp`, call `roost_pane_name_for "$id"` before the tmux
   command. When it gives a name, add
   `; set-option -p -t $pane @roost-nick $nick` after the `@roost-id`
   `set-option -po` in the same `if-shell` command. On tmux 3.6, when
   `set-option -o` fails inside an `if-shell` command list, tmux runs none of
   the commands after it (measured 2026-12-29: `already set: @x`, and the next
   option stayed unset). So the name lands only with its own ID. Write that
   in a comment. After the existing read-back of `@roost-id`, call
   `roost_pane_id__nick` with the ID that the pane now holds. That covers a
   restore of an ID that the pane already had.
4. In `roost_pane_id_ensure`, in the branch for a pane that already has an
   ID: when the existing checks pass, call `roost_pane_id__nick` (ignore its
   status) and return 0. When they fail, return 1 as today. Keep
   `ROOST_PANE_ID_NEW=0` in this branch, so a backfill never forces a shape
   save.
5. In `roost_pane_id_move`, after the loop that reserves `fresh`, call
   `roost_pane_name_for "$fresh"` and `roost_pane_name_for "$id"`. Add the two
   names to the one tmux command: `set-option -p -t $from @roost-nick <fresh
   name>` and `set-option -p -t $to @roost-nick <old name>`. Use
   `set-option -pu` for a pane whose name is empty. The pane that keeps the old
   ID keeps the old name.
6. Records and status:
   - In `roost_pane_id__backfill_record`, after the `roost_id` line, write the
     file `nick` from the pane's `@roost-nick` when the file is missing and the
     option is set.
   - In `roost_record_identity_pane_id`, read `@roost-nick` in the same tmux
     call and write `nick` beside `roost_id` when it has a name shape.
   - Add `nick` to the reserved-names comment in `roost-record.sh`. Say that
     `name` stays the spawn name.
   - In the `status` adoption loop in `bin/roost`, read
     `'#{pane_id}|#{@roost-id}|#{@roost-nick}'` with `IFS='|'`, and call
     `roost_pane_id_ensure` when the ID or the name is empty. Use `|` and not a
     space: a space separator would shift the fields when the ID is empty.
     Update the comment above the loop.
7. The test asserts these:
   - **A new pane.** `roost spawn` (with `ROOST_NO_SHIM=1` and a command such
     as `sleep 300`) gives the pane an `@roost-nick` with a name shape.
     `roost_pane_name_resolve` of it gives the pane's `@roost-id`.
   - **The record.** Report an identity for the pane the way
     `tests/test-identity.sh` does. The pane's record folder then has a `nick`
     file beside `roost_id`, holding the same name as `@roost-nick`.
   - **The end, on panes** (test 5). With adjectives `brave quiet` and the noun
     `otter`: four spawned panes get four different names. The fifth spawn
     exits 0. Its pane has an `@roost-id`, no `@roost-nick`, and the spawn's
     stderr has the line `roost: no free pane names; add words to the lists`
     once.
   - **Two servers** (test 7). Start two tmux servers on two sockets that
     share one `XDG_STATE_HOME`. In two background jobs, one for each server,
     open 40 windows (`new-window -d -P -F '#{pane_id}' 'sleep 300'`) and call
     `roost_pane_id_ensure` on each one. After both jobs end: 80 names, all
     different, and each name resolves to the ID of its own pane.
   - **Two callers, one pane.** On one new pane with no ID, run
     `roost_pane_id_ensure` twice at the same time, 20 times over on 20 panes.
     Each pane ends with one ID and one name, and the name resolves to that ID.
   - **Old panes** (test 10). Reserve a stable ID with
     `roost_pane_id_remember`, then set it on a pane by hand with
     `set-option -p @roost-id`. `roost_pane_id_ensure` gives that pane a name.
     Do the same on a second pane, then run `roost status`: that pane has a
     name too.
   - **Restore** (test 11). Close a named pane. `roost_pane_id_restore` with
     its ID on a new pane gives the new pane the same name.
   - **Move** (test 11). After `roost_pane_id_move` from pane A to pane B, B
     has A's old ID and old name. A has a fresh ID and a new name, and each
     name resolves to its own pane's ID.
8. Run `bash tests/test-pane-ids.sh`, `bash tests/test-pane-id-races.sh` and
   `bash tests/test-revive.sh` too. They cover stamping, restore and move.

**Check:** `bash tests/test-pane-name-stamp.sh`, `bash tests/test-pane-ids.sh`,
`bash tests/test-pane-id-races.sh` and `bash tests/test-revive.sh` each print
only `PASS:` lines and exit 0.
**Commit:** `names: stamp a pane's name with its stable ID, and back it up in the record`

---

### Task 4 — A name is an address

Spec: §6. §10 tests 2, 3, 4, 12 (target part), 13 and 15.

**Files:**
- modify `scripts/lib/roost-pane-id.sh` (`roost_pane_id_target`,
  `roost_pane_id_parse`)
- modify `bin/roost` (`resolve_was`, near line 619; `spawn`, just after
  `reject_bad_name "$name" spawn`, near line 1867)
- create `tests/test-pane-name-address.sh`

**Depends on:** Task 3

**Do:**
1. Write `tests/test-pane-name-address.sh` first, with the assertions in step
   5. Run it and see it fail.
2. `roost_pane_id_target`: keep the colon rule and the `p-` rule, and their
   comment. After them, return the status of `roost_pane_name_is "$1"`.
   Extend the comment: a name is reserved address space like a `p-` ID, for the
   same reason (#268), and the cost order is shape, then the name file, then
   the lists.
3. `roost_pane_id_parse`: set `ROOST_PANE_NAME_INPUT=""` at the top. After the
   `roost_pane_id_target` check, when the input does not start with `p-` or
   `P-`, it is a name. Set `ROOST_PANE_NAME_INPUT` to the folded name
   (`ROOST_PANE_NAME_TEXT`), and return the status of
   `roost_pane_name_resolve "$ROOST_PANE_NAME_TEXT"`. Write in a comment that
   callers which check `[ "$x" = "$ROOST_PANE_ID" ]` still accept only a
   stable ID, because a name never equals its ID.
4. `bin/roost`:
   - In `resolve_was`, when `ROOST_PANE_NAME_INPUT` is set, use the name's
     own messages. When `roost_pane_id_parse` fails, print
     `roost $verb: no pane is called <name>`. When `roost_pane_id_find`
     returns 1, set `RW_STABLE_MISSING=1` as today and print
     `roost $verb: <name> (<stable ID>) has closed`. When it returns 2, print
     `roost $verb: pane name '<raw>' is ambiguous`. Keep the `p-` messages as
     they are. Every caller already exits 2 when `resolve_was` fails.
   - In `spawn`, just after `reject_bad_name "$name" spawn`: when
     `roost_pane_name_is "$name"` returns 0, print
     `roost spawn: <name> looks like a pane name; pick another name for the window`
     on stderr and exit 2.
   - `send --from` needs no change. Its line near 2552 calls
     `roost_pane_id_parse`, which now turns a known name into its stable ID.
     The test proves it.
5. The test uses a temp `ROOST_NAME_WORDS` with at least 10 adjectives and 10
   nouns, among them `bright`, `brave` and `quiet`, and `ferret`, `otter` and
   `heron`. It asserts these:
   - **No fallback** (test 3). Do this first, before any pane gets a name,
     and assert first that `bright-ferret` has no name file. Make a window
     called `bright-ferret` with plain tmux, running `cat > <file>`.
     `roost send bright-ferret hello` exits 2, says
     `no pane is called bright-ferret`, and the file stays empty. A name that
     is not issued (`quiet-heron`) exits 2 the same way.
   - **Every verb** (test 2). Spawn a pane and read its name. `send`, `read`,
     `wait-done` (with a short timeout), `close` and `answer` each give the
     same exit code and the same stdout for the name, for the name in
     capitals, and for the stable ID. For `answer`, use a pane with no dialog;
     its stderr names the same pane for all three. Run `close` last.
   - **Closed pane** (test 4). After the pane closes, `roost send <name> x`
     exits 2 and stderr has `<name> (<stable ID>) has closed`.
     `roost wait-done <name> 1` exits 2.
   - **Word order** (test 12). `roost_pane_id_target` returns 1 for
     `otter-brave` and for `brave-brave-otter`. A plain tmux window called
     `otter-brave` is reached by `roost screen otter-brave` (exit 0).
   - **Spawn names** (test 13). `roost spawn brave-otter 'sleep 300'` exits 2,
     prints the message from step 4, and opens no window.
     `roost spawn map-mockup 'sleep 300'` exits 0.
   - **`--from`** (test 15). `roost send --from <name> <other pane> hi` records
     `pane:<stable ID of the named pane>` as the sender. Read the sidecar
     `replies/NNNNNN.sent_by` in the target's record folder, the way
     `tests/test-pane-id-labels.sh` does. `--from quiet-heron` (not issued) is
     recorded as `quiet-heron`.
6. Run the existing tests for targets and sends too:
   `bash tests/test-pane-ids.sh`, `bash tests/test-pane-id-labels.sh`,
   `bash tests/test-bad-target.sh` and `bash tests/test-send-guard.sh`.

**Check:** `bash tests/test-pane-name-address.sh` and the four files in step 6
each print only `PASS:` lines and exit 0.
**Commit:** `names: reach a pane by its name, with no fallback to a window name`

---

### Task 5 — Show the name

Spec: §4 (`-` and `null` for a pane with no name), §7. §10 tests 1 (JSON
part), 14 and 16.

**Files:**
- modify `bin/roost` (`whoami`, near line 1752; `spawn --json`, near line
  1960; the `status` text format, near line 6996)
- modify `scripts/lib/roost-jsonout.sh` (`roost_jsonout_status`, the list near
  line 570 and the per-pane reread near line 599)
- modify `scripts/roost-switch` (the list format near line 100 and the awk that
  builds `pcol`, near line 175)
- modify `scripts/roost-session-context` (the address, near line 105, and the
  note, near line 202)
- create `tests/test-pane-name-show.sh`

**Depends on:** Task 3. Task 4 is not needed.

**Do:**
1. Write `tests/test-pane-name-show.sh` first, with the assertions in step 3.
   Run it and see it fail.
2. Changes:
   - **`roost status`.** In the text format, after `#{@roost-id}`, show a space
     and `#{@roost-nick}`, or `-` when the pane has an ID and no name. A pane
     with no ID shows as today. The row still starts with the stable ID.
   - **`roost status --json`.** Add `#{@roost-nick}` as the last field of the
     `list-panes` format and raise the field count from 26 to 27. Add the same
     field to the per-pane reread. Each pane object gets `"nick"` as its last
     key: a string, or `null` when empty. Last, because tests and scripts
     match runs of keys such as `"roost_id":"…","role":"…"`. Every other field
     stays as it is.
   - **`roost spawn --json`.** Take `ROOST_PANE_NICK` after
     `roost_pane_id_ensure`, the way `sp_rid` takes `ROOST_PANE_ID`. Add
     `nick z "$sp_nick"` as the last pair of both `roost_jsonout_emit spawn`
     calls.
   - **`roost whoami`.** No change to its plain output. As the second word,
     `--nick` prints `ROOST_PANE_NICK`. When the pane has no name, it prints
     what plain `whoami` prints. `--json` gets `nick` as its last key.
     Update the header line near line 44 to `roost whoami [--nick] [--json]`.
   - **`scripts/roost-switch`.** Add `#{@roost-nick}` as a sixteenth field,
     last, so no other field moves. Write a comment like the one for the
     fifteenth. The pane column becomes `NICK ID %N` when the pane has a name.
     Widen `pl` the same way.
   - **`scripts/roost-session-context`.** After the `whoami` call, read the
     pane's `@roost-nick`. With a name, the note reads
     `This pane is <nick> (<stable ID>, <%N>) — that is your address`, and the
     `roost send` example uses the name. Without a name, it reads as today.
3. The test asserts these:
   - **JSON** (test 1). `roost status --json` has `nick` on each pane, equal to
     its `@roost-nick`. `roost spawn --json` has `nick`, equal to the new
     pane's `@roost-nick`. Parse the JSON the way `tests/test-json-output.sh`
     does.
   - **No name.** With adjectives `brave` and the noun `otter` (one name), the
     second spawned pane has no name. Its `status` row shows `<ID> -`, and its
     `nick` is `null`.
   - **whoami** (test 14). In a named pane, plain `whoami` prints the stable ID
     only, `whoami --nick` prints the name, and `whoami --json` has `nick`. In
     the pane with no name, `whoami --nick` prints the stable ID.
   - **Where it shows** (test 16). `scripts/roost-switch --rows` has the name
     on the pane's row. The note from `scripts/roost-session-context` has
     `This pane is <nick> (<stable ID>, <%N>)`. See how
     `tests/test-session-context.sh` runs that script.
4. Then run the existing tests that check these outputs:
   `bash tests/test-json-output.sh`, `bash tests/test-roost-json.sh`,
   `bash tests/test-pane-ids.sh`, `bash tests/test-session-context.sh`, and
   each file that `grep -l roost-switch tests/*.sh` lists. Where a test pins an
   exact output that now has the new field, add the field to what it expects.
   Never remove an assertion.

**Check:** `bash tests/test-pane-name-show.sh` and every file in step 4 print
only `PASS:` lines and exit 0.
**Commit:** `names: show pane names in status, spawn, whoami, the switcher and the session note`

---

### Task 6 — Skill, docs and changelog

Spec: §7 (the skill and the docs page), §8 (across machines).

**Files:**
- modify `skills/roost/SKILL.md` (lines near 20, 60, 76 and 571)
- modify `site/content/docs/driving-a-fleet.md` (near lines 36, 66, 1280,
  1319 and 1337)
- modify `site/content/docs/persistent-sessions.md` (near line 484)
- modify `README.md` (near line 282)
- modify `CHANGELOG.md` (the `## [Unreleased]` section)

**Depends on:** Tasks 4 and 5

**Do:**
1. Read `site/AGENTS.md` before you change anything under `site/`.
2. `skills/roost/SKILL.md`: say that each pane has a name such as
   `brave-otter`, which works wherever its stable ID works. Change
   `me="$(roost whoami)"` to `me="$(roost whoami --nick)"` at both places, so
   messages say `[from brave-otter]`. Leave `roost fanout new --from
   "$(roost whoami)"` as it is.
3. `driving-a-fleet.md`: in the command list, `roost whoami` gets `--nick`. In
   the paragraph on addresses (near line 66), list names beside stable IDs and
   `%N`. Say that a name is unique on this machine, and that a bare name never
   reaches a window or another machine. Add the row
   `panes[].nick | string or null | the pane's name, such as brave-otter` to
   the status table. Add `nick` as the last key of the `spawn` and `whoami`
   JSON examples, as in the output.
4. `persistent-sessions.md`: after the sentence about `pane-ids/`, say that a
   restored pane keeps its name, and that roost keeps the issued names in
   `names/` beside `pane-ids/`.
5. `README.md`: after the line about `scripts/lib/roost-pane-id.sh`, say that
   names are issued and resolved in `scripts/lib/roost-pane-name.sh`, from the
   word lists in `scripts/lib/roost-names/`.
6. `CHANGELOG.md`, under `## [Unreleased]`:
   - in `### Added`: every pane gets a name such as `brave-otter`. You can use
     it wherever you can use its stable ID. `roost whoami --nick` prints it.
     `status --json`, `spawn --json` and `whoami --json` have `nick`;
   - in `### Changed` (make the heading if it is not there): a bare target of
     two or three words from the name lists, such as `quiet-heron`, is now a
     pane name. It no longer reaches a window with that name. `roost spawn`
     refuses such a name.
7. Run `node site/scripts/check-typography.mjs` and fix what it reports in the
   files you changed.

**Check:** `node site/scripts/check-typography.mjs` exits 0.
`grep -n 'whoami --nick' skills/roost/SKILL.md site/content/docs/driving-a-fleet.md CHANGELOG.md`
shows at least one line in each file.
`bash tests/test-json-output.sh` prints only `PASS:` lines and exits 0 (it
may compare the docs examples with real output).
**Commit:** `docs: pane names in the skill, the docs site, the README and the changelog`

---

## After the tasks — the coordinator

These are not builder tasks.

1. **Whole-branch review.** A flock of two codex panes (`gpt-6.2-sol` and
   `gpt-6.2-astra`, both at `high`) reads `git diff a3e5781...HEAD` against
   the spec. Triage every finding P0 to P3. Fix P0, and P1 when the fix is
   small. File P2 and P3 as issues.
2. **Ubuntu.** Run the five new test files in an Ubuntu container with tmux
   3.4 and dash as `sh`, as CI does. This also checks the claim in Task 3 about
   `set-option -o` and the command list on tmux 3.4.
3. **Pull request.** Only after the owner says to push. CI runs the full
   suite.

## Not in this plan

- `roost://HOST/brave-otter` and `brave-otter@host` (spec §8). The
  cross-machine link (#85) is not built yet. When it is built, a far machine
  resolves a name with the same `roost_pane_id_parse`. This plan only keeps the
  rule that a bare name means this machine. Task 6 writes that rule in the
  docs.
- A name for `roost new NAME` sessions or `roost split -n NAME` labels. The
  spec refuses name shapes only for `spawn`.
- The thread view, personas, choosing or changing a name, and suggestions for
  a name typed wrong (spec §9).

## Deferred checks — one pass at the end

1. **Optional, Task 1.** Read 40 random names and say whether any is unkind,
   hard to say or odd:
   `paste -d- <(shuf -n40 scripts/lib/roost-names/adjectives) <(shuf -n40 scripts/lib/roost-names/nouns)`
   (on macOS without GNU coreutils, use `sort -R | head -40` in place of
   `shuf -n40`). A bad word is removed in a follow-up commit. It is not a
   rewind.
