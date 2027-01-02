# roost-fzf.sh — what the installed fzf can do. Sourced, never executed.
#
# Shared by the popups that run fzf: scripts/roost-switch (`prefix a`),
# scripts/roost-omnibar (`prefix o`) and scripts/roost-threads (`prefix t`).
# Moved here from roost-switch unchanged (#328,
# docs/airig/specs/2026-12-01-omnibar-design.md §5.4), so they cannot
# disagree about one fzf. It defines two functions and runs nothing at source
# time.

# fzf_has ARGS... -> true when the installed fzf accepts ARGS. Asked of fzf
# itself rather than read off its version number: in --filter mode fzf parses
# every option and binding, then exits without drawing anything — 2 for one it
# does not know, 0 or 1 (matched, or not) for one it does. A version table
# would be a second list to keep true; this cannot drift.
fzf_has() {
  fzf --filter x "$@" </dev/null >/dev/null 2>&1
  [ $? -ne 2 ]
}

# fzf_tier -> "none" (no fzf), "basic" (a list and nothing else), or "live"
# (reload, preview and the filter keys). The live parts lean on the `load`
# event and `reload-sync`. An fzf without them rejects the unknown
# name and exits, which would turn `prefix a` into a popup that flashes and
# closes — so an old fzf gets the plain list it always had instead.
fzf_tier() {
  command -v fzf >/dev/null 2>&1 || { echo none; return; }
  if fzf_has --bind 'load:reload-sync(true)'; then echo live; else echo basic; fi
}
