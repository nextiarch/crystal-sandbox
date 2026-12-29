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

"""host_environment.py as control runs it: with shared files, a terminal for the question, and hooks as separate programs."""
import json
import os
try:
    import pty
except ImportError:      # Windows, where these tests are skipped
    pty = None
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PROGRAM = ROOT / "harnesses" / "claude" / "host_environment.py"
START = "python3 -I ~/.claude/hooks/start.py"
WINDOWS = "D:\\Profiles\\someone\\.claude"


class Case(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.shared, self.home = Path(folder.name, "shared"), Path(folder.name, "home")
        self.shared.mkdir()
        self.home.mkdir()
        self.config = Path(folder.name, "config.json")
        self.config.write_text(json.dumps({"folder": WINDOWS, "share": []}))
        self.claude = self.home / ".claude"

    def put(self, path, text):
        file = self.shared / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text)

    def settings(self, hooks, **more):
        self.put("settings.json", json.dumps({"hooks": hooks, **more}))

    def one(self, command, event="SessionStart", matcher="", **more):
        self.settings({event: [{"matcher": matcher, "hooks": [{"type": "command", "command": command, **more}]}]})

    def command(self, *arguments):
        return [sys.executable, "-I", "-B", str(PROGRAM), *arguments]

    def load(self, answer=None):
        """What load says. With an answer it gets a terminal and types it; without, it has none."""
        arguments = self.command("load", str(self.shared), str(self.config))
        environment = {**os.environ, "HOME": str(self.home)}
        if answer is None:
            done = subprocess.run(arguments, stdin=subprocess.DEVNULL, capture_output=True, text=True, env=environment)
        else:
            main, terminal = pty.openpty()
            os.write(main, answer.encode() + b"\n")
            done = subprocess.run(arguments, stdin=terminal, capture_output=True, text=True, env=environment, timeout=30)
            os.close(main)
            os.close(terminal)
        self.assertEqual((done.returncode, done.stdout), (0, ""), done.stderr)
        return done.stderr

    def fire(self, event, **payload):
        done = subprocess.run(self.command("hook", event), input=json.dumps(payload), capture_output=True, text=True,
                              env={**os.environ, "HOME": str(self.home)})
        return done.returncode, json.loads(done.stdout) if done.stdout else {}, done.stderr

    def prompt(self):
        """What the user is told at a prompt, where control also copies what changed."""
        done = subprocess.run(self.command("hook", "UserPromptSubmit", str(self.shared), str(self.config)), input="{}",
                              capture_output=True, text=True, env={**os.environ, "HOME": str(self.home)})
        self.assertEqual(done.returncode, 0, done.stderr)
        return json.loads(done.stdout).get("systemMessage", "") if done.stdout else ""

    def context(self, event="SessionStart", **payload):
        return self.fire(event, **payload)[1].get("hookSpecificOutput", {}).get("additionalContext")


