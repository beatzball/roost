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

Words used before they are explained:

- **a board** — a separate program, built as a roost extension, that shows a
  person the fleet and starts work through `roost spawn`. It is one caller of
  these verbs, not the only one. Its requirements are the comment on #40
  quoted in §4.0.
- **a fan-out** — one coordinator's set of workers: each worker gets one
  task, and the coordinator waits until every worker has finished.
- **the barrier** — the wait that ends only when every worker of a fan-out
  has finished (§5.5).
- **best-of-N** — the same task given to several harnesses (Claude, codex,
  opencode), each in its own worktree, so a person can compare the results
  and keep one (§5.7).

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
  `wait-done` and `fanout wait` show it, and a person answers it in the
  pane (`roost answer` does not cover this dialog; §4.10). Cost: a
  screen read every 0.5 s for up to 30 s per spawn, and every 2 s until a
  found dialog is answered (at most an hour); the dialog text is matched, so a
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
- Part 2: `tests/test-fanout.sh` uses plain-shell workers added with
  `--no-prompt` that run `roost fanout done`, workers whose panes are
  killed, a worker folder left with `claimed` and no `started` (for `gone`
  and the
  grace), and a second waiter started after the first is killed (the
  restart case).
- **One live pass at the end**, run once by the coordinator on the author's
  machine: real Claude and real codex workers in a trusted and an untrusted
  repository. The rules for it are the rig's (§3.0): a temp repository, a
  throwaway `-S` tmux server, every harness home redirected, a fake API for
  Claude, no slash command that saves anything, and the user's real Claude
  and codex config files hashed before and after (a change means stop and
  report). This is the only part a test cannot answer, because the dialog
  text belongs to the harnesses.

---

## 2. What exists today, not re-derived

- `roost spawn NAME [CMD]` makes a window with `new-window -d … -n NAME -c
  "$PWD" "$@"` and prints its `%N` (`bin/roost`, the `spawn)` arm). The words
  after NAME are read by `resolve_tmux_targets spawn 'abdkPSc:e:F:n:t:'`
  (which only rewrites a `-t` stable ID to its pane), then go to tmux; on a
  wired server a CMD is wrapped in `scripts/roost-pane-shell`. So `roost
  spawn NAME -c DIR cmd` already works: tmux takes the last `-c`.
  `reject_bad_name` refuses only a tab or a newline; a NAME that begins with
  `--` is accepted today.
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
  read for what a `blocked` pane is blocked on. Today only Claude's
  PermissionRequest hook writes it.
- **Who may write a badge.** `scripts/roost-agent-state` takes its pane from
  the caller's `$TMUX_PANE` and refuses a report from outside that pane's
  process tree. The one writer from outside a pane is `roost_died_pane`
  (`scripts/lib/roost-unblock.sh`), which `wait-done` calls: it clears a
  busy badge whose agent job is gone, records the turn as `died`, and logs
  the event line, all in one tmux command guarded by the pane's
  `@agent_since`.
- **Pending restore records** (`scripts/lib/roost-pending.sh`): a pane a
  `restore` has placed and not yet resumed; `roost_pending_state` answers
  whether one holds a pane.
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
(`<fan-out id>-<worker>`, §5.3). A fork gets the new id and keeps the old file. A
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

### 4.0 What #40 asks, and where each is answered

The issue's seven requirements:

| # | requirement (#40) | answered in |
|---|---|---|
| 1 | a flag on `spawn` (and `split` if it makes sense) that makes a worktree and starts the agent in it, in one step | §4.1 (`split` deferred, with the reason) |
| 2 | print the pane id and the worktree path | §4.6 |
| 3 | branch names predictable and namespaced | §4.2, decisions 2 and 3 |
| 4 | refuse clearly: not a repository, branch exists, path exists, dirty state that would be lost | §4.5 |
| 5 | removal exists and is safe: refuse uncommitted or untracked work by default | §4.8 |
| 6 | works for a plain shell as well as an agent | §4.9 |
| 7 | no hosting provider or its CLI | §4.1 |

