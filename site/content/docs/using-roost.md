---
title: Using roost
description: Sessions, windows, key bindings, and the at-a-glance status signals.
sidebar:
  order: 3
---

## Commands

```sh
roost             # start/attach the default session ("main")
roost session a   # start/attach a named session — as many as you like
roost session b   # a second workspace, sharing the same server
roost new api     # open a new agent window named "api" and attach
roost status      # list running sessions + agents and their states
roost kill a      # kill session "a" (omit the name to stop the whole server)
roost settings    # change theme/glyphs/separator/notifications/tab bar, live
```

`roost kill` with no session name stops the whole server: every session and every agent on it ends. `roost stop` and `roost down` are the same command. On a terminal it asks first. It prints what will end, for example `This ends 14 agents in 6 sessions.`, and stops the server only when you type `y`. Off a terminal (a script, a pipe) it does not ask: it refuses and exits 1 unless you pass `--yes` (or `-y`). `roost kill NAME` names one session and never asks.

Detach with the prefix then `d`, like any tmux. Inside `roost`, run your agents as windows (`claude`, `codex`, `aider`, …) and the status bar shows one badged tab per agent — so you can see who is blocked at a glance.

## Sessions

**Sessions** all share one server, so the status counts and the `prefix a` switcher roll up across every session. `roost session a` and `roost session b` give you separate workspaces you attach and reattach independently, while still seeing the whole herd in one place.

## Window names

**Window names** auto-follow each agent's project (the basename of its working directory), so an agent in `~/work/api` shows up as `api`. Give a window an explicit name with `roost new NAME` or the rename key and it sticks.

## Keys

The prefix is **`Ctrl-s`** and the bindings mirror a typical GNU-Screen-style tmux config, so there is nothing new to learn:

