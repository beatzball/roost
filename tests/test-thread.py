"""The reader behind `roost thread`, on made-up records.

Run it with `python3 -I tests/test-thread.py`. tests/test-thread.sh runs it
in CI. Nearly every case reads the JSON that the command prints, because that
is what other programs depend on.
"""
import datetime
import importlib.util
import io
import json
import os
from pathlib import Path
import random
import shutil
import sys
import tempfile
import time
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parent
# Loading the reader as a module must not leave a cache beside the scripts.
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("roost_thread", HERE.parent / "scripts/roost-thread.py")
reader = importlib.util.module_from_spec(spec)
spec.loader.exec_module(reader)
spec = importlib.util.spec_from_file_location("roost_thread_old", HERE.parent / "scripts/roost_thread_old.py")
old = importlib.util.module_from_spec(spec)
spec.loader.exec_module(old)

T = 1798800000
NOW = T + 30000
LEAD, WORK, WIPED = "p-7ha-81p-3", "p-q4n-rev-7", "p-c0d-e5f-g"
OTHER = "p-0th-3r0-1"
ONE, TWO = "1798790000-501", "1798820000-777"


class Case(unittest.TestCase):
    """A root of its own, and short ways to write what roost writes."""

    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name) / "panes"
        self.names = Path(scratch.name) / "names"
        self.root.mkdir()

    def fixture(self):
        shutil.rmtree(str(self.root))
        shutil.copytree(str(HERE / "fixtures/thread/panes"), str(self.root))
        shutil.copytree(str(HERE / "fixtures/thread/names"), str(self.names))
        # Git keeps no file times, and a reply's time is its file's.
        for line in (HERE / "fixtures/thread/times").read_text().splitlines():
            path, at = line.split()
            os.utime(str(self.root / path), (int(at), int(at)))

    def record(self, where=ONE + "/7", rid=WORK):
        d = self.root / where
        (d / "replies").mkdir(parents=True)
        (d / "messages").mkdir()
        (d / "schema").write_text("1\n")
        if rid:
            (d / "roost_id").write_text(rid + "\n")
        return d

    def message(self, d, n, at, after=0, state="done", sender="pane:" + LEAD, text="hello", to=WORK,
                sessions=("api", "api"), extra="", turn=False, size=None):
        body = text if isinstance(text, bytes) else text.encode()
        head = "schema 1\nat %d\nfrom %s\n" % (T + at, sender)
        if sessions[0]:
            head += "from_session %s\n" % sessions[0]
        head += "to %s\nto_session %s\nstate %s\nafter_turn %d\nbytes %d\n%s\n" % (
            to, sessions[1], state, after, len(body) if size is None else size, extra)
        path = d / "messages" / ("%06d" % n)
        path.write_bytes(head.encode() + body)
        if turn:
            (d / "messages" / ("%06d.turn" % n)).touch()
        return path

    def reply(self, d, n, at, text="answer", **sidecars):
        path = d / "replies" / ("%06d" % n)
        path.write_text(text)
        os.utime(str(path), (T + at, T + at))
        for field, value in sidecars.items():
            (d / "replies" / ("%06d.%s" % (n, field))).write_text(str(value))
        return path

    def run_reader(self, *args, now=NOW):
        out, err = io.BytesIO(), io.StringIO()
        code = reader.main([str(self.root), "--names", str(self.names)] + list(args), now=now, out=out, err=err)
        self.err = err.getvalue()
        self.out = out.getvalue()
        return code

    def document(self, *args, **kw):
        self.assertEqual(self.run_reader("--json", *args, **kw), 0, getattr(self, "err", ""))
        doc = json.loads(self.out.decode("ascii"))
        self.assertEqual((doc["schema"], doc["command"]), (1, "thread"))
        return doc

    def entries(self, *ends, **kw):
        args = []
        for end in ends or (WORK,):
            kind = "id" if end.startswith("p-") else "label"
            args += ["--end", "known", kind, end, end]
        args += kw.pop("args", [])
        return self.document(*args, **kw)["entries"]

    def links(self, *ends, **kw):
        """{message text: (link, reply text or None)}"""
        entries = self.entries(*ends, **kw)
        replies = {e["id"]: e for e in entries if e["kind"] == "reply"}
        result = {}
        for e in entries:
            if e["kind"] == "message":
                answer = replies.pop(e["reply"])["text"] if e["reply"] else None
                result[e["text"]] = (e["link"], answer)
        self.assertEqual(replies, {}, "a reply is shown with its message only")
        return result

    def texts(self, *ends, **kw):
        return [e["text"] for e in self.entries(*ends, **kw)]


class RealShapes(Case):
    """The fixture tree holds the shapes that real files were seen to have."""

    def setUp(self):
        super().setUp()
        self.fixture()

    def test_a_message_and_its_reply_in_full(self):
        entries = self.entries(LEAD, WORK)
        lead = {"id": LEAD, "nick": "swift-otter", "label": None, "session": "api"}
        work = {"id": WORK, "nick": "brave-heron", "label": None, "session": "api"}
        self.assertEqual(entries[2], {
            "kind": "message", "id": ONE + "/7/m2", "at": T + 100, "from": lead, "to": work,
            "text": "Run the tests.\nAll of them.\n", "source": "saved", "bytes": 28, "truncated": False,
            "queued": False, "reply": ONE + "/7/t2", "link": "exact"})
        self.assertEqual(entries[4], {
            "kind": "reply", "id": ONE + "/7/t2", "at": T + 200, "from": dict(work, session=None),
            "to": dict(lead, session=None), "text": "All 12 tests pass.", "turn": 2, "outcome": None,
            "answers": ONE + "/7/m2", "link": "exact"})

    def test_the_first_send_to_a_new_pane_has_the_next_reply(self):
        first, answer = self.entries(LEAD, WORK)[:2]
        self.assertEqual((first["link"], first["reply"], answer["text"]), ("next", ONE + "/7/t1", "Brief read."))
        self.assertEqual((answer["link"], answer["answers"]), ("next", ONE + "/7/m1"))

    def test_a_queued_message_has_no_reply(self):
        queued = [e for e in self.entries(LEAD, WORK) if e.get("queued")]
        self.assertEqual([(e["text"], e["link"], e["reply"]) for e in queued],
                         [("Also check the docs.", "none", None)])

    def test_text_that_was_not_kept_still_shows_who_and_when(self):
        message, answer = self.entries("human", WORK)
        self.assertEqual((message["text"], message["source"], message["bytes"]), (None, "none", 25))
        self.assertEqual(message["from"], {"id": None, "nick": None, "label": "human", "session": None})
        self.assertEqual((message["link"], answer["text"]), ("exact", "Token set."))

    def test_a_thread_goes_on_after_a_restore(self):
        ids = [e["id"] for e in self.entries(LEAD, WORK)]
        self.assertEqual(ids, [ONE + "/7/m1", ONE + "/7/t1", ONE + "/7/m2", ONE + "/7/m3", ONE + "/7/t2",
                               TWO + "/2/m1", TWO + "/2/t1"])

    def test_a_pane_whose_turns_start_again_after_forget(self):
        self.assertEqual(self.links(LEAD, WIPED), {"Start over.": ("exact", "Started.")})

    def test_the_list(self):
        doc = self.document()
        self.assertEqual(set(doc), {"schema", "command", "threads"})
        self.assertEqual(doc["threads"][1], {
            "ends": [{"id": LEAD, "nick": "swift-otter", "label": None},
                     {"id": WORK, "nick": "brave-heron", "label": None}],
            "messages": 4, "last_at": T + 21060, "last_text": "Done."})
        self.assertEqual([t["last_text"] for t in doc["threads"]], ["Started.", "Done.", "Token set."])
        self.assertEqual(doc["threads"][2]["ends"][0], {"id": WORK, "nick": "brave-heron", "label": None})
        self.assertEqual(doc["threads"][2]["ends"][1], {"id": None, "nick": None, "label": "human"})

    def test_a_channel_has_only_its_own_messages(self):
        self.assertEqual([t["messages"] for t in self.document("--session", "web")["threads"]], [1, 1])
        self.assertEqual(self.texts(LEAD, WORK, args=["--session", "web"]), ["Carry on.", "Done."])


