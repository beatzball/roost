---
title: Driving a Fleet
description: Script your agents with send, read, screen and wait-done — from your shell, from inside roost, or over ssh.
sidebar:
  order: 4
---

## From your shell

roost exposes tmux's scripting as small agent-shaped commands, so you (or a script, or one agent) can drive the others:

```sh
roost send api "run the tests"   # paste a prompt + Enter into the "api" agent
roost read api                   # print the reply that agent just gave
roost screen api 20              # print what is ON its screen: last 20 non-blank lines
roost wait-done api              # block until "api" is done/idle (exit 6: it asks you something)
roost wait-done api 300          # ...with a 5-minute timeout
```

Targets are `[SESSION:]WINDOW` — a bare name (`api`) resolves against the default `main` session; qualify it (`roost send b:api …`, or by index `b:2`) to reach an agent in another session.

A target that matches no pane, window or session exits `2` with one line, `roost send: no such target 'apu'`, and nothing is typed, read or closed. This is true for every command that takes a target. It also catches an empty variable in a script: in zsh, `roost send $w "update the changelog"` with `$w` empty and unquoted drops the word, so the message becomes the target, and that target matches nothing. Quote the variable (`"$w"`) and an empty target is refused as a usage error instead.

Combine them to orchestrate parallel work:

```sh
for w in api web worker; do roost send "$w" "update the changelog"; done
for w in api web worker; do roost wait-done "$w"; done
echo "all three agents finished"
```

## From inside roost

An agent (or you) can coordinate the fleet from inside roost.

- `roost whoami` — this pane's stable ID
- `roost whoami --nick` — this pane's name, or its usual address if unnamed
- `roost spawn NAME [cmd]` — open a co-agent **window** without attaching; prints its `%N`
- `roost spawn --worktree NAME [cmd]` — the same, in a git worktree and branch of its own; prints its `%N` and the path (see below)
- `roost split [-h|-v] [-t P] [-n NAME] [cmd]` — a helper **pane** in your current window (prints its `%N`); compose layouts by splitting a specific pane, `-n NAME` labels it (border, tab, switcher) instead of showing the raw process name
- `roost view [-n NAME] cmd…` — show `cmd` to the **human**: a pane beside you if your pane is wide enough, a window if it is not. Never steals focus, and a second call with the same `NAME` replaces the first view instead of adding another. See below
- `roost send TARGET "…"` — reliably paste a prompt into an agent and submit it (refuses a 🛑 blocked target; see below)
- `roost wait-done TARGET` / `roost read TARGET` — wait for it to finish, then read the reply
- `roost screen TARGET` — what is on that pane's screen, chrome and all
- `roost reply "…"` — record what *you* just said, so another agent's `read` gets it
- `roost ask` — say *your* turn ends on a question for the person, so your pane reads ❓ `asking`, not ✅ `done` (see below)
- `roost close TARGET` — end one agent its harness's own way, then close its pane (see below)
- `roost revive TARGET` — bring one agent's conversation back in its pane, after a crash or an `/exit` (see below)

`spawn` (window) is for a co-agent you `wait-done` on independently. `split` (pane) is for a helper you `send` / `read` in-place. `view` is for neither — it is for a **human**, and it picks pane or window for you. State is **per-pane**, so `wait-done %N` waits on that one pane whichever way it was created; give it a window target instead and it waits for every agent pane in that window.

### Pane addresses

Use a stable address such as `p-k7q-2x9-z` when you want to find the same
pane after a restore. `roost whoami` prints yours, and `roost status` lists
each one with its pane name, current tmux number and role, when set.
For stable IDs, uppercase works
and you can move or leave out the hyphens after the initial `p-`. An invalid
`p-` address prints `not a valid pane id` and exits `2` before typing anything.

The pane border shows the pane's name before the tmux number:
`swift-otter %12 claude`. A pane with no name shows its ID there. The
`prefix a` switcher shows the ID too. A pane you open by hand (`prefix -`,
`prefix _`, `prefix c` or a new session) gets its ID a moment after it opens.
A pane started with a command of its own, such as `tmux split-window htop`,
gets one at the next `roost status` or `roost whoami`.

`send`, `read`, `screen`, `wait-done`, `answer`, `close`, `revive`, `forget`,
`events --pane` and `split -t` all accept a stable ID for a live pane. You can
use the pane's name, such as `swift-otter`, wherever its stable ID works.
Names are unique on this machine. A bare name only addresses a local pane.
It never reaches a window or another machine, even if no pane matches.
You can still use `%N`, a window name or `session:window.pane` where the command
allows it. `spawn`, `split` and `view` print the new pane's `%N`. Look up its
name or stable ID in `roost status` when you need to keep the address for later.
Any target containing a colon uses tmux syntax, for example `main:p-worker`
or `p-proj:web.1`. A bare name starting with `p-` is read as a pane ID.
To select a saved session called `p-proj`, use `roost restore --only =p-proj`
or `--only =p-proj:0` for its first window. If a stable target moves or
disappears before a command starts work on it, the command exits `2`.
Once work starts, the command reports the outcome of what it already did.

### If you are the worker

Another pane gave you a task, and is waiting on your reply:

- **Your result is your final reply.** That is what `roost read --turn N` returns to the pane that asked. Do not `roost send` it back.
- **Never `send` to a busy pane.** A `working` coordinator cannot verify delivery, and two workers finishing together collide on one input line. `send` holds a per-pane lock since 0.9.0, so the second one waits, and may give up with exit 1.
- **A message that arrives mid-turn is folded into the running turn by the harness.** So message N is not turn N. Identify messages by an id in the text, not by turn order.
- **Empty output from `send` with exit 0 means submitted, with no turn number.** The stderr line that starts `roost send: no turn number:` says why. It is not a failed delivery: do not send it again.

## Give each agent its own checkout: `roost spawn --worktree`

Two agents in one checkout share one git index. When one agent runs
`git add`, the next commit can include the other agent's files. Give each
agent its own git worktree. A worktree is a second checkout of the same
repository, on its own branch:

```sh
roost spawn --worktree fix-login claude
# %12 /src/api/.claude/worktrees/fix-login-k7q
read -r pane path <<<"$(roost spawn --worktree fix-login claude)"
```

roost makes the worktree, then opens the window in it. It prints the pane
and the worktree path. The path is last, so a path with spaces survives
`read -r pane path`. With no command, the window is a plain shell in the
worktree.

roost's own flags go **before** `NAME`. Every word after `NAME` works as it
did before. Without any of these flags, `spawn` does exactly what it did
before:

| flag | what it does |
|---|---|
| `--worktree` | make a worktree and a branch, and start the pane in the worktree |
| `--base REF` | start from `REF` (with `--worktree`). No fetch |
| `--exact` | use `NAME` as given, with no suffix (with `--worktree`). A clash is refused |
| `--cwd DIR` | start in `DIR`, and use `DIR`'s repository. The default is your current folder. Also works without `--worktree` |
| `--json` | print one JSON document instead (see below) |

**One name for three things.** `NAME` gets a three-letter random suffix:

| thing | value | example |
|---|---|---|
| window | `<name>-<sfx>` | `fix-login-k7q` |
| worktree | `<main checkout>/.claude/worktrees/<name>-<sfx>` | `…/.claude/worktrees/fix-login-k7q` |
| branch | `roost/<name>-<sfx>` | `roost/fix-login-k7q` |

The suffix is new every time. A branch that is still open in a pull request
often looks free on your machine, and a new worker on the same name could
push over it. roost also checks the local branches, the remote-tracking
branches and the folder, and draws a new suffix if one is taken. List every
fleet branch with `git branch --list 'roost/*'`.

**The base.** By default roost fetches the remote's default branch (`origin`,
or the only remote) and starts there. Your local default branch does not
move, and the new branch tracks nothing. A coordinator on a feature branch
that wants its workers to have its unpushed commits passes `--base HEAD`.
With no remote, roost starts from `HEAD` and says so. Your uncommitted changes
are never copied into the worktree and never touched.

**The place.** The worktree is always under the repository's **main**
checkout, also when you spawn from inside another worktree. If git does not
ignore `.claude/worktrees/` yet, roost adds `/.claude/worktrees/` to the
repository's own `.git/info/exclude` once, and says so. That file is local and
never committed. Without it, `git status` in the main checkout shows the
worktrees, and a `git add -A` there would commit them.

**Copy ignored files.** A new worktree has no `.env`. List the files to copy
in the repository's local git config:

```sh
git config --add roost.worktreeCopy .env
git config --add roost.worktreeCopy config/local.yml
```

Each path is relative to the main checkout. roost copies it only when it
exists there and git ignores it. Anything else is skipped with one line on
stderr, and so is `.claude`, `.claude/worktrees` or anything in it: that is
where the other worktrees live. Name the files inside `.claude` instead. roost reads only the local config, never a committed file, so a
repository you clone cannot make roost copy anything. roost does not run a
setup command; the agent installs dependencies itself.

### Exit codes for `roost spawn --worktree`

Each refusal prints one line on stderr. Before every check passes, roost
makes nothing.

| exit | meaning |
|---|---|
| `0` | made: the pane and the path are printed |
| `1` | tmux could not make the pane. roost removed the new worktree and its branch again |
| `2` | usage: a bad flag, a `NAME` with `/`, or a `NAME` git refuses as a branch |
| `20` | the folder is not in a git repository |
| `21` | the repository is bare: it has no main checkout |
| `22` | the branch exists, locally or on a remote (with `--exact`, or after 5 draws). Also: the repository has a branch named exactly `roost` |
| `23` | the folder exists, even an empty one |
| `24` | no base: `--base` names no commit, the fetch failed, or there are several remotes and none is `origin` |
| `25` | git refused to make the worktree; git's reason is on the line |

### Remove a worktree: `roost worktree remove`

```sh
roost close %12                          # first, end the agent in it
roost worktree remove %12                # by the pane it was made for, live or gone
roost worktree remove ./.claude/worktrees/fix-login-k7q
roost worktree list                      # every worktree under .claude/worktrees/
```

A word with a `/` in it is a path; any other word is a pane target. roost
removes only a worktree under `.claude/worktrees/` that git knows. It never
uses `--force`, and it **keeps the branch**, because the branch holds the
work. It prints the `git branch -d` to run once that work is merged.

| exit | meaning |
|---|---|
| `0` | removed. stdout is the path; stderr counts the git-ignored paths that went with it |
| `2` | not a worktree roost can remove: outside `.claude/worktrees/`, unknown to git, or a target that names no worktree |
| `26` | a live pane on this server is in it. `roost close` that pane first; roost never closes a pane for you |
| `27` | the worktree may hold work: modified or untracked files (whatever `status.showUntrackedFiles` says); any file marked `--assume-unchanged`, edited or not; a file marked `--skip-worktree` that is on disk; anything in its own `.claude/worktrees`; another worktree anywhere inside it; or a detached HEAD commit that no branch or tag holds (roost prints the `git branch` line that keeps it). Nothing was removed. With `core.ignoreStat=true` git can mark files assume-unchanged itself; removal refuses whenever it has |

git deletes ignored files in a worktree without a word, so a build or a local
note in it goes with the folder. That is why roost counts them. To throw
uncommitted work away, run `git worktree remove --force` yourself.

`roost worktree list [--cwd DIR] [--json]` prints one line per worktree: the
live pane in it (or `-`), the branch, the base roost started it from (`-` for
one roost did not make), and the path.

### The trust dialog

A harness that starts in a folder it has never been told to trust stops on a
dialog first: Claude Code asks "Yes, I trust this folder", codex asks "Trust
this folder?". No hook fires while it is open, so the pane had no badge, and a
`roost send` would press Enter into it. On Claude Code that picks "No, exit".
On codex it trusts the whole repository.

So `roost spawn` watches every pane it starts with a command, with or
without `--worktree`. When one of these dialogs is on the screen, roost
badges the pane 🛑 `blocked` and sets `blocked_on` to
`trust dialog: <folder>`. `send` then refuses the pane with exit `3`,
`status` and `wait-done` show it, and `roost events` logs it. Answer the
dialog in the pane yourself: the watcher presses no key, `send` refuses
when the badge or the screen it reads at that moment shows the dialog, and
`roost answer` refuses it (exit `8`: there is no dialog record). `send` also
reads an unbadged pane's screen and refuses a dialog it finds there the
same way.

