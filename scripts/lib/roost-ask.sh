# roost-ask.sh — does a turn's kept reply wait on the person? (#345)
#
# Sourced by scripts/roost-agent-state (the Stop, where a Claude or codex turn
# ends) and by bin/roost (`roost reply`, which the opencode, copilot and pi
# adapters call just before `roost state done`). One copy, so the two places a
# turn can end cannot read the same reply two ways.
#
# TWO RULES, tried in this order. The first that matches names the reason the
# pane reads ❓ `asking`, and that word is the `reason` of its `roost events`
# line. Nothing else from the reply leaves this file: never the question text.
#
#   peck      the reply holds the peck's fixed closing line,
#
#               Reply `defaults` to take every recommendation, or answer
#               only the ones you want to change.
#
#             (the airig peck skill's last line). A peck asks its questions
#             as a numbered list and ends on that sentence, which ends in a
#             full stop, so the question rule below can never see one: its
#             questions are list items and its last line is no question.
#             The match is on the exact sentence, backticks included, after
#             two things a renderer or a model changes without changing the
#             words: a leading blockquote mark (`> `, as the skill writes
#             it) is dropped from each line, and any run of spaces, tabs and
#             line ends is one space -- so the sentence wrapped over two
#             quoted lines, as the skill itself wraps it, still matches.
#             Anywhere in the reply, not only at its end: a peck is the
#             whole question, and an agent that adds a line under it is
#             still waiting on the answer. It is looked for in windows of up
#             to four lines, which covers the sentence wrapped at any width
#             over 25 columns.
#
#   question  a board's question test, the same steps in the same order, so a
#             pane's badge and a board's card agree on the same reply:
#
#               1. drop blank lines at the end;
#               2. while the last lines are list items (after any indent,
#                  `- `, `* `, or a number and `. `), drop them, with the
#                  blank lines between them;
#               3. if the last line ends in a note in round brackets
#                  (brackets inside it balance; only spaces, `*` or `_` may
#                  follow it), drop the note, and the line too when nothing
#                  but spaces is left;
#               4. the reply ends on a question when the last line that is
#                  not blank, with trailing spaces and `*`, `_`, `)` and `` ` ``
#                  removed, ends with `?`.
#
#             A question that is a list item, or that sits inside the dropped
#             note, does not count.
#
# WHERE THE PORT DIFFERS FROM THE BOARD, both decided on purpose:
#
#   - The whole kept reply is read, but the last line only through its last
#     4096 bytes (below). The board reads the last 400 characters of a
#     reply. The two answers differ only when the lines the test walks past
#     (a trailing list, a note) are longer than that, and there the whole
#     reply gives the right answer: a question above a long list is still
#     the question. A board that reads roost's state takes roost's answer.
#   - Bytes, in the C locale, not characters. Every mark the test looks for
#     is ASCII, and no byte of a UTF-8 multi-byte character is ASCII, so the
#     two agree on every reply but one ending in a non-ASCII space (a
#     no-break space after the `?`, say), which the board counts as a space
#     and this does not. Such a reply reads `done` here.
#
# BOUNDED WORK. The hook waits on this, and an adapter's deadline is 5 s,
# so no reply may make it slow. BSD awk (macOS) walks the whole string on
# every substr() and length(), so one substr per character costs the square
# of the line's length: 512 KiB of trailing spaces once took 9 s. So:
#
#   - blank and list-item lines are tested with ONE anchored regex each,
#     linear in the line, never a loop of substr;
#   - the last line -- the one that decides -- is cut to its last 4096 bytes
#     (W) before the two backward scans, the note and the trailing marks,
#     which are the only loops of substr left. Its question mark is at its
#     end, and 4096 is ten times the board's 400, so the two still agree
#     wherever the board can see. A note whose `(` is further back than
#     that is no note, as it is no note to the board. A line that is only
#     trailing marks for its last 4096 bytes is not a question;
#   - the peck match uses index() to find a possible start, then checks each
#     line in at most four windows. The regex accepts runs of whitespace
#     directly, avoiding BSD awk's quadratic gsub() over separate matches.
#
# Measured on this Mac's BSD awk: a 1 MiB line ending in spaces, `)` or `*`
# reads in under half a second (it took 38 to 62 s before); tests/
# test-asking.sh holds the cases, by the clock.
#
# ONE PROCESS. awk, which every machine roost runs on has (BSD awk, mawk,
# gawk and busybox were all fine with this program: it uses no extension).
# Not python3, which is not a runtime dependency (scripts/roost-doctor
# records that decision), and not bash itself, whose loops over a long line
# one character at a time are slow on bash 3.2. It runs once per turn end,
# never on the PostToolUse hot path.

