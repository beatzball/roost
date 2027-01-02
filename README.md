# roost

```
░░                                        ░░
░░░                                      ░░░
░░░░░░           ░░░░░░░░░░           ░░░░░░
░░░░░░░░░   ░░░░░░░░░░░░░░░░░░░░   ░░░░░░░░░
 ░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░
  ░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░
    ▒░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░▒
   ▒▒▒▒▒▒░░░░░░░░░░░░▒▒░░░░░░░░░░░░▒▒▒▒▒▒
  ▒▒▒▒▒▒   ▒▒▒▒░░░░░░░░░░░░░░▒▒▒▒   ▒▒▒▒▒▒
  ▒▒▒▒▒   ▒▒▒▓▒▒▒▒░░░░░░░░▒▒▒▒▓▒▒▒   ▒▒▒▒▒
  ▒▒▒▒▒   ▒▒▒▒▒▓▓▓▒▒░░▒░▒▒▓▓▓▒▒▒▒▒   ▒▒▒▒▒
  ▒▒▒▒▒    ▒▒▒▒▒▒▓▓▓▒▒▒▒▓▓▓▒▒▒▒▒▒    ▒▒▒▒▒
  ▒▒▓▒▒▒     ▒▒▒▒▒  ▓▒▒▓  ▒▒▒▒▒     ▒▒▒▓▒▒
   ▒▒▓▓▓▒            ▒▒            ▒▓▓▓▒▒
   ▒▒▒▒▒▓▓                        ▓▓▒▒▒▒▒
     ▒▒▒▒▒▒▒▒       ░░▒▒       ▒▒▒▒▒▒▒▒
       ▒▒▒░░░▒▒░░ ░░░░▒▒▒░ ░░▒▒░░░▒▒▒
         ░░░░░░░░░░░░░░░▒▒░░░░░░░░░
              ░░░░░▒░░░░▒░░░░░
                   ░▒░░▒░
                     ░░
```

<div align="center">

