---
title: Troubleshooting
description: Start with roost doctor, then the handful of things that actually go wrong.
sidebar:
  order: 7
---

## Start here

```sh
roost doctor
```

The report starts with the roost version you are running, so paste the whole report into any bug report — or at least its top. Then it checks your tmux version, truecolor support, `fzf`, the notifier, the Claude hooks, the opencode plugin link, and the GitHub Copilot CLI extension link — and prints the exact fix command for your checkout. For copilot it also checks the feature flag that extensions sit behind, and reminds you of a consent prompt it cannot check from disk (see below).

## Badges never appear

The view works without badges; badges need a hook or an adapter. **The one
command that fixes most of this is `roost install`** — it wires every installed
harness to your checkout, is safe to re-run, and `roost doctor` ends every
warning it can resolve with `, or run: roost install`. A warning without that
tail is one no installer may fix: something that is not roost's sitting at an
adapter path, a hook pointing at a different checkout, or a prompt only you can
answer. What it does **not** do is fetch new roost code — if the adapter you
need shipped in a later release, upgrade first by re-running the install
command ([Getting started](/docs/getting-started)). Run that from a directory
that is not itself a roost clone, and check that the path in its first two
lines is the checkout your agents are wired to. If `roost install` has been run
and a pane still does not badge, check, in order:

1. `roost hooks` output is merged into `~/.claude/settings.json` under `"hooks"`. See [State Badges](/docs/state-badges).
2. You are running the agent **inside** a roost pane. `scripts/roost-agent-state` is a deliberate no-op outside one.
3. For opencode, pi or GitHub Copilot CLI, the adapter is linked — run `roost doctor`, which prints the exact `ln -s` for your checkout. See [State Badges](/docs/state-badges). opencode 1.x and opencode 2 each have their own adapter, and `roost doctor` checks the one that matches the `opencode` on your `PATH`. On opencode 2, roost's own wiring does not apply, so a badge needs that link, and it follows the chat on screen: a chat in a hidden tab shows nothing. The opencode section of [State Badges](/docs/state-badges) has the detail.
4. For codex, `~/.codex/hooks.json` is written **and** you have answered *"Trust all and continue"* at codex's own `Hooks need review` prompt. That answer is one of the two steps `roost install` cannot do for you.
5. For any other agent, it must call `roost state <state>` itself.

## agy has no badge

