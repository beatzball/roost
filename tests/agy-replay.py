"""Replay title events in the client pane. Line numbers count hooks too."""
import array
import fcntl
import json
import os
import shutil
import subprocess
import termios
import time
from pathlib import Path

fixtures = Path("tests/fixtures/agy")
home = Path(os.environ["ROOST_TEST_SOCKDIR"]) / "home"
assert home == Path.home()
settings = home / ".gemini/antigravity-cli/settings.json"
wiring = Path(os.environ["ROOST_WIRING_DIR"]) / "agy/settings.json"
script = Path("adapters/agy/roost-agy-title").resolve()


def check(ok, label):
    print("  PASS:" if ok else "  FAIL:", label, flush=True)


def tmux(*args):
    return subprocess.check_output(["tmux", "-S", os.environ["ROOST_SOCKET"], *args], text=True).rstrip()


def run(data, **env):
    return subprocess.check_output([script], input=data, env={**os.environ, **env}, timeout=5)


check(not settings.exists() and json.loads(wiring.read_text()) ==
      {"title": {"enabled": True, "command": "'" + str(script).replace("'", "'\\''") + "'"}},
      "apply writes only title in the checkout wiring")
settings.write_text(json.dumps({"title": {"command": "cat"}}))
raw = b'{ "agent_state": "initializing" }\n'
check(run(raw) == raw, "personal title receives identical bytes")
check(run(raw, TMUX="/tmp/other,1,0") == b"", "outside roost skips personal command")
settings.write_text(json.dumps({"title": {"enabled": False, "command": "echo hidden"}}))
check(run(raw) == b"", "disabled title stays silent")
settings.write_text(json.dumps({"title": {"command": "exit 7"}}))
check(run(raw) == b"" and run(b"{") == b"", "broken command and malformed input exit quietly")
settings.unlink()

# Each range starts on an events.jsonl line. Count hooks too, even though
# only status reaches the client. The resumed capture has no log, so its
# initial idle is silent and the stop after working has no answer to file.
cases = {
    "background-command": {9: "working", 22: "held", 26: "working", 30: "done"},
    "escape": {7: "working", 16: "idle"},
    "long-command": {9: "working", 23: "done"},
    "permission-approved": {9: "working", 15: "blocked", 18: "working", 26: "done"},
    "permission-denied": {9: "working", 13: "blocked", 15: "working", 16: "idle"},
    "plain-then-tool": {15: "working", 20: "done", 24: "working", 36: "done"},
    "question-answered": {9: "working", 15: "blocked", 17: "working", 25: "done"},
    "question-open": {7: "working", 15: "blocked"},
    "resumed": {12: "working", 16: "error"},
    "shared-server-client": {6: "working", 14: "done"},
    "start-error": {2: "working", 4: "error"},
    "subagent-permission": {5: "working", 28: "blocked", 34: "held"},
    "subagent": {5: "working", 32: "held", 44: "working", 48: "held", 53: "done"},
}
# Last visible step_index at each boundary. The parent's early answer
# precedes the system notification and final answer. Never splice in a child.
prefixes = {
    "long-command": {13: 1, 16: 2, 23: 3},
    "permission-approved": {15: 1, 22: 2, 26: 3},
    "permission-denied": {13: 1, 16: 2},
    "question-answered": {15: 1, 21: 2, 25: 3},
    "question-open": {15: 1},
    "shared-server-client": {14: 3},
    "plain-then-tool": {15: 0, 20: 1, 24: 2, 31: 4, 36: 5},
    "background-command": {9: 0, 15: 1, 18: 2, 22: 3, 26: 4, 30: 5},
    "subagent": {5: 0, 22: 2, 32: 3, 44: 4, 53: 5},
    "subagent-permission": {5: 0, 22: 2, 33: 3},
}


def recording(name, suffix):
    return list(map(json.loads, (fixtures / f"{name}.{suffix}.jsonl").read_text().splitlines()))


def fresh_pane():
    target = tmux("new-window", "-dP", "-F", "#{pane_id}", "ENV= exec /bin/sh")
    os.environ["TMUX_PANE"] = target
    return target


