---
title: Setup and Settings
description: Run the setup wizard, pick a theme and glyph set, and change settings live.
sidebar:
  order: 2
---

## The setup wizard

```sh
roost doctor   # check tmux version, truecolor, fzf, hooks, adapter links, notifier
roost init     # pick theme, glyph set, separator style; print the Claude hooks
```

`roost init` writes `~/.config/roost/roost.conf` and is safe to re-run (it backs up the previous file). Reload a running roost with `prefix + r`.

## Roost's own wiring, and backing out of it

When a roost server starts, roost wires the agents you start **inside** its
panes: an `agy` or `claude` you type by hand, one `roost spawn` starts, and one another
agent starts. It does this without editing your own config files.

- **agy** needs no install step. Its shim supplies [title settings](/docs/state-badges#antigravity-cli) for this run. Your own `--settings` disables the badge.
- **claude** runs through a small roost shim that adds one flag, `--settings`,
  naming a file under `~/.config/roost/wiring/`. That file holds only roost's
  hooks. Your own settings — model, permissions, env, plugins, your own hooks —
  all still apply.
- **opencode 1.x** gets `OPENCODE_CONFIG_DIR`, pointing at a folder under
  `~/.config/roost/wiring/`, which opencode 1.x merges with your own
  configuration.
- **opencode 2** gets nothing, on purpose. opencode 2 reads that folder
  *instead of* your own configuration, so setting it would drop your model,
  providers and permission rules. roost checks which opencode you have when the
  server starts and leaves the variable unset for 2.x. A pane that was already
  open before you upgraded roost or opencode still has it: run
  `unset OPENCODE_CONFIG_DIR` there, and `roost wiring on` for new panes.
  `roost doctor` tells you when this applies.
  opencode 2 badges through `roost install` instead — see
  [State Badges](/docs/state-badges).
- **codex** runs through a small roost shim too. When you start codex
  interactively — `codex`, `codex resume`, `codex fork` — it adds one flag,
  `--no-daemon`, so that codex runs on its own instead of joining codex's
  shared background server. On that server every codex pane's hooks report as
  the pane that started it, so with several codex panes the badges land on
  the wrong pane (see [State Badges](/docs/state-badges)). Every other codex
  command runs exactly as you typed it. codex's hooks themselves still come
  from `roost install`.

  With roost's wiring on, `roost spawn`, `roost split`, `roost revive` and
  `roost restore` go through the shim — unless your shell's startup files put
  codex's own directory ahead of it again (for example a `brew shellenv` line
  in `~/.zshenv`, which the shell that `roost spawn NAME "codex"` starts
  reads). A `codex` you **type** in a pane often does not: a pane's shell
  is a login shell, and on a Mac with Homebrew your `~/.zprofile` usually runs
  `brew shellenv`, which puts Homebrew's codex ahead of roost's shims. That
  codex uses the shared server and badges as it did before: right when it is
  the one codex pane and its codex started that server; wrong or missing with
  several codex panes, or when the server was started elsewhere (codex's own
  updater can keep one running). `roost doctor` run in the pane tells you
  which one you get. To fix it, put roost's shims first again after your
  startup files, or start codex with `--no-daemon`.
- **pi and copilot** still badge only through `roost install`. See
  [State Badges](/docs/state-badges).

Each roost checkout gets its own folder under `~/.config/roost/wiring/`, so a
second roost server started from another checkout never changes the files the
first one uses.

Outside roost, nothing changes. If you already ran `roost install`, nothing
runs twice: the hooks in both places are the same commands, and Claude runs a
command once.

You can back out at every level:

| to run without roost's wiring | do this |
|---|---|
| one `claude` | `ROOST_NO_SHIM=1 claude` |
| one `codex` (it joins codex's shared server, so its badge is right only while it is the one codex pane and started that server) | `ROOST_NO_SHIM=1 codex` |
| every `claude` or `codex` you type in one shell | `export ROOST_NO_SHIM=1` (a `roost spawn` from that shell is still wired — unless that command is what starts the roost server, which then opts out every pane until `roost wiring on`) |
| new panes in one roost session | `roost wiring off -t SESSION` (undo: `roost wiring on -t SESSION`) |
| this roost server, until it stops | `roost wiring off` (undo: `roost wiring on`) |
| every roost server, from the start | `set -g @roost-wiring-enabled off` in `~/.config/roost/roost.conf` |
| all of it, files included | `roost wiring remove` (undo: `roost wiring on`) |

`ROOST_NO_SHIM` must have a value: `ROOST_NO_SHIM=` with nothing after it is not
a request to back out. For one opencode run, use
`env -u OPENCODE_CONFIG_DIR opencode`. You can also run `claude` by its full
path, which never goes through the shim. The same is true of `codex` by its
full path: it joins codex's shared server, so its badge is right only while it
is the one codex pane and started that server.

`roost wiring remove` deletes `~/.config/roost/wiring/` and leaves a
`~/.config/roost/wiring.off` marker, so the next server start does not wire
anything. After a restart, roost behaves as it did before wiring existed.
`roost wiring on` removes the marker again. None of these commands edit your
`roost.conf`, `~/.claude` or `~/.config/opencode`.

A `default-command` you set in your own `roost.conf` is kept. New panes that
start a plain shell then do not get the shim; commands started with `roost
spawn` or `roost split` still do. `roost doctor` tells you which state you are
in.

## Themes

`roost`, `catppuccin-mocha`, `catppuccin-latte`, `tokyonight-storm`, `tokyonight-day`, `gruvbox`, `nord`, `rose-pine`.

Pick one in `roost init`, or set `@roost-color-*` options by hand in `~/.config/roost/roost.conf`.

## Changing settings later

`roost settings` opens an fzf menu to change the **theme**, **glyph set**, **separator**, **notifications**, and **tab bar** — one at a time. Each pick applies live to the running server (no restart) and is saved to `~/.config/roost/roost.conf`. Inside roost, press **`prefix S`** (`Ctrl-s S`) to open it right where you are.

Unlike `roost init` (which regenerates the whole config), `roost settings` edits just the one line it changes, leaving any hand-added config untouched.

**Tab bar** puts the row of tabs at the **top** (the default) or the **bottom** of the screen. tmux draws that row only across the screen, so a column of tabs on the left or right is not a setting; [#224](https://github.com/beatzball/roost/issues/224) tracks it. The choice is saved as tmux's own `set -g status-position "bottom"` line, so you can also write that line by hand, and `roost init` keeps it when it rewrites the file.

The **theme**, **glyph**, and **separator** pickers preview live: as you move through the list the bar updates on the running server, **Enter** commits the choice, and **Esc** reverts to what you had. The currently-saved option is marked with a `✓`.

![The roost settings menu: theme, glyphs, separator, notifications and tab bar](/roost-settings.png)

Drilling into **glyphs** shows each set with its own icons, and `✓` marks the
one currently saved:

![The glyph-set picker showing the emoji, orbs, ascii and nerd sets](/roost-settings-glyphs.png)

## Notifications

A blocked agent on a window you are not watching pings you. The backend chain,
your own notifier, and the path that reaches your terminal when the fleet runs
on another machine all live on one page: **[Notifications](/docs/notifications)**.