Its constraints: roost is not a git client (§7); the flag is optional and
spawn without it is unchanged (§4.1); a failed create leaves no half-made
pane (§4.5). Its acceptance list: worktree, branch and pane cwd right, both
ids printed; output without the flag identical; a distinct message and code
per refusal; removal refuses dirty and succeeds clean; two agents commit
without touching each other's index, asserted; `AGENTS.md` §3 updated. Each
is an assertion in `tests/test-spawn-worktree.sh` (§1) or a docs task (§4.11).

The board's comment on #40 adds five: `--cwd DIR` (§4.1); the worktree under
the main checkout, never nested (§4.4); one name for window, folder and
branch, printed (§4.2; decision 3 is where it differs); print the directory,
and one JSON document with `--json` (§4.6); the trust dialog detected and
badged, or an explicit `--accept-trust`, never answered silently (§4.10,
decision 5). Where it asked to branch from the caller's checkout, decision 1
is the choice. Two earlier comments on #40 ask for a setup command (decision
6) and a copied list of ignored files (§4.4), and record the base in git
config (§4.7).

### 4.1 The interface

```
roost spawn [--worktree [--base REF] [--exact]] [--cwd DIR] [--json] NAME [CMD...]
roost worktree list [--cwd DIR] [--json]
roost worktree remove [--json] PATH|TGT
```

