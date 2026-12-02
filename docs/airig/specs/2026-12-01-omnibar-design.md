# Omnibar: `prefix o` and `roost do` (#328)

Status: design, not built. The owner's decisions in #328 are final and are not
re-opened here: `prefix o`, an fzf popup in two steps, no model, an actions
file with `{pane}`, `{cwd}`, `{file}`, actions from extensions, and the
first-release list. The two decisions below are decided too.

## Decisions (decided by the owner, 2026-12-01)

1. **A per-repository actions file: not in the first release.** Only
   roost's file, the user's own file and extensions. A repository file is
   code from whoever wrote the repository: a cloned repository could put a
   line named like a real action on the list, and one Enter runs it. (The
   option not taken: read `<repository root>/.roost/actions` only after
   `roost do --trust` records its hash.)

2. **Focus after a spawn from the popup: jump to the new pane.** Only from
   the popup. `roost do spawn` on the command line still stays where it is,
   the rule `roost spawn` and `roost view` keep: roost never takes focus
   unless the person asked from a key. How: §3.2.

---

## 1. Size and oracle

**Size: Build.** A new verb other programs call, a new file format, and a new
input that extensions write.

**Oracle: Automated, plus one human-eye pass at the end.**

- `tests/test-do.sh`, on a throwaway `-S` server from `tests/lib.sh`, drives
  every action headless with `roost do …` and asserts the result in tmux
  (§7).
- The popup script is tested headless too: a fake fzf on `PATH` answers each
  step with `fzf --filter QUERY | head -1`, so the whole two-step flow runs
  with no terminal.
- One instrumented test opens the real popup on a nested client (the M1 rig)
  and asserts the popup found the calling pane.
- **Human-eye, once, at the end:** press `prefix o` in a real roost, run each
  built-in once, and look at the layout and the previews.

## 2. Measurements

All on throwaway servers (`-S` sockets under `/tmp`), with `HOME`, the four
`XDG_*` homes, `CODEX_HOME` and `COPILOT_HOME` redirected and the `ROOST_*`,
`TMUX`, `TMUX_PANE` variables unset first. `env` in a pane showed the temp
`HOME`, the temp `TMUX` socket, and no `ROOST_*`. A popup needs an attached
client, so a second throwaway server runs `tmux -S <inner> attach` in its
pane, and keys go to that outer pane. tmux 3.6, fzf 0.74.4.

**M1. What `display-popup` hands its command.** Bound `o` to a popup that
writes its environment, `pwd`, a `#{…}` in its command string, and
`tmux display-message -p '#{pane_id} #{pane_current_path}'`.

| | result |
|---|---|
| `TMUX` | set, ending in the client's session id (`…,0` and `…,1` for two sessions) |
| `TMUX_PANE` | **not set** |
| working directory | the **session's** start directory, not the calling pane's |
| `#{pane_id}` in the command | **not expanded** (printed literally) |
| `-e VAR=#{pane_id}` | **not expanded** |
| `-d '#{pane_current_path}'` | expanded: the popup started in the calling pane's directory |
| `display-message -p` with no `-t`, inside the popup | the calling pane: `%1` when `%1` was active, with `%0` in the same window |

**M2. Two clients.** Two clients on two sessions, popup opened from each:
`display-message -p` named each client's own pane and own `client_name`
(`work %1`, `two %2`).

So the popup finds its caller **from inside**, first thing:
`tmux display-message -p '#{pane_id}'`, then that pane's
`#{pane_current_path}`. It does not rely on `-d` or `-e`: `-e` does not
expand, and CI's tmux 3.4 was not measured.

**M3. How paths look on screen.** A real Claude Code (2.1.334) TUI and a real
codex (0.171.0) TUI, each pointed at a local fake API that answers every turn
with one fixed markdown reply, at 100 and 60 columns. No account was used,
and the user's Claude and codex config files hashed the same before and
after. The reply named seven files that exist and two that do not, in the
shapes agents use: backticked, bare, `path:12`, `path:42:7`, a name with a
space, `./x`, `~/x`, a markdown link, an absolute path, and one 95-character
path.