class Links(Case):
    def test_a_side_file_is_exact_even_when_others_share_the_baseline(self):
        d = self.record()
        self.message(d, 1, 0, text="a", turn=True)
        self.message(d, 2, 1, text="b", sender="pane:" + OTHER)
        self.reply(d, 1, 5, sent_by="pane:" + LEAD, message=1)
        self.assertEqual(self.links(), {"a": ("exact", "answer"), "b": ("none", None)})

    def test_a_turn_that_has_not_ended_has_no_reply_yet(self):
        d = self.record()
        self.message(d, 1, 0, turn=True)
        (d / "replies/000001.message").write_text("1")
        self.assertEqual(self.links(), {"hello": ("none", None)})

    def test_working_and_blocked_never_borrow_a_reply(self):
        for n, state in enumerate(("working", "blocked")):
            d = self.record(ONE + "/%d" % n)
            self.message(d, 1, 0, state=state, text=state)
            self.reply(d, 1, 5)
        self.assertEqual(self.links(), {"working": ("none", None), "blocked": ("none", None)})
        self.assertEqual([e["queued"] for e in self.entries()], [True, True])

    def test_every_other_state_takes_the_next_reply(self):
        for n, state in enumerate(("none", "done", "asking", "idle", "error")):
            d = self.record(ONE + "/%d" % n)
            self.message(d, 1, 0, state=state, text=state, after=2)
            self.reply(d, 3, 5)
        self.assertEqual(set(self.links().values()), {("next", "answer")})

    def test_a_fan_out_worker_whose_label_the_hook_removed(self):
        d = self.record()
        self.message(d, 1, 0, state="none", sender="pane:" + LEAD)
        self.reply(d, 1, 5)
        self.assertEqual(self.links(), {"hello": ("next", "answer")})

    def test_no_later_turn_is_not_a_reply(self):
        d = self.record()
        self.message(d, 1, 0, after=1)
        self.reply(d, 1, 5)
        self.reply(d, 3, 9)
        self.assertEqual(self.links(), {"hello": ("none", None)})

    def test_a_turn_that_ended_with_no_reply_does_not_take_the_next(self):
        d = self.record()
        self.message(d, 1, 0, turn=True)
        self.reply(d, 1, 5, "typed by a person")
        self.assertEqual(self.links(), {"hello": ("none", None)})

    def test_two_senders_with_one_baseline_get_no_reply(self):
        d = self.record()
        self.message(d, 1, 0, text="a")
        self.message(d, 2, 1, text="b", sender="pane:" + OTHER)
        self.reply(d, 1, 5)
        self.assertEqual(self.links(), {"a": ("none", None), "b": ("none", None)})

    def test_a_queued_follow_up_from_the_same_sender_does_not_count(self):
        d = self.record()
        self.message(d, 1, 0, text="a", state="none")
        self.message(d, 2, 1, text="b", state="working")
        self.reply(d, 1, 5)
        self.assertEqual(self.links(), {"a": ("next", "answer"), "b": ("none", None)})

    def test_a_queued_message_from_somebody_else_counts(self):
        d = self.record()
        self.message(d, 1, 0, text="a", state="none")
        self.message(d, 2, 1, text="b", state="working", sender="human")
        self.reply(d, 1, 5)
        self.assertEqual(self.links(), {"a": ("none", None), "b": ("none", None)})

    def test_messages_without_text_still_count(self):
        # One opted out, one is past its age. Neither shows its text, and
        # each can still be the prompt that the turn answered.
        for n, extra in enumerate(("kept 0\n", "expired 1\n")):
            d = self.record(ONE + "/%d" % n)
            self.message(d, 1, 0, text="", sender="human", extra=extra)
            self.message(d, 2, 1, text="b%d" % n)
            self.reply(d, 1, 5)
        self.assertEqual(self.links(LEAD), {"b0": ("none", None), "b1": ("none", None)})

    def test_a_turn_of_another_message_is_not_free(self):
        d = self.record()
        self.message(d, 1, 0)
        self.reply(d, 1, 5, message=9)
        self.assertEqual(self.links(), {"hello": ("none", None)})

    def test_a_turn_that_somebody_else_started_is_not_free(self):
        d = self.record()
        self.message(d, 1, 0)
        self.reply(d, 1, 5, sent_by="human")
        self.assertEqual(self.links(), {"hello": ("none", None)})

    def test_a_turn_with_the_same_sender_is_free(self):
        d = self.record()
        self.message(d, 1, 0)
        self.reply(d, 1, 5, sent_by="pane:" + LEAD)
        self.assertEqual(self.links(), {"hello": ("next", "answer")})

    def test_rules_stay_inside_one_directory(self):
        d = self.record()
        self.message(d, 1, 0, text="a")
        self.reply(d, 1, 5, "first boot")
        other = self.record(TWO + "/7")
        self.message(other, 1, 50, text="b", sender="human")
        self.reply(other, 1, 55, "second boot")
        self.assertEqual(self.links(), {"a": ("next", "first boot"), "b": ("next", "second boot")})

    def test_an_interrupted_turn_keeps_its_outcome(self):
        d = self.record()
        self.message(d, 1, 0, turn=True)
        self.reply(d, 1, 5, "", message=1, outcome="interrupted")
        answer = self.entries()[1]
        self.assertEqual((answer["outcome"], answer["text"], answer["link"]), ("interrupted", "", "exact"))


class Ends(Case):
    def test_a_pane_number_is_looked_up_in_the_receivers_own_boot(self):
        self.record(ONE + "/4", LEAD)
        self.record(TWO + "/4", OTHER)
        self.message(self.record(ONE + "/7"), 1, 0, sender="pane:%4", text="a")
        self.message(self.record(TWO + "/7"), 1, 9, sender="pane:%4", text="b")
        self.assertEqual(self.texts(LEAD), ["a"])
        self.assertEqual(self.texts(OTHER), ["b"])

    def test_a_pane_number_with_no_record_is_a_label(self):
        self.record(TWO + "/4", OTHER)
        self.message(self.record(), 1, 0, sender="pane:%4")
        self.assertEqual(self.entries("%4")[0]["from"], {"id": None, "nick": None, "label": "%4", "session": "api"})

    def test_a_sender_without_roost_id_is_known_by_the_messages_it_got(self):
        sender = self.record(ONE + "/4", None)
        self.message(sender, 1, 0, sender="human", to=LEAD, text="go")
        self.message(self.record(), 1, 5, sender="pane:%4", text="went")
        self.assertEqual(self.texts(LEAD), ["go", "went"])

    def test_one_end_merges_all_its_threads_by_time(self):
        self.message(self.record(), 1, 0, text="to work")
        self.message(self.record(ONE + "/3", LEAD), 1, 5, text="to lead", sender="human", to=LEAD)
        self.message(self.record(ONE + "/5", OTHER), 1, 3, text="to other", to=OTHER)
        self.message(self.record(ONE + "/6", "p-aaa-aaa-a"), 1, 4, text="no", sender="human", to="p-aaa-aaa-a")
        self.assertEqual(self.texts(LEAD), ["to work", "to other", "to lead"])

    def test_both_directions_are_one_thread(self):
        self.message(self.record(), 1, 0, text="ask")
        self.message(self.record(ONE + "/3", LEAD), 1, 5, text="report", sender="pane:" + WORK, to=LEAD)
        self.assertEqual(self.texts(WORK, LEAD), ["ask", "report"])
        self.assertEqual([t["messages"] for t in self.document()["threads"]], [2])

    def test_an_end_that_no_message_has(self):
        self.message(self.record(), 1, 0)
        self.assertEqual(self.run_reader("--json", "--end", "maybe", "label", "typo", "typo"), 2)
        self.assertIn("no such target 'typo'", self.err)
        self.assertEqual(self.out, b"")
        self.assertEqual(self.run_reader("--json", "--end", "known", "id", OTHER, "calm-finch"), 0)
        self.assertIn("calm-finch", self.err)
        self.assertEqual(json.loads(self.out.decode())["entries"], [])


