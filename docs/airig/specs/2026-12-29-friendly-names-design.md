# Friendly pane names

Status: design agreed 2026-12-29, not built.

Every pane gets a name of two words, such as `whispering-jackalope`. You can use
the name wherever you can use a pane's stable ID today:

```sh
roost send whispering-jackalope "finish the review and reply to me when it is done"
roost wait-done whispering-jackalope 900
roost read whispering-jackalope
```

The stable ID (`p-xxx-xxx-x`, #247) stays. It is still the key that restore,
records and the event log use. The name is a second address for the same pane:
one that a person can say, remember and type.

## Decisions (decided by the owner, 2026-12-29)

1. **Names come before the thread view.** A later design adds a view of the
   messages between panes. That view shows names, so names come first.
2. **roost picks a random name for every pane.** The name you give to
   `roost spawn NAME` stays what it is today: the window name and the pane's
   `name` field. A random name is easy to say, and it does not repeat when ten
   panes do the same job.
3. **A name is never used again.** This is the rule for stable IDs too. An old
   name in a log, a brief or a report can never reach a new agent.

The owner also asked how names work across machines. Section 8 answers that.
The owner confirmed it as decision D1 at the end.

---

## 1. Size and oracle

**Build.** A pane name is a new kind of address. The skill, boardwalk, briefs and
scripts will depend on it.

**Oracle: automated.** The tests in section 10 check every rule in sections 3
to 7. No part of this needs a person to look at a screen.

## 2. What exists today

- **Stable IDs** — `scripts/lib/roost-pane-id.sh`. `roost_pane_id__new` makes
  `p-` plus six random digits and a check digit. `roost_pane_id__reserve`
  writes an empty marker file per issued ID under
  `${XDG_STATE_HOME:-$HOME/.local/state}/roost/pane-ids/`, with bash
  `noclobber`, so two tmux servers that share the directory can never issue
  the same ID. A process that dies after it reserves an ID burns that ID.
- **Who gives a pane its ID.** `roost_pane_id_ensure` gives an ID to a pane
  that has none. `bin/roost` calls it from `spawn`, `split`, `whoami` and
  `status`, and `scripts/lib/roost-fanout.sh` calls it too.
  `roost_pane_id_restore` gives a pane a saved ID back; `scripts/lib/roost-restore.sh`
  and `scripts/lib/roost-resume.sh` call it. `roost_pane_id_move` moves an ID
  from one pane to another and gives the first pane a fresh ID;
  `scripts/lib/roost-resume.sh` calls it.
- **Who writes `@roost-id`.** Only two places set the pane option:
  `roost_pane_id__stamp` (used by `ensure` and `restore`) and
  `roost_pane_id_move`, which sets both panes in one tmux command.
- **Reserved address space** — `roost_pane_id_target` says that any target
  that starts with `p-` and has no colon is a stable ID.
  `roost_pane_id_parse` checks it and normalises it into `ROOST_PANE_ID`.
  Such a target is never matched against a tmux window or session name, even
  when it is wrong. This rule exists because a fallback to the active pane once
  sent text to the wrong agent (#268).
- **Where targets are recognised.** Several places call `roost_pane_id_target`
  and `roost_pane_id_parse` before any tmux lookup: `resolve_was` in
  `bin/roost`, the option parser, the guarded paths of `send`, and the
  `--from` label of `send`. After that, `roost_target_tmux` in `bin/roost`
  turns the target into a tmux pane for every verb that takes one.
- **Pane records** — `scripts/lib/roost-record.sh` keeps one directory per
  pane, which outlives the pane. It reserves the file names `name`, `session`,
  `window`, `cwd`, `state`, `harness` and `session_id` for later use.
- **Status** — `roost status --json` gives each pane `id` (`%N`), `roost_id`
  (the stable ID), `name` (the spawn name) and `role`, among other fields.
  Before it lists panes, `status` adopts every pane whose `@roost-id` is
  empty, with `roost_pane_id_ensure`.
- **`roost whoami`** prints the caller's stable ID, or its `%N` when the pane
  has no stable ID. `--json` gives both.
- **The switcher** — `scripts/roost-switch`, opened with `prefix a`, lists
  panes one per row.
- **The session note** — `scripts/roost-session-context` tells an agent at
  start: "This pane is p-xxx-xxx-x (%N) — that is your address".

**How many panes one machine makes.** On the maintainer's machine the issued-ID
set held 6,995 markers on 2026-12-29: 1,028 dated November and 5,967 dated
December. Method: count the files under `pane-ids/` and group them by
modification date. December is about 206 a day, or about 75,000 a year. The
busiest day was 768. Section 4 sizes the word lists from these numbers.

## 3. What a name looks like

A name has exactly one of these two shapes. Nothing else is a name.

- **Two words:** `<adjective>-<noun>`. For example `whispering-jackalope`,
  `brave-otter`, `quiet-heron`.
- **Three words:** `<adjective>-<adjective>-<noun>`, with two different
  adjectives. roost makes these only when the two-word names run out
  (section 4).

So `otter-brave` (the wrong order) and `brave-brave-otter` (one adjective
twice) are not names. They resolve the way any other target does today.

- Each word is lowercase ASCII letters only. No digits, no other characters.
- Input is folded to lowercase, so `Brave-Otter` reaches `brave-otter`.

The word lists are two plain files, one word per line:
`scripts/lib/roost-names/adjectives` and `scripts/lib/roost-names/nouns`.
For tests only, `ROOST_NAME_WORDS` names another directory that holds the two
files, the way `ROOST_RECORD_DIR` points records elsewhere.

Rules for the lists. A lint test (section 10) checks the ones a script can
check.

- Every word is 3 to 10 letters, is common, and is easy to say and to spell.
- No word is in both lists.
- No two words in one list sound the same or differ by one letter
  (`bear`/`boar`, `mild`/`wild`).
- No word is a roost verb (`send`, `read`, `wait`, `spawn` and the others in
  `roost help`), and no word is `p`.
- Nouns are creatures, real or from stories (`otter`, `heron`, `jackalope`).
  If the list cannot reach its size with creatures alone, plants and places
  in nature (`cedar`, `fjord`) can make up the rest.
- Adjectives are kind or neutral. No words about a body, a mind, a group of
  people, illness or death. A person reads these names all day, and an agent
  writes them in messages that other people can see.

## 4. How many names, and what happens when they run out

The lists hold **at least 800 adjectives and 600 nouns**: 480,000 two-word
names. At December's rate one machine uses half of them in about three years.

To pick a two-word name, roost picks one adjective and one noun at random, with
`/dev/urandom` as `roost_pane_id__new` does. It must not favour some words over
others: when a list's size is not a power of two, it throws away a random value
that is too big and draws again. Then it tries to reserve the name
(section 5). If the name was issued before, it draws again.

- **After 32 failed tries**, roost picks three-word names the same way, for up
  to 32 more tries. With half of the two-word names used, 32 failures in a row
  happen about once in four billion picks. So three-word names start only when
  the two-word names are nearly all used.
- **If those 32 tries fail too**, the pane gets no name. It still gets its
  stable ID, and every command that takes the stable ID works as before.
  `status` shows `-` for its name, and `nick` is `null` in JSON. roost prints
  one line on stderr: `roost: no free pane names; add words to the lists`.

## 5. Issuing a name

**The rule:** a name belongs to a stable ID only when two files agree. The
name file says the ID, and the ID file says the name.

- **The name file:**
  `${XDG_STATE_HOME:-$HOME/.local/state}/roost/names/<first two letters>/<name>`.
  One line: the stable ID.
- **The ID file:**
  `${XDG_STATE_HOME:-$HOME/.local/state}/roost/names/ids/<first two digits>/<stable ID>`.
  One line: the name.

Both are created with `noclobber`, the way an ID marker is, so two tmux servers
that share the state directory can never write either one twice.

**How a stable ID gets its name** (a new function, `roost_pane_name_for ID`):

1. If the ID file exists, the name in it is the name. Stop.
2. Draw a name (section 4) and create its name file, holding the ID. If the
   name file exists already, the name was issued before: draw again.
3. Create the ID file, holding the name from step 2.
4. If step 3 fails because the ID file exists, another process gave this ID a
   name first. Use the name in the ID file. The name from step 2 is burned.

A burned name has a name file but no ID file that agrees with it. That happens
when two processes give one ID a name at the same moment (step 4), or when a
process dies between steps 2 and 3. A burned name is never issued again,
because its name file exists. It never reaches a pane either, because the
resolver checks both files (section 6). The next call for that ID simply does
step 1 or issues a new name.

**Where the pane option is set.** The name follows the ID: it is set wherever
`@roost-id` is set, and from the same tmux command, so the two never disagree.

- `roost_pane_id__stamp` sets `@roost-nick` beside `@roost-id`. This covers
  `ensure` and `restore`, so a restored pane gets its name back with its ID.
- `roost_pane_id_move` sets `@roost-nick` on both panes in its one tmux
  command. The pane that keeps the old ID keeps the old name. The pane that
  gets a fresh ID gets a name for that fresh ID, issued before the command.

**The record.** The name also goes into the pane's record as the file `nick`
(a new reserved name; `name` stays reserved for the spawn name), so the name
outlives the pane.

**Panes from before this change.** `roost_pane_id_ensure` gives a name to a
pane that has a stable ID but no `@roost-nick`. `status` adopts a pane when
either `@roost-id` or `@roost-nick` is empty, so the first `status` after an
upgrade shows a name on every row.

## 6. Using a name as an address

Names become stable IDs in the two functions that already recognise stable
IDs. Every place that calls them before a tmux lookup (section 2) then sees the
stable ID, with no change of its own.

- `roost_pane_id_target` returns true for a target with no colon that has a
  name shape from section 3. So a name is reserved address space, like a `p-`
  ID: it is never matched against a tmux window or session name.
- `roost_pane_id_parse` turns a name into its stable ID in `ROOST_PANE_ID`, but
  only when the name file and the ID file agree (section 5). Then everything
  goes on as it does for that stable ID today, including the identity check
  before every key that `send` types.
- **Unknown name.** `roost_pane_id_parse` fails, and the caller refuses with
  exit 2: `no pane is called brave-otter`. This holds for a name that was
  never issued and for a burned one.
- **A name whose pane has closed.** The files agree, but no live pane has that
  stable ID. The caller refuses with exit 2:
  `brave-otter (p-xxx-xxx-x) has closed`.
- **Cost.** To decide whether a target is a name, roost first checks the shape,
  then reads the name file. It reads the word lists only when there is no name
  file, to choose between "unknown name" and "not a name at all". So the
  common case costs one file read.
- A target such as `map-mockup`, where a word is not in the lists, is not a
  name. It resolves the way it does today.
- **`--from`.** `send --from brave-otter` records the sender as
  `pane:<stable ID>`, the way a `p-` label is recorded today. A `--from` label
  that is not a known name is kept as it is, as today.
- `roost spawn NAME` refuses a NAME that has a name shape, with exit 2:
  `brave-otter looks like a pane name; pick another name for the window`.
  Without this, a window called `brave-otter` could never be reached by its
  own name.

## 7. Where names show

| Place | What changes |
|---|---|
| `roost status` | the name appears beside the stable ID on each row |
| `roost status --json` | new pane field `nick`; every field that exists stays the same |
| `roost spawn --json` | new field `nick`. `roost split` prints the new pane as it does today; it has no JSON output to change |
| `roost whoami` | prints what it prints today. New `roost whoami --nick` prints the name. `--json` gets a `nick` field |
| `scripts/roost-switch` (`prefix a`) | the name on each row |
| `scripts/roost-session-context` | "This pane is whispering-jackalope (p-xxx-xxx-x, %N) — that is your address" |
| the roost skill | `me="$(roost whoami --nick)"`, so messages say `[from whispering-jackalope]` |
| `site/content/docs/driving-a-fleet.md` | where it explains addresses, it lists names next to stable IDs and `%N` |

`roost whoami` keeps its output because scripts may check it for the `p-`
shape, or keep it as a key. The owner chose this as decision D2.

## 8. Across machines

The cross-machine link (#85) gives each machine its own machine ID and
advertised peer name, and writes a pane on another machine as
`roost://HOST/<target>`. Stable IDs are issued per machine. Names follow the
same rule:

- **A name is unique on one machine, not across machines.** Each machine has
  its own issued-name set. Two machines can each have a `brave-otter`.
- **A bare name always means this machine.** roost never looks for a bare name
  on another machine. A pane on another machine is
  `roost://HOST/brave-otter`, and the far machine resolves the name the way
  section 6 says.
- **Wherever roost shows a pane from another machine, it shows the host too:**
  `brave-otter@studio`, where `studio` is the peer name from #85. In JSON it is
  the qualified `address` that #85 adds.

Why not names that are unique across all machines: that needs either a shared
service that hands out names, which #85 rules out, or a machine part inside
every name, which makes every name longer for a case most panes never meet.
With 480,000 names and tens of thousands used on each busy machine, two
machines will share many names. So a remote name must carry its host.

The owner confirmed this as decision D1.

## 9. Not in this design

- The thread view of messages between panes. It is the next design. This one
  gives it names to show.
- Personas. A later design can give a noun a voice or a look. The word lists
  are plain files, so they can grow extra columns then.
- Choosing your own name for a pane, or renaming one.
- Suggesting the nearest name when a name is typed wrong.

## 10. Tests

All of these run in `tests/`, on a throwaway tmux server, with `HOME` and
`XDG_STATE_HOME` pointed at temp directories as `tests/lib.sh` does. Tests that
need small lists set `ROOST_NAME_WORDS` to a temp directory.

1. **Shape.** A new pane from `spawn` gets a name of a section 3 shape, on
   `@roost-nick`, in `status --json` and in `spawn --json`.
2. **Every verb.** `send`, `read`, `wait-done`, `close` and `answer` reach the
   pane by its name, and by the name in capitals.
3. **No fallback.** An unknown name exits 2 and types nothing. A window called
   `bright-ferret` (made with plain tmux, since `spawn` refuses it) is not
   reached by the target `bright-ferret`.
4. **Closed pane.** A name whose pane has closed exits 2 and names the stable
   ID.
5. **Never twice, and the end.** With lists of 2 adjectives and 2 nouns there
   are 4 two-word names and 4 three-word names. Eight new panes get eight
   different names. The ninth pane gets its stable ID, no name, and the
   stderr line from section 4.
6. **Three words.** With lists of 2 adjectives and 1 noun, reserve both
   two-word names first. The next pane gets one of the two three-word names.
7. **Two servers.** Two tmux servers that share one state directory start 40
   panes each at the same time, with no name issued twice. This is the shape
   of the stable-ID test.
8. **One ID, two callers.** Two processes run `roost_pane_name_for` for the
   same ID at the same time, many times over. Both always get the same name,
   and the other drawn name is burned.
9. **A crash between the two files.** Create a name file with no ID file. The
   resolver refuses that name as unknown, and the next call for the ID issues
   a different name.
10. **Old panes.** A pane with a stable ID and no `@roost-nick` gets a name
    from `roost_pane_id_ensure`, and from the first `status`.
11. **Restore and resume.** A restored pane keeps its name. After
    `roost_pane_id_move`, the pane with the old ID has the old name, and the
    pane with the fresh ID has a new name.
12. **Word order.** `otter-brave` and `brave-brave-otter` resolve as ordinary
    targets, not as names.
13. **Spawn names.** `spawn brave-otter` exits 2. `spawn map-mockup` works as
    it does today.
14. **whoami.** `whoami` prints exactly what it printed before;
    `whoami --nick` prints the name; `whoami --json` has `nick`.
15. **`--from`.** `send --from brave-otter` records `pane:<stable ID>` as the
    sender.
16. **Where it shows.** The switcher's rows (`scripts/roost-switch --rows`) and
    the session note from `scripts/roost-session-context` contain the name.
17. **The lists.** A lint test checks sizes, letters only, 3–10 letters, no
    duplicates, no word in both lists, no roost verb, and no pair of words in
    one list that differ by one letter.

## Decisions for the owner (agreed 2026-12-29)

The owner agreed to the spec and chose option A each time.

**D1. Names across machines** (section 8). **Chosen: A.**
- **A (chosen):** unique on one machine. A remote pane is
  `roost://HOST/name` and shows as `name@host`. Nothing needs to talk to other
  machines.
- **B:** unique on all machines. Needs a shared service that hands out names,
  or a machine part in every name.

**D2. What `roost whoami` prints** (section 7). **Chosen: A.**
- **A (chosen):** the same as today, the stable ID. Add
  `roost whoami --nick`. No script breaks.
- **B:** the name. Shorter for agents, but a script that checks for the `p-`
  shape, or keeps the output as a key, breaks.

**D3. The field name.** **Chosen: `nick`**, for `@roost-nick`, the JSON
field and the record file. `name` and `role` are already used.

**D4. Which panes get a name.** **Chosen: every pane**, the same as stable
IDs. The other way was only agent panes. That uses fewer names, but a shell
pane that later starts an agent would get its name late.
