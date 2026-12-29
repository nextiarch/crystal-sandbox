# Copyright 2026 Next Innovation Architecture, LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""The real worker-bridge and worker-runner, joined by folders on this machine as the shared mounts join them."""
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
BRIDGE = ROOT / "control" / "worker-bridge.py"
RUNNER = ROOT / "worker" / "worker-runner.py"
WAIT = 20  # seconds; more than the bridge waits for a runner that isn't there


@unittest.skipIf(os.name == "nt", "both programs run only in Linux sandboxes")
class BridgeAndRunner(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.requests, self.results, self.record, self.project = (Path(folder.name, n) for n in ("requests", "results", "record", "project"))
        for path in (self.requests, self.results, self.record, self.project):
            path.mkdir()
        self.next_id = 0
        self.bridge = self.start(BRIDGE, self.requests, self.results, self.record, stdin=subprocess.PIPE)

    def start(self, program, *arguments, **options):
        process = subprocess.Popen([sys.executable, "-I", "-B", str(program), *map(str, arguments)],
                                   stdout=subprocess.PIPE, text=True, **options)
        self.addCleanup(self.stop, process)
        return process

    @staticmethod
    def stop(process):
        process.kill()
        process.wait()
        for stream in (process.stdin, process.stdout):
            if stream:
                stream.close()

    def start_runner(self):
        runner = self.start(RUNNER, self.requests, self.results, self.project)
        self.assertIn("Ready.", runner.stdout.readline())
        return runner

    def send(self, message):
        self.bridge.stdin.write(json.dumps(message) + "\n")
        self.bridge.stdin.flush()

    def ask(self, method, params=None):
        self.next_id += 1
        self.send({"jsonrpc": "2.0", "id": self.next_id, "method": method, "params": params or {}})
        answer = json.loads(self.bridge.stdout.readline())
        self.assertEqual(answer["id"], self.next_id)
        return answer

    def tool(self, name, **arguments):
        result = self.ask("tools/call", {"name": name, "arguments": arguments})["result"]
        return result["content"][0]["text"], result["isError"]

    def until(self, condition):
        end = time.monotonic() + WAIT
        while not condition():
            self.assertLess(time.monotonic(), end, "timed out")
            time.sleep(0.05)

    def recorded(self):
        return [json.loads(line) for file in sorted(self.record.iterdir()) for line in file.read_text().splitlines()]

    def test_records_each_call_and_its_end(self):
        self.start_runner()
        self.tool("worker_run", command="echo secret-free; exit 3", timeout=9)
        self.tool("worker_write", path="a.txt", content="one\ntwo\n")
        self.tool("worker_read", path="a.txt")
        run, run_end, write, write_end, read, read_end = self.recorded()
        self.assertEqual((run["event"], run["tool"], run["arguments"]),
                         ("called", "worker_run", {"command": "echo secret-free; exit 3", "timeout": 9}))
        self.assertEqual((run_end["event"], run_end["id"], run_end["failed"]), ("ended", run["id"], True))
        self.assertIn("exit code 3", run_end["answer"])
        self.assertEqual(write["arguments"], {"path": "a.txt", "content": "one\ntwo\n"})
        self.assertEqual((write_end["id"], write_end["failed"]), (write["id"], False))
        self.assertEqual(read["tool"], "worker_read")
        self.assertNotIn("answer", read_end)
        self.assertRegex(run["time"], r"^\d{4}-\d\d-\d\dT[\d:.]+\+00:00$")

    def test_records_a_call_before_the_worker_can_see_it(self):
        self.next_id += 1
        self.send({"jsonrpc": "2.0", "id": self.next_id, "method": "tools/call",
                   "params": {"name": "worker_run", "arguments": {"command": "true"}}})
        self.until(lambda: list(self.requests.glob("*.json")))
        self.assertEqual([r["event"] for r in self.recorded()], ["called"])
        self.assertEqual(self.recorded()[0]["id"], next(self.requests.glob("*.json")).stem)

    def test_does_not_send_a_call_that_it_cannot_record(self):
        self.start_runner()
        self.record.rmdir()
        text, failed = self.tool("worker_run", command="touch ran")
        self.assertTrue(failed)
        self.assertIn("could not be recorded", text)
        self.assertEqual(list(self.requests.iterdir()), [])
        self.assertFalse((self.project / "ran").exists())

    def test_offers_exactly_three_tools(self):
        tools = self.ask("tools/list")["result"]["tools"]
        self.assertEqual([t["name"] for t in tools], ["worker_run", "worker_read", "worker_write"])

    def test_unknown_method_and_tool_are_errors(self):
        self.assertEqual(self.ask("no/such")["error"]["code"], -32601)
        text, failed = self.tool("no_such_tool")
        self.assertTrue(failed)
        self.assertIn("unknown tool", text)
        self.assertEqual(list(self.requests.iterdir()), [])

    def test_runs_a_command_in_the_project(self):
        self.start_runner()
        text, failed = self.tool("worker_run", command="pwd; echo problem >&2")
        self.assertFalse(failed)
        self.assertEqual(text, f"[exit code 0]\n{os.path.realpath(self.project)}\nproblem\n")

    def test_reports_a_failing_command(self):
        self.start_runner()
        text, failed = self.tool("worker_run", command="exit 3")
        self.assertTrue(failed)
        self.assertIn("exit code 3", text)

    def test_stops_a_command_at_its_timeout(self):
        self.start_runner()
        text, failed = self.tool("worker_run", command="sleep 60", timeout=1)
        self.assertTrue(failed)
        self.assertIn("timed out after 1 s", text)

    def test_cuts_long_output_but_keeps_both_ends(self):
        self.start_runner()
        text, _ = self.tool("worker_run", command="echo first; head -c 100000 /dev/zero | tr '\\0' x; echo last")
        self.assertIn("first", text)
        self.assertIn("last", text)
        self.assertIn("bytes omitted", text)
        self.assertLess(len(text), 31_000)

    def test_writes_reads_and_replaces(self):
        self.start_runner()
        self.assertFalse(self.tool("worker_write", path="a/b.txt", content="one\ntwo\nthree\n")[1])
        self.assertEqual((self.project / "a" / "b.txt").read_text(), "one\ntwo\nthree\n")
        self.assertEqual(self.tool("worker_read", path="a/b.txt", offset=2, limit=1)[0], "[lines 2-2 of 3]\ntwo\n")
        self.assertFalse(self.tool("worker_write", path="a/b.txt", old_text="two", new_text="2")[1])
        self.assertEqual((self.project / "a" / "b.txt").read_text(), "one\n2\nthree\n")

    def test_a_replacement_that_is_not_unique_changes_nothing(self):
        self.start_runner()
        file = self.project / "f.txt"
        file.write_text("x x")
        text, failed = self.tool("worker_write", path="f.txt", old_text="x", new_text="y")
        self.assertTrue(failed)
        self.assertIn("occurs 2 times", text)
        self.assertEqual(file.read_text(), "x x")

    def test_cancelling_stops_the_command(self):
        self.start_runner()
        self.send({"jsonrpc": "2.0", "id": "c", "method": "tools/call", "params": {
            "name": "worker_run", "arguments": {"command": "echo $$ > pid; exec sleep 60"}}})
        pid_file = self.project / "pid"
        self.until(lambda: pid_file.exists() and pid_file.read_text().strip())
        pid = int(pid_file.read_text())
        self.send({"jsonrpc": "2.0", "method": "notifications/cancelled", "params": {"requestId": "c"}})

        def gone():
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return True
            return False
        self.until(gone)
        self.until(lambda: not list(self.requests.iterdir()) and not list(self.results.iterdir()))

    def test_says_so_when_no_runner_answers(self):
        text, failed = self.tool("worker_run", command="true")
        self.assertTrue(failed)
        self.assertIn("didn't pick up the request", text)
        self.assertEqual(list(self.requests.iterdir()), [])

    def test_a_request_left_from_before_a_restart_is_not_run(self):
        (self.requests / "old.json").write_text(json.dumps(
            {"tool": "worker_run", "arguments": {"command": "touch ran"}}))
        self.start_runner()
        self.until(lambda: (self.results / "old.json").exists())
        self.assertIn("restarted", json.loads((self.results / "old.json").read_text())["text"])
        self.assertFalse((self.project / "ran").exists())

    def answer_with(self, make):
        """Stand where a hostile worker would: answer the next request by calling make(result path)."""
        self.send({"jsonrpc": "2.0", "id": "h", "method": "tools/call", "params": {
            "name": "worker_run", "arguments": {"command": "true"}}})
        self.until(lambda: list(self.requests.glob("*.json")))
        make(self.results / next(self.requests.glob("*.json")).name)
        return json.loads(self.bridge.stdout.readline())["result"]

    def test_refuses_a_link_as_a_result(self):
        secret = self.project / "secret.json"
        secret.write_text(json.dumps({"text": "secret", "failed": False}))
        result = self.answer_with(lambda path: path.symlink_to(secret))
        self.assertTrue(result["isError"])
        self.assertNotIn("secret", result["content"][0]["text"].replace("secret.json", ""))

    def test_refuses_a_result_that_is_too_large(self):
        def make(path):
            temp = path.with_suffix(".tmp")
            temp.write_text(json.dumps({"text": "x" * 2_000_001, "failed": False}))
            temp.replace(path)
        result = self.answer_with(make)
        self.assertTrue(result["isError"])
        self.assertIn("isn't a normal result file", result["content"][0]["text"])


@unittest.skipIf(os.name == "nt", "worker-runner runs only in Linux sandboxes")
class NewPaths(unittest.TestCase):
    """Control can miss a path it looked for before it was created, unless the path arrives by rename."""
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.project = Path(folder.name)
        spec = importlib.util.spec_from_file_location("worker_runner", RUNNER)
        self.runner = importlib.util.module_from_spec(spec)
        with mock.patch.object(sys, "argv", ["worker-runner", "requests", "results", folder.name]):
            spec.loader.exec_module(self.runner)

    def test_new_folders_and_files_arrive_by_rename(self):
        arrived = []
        rename = os.rename

        def record(source, target):
            self.assertFalse(os.path.lexists(target), f"{target} was created directly")
            arrived.append(os.path.relpath(target, self.project))
            rename(source, target)
        with mock.patch.object(os, "rename", record):
            self.runner.write("1", {"path": "a/b/c.txt", "content": "text"})
        self.assertEqual(arrived, ["a", "a/b", "a/b/c.txt"])
        self.assertEqual((self.project / "a/b/c.txt").read_text(), "text")
        self.assertEqual(sorted(p.name for p in self.project.rglob("*")), ["a", "b", "c.txt"])

    def test_an_existing_file_is_changed_in_place(self):
        file, link = self.project / "run.sh", self.project / "link"
        file.write_text("old")
        file.chmod(0o755)
        link.symlink_to(file)
        before = file.stat()
        self.runner.write("1", {"path": "link", "content": "new"})
        self.assertEqual(file.read_text(), "new")
        self.assertTrue(link.is_symlink())
        self.assertEqual((file.stat().st_ino, file.stat().st_mode), (before.st_ino, before.st_mode))

    def test_a_failed_rename_leaves_nothing_behind(self):
        for path in "new.txt", "folder/new.txt":
            with mock.patch.object(os, "rename", side_effect=PermissionError), self.assertRaises(PermissionError):
                self.runner.write("1", {"path": path, "content": "text"})
            self.assertEqual(list(self.project.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