**Sending right after `spawn`.** A harness takes a moment to draw, and a
`send` that got there first used to leave its text and its Enter waiting
for the dialog ([#311](https://github.com/beatzball/roost/issues/311)).
Now `spawn` and `split` stamp each pane they start with a command, and a
`send` to such a pane that is younger than `@roost-send-start-timeout` (15
seconds by default) and has no badge waits until the pane has drawn
something to judge:

- a trust dialog, which it refuses with exit `3`;
- codex's ready screen. Codex draws its banner and input line *before* it
  decides whether to ask about trust, sometimes seconds before, so its
  banner alone does not count;
- any other screen that holds still for one second.

Two cases are still not covered. A command that prints something of its
own before the harness draws (a wrapper script with a startup line) can
hold still for that second, and the send goes on before the dialog. A
harness slower than the bound is sent to as before: at the bound a pane
that never draws, or never stops changing, is still reached. For either,
give the first prompt on the command line, or wait until `roost screen`
shows the harness's input prompt, and do not send if it never does.

Then, right before the paste, before the Enter and before every retry,
`send` looks again, on every pane, young or old: at the badge, and, on a
pane with no badge, at the screen. A 🛑 `blocked` badge or a trust dialog
stops it with exit `3` and no Enter. Only the dialog's own lines count,
so a message that quotes its words is still delivered. When a dialog
stopped it after the paste, `send` presses no other key either (the dialog
has the keys, not the input box), so the text may still be in the input
box under the dialog: clear it once the dialog is answered. `--force`
skips the wait and the looks. A pane made before this, or by `restore`,
`new` or tmux itself, has no stamp and is not waited on.

```sh
tmux -L roost set-option -g @roost-send-start-timeout 30   # 0: never wait
```

Once the dialog is gone from the screen, the badge goes too. The watcher looks for 30 seconds after the spawn, then waits up to
an hour for the answer. If the harness's own hook fires first, the watcher
does nothing. Both harnesses trust a repository as a whole, so a worktree
of a repository you have already trusted never stops on this dialog.

## Give N workers one task each: `roost fanout`

A coordinator often splits work across several workers. It gives each worker
one task, waits until every worker has finished, and then reads each report.
`roost fanout` does that in four commands, and keeps the fan-out in plain
files on disk. A coordinator that restarts can wait on the same fan-out again
and gets the same answer.

```sh
f=$(roost fanout new)                       # f-k7q-2x9
roost fanout add "$f" api api-task.md claude
roost fanout add "$f" web web-task.md codex
roost fanout wait "$f" 3600                 # until every worker is done or gone
roost fanout read "$f"                      # each worker's note, or its last reply
```

| command | what it does |
|---|---|
| `roost fanout new [--name LABEL] [--cwd DIR] [--worktree [--base REF]] [--from LABEL] [--json]` | make an empty fan-out and print its ID. The folder every worker starts in is fixed here: `--cwd DIR`, else your current folder |
| `roost fanout add [--json] [--no-prompt] ID WORKER TASKFILE CMD...` | start one worker in a new window, and print its pane. `WORKER` holds only `A-Z a-z 0-9 . _ -` and does not begin with `.` or `-`, because it goes into the worker's done line as one shell word |
| `roost fanout done [--note TEXT\|-] ID WORKER` | mark a worker done. `--note` keeps its report (`-` reads it from stdin). An empty or whitespace-only note is not kept, so `read` falls back to the worker's kept reply |
| `roost fanout wait [--json] ID [T]` | wait until every worker is done or gone. `T` is a limit in seconds |
| `roost fanout read [--json] ID [WORKER]` | each worker's note, else its newest kept reply |
| `roost fanout status [--json] ID` | one fan-out, and the state of each worker |
| `roost fanout list [--by LABEL] [--open] [--json]` | every fan-out on this server. `--open` leaves out the finished ones |
| `roost fanout forget ID \| --done` | delete one fan-out, or every finished one. Only the record goes: no pane, worktree or branch |

### How a worker starts, and how it says it is done

`add` copies `TASKFILE` into the fan-out, then starts `CMD` with `roost
spawn`. It puts the first prompt on the command line, not through `roost
send`, so the prompt cannot land in a trust dialog:

```text
Read <the copy of TASKFILE> and follow it. When you have finished, run this, with your report as the heredoc's body (quoted, so no quote or $ in it can break the command), and end the body with a line that is exactly ROOST_REPORT_END: roost fanout done --note - <ID> <WORKER> <<'ROOST_REPORT_END'
```

The heredoc ends at the first line that is exactly `ROOST_REPORT_END`, a
word no report holds by accident. Any other line, `REPORT` included, is part
of the report.

A worker is **done** only when someone runs that last line. A turn that ends
without it does not count: the worker shows as `idle`, and `wait` says so
once on stderr. The worker can run the line itself, or the coordinator, a
person or a board can run it for the worker after reading its report.

The report goes in the note because the worker runs the line inside its
turn, so `wait` can end before that turn does. `read` gives the note at
once. A kept reply comes only when the worker's turn ends. So a worker that
ran `done` with no note can show `no report yet` for a moment after `wait`
ends; `read` it again after its turn ends.

roost knows where each harness takes its first prompt:

| harness | first prompt |
|---|---|
| `claude` | the last argument. roost also adds `--session-id` (a new UUID) and `--name ID-WORKER`, unless `CMD` has them, so the session id is known before the agent starts |
| `codex` | the last argument |
| `opencode` | `--prompt TEXT` |

For any other command, `add` exits `8`. Start it with `--no-prompt`: `CMD`
then runs as you gave it, and it (or you) must run `roost fanout done ID
WORKER`. The harness is the name of `CMD`'s first word, so a wrapper such as
`env X=1 claude` also needs `--no-prompt`.

### Worker states

| state | when |
|---|---|
| `done` | someone ran `roost fanout done` for it |
| `gone` | its pane closed, its agent died, or it never started (see below) |
| `unstarted` | `add` claimed the name and has not made the pane yet, or died first |
| `unbadged` | the pane has no badge yet: a harness still starting, or a `--no-prompt` command |
| `blocked` | 🛑, a dialog or a trust dialog. `status --json` gives `blocked_on` |
| `working` | ⏳ |
| `asking` | ❓, its turn ended on a question to the person. `wait` returns early (below) |
| `idle` | its turn ended, and nobody ran `fanout done` for it |
| `error` | 💥 |
| `server down` | the server is not running. A restart is not a death, so roost writes nothing |

**Gone.** `wait` and `status` mark a worker `gone` when its pane has closed,
when its agent died inside the pane (the check `wait-done` makes), or when
`add` claimed it and never started it. Never earlier than **15 seconds**
after the worker started: a harness that is slow to start is not called gone.
`done` and `gone` are final, and only the first one counts.

### The barrier: `roost fanout wait`

The first `wait` **seals** the fan-out: after that, `add` is refused with
exit `4`, so "every worker" means a fixed set. Then it checks each worker
every second, and ends when every worker is `done` or `gone`. It keeps
nothing in memory: a second `wait`, from the same coordinator after a
restart, another agent or a board, reads the same files. A coordinator that
lost the ID finds it again:

```sh
roost fanout list --by "$(roost whoami)" --open
```

| exit | meaning |
|---|---|
| `0` | every worker is done |
| `7` | every worker is done or gone, and at least one is gone |
| `6` | a worker is ❓ asking: its turn ended on a question, and it waits on an answer before it can be done. One stderr line names each asking worker and its pane |
| `1` | the limit `T` passed. What was marked stays marked |
| `2` | usage, or fan-outs are off |
| `3` | no such fan-out |

`--json` prints the `status` document on `0`, `7`, `6` and `1`.

**A worker that asks ends the wait early.** It has not run `fanout done`, and it will not until somebody answers it, so waiting on would only run out the limit. Answer it (`roost read` its pane, then `roost send` it the answer), or take the question to your own person, then run `wait` again. The fan-out stays sealed, and the new `wait` reads the same files.

### Every worker in its own worktree: best-of-N

Give the same task to several harnesses, each in its own worktree, and keep
the best result:

```sh
f=$(roost fanout new --worktree --name login-fix)
roost fanout add "$f" claude   brief.md claude
roost fanout add "$f" codex    brief.md codex -c check_for_update_on_startup=false
roost fanout add "$f" opencode brief.md opencode
roost fanout wait "$f" 3600
roost fanout read "$f"
roost fanout status --json "$f"        # the worktree and branch of each worker
```

With `--worktree`, `new` resolves the base **once**, as `roost spawn
--worktree` does, and every `add` starts its worker from that one commit, in
a worktree of its own named `WORKER-<suffix>`. roost never picks the winner
and never deletes a branch: compare the branches, keep one, then `roost
close` each other worker and `roost worktree remove` its worktree. Without
`--worktree`, every worker shares one checkout and one git index.

### Exit codes for the other fanout commands

| exit | meaning |
|---|---|
| `0` | success |
| `2` | usage, or fan-outs are off. For `add`, also a `WORKER` name outside the rule above, or a `TASKFILE` that is not a readable file |
| `3` | no such fan-out, or no such worker in it |
| `4` | `add`: the fan-out is sealed |
| `5` | `add`: the fan-out already has a worker with that name |
| `6` | `done`: the worker is already done or gone. Nothing changed |
| `8` | `add`: no known first-prompt form for that command, and no `--no-prompt` |
| `1`, `20`–`25` | `add`: `roost spawn`'s own exit, passed through (see above) |

`read ID WORKER` prints the report alone, and exits `1` when the worker has
neither a note nor a kept reply yet.

### Where a fan-out lives

One folder per fan-out, plain files:
`${XDG_STATE_HOME:-~/.local/state}/roost/fanouts/<server>/<ID>/`. Every file
is written once, whole, so two writers can never share one and a reader never
sees half a file. Set `ROOST_FANOUT_DIR` to keep them somewhere else, or to
`""` to turn fan-outs off. A fan-out is deleted 30 days after it finished
(`ROOST_RECORD_DAYS`), or 30 days after it was made if it never finished and
its server is gone. `roost forget --all` deletes every fan-out.

`roost events` logs `fanout-new`, `fanout-add`, `fanout-done`, `fanout-gone`
and `fanout-finish`, with the fan-out ID and the worker in `reason`. A board
can follow `roost events --follow` instead of asking `status` again and
again.

## Run an action: `roost do`

The actions behind the omnibar (`prefix o`), each a plain command, so a person, a script or an agent can run one without the popup:

```sh
roost do spawn opus-builder               # a preset, in a new window
roost do spawn sonnet-reviewer split      # beside you; or worktree
roost do open docs/plan.md                # in preen, beside you
roost do move join %14                    # join | break | window PANE @N | session PANE NAME
roost do send .claude/reports/brief.md p-k7q-2x9-z
roost do close-done %14 %15               # or --all: every ✅ done pane but yours
```

Every input is positional. A missing input, or one that fails its check (not a live pane, not an existing file, not a listed preset), exits 2 and says what was expected. An action that needs the pane you run it from (`spawn … split`, `open`, `move join`) exits 1 outside roost.

| Action | Inputs | What it runs |
|---|---|---|
| `spawn` | `PRESET [window\|split\|worktree]` | `roost spawn NAME CMD`, `roost split -h -n NAME CMD`, or `roost spawn --worktree --cwd . NAME CMD`. Prints `spawned ID in window NAME` |
| `open` | `FILE` | `roost view -n preen preen FILE`, with the absolute path. No preen on `PATH`: exit 1 |
| `move` | `join\|break PANE`, `window PANE @N`, `session PANE NAME` | one `tmux join-pane` or `break-pane`, then a save. `join` refuses your own pane and a pane already in your window |
| `send` | `BRIEF PANE` | `roost send --from YOU PANE "Read ABS-PATH and follow it."`; `send`'s exit codes pass through. PANE must not be at a shell prompt, because the text is typed into it: a pane whose own process is a bare shell exits 2, badge or not. A young agent with no badge yet is sent to |
| `close-done` | `PANE…` or `--all` | `roost close PANE` for each ✅ done pane, never `--force`. A pane that is not done, or that shares a window with other panes, is refused, printed, and the rest go on. Exit 0 when all closed, 1 when any was refused |

**Focus.** Run from the command line, no action moves anyone's focus — the rule `roost spawn` and `roost view` keep. The popup passes `--focus CLIENT`, and then a `spawn` that succeeded moves that client to the new pane. If that move fails, the spawn still counts: exit 0, and tmux's error is the second line.

Three forms list things, for a program (the popup is only glue over them):

```sh
roost do --list [--json]              # NAME<TAB>SOURCE<TAB>INPUTS; bare `roost do` is the same
roost do --inputs move window         # the next input kind after these picks: pane
roost do --choices file --pane %12    # VALUE<TAB>LABEL rows, best first
```

The kinds are `preset`, `placement`, `how`, `pane`, `agent` (every pane but yours that is not at a bare shell prompt, badged or not), `window`, `session`, `done`, `file` and `brief`. `--choices file` reads the pane's last reply (`roost read --json`) and then its screen, and lists every regular file they name that exists, the last named first. `brief` adds `.claude/reports/*.md` of your checkout and of its main checkout, newest first.

### The actions file

Your own presets and actions go in `${XDG_CONFIG_HOME:-~/.config}/roost/actions`. Plain text, one entry per line:

```
# a comment; blank lines are ignored
preset opus-builder     claude --model claude-opus-5-5 --effort high
action diff-here        roost view -n diff git -C {cwd} diff
action review-file      roost send {pane} "Review {file}, then say done."
preset codex -
```

- `preset NAME COMMAND` is a harness command `spawn` offers. `action NAME COMMAND` is an action of your own: `roost do NAME`, and a row in the popup.
- `NAME` is lower-case letters, digits and `-`, at most 32 characters. A `COMMAND` of `-` removes an earlier entry of that kind and name. No line continuation: a long command belongs in a script the line calls.
- Three files are read in order, and a later line with the same kind and name replaces an earlier one in its place: roost's own `config/actions` (the shipped presets — copy a line into your file to change it), each installed extension's actions, then yours. A line with a bad name, an unknown kind, or a built-in's name is skipped with a warning naming the file and line; the popup shows the first warning above the list.

The shipped presets are `opus-builder`, `sonnet-reviewer`, `sol-reviewer`, `fable-reviewer`, `claude`, `codex` and `opencode`.

**Placeholders.** `{pane}` is a pane you pick, filled with its `%N`. `{file}` is a file you pick, filled with its absolute path, so it never starts with `-`. `{cwd}` is the directory of the pane you ran it from, never asked. An action asks for its `{pane}` and `{file}` in the order they first appear, once each.

**No value is pasted into the command.** Each placeholder is rewritten to a variable reference — `"${ROOST_DO_FILE}"` outside quotes, `${ROOST_DO_FILE}` inside `"…"` — and the command runs as `sh -c` in that directory with `TMUX_PANE` set to your pane. A file named `$(touch x).md` or `a;b.md` arrives as one plain word, and `"{file}_backup"` is the path with `_backup` after it. A placeholder inside `'…'` would not expand, so that line is refused when the file is read, as is a line whose quotes are left open, and a placeholder anywhere after a `$(`, `${` or backtick inside `"…"`, where the quoting is the inner command's. A command that reads its text a second time — `sh -c`, `eval`, `ssh` — undoes this protection: the value is a plain word to your action, but becomes code again to that command.

An action runs inside the popup, and the popup closes when it ends; one that should stay on screen uses `roost view` or `roost split` itself. An action that spawns through its own command line does not move your focus: `roost do` cannot know it made a pane.

## Show a human something: `roost view`

`spawn` and `split` open things you will talk to. `view` opens a thing a person will *read* — a diff, a plan, a log tail, a build watcher:

```sh
roost view git diff main...HEAD
roost view -n tests 'npm test -- --watch'
roost view -n logs tail -f /tmp/build.log
```

It names no command of its own: whatever you hand it is what runs, so a pager, a renderer and `tail -f` all reach a human the same way. Four things it decides for you:

- **Pane or window.** If your own pane is at least `ROOST_VIEW_MIN_COLS` columns wide (default 180, so both halves still clear 80) the view splits in beside you. Narrower than that and it opens a window instead, rather than squeezing two unreadable columns out of one pane.
- **No focus stealing.** The human keeps looking at whatever they were looking at. The directions for reaching the view are printed instead.
- **Replace, not stack.** A second `roost view` with the same `NAME` (default `view`) kills the previous one first, anywhere on the server. That is what makes the next handover *current* rather than the fifth tab in a row. Panes under another name, and panes a human opened by hand, are never touched.
- **The right key to press.** The prefix is read live, so the printed directions are right even for someone who rebound it.

```
%14
roost view: open in the pane to the right (%14).
roost view: press ctrl-s then l to go there; ctrl-s then h comes back.
```

The pane id goes to **stdout** — so `v="$(roost view …)"` captures one id and nothing else — and the directions go to **stderr**, where the human reads them.

A view is a handover, not a dashboard: most commands read their subject once, at startup, so what is on screen is the moment it opened. Call `view` again when there is something new to show.

## `read` returns the reply, not the screen

`roost read` is not a screenshot. Each agent records its last message onto its own pane as the turn ends — the Claude Code hook, the agy title script, the opencode plugin and the GitHub Copilot CLI extension all do this — and `read` returns that recording, whole. No line count is needed, and none is applied.

This matters because a full-screen agent draws furniture. The bottom of a Claude Code, opencode or copilot pane is an input box and status bars, so scraping the last few lines returns those, not the answer. A copilot pane is the starkest case: it draws on the alternate screen, so its last visible lines are a box outline and the footer `← open sidebar · / commands · ? help · tab next tab`, with the agent's answer scrolled out of reach above.

When nothing has been recorded, `read` falls back to scraping the screen and **says so on stderr**:

```
roost read: no recorded reply for 'api' — showing the pane's screen instead.
```

The notice goes to stderr, so `roost read api | grep …` and loops over several agents stay clean. Three things cause it:

- **The target is not an agent** — a shell, a log tail, a pager. Nothing is wrong; use `roost screen` for those.
- **The target is an agent that cannot record.** Its harness has no roost adapter, or its Claude `Stop` hook predates this feature. Run `roost doctor` on that machine — it names the exact fix.
- **The target answered only through a subagent.** A subagent's output is never published as the pane's reply — it was not addressed to the caller — so a turn that delegated and then said nothing itself records nothing.

Never treat a fallback result as an agent's answer. If the notice appeared, the reply was not collected.

### Render the markdown: `roost read --render`

Agents answer in markdown. `roost read` prints it raw, because that is what a
script wants. Add `--render` (or `-r`) when a **person** is reading it, and the
reply is piped through [preen](https://github.com/beatzball/preen) instead —
which renders diffs as well as markdown, and agents send a lot of diffs:

```sh
roost read --render api
roost read -r %12
roost read -r api 20        # the line count still describes the screen
```

The flag goes in front of the target, and **only** in front of it. A flag in
the line-count slot is refused with a usage line rather than quietly read as a
number — `roost read api --render` used to print unrendered text at exit 0 and
say nothing.

It is opt-in and changes nothing else: plain `roost read` still emits the reply
byte for byte, so existing pipelines and `grep`s are unaffected.

**A screen fallback is never rendered.** A recorded reply is markdown because
an agent wrote it; a pane's screen is terminal output, and a markdown renderer
deletes the characters in it that look like syntax — `<ttyUSB0>` disappears,
`2*3*4` becomes `234`, `_low_` becomes `low`. Losing bytes out of the one
output you read to work out what a pane is doing is worse than not colouring
it, so the screen goes through untouched and `--render` says why on stderr.

**`--render` is for eyes, never for a parser.** Rendering is lossy by design:
`use Vec<T> here` comes back as `use Vec here`, because a renderer reads `<T>`
as markup. roost catches the case where a render comes back visually empty and
prints the raw text instead, but it cannot catch a render that merely lost
*some* of its characters. Anything that reads the output — a script, a `grep`,
another agent — should use plain `roost read`.

Neither a missing nor a failing `preen` costs you the text. In both cases the
raw text is printed, the reason goes to stderr, and the exit status is still
zero — the reply is the payload, the rendering is a convenience.
### A reply is never served as fresher than it is

A recorded reply stays on the pane until the next turn replaces it, which is
deliberate — clearing it at the start of a turn would throw away an answer you
were merely slow to collect. So `roost read` says on stderr when what it is
handing you is not current:

- the pane is **working** or **blocked** — the turn this reply would belong to
  has not finished, so the reply is from an earlier one;
- the pane is **errored** — that turn failed and published no answer at all, so
  again the reply predates it.

A turn that finishes having said nothing — it ended on a tool call, or was
interrupted — clears the reply instead, so `roost read` gives you the
self-announcing screen fallback rather than the previous turn's answer wearing
this turn's badge.

### Agents with no adapter

An agent whose harness roost has no plugin for can still take part, the same way it can badge itself with `roost state`:

```sh
roost reply "the tests pass; two lint warnings in src/api.ts"
roost state done
```

Record the reply **before** reporting `done`. `wait-done` returns the moment the badge stops being `working`, so the other order leaves a gap in which a reader gets a screen scrape instead of the answer. The order matters for one more reason: `roost reply` reads the reply for a question, and `roost state done` then shows ❓ `asking` for a reply that ends on one (see below).

A reply longer than 12 KB is stored truncated, keeping the beginning, with a marker line saying how much was dropped.

To appear in `roost status --json` with a session and a directory, it can say who it is once, when its session starts:

```sh
roost identify --session "$MY_SESSION_ID" --cwd "$PWD" --harness mytool --transcript "$MY_LOG"
```

`--transcript` is optional. The session id is 1–128 letters, digits, `.`, `_`, `:` or `-`; the harness name is 1–32 lower-case letters, digits, `_` or `-`; the two paths must be absolute, one line, and at most 1024 bytes. Anything else is refused with exit `2` and a line on stderr, and nothing is recorded. Calling it again with the same values costs one tmux read and writes nothing. Outside roost it does nothing and exits `0`, like `roost state`.

### `roost send` proves a new turn began, and names it

Delivering the text is not the same as the agent acting on it. Between the Enter and the agent's prompt-submit hook stamping ⏳ `working`, its badge still reads ✅ from the **previous** turn — so `wait-done` returns at once and `read` hands back the previous turn's reply. A well-formed answer to somebody else's question, at exit 0, silently.

So on a target whose badge reads ✅ `done`, ❓ `asking` or 💤 `idle`, `send` waits — briefly, and bounded — for a new turn to begin, and prints one line naming it:

```sh
out="$(roost send api "run the tests")"; rc=$?
read -r pane turn <<<"$out"
if [ -n "$turn" ]; then
  roost wait-done --turn "$turn" "$pane" 300
  roost read --turn "$turn" "$pane"        # the reply to THIS prompt, provably
else
  roost wait-done api 300                  # no turn numbers here; see below
  roost read api
fi
```

**Branch on `$turn`.** An empty capture is a normal outcome, and `roost wait-done --turn "" …` is refused at exit 1 — so passing it straight through turns "this target has no turn numbers" into what looks like a failure of the agent.

Take the exit status off `send`, not off the `read`: `read` succeeds whatever `send` did, so `read -r pane turn <<<"$(roost send …)"` discards the code in the table below.

Two fields: **the `%N` pane the text went into**, and **the turn that prompt started**. The pane is not decoration — a window target such as `api` covers every agent pane in that window, and `--turn` needs the single pane your text reached. `send` resolves it for you.

**You get both fields or neither.** Nothing is printed when there is no turn to name, and each case is ordinary:

- the target is **not an agent** — a shell, a log tail, a pager. It has no badge, so it is not waited for either and `send` is exactly as fast as it always was;
- the target was **already `working` or `blocked`** — it is mid-turn, the prompt queues inside the harness, and the turn it will take is not the next number;
- its **replies are not being recorded** (`ROOST_RECORD_DIR=""`), so there are no turn numbers at all. `send` still proves a turn began; it just cannot name it;
- the turn **began and then errored**. An errored turn records nothing — the adapter drops the half-built reply, because a failed turn has no answer to publish — so a number would name a reply that will never exist. Still exit 0: a turn did begin.

`send` says which one it was, in one line on stderr that starts `roost send: no turn number:`. The text **was** submitted in every case, so an empty capture with exit 0 is not a failed delivery. `--json` prints no such line; its `started`, `turn` and `state` fields already say the same.

The wait is bounded by `@roost-send-turn-timeout`, in seconds, default `10`. Anything that is not a whole number of seconds reads as `10`; anything over `120` is clamped to `120`; leading zeros are stripped, so `08` is eight seconds and `00` is the same as `0`. Set it to `0` to turn the whole thing off and get the pre-existing behaviour back:

```sh
tmux -L roost set-option -g @roost-send-turn-timeout 0
```

### Who sent it: `roost send --from`

Every prompt that starts a numbered turn is recorded with who sent it, beside that turn in the pane's kept replies (`replies/000007.sent_by` next to `replies/000007`). `roost read --json` shows it as `sent_by`, and `roost send --json` says what was kept.

```sh
me="$(roost whoami)"
roost send --from "$me" api "run the tests"
```

The label is one word of at most 64 bytes. Spaces, control characters and a
leading dash cause exit `2` before anything is pasted. Without `--from`,
the record uses `pane:p-k7q-2x9-z` for a sender on this server and `human`
for a sender outside it. Older records can contain `pane:%N`.

Three things to know:

- **The pasted text is unchanged.** Use `[from $me]` in the text if the
  receiver needs your address in the prompt itself. `--from` sets the label
  kept beside the turn.
- **No turn number, no reply label.** A queued or first prompt can still have a sender in its own message file. The reply gets a `sent_by` label only when `send` can name the turn and write the recording cutoff.
- The default sender address is checked against the server. A label passed
  with `--from` is a claim made by the caller.

### Wait for a busy agent: `roost send --when-idle`

A plain `send` pastes at once. Into an agent that is ⏳ working, the text waits in the harness's input line and lands in the middle of the turn that is running: the agent folds it into that turn, and `send` has no new turn to name. `--when-idle` holds the send until the target stops reading `working`, then sends it the ordinary way:

```sh
roost send --when-idle --from "$me" api "run the tests"
```

- **It waits only for `working`.** A pane with no badge is sent to at once. A 🛑 **blocked** pane is still refused with exit `3`, exactly as without the flag: a dialog is for a human to answer, not something to wait out.
- **It is bounded.** `@roost-send-idle-timeout`, in seconds, default `300`, at most `3600`; leading zeros are stripped and `0` means look once and do not wait. Past the bound `send` exits `6` with nothing typed and one line on stderr naming the target, the state it still reads, and the bound.
- **Then it is an ordinary send.** The pane was finished when the text went in, so you get the `%N TURN` line as usual. With `--json`, the document gains `waited`.
- **Two held senders do not collide.** They wait for the pane, not for each other. When it frees up, one goes first and starts a turn, and the other waits for that turn to finish too.
- **An agent that stays `working` holds it.** That includes one that keeps its badge at `working` while background work runs. That is correct: a prompt then would land mid-turn.

```sh
tmux -L roost set-option -g @roost-send-idle-timeout 600
```

The sender blocks while it waits. Nothing is queued on disk, and nothing sends for you after `send` returns.

### Waiting for an occupied input box

Before its first key, `send` checks the visible Claude Code, codex, pi or agy
editor. A readable box containing text holds the send: stderr says once that
it is waiting and why. It polls about once a second until the box clears.
The bound is `@roost-send-idle-timeout`, 300 seconds by default, at most 3600;
`0` checks once without waiting. Timeout exits `6` and types nothing.
`--force` skips this check. Bare Enter uses the same check.

For agy, roost checks the box between the two rules around the `>` prompt.
With the cursor just after the prompt, a cleared line or a hint drawn
entirely in a different foreground colour indicates an empty editor. The
hint can change with the mode or end in `...` on narrow panes. Typing the
same words in the normal text colour holds the send.

By default, unreadable editors pass through immediately, including shells, opencode,
copilot, unknown renderers, and systems without the Python 3 reader.
Themes or clipped editors the reader cannot recognize also pass through.
This checks only before the first key: someone can start typing between the
check and the paste, and typing after the paste is not protected. Large and
collapsed pastes still use the usual delivery and submit behavior.

### Send to the agent you confirmed

Capture a token when you select a pane. After confirmation, send with that
token and the same live pane ID.

```sh
token=$(roost send --agent-token %12) || exit $?
# Confirm the selected agent before proceeding.
roost send --agent-only "$token" %12 "Review the worktree notes"
```

Treat the token as opaque and keep it with the selection. Roost binds it to
the server, pane, harness session, and foreground process that reported the
session. It checks the binding before paste, Enter, retries, and any draft
cleanup. A shell, a blocked pane, or a replacement agent fails the check,
even if a replacement resumes the same session. Use the current `%N` pane
ID. Historical `was:` aliases, ambiguous pane IDs, and window targets are
refused. A historical claim from another live pane makes the ID ineligible
even when you selected the current pane directly. The check runs again with
each terminal action and also refuses matching inherited claims.

The agent needs to be the pane's own process, leading its foreground process
group, and report its identity through updated roost wiring. Launch the agent
directly or have the launcher `exec` it. An agent running as a job under a
surviving shell or wrapper is ineligible because the shell can switch to a
same-name job while keeping the same pane ID. Pi and other harnesses that
appear as generic `node` or `bun` processes are also ineligible.

Roost compares the pane process and tmux's live foreground command in the
same condition that gates each terminal action. An unreported dialog can
escape the blocked-state check. If the process exits after tmux starts
delivering bytes, roost cannot recall them or prove what the application
consumed. A detected identity loss after an action returns exit `8`.

`--agent-only` works with `--when-idle`, `--from`, and `--json`. Occupied
input still holds the send. `--force` is incompatible with the guard. Send a
single line of text without terminal control bytes. A newline or other ASCII
control byte exits `2` before typing because an unbracketed paste can treat a
newline as Enter. To refer to multiline notes, send their path in one line.

### Send to a session or queue after a turn

Use the pane ID and `session_id` you saw together in `status --json`. For
a queued message, take `ended_turn` from a `done` or `idle` event for that
session. Read that turn's reply before deciding to continue.

```sh
roost send --json --expect-session "$session_id" --input-wait 30 %12 "Try again"
roost send --json --expect-session "$session_id" --expect-turn 7 %12 "Next item"
```

`--expect-turn` requires `--expect-session`. The pane must still be at
`done` or `idle` after that recorded turn when roost pastes and when it
presses Enter. A new prompt invalidates the number. A pane that has yet to
report a turn end through updated hooks needs to finish a turn first.

`--expect-session` accepts an agent running under a shell when the agent
leads its foreground process group. Before each action, roost checks the
reported process, its birth time and terminal ownership with `ps`. In the
tmux queue, the condition on the action checks the original pane process,
foreground command name, identity stamp and session. A shell or an unknown
command fails that check. A shell can switch to a same-name job after
`ps` returns, and tmux cannot compare that job's PID at the key. A person
can also start typing after the last input check and mix text with the
message. Use `--agent-only` when you require the agent to own the pane PID.

Turn off tmux `synchronize-panes` before a session send. roost checks
before both paste and Enter. If synchronization starts after the paste,
the text may stay in the editor. Look at the pane before trying again.

With `--expect-session`, roost waits for a **confirmed empty editor** in
Claude Code, Codex, Pi and agy. A cursor on a continuation row, an unfamiliar
theme or a missing Python reader can hold the send just like a draft.
OpenCode and Copilot have no editor reader, so this check passes through
on them. A trust prompt on an unbadged pane still stops a session send.

Pass code as one quoted argument. LF and TAB need a bracketed paste. Other
ASCII control bytes are refused. Roost sends the tab byte to the terminal.
In loopback tests Claude Code expanded a tab at the start of a line to
four spaces, including on direct paste. Codex preserved it. Both agents
trimmed the trailing line break in a three-line reply.

In empty and occupied editors on tmux 3.6, roost recognized all six built-in
Claude Code 2.1.358 palettes, plus Auto on a dark terminal. Codex 0.171.0
kept the same editor hint across all 38 built-in syntax themes.

On tmux 3.7 and 3.8 roost checks
`bracket_paste_flag` in the action itself. A reported zero always refuses.
On 3.4 through 3.6 the server cannot report this mode. Roost accepts a
recognized empty Claude Code or Codex composer as evidence there. Both
programs enabled brackets whenever that editor was visible in terminal
captures at startup, after a turn, after a dialog and after leaving a slash
menu. A different build could keep the same editor while turning brackets
off. On those servers a multiline or tabbed message to any other harness
exits `10` before typing.

Session sends use at most one paste and one Enter. In Claude Code, Codex,
Pi and agy, roost checks the pasted text at the cursor before Enter. In agy
the whole draft must be visible inside the focused box, including wrapped
lines. If a chooser takes the cursor or the editor disappears after paste,
roost withholds Enter and exits `8` with `delivery: maybe`.

In Claude Code, Codex and Pi a long draft can scroll off the top. Roost can
still match its visible end or the agent’s folded paste marker. In Codex it reads
the visible label of a terminal hyperlink, including when the link wraps
across rows.

For those four editors, tmux checks the cursor position and pane size again
as it dispatches Enter. A question can take focus while the badge still says `working`.
If the cursor moves during a redraw, roost takes a few more looks and
requires a fresh match before it can send the key. A resize stops Enter.
Roost cannot see a question the agent has opened internally but has yet
to draw, or a change that leaves the cursor and pane size identical
between the snapshot and the key.

For those four editors, roost confirms submission when the box clears after Enter.
Claude Code’s queued message hint counts as empty. If either check is
inconclusive, roost exits `8` with `delivery: maybe`. The text may still
be in the editor or the agent may already have it, for example if a question
replaced the editor immediately after submission. Inspect the pane before retrying.

`--input-wait S` sets the input wait for this call, from 0 through 3600
whole seconds. Zero checks once. Give the flags before the target.
`--force` conflicts with these flags.

### Exit codes for `roost send`

`roost send` verifies its own submit rather than trusting a fire-and-forget `send-keys`, and its exit code says what went wrong:

| exit | meaning | what to do |
|------|---------|------------|
| `9` | the pane is busy or its last recorded rest differs from `--expect-turn` | check the latest event and reply |
| `10` | roost cannot confirm bracketed paste for a tab or line break | check the editor and server version |
| `11` | session ID changed or is missing | select the conversation again |
| `8` | guarded delivery stopped after input may have reached the pane | inspect the pane before retrying. The paste may still sit in the editor or the agent may already have received it |
| `7` | the agent token could not be captured or the guard refused before issuing any terminal input | re-check the selection and capture a fresh token |
| `6` | the input box still contained text, or `--when-idle` still read ⏳ **working**, at the bound (`@roost-send-idle-timeout`). **Nothing** was typed | retry later, or raise the bound |
| `4` | **submitted, but no turn began** inside the bound — or the pane went away first. The text **was** delivered | do **not** send it again: the prompt may be running. `roost screen` it, and `roost doctor` if the badge never moves |
| `3` | the target is 🛑 **blocked** — a permission dialog is open — or shows a trust dialog, including one that opened while the send was typing. **Nothing** was submitted. If the dialog opened after the paste, the text may still sit in the input box under it (stderr says so) | once a person has answered, clear any leftover text in the box, then retry the **same** target; or pass `--force` |
| `3` (stderr: "one Enter was already sent") | the pane went 🛑 **blocked** after `send`'s first Enter and before a retry Enter. That Enter **may have submitted** the text | do **not** retry blindly: `roost screen` the pane first, and re-send only if the text did not go in |
| `2` | the target is unusable — it does not exist, or its pane is dead | re-resolve the target |
| `1` (`roost send:` message) | delivery to a valid target failed — the text never reached the pane, could not be confirmed to have reached it, was delivered but never left the input line even after retrying extra Enters, or another `send` to the same pane held it for the whole wait (one send types into a pane at a time) | retry the same target, or `roost screen` it to see what is stuck; do **not** re-resolve |
| `1` (`usage:` message) | a missing argument | caller bug, not a delivery failure |

**`4` is not `1`, and the difference is the one that costs you.** `1` means nothing was submitted, so re-sending is safe. `4` means the text is already in the agent. A caller that treats them alike runs the prompt twice.

### Long messages, and why they used to arrive with the front missing

`roost send` delivers your message as a **bracketed paste**, not as typing.

That distinction is the whole reason long messages work. Typed at speed, an
agent's input box could keep only the last chunk of a big message and throw the
front away — measured against Claude Code 2.1.263, a 3502-byte briefing arrived
as its last 436 bytes, with no error and exit 0. The receiving agent answered a
message whose first three thousand bytes it had never seen.

A bracketed paste tells the application "this is one block of pasted text",
which is a different code path in the agent, and the same bytes then arrive
whole. If you have been writing briefings to a file and sending the path
instead, you no longer need to.

Two consequences worth knowing:

- **There is no practical length limit any more.** The old ceiling was about
  16 KB, and it came from the message travelling on a tmux command line; it now
  travels over standard input. A 20 KB message is delivered whole.
- **The pane may show `[Pasted text #1]` instead of your text.** That is the
  agent's rendering of a paste, not a truncation. The full message is submitted.

`roost send` also confirms the message actually reached the pane before it
presses Enter, and retries if it did not — a pane that is still booting can
discard input, which is the other way a briefing used to vanish. If it cannot
confirm delivery it **submits nothing** and exits 1, so a caller in a loop
retries instead of moving on. It gives up after 15 seconds by default:

```sh
tmux -L roost set-option -g @roost-send-ready-timeout 30
```

### Privacy: what a send leaves behind

The message passes through one tmux buffer on the way to the pane, and roost is
deliberate about it:

- **One buffer, reused** (`roost-send`), so sends never pile up.
- **Deleted as it is pasted**, and deleted again on every failure path — a send
  whose pane dies mid-flight leaves nothing in the buffer list.
- **Never copied to your system clipboard.** The tmux flag that would do that
  (`-w`) is never passed.

You can check the first two yourself with `prefix + =`, which lists tmux's
buffers: a send should add nothing to it.

Roost also saves the text of the prompt in a file, so that you can
[read it later](#read-what-your-agents-said-to-each-other). That section says for
how long, and how to turn it off.

### Privacy of an open dialog

A tool request can include secrets, file contents and whole shell commands.
The Claude Code and Codex permission hooks keep the tool name and input in
`dialog.FINGERPRINT` in the pane’s private record directory (directory mode
0700, file mode 0600). Treat the output of `roost dialog --json` as private.
The short description in the badge and the answer history have their own lifetimes.

Roost deletes a request after it confirms an answer, sees the dialog end,
or closes the pane. A second request or an unreadable screen keeps the
first request private and available for the next check. A child stop or
failure removes that child's pending requests. When Claude reports the
session ended, roost removes requests from that session. The private files
use hashes of the hook IDs for these checks.

Escape can fire no hook. In that case deletion waits until roost reads the decline in Claude’s transcript or
the next hook clears the dialog. A crash or missed close can leave a file
behind. `roost forget TGT` deletes the pane’s record, including its request.
Setting `ROOST_RECORD_DIR` to the empty string disables this storage.

### Why a blocked target is refused

`send` pastes your text, waits a beat, then presses Enter. If a permission
dialog is open at that moment, the text goes **into the dialog** and the Enter
activates whatever option is highlighted. One agent driving another could
therefore answer a prompt that existed to ask *you* — silently, because the
dialog swallows the text and the submit verification is satisfied.

So `send` refuses when the target's badge is 🛑 `blocked`. That is not screen
scraping: the agent reports its own state through a hook, so the signal is
exact.

```sh
roost send api "run the tests"          # exits 3 if api is blocked
roost send --force api "run the tests"  # send anyway
```

`--force` must come **before** the target. Anywhere later it would be
indistinguishable from a message that happens to start with that word.

A harness's trust dialog, which no hook reports, is refused the same way:
roost badges that pane itself ([The trust dialog](#the-trust-dialog)).

To answer the dialog itself, from wherever you are, use
[`roost answer`](#answer-a-dialog-from-anywhere-roost-answer). `send --force`
never does: it types your text into the dialog.

In a loop, exit 3 is the one code worth retrying on — and **4 must never be
retried**, because the text is already in the agent:

```sh
while :; do
  roost send api "run the tests" && break
  rc=$?
  # 1 and 2 will not fix themselves, and 4 already delivered the text —
  # resending it would run the prompt twice.
  [ "$rc" -eq 3 ] || exit "$rc"
  sleep 10                        # blocked: wait for the human, then retry
done
```

### Wait for one turn: `roost wait-done --turn N`

Plain `wait-done` asks "is this target still busy?". On a target that has not yet stamped itself busy the answer is no — from the **previous** turn — so it returns at once. `--turn N` asks the question that cannot be answered by an older turn: **has turn N been recorded?**

```sh
out="$(roost send api "run the tests")"; rc=$?
read -r pane turn <<<"$out"
[ -n "$turn" ] && roost wait-done --turn "$turn" "$pane" 300
```

It needs the `%N` pane, which is why `send` prints one. Turns are numbered per pane, so a window target covering several agent panes has no single numbering to wait on, and `wait-done --turn` refuses it rather than guessing at the active pane. It also refuses a target whose replies are not recorded: turn N would never be written, so the wait could only ever time out. Both refusals happen **before any waiting**, at exit 1, naming which one it is.

**Pass a timeout.** As with plain `wait-done`, omitting `TIMEOUT_SEC` waits with no limit — and a turn that never arrives has nothing to end the wait. An agent that exited leaves a pane whose badge still reads ✅: not busy, not an error, and no turn coming.

### Exit codes for `roost wait-done`

`wait-done` does not treat "stopped being busy" as success. A window target gives the same answer a `%N` pane target would, for every agent pane in the window.

| exit | meaning | what to do |
|---|---|---|
| `0` | done — every agent pane is no longer `working` or `blocked`, including a pane that finished and then closed while you waited | `roost read` it |
| `1` (`is in error state`) | an agent pane is 💥 **error**; a second line names the reason when the adapter recorded one | go and look, or re-prompt |
| `1` (`timed out`) | still busy when the timeout ran out | wait longer, or `roost screen` it |
| `1` (`usage:`) | the timeout is not a whole number of seconds — `abc`, `-5`, `1.5` or an empty string. Refused at once, before any waiting | fix the argument; omit it, or pass `0`, to wait with no limit |
| `1` (`--turn` message) | `--turn` was given something it cannot answer: a value that is not a positive whole number, a target that is not a `%N` pane, or a pane with no usable reply record. Refused at once, before any waiting | pass the `%N` and the turn number that `roost send` printed |
| `1` (`timed out waiting for turn N`) | the turn you named was still not recorded when the timeout ran out | `roost screen` the pane; the agent may never have started it |
| `2` (`died`) | an agent pane closed, or its process exited, or an agent started from the pane's shell prompt exited, while its badge read `working` or `blocked`; or Claude exited while its background work still held the pane — the message names the pane | re-resolve or respawn; do not wait again |
| `2` (`is gone`) | the target did not exist when `wait-done` started | re-resolve the target |
| `6` (`is asking`) | the turn ended ❓ **asking**: on a question to you, a peck, or `roost ask`. The pane is not busy, and its reply is there to read, but it is a question, not a result. With `--turn N`, only when turn N is still the pane's newest turn. A window target exits `6` as soon as one of its panes is asking, even while another still works, unless one is in error | `roost read` it, then answer with `roost send` |
| `5` (`was interrupted, not done`) | the turn ended because a human stopped it: Esc in Claude Code mid-answer or mid-tool, or a Claude permission dialog answered No or dismissed (both read from Claude's own transcript), codex's `Interrupt`, copilot's aborted turn, or a Claude `/clear` or `/resume` while its background work still held the pane. The pane is not busy, and nothing it said is this turn's answer | re-prompt, or ask the human; do not read the pane as a result |

### A turn that ends on a question: `asking`

An agent that ends its turn on a question to you has not finished the task. It waits on your answer. roost shows its pane as ❓ `asking`, and every command treats that as a finished turn that needs you, not as a result:

- **`wait-done`** returns at once, with exit `6` and `outcome` `asking`. The reply is in `--json` as it is for `done`. A loop that checks for `0` stops on it instead of reading a question as an answer.
- **`fanout wait`** returns early, with exit `6`, and names each asking worker; `fanout status` shows `asking` for it.
- **`send --when-idle`** sends at once: an asking pane is idle. `send` numbers the turn your answer starts, as it does from ✅.
- **`read`** and **`read --json`** are unchanged: the reply is the question, and `state` says `asking`.
- **`roost events`** writes a `state` line with `to` `asking` and the rule in `reason`. Never the question itself.
- **`roost status`** prints `[asking]`; `status --json` says `"state":"asking"`.

**When a pane reads asking.** A pane can enter `asking` for three reasons.

| `reason` | when |
|---|---|
| `question` | the reply's last line ends in `?`. A trailing list, a note in round brackets at the end of the last line, blank lines, and trailing `*`, `_`, `)` and `` ` `` are skipped first, so a question in a list item or in a note does not count |
| `peck` | the reply holds a peck's closing line, ``Reply `defaults` to take every recommendation, or answer only the ones you want to change.`` A peck asks in a numbered list, so the question rule never sees it |
| `ask` | the agent ran `roost ask` in this turn |

A turn with no reply is asking only when the agent ran `roost ask`: the two rules need a reply to read. A turn that ended in 💥 error, and a turn held by background work, are never asking.

**The agent can say so itself.** `roost ask` is for a question the two rules miss, and `roost ask --clear` for a reply that ends in `?` but does not wait on anyone. Both act on the caller's own pane, with the same rules as `roost state`: only that pane's own agent can run them, and outside roost they do nothing at exit `0`. In the middle of a turn they mark the turn, and the badge changes when it ends. After the turn, they change the badge at once: `ask` turns ✅ to ❓, and `--clear` turns ❓ back to ✅. The mark outranks both rules, and the next turn forgets it. Anything else after `ask` is a usage error, exit `2`.

**Scripts written before this state** see a word they did not know. A script that waits for `done` in `status --json` or `roost events` now also sees `asking` for a turn that ended on a question. Treat it as finished and waiting on a person.

An agent you typed at a shell prompt in the pane is caught too: when its hook marks it busy, roost notes which job holds the pane's terminal, and `wait-done` reports `died` once that job is gone and the shell has the terminal back. `send` and `read` make the same check, and on a dead agent all three clear the stale badge, so the pane stops reading ⏳ or 🛑 for an agent that is gone. `status` only shows what is stored and changes nothing.

Three limits:

- **`is gone` cannot tell "finished, then closed" from "died".** A pane that is already gone has no badge left to read. If a one-shot agent may have closed before you started waiting, check its result another way.
- **A Claude killed in the middle of a reply is detected only after about five minutes.** While it replies, Claude runs a helper (`caffeinate`) that outlives it for up to 300 seconds, and `wait-done` waits until no process the agent started is left. A shorter timeout exits 1. A Claude killed between replies is caught at once.
- **An agent under a wrapper that keeps running is not detected.** If a script starts the agent without `exec` and keeps running after the agent dies, the script still holds the terminal, so `wait-done` waits for its timeout and exits 1. Run the agent directly, or end the script when the agent ends.

A target that was gone used to exit `0`. If a script relied on that, it now sees `2`. A `set -e` script stops on a dead agent rather than continuing. An interrupted turn used to exit `0` too; it now exits `5`.

**A Claude Code pane stays busy while its own background work runs.** A turn that started a `run_in_background` command, a background agent or a `Monitor` is not over when its answer lands: Claude's `Stop` lists the work still running, roost keeps the pane `working` (its badge reads 🔄 `background (N)`, see [the background badge](/docs/state-badges#the-background-badge)), and `wait-done` keeps waiting — until the turn Claude starts by itself when that work ends, whose `Stop` lists nothing. The answer is still readable in the meantime: `roost read` prints it with a stderr note (`main reply; 2 tasks still running`), and `read --json` says `"final": false, "background": 2`. Work the agent hands to **another pane** (`roost spawn`, `roost split`) never holds it. A pane held this way reads `working` to `send`, which queues the text and prints no turn number. Claude Code only; the other harnesses do not report background work, so their badges are unchanged.

## Read what your agents said to each other

Your agents send each other work with `roost send`, and you do not see it
happen. Roost saves each prompt and its reply, so you can read them later. All
that two panes sent each other is a **thread**.

There are two ways to read one: a popup, and a command. Both need Python 3, and
both only read. To answer, use `roost send`.

### The popup: `prefix t`

The threads are on the left, the newest first. The thread under the cursor is on
the right, with its newest message at the bottom.

- **`Enter` goes to the pane that spoke last.** If that pane is closed, it goes
  to the other one. If both are closed, the popup says so and stays open.
- **Type to search** the names and the start of the newest text. `Esc` closes the
  popup.
- **`Shift-Up` and `Shift-Down` scroll the thread**, and so does the mouse wheel.
  The popup has the newest 1,000 lines. `roost thread` has the rest.
- **The list does not reload.** Open the popup again to see a new thread.

The popup needs `fzf`, and says so without it. With an `fzf` older than 0.31 it is
a plain list with no right side. It is tested on 0.44 and 0.74.

### The command: `roost thread`

```sh
roost thread                           # one line per thread, newest first
roost thread swift-otter               # every thread of one pane
roost thread swift-otter brave-heron   # the thread between two panes
roost thread --session api             # only messages to or from that session
```

```
swift-otter → brave-heron   14:02
  Read .claude/briefs/part-2.md and follow it.
brave-heron   14:31   turn 3
  DONE. All 12 tests pass.
```

Name a pane by its name, its stable ID or `%N`. A closed pane works too. A
prompt sent from outside roost is from `human`, and a label that
`roost send --from` gave is a name as well. If a pane and a label have the same
name, you get the pane.

`--limit N` shows the newest N messages, each with its reply. The default is 50.
The list ignores it and counts every message. `--session NAME` goes by where
each pane was when the message was sent, so a pane that moved keeps its old
messages in the old session.

Control characters are removed, so a message cannot drive your terminal. Exit
`2` means no such target. A pane with no messages is exit `0`, with a note on
stderr.

### The words after the time

They tell you what roost knows about a prompt or a reply:

| Words | Meaning |
|---|---|
| `next reply` | The first reply after this prompt. Roost did not see the prompt start that turn, and a person can have typed in between |
| `answer not known` | The prompt went into a running turn or an open dialog. Roost cannot tell which reply answers it |
| `prompt not kept` | Saving was off for the pane that got it, or the prompt is an old one that was not found |
| `from before roost kept prompts` | Only in the popup: an old prompt, and nobody looked for it yet. `roost thread` does |
| `from transcript` | An old prompt that roost found in the agent's own transcript |
| `cut: N bytes were sent` | The prompt was longer than roost saves |
| `interrupted`, `died` | The turn ended that way |

**Old prompts.** Roost began to keep prompts when you first ran a version with
`roost thread`. For an older turn it saved only the reply and who sent the prompt.
When you open such a thread with `roost thread NAME`, it looks for the prompt in
the transcript of the Claude Code or Codex pane that got it, up to 90 days back.
It shows a prompt only when the time of the send and the reply both match one
place in the transcript, and it saves nothing that it finds. It does not look
when saving is off for the server or for that pane, or when no roost server is
running to ask.

The popup and the list never open a transcript. The list shows the last reply, or
`no saved text`. `--session` leaves old turns out, because roost does not know
which session they were in, and a note on stderr gives their number.

### What roost saves, and for how long

- **Each prompt that `roost send` submits to an agent**, also one that is queued or
  that times out waiting for a turn (exit `4`), and the first prompt that
  `roost fanout add` gives a worker, unless you use `--no-prompt`.
- **Not** a bare Enter, text that you type into a pane yourself, or text sent to a
  shell, a pager or a log viewer.

A saved prompt has its text, who sent it, who got it, the session names when
known, the time, the badge and the last turn number. Roost cuts the text at 256 KB
and keeps the original byte count.

Roost keeps the newest 100 prompts for each pane (`ROOST_RECORD_KEEP`), for up to
90 days, even while the pane is live. `ROOST_RECORD_DAYS` below 90 makes that
shorter. The replies of a closed pane go after 30 days, but not before its last
prompt does. The next `send`, `fanout add` or `thread` deletes what
is too old, once an hour at most, so text can stay on disk while you do not use
roost.

The files are on your machine only, in the record of the pane that **got** the
prompt: `messages/`, beside `replies/`, in
`${XDG_STATE_HOME:-~/.local/state}/roost/panes/BOOT/NUMBER/`. Set
`ROOST_RECORD_DIR` to an absolute directory to move all records, or to an empty
string to keep none.

### Turn it off, or delete it

To keep the text of new prompts off the disk for good, put this line in
`~/.config/roost/roost.conf`:

```sh
set -s @roost-save-messages off
```

Each roost server reads that file when it starts. A server that already runs does
not see the line until you press `prefix r`.

These two commands act at once, but only until the server stops:

```sh
tmux -L roost set -s @roost-save-messages off            # every pane
tmux -L roost set -p -t %12 @roost-save-messages off     # one pane, whoever sends to it
```

The value of a pane wins over the value of the server. It does not come back when
roost restores the pane after a restart. If your prompts can hold secrets, use the
line in `roost.conf`, which is for the whole server.

Roost still saves who sent a prompt and when, but not its text. Replies are still
saved. The setting does not delete old text, and it does not change the agent's
own transcript.

`roost forget TGT` deletes the prompts that a pane got, its replies and its other
records, also those from before a restore. Use its name or stable ID even after it
closes. It prints how many records it deleted. Prompts that the pane sent to
others stay with those panes. `roost forget --gone` is for all closed panes, and
`roost forget --all` is for every record, the event log and every fan-out.

### `roost thread --json`

`--json` prints one document for a program, with the text unchanged. With a
target it holds `entries`, oldest first:

```json
{"schema":1,"command":"thread","entries":[{"kind":"message","id":"1798837326-68579/163/m1","at":1798858925,"from":{"id":"p-7ha-81p-3","nick":"swift-otter","label":null,"session":"api"},"to":{"id":"p-q4n-rev-7","nick":"brave-heron","label":null,"session":"api"},"text":"Read the brief.","source":"saved","bytes":15,"truncated":false,"queued":false,"reply":"1798837326-68579/163/t3","link":"exact"},{"kind":"reply","id":"1798837326-68579/163/t3","at":1798860660,"from":{"id":"p-q4n-rev-7","nick":"brave-heron","label":null,"session":null},"to":{"id":"p-7ha-81p-3","nick":"swift-otter","label":null,"session":null},"text":"DONE.","turn":3,"outcome":null,"answers":"1798837326-68579/163/m1","link":"exact"}]}
```

- `link` is `exact`, `next` (the `next reply` above) or `none`.
- `source` is `saved`, `transcript` (the `from transcript` above) or `none`. With
  `none`, `text` is `null`: the prompt was not kept.
- `bytes` is the full length of the prompt. It is `null` for a turn from before
  roost kept prompts whose text was not found.
- `queued` is true for a prompt that went into a running turn or an open dialog.
- A label or `human` is in `label`, and its `id` is `null`.
- `outcome` is `interrupted`, `died` or `null`.

With no target it holds `threads`, newest first, each with its two `ends`, the
number of `messages`, `last_at` and `last_text`.

## Close one agent: `roost close`

`spawn` and `split` open an agent. `close` ends one, and closes its pane:

```sh
roost close %12          # ask the agent to exit, wait up to 10 s, close the pane
roost close api 30       # a window name works too, if the window has one pane
roost close --force %12  # a working or blocked agent: close it without asking
```

It does three things, in order:

1. **It asks the agent to exit its own way.** roost types the harness's exit command into the pane. This is `/exit` for agy, Claude Code, opencode and copilot, and `/quit` for codex and pi. The harness then does whatever it does on a clean exit. A pane with no badge (a shell, a log tail) is not an agent, so nothing is typed into it. Nothing is typed into a pane where only a shell is left, either, even if an old badge is still on it.
2. **It waits for the agent to leave.** The wait is 10 seconds unless you give another number. The agent can leave its pane in two ways. Its pane can close, when the agent was the pane's own command. Or a shell can take the pane back, when the agent was typed at a prompt.
3. **It closes that pane.** It closes only that one pane: never the window's other panes, never a session and never the server.

What it refuses, and does not change:

- **A ⏳ working agent.** Measured on Claude Code and codex, both quit at once in the middle of a turn, with no question, and the turn is lost. Wait for it with `roost wait-done`, or pass `--force`.
- **A 🛑 blocked agent.** A dialog is open for a human. With `--force`, the pane is closed and the dialog is not answered.
- **A window with more than one pane.** `close` takes one pane. Give it the pane's `%N`, which `roost status` lists.
- **The last pane of a session.** Closing it would end the session. `roost kill SESSION` is the command for that.
- **An agent whose harness roost cannot name, or has no exit command for.** roost does not type a guess into an agent, because an agent reads a word it does not know as a prompt. `--force` closes the pane without asking.

`--force` lifts the first two refusals and the last one. It never types anything: it closes the pane at once. It does not lift the window and session refusals, because those protect panes other than the one you named.

**If the harness opens a dialog while it exits**, for example "background work is still running", the pane goes 🛑 blocked. `close` then stops with exit `1`. It answers nothing, and the pane stays open for you.

**The kept replies are not deleted.** After a close, `roost read %12` still prints that agent's last reply. `roost forget` is the only command that deletes kept replies.

### Exit codes for `roost close`

| exit | meaning |
|---|---|
| `0` | the pane is closed |
| `1` | refused, or the agent did not leave in time, or it opened a dialog. The pane is still open. stderr says which |
| `2` | the target was already gone. One line on stderr |

## Bring a conversation back: `roost revive`

```sh
roost revive %12            # the agent in %12 crashed or exited: resume its conversation in %12
roost revive --force %12    # %12 is busy, or a shell running something: replace it anyway
```

`revive` runs the harness's own resume command (`claude --resume ID`, `codex
resume ID`, `copilot --resume=ID`, `pi --session FILE`, `agy --conversation ID`) in the conversation's
own directory, in the same pane, which keeps its `%N`. A pane that is gone
comes back in a new window. Before it touches anything it checks that the
harness still holds the conversation. Exit `0` means **launched**: a dialog
the harness opens on resume stays on screen for a person. The
[Persistent Sessions](/docs/persistent-sessions) page has the whole story.

**After a restore, old tmux numbers are `was:%N`.** The stable address still
works. Tmux numbers start again at `%0` on
every server start, so a bare `%930` from before a reboot is never redirected
— it addresses the pane `%930` now, if there is one. A bare id shared with
another live pane's pre-restore id is refused with exit `2` before acting;
[Persistent Sessions](/docs/persistent-sessions)
explains how to choose between the panes. Write `was:%930` to reach
the pane that was `%930`: `send`, `read`, `wait-done`, `screen`, `answer`,
`close`, `revive`, `forget` and `split -t` resolve it through the current server's restore
map and say which pane it meant. A pane still waiting for its agent to be
resumed refuses `send` and `answer` with exit `3` unless `--force`: the text
would land as a key and keep the agent from being resumed.

### Exit codes for `roost revive`

| exit | meaning |
|---|---|
| `0` | launched. stdout is the pane's `%N` (a new one for a pane that was gone) |
| `1` | refused: the agent is ⏳ working or 🛑 blocked, or the pane is a shell running a job. `--force` replaces it. Or tmux could not respawn the pane |
| `2` | the target is gone, and nothing about it was kept |
| `13` | not resumed, reason on stderr: no recorded conversation, a stale key, the harness no longer holds it, another pane has it, or opencode (whose command is printed, not run). The pane is untouched |
| `14` | the harness is not on `PATH` |
| `15` | the conversation's directory is gone; it is not resumed anywhere else |

## Stop a running turn with `roost interrupt`

When you show a Stop button, call `--check` and keep the session and prompt
IDs with that button. The check sends no key. Enable Stop only when `ready`
is true. Use those same IDs when someone clicks, even after a restore.

```sh
roost interrupt --json --check %3
# {"schema":1,"command":"interrupt","ready":true,"reason":"ready","session":"s1","prompt":"p1"}
roost interrupt --expect-session s1 --expect-prompt p1 %3
```

Claude supplies `promptId` and Codex supplies `turn_id`. A steering message
that keeps the same ID joins the work Stop cancels, while a new ID makes
the old Stop action stale.

Roost checks the session and prompt ID again just before sending Escape.
It refuses with `shared_session` if two live panes on this tmux server
report the same harness session. The prompt can be thinking, streaming text
or running tools. Roost checks the active editor even when Codex hides its
status line. Claude must show `esc to interrupt`. Roost refuses a draft,
a visible queue, a menu, an open question or approval, copy mode and
synchronized panes.
It also needs a readable local transcript, a verified foreground session
and a running prompt with a native ID. If roost cannot verify the prompt,
`--check` returns `ready: false` and `prompt: null`. Work that continues
only in the background has no foreground prompt to stop.

A queue can appear after the last check, in which case Escape can stop a
new turn: Claude runs the queued message and Codex puts it in the editor.
Only a matching interruption record confirms success. Exit 4 means Escape
went out without that confirmation. `turn_changed` means the reader saw a
different prompt ID. `unproved` means the reader could not establish a
matching stop before the deadline. Inspect the pane before taking another action.

## Answer a dialog from anywhere: `roost answer`

**roost never answers a dialog on its own.** No hook, no adapter and no other roost command sends a key into a dialog. `roost answer` does, once, when a person runs it.

A 🛑 blocked pane is waiting for you: a permission prompt, or a question. `roost answer` answers it from any shell — another pane, another terminal, another machine over `roost ssh` — without switching to the pane:

```sh
roost status --json        # find the pane, and its dialog's fingerprint
roost answer --expect 3f9c1a2b7d4e %3 --approve     # Yes
roost answer --expect 3f9c1a2b7d4e %3 --option 2    # pick option 2 of a question
roost answer %3 --deny                              # No (Escape)
```

`TGT` is a `%N` pane, or a window: then it means the one pane in that window that reads blocked.

**The fingerprint names the dialog you saw.** Every dialog gets a new one, in `dialog.fingerprint` of [`status --json`](#roost-status---json). A second dialog can open a fraction of a second after the first closes, asking the same thing in the same words. So `--approve` and `--option` **require** `--expect`: if the pane is now showing a different dialog, nothing is sent, and you see the new one. `--deny` may leave it out; roost then denies the dialog it reads at that moment, and says on stderr what it denied. A wrong deny costs a re-prompt. A wrong approve cannot be undone.

So the loop for a program, or for you, is:

1. Read `roost status --json`. Find a pane whose `dialog` is not `null` and whose `dialog.answered` is `null`.
2. Run `roost dialog --json TGT`. Show the person the full request. If the read fails or `complete` is false, answer at the pane.
3. Run `roost answer --expect FINGERPRINT` with what the person chose.

Flags go **before** the target, as with `send`. Exactly one action goes after it.

### What it answers, and what it refuses

It sends one key, measured for that dialog, and never retries:

| harness | dialog | `--approve` | `--option N` | `--deny` |
|---|---|---|---|---|
| Claude Code | permission prompt for `Bash`, `Write` or `Edit` | `1` | refused | Escape |
| Claude Code | one question, one choice, two to four options | refused | the digit `N` | Escape |
| Codex | local command approval | `y` (once) | refused | Escape |

**Start Codex through roost's shim.** The shared app-server can report
another pane's command. A pane that skipped the shim takes no key.
Run `roost dialog --json %3` to read the whole command before approving it.
If the command, reason or choices are clipped or wrapped beyond recognition,
enlarge the pane or answer there. Escape interrupts the turn. Answer file edits,
network access, MCP prompts and questions at the pane.

Answer agy prompts in the pane. Both `roost dialog` and `roost answer` refuse them (#442).

Roost also refuses any other Claude dialog (a `WebFetch`, an MCP tool, a plan, a multi-select, two questions, a subagent's dialog), an MCP form, every opencode, copilot and pi dialog, and `--text`. `--option N` takes only the options the agent gave. Claude's own "Type something." and "Chat about this" rows are refused.

**An MCP form is refused by name.** When an MCP server asks you to fill in a form or confirm something, Claude's `Elicitation` hook records it: `dialog.kind` is `elicitation`, and `roost answer` exits `8` with *this is an MCP form (an MCP server asked for input). roost has no keys for it; answer it at the pane*. A form's buttons have no numbers, and Enter submits whichever one is selected, which is **Accept** when the form opens. So answer it at the pane. On a Claude whose settings lack the `Elicitation` hook, the form is badged only by its `Notification`: `dialog` is `null`, and `roost answer` refuses it as a dialog it cannot name.

Before it sends, it checks that the pane reads blocked, that the dialog is the one you named and not already answered, that the dialog is on the pane's screen, and that the pane is not in copy mode. It checks the request again under the pane lock. In the tmux command that sends the key, it checks the badge, open requests, cursor position and visibility, pane dimensions and that synchronization is off. A local answer that leaves all those values unchanged can still race the key. Afterwards it waits up to 3 seconds to see the answer land: the agent goes back to work, a new dialog opens, Claude's transcript records the decline, or the dialog leaves the screen. `@roost-answer-timeout` changes the wait (1 to 30 seconds).

A tool can keep running after approval. Claude's input prompt above the
`esc to interrupt` line can confirm that the box closed. A clipped or
unchanged question leaves the answer unconfirmed. Codex must show its
composer again. While a slow tool runs, roost can confirm approval from
the one-time receipt and the running command above the composer. A decline ends
the turn with `idle` and an interruption record.

On older Claude Code versions with `Esc to cancel` on the last line,
`answer` can use the original marker check for one main request. Read
the request at the pane and use the fingerprint from `status --json`.
`dialog --json` still exits 6 on those layouts. A measured box with
different input, an agent name or a queue position still refuses a key.

### It is a person's command

`roost answer` refuses with exit `9` when it is called from a pane an agent has reported from. A person's own shell pane inside roost is fine. `--force` tells roost "a person decided this, and I am only where it was typed". It skips that one check and nothing else.

roost cannot tell a person from a program. `answer` refuses a caller that sits in an agent's pane, so that an agent does not answer another agent's dialog by accident. A program that means to get past this check can. Do not treat it as a permission system.

### A pane can read blocked after it was answered

After an approval, the pane keeps its 🛑 badge for as long as the approved tool runs, because no hook fires until the tool ends. A board that shows "needs you" from `state` alone will show it for a pane that needs nothing. Read `dialog.answered`: it says when the dialog was answered, how, and from where. A second `roost answer` to the same dialog is refused with exit `6`.

### Exit codes for `roost answer`

| exit | meaning | was a key sent | what to do |
|---|---|---|---|
| `0` | answered, and roost saw it land | yes | carry on |
| `1` | a bad or missing argument (`usage:`), or tmux failed before the send | no | fix the call; a retry is safe |
| `2` | no such target, a dead pane, or a window with more than one blocked pane | no | re-resolve the target |
| `6` | nothing to answer: not blocked, no dialog on its screen, in copy mode, or already answered | no | read `status` again |
| `7` | a different dialog: `--expect` does not match, or it changed just before the send | no | show the person the new dialog |
| `8` | no measured keys for this harness, dialog or action | no | answer at the pane |
| `9` | called from an agent's pane, without `--force` | no | a person runs it, or passes `--force` |
| `10` | **the key was sent**, and nothing confirmed it in time | **yes** | **do not answer again.** `roost screen` the pane |

Exit `10` is to `answer` what `4` is to `send`: the input went in, so a second try would be a second input.

Each answer is kept, one line per answer, in the pane's record beside its replies: when, which dialog, the action, where it was typed (`pane:%N`, `terminal` or `program`), `forced`, and what confirmed it. `roost forget` deletes it with the replies.

## Machine-readable output: `--json`

The commands above print English for a person. A program that parses that English breaks the day a message is reworded. So ten commands also print a JSON document when you pass `--json`:

```sh
roost status --json
roost whoami --json
roost read --json api            # flags go before the target, as with --render
roost screen --json api 20
roost send --json api "run the tests"   # flags go before the target, as with --force
roost close --json %12             # flags go before the target, as with --force
roost dialog --json %3
roost answer --json --expect 3f9c1a2b7d4e %3 --approve
roost state done --json          # the flag goes AFTER the state
roost wait-done --json api 300   # flags go before the target
```

Without `--json`, every one of them prints exactly what it printed before, byte for byte, with the same exit status.

### The rules every document follows

- **One document, one line**, then a newline. Nothing else goes to stdout.
- **`"schema": 1`** and **`"command"`** come first in every document. Check `schema` before you read anything else.
- **Every field is always present.** A value that is unknown or unset is `null`, not a missing key. An empty list is `[]`.
- **Raw values, not human ones.** Timestamps are epoch seconds. States are names (`working`, `blocked`, `done`, `asking`, `error`, `idle`), not badges.
- **stderr does not change.** Every notice the plain command prints on stderr, it still prints there. Read the document from stdout only.
- **Strings are valid UTF-8, and `lossy` says when `text` may not be what the agent wrote.** An agent's reply is stored as raw bytes. If those bytes are not valid UTF-8, each broken sequence becomes U+FFFD (`�`) and the document says `"lossy": true`. On **tmux 3.4 and 3.5a** it can also be `true` for another reason; see below.
- **Failures print nothing on stdout by default.** The session and input-wait flags on `send` opt into a delivery document on failure. See the delivery report for `answer` and the outcomes of `wait-done`. A missing target, or `whoami` outside roost, exits with the same status and the same stderr as the plain command, and stdout is empty. Check the exit status first.
- **Key order and spacing are not part of the contract.** Parse the JSON; do not compare text.

### What counts as a change to `schema`

`schema` goes up only for a change that can break you: a field removed or renamed, a field's type or meaning changed, or a change to when a document is printed. These do **not** change `schema`, so write your code to allow them:

- a new field in a document
- a new command that accepts `--json`
- a new value in a field that lists names, such as a new agent state. Treat a value you do not know as unknown, not as an error.

### `roost status --json`

```json
{"schema":1,"command":"status","running":true,"socket":"roost","socket_kind":"name","sessions":[{"name":"main","windows":2,"attached_clients":1}],"panes":[{"id":"%3","session":"main","window_id":"@1","window_index":1,"window_name":"api","pane_index":1,"name":null,"command":"claude","agent_alive":true,"state":"working","since":1789000100,"session_id":"0f5c3a52-7d1e-4b8f-9c2a-51e3f0a7b6d4","cwd":"/home/you/src/api","harness":"claude","transcript":"/home/you/.claude/projects/-home-you-src-api/0f5c3a52-7d1e-4b8f-9c2a-51e3f0a7b6d4.jsonl","subagents":1,"background":null,"dialog":null,"was":null}]}
```

| field | type | meaning |
|---|---|---|
| `running` | bool | a roost server answered. With no server: `false`, and both lists are `[]`. Exit 0 either way |
| `socket` | string | the socket name or path roost used |
| `socket_kind` | `"name"` or `"path"` | whether tmux needs `-L` (a name) or `-S` (a path) for it |
| `sessions[].name` | string | session name |
| `sessions[].windows` | integer | number of windows |
| `sessions[].attached_clients` | integer | clients attached to it; `0` when nobody is looking |
| `panes[].roost_id` | string or `null` | the pane's stable ID, safe to keep across restores |
| `panes[].nick` | string or `null` | the pane's name, such as `swift-otter` |
| `panes[].role` | string or `null` | the pane's role when set |
| `panes[].id` | string | the pane's current tmux number (`%N`) |
| `panes[].session` | string | its session |
| `panes[].window_id` | string | its window's `@N` |
| `panes[].window_index`, `pane_index` | integer | the `session:window.pane` numbers |
| `panes[].window_name` | string | window name |
| `panes[].name` | string or `null` | the name given with `spawn`, `split` or `view -n`; `null` when there is none |
| `panes[].command` | string | what the pane is running |
| `panes[].agent_alive` | bool or `null` | `true` when the recorded agent process is alive, including while stopped or while a child shell has the foreground. `false` when the process has exited, is a zombie, or its PID has been reused. `null` when the pane has no agent process recorded with its birth time, or roost could not check the process |
| `panes[].state` | string or `null` | the agent state; `null` for a pane no hook has stamped (a plain shell) |
| `panes[].since` | integer or `null` | epoch seconds when that state was set |
| `panes[].session_id` | string or `null` | the agent's own session id — the one its harness resumes by. Not the same as `session`, which is the tmux session |
| `panes[].cwd` | string or `null` | the directory the agent's session started in, absolute |
| `panes[].harness` | string or `null` | which agent it is: `claude`, `codex`, `opencode`, `copilot`, `pi`, `agy`, or the name an adapter passed to `roost identify` |
| `panes[].transcript` | string or `null` | the path of the agent's transcript, when its harness keeps one file per session (Claude Code, codex, pi, agy) |
| `panes[].subagents` | integer or `null` | how many subagents the agent has running right now. `0` once they have all finished; `null` for a pane that has never run one, and for every harness but Claude Code, which is the only one that reports it. A count, not a state: `state` still says whether the agent itself is busy |
| `panes[].background` | integer or `null` | The count of background tasks holding a pane at `working`. Claude Code reports background commands, agents and monitors. agy reports its task count, including active subagents. The field is `null` when there is no hold or the count is unknown, including on other harnesses. |
| `panes[].verified` | bool or `null` | whether the report that set this badge came from inside the pane's own process tree. `true` when roost checked it; `false` when the check could not run (no working `ps`, or the pane's process is not visible, as in a container), so the report was accepted unchecked; `null` before any report, and for a badge set by a roost older than this check |
| `panes[].refused` | integer or `null` | epoch seconds of the last state report the pane turned away because it came from a process outside the pane's tree (a detached app or a shell that copied the pane's `TMUX_PANE`); `null` when there has been none. `roost doctor` names such a pane, with the process id |
| `panes[].was` | string or `null` | the `%N` the pane had before a restore, or `null` for a pane no restore placed. Address it as `was:%930` ([Persistent Sessions](/docs/persistent-sessions)); a bare old `%N` is never redirected |
| `panes[].worktree` | string or `null` | the worktree `roost spawn --worktree` made for the pane, or `null` |
| `panes[].branch` | string or `null` | that worktree's branch, or `null` |
| `panes[].dialog` | object or `null` | the dialog a 🛑 blocked pane is showing, for [`roost answer`](#answer-a-dialog-from-anywhere-roost-answer). `null` unless `state` is `blocked` and the agent's hook described the dialog (Claude Code, and codex) |
| `panes[].dialog.fingerprint` | string | twelve hex characters, new for each dialog: what `roost answer --expect` takes |
| `panes[].dialog.harness` | string | `claude` or `codex` |
| `panes[].dialog.kind` | string | `permission`, `question`, `elicitation` for an MCP server's form (Claude Code), or `other` for a dialog roost has no measured keys for |
| `panes[].dialog.options` | integer | for a question, how many options the agent gave; `0` otherwise |
| `panes[].dialog.answered` | object or `null` | `null` until `roost answer` answers this dialog, then `{"at":1790748772,"action":"approve","option":null,"by":"terminal"}`: epoch seconds, `approve`, `deny` or `option` (with the number in `option`), and where it was typed — `pane:%N`, `terminal` or `program`. A pane reads blocked for as long as an approved tool runs, so this is how you tell "needs you" from "already answered" |

The four identity fields (`session_id`, `cwd`, `harness`, `transcript`) are always present, and `null` until the agent's first event says who it is — a pane that has never run an agent has four `null`s. Nothing clears them when the agent exits, so they stay until another agent in the pane says who it is: a pane back at its shell prompt still names the last agent that ran there. They follow the agent, not the pane: clearing a conversation gives it a new `session_id`, and resuming one brings its old `session_id` back in a new pane. roost records what the harness says now and never links the two.

Two names are not the obvious ones, on purpose. The key is `session_id`, not `session`, because `session` has meant the tmux session since schema 1, and giving a key a new meaning would be a breaking change. And roost keeps the transcript in the tmux option `@roost-transcript-path`, not `@roost-transcript`: that older option holds a different record (the time a permission dialog opened, then a path), and it is removed each time a dialog is declined, so the transcript would disappear with it.

A codex pane is identified at its first prompt, because that is when codex first says anything. A codex on codex's shared background server is not identified at all: codex runs every agent's hooks in that one process (the default from codex-cli 0.171.0, and seen on 0.157.1), which cannot tell roost which pane is whose, so its four fields stay `null` rather than risk naming another agent's session. roost's codex shim starts codex in a roost pane with `--no-daemon`, so a codex started there is identified; one that skips the shim (started by its full path, or typed in a shell whose startup files put another codex first) is not. An opencode 2 pane is identified from the chat in front: switching tabs identifies the chat you switched to, and the home screen leaves the pane's identity as it was. At startup that may be another agent's, from a harness that ran in that pane before. Its `cwd` is where opencode was started, and it has no `transcript`, because opencode 2 keeps its conversations in its own storage.

### `roost spawn --json`

```json
{"schema":1,"command":"spawn","pane":"%12","roost_id":"p-k7q-2x9-z","name":"fix-login-k7q","worktree":"/src/api/.claude/worktrees/fix-login-k7q","branch":"roost/fix-login-k7q","base":"origin/main","base_commit":"96c4e22f0d1e8a7b3c5d9e2f4a6b8c0d1e3f5a7b","excluded":false,"copied":[".env"],"nick":"swift-otter"}
```

`nick` is the pane's name. `name` is the settled name: the window, and with `--worktree` the folder.
`base` is what the base was asked as (`origin/main`, `HEAD`, or your
`--base REF`), and `base_commit` the full commit. `excluded` is `true` when
this spawn added the line to `.git/info/exclude`. `copied` lists the
`roost.worktreeCopy` paths it copied. Without `--worktree` the six worktree
keys are `null`.

`roost worktree list --json` prints
`{"schema":1,"command":"worktree-list","repository":"…","worktrees":[{"path":"…","branch":"roost/fix-login-k7q","base":"96c4e22…","pane":"%12"}]}`,
with `branch`, `base` and `pane` `null` when there is none. `roost worktree
remove --json` prints
`{"schema":1,"command":"worktree-remove","worktree":"…","branch":"roost/fix-login-k7q","repository":"…","ignored_removed":2}`.

### `roost whoami --json`

`{"schema":1,"command":"whoami","roost_id":"p-k7q-2x9-z","pane":"%7","nick":"swift-otter"}`
gives your stable ID, current tmux number and pane name. Outside roost it exits `1`.

### `roost read --json`

```json
{"schema":1,"command":"read","target":"api","pane":"%3","source":"reply","state":"done","stale":false,"error_reason":null,"turn":7,"text":"Tests pass.","lossy":false,"sent_by":"pane:p-k7q-2x9-z","final":true,"background":null}
```

| field | type | meaning |
|---|---|---|
| `target` | string | the target as you typed it |
| `pane` | string or `null` | the `%N` it resolved to |
| `source` | `"reply"` or `"screen"` | whether `text` is the recorded reply or the screen fallback described above |
| `state` | string or `null` | the agent state when it was read |
| `stale` | bool | `true` when this is a stored reply on a pane that is `working`, `blocked` or `error` — the reply is from an earlier turn (see "A reply is never served as fresher than it is") |
| `error_reason` | string or `null` | why the pane is in error, when its adapter recorded a reason |
| `text` | string | the reply, whole; or the last `LINES` non-blank lines of the screen. No trailing newline |
| `lossy` | bool | `text` may differ from the bytes the agent wrote: invalid UTF-8 was replaced, or tmux 3.4/3.5a had already rewritten the reply (below) |
| `turn` | integer or `null` | the kept turn whose file supplied `text`, numbered as `roost send` numbers them. `null` when replies are not recorded, when `text` is the screen, or when what the pane holds is not a kept turn's reply |
| `sent_by` | string or `null` | who sent the prompt that started that turn: the `roost send --from` label, else a stable `pane:ID` or `human` (see "Who sent it"). `null` whenever `turn` is `null`, and for a turn that was not started through `roost send` |
| `final` | bool | `false` when `text` is the **main reply** of a Claude Code turn whose background work still runs in the pane: the answer is ready and the turn is not over. `true` otherwise, including on the screen fallback |
| `background` | integer or `null` | how many of that turn's background tasks still run, when `final` is `false` and roost could count them; `null` otherwise — never `0` for "could not see" |

A main reply is `"stale": false, "final": false`: it is this turn's answer, not an earlier turn's. Once the work ends and the turn is over, the final reply replaces it and is recorded as that turn; the main reply is not kept.

`--json` and `--render` cannot be combined: one is for programs and the other is for people.

**On tmux 3.4 and 3.5a, a reply can arrive already rewritten.** Those versions store a control byte, DEL, or a byte of invalid UTF-8 as escape text (`\001`, `\r`, `\377`) the moment the reply is recorded, and they do not escape a backslash, so the escape text and the same characters typed on purpose are identical afterwards. roost cannot tell them apart, so it does not guess: `text` is exactly what tmux holds (plain `roost read` prints the same), and `lossy` is `true` whenever `text` contains such a sequence on a server that writes them. tmux 3.6 and later keep the bytes, and there `lossy` means only replaced UTF-8. A blank screen gives `"text": ""` and exits 0.

### `roost screen --json`

`{"schema":1,"command":"screen","target":"api","pane":"%3","lines":20,"text":"…","lossy":false}` — `target`, `pane`, `text` and `lossy` as for `read`. `lines` is the count you asked for (default 40), or `null` when you passed something other than a count, such as `+3`. A blank screen gives `"text": ""` and exits 0.

### `roost send --json`

```json
{"schema":1,"command":"send","target":"api","pane":"%3","turn":7,"started":true,"state":"working","sent_by":"pane:p-k7q-2x9-z"}
```

| field | type | meaning |
|---|---|---|
| `target` | string | the target as you typed it |
| `pane` | string or `null` | the `%N` the text was delivered to — for a window target, the pane it resolved to |
| `turn` | integer or `null` | the turn this prompt started, for `wait-done --turn` and `read --turn`. `null` when there is no number to give: the target is not an agent, it was already mid-turn, or its replies are not recorded |
| `started` | bool | `true` when roost proved a new turn began. `false` means it did not watch — the target had no badge, or was already `working`/`blocked`, or the bound is set to `0` |
| `state` | string or `null` | the agent state just after the wait |
| `sent_by` | string or `null` | who sent the prompt, as kept beside the turn: the `--from` label, else a stable `pane:ID` or `human` (see "Who sent it"). `null` whenever `turn` is `null`: with no turn there is nothing to keep it beside |
| `waited` | integer | **only with `--when-idle`**: how many seconds the send was held while the target read `working`. `0` when it was not busy. Absent without the flag, so a plain `send --json` prints exactly what it printed before |

With `--expect-session` or `--input-wait`, `--json` adds `delivery` on
success and writes a short document on failure, for example
`{"schema":1,"command":"send","delivery":"none"}`. Only `none` confirms
that roost sent no input. `sent` means roost submitted the text (including
exit `4` if no new turn started). `maybe` covers uncertain delivery,
including a draft left after paste. Check the pane before retrying. If
output fails after submission, exit `8` can arrive without a readable
document. Treat missing or unreadable output as uncertain.

Without those flags, a send that fails prints **nothing** on stdout and keeps its exit status — including exit `4`, where the text was delivered but no turn began, and exit `6`, where the input or `--when-idle` wait gave up. Read the exit status first.

A `turn` of `null` with `started` of `true` is the ordinary shape when replies are not being recorded: roost proved the agent acted, but has no numbering to name the turn with.

### `roost state STATE --json`

For an adapter or a script that badges itself. It sets the state exactly as `roost state STATE` does, then tells you what landed:

`{"schema":1,"command":"state","requested":"done","state":"done","pane":"%7","recorded":true,"refused":null,"verified":true}`

| field | type | meaning |
|---|---|---|
| `requested` | string | the state you passed |
| `state` | string or `null` | the state as recorded (an unknown word is recorded as `idle`; a `done` whose turn ends on a question is recorded as `asking`); `null` when nothing was recorded |
| `pane` | string or `null` | the pane it was set on; `null` outside roost |
| `recorded` | bool | the pane's state was read back and matches. `false` means the badge did not land — outside roost, or on a server or pane that is not the one you think, or a refused report (below) |
| `refused` | string or `null` | why the report was not accepted: `"not in this pane's process tree"` when the process that ran `roost state` is not the pane's process or below it. Only the pane's own agent may report its state; a refused `done` leaves a busy badge as it is, and a refused `working` or `blocked` clears a ✅ or 💤 so it cannot stand while something claims work. `null` when the report was accepted |
| `verified` | bool or `null` | `true` when roost checked that the report came from inside the pane; `false` when the check could not run and the report was accepted unchecked; `null` when nothing was accepted |

It exits 0 even when `recorded` is `false`, as the plain command always has. Put `--json` **after** the state: `roost state --json` with the flag first still means "set idle", as it always did.

### `roost close --json`

```json
{"schema":1,"command":"close","target":"%12","pane":"%12","state":"done","harness":"claude","exit_command":"/exit","forced":false}
```

| field | type | meaning |
|---|---|---|
| `target` | string | the target as you typed it |
| `pane` | string | the `%N` that was closed |
| `state` | string or `null` | the badge the pane had when `close` started; `null` for a pane with no badge |
| `harness` | string or `null` | the harness roost found in the pane; `null` when there was no badge, or when it could not tell |
| `exit_command` | string or `null` | the text roost typed to ask the agent to exit; `null` when nothing was typed (no badge, `--force`, the agent had already left, or only a shell was left in the pane) |
| `forced` | bool | `--force` was given |

A close that fails prints **nothing** on stdout. Read the exit status first.

### `roost dialog --json TGT`

Use a pane ID or a window with one blocked pane. The document includes
`fingerprint`, `digest`, `harness`, `kind`, `tool_name`, `tool_input` and
`complete`. For a question, `tool_input.questions` holds the question text
and options. Pass the fingerprint you showed the person to `answer --expect`.

Roost needs exactly one open request from the main agent. If Claude
names another agent or shows a position such as “1 of 2”, handle the
request at the pane. If requests overlap, exit 6 carries
`"reason":"multiple_requests"`. A lone child gives `"reason":"subagent"`.
Codex returns `unknown_pane` when roost cannot verify the TUI and its session,
or `screen_mismatch` when the full command box does not match the hook.
Each refusal omits the tool input.
Roost checks the visible Bash command, Edit or Write file name, or
single-choice question and options. Widen a clipped pane and read again.

The hook allows 256 KiB of compact, ASCII-escaped JSON for the request.
Above that it omits the input. An MCP form supplies only a description.
Neither gives the reader enough information to identify the box.
Exit 6 means the request is unknown or already answered. This includes
missing files, a fingerprint or digest mismatch, a hook with only jq,
an unfamiliar layout, and overlapping requests.
Both the hook and the reader need Python 3 for this command.
See [dialog privacy](#privacy-of-an-open-dialog) for retention.

### `roost interrupt --json --expect-session ID --expect-prompt ID TGT`

`{"schema":1,"command":"interrupt","delivery":"sent","reason":"stopped"}`

| Exit | Delivery | What the caller knows |
| --- | --- | --- |
| 0 | `sent` | The harness recorded an interruption for the requested turn. |
| 1, 2 | `none` | Check the arguments or target. |
| 3 | `none` | Roost refused before sending a key. `queued` means a prompt is waiting in the harness. |
| 4 | `sent` | `turn_changed` means the prompt ID changed. `unproved` means a matching stop could not be verified. |
| 5 | `maybe` | The acknowledgement or output was lost. |

Check the pane after any uncertain result, including missing JSON.
A second call for the same turn cannot send another Escape. Two Escapes
can open history and divert the next message.

### `roost answer --json`

```json
{"schema":1,"command":"answer","target":"api","pane":"%3","action":"approve","option":null,"fingerprint":"3f9c1a2b7d4e","harness":"claude","kind":"permission","confirmed":"state","state":"working","forced":false,"delivery":"sent"}
```

| field | type | meaning |
|---|---|---|
| `target` | string | the target as you typed it |
| `pane` | string | the `%N` that was answered |
| `action` | string | `approve`, `deny` or `option` |
| `option` | integer or `null` | the option picked; `null` unless `action` is `option` |
| `fingerprint` | string | the dialog that was answered |
| `harness`, `kind` | string | the dialog's, as in `status --json` |
| `confirmed` | string | what showed the answer landed: `state` (the agent went back to work), `dialog` (a new dialog opened), `transcript` (Claude recorded the decline) or `screen` (the dialog left the screen and nothing else changed yet — what an approved slow tool looks like; the weakest of the four) |
| `state` | string or `null` | the badge when it landed; `null` after a deny, whose badge roost clears |
| `forced` | bool | `--force` was given |

On failure after parsing `--json`, stdout carries `schema`, `command` and
`delivery`. Only `none` means you can safely try again. `sent` means tmux
accepted the keys, including on exit 10 when confirmation timed out.
`maybe` means roost lost confirmation of the send itself. Check the pane
before deciding what to do in either case.

### `roost wait-done --json`

The document **is** the outcome, so it is printed on every outcome — exit `0`, `1`, `2` and `5` alike — and only a usage refusal (a bad timeout, `--turn` on a window target, a pane with no record) prints nothing:

```json
{"schema":1,"command":"wait-done","target":"api","pane":"%3","state":"done","outcome":"done","error_reason":null,"background":null,"elapsed":42,"turn":7,"reply":{"source":"reply","state":"done","stale":false,"error_reason":null,"turn":7,"text":"Tests pass.","lossy":false,"sent_by":"pane:p-k7q-2x9-z","final":true,"background":null}}
```

| field | type | meaning |
|---|---|---|
| `target` | string | the target as you typed it |
| `pane` | string or `null` | the `%N` the outcome is about: the pane you named, or in a window the pane that errored or died; `null` when no single pane is |
| `state` | string or `null` | that pane's badge when `wait-done` returned |
| `outcome` | string | `done`, `asking`, `error`, `timeout`, `died`, `gone` or `interrupted` — the row of the exit table above |
| `error_reason` | string or `null` | why the pane is in error, when its adapter recorded a reason |
| `background` | integer or `null` | how many background tasks were still holding the pane when the wait ended (a `timeout` on a held Claude pane); `null` otherwise |
| `elapsed` | integer | whole seconds `wait-done` waited |
| `turn` | integer or `null` | the `--turn N` you asked for; `null` without it |
| `reply` | object or `null` | on `done` or `asking` for a `%N` pane with a recorded reply, the same fields `read --json` prints for it (everything but `schema`, `command`, `target` and `pane`); `null` otherwise. `read --turn` the turn number instead when you need the kept file |

`send --json` and `wait-done --json` are newer than the rest; `schema` did not change for them, because adding a command that takes `--json` is not a breaking change (see above). Neither did the `interrupted` and `asking` outcomes, new values in a field that lists names.

### Every state change as it happens: `roost events`

`status --json` says where every pane is **now**. `roost events` says each time one **moves**, so a program can react instead of polling:

```sh
roost events                      # every line still in the log, for this server
roost events --follow             # ...then each new one as it happens
roost events --since "$cursor"    # only what came after a line you already have
roost events --pane %3            # one pane only
```

It prints one JSON object per line. It needs no `--json`: there is no English form.

```json
{"schema":1,"ts":1789000100,"server":"1789000000-4242","pane":"%3","window":"@1","session_id":null,"event":"state","from":"working","to":"blocked","turn":7,"reason":"Bash: npm test","cursor":"1789000000-5151:1:1834"}
```

| field | type | meaning |
|---|---|---|
| `schema` | integer | `1`. The rules above apply: new fields can appear, and a value you do not know is unknown, not an error |
| `ts` | integer | epoch seconds when the line was written |
| `server` | string | the server's boot key. A `%N` is reused after a server restart; this is not |
| `pane` | string or `null` | the pane's `%N`. `null` only on a `fanout-*` line that has no pane: `fanout-new`, `fanout-finish`, and a worker that never started |
| `window` | string or `null` | its window's `@N`. `null` only on a `fanout-*` line: one with no pane, or one whose worker's pane has closed |
| `session_id` | string or `null` | the agent's own session id, when the pane has one recorded; `null` when not. Not `panes[].session` in `status --json`, which is the tmux session's name |
| `event` | string | `state` when the state changed. `blocked_on` when the pane is still `blocked`, but on a new dialog. `closed` when the pane is gone. `fanout-new`, `fanout-add`, `fanout-done`, `fanout-gone` and `fanout-finish` for a fan-out (see the table below) |
| `from` | string or `null` | the state before; `null` for a pane no hook had stamped. For `closed`, the pane's last state. On a `fanout-*` line, the worker's or fan-out's state before (below) |
| `to` | string or `null` | the state now. `null` when the pane has no state: roost cleared a 🛑 after a declined dialog, or the pane closed. On a `fanout-*` line, a worker's or fan-out's state, which can be a word a pane never has (`adding`, `unbadged`, `gone`) |
| `turn` | integer or `null` | the turn this belongs to, numbered as `roost send` numbers them; `null` when replies are not recorded, and on `closed` |
| `ended_turn` | integer or `null` | the recorded turn that ended, or `null` when unknown or still running. Use this for `send --expect-turn`. On adapters that publish a reply before the state change, including Pi, `turn` can already name the next prompt. Older lines may omit this field |
| `reason` | string | for `blocked`, what the dialog asks for (`Bash: npm test`); for `error`, why; for `asking`, which rule matched: `question` (the reply ends on a question), `peck` (it holds a peck's closing line) or `ask` (the agent ran `roost ask`); for a 🛑 roost cleared, `the dialog was declined or dismissed`; for `closed`, how the pane closed (the table below); on a `fanout-*` line, the fan-out ID, then a space and the worker for a worker's line; otherwise `""`. Never any prompt or reply text |
| `exit_status` | integer or `null` | on `closed` only. The program's exit code when known, including `0` for success |
| `exit_signal` | string or `null` | on `closed` only. The signal name when known, such as `TERM` or `KILL` |
| `cursor` | string | where this line is in the log. Pass it to `--since` to resume after it |

**What writes a line.**

- A change of state, from the agent's own hook.
- A second dialog on a pane that is already `blocked`. Two dialogs in a row are `blocked` → `blocked`, and without that line a reader would keep showing the first.
- A 🛑 that roost clears itself, after you decline or dismiss a Claude dialog. `send`, `read` and `wait-done` clear it as they find it, and write `blocked` → `null`.
- A pane closing, when the log has a line for it: its program exited, or it was killed with its pane, window or session. roost's tmux config runs `roost events --reconcile` for each of those, and it writes one `closed` line per pane that is gone. It goes by each pane's newest line that names a window. Only a `fanout-done` or `fanout-gone` line for a worker whose pane had closed names none. Its `reason` says how the pane closed:

| `reason` on `closed` | how the pane closed |
|---|---|
| `roost close` | `roost close` closed it: its agent left after the exit command, or there was no agent to ask |
| `roost close --force` | `roost close --force` closed it |
| `exited` | its program ended by itself or died from a signal |
| `kill-pane` | `tmux kill-pane` |
| `kill-window` | `tmux kill-window` |
| `kill-session` | `tmux kill-session`, or `roost kill SESSION` |
| `server-gone` | the server had stopped, and nothing else is known |
| `unknown` | nothing says. Also most panes closed while the server still runs a roost config from before this field, until `prefix r` reloads it: only a pane whose program exited reads `exited` then |

A `closed` line with `reason` `""` was written by an older roost. `roost stop` and `tmux kill-server` run no hook, so they write no `closed` line at all.

For `exited`, roost can read the exit code or signal for commands started by
`roost spawn` and `roost split`, including views and fan-out workers. This requires
tmux 3.6 or later and the current roost config loaded before the pane is opened.
After upgrading, use `prefix r` to reload it. At most one exit field has a value.
Both are `null` for other close reasons and when exit details are unavailable.
A pane that already has `remain-on-exit on` or `failed` when its command
starts keeps the behavior set by tmux.

- A step of a fan-out (`roost fanout`), as in this table:

| event | `pane` | `from` | `to` |
|---|---|---|---|
| `fanout-new` | `null` | `null` | `adding` |
| `fanout-add` | the worker's new pane | `null` | `unbadged` |
| `fanout-done` | the worker's pane, if it had one | the worker's state before | `done` |
| `fanout-gone` | the worker's pane, if it had one | the worker's state before | `gone` |
| `fanout-finish` | `null` | `running` | `done` |

`session_id` is set on a worker's line when roost chose the session id (a Claude worker). The schema stays `1`: these are new values of `event`, as the rules above allow, and every `null` in `pane` or `window` is on one of them.

A hook call that changes nothing writes nothing. A `Stop` that roost holds back because a dialog is still open writes nothing either, because the badge did not move.

**Resume where you stopped.** Keep the `cursor` of the last line you handled. After a restart, `roost events --since "$cursor" --follow` prints exactly the lines after it, and nothing twice.

**`--follow` ends** when the server it follows stops, after printing the last lines, and says so on stderr. It checks twice a second, and costs nothing between checks.

| exit | meaning | what to do |
|---|---|---|
| `0` | printed what there was (perhaps nothing). With `--follow`: the server stopped | with `--follow`, start again when a server is back |
| `3` | the cursor is **no longer in the log**: it was rotated away, or the log was cleared | re-read `roost status --json`, then start again without `--since` |
| `2` | no roost server is running on this socket | start one, or point `ROOST_SOCKET` at the right one |
| `1` | a usage error, a `--since` that is not a cursor, or the log is off | fix the call, or turn the log on |

**Where it lives.** In `events/` inside the kept-replies directory — `${XDG_STATE_HOME:-~/.local/state}/roost/panes/events` — readable by you alone. `ROOST_EVENTS=/some/dir` moves it, and `ROOST_EVENTS=""` turns it off. It is also off whenever kept replies are off (`ROOST_RECORD_DIR=""`), unless `ROOST_EVENTS` names a directory; then it is on, and `turn` is `null`. It keeps at least the newest `ROOST_EVENTS_KEEP` lines (default `5000`) and at most a quarter more.

**Clearing it.** `roost forget --all` clears the log. `roost forget TGT` and `roost forget --gone` do not: they remove pane records, including received prompts and replies, so a pane's lines — with the dialog text in `reason` — stay until they rotate out. Cutting one pane's lines out would move every cursor after them.

What it does not report:

- **A server that stops.** `roost kill` with no session (it asks first on a terminal, and needs `--yes` off one), closing the last session, or a server that dies: tmux runs no hook for its panes, so they get no `closed` line. `--follow` ends when its server stops, which is the signal.
- **A pane the log no longer has a line for.** A plain shell has no lines, and gets no `closed` line either. Neither does an agent pane whose lines have all rotated out — one that sat still while the fleet wrote more than `ROOST_EVENTS_KEEP` lines. A reader that keeps a pane list should check it against `roost status --json` now and then.

## The agent skill

`roost install` links the roost skill into the skills folder of every harness
it wires, so an agent in a pane already knows the loop. The folders are listed
on [Getting started](/docs/getting-started#the-roost-skill).

For an agent roost does not wire, install the portable skill:

```sh
npx skills add beatzball/roost --skill roost
```

Or copy `skills/roost/SKILL.md` into your agent's instructions.

## Remote agents

Run agents on another machine and drive them from here — tmux-native, no daemon. roost must be installed on the remote:

```sh
roost ssh devbox              # attach the remote agent view
roost ssh deploy@devbox       # any destination ssh accepts, user@host included
roost ssh devbox new api      # forward any subcommand to the remote roost
roost ssh devbox status       # ...or drive it without attaching
roost ssh devbox send %3 "review the diff"
roost ssh devbox read %3
```

`roost ssh HOST ...` runs `ssh -t HOST` and, on the remote, your own login shell with the rest of the line: `"$SHELL" -lc 'roost ...'`. Each argument is quoted on the way, so a prompt of several words arrives as one word and needs no extra quoting. Three things to know before the first run:

- **ssh options do not fit on the command line.** The first word is the destination; everything after it goes to the remote roost, so `roost ssh devbox -p 2222` hands `-p 2222` to roost, not to ssh. Put the port, key and user in `~/.ssh/config` under a `Host` entry and name that entry instead.

- **The remote's login shell has to find `roost`, `tmux` and the agent binaries.** A login shell reads `~/.profile`, `~/.bash_profile` or `~/.zprofile`, so a `PATH` set in any of those is enough — but not one set only in `~/.bashrc` or `~/.zshrc` behind an interactive guard. Check from your own machine before you rely on it:

  ```sh
  ssh devbox '"$SHELL" -lc "command -v roost tmux claude; locale"'
  ```

  Every name that prints nothing is one the remote roost will not find either. Link it into `/usr/local/bin` on the remote, or set `PATH` in a file the login shell reads.

- **The remote needs a UTF-8 locale**, or every badge glyph renders as `_`. If `locale` above shows `LANG=` empty, `C` or `POSIX`: `sudo localectl set-locale LANG=C.UTF-8` on a systemd distribution, `sudo update-locale LANG=C.UTF-8` on Debian or Ubuntu. tmux reads the locale only when its server starts, so `roost kill` on the remote (it asks first; type `y`) and reconnect afterwards.

Each of these has an entry in [Troubleshooting](/docs/troubleshooting#roost-ssh-says-roost-command-not-found).
