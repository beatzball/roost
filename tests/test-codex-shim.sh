#!/usr/bin/env bash
# shims/codex (#145): which codex launches get `--no-daemon`, and which run
# exactly as typed.
#
# A plain `codex` joins codex's shared background server, and every hook of
# every pane attached to it runs inside that server with ITS $TMUX_PANE, so a
# second codex pane's badges land on the first (measured on 0.171.0; see the
# shim's header). The shim adds `--no-daemon` to an interactive codex inside a
# roost pane. These cases pin both halves: the three interactive forms get the
# flag exactly once and in the right place, and everything else — other
# subcommands, `--remote`, outside roost, the ways out, an old codex — is left
# byte for byte alone, because an extra argument there is a codex that will
# not start.
#
# No real codex: a fake one that prints its argv, and answers `--help` with a
# fixture. The fixture's Commands block is codex-cli 0.171.0's, verbatim,
# including the two wrapped lines ("working tree [aliases: a]" lands on a
# continuation line), because the shim reads the subcommand list from that
# text rather than from a list of its own.
set -u
. "$(dirname "$0")/lib.sh"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SHIM="$HERE/shims/codex"

T="$(mktemp -d /tmp/amx.XXXX)"
S="$T/sock/roost"
trap 'tmux -S "$S" kill-server 2>/dev/null; rm -rf "$T"' EXIT
mkdir -p "$T/real" "$T/old" "$T/nohelp" "$T/blank" "$T/home" "$T/xdg" "$T/sock"

cat > "$T/help-new.txt" <<'EOF'
Codex CLI

If no subcommand is specified, options will be forwarded to the interactive CLI.

Usage: codex [OPTIONS] [PROMPT]
       codex [OPTIONS] <COMMAND> [ARGS]

Commands:
  agents            Open the agent command center to browse and switch sessions
  exec              Run Codex non-interactively [aliases: e]
  review            Run a code review non-interactively
  login             Manage login
  logout            Remove stored authentication credentials
  mcp               Manage external MCP servers for Codex
  plugin            Manage Codex plugins
  app-server        [experimental] Run the app server or related tooling
  remote-control    [experimental] Manage the app-server daemon with remote control enabled
  app               Launch the Desktop app (opens the app installer if missing)
  completion        Generate shell completion scripts
  update            Update Codex to the latest version
  doctor            Diagnose local Codex installation, config, auth, and runtime health
  sandbox           Run commands within a Codex-provided sandbox
  debug             Debugging tools
  apply             Apply the latest diff produced by Codex agent as a `git apply` to your local
                    working tree [aliases: a]
  resume            Resume a previous interactive session (picker by default; use --last to continue
                    the most recent)
  queue             Queue a message for an existing session
  archive           Archive a saved session by id or session name
  delete            Permanently delete a saved session by id or session name
  migrate-rollouts  Inspect or migrate legacy local sessions to paginated thread history
  migrate-nfs-db    [experimental] Migrate configured SQLite databases to DELETE mode in place
  unarchive         Unarchive a saved session by id or session name
  fork              Fork a previous interactive session (picker by default; use --last to fork the
                    most recent)
  cloud             [EXPERIMENTAL] Browse tasks from Codex Cloud and apply changes locally
  exec-server       [EXPERIMENTAL] Run the standalone exec-server service
  features          Inspect feature flags
  help              Print this message or the help of the given subcommand(s)

Options:
  -c, --config <key=value>
          Override a configuration value
      --no-daemon
          Run without the shared background server, even if it is already running
  -h, --help
          Print help (see a summary with '-h')
EOF
# An older codex: the same help with no --no-daemon in it.
grep -v -e '--no-daemon' -e 'Run without the shared background server' "$T/help-new.txt" > "$T/help-old.txt"
# A help this shim does not understand: --no-daemon, but no Commands block.
printf 'Usage: codex\n\nOptions:\n      --no-daemon\n' > "$T/help-blank.txt"

