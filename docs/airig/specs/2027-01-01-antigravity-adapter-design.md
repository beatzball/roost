# Antigravity CLI (`agy`) adapter

Status: agreed. Issue: #50. Measured on `agy` 1.6.7, darwin-arm64, 2027-01-01,
with real turns. Anything not measured is marked so.

## Decision: the title script, not the hooks

`agy` offers two surfaces. Roost uses one of them.

| | `hooks.json` | `title` script |
|---|---|---|
| runs in the pane's process | only without a shared server | always |
| permission dialog | no event | `tool_confirmation_pending: true` |
| Esc, and "No" in a dialog | **no event at all** | `agent_state: idle` |
| end of a turn | `Stop` | `agent_state: idle` |
| how to install | edits a user or project file | `--settings`, for one run |

With `agy server run` in pane A and `agy --server` in pane B, every hook ran
with pane A's `TMUX_PANE`. The title script ran in pane B. That is the
contract's "it must run in the pane's process" rule, and it settles the choice.

The `statusLine` slot gets the same JSON. Roost takes `title` because a person
is more likely to have a status line, and its output is on screen.

`agy` runs the script when its state changes, at most once every 300 ms,
with a 5 s limit, and stops after 30 failures in a row (documented, not
measured). So the script must be quick, must exit 0, and may miss a state that
lasts less than 300 ms.

## Wiring

- `shims/agy` works as `shims/claude` does: same lookup of the real binary,
  same ways out, then `exec agy --settings <file> "$@"`.
- `roost wiring apply` writes that file, holding only `title`.
- With two `--settings` flags only the last file applies, even when they set
  different keys (measured). Roost's goes first, so a person's own wins and
  that run has no badge. `agy --settings FILE models` works (measured).
- Nothing in `~/.gemini` is written.
- A person's own `title` command in
  `~/.gemini/antigravity-cli/settings.json` still runs: roost's script passes
  the same JSON to it and prints its output, unless `enabled` is false. With
  none, it prints nothing. What `agy` shows for empty output is not measured.

## State

Read from the payload, first match wins:

| payload | roost |
|---|---|
| `tool_confirmation_pending` | `blocked` |
| `agent_state: tool_use`, and the transcript's last entry calls `ask_question` with no result | `blocked` (an open question dialog) |
| `agent_state: working`, `tool_use`, `reviewing` | `working` |
| `idle`, with `task_count` above 0 or a subagent `running` or `waiting` | `working`, held by background work |
| `idle` after a turn this process saw | see below |
| `authenticating`, `initializing`, or `idle` before any turn | nothing |
| `error` | `error` (not measured) |

`tool_use` appeared only while a dialog was open: a 4 s command stayed
`working`. A subagent's permission dialog sets `tool_confirmation_pending` on
the parent, also while the parent is `idle`.

The end of a turn is read from the transcript (`transcript_path`), using the
entries after the last `USER_INPUT`:

| last model entry | roost |
|---|---|
| `PLANNER_RESPONSE`, `DONE`, with `content` and no `tool_calls` | reply, then `done` or `asking` |
| `CANCELED` (Esc) | `idle`, and the old reply is cleared |
| a tool entry with `ERROR` and "user denied permission" | `idle`, as above |
| `ERROR`, or an `ERROR_MESSAGE` after the last model entry | `error` |
| none, or no transcript | `error` (an inference from one failed start) |

The reply is published before the state. It is the last `PLANNER_RESPONSE`
text. `thinking`, `USER_INPUT` and `SYSTEM_MESSAGE` are never published. A
subagent has its own conversation and its own transcript, so it does not reach
the parent's.

A turn with a subagent or a background command stops once early, with text
such as "Started the subagent and waiting", and starts again when the work
ends. The background row above keeps that from reading as `done`.

## Identity and restore

`conversation_id` and `transcript_path` are in the payload. Harness name:
`agy`. `agy --conversation ID` resumes (measured). `/exit` leaves (measured).

## Not in this work

- `roost answer` for agy dialogs. Until then it refuses them.
- `agy agentview`, `--hub`, `--remote-agent`, `-p`.

## Provider errors, measured

The network was cut in the middle of a turn, through a local proxy. `agy`
stayed `working` through its retries (about 80 s), then went `idle`. The
transcript held a `PLANNER_RESPONSE` with `ERROR`, then one `SYSTEM`
`ERROR_MESSAGE` for each failed attempt. Roost showed `error`.

An `ERROR_MESSAGE` newer than the last model entry also means `error`. Without
that rule, a wake-up after background work that never connects would publish
the answer from before it as `done`. That case is built from the recording,
not seen live. The payload's own `agent_state: error` is still not measured.

## Recordings

`tests/fixtures/agy/` holds the runs, with IDs, paths and the account replaced
and thinking removed. `NAME.events.jsonl` has the title payloads (`status`)
and the hook payloads in order, with seconds since the start.
`NAME.transcript.jsonl` is that conversation's log as it was at the end, not
as it grew. Two recordings also have a `.child` transcript.