- **roost's own flags go before NAME.** Every word after NAME is handled as
  today (§2). Without any of the new flags, `spawn` is byte for byte what it
  is today (#40's constraint): for the same input, the same stdout, stderr
  and exit, and the same `new-window` argument list handed to tmux. A test
  compares all four. The one behaviour that changes: a NAME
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
- Without `--worktree`, nothing gets a suffix: the window is NAME, as today.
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
   +refs/heads/<default>:refs/roost/base/<tag>` (M6), where `<tag>` is six
   fresh letters of the same alphabet, drawn for this fetch alone (so
   `--exact` and `fanout new`, which have no suffix, name it the same way).
   The worktree is made from that ref, and the ref is deleted on every way
   out, success or refusal. A fetch that fails → exit 24 with git's
   message; nothing is made.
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
code. Checked in this order. Before every check passes, the only thing made
is the private base ref of §4.3, and it is deleted on refusal. After them,
in order: `mkdir -p .claude/worktrees`, the exclude line (§4.4), `git
worktree add`, the copies, the pane. The folder and the exclude line stay if
`git worktree add` then fails (exit 25): both are harmless and the next
spawn wants them.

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

`spawn --json` without `--worktree` prints the same document with the six
worktree keys (`worktree`, `branch`, `base`, `base_commit`, `excluded`,
`copied`) `null`.

### 4.7 What it records

- On the pane: `@roost-worktree` (path), `@roost-worktree-branch`,
  `@roost-worktree-base` (commit).
- In the pane's kept record: files `worktree`, `branch`, `base`, beside the
  names `roost-record.sh` already reserves, so they outlive the pane.
- In the repository's own git config, `branch.<branch>.roostBase <commit>`,
  so the base outlives the record's 30 days (an earlier comment on #40 asks
  for this). `worktree list` reads it from there.
- `status --json` gains `worktree` and `branch` per pane (`null` when none).
  The saved shape already keeps the directory, so `restore` puts the pane
  back in its worktree; a worktree removed meanwhile is the existing "its
  directory is gone" path.

### 4.8 Removal

`roost worktree remove [--json] PATH|TGT` — TGT is a pane target, live or
gone, whose record names a worktree.

1. Refuse unless the path is under some repository's
   `.claude/worktrees/` and `git worktree list` knows it (exit 2).
2. Refuse when a live pane on this server is in it (exit 26): its
   `#{pane_current_path}` is the worktree or below it, or its
   `@roost-worktree` names it. Panes of other roost servers are not
   checked; git's own refusals in step 3 still guard their uncommitted
   work. The message names the pane and says to `roost close` it first.
   roost never closes a pane to remove a worktree.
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
with its branch, its base from `branch.<branch>.roostBase` (empty when
unset, as for one roost did not make), and the live pane on this server
whose directory is in it, if any.

### 4.9 A plain shell

`roost spawn --worktree NAME` with no CMD gives the default shell in the
worktree. Nothing in §4.2–§4.8 looks at what runs in the pane. The trust
watcher (§4.10) starts only when CMD is given.

### 4.10 The trust watcher (decision 5, A)

When CMD is given, spawn starts one background watcher for the new pane and
returns at once. The watcher is a process `spawn` starts, outside the pane,
so it cannot report through `scripts/roost-agent-state` (§2: that script
refuses a caller outside the pane's process tree). It writes the way
`roost_died_pane` does, from outside, with a new function beside it in
`scripts/lib/roost-unblock.sh`.

**Phase 1, look (at most 30 s).** Every 0.5 s it reads the pane's screen
(`capture-pane -p`). It stops, writing nothing, when the pane has any
`@agent_state` (a hook fired, so the harness is past any dialog) or the pane
is gone. On a line matching a measured dialog — Claude `Yes, I trust this
folder`; codex `Trust this folder?` with `Trust and continue` — it sets, in
ONE tmux command that runs only while `#{@agent_state}` is still empty (an
`if-shell -F`): `@agent_state blocked`, a fresh `@agent_since`, and
`@roost-blocked-on "trust dialog: <main checkout>"`. Then it appends the
event line with `roost_events_line` (`from` null, `to` `blocked`, `reason`
the same text), the way `roost_died_pane` logs its line. It writes no dialog
record, so `roost answer` refuses this pane (exit 6); a person answers the
dialog in the pane itself.

**Phase 2, clear (at most 3600 s).** It keeps reading every 2 s. When the
dialog text has left the screen and the pane's `@agent_since` is still the
one it wrote (no hook has written since), it unsets `@agent_state`,
`@agent_since` and `@roost-blocked-on` in one guarded command and logs
`blocked` → null. The pane is then what any fresh pane is: no badge, so
`send` takes it. This is what un-blocks a spawn with no first prompt, where
Claude fires no hook until a prompt arrives. If a hook wrote first, the
hook's badge stands and the watcher stops. If the pane goes, it stops. At
3600 s it stops and leaves `blocked`, which is still true.

**Bounded on purpose**: 30 s to find a dialog, 3600 s to see it answered,
and never past the pane. The watcher never presses a key. `send`'s refusal
of a `blocked` pane names `@roost-blocked-on` when it is set, so the line
says "trust dialog", not "permission dialog". The two dialog strings live in
one table in `scripts/lib/roost-adapters.sh`, each with the harness version
it was measured on, so a re-measure changes one place. The fixture test (§1)
drives both phases.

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
| `roost fanout new [--name LABEL] [--cwd DIR] [--worktree [--base REF]] [--from LABEL] [--json]` | make an empty fan-out; print its id | new: the manifest. DIR and the base fixed here once (§5.3) |
| `roost fanout add [--json] [--no-prompt] ID WORKER TASKFILE CMD...` | start one worker | glue over `spawn` (+ `--worktree` from Part 1), the first prompt, and the `.sent_by` sidecar `send --from` writes; new: the worker's folder |
| `roost fanout done [--note TEXT] ID WORKER` | mark a worker done | new: the done marker (decision 7) |
| `roost fanout wait [--json] ID [T]` | the barrier | glue over the pane checks `wait-done` makes (`job_gone`, `roost_died_pane`); new: seal, markers, `gone` with grace |
| `roost fanout read [--json] ID [WORKER]` | each worker's report | glue over `read`: the `--note`, else the newest kept reply |
| `roost fanout status [--json] ID` | one fan-out, each worker's state | per-pane fields from `status --json`; writes `gone` markers as `wait` does (§5.4) |
| `roost fanout list [--by LABEL] [--open] [--json]` | every fan-out on this server; `--open` keeps those not `done` | reads only |
| `roost fanout forget ID \| --done` | delete fan-outs | like `forget`; `roost forget --all` clears fan-outs too |

Exits shared by every fanout verb: 0 success; 2 usage, or fan-outs are off;
3 no such fan-out, or no such worker in it.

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
  dir           the directory every worker starts in, and whose repository
                worktrees come from: --cwd DIR, else the caller's $PWD, made absolute
  worktree      exists when made with --worktree
  base          the base commit, when made with --worktree
  sealed        exists once the first `wait` has run (§5.5)
  workers/<worker>/      made by mkdir, which is what claims the name
    claimed     epoch seconds, written first, right after the mkdir
    roost_id    the pane's stable roost ID
    tmux_pane   %N at start
    started     epoch seconds, written after the pane exists
    cmd         the command as handed
    harness     the harness it was matched to (§5.3), or "none" with --no-prompt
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
- A fan-out folder is deleted 30 days (`ROOST_RECORD_DAYS`) after it
  finished, or 30 days after it was created when it never finished and its
  server is not running. `fanout new` checks; `fanout forget --done` deletes
  the finished ones at once.

**Stable IDs are the worker's address**, so a worker survives `restore`
under the same ID, and a waiter after a restart still finds it.

### 5.3 Starting workers

`fanout new` fixes the directory once: `--cwd DIR`, else the caller's
`$PWD`, written to `dir`. Every worker starts there, whoever runs `add`.
`fanout new --worktree` also resolves the base once, in that directory, as
§4.3 does, and writes the commit to `base`. Every `fanout add` then spawns
with `--cwd <dir> --worktree --base <that commit>`: one fetch per fan-out,
not per worker (M6), and every worker of a best-of-N starts from the same
commit. Without `--worktree`, every worker shares `dir`'s checkout and its
index: the hazard #40 exists for, chosen by the caller.

`fanout add [--json] [--no-prompt] ID WORKER TASKFILE CMD...`:

1. Refuse: no such fan-out (exit 3); sealed (exit 4); a harness with no
   measured first-prompt form and no `--no-prompt` (exit 8, below).
2. `mkdir workers/<WORKER>`: it fails when the name is taken (exit 5), so
   two `add`s cannot both claim one name. Write `claimed`.
3. Copy TASKFILE to `task.md` (TASKFILE is required with `--no-prompt`
   too: it is the worker's record of its task, for `status` and a board).
4. Match the harness: the base name of CMD's first word (`/usr/local/bin/
   claude` is `claude`). A wrapper such as `env X=1 claude` is not matched;
   use `--no-prompt` for it.
5. Build the first prompt: `Read <task.md path> and follow it. When you have
   finished, run: roost fanout done <ID> <WORKER>`. Add it to CMD in the
   form the harness takes, from one table:

   | harness | first prompt | source |
   |---|---|---|
   | claude | last positional argument; roost also adds `--session-id <uuid it generates> --name <ID>-<WORKER>` unless CMD has them (unique on this machine, so Claude does not rename it, M4) | measured, M4 |
   | codex | last positional argument (`codex [OPTIONS] [PROMPT]`) | from `--help`, not run |
   | opencode | `--prompt TEXT` | from `--help`, not run |
   | anything else | refused, exit 8, until its form is measured | — |
   | `--no-prompt` given | CMD runs as handed; it must run `roost fanout done ID WORKER` itself, or someone must for it | — |

6. Spawn through Part 1: `roost spawn --cwd <dir> [--worktree --base
   <base>] --json <WORKER> CMD…`. With `--worktree` the window, folder and
   branch get Part 1's suffix (`claude-k7q`); without it the window is
   WORKER. Part 1's exits 1 and 20–25 pass through.
7. Write the `.sent_by` sidecar for turn 1 with the fan-out's `by` (what
   `send --from` writes), then `roost_id`, `tmux_pane`, `started`, and the
   rest.

If a step after 2 fails, `add` removes `workers/<WORKER>` before it exits,
so the name is free again. If `add` itself is killed between steps 2 and 7,
the folder stays with `claimed` and no `started`; §5.4 makes it `gone`
after the grace, so it never holds the barrier.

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
| `unstarted` | `claimed` and no `started`: `add` is running, or died |
| `unbadged` | the pane exists and has no badge: a harness still starting, or a `--no-prompt` command that never reports |
| `blocked` | badge `blocked`, including the trust watcher's (`blocked_on` says which) |
| `working` | badge `working` |
| `idle` | badge `done` or `idle` with no done marker: the turn ended, the worker has not said it is done |
| `error` | badge `error`, no marker |

**Done (decision 7, A).** `roost fanout done ID WORKER` writes the marker
with link(2): the first writer wins, a second exits 6 ("already done" or
"already gone") and changes nothing. No such fan-out or worker: exit 3. Anyone may run it: the worker, the
coordinator after reading it, a person, a board. `--note TEXT` (or `-` for
stdin) stores the worker's report beside the marker. Explicit arguments,
never `$TMUX_PANE` or environment: a codex worker's tool commands can run
with another codex pane's environment (#145).

**Gone (decision 8, A).** `fanout wait` and `fanout status` write `gone`
when ALL of these hold:

1. there is no `done` marker;
2. `started` — or `claimed`, when there is no `started` — is at least 15 s
   ago (the grace applies to every case below);
3. the fan-out's server is running;
4. and one of:
   - there is no `started` (reason `never started`);
   - the worker's stable ID names no pane on that server, and
     `roost_pending_state` says no pending restore record holds it (reason
     `pane closed`);
   - its pane is dead: `roost_died_pane` returns 0 (reason `agent died`).

`roost_died_pane` is not a pure check: on a death it clears the badge and
records the turn as `died`, exactly as it does for `wait-done` today. So
`fanout wait` and `fanout status` change a dead pane's state the same way
`wait-done` does.

A server that is not running is reported as `server down` and nothing is
written: a restart is not a death. `gone` is final. A pane that comes back later under the same ID
is a worker the fan-out has stopped counting; `status` shows it as `gone
(pane is back)`.

### 5.5 The barrier

`roost fanout wait [--json] ID [T]`:

- **The first `wait` seals the fan-out**: it writes `sealed`, and `add`
  refuses from then on. "Done means all" needs a fixed "all". A coordinator
  that dies half-way through its `add`s leaves a fan-out still `adding`;
  the next `wait` seals what is there.
- Every second, for each worker without a marker: check `gone` (§5.4). The
  fan-out is done when **every worker has a `done` or a `gone` marker**. A
  sealed fan-out with no workers is done at once (exit 0, one stderr line
  saying it had none).
- It keeps nothing in memory that matters. A second waiter — the same
  coordinator after a restart, another agent, a board — reads the same
  folder and gets the same answer. A coordinator that lost the id finds it:
  `roost fanout list --by "$(roost whoami)" --open` (stable IDs survive
  restore; `--open` keeps every fan-out not yet `done`).
- The first time it sees a worker `blocked`, `idle` or `error`, it prints
  one stderr line naming the worker and why (`blocked_on`, "its turn ended
  without `fanout done`", the error), so a coordinator never waits without
  a word on a worker that needs someone.
- T is in seconds, as for `wait-done`. Omitted, there is no limit.

| exit | meaning |
|---|---|
| 0 | every worker done |
| 7 | every worker done or gone, and at least one gone |
| 1 | timeout T passed; markers so far are kept |
| 2 | usage, or fan-outs are off |
| 3 | no such fan-out |

`--json` prints the `fanout status` document (§5.6) on exits 0, 7 and 1.

### 5.6 Status and list

`roost fanout status --json ID`:

```json
{"schema":1,"command":"fanout-status","fanout":"f-k7q-2x9","name":"login-fix",
 "created":1764572400,"by":"p-…","sealed":true,"state":"running",
 "dir":"/abs/…/repo","base":"96c4e22…","counts":{"done":1,"gone":0,"other":2},
 "workers":[{"worker":"claude","pane":"%14","roost_id":"p-…","harness":"claude",
   "state":"done","blocked_on":null,"session":"997260a0-…","worktree":"/abs/…/claude-k7q",
   "branch":"roost/claude-k7q","started":1764572401,"finished":1764573000,"note":true}]}
```

- The fan-out's `state` is `adding` (not sealed), `running` (sealed, not
  every worker marked) or `done`.
- `counts.other` is every worker in any state but `done` and `gone`.
- A worker's `pane` is the `%N` its stable ID names now (`null` when it
  names none); `roost_id` is the stable ID from the manifest.
- `finished` is the epoch in the `done` or `gone` marker, else `null`.
  `note` says whether a note is stored; `fanout read` prints it.

`fanout list` prints one line per fan-out (id, name, by, state, counts);
`--json` an array of the same top-level fields without `workers`. Plain
output is for people and may change; `--json` follows
`docs/airig/specs/2026-09-15-json-output-design.md`.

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
line to the event log through `roost_events_line`
(`scripts/lib/roost-events.sh`), with today's keys and no new ones:

| key | value on a fan-out line |
|---|---|
| `event` | `fanout-new`, `fanout-add`, `fanout-done`, `fanout-gone`, `fanout-finish` |
| `pane`, `window` | the worker's pane and window; `null` on `fanout-new` and `fanout-finish` |
| `session_id` | the worker's, when known |
| `from`, `to` | the worker's state before and after (`fanout-finish`: the fan-out's) |
| `turn` | `null` |
| `reason` | `<fanout id> <worker>`, cut by `roost_events_line`'s own rule so the line stays under its byte cap |

So `roost events --pane ID` shows a worker's fan-out lines with its other
lines, and a board follows `roost events --follow` instead of polling
`fanout status`.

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

---

## 9. The fresh read, and the answer to each finding

One reader on another model read this file and the files it names, with
nothing from the conversation, on 2026-12-01. Its paraphrase of what the
spec proposes and of today's system matched what was meant. Every finding
was answered **Fix**; none was contested, declined or deferred.

Blocking, all fixed:

1. The trust watcher could not report through `roost-agent-state` (pane
   from `$TMUX_PANE`, the process-tree filter, `@roost-blocked-on` written
   only by the PermissionRequest hook). §4.10 now writes from outside, the
   `roost_died_pane` way, and says so; §2 records who may write a badge.
2. Nothing cleared the trust badge for a spawn with no first prompt.
   §4.10 phase 2 clears it when the dialog leaves the screen.
3. No fanout verb said which repository or directory it used. `fanout new
   --cwd`, and the manifest's `dir` (§5.2, §5.3).
4. Who draws the suffix, and what NAME `add` passes to spawn. Spawn draws
   it; Claude's `--name` is `<ID>-<WORKER>`, which needs none (§5.3 steps 5
   and 6).
5. A worker folder with no pane could hold the barrier for ever. The
   `mkdir` claims the name, `claimed` is written first, `add` cleans up on
   failure, and `never started` is a `gone` reason (§5.3, §5.4).
6. How "or its pane is dead" grouped. §5.4 is now a numbered list; the grace
   applies to every case.
7. `--open` and `--no-prompt` were used and not defined. Both are in the
   §5.1 table; the fan-out state `open` is renamed `adding`.

Non-blocking, all fixed: "a board", "barrier" and "best-of-N" defined at the
top; #40's requirements and acceptance list in §4.0; the pending restore
record, the JSON output spec and the adapters file named; the live-pass
rules listed in §1; the six null keys named; the private ref's name for
`--exact` and `fanout new`; the order of creation and what stays after exit
25; which panes count as "in" a worktree; where `worktree list` finds the
base (git config); exit 3 for "no such" across fanout verbs; T's default,
the zero-worker case and stderr lines for `idle` and `error`; the
`unbadged` and `unstarted` states; `roost_died_pane`'s side effect; the
counts, `finished` and `pane` in the JSON; retention for a fan-out that
never finished, and `forget --all`; how the harness is matched; the event
line's keys; how a person answers the trust dialog; what "byte for byte"
compares.
