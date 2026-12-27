"""Replays of foreground boundaries and receipts from the loopback probes."""
import datetime
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

module = Path(__file__).resolve().parents[1] / "scripts/lib/roost-interrupt.py"
spec = importlib.util.spec_from_file_location("interrupt", module)
interrupt = importlib.util.module_from_spec(spec)
spec.loader.exec_module(interrupt)


class Turn(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.log = Path(scratch.name) / "turn.jsonl"
        self.now = datetime.datetime.now(datetime.timezone.utc)

    def append(self, kind, **data):
        with self.log.open("a") as f:
            print(json.dumps(dict(type=kind, sessionId="id", timestamp=self.now.isoformat(), **data)), file=f)

    def state(self, harness="claude"):
        return interrupt.transcript(str(self.log), harness, "id")

    def prompt(self, key):
        self.append("user", uuid=key, promptId=key, message={"content": "work"})

    def marker(self, key):
        self.append("user", uuid="marker", promptId=key, rowSource="harness",
                    message={"content": [{"type": "text", "text": "[Request interrupted by user]"}]})

    def test_compaction_closes_the_previous_admission(self):
        for trigger in ("manual", "auto"):
            self.prompt("B")
            self.append("system", subtype="compact_boundary", compactMetadata={"trigger": trigger})
            self.assertNotEqual(self.state()[0], "running")
            self.append("user", promptId="B" if trigger == "auto" else "summary",
                        isCompactSummary=True, message={"content": "continuation"})
            self.assertNotEqual(self.state()[0], "running")
        self.prompt("C")
        self.assertEqual(self.state(), ("running", "C"))

    def test_local_result_and_model_skill(self):
        self.prompt("B")
        for text in ("<bash-input>sleep 6</bash-input>", "<bash-stdout>done</bash-stdout>",
                     "<command-name>/compact</command-name>", "<local-command-stdout>done</local-command-stdout>"):
            self.append("user", rowSource="local", promptId="local", message={"content": text})
            self.assertNotEqual(self.state()[0], "running")
        self.append("user", origin={"kind": "human"}, turnOrigin="human", promptId="skill",
                    message={"content": "<command-name>/fixture</command-name>"})
        self.append("user", rowSource="local", promptId="skill", isMeta=True,
                    message={"content": [{"type": "text", "text": "skill body"}]})
        self.assertEqual(self.state(), ("running", "skill"))

    def test_missing_prompt_id_never_uses_uuid_or_predecessor(self):
        self.prompt("B")
        self.append("user", uuid="C", message={"content": "new"})
        self.assertEqual(self.state(), ("unknown", ""))

    def test_delayed_receipt(self):
        self.prompt("B")
        self.prompt("C")
        self.marker("B")
        self.assertNotEqual(self.state()[0], "stopped")
        self.marker("C")
        self.assertEqual(self.state(), ("stopped", "C"))

    def test_unbound_receipt(self):
        self.prompt("C")
        self.marker(None)
        self.assertNotEqual(self.state()[0], "stopped")

    def test_open_question_among_tools(self):
        self.prompt("C")
        self.append("assistant", message={"stop_reason": "tool_use", "content": [
            {"type": "tool_use", "id": "Q", "name": "AskUserQuestion"},
            {"type": "tool_use", "id": "a", "name": "Bash"}]})
        self.append("user", message={"content": [{"type": "tool_result", "tool_use_id": "a"}]})
        self.assertEqual(self.state()[0], "tool")
        self.append("user", message={"content": [{"type": "tool_result", "tool_use_id": "Q"}]})
        self.assertEqual(self.state(), ("running", "C"))

    def test_parallel_calls(self):
        self.prompt("C")
        self.append("assistant", message={"stop_reason": "tool_use", "content": [
            {"type": "tool_use", "id": k, "name": "Bash"} for k in ("a", "b")]})
        self.assertEqual(self.state(), ("running", "C"))
        for k in ("b", "a"):
            self.append("user", message={"content": [{"type": "tool_result", "tool_use_id": k}]})
            self.assertEqual(self.state(), ("running", "C"))
        self.append("api-request")
        self.assertEqual(self.state(), ("running", "C"))
        self.append("assistant", message={"stop_reason": "end_turn"})
        self.assertEqual(self.state()[0], "ended")

    def test_codex_running_tool_and_request(self):
        self.append("session_meta", payload={"id": "id"})
        for event in ("task_started", "exec_command_begin", "exec_command_end", "request_user_input"):
            self.append("event_msg", payload={"type": event, "turn_id": "C", "call_id": "job"})
            self.assertEqual(self.state("codex")[0], "tool" if event == "request_user_input" else "running")


if __name__ == "__main__":
    unittest.main()