| shape | Claude screen | codex screen |
|---|---|---|
| `` `docs/spec one.md` `` | `docs/spec one.md`: backticks gone, so the space looks like two words | same |
| `**Absolute:** /abs/notes.md` | bold markers gone, path whole | same |
| `src/main.py:42:7`, `x.md:12` | kept as written | same |
| `[the brief](briefs/brief.md)` | only "the brief" shows. `capture-pane -e` carries the target in an OSC 8 link | only "the brief" shows. No link in `-e` |
| 95-char path at 60 cols | **split mid-word** onto a new line with a 2-space indent (`…/ddddddd` / `ddd/…`) | split after a `/` or `-`, same indent |
| 95-char path at 100 cols | moved whole to its own line (Claude) | split after `-` (codex) |

`capture-pane -J` did not join the split lines: both TUIs write real line
breaks, not soft wraps. Only blank-line padding changed.

**M4. The reply record.** Not measured on the rig (its panes had no roost
hooks). From the code: `scripts/roost-agent-state` records
`last_assistant_message`, which is the model's markdown as sent. So
`roost read --json` keeps the backticks, the link targets, and spaces inside
backticks. The builder confirms this in the first test (§7). If it does not
hold, the record is still read first, a name with a space is not found, and
the builder says so in the PR.

**What follows.** The reply record is the good source: it is whole. The
screen is the second source: it loses link targets and spaces, and it splits
long paths. A path split across lines is found by also trying each line's
last word joined with the next line's first word (§5.3).

## 3. The command: `roost do`

`roost do ACTION [INPUT…]`. Short, and it reads as what it does: "roost, do
spawn opus-builder". `run` was rejected: it reads as "run this command line",
and an action is not a command line. `action` was rejected as long for a
verb typed often. `do` is free in `bin/roost`; no extension can claim a core
name, so none can claim it later.

```
roost do                              list the actions (same as --list)
roost do --list [--json]              NAME, SOURCE (roost|user|EXT), INPUTS
roost do --inputs ACTION [PICK…]      the NEXT input kind ACTION needs after PICK…; nothing when complete
roost do --choices KIND [--pane TGT]  the candidates for one input, best first, one per line
roost do [--focus CLIENT] ACTION [INPUT…]   run it (--focus: §3.2)
```

Every input is positional. A missing input, or one that fails its check (not
a live pane, not an existing regular file, not a listed name), exits 2 with a
line naming what was expected. `--inputs` takes the picks made so far because
one input can depend on another: `move window` needs a window next, `move
join` needs nothing more. The popup is only glue: it runs `--inputs ACTION
PICKS…`, feeds `--choices` for that kind into fzf, appends the pick, and
loops until `--inputs` prints nothing. An optional input (`spawn`'s
placement) is still asked in the popup, with its default listed first, so
Enter takes it. A `--multi` input (`done`) appends each selected row as its
own argument.

Each choice row is `VALUE<TAB>LABEL`: fzf shows LABEL and the popup appends
VALUE.

| kind | VALUE, best first |
|---|---|
| `preset` | each `preset` NAME from the files (§4), in file order |
| `placement` | `window`, `split`, `worktree` |
| `how` | `join`, `break`, `window`, `session` |
| `pane` | every pane's `%N`, the caller first, then agents, then the rest. LABEL as in `prefix a` |
| `window` | every window's `@N`, the caller's session first |
| `session` | every session name, the caller's last |
| `done` | each ✅ done pane's `%N`, the caller left out |
| `file`, `brief` | absolute paths (§5.3) |

