---
name: roost
description: Coordinate AI agents running as panes inside a roost tmux session — discover peers, spawn helpers, send prompts, and collect replies. Use when you are running inside roost and need to drive or talk to another agent.
---

# Driving agents with roost

You are (possibly) an agent running inside **roost** — a tmux "agent view" where
each agent is a pane. These commands let you coordinate with sibling agents.

## Preflight — are you inside roost?

If roost's `SessionStart` hook is wired, your context already opens with a line
naming this pane — "This pane is swift-otter (p-k7q-2x9-z, %3)". That line
means you are inside roost and gives you your address.

**Its absence proves nothing.** That hook is opt-in: the user merges it into
their Claude settings by hand, and a settings file written before the hook
existed carries the four state hooks and not this one. So when there is no such
line, run `roost whoami`. If it prints an id (e.g. `p-k7q-2x9-z`), that is YOUR address
and you're inside roost. If it errors ("not inside a roost session"), **stop** —
you are not in roost; tell the user and do not run the rest.

## Coordinating agents: you never choose a server

Every `roost` command in this skill already targets the right server. `roost`
talks to its own, and finds it without help. Do not add a socket argument to
these commands and do not try to work out which server you are on — every
command below is complete as written.

If one seems to target the wrong place, the answer is never a socket flag: the
id is stale. Re-check it with `roost whoami` or `roost status`.

**This applies to driving agents, not to everything you might do with tmux.**
Writing or running the project's own tests is the opposite case: those must
always name an isolated socket, because a bare `tmux` command targets the
*default* server — the user's ordinary tmux, which this tool exists to leave
alone. See `AGENTS.md`; in particular, never run `tmux kill-server` without
`-S` or `-L` naming a throwaway socket.

## Discover the fleet

`roost status` lists every session and pane with its state, e.g.:

```
    p-k7q-2x9-z swift-otter  %3  main:1.1 api  [working]
    p-000-100-8 quiet-heron  %7  main:2.1 web  [blocked]
```

If you are going to PARSE the output, do not parse that text — it is for people
and its wording can change. Pass `--json` instead: `roost status --json`,
`roost whoami --json`, `roost read --json TARGET`, `roost screen --json TARGET`,
`roost send --json TARGET "text"`.
Each prints one JSON document with `"schema": 1`; failures print nothing on
stdout and keep their exit status. The fields are documented on the "Driving a
Fleet" docs page.

## Target a pane by name or stable ID

`whoami` prints your stable address. `status` lists the stable addresses of
the other panes. Each pane also has a name such as `swift-otter`. Use it
wherever its stable ID works, across restores, renames and reordering.
`roost whoami --nick` gives you that name for a return address such as
`[from swift-otter]`. If the pane has no name, it falls back to the usual
`roost whoami` address.

`spawn`, `split` and `view` print a tmux number such as `%7` for immediate use.
Window names and `session:window.pane` also work.

State is per-pane. A pane opened with `roost split` is a real agent: it has its
own badge, appears in the switcher, and is addressable by its `%N` for `send`,
`read`, and `wait-done`. `roost wait-done %N` waits on that one pane; giving it a
window target instead waits for **every** agent pane in that window.

A pane counts as an agent only once a hook has stamped it. A helper pane running
a shell command, a log tail, or a pager is not an agent and never shows a state.

## Spawn a co-agent (a new window, no focus stealing)

```sh
me="$(roost whoami --nick)"
helper="$(roost spawn helper claude)"  # NAME, then the command → its %N
# send waits, bounded (15 s), for a pane spawn just started to draw, and
# refuses (exit 3) a trust dialog instead of typing into it. See below for the
# two cases it cannot see.
out="$(roost send --from "$me" "$helper" "[from $me] review the diff and reply with issues")"; rc=$?
if [ "$rc" = 3 ]; then
  echo "helper is blocked (a trust dialog?): roost screen $helper" >&2   # tell the human
  exit 1
fi
read -r pane turn <<<"$out"           # "%N TURN", or empty — see below
if [ -n "$turn" ]; then
  roost wait-done --turn "$turn" "$pane" 120
  roost read --turn "$turn" "$pane"   # its reply to THAT prompt, provably
else
  roost wait-done "$helper" 120       # no turn to tie to; see "Message an agent"
  roost read "$helper"
fi
```