def replay(name, changes):
    os.environ["ROOST_AGY_PID"] = str(int(os.environ["ROOST_AGY_PID"]) + 1)
    pane = fresh_pane()
    log = home / (name + ".jsonl")
    source = "shared-server-hooks" if name == "shared-server-client" else name
    rows = [] if name in ("resumed", "start-error") else recording(source, "transcript")
    if name in ("escape", "permission-denied", "start-error"):
        tmux("set-option", "-p", "-t", pane, "@roost-reply", "old")
    expected = ""
    failures = []
    for line, event in enumerate(recording(name, "events"), 1):
        if event["event"] != "status":
            continue
        payload = event["payload"]
        payload.update(transcript_path=str(log), cwd=str(home))
        expected = changes.get(line, expected)
        # Holds and open dialogs are the points where the reader can see
        # an intermediate result. The shared server emitted no client hooks.
        limit = 0
        for first, step in prefixes.get(name, {}).items():
            if line >= first:
                limit = step
        if expected in ("idle", "done") and name not in prefixes:
            limit = len(rows) - 1
        if rows:
            log.write_text("".join(json.dumps(row) + "\n" for row in rows[:limit+1]))
        data = json.dumps(payload).encode()
        output = run(data)
        badge, hold, reply, harness = tmux("display-message", "-p", "-t", pane,
            "#{@agent_state}|#{@roost-background}|#{@roost-reply}|#{@roost-harness}").split("|", 3)
        want = "working" if expected == "held" else expected
        if expected == "held" and (reply or not hold):
            failures.append((line, "early release", hold, reply[:40]))
        if output or badge != want:
            failures.append((line, expected, badge, hold, output[:50]))
        if expected == "done" and (hold or reply != rows[limit]["content"]):
            failures.append((line, "reply", reply[:45]))
        if expected in ("idle", "error") and reply:
            failures.append((line, "stale reply"))
    check(not failures, name if not failures else f"{name} {failures[:2]}")
    if name == "shared-server-client":
        status = json.loads(subprocess.check_output(["bin/roost", "status", "--json"]))
        check(harness == "agy" and payload["conversation_id"] in json.dumps(status)
              and str(log) in json.dumps(status), "shared client identity in status")



for name, changes in cases.items():
    replay(name, changes)

# A delayed reader enters first. Wait for the pipe to drain one byte before
# delivering the newer event, keeping the older process waiting for EOF.

pane = os.environ["TMUX_PANE"]
log = home / "overlap.jsonl"
payload = recording("long-command", "events")[-1]["payload"]
payload.update(cwd=str(home), transcript_path=str(log))
log.write_text(json.dumps({"source": "MODEL", "type": "PLANNER_RESPONSE",
                           "status": "DONE", "content": "Would you like tea?"}) + "\n")


def send(state, **env):
    return run(json.dumps(dict(payload, agent_state=state)).encode(), **env)


def badge():
    return tmux("display-message", "-p", "-t", pane, "#{@agent_state}")


# No release for a resumed chat before it works, even with a readable
# answer on disk. A fresh prompt after that answer must cut it off.
os.environ["ROOST_AGY_PID"] = str(int(os.environ["ROOST_AGY_PID"]) + 1)
send("idle")
check(not badge(), "startup idle clears the previous client without completing a turn")
with log.open("a") as out:
    out.write(json.dumps({"type": "USER_INPUT", "source": "USER_EXPLICIT"}) + "\n")
send("working")
send("idle")
check(badge() == "error", "new prompt invalidates the old planner answer")
log.write_text(log.read_text().splitlines()[0] + "\n")
# Background work wakes the agent with no new prompt. If every attempt then
# fails to connect, the answer from before the wake is still the last model
# entry. A retry that works writes a newer one.
answer = log.read_text()
failures = [line for line in recording("network-error", "transcript")
            if line["type"] == "ERROR_MESSAGE"]
log.write_text(answer + "".join(json.dumps(line) + "\n" for line in failures))
send("working")
send("idle")
check(badge() == "error", "a failed wake does not reuse the answer before it")
with log.open("a") as out:
    out.write(json.dumps({"source": "MODEL", "type": "PLANNER_RESPONSE",
                          "status": "DONE", "content": "Recovered."}) + "\n")
send("working")
send("idle")
check(badge() == "done", "a retry that works is a finished turn")
log.write_text("".join(json.dumps(line) + "\n"
                       for line in recording("network-error", "transcript")))
send("working")
send("idle")
check(badge() == "error", "a network error in the middle of a turn")
log.write_text(answer)
send("working")
reader, writer = os.pipe()
os.write(writer, b"{")
old = subprocess.Popen([script], stdin=reader, stdout=subprocess.PIPE)
available = array.array("i", [1])
deadline = time.monotonic() + 2
while time.monotonic() < deadline:
    fcntl.ioctl(reader, termios.FIONREAD, available)
    if not available[0]:
        break
    time.sleep(0.01)
run(json.dumps(dict(payload, tool_confirmation_pending=True)).encode())
os.write(writer, json.dumps(payload).encode()[1:])
os.close(writer)
os.close(reader)
old.communicate(timeout=5)
check(not available[0] and old.returncode == 0 and badge() == "blocked", "late idle cannot overwrite confirmation")
send("idle")
check(badge() == "asking" and tmux("show-options", "-pqv", "-t", pane, "@roost-reply") ==
      "Would you like tea?", "dialog to question uses the stop hook")