**The caller.** Every action runs "from" a pane: `$TMUX_PANE`, the same rule
`roost split` and `roost view` use. From a shell outside roost, an action that
needs a caller exits 1 "not inside a roost session". The popup sets
`TMUX_PANE` to the caller it found (M1) and `cd`s to that pane's directory
before it runs anything, so `roost do` from the popup and from that pane do
the same thing. CWD below is that directory. CALLER-ID is the caller's
stable ID (`roost whoami`), or its `%N` when it has none.

### 3.1 The built-ins

Glue only. Each maps onto an existing verb or one tmux command, run as an
argument list, never through a shell string.

| action | inputs | what it runs |
|---|---|---|
| `spawn` | `preset`, `placement` (optional, default `window`) | `window`: `roost spawn NAME "CMD"`. `split`: `roost split -h -n NAME "CMD"` beside the caller. `worktree`: `roost spawn --worktree --cwd CWD NAME "CMD"`. NAME is the preset's name; a second spawn of one preset gets a second window of the same name, as `roost spawn` does today. CMD is handed as ONE argument, so tmux runs it through the shell and the preset's own quoting works |
| `open` | `file` | `roost view -n preen preen FILE`. No preen on `PATH`: exit 1, "install preen". |
| `move` | `how`, `pane`, then `window` or `session` for those two | `join`: `tmux join-pane -d -h -s PANE -t CALLER`. `break`: `tmux break-pane -d -s PANE`. `window`: `tmux join-pane -d -s PANE -t WINDOW`. `session`: `tmux break-pane -d -s PANE -t =SESSION:`. Then `roost save --auto --trigger do-move`: a join that leaves panes behind fires no hook roost saves on (see the hook comment above `after-split-window` in `tmux/roost.conf`) |
| `send` | `brief`, `pane` | `roost send --from CALLER-ID PANE "Read ABS-PATH and follow it."` Exit codes pass through (3: blocked, 4: no turn began). No `--when-idle`: it would hold the popup for minutes |
| `close-done` | `done` (one or more panes), or `--all` | `roost close PANE` for each, never `--force`. `close` still refuses a pane that shares a window; that refusal is printed per pane and the rest go on. Exit 0 when all closed, 1 when any was refused. `--all` means every ✅ done pane but the caller; it is for the command line, and the popup does not offer it. With neither: exit 2. |

`join` refuses the caller itself and a pane already in the caller's window.
tmux's own refusals (break the only pane of a window) are printed as tmux
says them.

### 3.2 Focus after a spawn (Decision 2)

`--focus CLIENT` is for the popup, which always passes the client that
pressed the key (§5.2 step 1). It acts on one action only: a `spawn` that
succeeded. `roost do` reads the new pane's `%N` from the spawn verb's own
output (`--json` where the verb has it), then runs ONE tmux command,
`tmux switch-client -c CLIENT -t %N`. That target selects the session, the
window and the pane at once, so it works for all three placements: `window`
and `worktree` land in the new window, `split` stays in the caller's window
and moves to the new pane.

- Without `--focus` (the command line, a script, an extension), focus never
  moves. That is the `roost spawn` rule, unchanged.