[![ci](https://img.shields.io/github/actions/workflow/status/beatzball/roost/ci.yml?branch=main&label=ci&logo=github&style=flat-square)](https://github.com/beatzball/roost/actions/workflows/ci.yml)
[![tmux 3.2+](https://img.shields.io/badge/tmux-3.2+-1a7f37.svg?style=flat-square)](https://github.com/tmux/tmux/wiki)
[![license Apache-2.0](https://img.shields.io/github/license/beatzball/roost?color=0a66c2&style=flat-square)](LICENSE)
[![status beta](https://img.shields.io/badge/status-beta-a1591a.svg?style=flat-square)](docs/known-gaps.md)
[![docs roosting.dev](https://img.shields.io/badge/docs-roosting.dev-5b4fc4.svg?style=flat-square)](https://roosting.dev)

</div>

An on-demand tmux **agent view** for wrangling multiple AI coding agents —
without giving up your normal tmux setup or switching to a different terminal.

`roost` runs on its **own isolated tmux server** with its own config, so your
everyday `tmux` (config, sessions, plugins, muscle memory) is **never touched**.
Launch it with one command, run your agents as panes or windows inside it,
and each is badged with what its agent is doing:

> 💥 error · 🛑 blocked · ❓ asking · ⏳ working · ✅ done · 💤 idle. The first three are the ones waiting on a person.

State comes from **each agent's own lifecycle events** — Claude Code hooks, the
opencode plugin, the GitHub Copilot CLI extension, the agy title script, or one `roost state` call
from anything else — not from scraping process names or terminal output, so it's
accurate rather than guessed. No compiled binary, nothing that reaches into
`~/.tmux.conf`.
![Three agents in one roost session: the test suite running on the left, a Claude Code pane and an opencode pane stacked on the right, each badged with what its agent is doing](assets/roost-overview.png)

## 📖 Full documentation: [roosting.dev](https://roosting.dev)

Setup, key bindings, driving a fleet of agents, wiring the state badges, and
troubleshooting all live there. What follows is the short version plus what you
need to hack on roost itself.

## Requirements

- `tmux` ≥ 3.2 (needs pane options, `#{P:}` pane loops, and `display-popup`)
- `git`
- A powerline/Nerd Font for the tab separators — or run `roost init` and pick
  the plain-separator fallback
- An agent that can report its state, for the badges — Claude Code, opencode
  (1.x and 2), GitHub Copilot CLI, pi, OpenAI Codex CLI and Antigravity CLI (`agy`) have
  adapters here. agy needs no install step. Its shim supplies title settings
  inside roost. Passing your own `--settings` disables badges for that run.
  The installer wires the other agents you have; anything else calls
  `roost state`. The view itself works without any of them
- Optional: `fzf` (for the popups: the `prefix a` agent switcher, the
  `prefix o` omnibar and the `prefix t` threads)
- Optional: `python3` (for `prefix t` and `roost thread`, which show what your
  agents sent each other)
- Optional: [`preen`](https://github.com/beatzball/preen) (renders an agent's
  markdown for `roost read --render`; without it that flag prints the raw text)

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/beatzball/roost/main/install.sh | sh
```

One command, two halves — and it is worth ten seconds to know which is which,
because **two different things here are called "install"**:

1. **It places roost.** Clones to `~/.local/share/roost` and adds its `bin/` to
   your `PATH`, working out which startup file your shell actually reads —
   `.zshrc` for zsh (honouring `ZDOTDIR`), `.bash_profile` or `.bashrc` for
   bash depending on your platform, `config.fish` for fish — and refusing to
   add the same line twice.
2. **It wires your agents**, in the same step, by running `roost install` for
   you. Until a harness has roost's adapter no pane ever badges, so this is the
   half that used to get skipped.

Piped from `curl` it cannot stop to ask — stdin is the script itself, so a
prompt would eat the rest of it. Instead it prints a block naming what it is
about to write, says that every file it edits is backed up beside itself as
`<name>.roost-bak-<timestamp>`, and names the flag that skips it. Run from a
clone with a terminal, it asks first.

Options:

```sh
./install.sh --dir ~/tools/roost   # clone somewhere else
./install.sh --symlink             # symlink bin/roost into a PATH dir instead
./install.sh --no-wire             # place roost, wire nothing
./install.sh --dry-run             # print what it would do, change nothing
```

### `roost install` — the *other* one, for later

`roost install` is that second half on its own, run whenever you like.
**It does not fetch new roost code**: it re-wires the checkout you already have
to whatever is installed on the machine now. Re-run it after installing a
harness roost had not seen, after moving or re-cloning your checkout, or after
a roost release that adds an adapter. To pull new code as well, use
`roost upgrade` (see Upgrading below); `roost update` is the same command as
`roost upgrade`.

It is safe to repeat. Hooks you already have are kept and roost's own join
them — a `PostToolUse` formatter of your own survives — and a second run adds
no duplicates. Anything at an adapter path that is not roost's is left exactly
as found and named, with the command to replace it yourself if that is what you
want.

```sh
roost install --dry-run     # print the plan, write nothing
roost install --only pi     # one harness (opencode, pi, copilot, claude, codex)
roost install --print-only  # never edit JSON — print the blocks to paste
roost install --help        # -y/--yes, --symlinks-only, --records
```

**Two steps stay manual because both are prompts**, and `roost install` names
whichever apply when it finishes: codex's *"Trust all and continue"* at its
`Hooks need review` prompt, and copilot's per-directory *"wants to: handle
permission requests"*.

The user-facing walkthrough is
[roosting.dev/docs/getting-started](https://roosting.dev/docs/getting-started).

Prefer to do it by hand? roost is just a script:

```sh
git clone https://github.com/beatzball/roost.git roost
export PATH="$PWD/roost/bin:$PATH"   # add to your shell's startup file
```

The launcher resolves its own location (following symlinks), so it finds its
config and scripts no matter where you run it from.

## Upgrading

**Run the install command again.** It works on a machine with or without roost:

```sh
curl -fsSL https://raw.githubusercontent.com/beatzball/roost/main/install.sh | sh
```

Against a clone that is already there it does three things: `git pull
--ff-only`, skip the `PATH` line it added last time, and re-wire your agents.
That last part is not busywork — a release can add an adapter, and both
`settings.json` and `hooks.json` name roost by absolute path, so a checkout you
moved or re-cloned has to be wired again.

Claude and the three symlink adapters are repaired for you: roost checks
whether the checkout a hook names still exists, and replaces the entry when it
does not. **Codex is the exception, and it is deliberate.** Codex stores a hash
of each hook handler and silently stops running any handler whose hash no
longer matches — nothing is printed on stdout, on stderr, or in its TUI — so
rewriting one would un-badge a machine that had already granted trust. roost
refuses, says the checkout is gone rather than blaming a different one, and
leaves it to you: run `roost hooks codex` and copy the object into
`~/.codex/hooks.json` yourself.

Run it from a directory that is not itself a roost clone and that is the whole
story: one copy on the machine, pulled, no second `PATH` line, agents re-wired.

Worth knowing:

- **Where you run it from decides which checkout it installs.** `here` comes
  from `dirname -- "$0"` (`install.sh:80-84`), and under `curl … | sh` `$0` is
  `sh` — so it resolves to your **current working directory**, not to any
  clone. Stand in a roost clone and the piped line takes the
  `installing from this checkout` branch on *that* clone: no pull, no network,
  exactly as `./install.sh` does. The branch is deliberate — neither form yanks
  code out from under someone working in a checkout — but reaching it by
  accident still looks like a clean run. It also appends a *second* `PATH`
  line, for that clone — the duplicate check is per bin directory — and being
  last in the rc file it wins, so `roost` afterwards resolves to the copy you
  were standing in rather than the one you meant to upgrade. `cd` somewhere
  neutral first; the two lines below are how you catch it if you did not.
- **A non-default install needs `--dir`.** The bare line looks only at
  `${XDG_DATA_HOME:-$HOME/.local/share}/roost`. Installed anywhere else it does
  not find it, clones a fresh copy at that default, and leaves you with two:
  `… | sh -s -- --dir /path/to/roost`.
- **`--ff-only` refuses rather than clobbers.** A clone with local commits or a
  diverged branch warns `could not update; keeping what is there`, and the run
  carries on with the `PATH` and wiring steps rather than aborting.
- **`roost install` does not fetch.** `roost upgrade` does. `install` re-wires
  the checkout you have and never touches roost's own code. When git already
  knows locally that the checkout is behind, it says how far and prints
  `roost upgrade` as the command to run — it does not fetch to find out.

**Check it upgraded the copy you meant.** The first two lines it prints are the
branch it took and the path it took it on: `roost: already cloned` (found that
clone and pulled it) or `roost: installing from this checkout` (installed that
directory as it stands, no pull). If the path is not the install you meant,
stop — the rest of the run is about a different copy.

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

## Quick start

```sh
roost doctor   # check tmux version, truecolor, fzf, hooks, adapter links, notifier
roost init     # pick theme, glyph set, separator style; print the Claude hooks
roost          # start/attach the default session ("main")
```

The prefix is `Ctrl-s`. Detach with `prefix d`, like any tmux. `prefix a` lists
your agents, and `prefix t` shows what they sent each other. All keys:
[roosting.dev/docs/using-roost](https://roosting.dev/docs/using-roost#keys).

Badges come from the wiring the installer already did. If a pane is not
badging, `roost doctor` names the harness and ends that line with
`, or run: roost install`. To wire by hand instead, `roost hooks` prints the
Claude block and `roost hooks codex` the codex one. Full walkthrough:
[roosting.dev/docs/state-badges](https://roosting.dev/docs/state-badges).

`roost install` also links the roost skill (`skills/roost`) so an agent in a
pane knows the coordination loop. Each link is `<folder>/roost`, in the
harness's own skills folder: Claude Code `$CLAUDE_CONFIG_DIR/skills` (default
`~/.claude/skills`), codex `$CODEX_HOME/skills`, opencode
`$XDG_CONFIG_HOME/opencode/skills`, copilot `$COPILOT_HOME/skills`, pi
`$PI_CODING_AGENT_DIR/skills`. The table is `roost_skill_dir` in
`scripts/lib/roost-adapters.sh`. For any other agent, install the portable
skill:

```sh
npx skills add beatzball/roost --skill roost
```

## Prior art & credit

Watching agent state from inside tmux is a well-trodden idea; `roost` is a
deliberately minimal, isolation-first take on it. If you want a richer,
sidebar-style experience, these projects pioneered the approach and are worth
your time:

- [hiroppy/tmux-agent-sidebar](https://github.com/hiroppy/tmux-agent-sidebar) — a live sidebar with prompts, tool calls, worktrees, subagent trees
- [accessd/tmux-agent-indicator](https://github.com/accessd/tmux-agent-indicator) — pane-border / title / status-icon signals
- [samleeney/tmux-agent-status](https://github.com/samleeney/tmux-agent-status) — sidebar + fzf target switcher
- [craftzdog/tmux-claude-session-manager](https://github.com/craftzdog/tmux-claude-session-manager) — a popup picker across running Claude sessions
- [flavio87/tap-to-tmux](https://github.com/flavio87/tap-to-tmux) — phone push when an agent is waiting for input

`roost` trades their richness for staying completely out of your primary tmux and
owning nothing but a few small shell files you can read end to end.

---

# Contributing

Everything below is for people working **on** roost.

## Repo layout

Pane commands resolve stable addresses through `scripts/lib/roost-pane-id.sh`.
`scripts/lib/roost-pane-name.sh` issues and resolves pane names using the word
lists in `scripts/lib/roost-names/`.
The resolver translates to the selected server's tmux pane number before a
verb acts. See the [addressing guide](https://roosting.dev/docs/driving-a-fleet#pane-addresses)
for the forms people can pass.

```
bin/roost                   # launcher / CLI (up, session, new, spawn, split, view,
                            #   whoami, targets, ssh, send, read, screen, reply,
                            #   wait-done, state, hooks, doctor, validate, ext, wiring, install,
                            #   update, init, settings, status, kill). Its `*)` fallback
                            #   is the extension dispatcher — see "The extension seam"
tmux/roost.conf             # the isolated agent-view config
shims/agy                   # supplies title settings inside roost panes
shims/claude                # roost's claude shim: inside a roost pane it adds
                            #   `--settings` with roost's hooks, anywhere else it
                            #   execs the real claude untouched. shims/.roost-shim
                            #   marks the directory so the lookup skips it (#58)
shims/codex                 # roost's codex shim: inside a roost pane it adds
                            #   `--no-daemon` to an interactive codex (bare,
                            #   resume, fork), so its hooks run in that pane's
                            #   own codex and not codex's shared server (#145)
scripts/roost-pane-shell    # what a wired pane runs: the shim directory first on
                            #   PATH, then the login shell or the given command.
                            #   The server's own PATH never reaches a pane
scripts/roost-wiring        # `roost wiring`: generates ~/.config/roost/wiring/, sets
                            #   default-command and OPENCODE_CONFIG_DIR when a server
                            #   starts, and every way to turn that off
scripts/roost-agent-state   # hook target that records agent state
                            #   (+ elapsed-time stamp, block notify, and the
                            #    turn's reply from the Stop payload)
scripts/roost-status        # status-bar roll-up of agent-pane counts
scripts/roost-switch        # fzf agent switcher, panes grouped by window (prefix a)
scripts/roost-omnibar       # fzf popup of actions in two steps (prefix o); glue
                            #   over `roost do` --list, --inputs and --choices
scripts/roost-threads       # fzf popup of what panes sent each other (prefix t)
scripts/roost-thread.py     # the reader behind it and behind `roost thread` (#451)
scripts/roost-do            # `roost do` (#328): the five built-ins, the actions
                            #   files and their loader, the placeholder rewrite,
                            #   and the file finder over a reply and a screen
config/actions              # the presets roost ships for `roost do spawn`
scripts/roost-notify        # notification delivery: the desktop chain per platform,
                            #   plus the OSC backend that reaches the human's own
                            #   terminal when the fleet is on another machine (#46)
scripts/roost-doctor        # preflight checks (tmux version, truecolor, fzf, JSON
                            #   reader, hooks, adapter links, notifier)
scripts/roost-init          # setup wizard (theme, glyphs, separator style, prints hooks)
scripts/roost-install       # `roost install`: wire every installed
                            #   harness to THIS checkout — three adapter symlinks, the
                            #   claude and codex hook files, copilot's EXTENSIONS flag.
                            #   Refuses rather than replace a file that is not roost's
scripts/roost-settings      # live settings TUI (prefix S)
scripts/roost-next-blocked  # select the most urgent pane: error, else blocked, else asking (prefix b)
scripts/roost-ext           # `roost ext`: install, list, info, verify, update, remove
scripts/roost-themes.sh     # built-in theme palettes
scripts/lib/roost-adapters.sh   # the one table of where each adapter goes, so an
                            #   install plan and a doctor report cannot disagree
scripts/lib/roost-hooks.sh  # the ONE definition of the claude and codex hook JSON.
                            #   Codex hashes what it trusts, so a second copy that
                            #   drifted by a byte would un-badge a trusted machine
scripts/lib/roost-json.sh   # the atomic, backed-up JSON merge behind `roost install`
                            #   (and the honest degrade when there is no JSON tool)
scripts/lib/roost-config.sh # shared config helpers
                            #   (surgical writer, glyph/sep maps, live-apply)
scripts/lib/roost-reply.sh  # the one place that decides how a reply is
                            #   truncated to fit tmux's command-length limit
scripts/lib/roost-record.sh # the per-pane record (#74): each turn's reply kept
                            #   whole on disk, the liveness check, prune and sweep.
                            #   Sourced by the Stop hook and by `reply`, `read`
                            #   and `forget`. The pane option stays the truth
scripts/lib/roost-jsonout.sh # `--json` output (#41): the awk byte encoder, and
                            #   tmux reads that do not trust a delimiter. Sourced
                            #   only inside a --json branch. Its header records two
                            #   bash 5 traps that silently corrupt bytes -- read it
                            #   before touching a value it encodes
scripts/lib/roost-events.sh # the event log (#98): one JSON line per state change,
                            #   written with no lock, rotated in segments, read
                            #   back with cursors by `roost events`. Sourced by
                            #   the hook, by `events` and `forget`, and by
                            #   roost-unblock.sh; tmux/roost.conf's close hooks
                            #   reach it through `events --reconcile`
scripts/lib/roost-socket.sh # the one place that answers "which tmux server am I
                            #   in?", for bin/roost and roost-agent-state alike
scripts/lib/roost-ext.sh    # the extension seam's helpers: XDG paths, manifest
                            #   reading, the tiny semver range check, and the
                            #   fork-free ext.index lookup bin/roost dispatches on
scripts/lib/roost-fzf.sh    # what the installed fzf can do (live, basic, none),
                            #   asked by both popups and by doctor
scripts/lib/roost-targets.sh # where each tab and pane is drawn, for `roost
                            #   targets` (#378). tmux has no format for a tab's
                            #   place, so it repeats tmux's own arithmetic; its
                            #   test presses the real mouse to hold it to that
scripts/roost-targets.py    # the `--neru` filter: cells to screen points, put
                            #   into the list `neru query hints --json` prints
scripts/lib/roost-opencode.sh # which opencode is on PATH, 1.x or 2.x -- asked by
                            #   doctor and by wiring, which must not set
                            #   OPENCODE_CONFIG_DIR for 2.x (#154)
adapters/agy/roost-agy-title # per-pane state and transcript replies for Antigravity CLI
adapters/opencode/roost.js  # opencode plugin that reports state and the reply
adapters/copilot/extension.mjs  # GitHub Copilot CLI extension, same two jobs
adapters/pi/roost.ts        # pi extension, same two jobs (.ts: pi loads it
                            #   through jiti, so there is no build step)
adapters/codex/roost-codex-hook # OpenAI Codex hook shim: maps five codex hook
                            #   events onto roost-agent-state. Exists because
                            #   codex HASHES what you register and skips a
                            #   handler that changes, so the registration is
                            #   frozen and all churn lives behind this file
skills/roost/SKILL.md       # the portable agent skill
site/                       # the roosting.dev documentation site (Litro, SSG)
tests/                      # the shell test suite
docs/known-gaps.md          # shipped risks and why each was left
```

Everything is plain tmux and bash. `fzf` is needed only for the popups on
`prefix a`, `prefix o` and `prefix t` (each degrades to a hint if missing).
`prefix t` and `roost thread` also need Python 3.

## How it works

- `bin/roost` starts `tmux -L roost -f tmux/roost.conf` — a second tmux server,
  fully separate from your default one (different socket, different config).
- `tmux/roost.conf` badges each window from its **panes**: one glyph per distinct
  agent state present, urgency-ordered and deduplicated, computed live from
  `#{P:}` so a pane dying never leaves a stale badge. Glyphs are shape-distinct
  (not just colour-distinct), so the bar still reads correctly if you're
  colourblind. Backgrounds mark only which window is **active**, which keeps
  every tab's text high-contrast.
- Claude hooks call `scripts/roost-agent-state <state>`, which stamps the **pane**
  identified by `$TMUX_PANE`, then repaints. The opencode and copilot adapters
  reach the same stamp through the public `roost state` / `roost reply`
  commands, so no adapter carries tmux knowledge of its own. Pane scope is what
  lets two agents share one window — `roost split` puts a second agent beside
  the first without either clobbering the other's badge. A pane is an agent only
  if it has been stamped, so a plain shell or a `tail -f` never badges anything.
- Notifications fire for `blocked` and `error` only, and only when the pane is
  off-screen. Every backend in `scripts/roost-notify` delivers to the desktop of
  the machine roost runs on, so a remote fleet had nowhere to deliver: the OSC
  backend writes a terminal notification sequence to the attached **client's**
  tty, which is the far end of the SSH connection. It has to be the client's tty
  and not the pane's — a pane write would need `allow-passthrough`, and tmux
  passes a sequence through only while that pane is *visible*, which is never
  true when roost notifies. Which clients get written to is decided per client
  from tmux's own view of them — never from the notifier's own environment,
  which keeps `SSH_CONNECTION` for the life of a pane — and a control-mode
  (`-CC`) client is skipped, because its connection carries tmux's protocol
  rather than a screen. Each write is bounded by a watchdog: a terminal that
  has stopped reading fills its pty and would otherwise block the hook, and
  the hook is on the agent's turn. `tests/test-notify-osc.sh` carries the
  measurements and the byte-exact expectations;
  [Notifications](https://roosting.dev/docs/notifications) is the user-facing
  page.

## The extension seam

`roost ext` installs subcommands from a git repository. Two of its three
audiences are documented on the site, and neither of them is reading this file:

- **Installing and running one** — what installing does and does not check,
  what `needs` declares, where the files go, and the three ways to turn the
  seam off: [roosting.dev/docs/extensions](https://roosting.dev/docs/extensions).
- **Writing one** — the repository layout, every manifest field, the
  environment a command is handed, the socket idiom, and how to install your
  own work from a bare repository on your disk before you publish it:
  [roosting.dev/docs/writing-an-extension](https://roosting.dev/docs/writing-an-extension).
  An extension author never touches this repository, so the manifest schema
  and the environment contract live on that page rather than in this one. If
  you change either, change it there — see AGENTS.md §11.

This section is the third audience, and only the third: where the seam lives
in roost's own code.

Three files, and nothing else in the tree changes shape:

- **`bin/roost`** — the dispatcher lives in the `*)` fallback of the subcommand
  `case`, the branch that used to only print usage. A core subcommand never
  reaches that branch, which is the mechanism behind the guarantee the
  [docs page](https://roosting.dev/docs/extensions) gives users. It is also what
  keeps the feature revertible: the seam is that one branch plus the two files
  below, one docs page and one test file, so taking it out is a single clean
  revert with no core behaviour to rewrite. Keep new work inside that branch.
- **`scripts/roost-ext`** — the six verbs, the consent block, and the clone
  flags that keep git from executing anything on the way in.
- **`scripts/lib/roost-ext.sh`** — paths, manifest reading, the semver range
  check, and `roost_ext_index_lookup`, which the dispatcher calls on every
  mistyped subcommand and which therefore forks nothing.

The design, including why each control is where it is, is in
[`docs/airig/specs/2026-09-08-extension-seam.md`](docs/airig/specs/2026-09-08-extension-seam.md).
`tests/test-ext.sh` is the suite; its fixtures are under `tests/fixtures/ext-*`.

### Contract 1

`ROOST_CONTRACT` in `bin/roost` is the version of the *seam*, separate from
`VERSION`, which is the version of the product. Contract 1 is **commands only**:
an extension adds subcommands and nothing else. Agent-state events are contract
2 and have no consumer yet — the integer is what lets them arrive later without
breaking a contract-1 extension.

### Working on the seam

A manifest field is read in three places, so a change to one is usually a
change to three: `_ext_manifest_gate` in `scripts/roost-ext` validates it,
the `install` and `update` arms of the same file render it in the block a user
is asked to approve, and `roost_ext_index_write` in `scripts/lib/roost-ext.sh`
turns the result into the dispatch table `bin/roost` obeys. Every JSON read
here has **two** engines, python3 and jq, and `tests/test-ext.sh` asserts them
against each other — a field taught to one and not the other passes every test
on the machine you happen to be on.

Nothing in this repository, in its output, or on the site should describe an
extension as checked, screened, or vouched for. There is no scanner here and
there is no verdict to print; see the Security section of
[the spec](docs/airig/specs/2026-09-08-extension-seam.md) for why that is a
design decision rather than a gap waiting to be filled.

## Cutting a release

`VERSION` is the release number and the single source of truth — `bin/roost`
reads it at startup. Bumping it is what declares a release, so:

1. Bump `VERSION`.
2. Write the matching `## [X.Y.Z]` section in `CHANGELOG.md`, by hand.
3. Open a PR. CI fails it if the two disagree.
4. On merge to `main`, CI tags `vX.Y.Z` and cuts a GitHub Release whose body is
   that changelog section. It is idempotent — a merge that did not bump
   `VERSION` does nothing.

The mechanics live in `scripts/roost-release-gate`, not inline in the workflow,
so `tests/test-release-gate.sh` can exercise them. That script's header records
why this is not release-please or semantic-release: both derive the changelog
from commit subjects, and this project writes prose subjects rather than
Conventional Commits. Adopting either would mean rewording every commit and
replacing a written changelog with a generated one.

## Running the tests

```sh
bash tests/run.sh          # the whole suite
python3 tests/test-contrast.py   # theme contrast validator
bash tests/test-panes.sh   # a single file
```

Tests spin up a throwaway tmux server; they do not touch your real one. The
suite uses a C compiler (`cc`) to build test harness stubs. CI runs the same
two commands on `ubuntu-24.04`, `ubuntu-latest` (26.04), and `macos-latest`
(`.github/workflows/ci.yml`), the suite split four ways per runner.

```sh
SHARD=2/4 bash tests/run.sh          # shard 2 of 4, the way one CI job runs it
SHARD=2/4 bash tests/run.sh --list   # which files that shard holds; runs nothing
```

A shard prints the same per-file lines and the same `N passed, M failed`
summary for its files, so four shard totals add up to a full run's. Files are
spread by measured seconds (a table at the top of `tests/run.sh`, longest
first onto the lightest shard), not by count, so the slowest files land in
different jobs; a new test file joins a shard the moment it exists, and
`tests/test-run-shards.sh` pins the assignment. To find the shard a file is
in, grep the four `--list` outputs, or read the "Which files this shard runs"
step of each CI job.

`tests/live/opencode-smoke.sh` drives real opencode against a local model to
check the adapter end to end. It is **not** part of `tests/run.sh` — run it by
hand after an opencode upgrade.

It also installs `tests/live/event-log.js` as a second plugin, so a run records
opencode's whole event stream with each event's `sessionID`, and prints it
through `tests/live/event-report.py`. The badge assertions say what the pane
showed; the log is what says why, and it is where the answers to
[docs/known-gaps.md](docs/known-gaps.md) about opencode came from. A failing
run keeps its logs in `/tmp/amx-events.*` and prints the path.

`tests/live/copilot-smoke.sh` is the same thing for GitHub Copilot CLI, and it
needs no GitHub account: it points copilot at a local ollama through
`COPILOT_PROVIDER_BASE_URL`, which copilot's own `copilot help providers` says
removes the authentication requirement, and redirects `COPILOT_HOME` to a
scratch directory so no stored credential is reachable. It installs
`tests/live/copilot-event-log.mjs` as a second extension for the same reason the
opencode run installs a spy plugin.

`tests/live/pi-smoke.sh` is the same thing for pi, and it needs no account
either: `PI_CODING_AGENT_DIR` points pi at a scratch config directory holding a
single local-ollama provider, so the real `~/.pi` is neither read nor written.
It installs `tests/live/pi-event-log.ts` as a spy extension for the same reason
the other two runs do, plus `tests/live/pi-gate.ts` — a stand-in permission gate
that exists only so the `blocked` case has a dialog to see. pi ships no
permission prompts of its own; that gate is a **test fixture and not part of the
adapter**, and nothing outside `tests/live/` installs it.
`tests/live/codex-smoke.sh` is the same thing for OpenAI Codex CLI, and it needs
more scaffolding than either. Codex cannot drive ollama out of the box — it
sends tool definitions ollama rejects, and reports the resulting HTTP 500 as
"We're currently experiencing high demand" — so everything goes through
`tests/live/codex-tool-proxy.py`, which strips them. It also drives codex's hook
trust prompt for real rather than passing
`--dangerously-bypass-hook-trust`, because an untrusted hook is exactly the
failure that leaves no trace anywhere else. Read its header before running it:
codex has upgraded this machine's own binary from inside a run, and the test
carries a setting that asks it not to
([docs/airig/issues/2026-08-29-codex-upgrades-its-own-host.md](docs/airig/issues/2026-08-29-codex-upgrades-its-own-host.md)).

`tests/live/tcp-forward.py` is how a run makes a dead provider come back inside
one opencode, copilot or pi process, which the recovery cases need and a config
rewrite cannot do — the file's docstring has the measurement.

## `roost validate` — the report a tester sends back

```sh
roost validate                  # drives YOUR providers; walk away
roost validate --opencode-cloud # opencode via a free cloud model; no account
roost validate --local          # drives a local ollama instead; spends nothing
roost validate --quick          # skip the ollama smoke suites above
```

Not a test, and deliberately out of reach of `tests/run.sh` — that globs
`tests/test-*.sh`, so `scripts/roost-validate` cannot be picked up and a
long live run can never land in CI. It sits next to `roost doctor` because it
is the same kind of thing: something a **user** runs to tell us what happened
on their machine.

Where doctor reads the configuration, validate drives it, and writes the report
itself. One run produces one file covering the environment and every version,
`roost doctor` verbatim, both offline suites with their exit codes reported
separately from their counts ([AGENTS.md](AGENTS.md) §8), the smoke suites
above, a uniform end-to-end drive of every installed harness — badge sampled
over time rather than read once, `roost read` against `roost screen`, `roost
send`'s exit-3 refusal at a real dialog — and the two entries in
[docs/known-gaps.md](docs/known-gaps.md) as explicit REPRODUCED / NOT
REPRODUCED checks.

**The default drives each harness against the tester's own provider, and that
is the whole value of it.** Everything in `tests/live/` runs against a local
ollama because that is how our own tests run without credentials — and a 3B
local model barely calls tools, never spawns a subagent, and answers in
seconds. Tool calls are what drive `PostToolUse`, permission dialogs and the
`working`→`blocked`→`working` transitions this badge mapping is almost entirely
about; subagents are trap T1 in the adapter contract; and real latency is where
our ordering bugs have lived (`#14` was a message re-announced *after* its
content). Codex is the sharpest case: it cannot drive ollama at all without
`tests/live/codex-tool-proxy.py` stripping tool definitions ollama rejects, so
a local codex run exercises that proxy and a run on a real account exercises
the code path we ship. `--local` keeps the old behaviour for a machine with no
accounts wired, and the report records per harness which tier ran.

**A third tier exists for opencode alone, and it is the best fallback there
is.** opencode ships free cloud models that need no account and no key —
`opencode auth list` can report zero credentials while `opencode models` lists
seven — and they are a genuinely remote provider. `--opencode-cloud` drives
opencode against one. Measured on this repo's own machine against a token that
existed only in a file on disk and never in a prompt, so a tool call was the
only way to produce it: five of seven called the tool, and both models driven
through the TUI reached a real permission dialog in 3–4 seconds with a clean
release to `done`. `granite4.2:3b` took 55s to do the same and frequently
declines to call a tool at all, which is why `tests/live/*-smoke.sh` have to
treat "the model never called the tool" as a SKIP. So for opencode this tier is
strictly better than the local one, and it costs the tester nothing.

Two measured facts shape how it is implemented, and both would have made a
naive version lie. **The model list is not stable** — one model disappeared and
another arrived between two runs an hour apart — so the model is resolved
against `opencode models` at runtime rather than pinned. And **the opencode TUI
silently runs a different model when given an id it does not know**: a config
naming `opencode/no-such-model-zzz` answered normally with "Build · Big Pickle"
on its own footer, no error and no warning. An unrecognised id is therefore
refused up front, because a page of green results attributed to a model that
never ran is worse than any failure this script can report. A free tier that
throttles is reported as the provider's own message and a SKIP, never a FAIL —
a tester who sees FAIL on a rate limit reports the wrong bug.

Two consequences of that default, both handled rather than hidden: the run
spends the tester's own money (announced before it starts, a handful of
one-line prompts per harness, and `--local` avoids it), and real turns are slow
and uneven — so every bound is sized for a real provider and reaching one is
reported as a **TIMEOUT** row, distinct from a FAIL, because "the reply did not
arrive in N seconds" and "the reply was wrong" are different findings.

It replaced a 240-line manual pack that asked a volunteer to observe all of
that by hand and fill in a form. Hand-copied observations are the least
reliable evidence available, and the field most often left blank was the one
that mattered most: a suite's exit code, as opposed to its PASS/FAIL counts.

It asks exactly one question before it starts, and the split behind it is worth
keeping straight. A missing **provider** is the tester's account and is never
ours to arrange — that stays a SKIP. A missing **adapter symlink** is the
install step of the thing they agreed to test, `roost doctor` already prints
the command, and skipping four harnesses to make someone run four commands and
start again puts back the manual work this script exists to remove. So it lists
what is missing, asks once for all of them, and links them on a yes. Symlinks
and adapters only — no hooks file, no codex trust, no `settings.json`, no
provider config, since each of those carries a credential or needs an answer at
an interactive prompt. It never replaces a path that is not already our symlink,
and the report prints an `rm` for every link the run created. `--install` /
`--no-install` answer it up front; a pipe with neither defaults to no.

Its other boundaries are in the file's own header and are not negotiable: its
own `-S` socket in a `mktemp -d` (never the caller's tmux, never a live
`-L roost` server), no authentication ever, every wait bounded, and the report
assembled from an `EXIT` trap so a crash halfway through still leaves a file
worth sending. Absolute paths, usernames and hostnames are substituted before
anything is written; `--keep-home-paths` turns that off.

Claude Code is the one harness it will not drive, and the report says so where
it matters: there is no local-provider seam for it, and redirecting `HOME` to
isolate the config takes the credential with it.

## Working on the docs site

The site in `site/` builds to static HTML and deploys to
[roosting.dev](https://roosting.dev) on every push to `main`.

```sh
cd site
pnpm install
pnpm dev      # http://localhost:3000
pnpm build    # must exit 0
```

Pages are Markdown in `site/content/docs/`. Read
[`site/AGENTS.md`](site/AGENTS.md) before editing — it covers the frontmatter
format, the sidebar, and how to verify a change. Any coding agent should read
that file too.

## Known gaps

[`docs/known-gaps.md`](docs/known-gaps.md) records risks carried by what has
already shipped, and why each was left rather than fixed. Read it before
changing the state vocabulary, the glyph accessor, or the opencode adapter.
