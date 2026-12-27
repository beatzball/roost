#!/usr/bin/env bash
# Race the real reconcile entry point without starting a server or writing
# events. A second holder in the critical section means two closed lines (#270).
set -eu
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/../scripts/lib/roost-events.sh"
ROOST_EVENTS="$(mktemp -d /tmp/amx.XXXXXX)"
trap 'rm -rf "$ROOST_EVENTS"' EXIT
echo 1-2 > "$ROOST_EVENTS/gen"
roost_events__reconcile() {
  if ! ln -s held "$ROOST_EVENTS/inside" 2>/dev/null; then
    echo overlap >> "$ROOST_EVENTS/errors"
    return 0
  fi
  echo held >> "$ROOST_EVENTS/holders"
  sleep 0.03
  rm -f "$ROOST_EVENTS/inside"
}
# Release the first mkdir calls together. Only the first wave matters, so
# contenders can give up at their first retry instead of sleeping in turn.
sleep() {
  if [ "$1" = 0.1 ]; then exit 0; fi
  command sleep "$1"
}
for round in {1..10}; do
  for worker in {1..12}; do
    (
      while [ ! -f "$ROOST_EVENTS/go" ]; do :; done
      roost_events_reconcile unused 1-2
    ) &
  done
  touch "$ROOST_EVENTS/go"
  wait
  rm -f "$ROOST_EVENTS/go"
  [ ! -f "$ROOST_EVENTS/errors" ] || break
done
[ -s "$ROOST_EVENTS/holders" ] || exit 1
assert_eq "$(cat "$ROOST_EVENTS/errors" 2>/dev/null || true)" "" "concurrent close hooks have one reconcile owner"
exit "$ROOST_TESTS_FAIL"