| key | action |
|-----|--------|
| `prefix c` | new agent window |
| `prefix -` / `prefix _` | split stacked / side-by-side |
| `prefix h j k l` | move between panes |
| `prefix H J K L` | resize pane (repeatable) |
| `prefix > / <` | swap pane forward / back |
| `prefix C-c` | new session |
| `prefix a` | **agent switcher** — fzf popup of all agents + state + elapsed time, with a live preview (see [below](#the-agent-switcher)) |
| `prefix b` | **go to the most urgent agent** (error, else blocked, else asking) |
| `prefix o` | **omnibar** — fzf popup of roost actions: start a preset, open a file an agent named, move a pane, send a brief, close the done panes (see [below](#the-omnibar)) |
| `prefix t` | **threads** — fzf popup of what your agents sent each other (see [Driving a Fleet](/docs/driving-a-fleet#read-what-your-agents-said-to-each-other)). It replaces tmux's clock |
| `prefix r` | reload roost config |
| `prefix S` | **settings** — change theme/glyphs/separator/notifications/tab bar, live |

## At-a-glance signals

### Status bar counts

The top-right shows the whole herd rolled up, for example `💥1 🛑4 ⏳1 🔄2 ✅3` (error / blocked / working / background / done), so you see the picture even when the window tabs scroll off. 🔄 counts the agents that have answered but whose own background work still runs; they are still working underneath (see [the background badge](/docs/state-badges#the-background-badge)).

Counts are ordered by how much they want your attention, and the glyphs are read back off the windows, so they can never disagree with the tabs.

### Desktop notification

When an agent you are *not* looking at becomes blocked, roost pings you. See [Notifications](/docs/setup) for backends and how to plug in your own.

### Elapsed time

The `prefix a` switcher shows how long each agent has been in its current state, so a stuck agent stands out. It is computed only while the switcher is open — nothing extra runs on the status tick.

### The agent switcher

`prefix a` opens a popup that lists every pane on the server, grouped by session and window. Each agent's state is coloured: red is blocked, magenta is error, yellow is working, cyan is background, green is done. A background row reads `background (2)`, and the `working` filter keeps it, because it is still working.

- **It shows each pane's ID.** A pane row reads `p-k7q-2x9-z %12 api·claude`, the same order as `roost status`. Type part of an ID to find its pane.
- **It stays current.** The list reloads every two seconds while it is open, so a badge that changes shows up without reopening it.
- **It shows the screen.** The right-hand side is the screen of the row under the cursor, so you can read what a blocked agent is asking before you jump to it. In a narrow terminal the preview moves below the list.
- **Type to search**, as before. `Enter` jumps to the row; `Esc` closes the popup.

| Key | Does |
|-----|------|
| `Ctrl-f` | step the state filter: all → needs you (error, blocked or asking) → working → done |
| `Ctrl-o` | show agents only, hiding plain shells; again to show them |

The line above the list names the filter in force.

The cursor keeps its *position* across a reload, not its row. If a pane opens or closes above it, the cursor is on a neighbouring row afterwards — the preview always shows where `Enter` will land.

Set `NO_COLOR` to turn the colours off. The reload, the preview and the two keys need a reasonably recent fzf — they are tested on 0.44 and 0.74. With an fzf too old for them the switcher is a plain list, and `roost doctor` says so.

### The omnibar

`prefix o` opens a popup of actions in two steps: pick an action, then pick each thing it needs from a list. `Esc` at any step closes the popup and runs nothing. It replaces tmux's own `prefix o` (next pane); roost moves between panes with `h j k l`.

| Action | Asks for | Does |
|---|---|---|
| `spawn` | a preset, then where: `window` (the default, so `Enter` takes it), `split` beside you, or `worktree` | starts the preset's agent, and **moves you to it** |
| `open` | a file | opens it in [preen](https://github.com/beatzball/preen) beside you (or in a window, if your pane is narrow) |
| `move` | how (`join` here, `break` out, into a `window`, into a `session`), a pane, then the window or session | moves the pane |
| `send` | a brief file, then another agent (never a pane at a shell prompt) | sends `Read <the brief> and follow it.` |
| `close-done` | the ✅ done panes, all selected | closes each the harness's own way |

- **The files are the ones an agent just named.** The `file` list is every file in the pane's last reply, then on its screen, that exists — the last one named first. A path the agent's screen broke across two lines is found too. `Ctrl-p` in that step picks another pane, then shows its files. When your pane names no file, the popup starts with that pane pick.
- **The previews.** A pane step shows the pane's screen; a file step shows the file's first lines.
- **The result.** The popup closes and the status line says what happened ("spawned p-k7q-2x9-z in window opus-builder", "closed 3, refused 1"), or the first line of the error.

Every action is also a plain command, `roost do`, so an agent or a script can run the same thing without the popup, and your own actions and presets go in a file — see [Driving a Fleet](/docs/driving-a-fleet#run-an-action-roost-do). The omnibar needs fzf; without it, `prefix o` says so.

## Go to a tab by typing a letter

On macOS, [neru](https://github.com/y3owk1n/neru) puts a letter on each thing in the front app you can click, and clicks the one you type. A terminal is one big text area to it, so it does not find roost's tabs. `roost targets` tells it where they are.

With neru set up, put this in `~/.config/neru/config.toml`, with your terminal's bundle ID (`com.mitchellh.ghostty` is Ghostty) and the hotkey you use for hints, then run `neru config reload`:

```toml
[[app_configs]]
bundle_id = "com.mitchellh.ghostty"
hotkeys = { "Cmd+Shift+Space" = "exec neru query hints --json | roost targets --neru | neru hints --targets - --action left_click" }
```

In that terminal, the hotkey now also letters the other tabs and the other panes of the window on screen. In a terminal window without roost it does what it did before.

- It needs the terminal to say how big a cell is and when it has focus. Ghostty does.
- It needs `python3` on your `PATH`. Without it you get neru's own letters.
- A press in a pane goes on to the program in it, if that program uses the mouse, like any click.
- With the tabs centred or on the right (`status-justify`), or with a command of your own in a full bar, roost cannot know where the tabs are. It leaves them out and says why.

`roost targets` alone prints the same places for any other tool, one per line, tab-separated, counted in cells from the top left of the terminal: column, row, columns, rows, `tab` or `pane`, the tmux id, and the name.