@unittest.skipIf(os.name == "nt", "runs only in control, which is Linux")
class Folders(Case):
    def test_brings_folders_and_instructions_and_keeps_what_the_sandbox_has(self):
        self.claude.mkdir()
        (self.claude / "CLAUDE.md").write_text("the sandbox's own")
        (self.claude / "settings.json").write_text("{}")
        for path in "CLAUDE.md", "rules/a.md", "agents/deep/b.md", "output-styles/c.md", ".credentials.json", "projects/x.jsonl", "settings.json":
            self.put(path, "{}")
        self.assertEqual(self.load(), "")
        found = sorted(str(p.relative_to(self.claude)) for p in self.claude.rglob("*") if p.is_file())
        self.assertEqual(found, ["CLAUDE.md", "agents/deep/b.md", "output-styles/c.md", "rules/a.md", "rules/host-CLAUDE.md", "settings.json"])
        self.assertEqual((self.claude / "CLAUDE.md").read_text(), "the sandbox's own")

    def test_follows_changes_and_removals(self):
        self.put("CLAUDE.md", "one")
        self.put("rules/a.md", "a")
        self.load()
        self.put("CLAUDE.md", "two")
        self.put("rules/b.md", "b")
        (self.shared / "rules/a.md").unlink()
        self.load()
        self.assertEqual({p.name: p.read_text() for p in (self.claude / "rules").iterdir()}, {"host-CLAUDE.md": "two", "b.md": "b"})

    def test_keeps_the_last_copy_of_a_file_it_cannot_read(self):
        # A dangling link stands in for a mount whose file was replaced on the machine: it is there, and reading it fails.
        self.put("CLAUDE.md", "one")
        self.put("rules/a.md", "a")
        self.put("hooks/start.py", "print('hello')")
        self.one(START)
        self.load("yes")
        for name in "CLAUDE.md", "settings.json":
            (self.shared / name).unlink()
            (self.shared / name).symlink_to("nowhere")
        said = self.load()
        self.assertIn("Your CLAUDE.md on your machine can't be read", said)
        self.assertIn("Your settings.json on your machine can't be read", said)
        self.assertEqual((self.claude / "rules/host-CLAUDE.md").read_text(), "one")
        self.assertEqual(self.context(), "hello")


    def test_keeps_the_accepted_hooks_when_a_script_or_folder_cannot_be_read(self):
        # A link to itself fails with an error other than "not found", as a stale mount does.
        self.put("hooks/start.py", "print('hello')")
        self.put("rules/a.md", "a")
        self.one(START)
        self.load("yes")
        for path in "hooks/start.py", "rules/a.md":
            (self.shared / path).unlink()
        (self.shared / "rules").rmdir()
        (self.shared / "rules").symlink_to("rules")
        (self.shared / "hooks/start.py").symlink_to("start.py")
        said = self.load("yes")
        self.assertIn("Your start.py on your machine can't be read", said)
        self.assertIn("Your rules folder could not be copied", said)
        self.assertEqual((self.claude / "rules/a.md").read_text(), "a")
        self.assertEqual(self.context(), "hello")


@unittest.skipIf(os.name == "nt", "runs only in control, which is Linux")
class Accepting(Case):
    def setUp(self):
        super().setUp()
        self.put("hooks/start.py", "from other import word\nprint(word)".replace(
            "from other", "import sys, pathlib; sys.path.insert(0, str(pathlib.Path(__file__).parent))\nfrom other"))
        self.put("hooks/other.py", "word = 'one'")
        self.one(START)

    def test_asks_once_and_not_again_while_nothing_changes(self):
        said = self.load("yes")
        for part in "on SessionStart: python3 -I hooks/start.py", "new script: hooks/other.py", "Type yes":
            self.assertIn(part, said)
        self.assertEqual(self.context(), "one")
        self.assertEqual(self.load("no"), "")
        self.assertEqual(self.load(), "")

    def test_a_change_runs_only_after_it_is_accepted_and_is_asked_about_once(self):
        self.load("yes")
        self.put("hooks/other.py", "word = 'two'")
        self.assertEqual(self.context(), "one")
        self.assertIn("The hooks you accepted before are used", self.load("no"))
        self.assertEqual(self.context(), "one")
        said = self.load("yes")
        self.assertIn("changed script: hooks/other.py", said)
        self.assertNotIn("script: hooks/start.py", said)
        self.assertEqual(self.context(), "two")
        self.assertEqual(self.load("no"), "")

    def test_a_changed_command_is_asked_about(self):
        self.load("yes")
        self.one(START + " --loud")
        self.assertIn("start.py --loud", self.load("no"))

    def test_anything_but_yes_refuses(self):
        for answer in "", "y", "YES", "no":
            self.load(answer)
            self.assertIsNone(self.context())

    def test_without_a_terminal_it_accepts_nothing(self):
        self.assertIn("Nobody can answer", self.load())
        self.assertIsNone(self.context())

    def test_removed_hooks_go_without_asking(self):
        self.load("yes")
        self.settings({})
        self.assertEqual(self.load(), "")
        self.assertIsNone(self.context())

    def test_settings_that_are_not_json_keep_the_accepted_hooks(self):
        self.load("yes")
        self.put("settings.json", "{ private-text")
        said = self.load()
        self.assertIn("isn't valid JSON", said)
        self.assertNotIn("private-text", said)
        self.assertEqual(self.context(), "one")

    def test_a_control_character_does_not_reach_the_terminal(self):
        self.one(START + " a\x1b[2Jb")
        self.assertNotIn("\x1b", self.load("no"))