class Sessions(Case):
    def test_either_end_puts_a_message_in_the_channel(self):
        d = self.record()
        self.message(d, 1, 0, text="from", sessions=("api", "web"), turn=True)
        self.message(d, 2, 5, text="to", sessions=("web", "api"), after=1)
        self.message(d, 3, 9, text="neither", sessions=("web", "web"), after=9)
        self.message(d, 4, 12, text="label", sender="bot", sessions=(None, "web"), after=10)
        self.reply(d, 1, 2, "reply", message=1)
        self.assertEqual(self.texts(args=["--session", "api"]), ["from", "reply", "to"])
        self.assertEqual(self.document("--session", "api")["threads"][0]["messages"], 2)
        self.assertEqual(self.document("--session", "ap")["threads"], [])


    def test_turns_from_before_are_counted_on_stderr(self):
        self.message(self.record(), 1, 0)
        named = self.record(ONE + "/8", OTHER)
        nameless = self.record(ONE + "/9", None)
        for d in (named, nameless):
            self.reply(d, 1, 10, sent_by="pane:" + LEAD)
            self.reply(d, 2, 20, sent_by="pane:" + LEAD, message=4)
            self.reply(d, 3, 30)
            self.reply(d, 4, 500, sent_by="pane:" + LEAD)
        self.document("--session", "api")
        self.assertEqual(self.err, "", "with no cutoff, no turn is from before")
        (self.root / "messages-since").write_text("%d\n" % (T + 100))
        self.document("--session", "api")
        self.assertIn(" 2 turns from before", self.err)
        self.entries(OTHER, LEAD, args=["--session", "api"])
        self.assertIn(" 1 turn from before", self.err)
        self.document()
        self.assertEqual(self.err, "", "only a channel leaves them out")