`roost spawn NAME [CMD]` creates a window WITHOUT attaching and prints its
`%N`. Omit CMD to open a shell you can `roost send` into later. Spawned agents
are real and cost tokens — only spawn what you need.

**A helper that will commit gets its own worktree.** Two agents in one
checkout share one git index, so one agent's `git add` can land in the other's
commit. `--worktree` (before NAME) gives the helper its own checkout and
branch, and prints the pane and the path:

```sh
read -r helper path <<<"$(roost spawn --worktree fix-login claude)"
# helper=%12  path=<main checkout>/.claude/worktrees/fix-login-k7q
# branch: roost/fix-login-k7q, from the remote's default branch, fetched now
```

Pass `--base HEAD` when the helper needs your own unpushed commits. Exit 20 to
25 is a refusal: no worktree and no pane was made (the line says why). When the helper is
finished and its pane is closed, `roost worktree remove "$helper"` removes the
folder and keeps the branch. If the pane shows 🛑 `blocked` with
`blocked_on` "trust dialog: …", the harness is asking whether to trust the
folder: tell the human, who answers it in the pane. Never `send --force` into
it — Enter there exits Claude, or trusts the whole repository for codex.

**`send` right after `spawn`** (#311). For a pane `spawn` or `split`
started with a command less than 15 s ago (`@roost-send-start-timeout`) and
with no badge, `send` first waits until the harness has drawn: a trust dialog
is refused with exit 3, and codex's banner, which comes before its dialog, is
not taken for ready. Two cases it cannot see: a command that prints its own
line before the harness draws (a wrapper script), and a harness slower than
the bound. For those, give the first prompt on the command line (`roost spawn
NAME claude "PROMPT"`), or wait until `roost screen TARGET` shows the
harness's input prompt (`for shortcuts|to cycle|mode on`; for codex, `for
agents`), and do not send if it never does. Right before the paste, the Enter
and every retry `send` looks again (the badge, and the screen of an unbadged
pane), so a dialog that opens mid-send stops it with exit 3 and no Enter. The
text may then still be in the input box under the dialog. Exit 3 means a
person must answer the pane; tell the human, do not `--force`. Do not wait for
a badge yourself: a fresh pane gets none until its first prompt.

For an opencode helper, run plain `opencode`, never `opencode mini`. Mini does
not report to roost: its pane shows no badge, and `roost wait-done` and
`roost read` cannot see its turns. In a roost pane, roost refuses it and says so.

## Fan out: N workers, one task each, wait for all

When you split work across several workers, use `roost fanout` instead of
spawning, sending and waiting on each one by hand. It keeps the set on disk,
so if you restart you can wait on it again.

```sh
f=$(roost fanout new --from "$(roost whoami)")   # add --worktree if they will commit
roost fanout add "$f" api api-task.md claude     # TASKFILE: one file per task
roost fanout add "$f" web web-task.md codex
roost fanout wait "$f" 3600   # 0 all done, 7 some gone, 6 one asks, 1 timed out
roost fanout read "$f"        # each worker's note, else its last kept reply
roost fanout status --json "$f"
```

- `add` gives the worker its first prompt on the command line: read the task
  file, then run `roost fanout done --note - ID WORKER` with its report in a
  quoted heredoc that ends at a line `ROOST_REPORT_END`. Only that line makes a worker `done`; a turn that ends
  without it is `idle`, and `wait` says so once. Read its reply; if the work
  is finished, run the `done` line for it.
- `read` gives the note at once. A kept reply comes only when the worker's
  turn ends, and `done` runs inside that turn. So a worker that ran `done`
  with no note can show "no report yet" for a moment after `wait` ends.
- Name each worker with `A-Z a-z 0-9 . _ -` only (`api-v2`, `web.1`), not
  starting with `.` or `-`: the name goes into the done line as one shell
  word. Anything else exits 2.
- Commands other than `claude`, `codex` and `opencode` need `--no-prompt`
  (exit 8 otherwise), and must run the `done` line themselves.
- `gone` (pane closed, agent died, never started) comes only 15 s after a
  worker starts. `wait` ends when every worker is `done` or `gone`.
- The first `wait` seals the fan-out: `add` after it exits 4. Add every
  worker first.
- Lost the ID? `roost fanout list --by "$(roost whoami)" --open`.
- With `new --worktree`, every worker gets its own worktree from one base
  (best-of-N). roost never picks a winner and never deletes a branch.
- A blocked worker (`blocked_on` "trust dialog: …") needs a person: tell the
  human. Never `send --force` into it.
- Exit 6: a worker is ❓ `asking`. Its turn ended on a question, and stderr
  names it and its pane. `roost read` the pane. Answer with `roost send` if
  you can; ask your own human if you cannot. Then `wait` again.

## Message an agent

`roost send TARGET "text"` pastes the text, submits it, and then waits briefly
for the target to actually BEGIN a turn. The record keeps the sender's
stable address as `pane:ID`, shown as `sent_by` by `roost read --json`.
You can pass it explicitly with `--from "$me"`. Roost pastes your text
unchanged. Include `[from $me]` yourself when the recipient needs a return
address in the prompt (as above). `roost thread A B` prints what two panes
sent each other, with the replies. An explicit sender label
must be one word of at most 64 bytes. `send` refuses invalid labels with
exit 2 before pasting anything.

On an agent that was idle or finished, `send` prints one line on stdout — **the
pane it delivered to, and the turn your prompt started**:

```sh
out="$(roost send --from "$me" "$helper" "[from $me] review the diff")"; rc=$?
read -r pane turn <<<"$out"
```

**Take the exit status off `send` itself, not off the `read`.** `read` succeeds
whatever `send` did, so `read -r pane turn <<<"$(roost send …)"` throws the code
below away and leaves you with two empty fields and no idea why.

Capture both. `wait-done --turn` and `read --turn` below use them to tie the wait
and the reply to *your* prompt rather than to whatever the agent last said.

The pane matters even when you already have a target: a window target (`api`,
`main:2`) covers every agent pane in that window, and `--turn` needs the one
`%N` your text actually went into. `send` resolves that for you and names it.

**An empty capture is normal and means "you cannot use `--turn` here".** You get
both fields or neither. There is no turn number when:

- the target is **not an agent** — a shell, a log tail, a pager. No badge, so it
  is not waited for either;
- it was **already `working` or `blocked`** when you sent — mid-turn, so the
  next number is not yours;
- its **replies are not recorded**, so there are no turn numbers at all;
- the turn **began and then errored**. An errored turn records nothing, so a
  number would name a reply that will never exist. It is still exit 0: a turn
  did begin.

Fall back to plain `wait-done` and `read` in all of those.

`send` says which one it was, in one line on stderr that starts
`roost send: no turn number:`. The text WAS submitted in every case, so an
empty capture with exit 0 is not a failed delivery. `--json` prints no such
line; its `started`, `turn` and `state` fields already say the same.

**If the target may be busy, pass `--when-idle`.** A plain send into a
`working` agent lands in the middle of its turn, gets folded into that turn,
and gives you no turn number. `roost send --when-idle --from "$me" TARGET
"text"` waits until it is not `working` (up to 300 s; exit 6 if it never
frees up, with nothing typed), then sends as usual and prints the pane and
turn. A `blocked` target is still exit 3. Use this when a coordinator must
push into a worker that may still be running. It is not how a worker reports
back: a worker's result is its final reply, which you `read`, not a `send`.

Exit codes tell you WHAT to do next, so branch on `$?`:

- **exit 3** — the target's badge says BLOCKED: a permission dialog is open on
  it. Your text would be pasted into that dialog and the Enter would activate
  whatever option is highlighted, so you would be answering a prompt meant for
  the human. Do NOT re-resolve and do NOT force. Sleep and retry the SAME
  target until a human answers it. `roost send --force TARGET "text"` overrides
  the refusal, and you should not use it unless the human asked you to.

  **Do not retry forever.** A dialog the human answered No or Esc usually
  clears on its own now: codex fires an event for it, and for Claude Code
  `send`, `read` and `wait-done` read Claude's own transcript and clear the
  badge when it proves the dialog was declined. But the badge can still be
  stale — an install that predates that fix, a harness with no such record, or
  a transcript roost cannot read — and then the target never becomes sendable
  on its own. After a few retries, run `roost screen TARGET 20`. If no dialog
  is on the screen, the badge is stale — **tell the human and stop**, rather
  than looping or forcing on your own initiative. Do not use `roost wait-done`
  to wait out an exit 3 on a stale badge: it counts `blocked` as busy, so it
  just burns its timeout. `roost doctor` lists panes that have read blocked
  for a long time with no dialog on screen.

  For Antigravity CLI (`agy`), ask the human to answer in the pane.
  `roost dialog` and `roost answer` refuse agy prompts (#442).

  **Never answer the dialog yourself.** `roost answer` is a person's command:
  it sends a key into another agent's dialog. You never run `roost answer`,
  and never pass `--force` to it, unless your human told you, in this
  conversation, to answer THAT dialog. Run from your own pane it is refused
  with exit 9 by design. Tell the human which pane is blocked and on what
  (`roost status --json` has its `dialog`), and let them answer it.
- **exit 2** — the target itself is bad (doesn't exist, or its pane is dead).
  Re-resolve it: check `roost status` or the id you captured. A target that
  matches nothing says `no such target '<TGT>'` on every command, and
  nothing was typed, read or closed.
- **exit 1** — delivery to a valid target failed: either the text never
  reached the pane (the paste itself failed, e.g. the pane died mid-send) or it
  was pasted but never left the input line even after retrying extra Enters
  (a cold TUI swallowed the submit), or another `roost send` to the same pane
  held it for the whole wait (one send types into a pane at a time; a second
  one waits up to a minute, then gives up with nothing typed). Do NOT
  re-resolve the target — `roost send` the same target again, or `roost screen` it to see what's stuck
  (`screen`, not `read`: a stuck pane's problem is on its screen, and its
  last recorded reply is from whatever turn finished before it got stuck). A
  missing TARGET/TEXT argument also exits 1, but with a `usage:` message
  instead of a `roost send:` one — that's a caller bug, not a delivery
  failure; fix the call instead of retrying.
- **exit 6** — only with `--when-idle`: the target was still `working` when
  the bound ran out (`@roost-send-idle-timeout`, 300 s by default). Nothing
  was typed. Retry later; do not re-resolve.
- **exit 4** — submitted, but the target never started a turn. **Your text WAS
  delivered, so do NOT send it again** — that is the whole reason this is not
  exit 1. The agent took the prompt and its badge never moved. `roost screen
  TARGET 20` to see what it is showing, and tell the human if it is wedged.
- **exit 0** — delivered, submitted, and a new turn began. Nothing to do.

## Wait for the reply, then read it

When `send` gave you a pane and a turn, use them. This is the only form that can
*prove* the answer you get back is the answer to the prompt you sent:

```sh
out="$(roost send --from "$me" "$helper" "[from $me] review the diff")"; rc=$?
read -r pane turn <<<"$out"
if [ -n "$turn" ]; then
  roost wait-done --turn "$turn" "$pane" 120
  roost read --turn "$turn" "$pane"
else
  roost wait-done "$helper" 120
  roost read "$helper"
fi
```

**Branch on `$turn`, always.** An empty capture is a normal outcome, not an
error, and `roost wait-done --turn "" …` is refused at exit 1 — so a snippet
that passes it through turns "this target has no turn numbers" into a failure
that looks like the agent's fault.

Without it, you are asking two questions that the PREVIOUS turn can answer:

```sh
roost wait-done "$helper" 120     # block until $helper is done/idle (120s timeout)
roost read "$helper"              # print the reply it just gave
```

**Exit 6 from `wait-done` means the turn ended ❓ `asking`:** on a question to
you, not on a result. `roost read` it, then answer with `roost send` (or take
the question to your human). Never treat exit 6 as done.

`wait-done` counts only `working` and `blocked` as busy, so an agent that has
not yet stamped itself busy still reads `done` from its last turn and this
returns at once — with the last turn's reply. `send` now waits for the turn to
begin, which closes that gap for a healthy agent; `--turn` is what makes it
provable rather than likely. Use `--turn` whenever you have a number, and
especially when the reply will decide something.

`--turn` needs a `%N` pane (turns are numbered per pane, so a window target has
no single numbering) and needs the target's replies to be recorded. If either is
missing, `wait-done --turn` refuses **before it waits at all**: it says which of
the two is wrong and exits 1. That is the only thing it refuses up front — use
the pane `send` printed and you will never see it.

**Always pass a timeout.** Like plain `wait-done`, `--turn` with no
`TIMEOUT_SEC` waits with no limit, and the turn it is waiting for may never be
recorded — an agent that exited leaves a pane whose badge still reads `done`,
which is not busy and is not an error, so nothing ends the wait. A timeout is
what turns that into an exit 1 you can act on.

`roost read` returns **what the agent said**, not a screenshot of its terminal.
Each agent records its last message on its own pane as the turn ends, and `read`
returns that recording whole — so no line count is needed and none is applied.

Each turn's reply is also kept on disk, so a long reply comes back whole and an
earlier turn is still there:

```sh
roost read --turn -2 "$helper"    # the turn before its newest (-1 is the newest)
roost read --turn 1 "$helper"     # its first kept turn
roost read %42                    # a CLOSED pane: its last reply, with a notice
```

A closed pane is found by its `%N` only, and only until its server restarts. The
newest 100 turns per pane are kept; asking for an older one says it was pruned.

When there is no recorded reply, `read` falls back to scraping the pane's screen
and **says so on stderr**. Two things cause that, and they need different
responses:

- **The target is not an agent** — a shell, a log tail, a pager. Nothing is
  wrong; a screen scrape is all such a pane has. Use `roost screen` and stop
  expecting a reply.
- **The target is an agent whose harness has no roost adapter**, or whose Stop
  hook was wired before the reply channel existed. Its human should run `roost
  doctor`, which names the fix. You will get TUI furniture — an input box and
  status bars — not the answer, so do not treat what comes back as its reply.
- **The target answered only through a subagent** and wrote nothing itself. A
  subagent's output is deliberately never published as the pane's reply — it
  was not addressed to you. Ask the agent to summarise its own result.

Never quote a fallback result as an agent's answer. If the notice appeared, you
do not have the reply; say so rather than reading meaning into box-drawing
characters.

```sh
roost screen "$helper" 40         # what is ON its screen: last 40 non-blank lines
```

`roost screen` is the honest name for the old behaviour. Use it to see what a
pane is *showing* — which is what you want when an agent looks stuck, and what
you want for any pane that is not an agent.

## Helpers in your current window

`roost split` opens a pane beside you in your *own* window (not a new window) —
useful for a log tail, a build watcher, or a small worker you'll poll rather
than a full co-agent:

```sh
logs="$(roost split htop)"            # a helper pane beside you → its %N
roost send "$logs" "…" ; roost screen "$logs"
```

`screen`, not `read`, for a shell helper: it has no reply channel to record
into, so `read` would fall back to the same scrape and add a notice each time.

**A long-lived process — a dev server, a watcher, a `Monitor` — goes in its
own pane** (`roost split` or `roost spawn`), not in `run_in_background` and
not in the `Monitor` tool. A pane answers for the work that lives in it: a
background job or a monitor you start in your own pane holds your badge at
⏳ working until it ends, so a coordinator's `wait-done` on you with a short
timeout exits 1 the whole time, and your reply reads as "main reply; N tasks
still running" rather than as done. Work in another pane never holds you. A
plain command's pane has no badge of its own; check it with `roost screen`.

Compose layouts by splitting a specific pane with `-t`:

```sh
# agent full-left, a stack of helpers on the right:
r1="$(roost split -h claude)"          # right column
r2="$(roost split -v -t "$r1" claude)" # stacked below r1
```

Both `spawn` and `split -n NAME` can name a pane. The name is what shows on
its border, its tab, and its switcher row — instead of the raw process name
(which for some agents is just a version string). Useful once several
helpers share one window and "claude" no longer tells them apart:

```sh
r1="$(roost split -h -n reviewer claude)"
r2="$(roost split -v -t "$r1" -n tests 'npm test -- --watch')"
```

**Boundary — `spawn` vs `split`:** `spawn` opens a *window* for a co-agent,
with its own tab and badge. `split` opens a *pane* beside you, in your
current window. Both are real agents: each has its own state, its own
border badge, and is addressable by `%N` — including `wait-done %N`, which
waits on that one pane whether it came from `spawn` or `split`.

## Show the human something: `roost view`

`spawn` and `split` open things *you* will talk to. `roost view` opens a thing
a *person* will read — a diff, a plan, a log tail, a build watcher:

```sh
roost view git diff main...HEAD
roost view -n tests 'npm test -- --watch'
roost view -n logs tail -f /tmp/build.log
```

It names no command of its own. Whatever you hand it is what runs, so the
choice of renderer or pager stays yours. What it decides for you is the part
that is about the terminal rather than about the content:

- **Pane or window.** At least `ROOST_VIEW_MIN_COLS` columns wide (default 180,
  so both halves still clear 80) and it splits in beside you; narrower and it
  opens a window instead.
- **No focus stealing.** The human keeps looking at whatever they were looking
  at, and gets the directions for reaching the view instead.
- **Replace, not stack.** A second `view` under the same `NAME` (default
  `view`) kills the previous one first, anywhere on the server. Panes under
  another name, and panes a human opened by hand, are never touched.
- **The right key.** The prefix is read live, so the printed directions are
  right for someone who rebound it.

The pane id goes to stdout, so `v="$(roost view …)"` captures one id and
nothing else. The directions go to stderr:

```
roost view: open in the pane to the right (%14).
roost view: press ctrl-s then l to go there; ctrl-s then h comes back.
```

**Boundary — `view` vs `spawn`/`split`:** `spawn` and `split` are for *agents
and helpers you will drive* — you keep their `%N`, you `send` to them, you
`wait-done` on them. `view` is for a *human to read once*: nothing is sent to
it, nothing is read back from it, and it is not an agent (it gets no badge and
never appears as one). Reach for it at the moment you hand work over — "I
updated the plan, here it is" — not on a timer and not at the end of every
turn. If there is nothing new for the human to look at, do not call it.

When several agents are working at once, only the one coordinating them should
call `view`. Five reviewers each opening a view means five viewers at a human
who asked for one result.

## If you are the worker

Another pane gave you a task, and is waiting on your reply:

- **Your result is your final reply.** That is what `roost read --turn N`
  returns to the pane that asked. Do not `roost send` it back.
- **Never `send` to a busy pane.** A `working` coordinator cannot verify
  delivery, and two workers finishing together collide on one input line.
  `send` holds a per-pane lock since 0.9.0, so the second one waits, and may
  give up with exit 1.
- **A message that arrives mid-turn is folded into the running turn by the
  harness.** So message N is not turn N. Identify messages by an id in the
  text, not by turn order.
- **Empty output from `send` with exit 0 means submitted, with no turn
  number.** The stderr line that starts `roost send: no turn number:` says
  why. It is not a failed delivery: do not send it again.
- **A fan-out worker says it is done with one line.** If your first prompt
  ended with `roost fanout done --note - ID WORKER <<'ROOST_REPORT_END'`,
  run exactly that line when your task is finished, and not before: your
  report as the heredoc's body, then a line that is exactly
  `ROOST_REPORT_END`. The note is what the
  coordinator reads. Exit 6 means someone already marked you done or gone:
  stop.
- **If you need an answer before you can go on, end your turn with the
  question.** Make it your reply's last line, ending in `?`, not inside a
  list. Your pane then reads ❓ `asking`, and the coordinator's `wait-done`
  and `fanout wait` return at once with exit 6, so it knows you wait on it.
  Do **not** run the fan-out `done` line: you are not done.
- **You may run `roost ask`** when your turn ends on a question the reply
  does not show as one: a question in a list, or one followed by notes. Run
  `roost ask --clear` when your reply ends in `?` but you wait on nobody (a
  question you answer yourself). Either one acts only on your own pane.

## Reporting your own state

If you are an agent running in a roost pane and your harness has no adapter,
you can badge yourself:

```sh
roost state working    # or: blocked, done, error, idle, asking
```

Report `working` when you start a task, `blocked` when you need the human,
`error` if you cannot continue, and `done` when you finish. Report `asking`
when your turn ends on a question you wait on (or run `roost ask`: see "If
you are the worker"). Outside a roost
pane the command does nothing, so it is always safe to call.

## Posting your own reply

The other half of the same story. If your harness has no adapter, record what
you just said so a sibling's `roost read` returns it instead of your terminal:

```sh
roost reply "the tests pass; two lint warnings in src/api.ts"
roost state done                # reply FIRST, then done — see below
```

**A reply longer than a few KB goes on stdin, and so does any reply you built
from a file.** Linux refuses a single command-line argument of 131072 bytes or
more, and the command then fails before roost runs at all — nothing is
recorded, and your coordinator reads your screen instead of your answer. Pass
`-` (or `--stdin`, or no argument at all) and pipe the text in:

```sh
roost reply - < report.md
printf '%s' "$answer" | roost reply -
```

There is no size cap on that form. The pane option that carries a reply still
holds only the first 12 KB, but every turn is kept whole on disk, so a long
reply comes back in full from `roost read`.

Record the reply **before** you report `done`. `roost wait-done` returns the
instant your badge stops being `working`, so a coordinator can read you in the
gap between the two commands and get a screen scrape instead of your answer.
In that order, a reply that ends on a question also turns your `done` into
❓ `asking`.

Like `roost state`, this does nothing outside a roost pane, so it is always safe
to call. Agents running under Claude Code, opencode or GitHub Copilot CLI with
the roost adapter installed do not need it — their adapter already does this
every turn.

If you are on one of those three and unsure whether the adapter is actually
installed, calling `roost reply` anyway is the safe move: the adapter overwrites
your recording at the end of the turn, so the worst case is one wasted command,
and the worst case of NOT calling it is a coordinator reading your input box
instead of your answer.

## The coordination idiom

1. `me="$(roost whoami --nick)"` — confirm you're in roost and learn your address.
2. `roost status` — find a target, or `roost spawn`/`roost split` a helper.
3. `out="$(roost send --from "$me" TARGET "[from $me] <task>")"; rc=$?` then
   `read -r pane turn <<<"$out"` — keep both, and read `$rc` from `send`, not
   from `read`. Exit 4 means the text landed but no turn began: do not resend.
4. `roost wait-done [--turn "$turn"] "${pane:-TARGET}" [timeout]` — pane-precise
   on a `%N`, aggregates the window's agent panes otherwise. **Only when
   `$turn` is non-empty**: pass `--turn "$turn"` and use `"$pane"` as the target
   (`--turn` needs the `%N`, not the name you typed). Empty means plain
   `wait-done` on your original target — passing an empty `--turn` is refused.
   Exits 0 when done; exits 1 on error
   or timeout — check the message to know which; exits 2 when the agent
   died (its pane closed or its process exited mid-turn) or the target was
   already gone — re-resolve or respawn rather than waiting again. An
   already-gone target may have finished first: roost cannot tell. An agent
   you started from a shell prompt inside a pane is not caught when it dies;
   that still times out with exit 1.
5. `roost read [--turn "$turn"] "${pane:-TARGET}"` — collect the result, with
   `--turn` under the same condition as step 4. If it warns that it fell back to
   the screen, you did **not** get a reply; report that rather than guessing at
   what came back.

Send **one** prompt at a time, then wait — don't fire a second before the first
completes. Don't message yourself. Don't spam.