# Restrict PATH in the adapter only. The fixture driver still has Python.
tools = home / "tools"
tools.mkdir()
commands = """
    bash sh jq tmux env dirname basename cat tr awk sed cut head tail date ps
    readlink uname id mkdir mktemp mv rm wc grep sort chmod stat cksum printf
    sleep perl od dd xargs touch ln ls expr find
"""
for command in commands.split():
    target = shutil.which(command)
    if target:
        (tools / command).symlink_to(target)
assert shutil.which("python3", path=str(tools)) is None
# Observe the order at the sink boundary. A single final snapshot alone
# would still be green if wait-done could see done before read had the answer.
trace = home / "tmux.trace"
(tools / "tmux").unlink()
(tools / "tmux").write_text("""#!/bin/sh
printf '%s\\n' "$*" >> "$TRACE"
exec "$REAL_TMUX" "$@"
""")
(tools / "tmux").chmod(0o755)
os.environ.update(TRACE=str(trace), REAL_TMUX=shutil.which("tmux"))
log.write_text(json.dumps({"source": "MODEL", "type": "PLANNER_RESPONSE",
                           "status": "DONE", "content": "without python"}) + "\n")
send("working", PATH=str(tools))
send("idle", PATH=str(tools))
writes = trace.read_text().splitlines() if trace.exists() else []
published = next((i for i, cmd in enumerate(writes) if "@roost-reply without python" in cmd), -1)
finished = next((i for i, cmd in enumerate(writes) if "@agent_state done" in cmd), -1)
check(0 <= published < finished, "reply precedes done")
check(badge() == "done" and tmux("show-options", "-pqv", "-t", pane, "@roost-reply") ==
      "without python", "reply without python3")
send("working")
send("error")
check(badge() == "error" and not tmux("show-options", "-pqv", "-t", pane, "@roost-reply"),
      "explicit error clears previous reply")


# Public consumers see the turn number and outcome, even when a second
# prompt finishes within the same second as the interruption.
os.environ["ROOST_RECORD_DIR"] = str(home / "records")


def cli(*args):
    return subprocess.run(["bin/roost", *args], capture_output=True, text=True, timeout=8)


def current():
    return next(row for row in json.loads(cli("status", "--json").stdout)["panes"]
                if row["id"] == pane)


def finish_turn(text):
    log.write_text(json.dumps({"source": "MODEL", "type": "PLANNER_RESPONSE",
                               "status": "DONE", "content": text}) + "\n")
    send("working")
    send("idle")


for name in ("escape", "permission-denied"):
    pane = fresh_pane()
    send("working")
    log.write_text((fixtures / f"{name}.transcript.jsonl").read_text())
    send("idle")
    check(cli("wait-done", pane, "2").returncode == 5, f"{name} interrupts wait-done")
    finish_turn("next answer")
    second = cli("read", "--turn", "2", pane)
    check(cli("wait-done", "--turn", "1", pane, "2").returncode == 5 and
          second.returncode == 0 and second.stdout.strip() == "next answer",
          f"{name} reserves turn one for the interruption")


original_id = payload["conversation_id"]
other_id = recording("escape", "events")[-1]["payload"]["conversation_id"]
assert original_id != other_id
for owner in ("conversation", "client"):
    for busy in (False, True):
        pane = fresh_pane()
        finish_turn("prior answer")
        if busy:
            send("working")
        if owner == "client":
            os.environ["ROOST_AGY_PID"] = str(int(os.environ["ROOST_AGY_PID"]) + 1)
        else:
            payload["conversation_id"] = other_id
        send("idle")
        visible = json.loads(cli("read", "--json", pane).stdout)
        saved = cli("read", "--turn", "1", pane)
        cleared = current()["state"] is None and visible["source"] == "screen"
        finish_turn("new answer")
        second = cli("read", "--turn", "2", pane)
        check(cleared and saved.returncode == 0 and saved.stdout.strip() == "prior answer"
              and second.returncode == 0 and second.stdout.strip() == "new answer",
              f"new {owner} retires {'busy' if busy else 'finished'} badge and keeps both turns")
        payload["conversation_id"] = original_id


for outcome in ("working", "error"):
    pane = fresh_pane()
    send("working")
    run(json.dumps(dict(payload, agent_state="idle", task_count=1)).encode())
    held = current()["background"]
    send(outcome)
    options = tmux("show-options", "-p", "-t", pane)
    check(held == 1 and current()["background"] is None and badge() == outcome
          and "@roost-background" not in options, f"{outcome} retires the hold")