class OldTurns(Case):
    """Turns from before roost kept prompts: T + 1000 is when it began to."""

    def setUp(self):
        super().setUp()
        self.log = self.root.parent / "log.jsonl"
        self.rows = []
        (self.root / "messages-since").write_text("%d\n" % (T + 1000))

    def old(self, d, n, sent, replied, prompt="old ask", reply="old answer", sender="pane:" + LEAD, harness="claude"):
        """A turn with its files, and with its rows in the transcript."""
        self.reply(d, n, replied, reply, sent_by=sender)
        os.utime(str(d / "replies" / ("%06d.sent_by" % n)), (T + sent + 0.75,) * 2)
        os.utime(str(d / "replies" / ("%06d" % n)), (T + replied + 0.25,) * 2)
        (d / "harness").write_text(harness + "\n")
        (d / "transcript").write_text("%s\n" % self.log)
        for kind, at, text in (("user", sent + 0.7, prompt), ("assistant", replied, reply)):
            stamp = datetime.datetime.fromtimestamp(T + at, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")
            self.rows.append({"type": kind, "timestamp": stamp[:-3] + "Z", "message": {"content": text}})
        self.log.write_text("".join(json.dumps(row) + "\n" for row in self.rows))

    def shown(self, *ends, **kw):
        """[(text, source or turn)] with the transcripts allowed."""
        args = ["--transcripts"] + kw.pop("args", [])
        return [(e["text"], e.get("source", e.get("turn"))) for e in self.entries(*ends, args=args, **kw)]

    def opened(self, run):
        """How often `run` opened the transcript, by whatever way."""
        calls = []
        plain = os.open
        with mock.patch.object(os, "open", lambda path, *a, **kw: (calls.append(str(path)), plain(path, *a, **kw))[1]):
            run()
        return calls.count(str(self.log))

    LOST = [(None, "none"), ("old answer", 1)]
    FOUND = [("old ask", "transcript"), ("old answer", 1)]

    def test_an_old_turn_in_full(self):
        self.old(self.record(), 1, 10, 60, prompt="caf\u00e9?")
        lead = {"id": LEAD, "nick": None, "label": None, "session": None}
        work = {"id": WORK, "nick": None, "label": None, "session": None}
        message = {"kind": "message", "id": ONE + "/7/p1", "at": T + 10, "from": lead, "to": work,
                   "text": "caf\u00e9?", "source": "transcript", "bytes": 6, "truncated": False, "queued": False,
                   "reply": ONE + "/7/t1", "link": "exact"}
        reply = {"kind": "reply", "id": ONE + "/7/t1", "at": T + 60, "from": work, "to": lead, "text": "old answer",
                 "turn": 1, "outcome": None, "answers": ONE + "/7/p1", "link": "exact"}
        self.assertEqual(self.entries(args=["--transcripts"]), [message, reply])
        # Not allowed to look: the same entry, and nothing about the text.
        self.assertEqual(self.entries(), [dict(message, text=None, source="none", bytes=None), reply])

    def test_a_prompt_that_is_not_in_the_transcript_still_has_its_entry(self):
        d = self.record()
        self.old(d, 1, 10, 60)
        for field, value in (("harness", "opencode"), ("harness", ""), ("transcript", "/no/such/file"), ("transcript", "")):
            before = (d / field).read_text()
            (d / field).write_text(value + "\n")
            self.assertEqual(self.shown(), self.LOST, (field, value))
            (d / field).write_text(before)
        self.assertEqual(self.shown(), self.FOUND)
        (d / "harness").unlink()
        self.assertEqual(self.shown(), self.LOST)

    def test_after_clear_another_conversation_shows_nothing(self):
        d = self.record()
        self.old(d, 1, 10, 60, reply="Done.")
        self.rows.clear()
        self.old(self.record(ONE + "/9", OTHER), 1, 61, 62, prompt="a private prompt", reply="Done.")
        self.assertEqual(self.shown(), [(None, "none"), ("Done.", 1)])

    def test_the_cutoff(self):
        # A turn since then lost its message when it was sent. It can be from
        # a time when the person had turned saving off.
        self.old(self.record(), 1, 990, 1000)
        self.assertEqual(self.opened(lambda: self.assertEqual(self.shown(), [])), 0)
        (self.root / "messages-since").write_text("%d\n" % (T + 1001))
        self.assertEqual(self.shown(), self.FOUND)
        for damage in ("", "soon\n"):
            (self.root / "messages-since").write_text(damage)
            self.assertEqual(self.opened(lambda: self.assertEqual(self.shown(), [])), 0)
        (self.root / "messages-since").unlink()
        self.assertEqual(self.opened(lambda: self.assertEqual(self.shown(), [])), 0)

    def test_ninety_days(self):
        self.old(self.record(), 1, 10, 60)
        self.assertEqual(self.shown(now=T + 90 * 86400), self.FOUND)
        late = T + 90 * 86400 + 61
        self.assertEqual(self.opened(lambda: self.assertEqual(self.shown(now=late), self.LOST)), 0)
        # A person who keeps records for a shorter time.
        self.assertEqual(self.shown(args=["--minutes", "60"]), self.LOST)

    def test_the_option_for_one_receiver(self):
        self.old(self.record(), 1, 10, 60)
        self.old(self.record(TWO + "/7", OTHER), 1, 110, 160, prompt="old ask 2", reply="old answer 2")
        both = self.FOUND + [("old ask 2", "transcript"), ("old answer 2", 1)]
        self.assertEqual(self.shown(LEAD), both)
        # By its ID as well: a restored pane has its old turns under another number.
        for refused in (ONE + "/7", WORK):
            self.assertEqual(self.shown(LEAD, args=["--no-transcript", refused]), self.LOST + both[2:])
        every = ["--no-transcript", ONE + "/7", "--no-transcript", OTHER]
        self.assertEqual(self.opened(lambda: self.shown(LEAD, args=every)), 0)

    def test_a_turn_with_a_message_is_not_an_old_one(self):
        d = self.record()
        self.old(d, 1, 10, 60)
        (d / "replies/000001.message").write_text("4")
        self.assertEqual(self.shown(), [])
        # Nobody sent this one, or nobody knows who.
        (d / "replies/000001.message").unlink()
        (d / "replies/000001.sent_by").write_text("")
        self.assertEqual(self.shown(), [])
        (d / "replies/000001.sent_by").unlink()
        self.assertEqual(self.shown(), [])

    def test_a_turn_that_has_not_ended_is_not_shown(self):
        d = self.record()
        self.old(d, 1, 10, 60)
        (d / "replies/000001").unlink()
        self.assertEqual(self.shown(), [])

    def test_a_new_message_does_not_take_an_old_reply(self):
        d = self.record()
        self.old(d, 1, 10, 60)
        self.message(d, 1, 2000, text="new", after=0)
        self.assertEqual([(e["id"].rsplit("/")[-1], e["reply"] and e["reply"].rsplit("/")[-1], e["link"])
                          for e in self.entries() if e["kind"] == "message"],
                         [("p1", "t1", "exact"), ("m1", None, "none")])

    def test_one_reading_for_each_transcript(self):
        first, second = self.record(), self.record(TWO + "/2")
        for n in range(1, 6):
            self.old(first, n, n * 100, n * 100 + 50, prompt="a%d" % n, reply="re a%d" % n)
            self.old(second, n, n * 100 + 20, n * 100 + 70, prompt="b%d" % n, reply="re b%d" % n)
        shown = []
        self.assertEqual(self.opened(lambda: shown.extend(self.shown())), 1)
        self.assertEqual(shown[:4], [("a1", "transcript"), ("b1", "transcript"), ("re a1", 1), ("re b1", 1)])
        self.assertEqual(len([s for s in shown if s[1] == "transcript"]), 10)

    def test_only_what_is_shown_is_looked_up(self):
        d = self.record()
        self.old(d, 1, 10, 60)
        self.message(d, 1, 2000, text="new", after=1)
        self.assertEqual(self.opened(lambda: self.assertEqual(self.shown(args=["--limit", "1"]), [("new", "saved")])), 0)
        self.assertEqual(self.shown(args=["--limit", "2"]), self.FOUND + [("new", "saved")])

    def test_the_list_counts_old_turns_and_opens_no_transcript(self):
        d = self.record()
        self.old(d, 1, 10, 60)
        self.old(d, 2, 110, 160, reply="")
        self.old(self.record(ONE + "/8", OTHER), 1, 110, 160, reply="")
        found = []
        self.assertEqual(self.opened(lambda: found.extend(self.document("--transcripts")["threads"])), 0)
        self.assertEqual([(t["messages"], t["last_at"], t["last_text"]) for t in found],
                         [(1, T + 160, None), (2, T + 160, "old answer")])
        # It did not look, so it cannot say that the prompt was not kept.
        self.run_reader()
        self.assertIn("no saved text", self.out.decode().splitlines()[0])

    def test_the_place_of_an_old_turn(self):
        # Three turns in one second, the files in any order, and the first
        # message after them with a clock that was set back.
        d = self.record()
        for n in (1, 2, 3):
            self.old(d, n, 900, 900 - n, prompt="ask %d" % n, reply="answer %d" % n)
        self.message(d, 1, 895, text="new", after=3, turn=True)
        self.reply(d, 4, 1100, "re new", message=1)
        want = ["ask 1", "answer 1", "ask 2", "answer 2", "ask 3", "answer 3", "new", "re new"]
        ids = [e["id"].rsplit("/")[-1] for e in self.entries()]
        self.assertEqual(ids, ["p1", "t1", "p2", "t2", "p3", "t3", "m1", "t4"])
        self.assertEqual([e["text"] for e in self.entries() if e["kind"] == "reply"], want[1::2])
        plain = reader.listing
        for seed in range(10):
            dice = random.Random(seed)
            with mock.patch.object(reader, "listing", lambda path: dice.sample(plain(path), len(plain(path)))):
                self.assertEqual([e["id"].rsplit("/")[-1] for e in self.entries()], ids)

    def test_a_channel_shows_no_old_turn(self):
        d = self.record()
        self.old(d, 1, 10, 60)
        self.message(d, 1, 2000, text="new", after=1)
        self.assertEqual(self.opened(lambda: self.assertEqual(
            self.shown(args=["--session", "api"]), [("new", "saved")])), 0)
        self.assertIn(" 1 turn from before", self.err)

    def test_a_pane_from_before_stable_ids(self):
        # Every server has a pane 5. Two of them are not one end of a thread.
        for boot, name, at in ((ONE, "one", 10), (TWO, "two", 110)):
            self.old(self.record(boot + "/5", None), 1, at, at + 50, sender="human", prompt=name, reply="re " + name)
        self.assertEqual([t["messages"] for t in self.document()["threads"]], [1, 1])
        self.assertEqual(self.document()["threads"][0]["ends"][1], {"id": None, "nick": None, "label": "%5"})
        for sure in ("known", "maybe"):
            doc = self.document("--transcripts", "--end", sure, "pane", TWO + "/5", "%5")
            self.assertEqual([e["text"] for e in doc["entries"]], ["two", "re two"])
        # A live pane with neither an ID nor a record is no label either.
        self.message(self.record(TWO + "/7"), 1, 2000, sender="%5", text="label")
        self.assertEqual(self.document("--end", "known", "pane", TWO + "/6", "%5")["entries"], [])

    def test_a_closed_pane_with_an_id_and_no_messages_is_there(self):
        self.record(ONE + "/5", OTHER)
        self.assertEqual(self.document("--end", "maybe", "pane", ONE + "/5", "%5")["entries"], [])
        self.assertIn("no messages for '%5'", self.err)

    def test_a_label_that_only_an_old_turn_has(self):
        self.old(self.record(), 1, 10, 60, sender="coordinator")
        doc = self.document("--transcripts", "--end", "maybe", "label", "coordinator", "coordinator")
        self.assertEqual(doc["entries"][0]["from"]["label"], "coordinator")

    def test_for_a_person(self):
        d = self.record()
        self.old(d, 1, 10, 60, prompt="old \x1b[31mask")
        self.old(d, 2, 110, 160, sender="human")
        self.rows[2]["message"]["content"] = ""
        self.log.write_text("".join(json.dumps(row) + "\n" for row in self.rows))
        self.run_reader("--transcripts", "--end", "known", "id", WORK, WORK)
        lines = self.out.decode().splitlines()
        self.assertRegex(lines[0], "^%s \u2192 %s   .*   from transcript$" % (LEAD, WORK))
        self.assertEqual(lines[1], "  old [31mask")
        self.assertRegex(lines[2], "   turn 1$")
        self.assertRegex(lines[4], "^human \u2192 %s   .*   prompt not kept$" % WORK)


class Printed(Case):
    """The form for a person. tests/test-thread.sh has the rest of it."""

    def setUp(self):
        super().setUp()
        self.addCleanup(time.tzset)
        utc = mock.patch.dict(os.environ, TZ="UTC")
        utc.start()
        self.addCleanup(utc.stop)
        time.tzset()

    def printed(self, *args, **kw):
        self.assertEqual(self.run_reader(*args, **kw), 0, self.err)
        return self.out.decode("utf-8")

    def test_a_thread(self):
        self.fixture()

        def at(seconds):
            return time.strftime("%H:%M", time.gmtime(T + seconds))

        text = self.printed("--end", "known", "id", LEAD, "x", "--end", "known", "id", WORK, "x",
                            "--limit", "3", now=T + 300)
        self.assertEqual(text.splitlines()[:7], [
            "swift-otter \u2192 brave-heron   " + at(100), "  Run the tests.", "  All of them.",
            "swift-otter \u2192 brave-heron   " + at(110) + "   answer not known", "  Also check the docs.",
            "brave-heron   " + at(200) + "   turn 2", "  All 12 tests pass."])

    def test_another_day_shows_its_date(self):
        self.message(self.record(), 1, 0)
        head = self.printed("--end", "known", "id", WORK, "x", now=T + 3 * 86400).splitlines()[0]
        self.assertTrue(head.endswith(time.strftime("   %Y-%m-%d %H:%M", time.gmtime(T))), head)

    def test_an_ended_turn_and_a_cut_prompt(self):
        d = self.record()
        self.message(d, 1, 0, turn=True, extra="truncated 1\n", size=300000)
        self.reply(d, 1, 5, "", message=1, outcome="interrupted")
        self.message(d, 2, 10, after=1, turn=True)
        self.reply(d, 2, 15, "half an answer", message=2, outcome="died")
        lines = self.printed("--end", "known", "id", WORK, "x").splitlines()
        self.assertTrue(lines[0].endswith("   cut: 300000 bytes were sent"), lines[0])
        self.assertTrue(lines[2].endswith("   turn 1   interrupted"), lines[2])
        self.assertTrue(lines[5].endswith("   turn 2   died"), lines[5])
        self.assertEqual(lines[6], "  half an answer")


class Order(Case):
    def test_a_message_comes_before_every_reply_of_a_later_turn(self):
        # The file of a fast reply can be older than the message's own time:
        # roost writes the message only when it has seen the submit.
        d = self.record()
        self.message(d, 1, 10, text="ask", turn=True)
        self.reply(d, 1, 8, "fast", message=1)
        self.message(d, 2, 11, text="more", after=1, turn=True)
        self.reply(d, 2, 9, "faster", message=2)
        self.assertEqual(self.texts(), ["ask", "fast", "more", "faster"])
        self.assertEqual([e["at"] - T for e in self.entries()], [10, 8, 11, 9])

    def test_a_message_comes_after_the_replies_it_followed(self):
        # A coordinator that reads a reply and sends the next prompt at once.
        # Each prompt, and the reply to it, is in the same second.
        d = self.record()
        for n in range(1, 4):
            self.message(d, n, 10, text="ask %d" % n, after=n - 1, turn=True)
            self.reply(d, n, 10, "answer %d" % n, message=n)
        self.message(d, 4, 10, text="queued 1", after=3, state="working")
        self.message(d, 5, 10, text="queued 2", after=3, state="working")
        self.assertEqual(self.texts(), ["ask 1", "answer 1", "ask 2", "answer 2", "ask 3", "answer 3",
                                        "queued 1", "queued 2"])
        self.assertEqual(self.texts(args=["--limit", "3"]), ["ask 3", "answer 3", "queued 1", "queued 2"])

    def test_a_reply_that_was_filed_late_still_comes_first(self):
        # A turn that SessionEnd ended has its number before it has its file.
        d = self.record()
        self.message(d, 1, 5, text="ask", turn=True)
        self.reply(d, 1, 11, "late file", message=1)
        self.message(d, 2, 10, text="more", after=1, turn=True)
        self.assertEqual(self.texts(), ["ask", "late file", "more"])

    def test_a_later_reply_with_an_earlier_time(self):
        # The clock was set back, or the file was copied.
        d = self.record()
        for n, (asked, answered) in enumerate(((10, 12), (13, 3), (14, 15)), 1):
            self.message(d, n, asked, text="ask %d" % n, after=n - 1, turn=True)
            self.reply(d, n, answered, "answer %d" % n, message=n)
        self.assertEqual(self.texts(), ["ask 1", "answer 1", "ask 2", "answer 2", "ask 3", "answer 3"])

    def test_two_directories_in_one_second_make_no_circle(self):
        # In each directory a reply comes before the next message. With
        # "messages come first" between the two, every entry would have to
        # come before itself.
        for where, name in ((ONE + "/7", "a"), (ONE + "/8", "b")):
            d = self.record(where)
            for n in (1, 2):
                self.message(d, n, 10, text="%s%d" % (name, n), after=n - 1, turn=True)
                self.reply(d, n, 10, "re %s%d" % (name, n), message=n)
        self.assertEqual(self.texts(), ["a1", "b1", "re a1", "re b1", "a2", "b2", "re a2", "re b2"])

    def test_the_order_is_one_order_whatever_the_files_say(self):
        # Times from a few seconds, in any order, over three directories.
        # Both rules must hold, and how the disk lists files must not matter.
        for seed in range(60):
            dice = random.Random(seed)
            shutil.rmtree(str(self.root))
            baseline = {}
            for pane in range(3):
                d = self.record("%s/%d" % (ONE, pane))
                turn = 0
                for n in range(1, 6):
                    queued = dice.random() < 0.3
                    self.message(d, n, dice.randrange(4), after=turn, state="working" if queued else "done",
                                 turn=not queued)
                    baseline["%s/%d/m%d" % (ONE, pane, n)] = turn
                    if not queued:
                        turn += 1
                        self.reply(d, turn, dice.randrange(4), message=n)
            ids = [e["id"] for e in self.entries()]
            for i, first in enumerate(ids):
                for second in ids[i + 1:]:
                    (one, a), (two, b) = first.rsplit("/", 1), second.rsplit("/", 1)
                    if one != two or a[0] == b[0]:
                        continue
                    if a[0] == "m":
                        self.assertGreater(int(b[1:]), baseline[first], (seed, first, second))
                    else:
                        self.assertLessEqual(int(a[1:]), baseline[second], (seed, first, second))
            plain = reader.listing
            with mock.patch.object(reader, "listing", lambda path: dice.sample(plain(path), len(plain(path)))):
                self.assertEqual([e["id"] for e in self.entries()], ids, seed)

    def test_those_rules_do_not_cross_directories(self):
        d = self.record()
        self.message(d, 1, 100, text="late", after=0)
        other = self.record(TWO + "/7")
        self.message(other, 1, 10, text="ask", turn=True)
        self.reply(other, 1, 20, "answer", message=1)
        self.assertEqual(self.texts(), ["ask", "answer", "late"])

    def test_messages_come_first_inside_one_second(self):
        self.message(self.record(ONE + "/3", LEAD), 1, 10, text="report", sender="pane:" + WORK, to=LEAD)
        d = self.record()
        self.message(d, 1, 5, text="ask", turn=True)
        self.reply(d, 1, 10, "answer", message=1)
        self.assertEqual(self.texts(), ["ask", "report", "answer"])

    def test_messages_come_first_also_after_a_long_history(self):
        d = self.record()
        self.message(d, 1, 5, text="ask", turn=True)
        self.reply(d, 1, 5, "answer", message=1)
        self.message(d, 2, 10, text="new", after=1)
        other = self.record(ONE + "/8")
        self.message(other, 1, 6, text="other", turn=True)
        self.reply(other, 1, 10, "other answer", message=1)
        self.assertEqual(self.texts(), ["ask", "answer", "other", "new", "other answer"])

    def test_the_limit_counts_messages_and_brings_their_replies(self):
        d = self.record()
        for n in range(1, 4):
            self.message(d, n, n * 10, text="m%d" % n, after=n - 1, turn=True)
            self.reply(d, n, n * 10 + 5, "r%d" % n, message=n)
        self.assertEqual(self.texts(args=["--limit", "1"]), ["m3", "r3"])
        self.assertEqual(self.texts(args=["--limit", "2"]), ["m2", "r2", "m3", "r3"])

    def test_fifty_by_default(self):
        d = self.record()
        for n in range(1, 61):
            self.message(d, n, n, text=str(n), state="working")
        self.assertEqual(self.texts(), [str(n) for n in range(11, 61)])
        self.assertEqual(self.document()["threads"][0]["messages"], 60)


class Files(Case):
    def test_an_expired_message_is_never_shown(self):
        d = self.record()
        self.message(d, 1, 0, text="marked", extra="expired 1\n")
        self.message(d, 2, -91 * 86400, text="old", after=5)
        self.message(d, 3, -89 * 86400, text="kept", after=9)
        stale = self.message(d, 4, 0, text="stale file", after=12)
        os.utime(str(stale), (T - 91 * 86400,) * 2)
        self.assertEqual(self.texts(), ["kept"])
        self.assertEqual(self.document()["threads"][0]["messages"], 1)
        self.assertEqual(self.texts(args=["--minutes", "1440"]), [])
        self.assertEqual(self.run_reader("--end", "maybe", "id", WORK, WORK, "--json", "--minutes", "1440"), 2)

    def test_the_reply_to_an_expired_message_goes_with_it(self):
        d = self.record()
        self.message(d, 1, 0, text="", extra="expired 1\n")
        self.reply(d, 1, 5, message=1)
        self.assertEqual(self.texts(), [])

    def test_a_body_cannot_expire_or_forge_a_message(self):
        self.message(self.record(), 1, 0, text="expired 1\nfrom human\n\nkept 0\n")
        entry = self.entries()[0]
        self.assertEqual((entry["text"], entry["from"]["id"]), ("expired 1\nfrom human\n\nkept 0\n", LEAD))

    def test_damage_is_skipped(self):
        good = self.record()
        self.message(good, 1, 0, text="good")
        whole = (good / "messages/000001").read_bytes()
        for n, data in enumerate((b"", b"schema 1\n", b"\xff\xfe\n\n", whole.replace(b"schema 1", b"schema 2"),
                                  whole.replace(b"after_turn 0", b"after_turn x"),
                                  whole.replace(b"after_turn 0\n", b""), whole.replace(b"at ", b"at 9999999999999")), 2):
            (good / "messages" / ("%06d" % n)).write_bytes(data)
        (good / "messages/000020").mkdir()
        os.mkfifo(str(good / "messages/000021"))
        (good / "messages/22").write_bytes(whole)
        (good / "messages/.tmp.abc123").write_bytes(whole)
        for name, schema in (("8", "2\n"), ("9", ""), ("10", "x\n")):
            bad = self.record(ONE + "/" + name)
            self.message(bad, 1, 0, text="bad")
            (bad / "schema").write_text(schema)
        self.message(self.record("not-a-boot/1"), 1, 0, text="bad")
        (self.root / "messages-since").write_text("1\n")
        (self.root / "events").mkdir()
        (good / "replies/000007.message").write_text("nonsense")
        self.assertEqual(self.texts(), ["good"])

    def test_a_half_character_at_the_cut_is_dropped(self):
        d = self.record()
        self.message(d, 1, 0, text="caf\u00e9".encode()[:-1], extra="truncated 1\n", size=900)
        entry = self.entries()[0]
        self.assertEqual((entry["text"], entry["truncated"], entry["bytes"]), ("caf", True, 900))

    def test_json_keeps_the_text_but_no_raw_control_byte(self):
        text = "\x1b[31m red \x7f \u009b \u202e tab\t caf\u00e9 \U0001f426"
        self.message(self.record(), 1, 0, text=text)
        self.assertEqual(self.texts(), [text])
        self.assertEqual([b for b in self.out if (b < 32 and b != 10) or b > 126], [])

    def test_a_pane_number_of_any_length(self):
        # #461: Python refuses to read a number of more than 4,300 digits.
        d = self.record()
        label = "%" + "7" * 5000
        self.message(d, 1, 0, sender="pane:" + label, text="far", state="working")
        self.message(d, 2, 5, text="near", after=8)
        self.assertEqual(self.texts(), ["far", "near"])
        self.assertEqual(self.entries()[0]["from"]["label"], label)
        self.reply(d, 1, 10, sent_by="pane:%" + "7" * 4050)
        (self.root / "messages-since").write_text("%d\n" % (T + 100))
        self.assertEqual(self.texts(), ["far", None, "answer", "near"])

    def test_a_reply_that_is_not_a_plain_file_is_no_reply(self):
        # #461: it was shown as an empty one, and `exact`.
        (self.root / "messages-since").write_text("%d\n" % (T + 10 ** 6))
        for n, make in enumerate((os.mkdir, os.mkfifo, lambda path: os.symlink(__file__, path))):
            d = self.record(ONE + "/%d" % n)
            self.message(d, 1, 0, turn=True)
            (d / "replies/000001.message").write_text("1")
            make(str(d / "replies/000001"))
            (d / "replies/000002.sent_by").write_text("human")
            make(str(d / "replies/000002"))
        self.assertEqual([(e["kind"], e["link"]) for e in self.entries()], [("message", "none")] * 3)

    def test_the_note_does_not_count_a_record_of_another_format(self):
        # #461
        (self.root / "messages-since").write_text("%d\n" % (T + 100))
        for name, schema in (("8", "1\n"), ("9", "2\n")):
            d = self.record(ONE + "/" + name)
            self.reply(d, 1, 10, sent_by="human")
            (d / "schema").write_text(schema)
        self.document("--session", "api")
        self.assertIn(" 1 turn from before", self.err)

    def test_no_records_at_all(self):
        shutil.rmtree(str(self.root))
        self.assertEqual(self.document()["threads"], [])

    def test_an_id_with_no_name_shows_no_nick(self):
        self.message(self.record(), 1, 0)
        self.assertEqual(self.entries()[0]["to"]["nick"], None)


def utc(clock):
    """Seconds of a time of day on the day of the transcript fixtures."""
    return datetime.datetime.fromisoformat("2026-12-30T%s+00:00" % clock).timestamp()


class Transcripts(unittest.TestCase):
    """One prompt out of a transcript: both checks, one match for each."""

    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.log = Path(scratch.name) / "log.jsonl"

    def find(self, sent, replied, reply, name="claude.jsonl", harness="claude"):
        path = name if isinstance(name, Path) else HERE / "fixtures/thread/old" / name
        return old.find_prompts(str(path), harness, [old.Turn(utc(sent), utc(replied), reply)])[0]

    def write(self, *rows):
        """A Claude transcript of ("user" or "assistant", time, text) rows."""
        self.log.write_text("".join(json.dumps({
            "type": kind, "timestamp": "2026-12-30T%sZ" % at, "message": {"content": text}}) + "\n"
            for kind, at, text in rows))
        return self.log

    def test_a_prompt_that_passes_both_checks(self):
        self.assertEqual(self.find("10:00:00.600", "10:00:30.200", "All 12 tests pass."),
                         "Run the tests.\nAll of them.")
        for name in ("codex.jsonl", "codex-paginated.jsonl"):
            self.assertEqual(self.find("11:00:00.700", "11:00:09.200", "No findings.", name, "codex"),
                             "Review the diff.", name)

    def test_the_window_of_the_prompt(self):
        log = self.write(("user", "12:00:10.000", "ask"), ("assistant", "12:01:00.000", "answer"))
        for sent, found in (("12:00:15.000", "ask"), ("12:00:15.001", None),
                            ("12:00:09.500", "ask"), ("12:00:09.499", None)):
            self.assertEqual(self.find(sent, "12:01:00.000", "answer", log), found, sent)

    def test_the_window_of_the_reply(self):
        log = self.write(("user", "12:00:10.000", "ask"), ("assistant", "12:01:00.000", "answer"))
        for replied, found in (("12:01:02.000", "ask"), ("12:01:02.001", None),
                               ("12:00:58.000", "ask"), ("12:00:57.999", None)):
            self.assertEqual(self.find("12:00:10.000", replied, "answer", log), found, replied)

    def test_the_reply_must_be_the_same_text(self):
        log = self.write(("user", "12:00:10.000", "ask"), ("assistant", "12:01:00.000", "answer\n"))
        # The hook's shell drops the last newline of a reply.
        self.assertEqual(self.find("12:00:10.000", "12:01:00.000", "answer", log), "ask")
        self.assertEqual(self.find("12:00:10.000", "12:01:00.000", "answer\n\n", log), "ask")
        for reply in ("answer two", "answe", "", "\n", "answer ", " answer", "\nanswer", "answer\t\n"):
            self.assertIsNone(self.find("12:00:10.000", "12:01:00.000", reply, log), reply)
        for text in ("answer ", " answer", "\nanswer"):
            log = self.write(("user", "12:00:10.000", "ask"), ("assistant", "12:01:00.000", text))
            self.assertIsNone(self.find("12:00:10.000", "12:01:00.000", "answer", log), text)

    def test_two_prompts_or_two_replies_are_no_match(self):
        log = self.write(("user", "12:00:10.000", "ask"), ("user", "12:00:10.100", "private"),
                         ("assistant", "12:01:00.000", "answer"))
        self.assertIsNone(self.find("12:00:10.200", "12:01:00.000", "answer", log))
        log = self.write(("user", "12:00:10.000", "ask"), ("assistant", "12:01:00.000", "answer"),
                         ("assistant", "12:01:01.000", "answer"))
        self.assertIsNone(self.find("12:00:10.200", "12:01:00.000", "answer", log))

    def test_a_second_prompt_just_after_the_send_is_no_match(self):
        # A person submits as `send` does. The sent text is the later row.
        for second, found in (("12:00:10.700", None), ("12:00:20.200", None), ("12:00:20.201", "private")):
            log = self.write(("user", "12:00:10.100", "private"), ("user", second, "sent"),
                             ("assistant", "12:01:00.000", "answer"))
            self.assertEqual(self.find("12:00:10.200", "12:01:00.000", "answer", log), found, second)
        # The only one, and too late to be the one that was sent.
        log = self.write(("user", "12:00:10.701", "private"), ("assistant", "12:01:00.000", "answer"))
        self.assertIsNone(self.find("12:00:10.200", "12:01:00.000", "answer", log))

    def waiting(self, sent, *rows):
        """What is found for a send at 12:00:10.2, with these rows after the
        prompt at 12:00:10.1 and before the reply at 12:01:00."""
        row = {"type": "user", "timestamp": "2026-12-30T12:00:10.100Z", "message": {"content": sent}}
        last = {"type": "assistant", "timestamp": "2026-12-30T12:01:00.000Z", "message": {"content": "answer"}}
        self.log.write_text("".join(json.dumps(r) + "\n" for r in (row,) + rows + (last,)))
        return self.find("12:00:10.200", "12:01:00.000", "answer", self.log)

    @staticmethod
    def enqueue(at, operation="enqueue", **content):
        return dict({"type": "queue-operation", "operation": operation, "timestamp": "2026-12-30T%sZ" % at}, **content)

    @staticmethod
    def attached(at, mode="prompt", **more):
        return dict({"type": "attachment", "timestamp": "2026-12-30T%sZ" % at, "attachment": {
            "type": "queued_command", "prompt": "waited", "commandMode": mode}}, **more)

    def test_a_prompt_that_waited_behind_a_persons_prompt(self):
        # The person's prompt started the turn, and the sent one waited. It
        # got into the turn at the next tool boundary, and never has a user row.
        tool = {"type": "assistant", "timestamp": "2026-12-30T12:00:10.150Z", "message": {"content": [
            {"type": "tool_use", "id": "toolu_2", "name": "Bash", "input": {"command": "sleep 30"}}]}}
        self.assertIsNone(self.waiting("private", tool, self.enqueue("12:00:10.180", content="sent"),
                                       self.attached("12:00:40.000")))

    def test_either_row_of_a_waiting_prompt_is_a_second_one(self):
        for row in (self.enqueue("12:00:10.300", content="sent"), self.attached("12:00:15.000"),
                    self.enqueue("12:00:20.200", content="sent"), self.attached("12:00:20.200"),
                    # These cannot say what they are.
                    self.enqueue("12:00:10.300"), self.enqueue("12:00:10.300", content=""),
                    self.enqueue("12:00:10.300", content=None),
                    # A prompt can start like the end of a background task.
                    self.enqueue("12:00:10.300", content="<task-notification> is a tag. What does it do?")):
            self.assertIsNone(self.waiting("private", row), row)
        # Alone near the send, it is not the prompt: that one is a user row.
        for row in (self.enqueue("12:00:10.100", content="waited"), self.attached("12:00:10.100")):
            self.log.write_text(json.dumps(row) + "\n" + json.dumps({"type": "assistant", "message": {
                "content": "answer"}, "timestamp": "2026-12-30T12:01:00.000Z"}) + "\n")
            self.assertIsNone(self.find("12:00:10.200", "12:01:00.000", "answer", self.log), row)

    def test_a_waiting_row_that_is_no_second_prompt(self):
        for rows in ([self.attached("12:00:10.400", "task-notification")],
                     # The queue gives a prompt back, or drops it.
                     [self.enqueue("12:00:10.300", operation=word) for word in ("dequeue", "remove", "popAll")],
                     [self.attached("12:00:10.400", isSidechain=True)],
                     # Another attachment, which has one of the words, and damage.
                     [dict(self.attached("12:00:10.400"), attachment={"type": "reminder", "role": "user"}),
                      dict(self.attached("12:00:10.400"), attachment=["queued_command"])],
                     # It waited, but not near the send.
                     [self.enqueue("12:00:20.201", content="later"), self.attached("12:00:40.000")]):
            self.assertEqual(self.waiting("sent", *rows), "sent", rows)

    def test_codex_a_waiting_prompt_has_its_row_when_it_is_used(self):
        def find(harness, second, replied="12:00:30.000"):
            rows = (("user_message", "12:00:10.100", "private"), ("agent_message", replied, "answer"),
                    ("user_message", second, "sent"))
            if harness == "claude":
                self.write(*(("user" if kind == "user_message" else "assistant", at, text) for kind, at, text in rows))
            else:
                self.log.write_text("".join(json.dumps({
                    "type": "event_msg", "timestamp": "2026-12-30T%sZ" % at, "payload": {"type": kind, "message": text}})
                    + "\n" for kind, at, text in rows))
            return self.find("12:00:10.200", replied, "answer", self.log, harness)
        # Used after the reply, and in the middle of the turn.
        for second in ("12:00:30.500", "12:00:35.000", "12:00:22.000"):
            self.assertIsNone(find("codex", second), second)
            # Claude Code said so at the submit, with another row.
            self.assertEqual(find("claude", second), "private", second)
        # The next prompt, which did not wait.
        for second in ("12:00:36.000", "12:00:35.001"):
            self.assertEqual(find("codex", second), "private", second)
        # A short turn does not make the window shorter.
        self.assertIsNone(find("codex", "12:00:20.200", replied="12:00:11.000"))
        self.assertEqual(find("codex", "12:00:20.201", replied="12:00:11.000"), "private")

    def test_a_reply_above_the_prompt_is_no_match(self):
        # A short turn: the answer to the prompt before this one is near too.
        ask, answer = ("user", "12:00:10.000", "ask"), ("assistant", "12:00:10.000", "Done.")
        self.assertIsNone(self.find("12:00:10.200", "12:00:10.500", "Done.", self.write(answer, ask)))
        self.assertEqual(self.find("12:00:10.200", "12:00:10.500", "Done.", self.write(ask, answer)), "ask")

    def test_after_clear_a_private_prompt_with_the_same_reply(self):
        # The record names the new transcript, and the turn was in the old one.
        log = self.write(("user", "12:00:12.000", "private"), ("assistant", "12:00:13.000", "Done."))
        self.assertIsNone(self.find("12:00:10.000", "12:00:11.500", "Done.", log))

    def test_text_that_was_typed_during_the_turn(self):
        self.assertIsNone(self.find("10:00:25.000", "10:00:30.200", "another answer"))
        self.assertNotIn("private", self.find("10:00:00.600", "10:00:30.200", "All 12 tests pass."))

    def test_rows_that_nobody_sent_are_no_prompts(self):
        # Ten such rows are in the second before this prompt.
        self.assertEqual(self.find("10:10:00.300", "10:10:05.100", "Seen."), "Look at this.")
        # And with no prompt among them, none of them stands in for one.
        rows = [line for line in (HERE / "fixtures/thread/old/claude.jsonl").read_text().splitlines()
                if "Look at this." not in line]
        self.log.write_text("\n".join(rows) + "\n")
        self.assertIsNone(self.find("10:10:00.300", "10:10:05.100", "Seen.", self.log))

    def test_codex_rows_that_nobody_sent(self):
        for name in ("codex.jsonl", "codex-paginated.jsonl"):
            rows = [line for line in (HERE / "fixtures/thread/old" / name).read_text().splitlines()
                    if "user_message" not in line and "UserMessage" not in line]
            self.log.write_text("\n".join(rows) + "\n")
            self.assertIsNone(self.find("11:00:00.700", "11:00:09.200", "No findings.", self.log, "codex"), name)

    def test_bad_lines_do_not_hide_the_good_ones(self):
        self.assertEqual(self.find("10:20:00.100", "10:20:03.100", "Done."), "Say done.")
        good = self.write(("user", "12:00:10.000", "ask"), ("assistant", "12:01:00.000", "answer")).read_bytes()
        bad = [b"\xff\xfe \"user\"", b'{"type":"user"}', b'{"type":"user","message":{"content":7}}',
               b'{"type":"user","message":{"content":[1,{"type":"text","text":2}]},"timestamp":"2026-12-30T12:00:10.000Z"}',
               b'{"type":"user","message":{"content":"no zone"},"timestamp":"2026-12-30T12:00:10.000"}',
               b'{"type":"user","message":{"content":"no time"},"timestamp":"yesterZ"}',
               b"[" * 100000 + b'"user"', b'{"type":"assistant","mess']
        self.log.write_bytes(b"\n".join(bad[:-1]) + b"\n" + good + bad[-1])
        self.assertEqual(self.find("12:00:10.000", "12:01:00.000", "answer", self.log), "ask")
        self.log.write_bytes(b'{"type":"event_msg","payload":[]}\n{"type":"event_msg","payload":'
                             b'{"type":"item_completed","item":[]}}\n{"type":"event_msg","payload":'
                             b'{"type":"user_message","message":null}}\n')
        self.assertIsNone(self.find("12:00:10.000", "12:01:00.000", "answer", self.log, "codex"))

    def test_a_large_file_is_not_read(self):
        log = self.write(("user", "12:00:10.000", "ask"), ("assistant", "12:01:00.000", "answer"))
        os.truncate(str(log), old.LARGEST)
        self.assertEqual(self.find("12:00:10.000", "12:01:00.000", "answer", log), "ask")
        os.truncate(str(log), old.LARGEST + 1)
        self.assertIsNone(self.find("12:00:10.000", "12:01:00.000", "answer", log))

    def test_files_and_harnesses_that_cannot_be_read(self):
        args = ("10:00:00.600", "10:00:30.200", "All 12 tests pass.")
        self.assertIsNone(self.find(*args, name="no-such-file"))
        self.assertIsNone(self.find(*args, name=self.log.parent))
        fifo = self.log.parent / "fifo"
        os.mkfifo(str(fifo))
        self.assertIsNone(self.find(*args, name=fifo))
        for harness in ("opencode", "agy", ""):
            self.assertIsNone(self.find(*args, harness=harness))

    def test_many_turns_in_one_reading(self):
        turns = [old.Turn(utc("10:20:00.100"), utc("10:20:03.100"), "Done."),
                 old.Turn(utc("10:15:00.000"), utc("10:15:03.000"), "Done."),
                 old.Turn(utc("10:00:00.600"), utc("10:00:30.200"), "All 12 tests pass.")]
        with mock.patch.object(old.os, "open", wraps=os.open) as opened:
            found = old.find_prompts(str(HERE / "fixtures/thread/old/claude.jsonl"), "claude", turns)
        self.assertEqual(found, ["Say done.", None, "Run the tests.\nAll of them."])
        self.assertEqual(opened.call_count, 1)


if __name__ == "__main__":
    unittest.main()
