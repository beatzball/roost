# Spawn into a worktree (#40), then fan-out (#288) — design

Status: **draft for the user, 2026-12-01. Nothing here is built.** Eight
questions are open; they are all in §0, numbered, each with two options, the
cost of each and a recommendation. Everything else in this file follows the
recommended answer, and says where it would change.

Base: `main` at `f83bd67` (roost 0.14.2). Measured on macOS, 2026-12-01, with
git 2.50.1, tmux 3.6, Claude Code 2.1.333 and codex-cli 0.171.0. Every
measurement ran in a throwaway place (§3.0). Anything not executed is labelled
*not measured* or *from --help*. "Once" means one run.

Two parts, built in this order:

- **Part 1 — `roost spawn --worktree`** (#40). Useful alone. Ships alone.
- **Part 2 — `roost fanout`** (#288). Builds on Part 1. Agents call it, so it
  is roost's job; a board only shows it (the user's decision, 2026-12-01).

---

## 0. Decisions for the user

Answer each with A or B. The recommendation is first and marked.

**1. Where does a new worktree start, when the caller names no base?**

- **A (recommended) — the remote's default branch, fetched just before.**
  roost fetches it (M1, M6), branches with `--no-track`, and leaves the local
  default branch alone. `--base REF` overrides; `--base HEAD` is the caller's
  own commit. Cost: a coordinator on a feature branch must pass `--base HEAD`
  or its workers miss its unpushed commits. One network round trip per spawn
  (one per fan-out in Part 2).
- **B — whatever the caller's directory has checked out (`HEAD`).** This is
  what the board's comment on #40 asked for. Cost: a main checkout that has
  not pulled for a week gives every worker a week-old base, silently. No
  network.

**2. How does roost keep a name from being reused?**

- **A (recommended) — a short random suffix every time:** `fix-login-k7q`.
  Three letters of the stable-ID alphabet, 32,768 values, re-drawn on a local
  clash. `--exact` drops the suffix for a caller that wants the bare name and
  accepts a refusal. Cost: names are less pretty; a person types the suffix.
- **B — a number only on a clash:** `fix-login`, then `fix-login-2`. Cost: a
  name is "free" when nothing local holds it, and a branch still open in a
  pull request is often not held locally. Measured (M2): the new worker took
  the name, a plain push was rejected, and `--force-with-lease` replaced the
  pull request's commit.

**3. What is the branch called?**

- **A (recommended) — `roost/<name>-<suffix>`.** The worktree folder and the
  window are `<name>-<suffix>`. Every fleet branch lists with
  `git branch --list 'roost/*'`. Cost: the branch is not the same word as the
  folder; a repository that already has a branch named exactly `roost`
  cannot hold `roost/…` (git's own rule), and spawn refuses there.
- **B — `<name>-<suffix>`, the same word for folder, window and branch.**
  Cost: no namespace; a fleet's branches mix with a person's.

**4. A repository that does not ignore `.claude/worktrees/` shows every
worktree as untracked in its main checkout (M3). What does roost do?**

- **A (recommended) — add `/.claude/worktrees/` to the repository's own
  `info/exclude`, once.** That file is local and is never committed. Measured
  to hide it. Cost: roost writes one line into a file under `.git` that the
  person did not ask it to touch; spawn says so on stderr the one time.
- **B — leave it.** Cost: `git status` in the main checkout shows
  `?? .claude/` for as long as any worktree exists, and an agent there that
  runs `git add -A` commits the other agents' checkouts as gitlinks.

**5. A harness started in a repository it has never trusted stops on a trust
dialog that no hook reports (M5). What does roost do?**

- **A (recommended) — detect it and badge the pane `blocked`.** A bounded
  watcher reads the screen for the measured dialog text and sets the badge
  through the normal state path. `send` then refuses the pane, `status`,
  `wait-done` and `fanout wait` show it, and a person answers it. Cost: a
  screen read for up to 30 s per spawn; the dialog text is matched, so a
  harness that rewords it is missed until the text is re-measured.
- **B — A, plus `--accept-trust`, which answers the dialog for a caller whose
  person chose the directory.** Cost: roost then answers a dialog on its own,
  which it has never done (`roost answer` is a person's verb). Claude's
  default choice on that dialog is "No, exit", so a wrong key closes the
  agent.

**6. Should Part 1 run a setup command (for example `npm ci`) in a new
worktree?**

- **A (recommended) — not in Part 1; its own issue.** Part 1 copies a named
  list of git-ignored files (`.env`) and stops there. Cost: an agent in a
  fresh worktree may spend its first minutes installing dependencies.
- **B — in Part 1: the pane runs the command, then the agent.** Cost: a
  failed setup leaves a pane with no agent and no badge, which a fan-out then
  has to tell apart from a slow start. It doubles Part 1's test matrix.

**7. How does a fan-out worker say it is done?**

- **A (recommended) — an explicit verb: `roost fanout done ID WORKER`.** The
  first prompt roost gives a worker ends with that exact line. Works for
  every harness and for a plain command. A worker whose turn ends without it
  shows as `idle`, not `done`. Cost: it depends on the agent running the
  line; one that forgets holds the barrier open until a person or the
  coordinator runs it for it.
- **B — the end of the worker's first turn** (glue over the turn records
  `wait-done --turn` already reads). No cooperation needed. Cost: a turn that
  ends on a question counts as done. And codex hooks run in one shared
  app-server, so a turn can be recorded on another codex pane
  (`docs/known-gaps.md`, #145): a best-of-N with codex in it would be wrong.

**8. How long after a worker starts may roost call it `gone`?**

- **A (recommended) — 15 s.** Cost: a harness that takes longer than 15 s to
  start and then crashes is reported a little later than it could be; none
  is reported early.
- **B — 60 s.** Cost: a worker whose pane closes at once (a typo in its
  command) holds `fanout wait` for a minute.

---

## 1. Size and oracle

**Size: Build.** A new flag other programs will depend on, two new verb
groups (`roost worktree`, `roost fanout`), and a new file format on disk.

**Oracle: Automated, with one instrumented piece and one live pass.**

- Part 1: `tests/test-spawn-worktree.sh` builds a temp repository with a bare
  "remote" (the M1 and M2 shapes below) and a throwaway `-S` tmux server. It
  asserts every row of the refusal table (§4.5) by exit code and message,
  the two printed ids, the base commit, `--no-track`, the local default
  branch unmoved, and that two panes spawned this way each commit without
  touching the other's index (#40's acceptance list).
- Part 1, trust: **instrumented.** A fixture pane prints the two measured
  dialog screens (§3.5, saved as fixture files); the test asserts the badge
  turns `blocked` and `send` then refuses. No real harness is needed.
- Part 2: `tests/test-fanout.sh` uses plain-shell workers that run
  `roost fanout done`, workers whose panes are killed (for `gone` and the
  grace), and a second waiter started after the first is killed (the
  restart case).
- **One live pass at the end**, run once by the coordinator on the author's
  machine: real Claude and real codex workers in a trusted and an untrusted
  repository, under the live-run rules (§3.0). This is the only part a test
  cannot answer, because the dialog text belongs to the harnesses.

---

## 2. What exists today, not re-derived

- `roost spawn NAME [CMD]` makes a window with `new-window -d … -n NAME -c
  "$PWD" "$@"` and prints its `%N` (`bin/roost`, the `spawn)` arm). Every
  word after NAME goes to tmux, so `roost spawn NAME -c DIR cmd` already
  works: tmux takes the last `-c`. `reject_bad_name` refuses only a tab or a
  newline; a NAME that begins with `--` is accepted today.
- `roost send [--from LABEL] TGT TEXT` prints `%N TURN`; `roost wait-done
  [--turn N] TGT [T]` (alias `roost wait`) exits 0 done, 1 error or timeout,
  2 gone or died, 5 interrupted; `roost read --turn N TGT` reads a kept
  reply; `roost close TGT` ends one agent its harness's way; `roost events`
  prints one JSON line per state change.
- **Kept records** (`scripts/lib/roost-record.sh`):
  `${XDG_STATE_HOME:-~/.local/state}/roost/panes/<start>-<pid>/<pane>/`,
  one plain file per fact, written with mktemp + hard link so two writers can
  never take one name. Per-turn sidecars `replies/NNNNNN.<field>`;
  `.sent_by` is what `send --from` writes.
- **Stable pane IDs** (`scripts/lib/roost-pane-id.sh`): `p-xxx-xxx-x`, a
  32-letter alphabet, and they survive `restore`. **Saved shapes** keep each
  pane's directory, so a restored pane comes back in its worktree.
- **`@roost-blocked-on`** is the pane option `status --json` and `answer`
  read for what a `blocked` pane is blocked on.
- **No worktree code and no trust-dialog code exist** in `bin/roost` or
  `scripts/` (grep, 2026-12-01).

---

## 3. Measurements

### 3.0 The rig

A temp directory from `mktemp -d /tmp/fo.XXXX` per run, holding: a bare
repository as "the remote", clones of it, a `HOME`, `XDG_CONFIG_HOME`,
`XDG_DATA_HOME`, `XDG_STATE_HOME`, `CODEX_HOME` and `COPILOT_HOME`, and a
tmux server on `-S <that dir>/s` with `-f /dev/null`. Git ran with
`GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1`. Claude ran as the
versioned binary (not roost's shim, `ROOST_NO_SHIM=1`) with
`--permission-mode default`, against a local stand-in for the Messages API
(`ANTHROPIC_BASE_URL=http://127.0.0.1:<port>`), with `.claude.json` seeded
in the rig's `HOME`. Codex ran with `codex login --with-api-key` into the
rig's `CODEX_HOME` and `-c check_for_update_on_startup=false`. No key was
typed into any harness and no dialog was answered. Afterwards the user's
real Claude settings file and real codex `config.toml` hashed the same as
before, and the real `.claude.json` held no `fo.` project key. Each rig
server was killed by its own `-S` socket and its directory removed.

One side effect, recorded: codex, given a fake API key, called its own model
endpoint and got a 401 three times (M3 only). The key was fake; nothing
personal was sent.

### 3.1 M1 — base from the fetched remote default, `--no-track`

The remote moved on after the clone. Then:

```
local main before: 7157396
origin/main before fetch: 7157396
$ git ls-remote --symref origin HEAD
ref: refs/heads/main	HEAD
$ git symbolic-ref --short refs/remotes/origin/HEAD
origin/main
$ git fetch --quiet origin main
origin/main after fetch: 96c4e22
$ git worktree add --no-track -b fix-a .claude/worktrees/fix-a origin/main
exit 0
fix-a at: 96c4e22  upstream: fatal: no upstream configured for branch 'fix-a'
local main after: 7157396
--- control: the same without --no-track
fix-b upstream: origin/main
```

**Holds.** The worktree starts at the fetched commit, the branch has no
upstream, and local `main` did not move. Without `--no-track` the new branch
tracks `origin/main`, so `git status` in it reports "ahead of origin/main"
and `git pull` pulls the default branch. A repository made with `git init` +
`git remote add` + `git fetch` also had `refs/remotes/origin/HEAD` on this
git (2.50.1 creates it on fetch); `git ls-remote --symref origin HEAD` is the
fallback that needs no local ref.

### 3.2 M2 — a numbered name reuses an open pull request's branch

Worker `fix-login` pushed its branch for a pull request; its worktree and
local branch were then removed. Today a new worker asks for `fix-login`:

```
$ git show-ref --verify refs/heads/fix-login  -> exit 1
$ test -e .claude/worktrees/fix-login          -> exit 1
$ git show-ref --verify refs/remotes/origin/fix-login -> exit 0
worktree add exit 0
$ git push -u origin fix-login
 ! [rejected]        fix-login -> fix-login (non-fast-forward)
$ git push --force-with-lease -u origin fix-login
branch 'fix-login' set up to track 'origin/fix-login'.
remote fix-login now holds: 594042f = new work; the PR's commit 'PR work' is gone from the branch
```

**Holds.** The two checks a numbered scheme makes said "free". Only the
remote-tracking ref knew, and only because this clone had pushed it; a branch
pushed from another machine and never fetched is invisible locally. A random
suffix makes the clash unlikely without a network listing: 3 letters is
32,768 values, 4 is 1,048,576. roost still checks the local branch, the
remote-tracking refs and the path, and draws again on a clash.

### 3.3 M3 — `.claude/worktrees/<name>`, and a repository that is not roost

The user's standing rule puts every worktree at `<repo>/.claude/worktrees/`.
What the harnesses' own worktree flags do, in a trusted rig repository:

```
$ claude -w probe -p "say ok"
ok
$ git worktree list
R/repo                          80fa521 [main]
R/repo/.claude/worktrees/probe  80fa521 [worktree-probe] locked
branch of it: worktree-probe upstream=
status in main checkout: [?? .claude/ ]
$ codex exec --worktree "say ok"
R/codex/worktrees/bbdf/repo     30ac204 (detached HEAD)
```

And in M1's clone, with no ignore rule anywhere:

```
?? .claude/worktrees/fix-a/
?? .claude/worktrees/fix-b/
--- after adding /.claude/worktrees/ to .git/info/exclude
(empty)
```

**Holds, with a cost.** Claude Code's own flag uses the same place
(`<repo>/.claude/worktrees/<name>`), so roost agrees with the harness the user
runs most. Codex's own flag uses `$CODEX_HOME/worktrees/` instead; roost does
not follow it. A repository that does not ignore `.claude/` shows the
worktrees as untracked (`?? .claude/`); one line in the repository's own
`info/exclude` hides them and is never committed (decision 4). The first M3
run was wrong in a way worth recording: git there read the real global
ignore file, which ignores `.claude/`, and so reported a clean status. The
re-run with a redirected `HOME` and `XDG_CONFIG_HOME` is the one shown.

How roost honours the rule for any repository: the main checkout is
`dirname "$(git rev-parse --path-format=absolute --git-common-dir)"`, so a
spawn from inside another worktree still lands beside it under the main
checkout, never nested (`toplevel: fix-a`, `main checkout: …/work`, M1). A
bare repository has no main checkout and is refused (§4.5).

### 3.4 M4 — choosing Claude's session id; codex has no such flag

Three windows started `claude --permission-mode default --session-id <uuid>
--name <name> 'say ok'`:

```
=== transcripts
R/home/.claude/projects/-private-tmp-fo-Z7MS-beside-w2/2765b147-a7ce-4f40-8348-9ef6fefae15c.jsonl
R/home/.claude/projects/-private-tmp-fo-Z7MS-repo--claude-worktrees-w1/997260a0-73e0-4779-84d3-00917ebd5b16.jsonl
U1=997260a0-73e0-4779-84d3-00917ebd5b16
U2=2765b147-a7ce-4f40-8348-9ef6fefae15c
=== how --name lands in 997260a0-....jsonl
"type":"custom-title","customTitle":"probe-inside","sessionId":"997260a0-73e0-4779-84d3-00917ebd5b16"
```

Then `claude --resume U1 --fork-session --session-id U3 'again'`:

```
fork file: exists R/home/.claude/projects/-private-tmp-fo-Z7MS-repo--claude-worktrees-w1/a7644722-d135-4b71-9c99-f02a83a53395.jsonl
first prompt 'say ok' carried into the fork: 3 line(s); sessionId a7644722-... lines: 31; old id lines: 0
original U1 file still there: yes
Another live session on this machine goes by "probe-inside", so this session is now "probe-inside-hazy-hickey".
```

And a second claude given a `--session-id` that a live session holds:
`Pane is dead (status 1)`.

**Holds for Claude.** The transcript file is named by the id roost chose,
so roost knows the session id before the agent starts. `--name` is stored as
the session's title, and Claude renames a session whose name a live session
already holds, so roost passes a name that is already unique
(`<worker>-<suffix>`). A fork gets the new id and keeps the old file. A
reused live id exits 1.

**Codex 0.171.0 has neither.** `codex --help`, `codex resume --help` and
`codex fork --help` have no `--session-id` and no `--name` (`grep` exit 1 on
each). `codex resume` accepts a session *name* as its argument, and `codex
fork SESSION_ID` makes a new session whose id codex picks. So for codex,
roost learns the session id from a hook, and under the shared app-server it
does not learn it at all today (`docs/known-gaps.md`, #145).

### 3.5 M5 — the trust dialog

Claude, with the rig repository `trusted` marked trusted in `.claude.json`
and `untrusted` not; each has one worktree inside (`.claude/worktrees/in`)
and one beside it (`out-…`). Ten seconds after start:

```
=== inside (trusted repo):   no dialog, "⏺ ok" on screen   (run 1, screen read by eye)
=== beside (trusted repo):   no dialog, "⏺ ok" on screen   (run 1, screen read by eye)
=== u-in  (untrusted repo):  1 trust dialog line(s); 'ok' reply lines: 0
=== u-out (untrusted repo):  1 trust dialog line(s); 'ok' reply lines: 0
=== plain folder, not git:   dialog
 Quick safety check: Is this a project you created or one you trust? …
 ❯ No, exit
   Yes, I trust this folder
 Enter to confirm · Esc to cancel
```

Codex, with `[projects."<rig>/trusted"] trust_level = "trusted"`:

```
=== trusted/.claude/worktrees/in: trust screen lines: 0
=== out-trusted: trust screen lines: 0
=== untrusted/.claude/worktrees/in: trust screen lines: 1
=== out-untrusted: trust screen lines: 1
=== plain: trust screen lines: 0   (a folder that is not a git repository: no screen)
  Folder access
  Note: You're in a subdirectory of a Git project. Trusting will apply to the repository root:
  Trust this folder? …
› 1. Trust and continue
  2. Back to Agent Command Center
```

**Holds, and narrower than feared.** Both harnesses key trust on the
repository's main checkout. A worktree of a trusted repository never stops
on the dialog, wherever the worktree lives; a worktree of an untrusted one
always does. So a fan-out from a repository the coordinator already works in
does not hang for Claude or codex. It hangs when a harness has never been
trusted in that repository — the usual case for best-of-N, where the second
and third harness may be new to it. No hook fires while the dialog is up (no
badge, no API request in the rig's log).

Two hazards seen on the screens: **Claude's default choice is "No, exit"**,
so a blind Enter closes the agent; **codex's default is "Trust and
continue"**, so a blind Enter trusts the whole repository. A `roost send`
into an unbadged pane presses Enter. That is why decision 5 badges the pane:
`send` refuses a `blocked` pane.

### 3.6 M6 — five spawns at once in one repository

Five fetches of one ref at once, five rounds, the remote moving each round:

```
parallel fetch: 20 of 25 failed
   4 error: cannot lock ref 'refs/remotes/origin/main': is at 1898122… but expected 1ca20c6…
```

The same, each fetching into its own private ref with no remote-tracking
update (`git fetch --quiet --refmap= --no-write-fetch-head origin
+refs/heads/main:refs/roost/base/<n>`):

```
parallel fetch (private ref, --refmap=): 0 of 25 failed
```

Five `git worktree add` at once with distinct names, five rounds:
`0 of 25 failed`.

**Changes the design.** A plain `git fetch` per spawn fails most of the time
when spawns run together. roost fetches into a private ref named for the
spawn, makes the worktree from it, and deletes the ref. A fan-out fetches
once and hands every worker the same commit (§5.3).

### 3.7 M7 — git's own refusals, for §4.5 and §4.8

```
$ git worktree add -b fix-login <new path> origin/main   (branch exists)
fatal: a branch named 'fix-login' already exists          exit 255
$ git worktree add -b fresh .claude/worktrees/taken …     (EMPTY dir exists)
exit 0
$ git worktree add -b fresh2 .claude/worktrees/full …     (non-empty dir exists)
fatal: '.claude/worktrees/full' already exists            exit 128
$ git check-ref-format --branch "bad..name"
fatal: 'bad..name' is not a valid branch name             exit 128
$ git worktree remove <untracked file present>
fatal: '…/rm-test' contains modified or untracked files, use --force to delete it   exit 128
$ git worktree remove <modified tracked file>             (same message)   exit 128
$ git worktree remove <only an ignored .env present>      exit 0  (ignored files go with it)
$ git worktree remove <clean, one unpushed commit>        exit 0  (the commit stays on its branch)
$ git branch -d <that branch>
error: the branch 'rm-test2' is not fully merged          exit 1
```

**Two surprises.** git accepts an *empty* directory as a new worktree's
path, so roost checks the path itself (#40 asks for a refusal). And `git
worktree remove` deletes git-ignored files without a word, so an agent's
ignored output (a build, a local note) goes with it; §4.8 prints a count.

### 3.8 The table

| # | Claim | Command | Result |
|---|---|---|---|
| M1 | start from the fetched remote default, `--no-track`, local default untouched | `git fetch origin main`; `git worktree add --no-track -b B P origin/main` | holds: base = fetched commit, no upstream, local `main` unmoved; without `--no-track` it tracks `origin/main` |
| M2 | a random suffix avoids reusing a branch still open in a pull request | local checks, then `push`, then `push --force-with-lease` | holds: local checks said free; plain push rejected; lease push replaced the PR's commit |
| M3 | `.claude/worktrees/<name>` for any repository | `claude -w`; `codex exec --worktree`; `git status` with and without `info/exclude` | holds: Claude uses the same place; codex uses `$CODEX_HOME/worktrees/`; untracked `?? .claude/` until one exclude line |
| M4 | `claude --session-id U --name N 'p'`; `--resume U --fork-session --session-id U2`; codex has neither | rig runs; `grep` over three `--help` texts | holds: transcript `U.jsonl`, title N, fork under U2 with 0 old-id lines; reused live id exits 1; codex 0.171.0 has no `--session-id`/`--name` |
| M5 | a new folder can stop on a trust dialog no hook reports | rig runs, trusted and untrusted repos, worktree inside and beside | holds: both harnesses key trust on the main checkout; worktrees of a trusted repo never stop, of an untrusted repo always stop; no hook, no API call |
| M6 | (found) spawns in parallel | 5×5 parallel fetches; 5×5 parallel worktree adds | plain fetch 20/25 failed `cannot lock ref`; private-ref fetch 0/25; worktree add 0/25 |
| M7 | (found) git's refusals | as listed in §3.7 | empty dir accepted; remove refuses modified/untracked, deletes ignored silently, keeps the branch |

---

## 4. Part 1 — `roost spawn --worktree` (#40)

### 4.1 The interface

```
roost spawn [--worktree [--base REF] [--exact]] [--cwd DIR] [--json] NAME [CMD...]
roost worktree list [--cwd DIR] [--json]
roost worktree remove [--json] PATH|TGT
```

- **roost's own flags go before NAME.** Every word after NAME still goes to
  tmux, unchanged. Without any of the new flags, `spawn` is byte for byte
  what it is today (#40's constraint). The one behaviour that changes: a NAME
  spelled exactly `--worktree`, `--base`, `--exact`, `--cwd` or `--json` is
  read as the flag. Any other NAME, including one that begins with a dash, is
  a NAME as before.
- **`--cwd DIR`**: the directory the pane starts in, and the directory whose
  repository a worktree is made from. Default `$PWD`. A server process has no
  useful `$PWD` (the board's requirement 1 on #40). Valid without
  `--worktree` too; it is the same as `-c DIR` after NAME, given a name that
  sits with roost's flags.
- **`split --worktree` is not in Part 1.** A worktree per window keeps
  `close` (which refuses a multi-pane window) and `worktree remove` simple.
  A later change can add it.
- **No hosting-provider CLI.** Only `git` and `tmux` are run. roost never
  pushes, never opens a pull request, never deletes a branch.

### 4.2 Names

From NAME and a suffix (decision 2):

| thing | value | example |
|---|---|---|
| window name | `<name>-<sfx>` | `fix-login-k7q` |
| worktree | `<main checkout>/.claude/worktrees/<name>-<sfx>` | `…/.claude/worktrees/fix-login-k7q` |
| branch | `roost/<name>-<sfx>` (decision 3) | `roost/fix-login-k7q` |

- `<sfx>` is 3 letters from `ROOST_PANE_ID_ALPHABET`, from `/dev/urandom`
  as `roost_pane_id__new` does. On a clash with a local branch, a
  remote-tracking ref of any remote (`refs/remotes/*/<branch>`) or an
  existing path, roost draws again, up to 5 times, then refuses (exit 22 or
  23).
- `--exact` uses `<name>` with no suffix and refuses on a clash.
- NAME must pass `git check-ref-format --branch roost/<name>-xxx` and may
  not contain `/` (it becomes one folder). Else exit 2.
- The settled name is printed (§4.6). A caller never guesses it.

### 4.3 The base

Decision 1, A:

1. `--base REF` given: `git rev-parse --verify REF^{commit}` in DIR. No
   fetch. Exit 24 if it does not resolve.
2. No `--base`, and the repository has a remote named `origin` (else the
   only remote; more than one and no `origin` → exit 24 naming them): the
   default branch is `refs/remotes/<remote>/HEAD`, else
   `git ls-remote --symref <remote> HEAD` (M1). Then
   `git fetch --quiet --refmap= --no-write-fetch-head <remote>
   +refs/heads/<default>:refs/roost/base/<sfx>` (M6), the worktree is made
   from that ref, and the ref is deleted. A fetch that fails → exit 24 with
   git's message; nothing is made.
3. No `--base` and no remote: `HEAD` of DIR, and one stderr line says so.

The base commit is printed with `--json` and recorded on the pane (§4.7).
Uncommitted changes in DIR are never carried into the worktree and never
touched; with `--base HEAD` on a dirty DIR roost prints one stderr line
saying they stay behind. Nothing is lost, so this is not a refusal.

Then: `git worktree add --quiet --no-track -b <branch> <path> <base>`.

### 4.4 The place, for any repository

- The main checkout is `dirname` of `git rev-parse --path-format=absolute
  --git-common-dir` (M3). Never the caller's own worktree.
- `mkdir -p <main>/.claude/worktrees`.
- Decision 4, A: if `git check-ignore -q .claude/worktrees/<leaf>` says it is
  not ignored, append `/.claude/worktrees/` to `<common dir>/info/exclude`
  and print one stderr line saying so. Never `.gitignore`, never a committed
  file.
- **Copy a named list of ignored files.** `git config --get-all
  roost.worktreeCopy` in the repository (local git config only — never a
  committed file, so a cloned repository cannot make roost copy or run
  anything). Each value is a path relative to the main checkout. A path is
  copied only when it exists there and `git check-ignore` says it is ignored;
  anything else is skipped with one stderr line. Plain files and folders,
  `cp -pR`, no globs, no sync.

### 4.5 Refusals

Each refusal prints one stderr line naming the thing and exits with its own
code. Checked in this order; nothing is created until every check passes.

| exit | refusal | when |
|---|---|---|
| 2 | usage | a bad flag, a NAME with `/`, a name git refuses as a branch |
| 20 | not a git repository | DIR is not inside a work tree |
| 21 | no main checkout | the repository is bare |
| 22 | the branch exists | locally or as a remote-tracking ref (with `--exact`, or after 5 draws) |
| 23 | the path exists | even an empty directory (M7: git would accept it) |
| 24 | no base | `--base` does not resolve, the fetch failed, or the remote is ambiguous |
| 25 | git refused | `git worktree add` failed for any other reason; git's stderr is passed through |
| 1 | the pane was not made | tmux failed after the worktree was made |

**No half-made pane (#40).** The worktree is made first, then the pane. If
the pane cannot be made, roost runs `git worktree remove` on the new, empty
worktree and `git branch -D` on the branch it made a moment ago (it points at
the base and holds nothing), then exits 1. That is the only place roost
deletes a branch.

**"A dirty state that would be lost" (#40 item 4)** cannot arise at spawn:
spawn never touches the caller's working tree (§4.3). It arises at removal,
and is refused there (§4.8).

### 4.6 What it prints

Plain: one line, `%N PATH` — the pane, a space, the worktree path last so a
path with spaces survives `read -r pane path`. With `--json`, one document:

```json
{"schema":1,"command":"spawn","pane":"%12","roost_id":"p-k7q-2x9-z","name":"fix-login-k7q",
 "worktree":"/abs/path/.claude/worktrees/fix-login-k7q","branch":"roost/fix-login-k7q",
 "base":"origin/main","base_commit":"96c4e22…","excluded":false,"copied":[".env"]}
```

`spawn --json` without `--worktree` prints the same document with the four
worktree keys `null`.

### 4.7 What it records

- On the pane: `@roost-worktree` (path), `@roost-worktree-branch`,
  `@roost-worktree-base` (commit).
- In the pane's kept record: files `worktree`, `branch`, `base`, beside the
  names `roost-record.sh` already reserves, so they outlive the pane.
- `status --json` gains `worktree` and `branch` per pane (`null` when none).
  The saved shape already keeps the directory, so `restore` puts the pane
  back in its worktree; a worktree removed meanwhile is the existing "its
  directory is gone" path.

### 4.8 Removal

`roost worktree remove [--json] PATH|TGT` — TGT is a pane target, live or
gone, whose record names a worktree.

1. Refuse unless the path is under some repository's
   `.claude/worktrees/` and `git worktree list` knows it (exit 2).
2. Refuse when a live pane's directory is in it (exit 26). The message names
   the pane and says to `roost close` it first. roost never closes a pane
   to remove a worktree.
3. Count the git-ignored files that will go with it (M7) and run
   `git worktree remove <path>` — **never `--force`**. git refuses modified
   or untracked files; roost passes git's line through and exits 27.
4. On success: print the path, the branch, and the count of ignored files
   removed. **The branch is kept**: its commits are the work. roost prints
   `git branch -d <branch>` as the next step for a person, and does not run
   it.

There is no `--force`. A person who wants to throw work away runs
`git worktree remove --force` themselves.

`roost worktree list [--cwd DIR] [--json]` prints the worktrees under that
repository's `.claude/worktrees/` from `git worktree list --porcelain`, each
with its branch, base, and the live pane in it if any.

### 4.9 A plain shell

`roost spawn --worktree NAME` with no CMD gives the default shell in the
worktree. Nothing in §4.2–§4.8 looks at what runs in the pane. The trust
watcher (§4.10) starts only when CMD is given.

### 4.10 The trust watcher (decision 5, A)

When CMD is given, spawn starts one background watcher for the new pane and
returns at once. The watcher:

- reads the pane's screen (`capture-pane -p`) every 0.5 s;
- stops at the first of: the pane has any `@agent_state` (a hook fired, so
  the harness is past any dialog); the pane is gone; 30 s;
- on a line matching a measured dialog — Claude `Yes, I trust this folder`;
  codex `Trust this folder?` with `Trust and continue` — sets the badge to
  `blocked` through the one place state changes (`scripts/roost-agent-state`,
  so `@agent_since`, the event log and notifications stay right) with
  `@roost-blocked-on` set to `trust dialog: <main checkout>`, and stops.

**Bounded on purpose**: 30 s and a pane that exists. The watcher never
presses a key. After a person answers the dialog, the harness's first hook
replaces the badge. The two dialog strings live in one table beside the
adapters, each with the version it was measured on, so a re-measure changes
one place.

The watcher runs for every spawn with a CMD, not only `--worktree`: a
harness in a new plain folder stops on the same dialog (M5). Plain spawn's
output is unchanged; this is the one addition a no-flag spawn gets, and it
is invisible unless a dialog is on screen. *If the user wants no-flag spawn
strictly untouched, the watcher can be limited to `--worktree`; say so with
decision 5.*

### 4.11 Docs

- `AGENTS.md` §3: point at `roost spawn --worktree` and `roost worktree
  remove` before the manual procedure, which stays for the primary
  checkout's own rules.
- The Driving a Fleet page on the site: the flag, the table in §4.5, the
  trust watcher, `roost.worktreeCopy`.
- `roost help`, the roost skill, `CHANGELOG.md`, and the version bump inside
  the feature PR.

---

## 5. Part 2 — `roost fanout` (#288)

### 5.1 Verb names

The board's working names were `fanout`, `wait`, `done`, `status` and
`list`. Two of them are taken: `roost wait` is already an alias of
`wait-done`, and `roost status` lists the fleet. So fan-out is a verb group,
the shape `persist on|off|status` and `ext install|list|…` already use:

| verb | what | glue or new |
|---|---|---|
| `roost fanout new [--name LABEL] [--worktree [--base REF]] [--from LABEL] [--json]` | make an empty fan-out; print its id | new: the manifest. Base resolved here once (§5.3) |
| `roost fanout add [--json] ID WORKER TASKFILE CMD...` | start one worker | glue over `spawn` (+ `--worktree` from Part 1), the first prompt, and the `.sent_by` sidecar `send --from` writes; new: the worker's folder |
| `roost fanout done [--note TEXT] ID WORKER` | mark a worker done | new: the done marker (decision 7) |
| `roost fanout wait [--json] ID [T]` | the barrier | glue over the pane checks `wait-done` makes (`job_gone`, `roost_died_pane`); new: seal, markers, `gone` with grace |
| `roost fanout read [--json] ID [WORKER]` | each worker's report | glue over `read`: the `--note`, else the newest kept reply |
| `roost fanout status [--json] ID` | one fan-out, each worker's state | new reader; per-pane fields from `status --json` |
| `roost fanout list [--by LABEL] [--open] [--json]` | every fan-out on this server | new reader |
| `roost fanout forget ID \| --done` | delete fan-outs | like `forget` |

Unchanged and used as they are: `send --from` (to talk to a worker later),
`wait-done --turn` and `read --turn` (on one worker's pane), `events`
(gains fan-out lines, §5.8), `close` (to stop a worker).

### 5.2 The manifest

One folder per fan-out, plain files, no parser, written the
`roost-record.sh` way (mktemp + hard link; a name that exists is refused, so
two writers never share one):

```
${XDG_STATE_HOME:-~/.local/state}/roost/fanouts/<server>/<id>/
  schema        "1"
  created       epoch seconds
  by            who made it: --from LABEL, else the caller's stable ID, else "human"
  name          the --name LABEL, if any
  base          the base commit, when made with --worktree
  sealed        exists once the first `wait` has run (§5.5)
  workers/<worker>/
    pane        stable roost ID
    tmux_pane   %N at start
    started     epoch seconds, written after the pane exists
    cmd         the command as handed
    harness     its first word
    session     the session id, when roost chose it (Claude, M4)
    task.md     a copy of TASKFILE
    worktree    path, and `branch`, when the fan-out has --worktree
    done        the done marker: "<epoch> <by>", and `note` beside it
    gone        the gone marker: "<epoch> <reason>"
```

- `<server>` is the key the saved shapes use, so two servers never share a
  fan-out. `ROOST_FANOUT_DIR` overrides the root; set to `""`, every fanout
  verb refuses with exit 2 (the tests' off switch, as `ROOST_RECORD_DIR=""`).
- `<id>` is `f-` and six letters of the stable-ID alphabet, for example
  `f-k7q-2x9`. It is not a pane target (`p-` stays reserved).
- `<worker>` is a name unique inside the fan-out; same rules as a spawn
  NAME.
- A fan-out folder is deleted 30 days after it finished
  (`ROOST_RECORD_DAYS`), checked by `fanout new`, and by `fanout forget
  --done` at once.

**Stable IDs are the worker's address**, so a worker survives `restore`
under the same ID, and a waiter after a restart still finds it.

### 5.3 Starting workers

`fanout new --worktree` resolves the base once, as §4.3 does, and writes
the commit to `base`. Every `fanout add` then spawns with
`--worktree --base <that commit>`: one fetch per fan-out, not per worker
(M6), and every worker of a best-of-N starts from the same commit.

`fanout add ID WORKER TASKFILE CMD...`:

1. Refuse: no such fan-out (exit 3); sealed (exit 4); WORKER taken (exit 5);
   a harness with no measured first-prompt form (exit 8, below). Part 1's
   exits 20–25 pass through.
2. Copy TASKFILE to `workers/<worker>/task.md`.
3. Build the first prompt: `Read <task.md path> and follow it. When you have
   finished, run: roost fanout done <ID> <WORKER>`.
4. Add the prompt to CMD in the form the harness takes it, from one table:

   | harness | first prompt | source |
   |---|---|---|
   | claude | last positional argument; roost also adds `--session-id <uuid> --name <worker>-<sfx>` unless CMD has them | measured, M4 |
   | codex | last positional argument (`codex [OPTIONS] [PROMPT]`) | from `--help`, not run |
   | opencode | `--prompt TEXT` | from `--help`, not run |
   | anything else | refused, exit 8, until its form is measured | — |
   | `--no-prompt` given | CMD runs as handed; the worker must run `fanout done` itself | — |

5. Spawn through Part 1, write the `.sent_by` sidecar for turn 1 with the
   fan-out's `by` (what `send --from` writes), then write `pane`,
   `tmux_pane`, `started`, and the rest.

The prompt goes on the command line, not through `send`, for a measured
reason: a fresh pane has no badge, so `send` prints no turn, and an Enter
into a pane that is on a trust dialog either exits Claude or trusts the
repository for codex (M5). The command line has neither problem.

### 5.4 Worker states

Worked out on every read; only `done` and `gone` are stored.

| state | when |
|---|---|
| `done` | the `done` marker exists |
| `gone` | the `gone` marker exists |
| `starting` | the pane exists and has no badge yet |
| `blocked` | badge `blocked`, including the trust watcher's (`blocked_on` says which) |
| `working` | badge `working` |
| `idle` | badge `done` or `idle` with no done marker: the turn ended, the worker has not said it is done |
| `error` | badge `error`, no marker |

**Done (decision 7, A).** `roost fanout done ID WORKER` writes the marker
with link(2): the first writer wins, a second exits 6 ("already done" or
"already gone") and changes nothing. Anyone may run it: the worker, the
coordinator after reading it, a person, a board. `--note TEXT` (or `-` for
stdin) stores the worker's report beside the marker. Explicit arguments,
never `$TMUX_PANE` or environment: a codex worker's tool commands can run
with another codex pane's environment (#145).

**Gone (decision 8, A).** A waiter or `status` writes `gone` when all hold:
no `done` marker; `started` is at least 15 s ago; the worker's server is
running; its stable ID names no pane and no pending restore record holds it;
or its pane is dead (the `roost_died_pane` check). A server that is not
running is reported as `server down` and nothing is written: a restart is
not a death. `gone` is final. A pane that comes back later under the same ID
is a worker the fan-out has stopped counting; `status` shows it as `gone
(pane is back)`.

### 5.5 The barrier

`roost fanout wait [--json] ID [T]`:

- **The first `wait` seals the fan-out**: it writes `sealed`, and `add`
  refuses from then on. "Done means all" needs a fixed "all". A coordinator
  that dies half-way through its `add`s leaves an open fan-out; the next
  `wait` seals what is there.
- Every second, for each worker without a marker: check `gone` (§5.4). The
  fan-out is done when **every worker has a `done` or a `gone` marker**.
- It keeps nothing in memory that matters. A second waiter — the same
  coordinator after a restart, another agent, a board — reads the same
  folder and gets the same answer. A coordinator that lost the id finds it:
  `roost fanout list --by "$(roost whoami)" --open` (stable IDs survive
  restore).
- The first time it sees a worker `blocked`, it prints one stderr line
  naming the worker and `blocked_on`, so a coordinator never hangs without
  a word on a trust dialog.

| exit | meaning |
|---|---|
| 0 | every worker done |
| 7 | every worker done or gone, and at least one gone |
| 1 | timeout T passed; markers so far are kept |
| 2 | no such fan-out, or fan-outs are off |

`--json` prints the `fanout status` document (§5.6) on every exit except 2.

### 5.6 Status and list

`roost fanout status --json ID`:

```json
{"schema":1,"command":"fanout-status","fanout":"f-k7q-2x9","name":"login-fix",
 "created":1764572400,"by":"p-…","sealed":true,"state":"running",
 "base":"96c4e22…","counts":{"done":1,"gone":0,"running":2},
 "workers":[{"worker":"claude","pane":"%14","roost_id":"p-…","harness":"claude",
   "state":"done","blocked_on":null,"session":"997260a0-…","worktree":"/abs/…/claude-k7q",
   "branch":"roost/claude-k7q","started":1764572401,"finished":1764573000,"note":true}]}
```

`state` is `open` (not sealed), `running`, or `done`. `fanout list` prints
one line per fan-out (id, name, by, state, counts); `--json` an array of the
same top-level fields without `workers`. Plain output is for people and may
change; `--json` follows the JSON output spec.

### 5.7 Best-of-N

The same task to several harnesses, each in its own worktree, from one base:

```sh
f=$(roost fanout new --worktree --name login-fix)
roost fanout add "$f" claude   brief.md claude
roost fanout add "$f" codex    brief.md codex -c check_for_update_on_startup=false
roost fanout add "$f" opencode brief.md opencode
roost fanout wait "$f" 3600
roost fanout read "$f"                 # each worker's note or last reply
roost fanout status --json "$f"        # worktree and branch per worker
# a person compares the three branches and keeps one; then, per other worker:
roost close <its pane>; roost worktree remove <its worktree>
```

Nothing here is special to best-of-N: it is `--worktree` plus one TASKFILE
for every `add`. roost never picks the winner and never deletes the losers'
branches.

### 5.8 Events

`fanout new`, `add`, `done`, `gone` and the barrier's finish each append one
line to the event log through `scripts/lib/roost-events.sh`, with
`"kind":"fanout"`, the fan-out id, the worker and the new state. A board
then follows `roost events --follow` instead of polling `fanout status`.

### 5.9 Docs

The Driving a Fleet page (one section: the verbs, the manifest's place, the
states, the exits), `roost help`, the roost skill (so agents learn the
verbs), `CHANGELOG.md`, version bump in the feature PR.

---

## 6. Risks and what is not measured

- **codex identity and turns under the shared app-server (#145).** Codex
  workers get no session id in the manifest, and their badges can land on
  another codex pane, so `fanout status` can show a codex worker's state
  wrong. Done and gone do not depend on badges (decision 7, A), so the
  barrier stays right. *Not measured on 0.171.0*; last measured on 0.157.1.
- **A sandboxed worker may not be able to run `roost fanout done`.** It
  writes under `XDG_STATE_HOME`, outside a workspace sandbox. *Not
  measured.* The coordinator or a person can always run it for the worker.
- **The dialog strings are the harnesses'.** A reworded dialog is missed by
  the watcher until re-measured. The live pass (§1) re-checks them.
- **The first-prompt forms for codex and opencode are from `--help`, not
  run.** The plan's first Part 2 task measures them; a form that fails moves
  that harness to "refused, exit 8".
- **`git worktree remove` deletes ignored files** (M7). roost prints the
  count; it does not refuse.
- **Fetch with `--refmap=` and a private ref** needs git 2.29 or later
  (`--no-write-fetch-head`); `--path-format` needs 2.31. The plan checks
  the oldest git the CI images carry.
- **Copilot and pi** have no measured first-prompt form; `fanout add`
  refuses them (exit 8) until measured. `spawn --worktree` works for them.

---

## 7. Out of scope

Committing, pushing, pull requests, merge tracking, branch deletion (apart
from §4.5's undo of a branch roost made a moment earlier), diff viewing,
port assignment, environment sync, a setup command (decision 6, A), picking
a best-of-N winner, `split --worktree`, and roost answering any dialog by
itself.

---

## 8. Order of work, for `airig:plan`

**Part 1** (ships alone, then a release):

1. The naming and base library, test first: suffix draw, clash checks,
   base resolution with the private-ref fetch, the refusal table.
2. `spawn` flags before NAME; `--cwd`; the no-flag path proved byte-identical
   by a test that diffs old and new output.
3. Exclude line and `roost.worktreeCopy`.
4. Pane options, record files, `status --json` fields, `spawn --json`.
5. `roost worktree list` and `remove`.
6. The trust watcher, with fixture screens.
7. Docs, `AGENTS.md` §3, skill, changelog, version.

**Part 2** (after Part 1 is on `main`):

1. Measure the codex and opencode first-prompt forms (§5.3 table).
2. The manifest library: folders, markers, link(2) writes, retention.
3. `new`, `add` (on Part 1), `done`.
4. `wait` with seal, `gone` and grace, restart test.
5. `status`, `list`, `read`, `forget`; events lines.
6. Docs, skill, changelog, version.
7. The live pass (§1), once, at the end.