- The first stdout line is the same with or without `--focus` ("spawned p-…
  in window NAME"), and the popup shows it, so the person sees where they
  landed.
- The switch is after the spawn, never instead of it. If the switch fails
  (the client detached, the pane already gone), the spawn still counts:
  exit 0, and the tmux error is the second stdout line.
- A user action that spawns through its own command line does not jump:
  `roost do` cannot know it made a pane. Only the built-in `spawn` and the
  presets it runs do.

## 4. The actions file

### 4.1 Where

Read in this order. A later line with the same NAME replaces an earlier one.

1. `$ROOST_HOME/config/actions`: shipped with roost (§4.4).
2. Each installed extension's `roost-actions`, at its clone's root (§4.5).
3. `${XDG_CONFIG_HOME:-~/.config}/roost/actions`: the user's own.

No per-repository file: Decision 1. A built-in name (`spawn`, `open`, `move`,
`send`, `close-done`) can never be taken: such a line is skipped with a
warning.

### 4.2 Format

Plain text, one entry per line, no new dependency. Parsed by `awk`/bash.

```
# a comment; blank lines are ignored
preset opus-builder     claude --model claude-opus-5-5 --effort high
action diff-here        roost view -n diff git -C {cwd} diff
action review-file      roost send {pane} "Review {file}, then say done."
preset codex -
```

- `KIND NAME COMMAND…`, split on the first two runs of spaces or tabs.
  COMMAND is the rest of the line, as written.
- KIND is `preset` (a harness command for `spawn`) or `action` (a user action).
  An unknown KIND is skipped with a warning, so a later roost can add kinds.
- NAME is `[a-z0-9][a-z0-9-]*`, at most 32 characters. A bad NAME is skipped
  with a warning naming the file and the line number.
- A COMMAND of exactly `-` removes the earlier entry of that KIND and NAME
  (a shipped preset, or an action from an earlier file). It cannot remove an
  extension's action: remove the extension.
- `preset` lines are the list `spawn` offers. They are not actions and are
  not run by `roost do NAME`.
- No line continuation. A long command belongs in a script the line calls.

### 4.3 Placeholders and quoting

- `{pane}`: a pane the person picks (the caller is listed first). Filled with
  its `%N`.
- `{file}`: a file the person picks (§5.3). Filled with its **absolute**
  path, so it never begins with `-` and cannot be read as a flag.
- `{cwd}`: the caller's directory. Never asked; absolute.

An action's inputs are its `{pane}` and `{file}`, in the order they first
appear in COMMAND. Each is asked once; a second `{pane}` gets the same pane.

**No value is ever pasted into shell text.** Before COMMAND runs, roost
rewrites each placeholder to a variable reference, and sets the variables:
`ROOST_DO_PANE`, `ROOST_DO_FILE`, `ROOST_DO_CWD`. Then it runs
`sh -c REWRITTEN` in `{cwd}`, with `TMUX_PANE` set to the caller. The rewrite
reads COMMAND's quoting from left to right:

| where the placeholder is | it becomes |
|---|---|
| outside quotes | `"$ROOST_DO_FILE"` |
| inside `"…"` | `$ROOST_DO_FILE` (already quoted) |
| inside `'…'` or `$'…'` | the line is **refused** at load, with a warning: it would not expand |

The scan knows four things and nothing else: `'` opens and closes a
single-quoted span; `"` opens and closes a double-quoted span; outside single
quotes a backslash makes the next character plain; `$'` opens a single-quoted
span. A line whose quotes are still open at its end is refused. Anything the
scan cannot place is refused, never guessed.

The shell only ever sees the variable's name. A file called `$(touch x).md`,
`a;b.md` or `'q'.md`, or a pane named `x; rm y`, reaches the command as one
plain word. Pane and file values are also checked before the run: a live
pane, an existing regular file.

A user action runs inside the popup, and the popup closes when it ends. A
non-zero exit shows its first stderr line with `display-message`. An action
that should stay on screen uses `roost view` or `roost split` itself.

### 4.4 The shipped presets

`config/actions`, in the repository. Edit one by copying its line into your
own file and changing it; remove one with `preset NAME -`.

```
preset opus-builder     claude --model claude-opus-5-5 --effort high
preset sonnet-reviewer  claude --model claude-sonnet-5-5 --effort xhigh
preset sol-reviewer     codex -m gpt-6.2-sol -c model_reasoning_effort='"high"' -c check_for_update_on_startup=false
preset fable-reviewer   claude --model claude-fable-5-2
preset claude           claude
preset codex            codex
preset opencode         opencode
```

### 4.5 Actions from an extension

An extension adds actions with a `roost-actions` file at its repository root,
in the same format, with two limits:

- **Only `action` lines.** A `preset` line is skipped: presets are the
  user's.
- **COMMAND's first word must be a command the extension claims**: one in
  the `commands` list of its `roost-ext.json`, as `ext.index` records it. The
  rest is split on spaces, with no quotes and no shell. Placeholders must be
  whole words. roost runs it as `"$ROOST_HOME/bin/roost" CMD WORD…`, so it goes
  through the normal dispatch and gets exactly the environment and the
  authority it gets when typed. An action adds no new route into the fleet.

It is listed, and typed, as `EXT:NAME` (`roost do note:add`), so it cannot
shadow a built-in, the user's actions, or another extension's. The NAME rule
(§4.2) applies to the part after the colon; EXT is the extension's `name`. No contract change: an extension
without the file is unchanged. `writing-an-extension.md` gets a short section.

## 5. The popup

### 5.1 The key

```
bind o display-popup -E -w 80% -h 70% '$ROOST_HOME/scripts/roost-omnibar'
```

Single quotes, for the reason the comment above `bind a` gives. This replaces
tmux's default `prefix o` (next pane); roost moves with `h/j/k/l`.

### 5.2 Two steps

`scripts/roost-omnibar`, like `scripts/roost-switch`:

1. Find the caller, its directory and its client in ONE call, before
   anything sets `TMUX_PANE`:
   `tmux display-message -p '#{pane_id} #{client_name} #{pane_current_path}'`
   (M1, M2). Export `TMUX_PANE`, `cd` there. Every message below goes to that
   client by name, `display-message -c CLIENT`, so it reaches the person who
   pressed the key whatever `TMUX_PANE` now says.
2. **Step 1:** fzf over `roost do --list`. Rows show NAME, then the source in
   dim text.
3. **Step 2:** for each line of `roost do --inputs ACTION`, fzf over
   `roost do --choices KIND --pane CALLER`. Esc at any step closes the popup
   and runs nothing.
4. Run `roost do --focus CLIENT ACTION PICKS…`. On a non-zero exit, show its
   first stderr line. On success, show its first stdout line
   ("spawned p-… in window opus-builder", "sent to p-…", "closed 3, refused
   1"). After a `spawn`, the client is already on the new pane (§3.2), so
   the message shows there.

Inputs with a preview (the `live` and `basic` tiers both have `--preview`):
`pane`, `done` show the pane's screen (`roost-switch --preview "" "" {1}`);
`file`,
`brief` show the file's first lines. `done` uses `--multi`; at the `live`
tier every row starts selected (`load:select-all`), at `basic` none does.

In the `file` step, `ctrl-p` switches to "another pane": pick a pane
(`--choices pane`), then pick from `--choices file --pane THAT-PANE` (#328
decision 4: "a second step can pick another pane").

### 5.3 The `file` and `brief` choices

`roost do --choices file --pane P`:

1. Take the text of P's last reply (`roost read --json P`; M4), then P's
   screen (`roost screen P 200`).
2. Cut words on spaces and on `` ` ' " ( ) [ ] < > , ; ``. From the reply,
   also take every backtick span and every `](target)` whole, which keeps a
   name with a space (M3, M4).
3. For the screen only, also try each line's last word joined to the next
   line's first word, with the indent removed. That rebuilds a path the TUI
   split (M3).
4. Strip trailing `.,:;)` and a `:LINE` or `:LINE:COL` suffix. Expand a
   leading `~/`. Resolve a relative path against P's
   `#{pane_current_path}`.