Check [agy title settings](/docs/state-badges#antigravity-cli) and run `roost doctor` inside the affected pane.

## claude inside roost does not use roost's wiring

`roost doctor`, run in the pane, names the state:

- **`! claude in this pane resolves to …, not roost's shim`.** Something put
  another `claude` first: a `default-command` in your own `roost.conf`, or your
  shell's startup files. The pane still badges if you ran `roost install`.
- **Doctor cannot see a shell alias.** If `type claude` in the pane says
  `claude` is an alias, the alias skips roost's shim, even when doctor says the
  shim is first.
- **`· ROOST_NO_SHIM is set here`**, **`· wiring is off for this roost server`**
  or **`· wiring is removed`.** You, or a script, turned it off. `roost wiring
  on` turns it back on; for `ROOST_NO_SHIM`, unset it.
- **`! the claude shim cannot read the server switch here`.** This pane has
  neither `ROOST_TMUX` nor `tmux` on its PATH, so `roost wiring off` cannot
  reach a claude started in it. Restart the roost server, or put `tmux` on
  PATH.
- **`! the global Claude hooks name a different checkout`.** Every Claude hook
  runs twice. Run `roost install` from the checkout this server runs, or turn
  roost's wiring off.

To run claude once with only your own settings: `ROOST_NO_SHIM=1 claude`.

## A copilot pane never badges, and copilot says nothing

Two gates stand in front of the copilot extension, and **neither one tells you when it is not met** — the turn runs normally and the pane just stays blank. `roost doctor` checks the first; the second it can only remind you about.

1. **Extensions are off by default.** `roost install` turns the flag on for you. By hand: launch your panes as `copilot --experimental`, or put `{"enabledFeatureFlags": {"EXTENSIONS": true}}` in `~/.copilot/settings.json`. Without one of them copilot never reads the adapter.
2. **Copilot asks once per directory** to approve the extension — *"wants to: handle permission requests"*. Answer **Yes**. Denying it stops the extension loading, and choosing "Yes" persists nothing, so a new worktree asks again. There is no global pre-approval, and this is the one copilot gate no installer can pass for you.

Take the blank badge seriously rather than living with it. `roost send` refuses a 🛑 blocked target so one agent cannot paste into another's permission dialog — and an unbadged pane is not blocked, so that refusal never fires. A copilot pane whose extension never loaded, sitting at a permission prompt, will take a `roost send` straight into that dialog.

## A finished agent shows red

Your `Notification` hook is missing the `permission_prompt` matcher. Unmatched, it also fires for `idle_prompt` and `auth_success`, so a finished agent goes blocked. Re-run `roost hooks` and compare.

## A window stays red after you approve a permission

A `PostToolUse` or `PostToolUseFailure` hook is missing. No hook fires when you answer a permission dialog, so those two are the first observable events after approval — they are what clears 🛑. You need **both**: `PostToolUse` fires only when the tool *succeeds*, so with it alone a command that exits non-zero after you approved it leaves the window red for the rest of the turn. `roost doctor` tells you when either is missing; `roost install` adds the missing entry and leaves the rest alone.

## A Claude pane stays working after an API error

Your `StopFailure` hook is missing. When a turn ends on a rate limit, an overload or another API error, Claude fires `StopFailure` instead of `Stop`, and without that hook nothing moves the badge off ⏳ working. Run `roost install` again — it adds that one hook and leaves the rest alone. `roost doctor` tells you when it is missing.

If the hook is there and the pane still reads working, look at the pane: Claude may still be retrying. It retries a rate limit for a few minutes before it gives up, and the badge turns 💥 when it does.

## `roost send` fails

The exit code tells you which failure it is:

- **exit 3** — the target's badge says 🛑 blocked, so `send` refused rather than pasting into a permission dialog or an MCP server's form. Answer the dialog and retry the same target. If the pane has no dialog on it, see [A pane refuses every send but has no dialog](#a-pane-refuses-every-send-but-has-no-dialog) below.
- **exit 2** — the target does not exist or its pane is dead. Re-resolve the target. A target that matches nothing, such as a typo or a message that took the target's place because a variable was empty, says `roost send: no such target '<TGT>'`, and nothing was typed anywhere.
- **exit 1** with a `roost send:` message — delivery to a valid target failed. Retry the same target or look at the pane; do not re-resolve. Two of these name their own cause: *could not confirm the message reached* (see [Only the end of my message arrived](#only-the-end-of-my-message-arrived) below) and *message too long for tmux*, which needs a file and a path instead.
- **exit 1** with a `usage:` message — a missing argument. That is a caller bug.

## Only the end of my message arrived

You sent an agent a long briefing and it answered as if it had been given only
the last part of it, with `roost send` reporting success.

Typed at speed, an agent's input box can keep only the last chunk of a large
message and discard the front. Measured against Claude Code 2.1.263: a
3502-byte message arrived as its last 436 bytes.

Current roost sends a **bracketed paste** instead of typing, which the agent
treats as one block, and the whole message arrives. If you are seeing this, the
machine is on an older roost — run `roost doctor`.

The workaround for an older machine is the one people arrived at anyway: write
the briefing to a file and send the path.

## My message shows as `[Pasted text #1]` instead of the text

Nothing is wrong. That is how the agent renders a pasted block. The full message
is submitted; only the on-screen rendering is a placeholder.

## A pane refuses every send but has no dialog

`roost send` exits 3 and says a permission dialog is open, but the pane is sitting at an empty prompt.

The badge is stale. A turn that ends **at** a permission dialog — you answered `No`, or pressed Esc — fires no `PostToolUse`, so nothing that clears 🛑 after **Yes** runs.

Usually roost now clears it for you:

- **codex** fires an `Interrupt` event on No and Esc, and roost's hook badges the pane 💤 idle. It only works once codex trusts that hook: if you trusted roost's hooks before it was added, answer "Trust all and continue" at codex's "Hooks need review" once more.
- **Claude Code** fires no event at all, but it writes the decline into its own transcript. `roost send`, `read` and `wait-done` read that transcript and clear the badge when the decline is the newest thing in it. This needs the hooks from a current `roost install` (the Notification hook carries `--notification-hook`), and python3 or jq.

If the badge is still red, one of those did not hold — or it is a harness roost cannot check.

Check it rather than assuming, and read the badge and the screen in the *same* moment — a badge you read seconds before a screen tells you nothing:

```sh
roost status | grep '%12'    # the badge
roost screen %12 20          # what is actually on the pane
```

If there is no dialog on the screen, any of these clears it:

- type anything into the pane yourself — the next `UserPromptSubmit` re-stamps it
- `roost send --force %12 "…"` — safe *once you have looked* and seen no dialog
- `roost state working` from inside that pane

`roost wait-done` will not rescue you from a badge it cannot prove stale: it counts `blocked` as busy, so it waits out its timeout. `roost doctor` names every pane that has read blocked for ten minutes with no dialog on screen, as "may be stuck", and changes nothing. What is still not covered is recorded in `docs/known-gaps.md` in the repo.

## `roost wait-done` exits non-zero

Exit 1 means **error or timeout**, distinguished by the message. An errored pane prints `roost: '<target>' is in error state, not done` and exits 1. Exit 2 means the agent **died** — its pane closed or its process exited mid-turn — or the target was already gone. `wait-done` deliberately does not count "stopped being busy" as success. The full table, and the kinds of death it cannot see, are in [Driving a fleet](/docs/driving-a-fleet).

## `prefix a` does nothing

The agent switcher needs `fzf`. Without it, the binding degrades to a hint. Install `fzf` and it works.

If it opens as a plain list — no preview, no reload — your `fzf` is older than the live switcher needs. `roost doctor` names this; upgrading `fzf` fixes it.

## `prefix t` shows a clock, or no threads

A clock means that the server still has tmux's own key. Press `prefix r` to reload roost's config.

With no threads yet, the status line says so: no agent sent another one a prompt with `roost send`. The popup also needs `fzf` and Python 3, and names the one that is missing.

## The tab separators look wrong

You need a powerline or Nerd Font. Or run `roost settings` and pick the plain-separator style — it applies live, no restart.

## doctor warns about the error glyph

There are two different warnings here, and each says only what it found in your config.

**"has no `@roost-glyph-error` line"** — you picked `ascii` or `nerd` glyphs before the `error` state existed, so your config has four glyph lines and the error badge falls back to the built-in 💥: an emoji in a bar you chose not to have emoji in. Fix: re-pick your glyph set in `roost settings`, which writes all five.

**"sets `@roost-glyph-error` to ... where the set's own error glyph is ..."** — your config has an error glyph that is not the one your set uses. If you chose it yourself, there is nothing to fix. If you did not, re-pick your glyph set in `roost settings`.

Neither ever fails doctor.

`roost init` fills the missing glyph in for you when it migrates an old `~/.config/amux/amux.conf` — but only when your other four glyphs exactly match one of the named sets, so a hand-picked set is never overwritten with something you did not choose.

## `roost ssh` says `roost: command not found`

The error comes from the remote machine. `roost ssh HOST` runs your login shell there — `"$SHELL" -lc 'roost ...'` — so a `PATH` set in `~/.profile`, `~/.bash_profile` or `~/.zprofile` is honoured. One set only in `~/.bashrc` or `~/.zshrc` behind an interactive guard (`[ -z "$PS1" ] && return`, or an `[[ $- == *i* ]]` test) is not: a login shell run with `-c` is not interactive. roost is installed, but in a directory the login shell does not search.

Find it, then put it where every shell looks:

```sh
ssh HOST 'bash -ic "command -v roost"' 2>/dev/null      # an interactive shell, so even a guarded PATH shows
ssh HOST 'sudo ln -s /that/path/roost /usr/local/bin/roost'
```

Or move the `PATH` line above the guard, or into `~/.profile`.

A roost older than the one that runs a login shell handed the remote `ssh -t HOST roost`, a plain non-login shell that reads no profile at all. If the remote roost is current and the local one is not, update the local one first.

## `roost ssh` says `tmux: command not found`

Same cause as the entry above, one step further in: roost was found, and it cannot find tmux. Link tmux into `/usr/local/bin` the same way — and the agent binaries too, if `command -v claude` (or whichever harness) is empty from a remote login shell. One check finds all of them at once:

```sh
ssh HOST '"$SHELL" -lc "command -v roost tmux claude opencode codex"'
```

Every name that prints nothing is one the remote roost will not find either.

## Badges show as `_` over ssh

The remote tmux is running without a UTF-8 locale, so it replaces every glyph it cannot encode with `_`. Check with `ssh HOST '"$SHELL" -lc locale'`. `LANG=` empty, `C` or `POSIX` is the problem.

Set it system-wide, where a login shell receives it:

| Remote | Command |
|---|---|
| Arch, Fedora, any systemd distribution | `sudo localectl set-locale LANG=C.UTF-8` |
| Debian, Ubuntu | `sudo update-locale LANG=C.UTF-8` |
| anything else | `echo 'LANG=C.UTF-8' \| sudo tee -a /etc/environment` |

Then `roost kill` on the remote (it asks first; type `y`) and connect again: tmux reads the locale when its server starts, not when a client attaches.

Sending your own locale instead (`SendEnv LANG LC_*` in `~/.ssh/config`) only works when the remote has that exact locale generated; `C.UTF-8` is built into glibc and needs nothing.

## Notifications never fire

Only `blocked` and `error` notify. `done` fires every turn and would be noise, so it is deliberately silent.

If neither fires, set `@roost-notify-backend` explicitly (`tmux` always uses the in-tmux message) or plug in your own `@roost-notify-cmd`. See [Notifications](/docs/notifications).

## Still stuck

```sh
roost validate
```

`roost doctor` reads your configuration. `roost validate` **drives** it, and writes the report for you — the environment and every version, `roost doctor` verbatim, both offline test suites with their exit codes, and a real end-to-end drive of every agent harness you have installed: it starts each one in a throwaway roost server, asks it a question, samples the badge over time, checks that `roost read` returns the reply where `roost screen` returns the screen, and drives a permission dialog where the harness has one. It ends by printing one file to send us. Nothing in it needs filling in.

**Each harness runs the way you normally run it** — your own configuration, your provider, your account. That is the point: a small local model barely calls tools, and tool calls are what drive `PostToolUse`, permission dialogs and the ⏳→🛑→⏳ transitions the badges are almost entirely about. So the run **costs you a little money** — roughly three one-line prompts per harness — and it says so before it starts.

**No accounts at all?** `roost validate --opencode-cloud` drives opencode against one of opencode's own free cloud models. Those need **no account and no key** — `opencode auth list` can report zero credentials and they still work — and they are a real remote provider, so unlike a local model they have real network latency and call tools readily. For opencode this is the better fallback: measured, a free cloud model reached a permission dialog in 3–4 seconds where a local 3B model took 55 and often would not call a tool at all. It affects opencode only, and costs nothing.

`roost validate --local` drives a local [ollama](https://ollama.com) instead and spends nothing. It is the fallback for a machine with no accounts wired, and it tests our rig rather than your setup; the report records which mode each harness actually used, because a report that does not say that is nearly worthless to us.

It takes a while, so start it and walk away. Every wait is bounded, so it cannot sit there forever, and it writes the report even when something fails. A wait that runs out is reported as a **timeout**, not as a failure — against a real account a turn with tool calls can take minutes.

It asks **one** question first. If a roost adapter symlink is missing — the install step `roost doctor` already prints — it lists what it would create and asks once, for all of them together. Say yes and it links them and tests those harnesses; say nothing and after 60 seconds it takes that as no and skips them, exactly as before. It creates **symlinks and nothing else**: no hooks file, no codex trust, no settings change, no provider configuration. The report lists every link it made with a one-line `rm` to undo it. `--install` and `--no-install` answer it up front for an unattended run, which otherwise defaults to no.

What it will not do:

- **Touch your tmux.** It runs its own server on its own socket in a temp directory and tears it down at the end, including when it fails.
- **Replace a file you put there.** If something that is not this checkout's adapter already sits where a symlink would go — your own extension, or a link to a checkout you deleted — it leaves it alone, names it in the report, and skips that harness.
- **Change your configuration beyond those symlinks.** It reads what each harness already has and writes none of it. A missing **provider** is never something it arranges: that is your account, and the harness is skipped with that as the reason.
- **Log in to anything.** It uses the credential already on your machine and never asks for one. The free cloud tier needs none in the first place.
- **Send your home directory to us.** Absolute paths, your username and your hostname are substituted before anything is written, and the report says so. Pass `--keep-home-paths` if you would rather send it raw.

Claude Code is the one harness it will not drive: there is no way to isolate its configuration without taking the credential with it.

One thing worth knowing before you read your own report: **the real-provider path has never run on our machines**, because none of them has an account wired for these harnesses. Everything we tested took the `--local` path. If a result looks odd, treat it as a genuine finding and tell us rather than assuming it is your setup.

`roost validate --quick` skips the slowest part (this repo's own ollama-based smoke suites) and still produces a full report.

Then open an issue at [github.com/beatzball/roost](https://github.com/beatzball/roost/issues) and attach it. Maintainer-facing notes on shipped risks live in `docs/known-gaps.md` in the repo.