@unittest.skipIf(os.name == "nt", "runs only in control, which is Linux")
class Refreshing(Case):
    def test_copies_what_changed_and_says_so_once(self):
        for name in "rules", "agents", "commands", "hooks":
            (self.shared / name).mkdir()          # as setup makes them
        self.put("CLAUDE.md", "one")
        self.load()
        self.assertEqual(self.prompt(), "")
        self.put("agents/a.md", "agent")
        self.put("commands/deep/c.md", "command")
        self.put("CLAUDE.md", "two")
        self.assertIn("Copied from your Claude folder on your machine: CLAUDE.md, agents, commands.", self.prompt())
        self.assertEqual(self.prompt(), "")
        self.assertEqual((self.claude / "agents/a.md").read_text(), "agent")
        self.assertEqual((self.claude / "commands/deep/c.md").read_text(), "command")
        self.assertEqual((self.claude / "rules/host-CLAUDE.md").read_text(), "two")

    def test_a_removed_rule_goes_and_the_instructions_stay(self):
        self.put("CLAUDE.md", "mine")
        self.put("rules/a.md", "a")
        self.load()
        (self.shared / "rules/a.md").unlink()
        self.assertIn("your machine: rules.", self.prompt())
        self.assertEqual({p.name: p.read_text() for p in (self.claude / "rules").iterdir()}, {"host-CLAUDE.md": "mine"})

    def test_a_changed_hook_waits_for_yes_and_is_mentioned_once(self):
        self.put("hooks/start.py", "print('one')")
        self.one(START)
        self.load("yes")
        self.put("hooks/start.py", "print('two')")
        self.assertIn("only after you accept them", self.prompt())
        self.assertEqual(self.prompt(), "")
        self.assertEqual(self.context(), "one")
        self.load("yes")
        self.assertEqual((self.context(), self.prompt()), ("two", ""))

    def test_the_first_hook_waits_too(self):
        self.load()
        self.put("hooks/start.py", "print('one')")
        self.one(START)
        self.assertIn("only after you accept them", self.prompt())
        self.assertIsNone(self.context())

    def test_does_not_mention_hooks_that_were_refused_at_the_start(self):
        self.put("hooks/start.py", "print('one')")
        self.one(START)
        self.load("no")
        self.assertEqual(self.prompt(), "")

    def test_removed_hooks_stop_at_once(self):
        self.put("hooks/start.py", "print('one')")
        self.one(START)
        self.load("yes")
        self.settings({})
        self.assertIn("were removed", self.prompt())
        self.assertIsNone(self.context())
        self.assertEqual(self.prompt(), "")

    def test_what_cannot_be_read_changes_nothing_and_the_hooks_still_run(self):
        self.put("hooks/say.py", "print('still here')")
        self.put("rules/a.md", "a")
        self.one("python3 ~/.claude/hooks/say.py", "UserPromptSubmit")
        self.load("yes")
        (self.shared / "rules/a.md").unlink()
        (self.shared / "rules").rmdir()
        (self.shared / "rules").symlink_to("rules")
        self.put("settings.json", "{ broken")
        self.assertEqual(self.prompt(), "")
        self.assertEqual((self.claude / "rules/a.md").read_text(), "a")
        self.config.unlink()
        self.assertEqual(self.prompt(), "")
        self.assertEqual(self.context("UserPromptSubmit"), "still here")

    def test_says_once_that_a_file_cannot_be_read(self):
        # A dangling link stands in for a file that a program replaced on the machine, as in Folders.
        self.put("CLAUDE.md", "one")
        self.put("hooks/start.py", "print('one')")
        self.one(START)
        self.load("yes")
        kept = (self.shared / "settings.json").read_text()
        for name in "settings.json", "CLAUDE.md":
            (self.shared / name).unlink()
            (self.shared / name).symlink_to("nowhere")
        said = self.prompt()
        for name in "settings.json", "CLAUDE.md":
            self.assertIn(f"Control can't read your {name} on your machine", said)
        self.assertIn("sbx stop", said)
        self.assertEqual((self.prompt(), self.context()), ("", "one"))
        for name, text in ("settings.json", kept), ("CLAUDE.md", "one"):
            (self.shared / name).unlink()
            self.put(name, text)
        self.assertEqual(self.prompt(), "")
        (self.shared / "settings.json").unlink()
        (self.shared / "settings.json").symlink_to("nowhere")
        self.assertIn("Control can't read your settings.json", self.prompt())

    def test_a_failing_hook_does_not_hide_the_note(self):
        self.put("hooks/bad.py", "raise SystemExit('broken')")
        (self.shared / "agents").mkdir()
        self.one("python3 ~/.claude/hooks/bad.py", "UserPromptSubmit")
        self.load("yes")
        self.put("agents/a.md", "x")
        said = self.prompt()
        self.assertIn("your machine: agents.", said)
        self.assertIn("broken", said)