# roost_ask_rule TEXT -> ROOST_ASK_RULE: `peck`, `question` or "". SETS rather
# than prints, the roost_record_root shape. Always returns 0: a reply that
# cannot be read is a reply that does not ask, and the hook that calls this
# must never fail because of it.
roost_ask_rule() {
  ROOST_ASK_RULE=""
  [ -n "${1:-}" ] || return 0
  ROOST_ASK_RULE="$(printf '%s' "$1" | LC_ALL=C awk '
    function sp(c) { return c == " " || c == "\t" || c == "\r" || c == "\f" || c == "\v" }
    # Whole-line tests are ONE anchored regex each: one attempt, linear in
    # the line. Never a loop of substr, which BSD awk prices at the line s
    # length per call.
    function blank(l) { return l ~ /^[ \t\r\f\v]*$/ }
    # A list item: after any indent, "- ", "* ", or digits then ". ".
    function listitem(l) { return l ~ /^[ \t\r\f\v]*([-*] |[0-9]+\. )/ }
    # The line without a note in round brackets at its end, which may be
    # followed by spaces, * or _. Brackets that do not balance are no note.
    # One backward scan.
    function dropnote(l,   e, i, c, d) {
      e = length(l)
      while (e > 0 && (sp(substr(l, e, 1)) || substr(l, e, 1) == "*" || substr(l, e, 1) == "_")) e--
      if (substr(l, e, 1) != ")") return l
      d = 0
      for (i = e; i >= 1; i--) {
        c = substr(l, i, 1)
        if (c == ")") d++
        else if (c == "(") { d--; if (d == 0) return substr(l, 1, i - 1) }
      }
      return l
    }
    function endsq(l,   e, c) {
      e = length(l)
      while (e > 0) {
        c = substr(l, e, 1)
        if (!(sp(c) || c == "*" || c == "_" || c == ")" || c == "`")) break
        e--
      }
      return e > 0 && substr(l, e, 1) == "?"
    }
    # The peck match skips leading spaces and blockquote marks on each line.
    # The regex treats every remaining run of whitespace as one space.
    function unquote(l) {
      sub(/^[ \t\r\f\v>]*/, "", l)
      return l
    }
    BEGIN {
      W = 4096
      peck = "Reply `defaults` to take every recommendation, or answer only the ones you want to change[.]"
      gsub(/ /, "[ \t\r\f\v]+", peck)
    }
    {
      line[NR] = $0
      if (!found) {
        # Reply can be on its own line when the closing sentence wraps.
        if (index($0, "Reply")) peck_start = NR
        if (peck_start && NR - peck_start < 4) {
          w = unquote($0)
          for (k = 1; k <= 3 && NR - k >= 1; k++) w = unquote(line[NR - k]) " " w
          if (w ~ peck) found = 1
        }
      }
    }
    END {
      if (found) { print "peck"; exit }
      step = "list"
      for (i = NR; i >= 1; i--) {
        l = line[i]
        if (blank(l)) continue
        if (step == "list") { if (listitem(l)) continue; step = "note" }
        # The last line is read through a window of its last W bytes: the
        # two backward scans below take one substr per character, so they
        # get a bounded string. The question mark is at the end, and a
        # board reads only a reply s last 400 characters, so W > 400 keeps
        # the two agreeing wherever the board can see.
        n = length(l); head = ""
        if (n > W) { head = substr(l, 1, n - W); l = substr(l, n - W + 1) }
        if (step == "note") {
          step = "last"; d = dropnote(l)
          if (d != l) { l = d; if (blank(head) && blank(l)) continue }
        }
        if (endsq(l)) print "question"
        exit
      }
    }' 2>/dev/null)" || ROOST_ASK_RULE=""
  case "$ROOST_ASK_RULE" in peck|question) ;; *) ROOST_ASK_RULE="" ;; esac
  return 0
}