# fake DIR HELPFILE|"" — a codex that answers --help from HELPFILE (or fails
# when it is empty) and otherwise prints `REAL` and its argv, one [word] each,
# so a word with a space in it is visible as one word.
fake() {
  {
    printf '#!/bin/sh\n'
    if [ -n "$2" ]; then
      printf 'if [ "$1" = --help ]; then cat %s; exit 0; fi\n' "$2"
    else
      printf 'if [ "$1" = --help ]; then exit 1; fi\n'
    fi
    printf 'printf REAL; for a in "$@"; do printf " [%%s]" "$a"; done; printf "\\n"\n'
  } > "$1/codex"
  chmod +x "$1/codex"
}
fake "$T/real" "$T/help-new.txt"
fake "$T/old" "$T/help-old.txt"
fake "$T/nohelp" ""
fake "$T/blank" "$T/help-blank.txt"

# run [VAR=VAL ...] -- ARGS... : the shim with an empty environment plus what
# the caller names, so nothing from the developer's shell decides a case.
# Inside roost by default (a socket path ending in /roost), with ROOST_TMUX
# naming a binary that does not exist: the switch then cannot be read, which
# leaves the flag on — the shim's documented side. Under a 10-second watchdog,
# as tests/test-wiring.sh's shim_run: a shim that finds itself as the real
# codex would exec itself forever.
run() {
  local envs=(PATH="$HERE/shims:$T/real:/usr/bin:/bin" TMUX="/x/roost,1,0" ROOST_TMUX=/nonexistent/tmux)
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  local out="$T/out.$RANDOM" n=0
  env -i HOME="$T/home" XDG_CONFIG_HOME="$T/xdg" "${envs[@]}" "$SHIM" "$@" >"$out" 2>&1 &
  local pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    n=$((n + 1))
    if [ "$n" -gt 100 ]; then kill -9 "$pid" 2>/dev/null; printf 'SHIM TIMED OUT (a loop)\n' >>"$out"; break; fi
    sleep 0.1
  done
  wait "$pid" 2>/dev/null
  cat "$out"; rm -f "$out"
}

printf '\n== interactive launches get --no-daemon, once ==\n'
assert_eq "$(run -- )" "REAL [--no-daemon]" "bare codex"
assert_eq "$(run -- "fix the bug")" "REAL [--no-daemon] [fix the bug]" "codex PROMPT"
assert_eq "$(run -- -m gpt-6.2-sol -c 'x="y z"' "hi")" "REAL [--no-daemon] [-m] [gpt-6.2-sol] [-c] [x=\"y z\"] [hi]" \
  "options and a prompt keep their order and their words"
assert_eq "$(run -- -m exec)" "REAL [--no-daemon] [-m] [exec]" \
  "a value option's value is not read as a subcommand (-m exec)"
assert_eq "$(run -- --model=gpt "hi")" "REAL [--no-daemon] [--model=gpt] [hi]" "an attached --opt=value is one word"
assert_eq "$(run -- -- --remote)" "REAL [--no-daemon] [--] [--remote]" \
  "after -- everything is the prompt, even a word that reads --remote"
assert_eq "$(run -- resume --last)" "REAL [resume] [--no-daemon] [--last]" \
  "codex resume: the flag goes straight after the subcommand"
assert_eq "$(run -- resume 01a23075-a528-7981 "go on")" "REAL [resume] [--no-daemon] [01a23075-a528-7981] [go on]" \
  "codex resume ID PROMPT (what roost revive runs)"
assert_eq "$(run -- -c a=b fork abc "p q")" "REAL [-c] [a=b] [fork] [--no-daemon] [abc] [p q]" \
  "codex OPTIONS fork ...: the flag after fork, the options before it untouched"

printf '\n== everything else runs exactly as typed ==\n'
for argv in "exec hi" "e hi" "review" "login" "logout" "mcp list" "plugin" "app-server daemon start" \
  "remote-control" "app" "completion zsh" "update" "doctor" "sandbox" "debug" "apply" "a" "queue x" \
  "archive x" "delete x" "unarchive x" "cloud" "exec-server" "features list" "help" "agents"; do
  # shellcheck disable=SC2086 # one word per subcommand argument, on purpose
  want="REAL$(for w in $argv; do printf ' [%s]' "$w"; done)"
  # shellcheck disable=SC2086
  assert_eq "$(run -- $argv)" "$want" "codex $argv: unchanged"