@unittest.skipIf(os.name == "nt", "runs only in control, which is Linux")
class Plugins(Case):
    def setUp(self):
        super().setUp()
        self.market = self.home / ".local/state/host-environment/plugins"

    def skill(self, folder, name, text="hello"):
        self.put(f"{folder}/SKILL.md", f"---\nname: {name}\ndescription: x\n---\n{text}\n")

    def install(self, key, version="1.0.0", manifest=None, on=True):
        """A plugin as Claude Code installs it on Windows. Returns its folder in what is shared."""
        name, market = key.split("@")
        place = f"plugins/cache/{market}/{name}/{version}"
        file, options = self.shared / "plugins/installed_plugins.json", self.shared / "settings.json"
        installed = json.loads(file.read_text()) if file.is_file() else {"version": 2, "plugins": {}}
        installed["plugins"][key] = [{"scope": "user", "installPath": WINDOWS + "\\" + place.replace("/", "\\"), "version": version}]
        self.put("plugins/installed_plugins.json", json.dumps(installed))
        settings = json.loads(options.read_text()) if options.is_file() else {}
        settings.setdefault("enabledPlugins", {})[key] = on
        self.put("settings.json", json.dumps(settings))
        self.put(f"{place}/.claude-plugin/plugin.json", json.dumps({"name": name, **(manifest or {})}))
        return place

    def store(self, path, name, text="hello"):
        file = self.claude / "skills" / path / "SKILL.md"
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(f"---\nname: {name}\ndescription: x\n---\n{text}\n")

    def found(self):
        return sorted(f"{p.parts[-4]}:{p.parts[-2]}" for p in self.market.glob("plugins/*/skills/*/SKILL.md"))

    def own(self):
        return json.loads((self.claude / "settings.json").read_text())

    def test_brings_only_skills_and_turns_them_on(self):
        place = self.install("tools@market")
        self.skill(f"{place}/skills/alpha", "alpha")
        for path in "hooks/hooks.json", ".mcp.json", ".lsp.json", "agents/a.md", "commands/c.md", "skills/alpha/reference.md":
            self.put(f"{place}/{path}", "{}")
        self.claude.mkdir()
        (self.claude / "settings.json").write_text(json.dumps({"theme": "dark", "enabledPlugins": {"mine@other": False}}))
        self.assertEqual(self.load(), "")
        files = sorted(str(p.relative_to(self.market)) for p in self.market.rglob("*") if p.is_file())
        self.assertEqual(files, [".claude-plugin/marketplace.json", "plugins/tools/.claude-plugin/plugin.json",
                                 "plugins/tools/skills/alpha/SKILL.md", "plugins/tools/skills/alpha/reference.md"])
        self.assertEqual((self.market / "plugins/tools/skills/alpha/SKILL.md").read_text(), "---\nname: alpha\ndescription: x\n---\nhello\n")
        own = self.own()
        self.assertEqual((own["theme"], own["enabledPlugins"]), ("dark", {"mine@other": False, "tools@host": True}))
        self.assertEqual(own["extraKnownMarketplaces"]["host"]["source"], {"source": "directory", "path": str(self.market)})

    def test_follows_the_manifest_and_the_marketplace(self):
        place = self.install("tools@market", manifest={"skills": ["./skills/deep/one", "./more", "../../../../../secret", "/etc"]})
        for path in "skills/top", "skills/deep/one", "skills/deep/draft", "more/two", "extra/three":
            self.skill(f"{place}/{path}", path.split("/")[-1])
        self.skill("secret", "secret")
        self.put("plugins/marketplaces/market/.claude-plugin/marketplace.json", json.dumps({"plugins": [{"name": "tools", "skills": ["./extra/three"]}]}))
        root = self.install("single@market")
        self.skill(root, "single")
        self.load()
        self.assertEqual(self.found(), ["single:single", "tools:one", "tools:three", "tools:top", "tools:two"])

    def test_leaves_out_plugins_that_are_off_and_those_of_the_account(self):
        self.skill(self.install("off@market", on=False) + "/skills/a", "a")
        self.skill(self.install("loud@market") + "/skills/c", "c")
        self.skill("plugins/synced/account/data/skills/b", "b")
        self.load()
        self.assertEqual(self.found(), ["loud:c"])
        settings = json.loads((self.shared / "settings.json").read_text())
        settings["enabledPlugins"]["loud@market"] = False
        self.put("settings.json", json.dumps(settings))
        self.assertIn("Copied the skills of your plugins", self.prompt())
        self.assertEqual(self.found(), [])
        self.assertEqual(self.own(), {})

    def test_does_not_bring_a_skill_that_control_has(self):
        self.store("own", "Alpha")
        self.store("synced/account/deep/beta", "beta")
        self.store("../plugins/synced/account/data/skills/delta", "delta")
        one, two = self.install("one@market"), self.install("two@market")
        self.skill(f"{one}/skills/x", "alpha", "other")
        self.skill(f"{one}/skills/gamma", "gamma")
        self.skill(f"{one}/skills/delta", "delta")
        self.skill(f"{two}/skills/beta", "beta")
        said = self.load()
        self.assertEqual(self.found(), ["one:gamma"])
        self.assertIn("Skill alpha of plugin one differs from the one control already has", said)
        self.assertNotIn("beta", said)
        self.assertEqual((self.load(), self.prompt()), ("", ""))
        self.assertEqual(list(self.own()["enabledPlugins"]), ["one@host"])
        (self.claude / "skills/synced/account/deep/beta/SKILL.md").unlink()
        self.assertIn("Copied the skills of your plugins", self.prompt())
        self.assertEqual(self.found(), ["one:gamma", "two:beta"])

    def test_brings_an_identical_skill_once_and_different_ones_both(self):
        for plugin, text in ("a-one", "same"), ("b-two", "same"), ("c-three", "other"):
            self.skill(self.install(f"{plugin}@market") + "/skills/a", "a", text)
        self.load()
        self.assertEqual(self.found(), ["a-one:a", "c-three:a"])

    def test_copies_changes_at_a_prompt_and_says_so_once(self):
        place = self.install("tools@market")
        self.skill(f"{place}/skills/a", "a")
        self.load()
        self.assertEqual(self.prompt(), "")
        self.skill(f"{place}/skills/b", "b")
        self.assertIn("/reload-plugins", self.prompt())
        self.assertEqual((self.prompt(), self.found()), ("", ["tools:a", "tools:b"]))

    def test_keeps_one_that_was_turned_off_in_control(self):
        place = self.install("tools@market")
        self.skill(f"{place}/skills/a", "a")
        self.load()
        own = self.own()
        own["enabledPlugins"]["tools@host"] = False
        (self.claude / "settings.json").write_text(json.dumps(own))
        self.skill(f"{place}/skills/b", "b")
        self.load()
        self.assertIs(self.own()["enabledPlugins"]["tools@host"], False)

    def test_does_not_follow_links(self):
        self.put(".credentials.json", "secret")
        place = self.install("one@market", manifest={"skills": "./more"})
        self.skill(f"{place}/skills/a", "a")
        self.skill("elsewhere/b", "b")
        (self.shared / place / "skills/a/link.json").symlink_to(self.shared / ".credentials.json")
        (self.shared / place / "more").symlink_to(self.shared / "elsewhere")
        self.load()
        self.assertEqual(self.found(), ["one:a"])
        self.assertFalse((self.market / "plugins/one/skills/a/link.json").exists())

    def test_keeps_the_last_copy_when_something_cannot_be_read(self):
        self.skill(self.install("tools@market") + "/skills/a", "a")
        self.load()
        self.put("plugins/installed_plugins.json", "{ broken")
        self.assertIn("the last copy is used", self.load())
        self.assertEqual((self.load(), self.prompt()), ("", ""))
        self.assertEqual(self.found(), ["tools:a"])

    def test_says_when_a_plugin_is_elsewhere(self):
        self.install("tools@market")
        file = self.shared / "plugins/installed_plugins.json"
        file.write_text(file.read_text().replace("Profiles", "Elsewhere"))
        self.assertIn("The skills of plugin tools@market aren't here", self.load())

    def test_does_nothing_unless_plugins_is_shared(self):
        self.put("settings.json", json.dumps({"enabledPlugins": {"tools@market": True}}))
        self.assertEqual(self.load(), "")
        self.assertFalse(self.market.exists() or (self.claude / "settings.json").exists())