5. Keep only regular files that exist. Drop repeats by real path.
6. Order: the reply's mentions from last to first, then the screen's from
   bottom to top. The last thing the agent named comes first.

`--choices brief` lists the same, followed by `.claude/reports/*.md` of the
caller's checkout and of its main checkout (a worktree's briefs often live in
the main one), newest first by modification time, at most 20.

### 5.4 fzf tiers

The tier check moves from `scripts/roost-switch` into
`scripts/lib/roost-fzf.sh` (`fzf_has`, `fzf_tier`), comments and all, and
both scripts source it. The omnibar needs only `basic`.

- `none`: `display-message "roost: install fzf for the omnibar; every action
  is also roost do"`, and exit 0.
- `basic` or `live`: as above. Before the first step, `fzf_has --multi
  --preview x` decides whether to pass `--preview` (`fzf_has` asks fzf itself:
  `--filter` exits 2 for an option it does not know); without it, plain
  lists.

## 6. What the builder changes

- `bin/roost`: the `do` arm, and its lines in the header comment (the help).
- `scripts/roost-do` (the actions logic, the file loader, and the extension
  loader, which walks `roost_ext_data_dir` and checks first words against
  `ext.index`), `scripts/roost-omnibar` (the popup),
  `scripts/lib/roost-fzf.sh` (moved tier check).