done
assert_eq "$(run -- -m gpt exec hi)" "REAL [-m] [gpt] [exec] [hi]" "codex OPTIONS exec: unchanged"
assert_eq "$(run -- --remote ws://127.0.0.1:1)" "REAL [--remote] [ws://127.0.0.1:1]" \
  "--remote: unchanged (codex refuses --no-daemon with it)"
assert_eq "$(run -- --remote=ws://h:1)" "REAL [--remote=ws://h:1]" "--remote=ADDR: unchanged"
assert_eq "$(run -- resume --remote ws://h:1 --last)" "REAL [resume] [--remote] [ws://h:1] [--last]" \
  "resume --remote: unchanged"
assert_eq "$(run -- --no-daemon "hi")" "REAL [--no-daemon] [hi]" "--no-daemon already given: not a second one"
assert_eq "$(run -- resume --no-daemon --last)" "REAL [resume] [--no-daemon] [--last]" \
  "resume --no-daemon: not a second one"
assert_eq "$(run -- --help)" "$(cat "$T/help-new.txt")" "--help: unchanged"
assert_eq "$(run -- --version)" "REAL [--version]" "--version: unchanged"

printf '\n== the ways out ==\n'
assert_eq "$(run TMUX= -- "hi")" "REAL [hi]" "outside tmux: unchanged"
assert_eq "$(run TMUX="/x/default,1,0" -- "hi")" "REAL [hi]" "a tmux server that is not roost: unchanged"
assert_eq "$(run ROOST_NO_SHIM=1 -- "hi")" "REAL [hi]" "ROOST_NO_SHIM=1: unchanged"
assert_eq "$(run ROOST_NO_SHIM= -- "hi")" "REAL [--no-daemon] [hi]" \
  "ROOST_NO_SHIM empty is not a request: the flag is still added"

# The server switch, read for real: a server whose socket path ends in /roost.
TMUXBIN="$(command -v tmux)"
tmux -S "$S" -f /dev/null new-session -d -s main -x 80 -y 20 'sleep 600'
tmux -S "$S" set-option -g @roost-wiring-enabled off
assert_eq "$(run TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN" -- "hi")" "REAL [hi]" \
  "@roost-wiring-enabled off: unchanged"
tmux -S "$S" set-option -g @roost-wiring-enabled on
assert_eq "$(run TMUX="$S,1,0" ROOST_TMUX="$TMUXBIN" -- "hi")" "REAL [--no-daemon] [hi]" \
  "(control) the same server with wiring on: the flag is added"

printf '\n== a codex this shim cannot vouch for runs unchanged ==\n'
assert_eq "$(run PATH="$HERE/shims:$T/old:/usr/bin:/bin" -- "hi")" "REAL [hi]" \
  "an older codex whose --help has no --no-daemon: unchanged"
assert_eq "$(run PATH="$HERE/shims:$T/old:/usr/bin:/bin" -- resume --last)" "REAL [resume] [--last]" \
  "an older codex's resume: unchanged"
assert_eq "$(run PATH="$HERE/shims:$T/nohelp:/usr/bin:/bin" -- "hi")" "REAL [hi]" \
  "a codex whose --help fails: unchanged"
assert_eq "$(run PATH="$HERE/shims:$T/blank:/usr/bin:/bin" -- "hi")" "REAL [hi]" \
  "a --help with no Commands block: unchanged"

printf '\n== finding the real codex ==\n'
assert_eq "$(run PATH="$HERE/shims:$HERE/shims:$T/real:/usr/bin:/bin" -- "hi")" "REAL [--no-daemon] [hi]" \
  "the shim directory twice on PATH: no recursion, one flag"
out="$(run PATH="$HERE/shims:/usr/bin:/bin" -- "hi"; echo "rc=$?")"
assert_contains "$out" "roost: no codex found on PATH after roost's shim" "no real codex on PATH: the shim says so"

printf '\n%d passed, %d failed\n' "$ROOST_TESTS_PASS" "$ROOST_TESTS_FAIL"