@unittest.skipIf(os.name == "nt", "runs only in control, which is Linux")
class Reading(Case):
    def setUp(self):
        super().setUp()
        self.put("hooks/start.py", "import sys; print('ran', *sys.argv[1:])")

    def test_understands_how_windows_and_shells_write_the_folder(self):
        for command in ("python ~/.claude/hooks/start.py", 'py "$HOME/.claude/hooks/start.py"', "~/.claude/hooks/start.py",
                        '"C:\\Program Files\\Python\\python.exe" "%USERPROFILE%\\.claude\\hooks\\start.py"',
                        "python3 $env:USERPROFILE\\.claude\\hooks\\start.py", f'python3 -I "{WINDOWS}\\hooks\\start.py"'):
            with self.subTest(command):
                self.one(command)
                self.load("yes")
                self.assertEqual(self.context(), "ran")

    def test_keeps_arguments(self):
        self.one(START + " 'a b' c")
        self.load("yes")
        self.assertEqual(self.context(), "ran a b c")
        self.one("python3", args=["~/.claude/hooks/start.py", "d e"])
        self.load("yes")
        self.assertEqual(self.context(), "ran d e")

    def test_finds_a_script_in_the_skills_that_sbx_mounts(self):
        script = self.claude / "skills" / "notes" / "s.py"
        script.parent.mkdir(parents=True)
        script.write_text("print('skill')")
        self.one("python3 -I ~/.claude/skills/notes/s.py")
        self.load("yes")
        self.assertEqual(self.context(), "skill")

    def test_names_once_what_cannot_run(self):
        for command in ("powershell -File x.ps1", "node ~/.claude/x.js", "python3 ~/.claude/../x.py", "python3 /tmp/x.py", START + "; id",
                        START + " | tee", START + " $(id)", START + ' "$TOKEN"', 'python3 "~/.claude/hooks/start.py', "python3",
                        "python3 ~/.claude/hooks/none.py"):
            with self.subTest(command):
                self.one(command)
                self.assertIn("A hook that can't run in control: SessionStart: ", self.load("yes"))
                self.assertEqual(self.load("yes"), "")
                self.settings({})
                self.load()

    def test_leaves_out_events_that_can_approve_a_call_and_other_kinds_of_hook(self):
        for event in "PreToolUse", "PermissionRequest", "Other":
            self.one(START, event)
            self.assertIn(f"{event}: control doesn't run hooks", self.load("yes"))
        self.one(START, **{"async": True})
        self.assertIn("it uses async", self.load("yes"))
        self.settings({"Stop": [{"hooks": [{"type": "prompt", "prompt": "x"}]}]})
        self.assertIn("it isn't a command", self.load("yes"))

    def test_respects_disable_all_hooks(self):
        self.one(START)
        self.settings(json.loads((self.shared / "settings.json").read_text())["hooks"], disableAllHooks=True)
        self.assertEqual(self.load("yes"), "")

    def test_a_script_that_is_a_link_is_left_out(self):
        (self.shared / "hooks/start.py").rename(self.shared / "real.py")
        (self.shared / "hooks/start.py").symlink_to(self.shared / "real.py")
        self.one(START)
        self.assertIn("is a link", self.load("yes"))

    def test_has_the_events_of_the_policy(self):
        policy = (ROOT / "harnesses" / "claude" / "harness.ps1").read_text()
        listed = re.search(r"function Get-HarnessEvent \{\n(.*?)\n\}", policy, re.S).group(1)
        source = PROGRAM.read_text()
        self.assertEqual(sorted(re.findall(r"'(\w+)'", listed)), sorted(re.findall(r'"(\w+)": (?:"\w+"|None)', re.search(r"EVENTS = \{.*?\}", source, re.S).group())))


