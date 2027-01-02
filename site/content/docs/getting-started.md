---
title: Getting Started
description: What roost is, what it needs, and how to install and launch it.
sidebar:
  order: 1
---

## What roost is

`roost` is an on-demand tmux **agent view** for wrangling multiple AI coding agents — without giving up your normal tmux setup or switching to a different terminal.

It runs on its **own isolated tmux server** with its own config, so your everyday `tmux` (config, sessions, plugins, muscle memory) is **never touched**. Launch it with one command, run your agents as panes or windows inside it, and each is badged with what its agent is doing:

> 💥 error · 🛑 blocked · ❓ asking · ⏳ working · ✅ done · 💤 idle. The first three are the ones waiting on a person.

State comes from **each agent's own lifecycle events** — Claude Code hooks, the opencode plugin, the GitHub Copilot CLI extension, the agy title script, or one `roost state` call from anything else — not from scraping process names or terminal output, so it is accurate rather than guessed. No compiled binary, nothing that reaches into `~/.tmux.conf`.

This is what a session looks like:

<!-- The full take behind the homepage hero: demo/flock.tape, recorded through
     demo/record.sh against live agents on a throwaway roost server, then cut
     to 52 seconds. Same encode as the hero (1440x736, 15 fps).

     Plain HTML on purpose. The markdown pipeline passes raw HTML through
     (rehype-raw), but the page inserts it with unsafeHTML, so a <script> here
     would never run. Nothing needs one: preload="none" and no autoplay mean
     only the poster loads until someone presses play, and a reader who asked
     for reduced motion sees nothing move unless they start it. -->
<figure>
  <video
    width="1440"
    height="736"
    poster="/demo/flock-poster.webp"
    controls
    muted
    playsinline
    preload="none"
    aria-label="A recorded roost session. Claude Code writes a plan, opens three reviewer windows and sends each one the plan. The agent switcher lists all four agents working. Codex searches the web and opencode reads the plan. Claude folds the reviews into the plan and opens it, rendered, in a pane on the right."
  >
    <source src="/demo/flock-full.webm" type="video/webm" />
    <source src="/demo/flock-full.mp4" type="video/mp4" />
  </video>
  <figcaption>
    A real review flock, about eight minutes of live agents cut to 52 seconds.
    Claude Code leads: it writes a plan and asks three agents in their own roost
    windows to review it at once — Claude on Sonnet, Codex on gpt-5.6-terra and
    opencode on Nemotron. Each tab shows its agent's state as the work runs.
    Then the lead folds in the reviews and opens the plan with
    <code>roost view</code>, rendered by preen.
  </figcaption>
</figure>

## Requirements

