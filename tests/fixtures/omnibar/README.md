# Omnibar fixtures (#328)

What two real agent TUIs put on screen for one reply that names files, for
`roost do --choices file` (`scripts/roost-do`, `file_rows`) and
`tests/test-do.sh`. The design's measurement M3
(`docs/airig/specs/2026-12-01-omnibar-design.md` §2) was not saved, so these
were captured again while building, the same way.

## How they were captured (2026-12-01)

- Claude Code 2.1.334 and codex-cli 0.171.0, each in a throwaway tmux 3.6
  server (`-S` socket under `/tmp`), at 100 and at 60 columns, 50 rows.
- Every home redirected to the run's temp directory (`HOME`,
  `CLAUDE_CONFIG_DIR`, `CODEX_HOME`, the `XDG_*` homes); `ROOST_*`, `TMUX` and
  `TMUX_PANE` unset first.
- No account and no network: each TUI talked to a local stand-in for its API
  on 127.0.0.1 (Messages for Claude, Responses for codex) that answered every
  turn with `reply.md`. codex ran with `--no-daemon` and
  `-c check_for_update_on_startup=false`.
- One prompt typed, then `tmux capture-pane -p` (no `-e`, no `-J`). A capture
  with `-J` differed only in trailing blanks: both TUIs write real line
  breaks, so a long path split on screen stays split.
- The user's Claude and codex config files hashed the same before and after,
  and codex's version was the same before and after.

## The files

| file | what it is |
|---|---|
| `reply.md` | the reply both TUIs were given, as markdown |
| `claude-100.txt`, `claude-60.txt` | Claude Code's screen at 100 and 60 columns |
| `codex-100.txt`, `codex-60.txt` | codex's screen at 100 and 60 columns |

The run's temp project directory is replaced by the token `@ROOT@`; the test
puts its own directory back in. The reply names seven files that exist under
that directory, and two that do not (`~/gone.md`, `missing/file.txt`):

| shape | as written | Claude screen | codex screen |
|---|---|---|---|
| backticks, a space | `` `docs/spec one.md` `` | backticks gone | same |
| bare, `:LINE` | `x.md:12` | as written | same |
| backticks, `:LINE:COL` | `` `src/main.py:42:7` `` | backticks gone | same |
| `./x` | `./notes/plan.md` | as written | same |
| markdown link | `[the brief](briefs/brief.md)` | only "the brief" | same |
| bold, absolute | `**Absolute:** @ROOT@/abs/notes.md` | bold gone | same |
| 95 characters | `deep/alpha-…/november-oscar.md` | 100 cols: moved whole to its own line; 60 cols: split mid-word (`echo-foxtrot-go` / `lf-hotel`) | 100 cols: split after a `/`; 60 cols: split after a `-` |

Every split line continues with a two-space indent.