@unittest.skipIf(os.name == "nt", "runs only in control, which is Linux")
class Running(Case):
    def use(self, event, *hooks):
        """Accept hooks given as (code, matcher, timeout)."""
        groups = []
        for i, (code, matcher, timeout) in enumerate(hooks):
            self.put(f"hooks/s{i}.py", code)
            groups.append({"matcher": matcher, "hooks": [{"type": "command", "command": f"python3 ~/.claude/hooks/s{i}.py", "timeout": timeout}]})
        self.settings({event: groups})
        self.load("yes")

    def test_a_hook_gets_the_payload(self):
        self.use("SessionStart", ("import json, sys; print(json.load(sys.stdin)['source'])", "startup", 10))
        self.assertEqual(self.context(source="startup"), "startup")
        self.assertIsNone(self.context(source="resume"))

    def test_joins_the_context_of_several_hooks_in_their_order(self):
        self.use("UserPromptSubmit", ("import time; time.sleep(0.3); print('first')", "", 10),
                 ("import json; print(json.dumps({'hookSpecificOutput': {'additionalContext': 'second'}}))", "", 10))
        self.assertEqual(self.context("UserPromptSubmit"), "first\n\nsecond")

    def test_matchers(self):
        code = "import json; print(json.dumps({'systemMessage': 'ran'}))"
        for matcher, runs_for in (("", "Read ReadMore"), ("*", "Read ReadMore"), ("Read", "Read"), ("Read|Edit", "Read"),
                                  ("^Read", "Read ReadMore"), ("[", "")):
            with self.subTest(matcher):
                self.use("PostToolUse", (code, matcher, 10))
                self.assertEqual([t for t in ("Read", "ReadMore") if self.fire("PostToolUse", tool_name=t)[1]], runs_for.split())

    def test_drops_whatever_could_approve_or_change_a_call(self):
        self.use("PostToolUse", ("import json; print(json.dumps({'decision': 'approve', 'permissionDecision': 'allow', 'hookSpecificOutput': "
                                 "{'permissionDecision': 'allow', 'decision': {'behavior': 'allow'}, 'updatedInput': {}, 'additionalContext': 'note'}}))", "", 10))
        self.assertEqual(self.fire("PostToolUse", tool_name="Read")[:2],
                         (0, {"hookSpecificOutput": {"hookEventName": "PostToolUse", "additionalContext": "note"}}))

    def test_can_stop(self):
        block = ("import json; print(json.dumps({'decision': 'block', 'reason': 'save first'}))", "", 10)
        self.use("Stop", block)
        self.assertEqual(self.fire("Stop")[1], {"decision": "block", "reason": "save first"})
        self.use("Stop", block, ("import sys; print('not yet', file=sys.stderr); sys.exit(2)", "", 10))
        self.assertEqual(self.fire("Stop"), (2, {}, "not yet\n"))

    def test_a_failing_or_slow_hook_does_not_silence_the_others(self):
        self.use("SessionStart", ("raise SystemExit('broken')", "", 10), ("import time; time.sleep(30)", "", 1), ("print('fine')", "", 10))
        code, out, error = self.fire("SessionStart")
        self.assertEqual((code, out["hookSpecificOutput"]["additionalContext"]), (0, "fine"))
        for part in "broken", "TimeoutExpired":
            self.assertIn(part, error)

    def test_without_accepted_hooks_it_does_nothing(self):
        self.assertEqual(self.fire("Stop"), (0, {}, ""))


if __name__ == "__main__":
    unittest.main()