- `tmux` ≥ 3.2 (needs pane options, `#{P:}` pane loops, and `display-popup`)
- `git`
- A powerline/Nerd Font for the tab separators — or run `roost init` and pick the plain-separator fallback
- An agent that can report its state, for the badges — Claude Code, opencode (1.x and 2), GitHub Copilot CLI, pi, OpenAI Codex CLI and Antigravity CLI all have adapters here. [agy needs no install step](/docs/state-badges#antigravity-cli). The installer wires the other agents you have; anything else calls `roost state`. The view itself works without any of them
- Optional: `fzf` (for the popups: the `prefix a` agent switcher, the `prefix o` omnibar and the `prefix t` threads)
- Optional: `python3` (for `prefix t` and `roost thread`, which show what your agents sent each other)
- Optional: [`preen`](https://github.com/beatzball/preen) (renders an agent's markdown for `roost read --render`; without it that flag prints the raw text)

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/beatzball/roost/main/install.sh | sh
```

That does two things, and it is worth ten seconds to know which is which,
because **two different things here are called "install"**.

**1. It places roost.** Clones it to `~/.local/share/roost` and adds its `bin/`
to your `PATH`. It works out which startup file your shell actually reads,
rather than assuming zsh: `.zshrc` for zsh (honouring `ZDOTDIR`),
`.bash_profile` or `.bashrc` for bash depending on your platform,
`config.fish` for fish. Re-running it will not add the same line twice, and an
unrecognised shell gets a line to paste rather than a guess.

**2. It wires your agents**, in the same step, by running `roost install` for
you. That is the part that makes the badges work: until a harness has roost's
adapter, its pane is never badged and roost looks broken. It touches only
harnesses you already have, and only their own agent config — one symlink each
for opencode, pi and copilot, roost's hooks merged into Claude's and codex's
settings, copilot's `EXTENSIONS` flag turned on, and the roost skill linked
into each harness's skills folder (see [The roost skill](#the-roost-skill)).

Piped from `curl` it cannot stop to ask you: stdin is the script itself, so a
prompt there would eat the rest of the script. So it prints a block naming
exactly what it will write, says that every file it edits is backed up beside
itself as `<name>.roost-bak-<timestamp>`, and tells you how to skip it — then
goes ahead. Run from a clone in a terminal, it asks first, and only you know
what you answered.

### Options

```sh
./install.sh --dir ~/tools/roost   # clone somewhere else
./install.sh --symlink             # symlink bin/roost into a PATH dir instead
./install.sh --symlink ~/bin       # ...or a specific one
./install.sh --no-wire             # place roost, wire nothing
./install.sh --dry-run             # print what it would do, change nothing
```

`--symlink` with no directory picks the first writable directory already on
your `PATH`. It checks rather than assuming: `/usr/local/bin` is the
traditional answer and is frequently root-owned.

`--no-wire` stops after the `PATH` line. Run `roost install` yourself whenever
you want the second half.

### `roost install` — the other one, for later

`roost install` is that second half on its own, and it is the command to reach
for after the first day:

```sh
roost install    # wire every installed harness to this checkout
roost upgrade    # pull new roost code, then wire every agent to it
roost update     # the same as roost upgrade
```

**`roost install` does not fetch new roost code.** It re-wires the checkout you
already have to whatever is installed on the machine *now*. `roost upgrade`
pulls first; see Upgrading below. Run `roost install` when you:

- install a harness roost had not seen when you first ran it
- move, re-clone, or switch to a different roost checkout (claude and the three
  symlink adapters are repaired for you; codex is refused on purpose — see
  below)
- take a roost release that adds a new adapter

It is safe to run again and again. Hooks you already have are kept and roost's
join them — a `PostToolUse` formatter of your own survives — and a second run
adds no duplicates. Anything sitting at an adapter path that is not roost's is
left exactly as it was found and named in the output, with the command to
replace it yourself if that is what you want. Every file it edits is backed up
beside itself first.

```sh
roost install --dry-run     # print the plan and change nothing
roost install --only pi     # one harness (opencode, pi, copilot, claude, codex)
roost install --print-only  # never edit JSON — print the blocks to paste
roost install --help        # the rest of the flags
```

**Two steps are left for you, and no tool can do either** — both are prompts
somebody has to answer. `roost install` lists whichever apply to your machine
when it finishes:

- **codex** — start `codex` once and answer *"Trust all and continue"* at its
  `Hooks need review` prompt. Until you do, codex silently runs no hook at all.
- **copilot** — the first time you run it in a directory, answer **Yes** to
  *"wants to: handle permission requests"*. Once per directory, and nothing on
  disk records it.

Both are covered in full on [Enable the state badges](/docs/state-badges).

### The roost skill

The badges tell *you* what each agent is doing. The roost skill tells the
*agent* that roost exists and how to drive it: `spawn`, `send`, `wait-done`,
`read`. Without it, an agent in a pane badges and replies correctly but does
not know it can start or prompt another one.

`roost install` links it for every harness it finds. Each link is named `roost`
and points at this checkout's `skills/roost`, in that harness's own folder:

| Harness | Skills folder | Moved by |
|---|---|---|
| Claude Code | `~/.claude/skills` | `CLAUDE_CONFIG_DIR` |
| codex | `~/.codex/skills` | `CODEX_HOME` |
| opencode (1.x and 2.x) | `~/.config/opencode/skills` | `XDG_CONFIG_HOME` |
| copilot | `~/.copilot/skills` | `COPILOT_HOME` |
| pi | `~/.pi/agent/skills` | `PI_CODING_AGENT_DIR` |

Claude Code looks in `$CLAUDE_CONFIG_DIR/skills`, not beside a settings file
you moved with `CLAUDE_SETTINGS`. A new session lists the skill; one that was
already running does not.

The links follow the same rules as the adapters. They are in the plan you
approve, and the undo lines remove them. A `roost` skill of your own at one of
those paths is never replaced: `roost install` names it and leaves it alone.
A broken link there is replaced only when roost can show it was its own: the
roost checkout it names is still there. Each undo line for a skill link
removes it only while it is still the link install made, and says so when it
leaves the path alone.
A link to another copy of roost is relinked from a plain checkout and left
alone from a git worktree. `roost doctor` prints one line per harness for its
link.

### By hand

roost is just a script, so this is all the placing half does:

```sh
git clone https://github.com/beatzball/roost.git roost
export PATH="$PWD/roost/bin:$PATH"   # add to your shell's startup file
```

Then `roost install` for the wiring half, or wire each harness yourself from
[Enable the state badges](/docs/state-badges).

The launcher resolves its own location (following symlinks), so it finds its
config and scripts no matter where you run it from.

## Upgrading

**To upgrade roost, run the install command again.** It works on a machine with
or without roost:

```sh
curl -fsSL https://raw.githubusercontent.com/beatzball/roost/main/install.sh | sh
```

On a machine that already has roost it does three things instead of the first
two: `git pull --ff-only` in the clone it made, skip the `PATH` line it added
the first time rather than adding it twice, and wire your agents again. That
last one matters more than it sounds — a release can add an adapter for a
harness that had none, and both claude and codex record roost's hook by
absolute path, so a checkout you have moved or re-cloned needs wiring again
either way.

Roost tells a moved checkout from a second one by asking whether the path a
hook names still exists. A hook pointing at a checkout that is gone is roost's
own and broken, so claude's is replaced, exactly as a dangling symlink is
relinked. A hook pointing at a checkout that is still there belongs to someone
who meant it, and roost never touches it.

**Codex is refused either way, and that is deliberate.** It keeps a hash of
each hook handler and silently skips any whose hash has changed — nothing
printed anywhere — so rewriting one would un-badge a machine that had already
granted trust. roost says the checkout is gone instead of blaming a different
one, and leaves the fix to you: `roost hooks codex`, then copy the object into
`~/.codex/hooks.json`.

Run it from a directory that is not itself a roost clone and there is nothing
more to it: one copy of roost on the machine, pulled up to date, your shell
startup file untouched, your agents wired again.

Four things to know:

- **Where you are standing when you run it decides which checkout it
  installs.** The script works out where it lives from `$0` — and in the piped
  form there is no script file, so `$0` is just `sh` and "where it lives" comes
  out as your current directory. Run the line while standing in a roost clone
  and it installs *that* clone, says `installing from this checkout`, and pulls
  nothing. That branch is deliberate, so neither this nor `./install.sh` can
  yank code out from under a checkout you are working in — but it is easy to
  hit by accident, and it looks like an ordinary successful upgrade. It also
  puts *that* clone on your `PATH`, ahead of the copy you meant to upgrade, so
  from then on `roost` runs the one you happened to be standing in — it all
  looks stale or wrong, with nothing on screen tying it back to a directory you
  were in once. `cd` somewhere else first, and read the two lines below if you
  are not sure you did.
- **If roost is not in the default place, pass `--dir`.** The bare line looks
  only in `~/.local/share/roost`. Installed anywhere else it does not find it,
  clones a second copy at the default, and you now have two:

  ```sh
  curl -fsSL https://raw.githubusercontent.com/beatzball/roost/main/install.sh | sh -s -- --dir /path/to/roost
  ```

- **A clone you have committed to is never clobbered.** The pull is
  `--ff-only`, so where it cannot fast-forward it says `could not update;
  keeping what is there` and carries on with the `PATH` and wiring steps rather
  than stopping. Nothing of yours is rewritten; sort that checkout out yourself
  when you want the new code.
- **`roost install` does not fetch new code.** `roost upgrade` does. `install`
  wires your harnesses to the checkout you already have, and that is all. When
  git already knows locally that your checkout is behind, it tells you how far
  and prints `roost upgrade` as the command to run — it never goes to the
  network to find out.

### Check it upgraded the copy you meant

The script announces its choice in the first two lines it prints: the branch it
took, then the path it took it on. You get one or the other, never both.

```
roost: already cloned                  # found that clone and pulled it
  ~/.local/share/roost

roost: installing from this checkout   # installed it as it stands, no pull
  ~/src/roost
```

Read the path. If it is not the install you meant to upgrade, stop there — the
rest of the run happened to a different copy.

### `roost upgrade`

On a machine that has roost, `roost upgrade` does the same in one command: it
runs `git pull --ff-only` in the checkout roost runs from, re-applies wiring on
a running server, then runs the installer that pull fetched, with `--yes`,
`--dry-run` and `--only` passed through (`--dry-run` makes the installer dry
and skips the wiring step; the pull still happens). Wiring is also left alone
on a server started from another checkout, and it says so. `roost update` is the same command. It only pulls a
plain `main` with nothing of yours in it, and refuses before touching the
network, printing the reason and the curl line above as the fallback, when:

- the directory is not a git checkout, or git is not on `PATH`;
- it is a git worktree;
- it is on another branch or a detached HEAD, or `main` has no upstream to pull
  from;
- it has local commit(s) on `main` that are not on the upstream, or uncommitted
  changes to tracked files.

If the pull itself fails, it says `git pull --ff-only failed —
nothing was wired` and stops.

## First run

```sh
roost doctor   # check tmux version, truecolor, fzf, hooks, adapter links, notifier
roost init     # pick theme, glyph set, separator style; print the Claude hooks
roost          # start/attach the default session ("main")
```

`roost doctor` is the one to run if a pane is not badging: it names the harness
that is not wired, and every state `roost install` can resolve ends its line
with `, or run: roost install` — a missing adapter, a dangling one, a codex
`hooks.json` with none of roost's handlers, copilot's `EXTENSIONS` flag, a
Claude Stop hook from before `--stop-hook` existed.

A line **without** that tail is one no installer may fix for you: something
that is not roost's sitting at an adapter path, hooks pointing at a different
checkout, or one of the two prompts a human has to answer.

Detach with the prefix then `d`, like any tmux. The prefix is `Ctrl-s`.

To have the fleet come back by itself after a reboot, run `roost persist on`
once: see [Persistent Sessions](/docs/persistent-sessions).

**If roost was not shut down cleanly** — a crash, a reboot — and `persist` is
off, the next `roost` asks before it starts anything:

```
roost: a saved fleet from 2 h ago (2026-10-24 20:51): 2 sessions, 3 windows, 4 panes; 1 of 2 agents would resume.
  r restore it   p preview   n start fresh, do not ask again   l restore at login from now on: off
  Enter starts fresh (nothing is restored without an r).
```

`r` brings the fleet back and resumes its agents after you attach, `p` shows
the plan first, `n` starts fresh and does not ask about that save again, and
Enter starts fresh without deciding anything. `l` turns on `roost persist`,
which makes this automatic from then on: the fleet is placed at login and
nothing is asked.

`roost help` prints the full command list, with the owl on top:

![The roost help output: an ASCII owl above the full command list](/roost-help.png)

Next: [Setup and settings](/docs/setup), then [Enable the state badges](/docs/state-badges).

## Prior art and credit

Watching agent state from inside tmux is a well-trodden idea; `roost` is a deliberately minimal, isolation-first take on it. If you want a richer, sidebar-style experience, these projects pioneered the approach and are worth your time:

- [hiroppy/tmux-agent-sidebar](https://github.com/hiroppy/tmux-agent-sidebar) — a live sidebar with prompts, tool calls, worktrees, subagent trees
- [accessd/tmux-agent-indicator](https://github.com/accessd/tmux-agent-indicator) — pane-border / title / status-icon signals
- [samleeney/tmux-agent-status](https://github.com/samleeney/tmux-agent-status) — sidebar + fzf target switcher
- [craftzdog/tmux-claude-session-manager](https://github.com/craftzdog/tmux-claude-session-manager) — a popup picker across running Claude sessions
- [flavio87/tap-to-tmux](https://github.com/flavio87/tap-to-tmux) — phone push when an agent is waiting for input

`roost` trades their richness for staying completely out of your primary tmux and owning nothing but a few small shell files you can read end to end.