- `config/actions`: the shipped presets.
- `tmux/roost.conf`: `bind o`, with a comment.
- `site/content/docs/`: the key in `using-roost.md`, `roost do` and the
  actions file in `driving-a-fleet.md`, `roost-actions` in
  `writing-an-extension.md`. `CHANGELOG.md`; the version bump in this PR.

## 7. Tests (`tests/test-do.sh`)

- **Record first:** `roost reply` a fixture reply in a test pane, then check
  `roost read --json` returns the backticks unchanged (confirms M4).
- **Files:** fixture panes `cat` the four M3 screens (saved under
  `tests/fixtures/omnibar/`, with the temp path replaced by a token the test
  fills in). Assert `--choices file` gives the seven real files in the
  stated order, the two missing ones absent, the 95-character path rebuilt
  at 60 columns for both harnesses, and `docs/spec one.md` found from the
  record but not from the screen.
- **Parsing:** override by NAME, `-` removal, bad NAME, unknown KIND,
  built-in name, `{file}` inside single quotes. Each gives the stated warning
  and the line is skipped.
- **Injection:** files named `$(touch pwned).md`, `a;b.md`, `-rf.md`,
  `'q'.md`, a pane named `x; touch pwned`. `action show printf '%s\n' {file}`
  prints exactly the absolute path; no `pwned` file appears.
- **Built-ins:** a test `config/actions` with a preset `sleep 60`.
  `spawn` × three placements (window name, split in the caller's window, the
  worktree path, `@roost-launch`). `open` with a stub `preen` on `PATH`.
  `move` × four (window and session of the pane after). `send` to a
  fixture agent pane badged done (the text that arrived). `close-done`
  closes two single-pane done windows and reports one refusal for a pane
  that shares a window.
- **Extensions:** a fixture extension with `roost-actions`: listed as
  `EXT:NAME`, a `preset` line skipped, a first word it does not claim
  skipped, the action dispatched through `roost EXTCMD`.
- **Popup glue:** a fake `fzf` that answers from `ROOST_TEST_FZF_QUERIES`
  with `fzf --filter`, and a fake with no fzf (tier `none`, the message).
- **Caller:** the nested-client rig of M1, as a new helper in
  `tests/lib.sh` (an outer `-S` server whose pane attaches to the test
  server). Bind `o` on the test server,
  make `%1` active beside `%0`, open the popup, and assert the omnibar's
  caller is `%1` (`tmux -L` naming rules from AGENTS.md §2 apply to the outer
  server if it is addressed by name).
- **Focus (Decision 2):** in the same rig, `roost do --focus CLIENT spawn P
  window` → the client's active pane is the new pane, in the new window;
  `… split` → the new pane, in the caller's window. Control: `roost do spawn
  P window` with no `--focus` → the client's active pane is still the
  caller. A `--focus` naming a client that is gone → exit 0, the spawn
  happened, and the tmux error is on stdout line 2. `--focus` with `open`
  or `move` → focus does not move.
- Run in the Ubuntu container before the PR (tmux 3.4).

## 8. Out of scope

Answer a dialog, read a pane's reply, worktree list and remove (#328's
"next"). A per-repository actions file (Decision 1). Typed natural language.
