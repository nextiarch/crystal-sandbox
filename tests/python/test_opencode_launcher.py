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

"""Tests what the launcher of OpenCode decides. tests/opencode runs it with the real OpenCode."""
import importlib.machinery
import importlib.util
import json
import pathlib
import tempfile
import unittest

PATH = pathlib.Path(__file__).resolve().parents[2] / "harnesses" / "opencode" / "launcher"
loader = importlib.machinery.SourceFileLoader("opencode_launcher", str(PATH))
launcher = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(launcher)

WANTED = {"shell": "/usr/bin/false", "policies": [{"action": "tool.use", "resource": "*", "effect": "deny"}], "permissions": [{}]}


def document(info, path=launcher.MANAGED):
    return {"type": "document", "path": path, "info": info}


class Options(unittest.TestCase):
    def test_accepts_only_sessions(self):
        for arguments in ([], ["-c"], ["--continue"], ["--session", "ses_1aB"], ["-s", "ses_1aB"], ["--version"]):
            self.assertEqual(launcher.options(arguments), arguments)

    def test_refuses_the_rest(self):
        for arguments in (["--auto"], ["-c", "--auto"], ["run", "x"], ["--server", "http://x"], ["--session", "../x"], ["--session"],
                          ["-s", "ses_1", "--auto"], ["plugin", "add"], ["/project/x"]):
            self.assertIsNone(launcher.options(arguments), arguments)


class Environment(unittest.TestCase):
    def test_clears_what_changes_the_settings(self):
        env = launcher.environment({"HOME": "/h", "HTTPS_PROXY": "p", "OPENCODE_CONFIG_CONTENT": "x", "OPENCODE_CONFIG_DIR": "/h", "BUN_OPTIONS": "x",
                                    "LD_PRELOAD": "x", "XDG_CONFIG_HOME": "x", "NODE_OPTIONS": "x"})
        self.assertEqual(env, {"HOME": "/h", "HTTPS_PROXY": "p", "OPENCODE_CONFIG_DIR": launcher.CONFIG, "OPENCODE_CONFIG_PROJECT_DISABLE": "1",
                               "OPENCODE_DISABLE_AUTOUPDATE": "1", "ANTHROPIC_API_KEY": "proxy-managed"})


class Difference(unittest.TestCase):
    def test_accepts_the_file_in_two_documents(self):
        entries = [document({"policies": WANTED["policies"]}), document({k: v for k, v in WANTED.items() if k != "policies"}), {"type": "directory"}]
        self.assertIsNone(launcher.difference(WANTED, entries))

    def test_finds_what_is_missing_changed_or_added(self):
        for info in ({}, {**WANTED, "policies": []}, {**WANTED, "shell": "/bin/sh"}, {**WANTED, "username": "x"}):
            self.assertIsNotNone(launcher.difference(WANTED, [document(info)]))

    def test_refuses_another_source(self):
        for path in ("/home/agent/.config/opencode/opencode.json", None):
            self.assertIn("also loaded", launcher.difference(WANTED, [document(WANTED), document({}, path)]))

    def test_refuses_an_answer_of_another_form(self):
        self.assertIsNotNone(launcher.difference(WANTED, {"error": "x"}))


class ManagedFile(unittest.TestCase):
    def test_refuses_a_file_without_a_lock(self):
        # Without the file's own check, an empty one would equal what an OpenCode without a lock has loaded.
        before = launcher.MANAGED
        self.addCleanup(setattr, launcher, "MANAGED", before)
        with tempfile.TemporaryDirectory() as folder:
            launcher.MANAGED = str(pathlib.Path(folder) / "opencode.json")
            self.assertIn("can't be read", launcher.check({}))
            for content in ([], {}, {"policies": []}, {"policies": WANTED["policies"]}):
                pathlib.Path(launcher.MANAGED).write_text(json.dumps(content), encoding="utf-8")
                self.assertIn("has no policies", launcher.check({}))


if __name__ == "__main__":
    unittest.main()
