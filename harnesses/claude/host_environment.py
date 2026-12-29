#!/usr/bin/env python3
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

"""host-environment: gives Claude Code in control the parts of the user's ~/.claude that the settings share.

Usage: host_environment.py load SHARED CONFIG    the launcher runs it before Claude Code starts
       host_environment.py hook EVENT [SHARED CONFIG]    the managed policy runs it for each event that can carry a hook

SHARED holds the shared files and folders, each mounted read-only from your machine. CONFIG says where they come from.

load copies instructions, rules, agents and commands to ~/.claude, and looks at the hooks in settings.json. Hooks that
are new or changed are shown in the terminal and used only after a person types yes. They are then kept in STATE with
their scripts and run from there, so a later change on your machine runs only after it was accepted too.

When plugins is shared, load also brings the skills of the plugins from a marketplace that are on, but nothing else of them,
and leaves out a skill that control already has. Plugins of the claude.ai account aren't copied: Claude Code syncs those itself.

hook with SHARED and CONFIG first copies what changed on your machine since, so a running session can use it. Changed hooks
still wait for the question at the next start; the user is told once that they do.

A hook can add context, show a message or stop something. It can't approve a tool call: any other output is dropped.
"""
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HOME = Path.home() / ".claude"
STATE = Path.home() / ".local" / "state" / "host-environment"
# Folders Claude Code reads its configuration from. Whatever else is shared can be read where it is mounted.
FOLDERS = ("rules", "agents", "commands", "output-styles", "workflows")
OWN_RULE = "host-CLAUDE.md"      # the user's CLAUDE.md, as a rule, because the sandbox has a CLAUDE.md of its own
MARKET = "host"          # the marketplace that holds the skills of the user's plugins
MAX_SCRIPT = 1_000_000   # bytes
MAX_TIMEOUT = 60         # seconds; the policy gives this program a little longer
PROGRAMS = {"python3": "python3", "python": "python3", "py": "python3", "bash": "bash", "sh": "sh"}
# The events that can carry a hook, and what a matcher is compared with. Those that can approve a call aren't here.
EVENTS = {"SessionStart": "source", "SessionEnd": "reason", "UserPromptSubmit": None, "Stop": None,
          "SubagentStart": "agent_type", "SubagentStop": "agent_type", "PreCompact": "trigger", "PostCompact": "trigger",
          "PostToolUse": "tool_name", "PostToolUseFailure": "tool_name", "Notification": "notification_type"}
TEXT_IS_CONTEXT = ("SessionStart", "UserPromptSubmit")


def say(text: str) -> None:
    """To the terminal. A control character in the user's files must not change what it shows."""
    print("".join(c if c.isprintable() or c == "\n" else "?" for c in text), file=sys.stderr, flush=True)


def stale(path: Path, error: OSError) -> None:
    say(f"Your {path.name} on your machine can't be read ({error.strerror}), so the last copy is used. A file that was replaced "
        "while control was running does this. Stop control with 'sbx stop' and start it again.")


def names(shared: Path) -> set[str]:
    """What is mounted. Listed, not looked up: a file replaced on your machine would look as if it didn't exist."""
    return set(os.listdir(shared)) if shared.is_dir() else set()


# --- Instructions, agents and commands -----------------------------------------------------------

def replace(target: Path, new: Path) -> None:
    if target.is_symlink() or target.is_file():
        target.unlink()
    elif target.exists():
        shutil.rmtree(target)
    new.rename(target)


def contents(folder: Path) -> dict[str, bytes]:
    """The files of a folder, without the user's CLAUDE.md that load_folders puts among the rules."""
    return {str(p.relative_to(folder)): p.read_bytes() for p in folder.rglob("*") if p.is_file() and p != folder / OWN_RULE}


def load_folders(shared: Path) -> list[str]:
    """Copies what differs, and returns the names of what it copied."""
    HOME.mkdir(parents=True, exist_ok=True)
    changed = []
    own = HOME / "rules" / OWN_RULE
    before = text = own.read_bytes() if own.is_file() else None
    mounted = names(shared)
    if "CLAUDE.md" in mounted:
        try:
            text = (shared / "CLAUDE.md").read_bytes()
        except OSError as e:
            stale(shared / "CLAUDE.md", e)
    for name in FOLDERS:
        if name not in mounted:
            continue
        new = HOME / f".{name}.{uuid.uuid4().hex}"
        try:
            os.listdir(shared / name)    # rglob takes a folder that can't be read for an empty one
            if (HOME / name).is_dir() and contents(shared / name) == contents(HOME / name):
                continue
            shutil.copytree(shared / name, new)
            replace(HOME / name, new)
            changed.append(name)
        except (OSError, shutil.Error) as e:
            shutil.rmtree(new, ignore_errors=True)
            say(f"Your {name} folder could not be copied, so the last copy is used: {e}")
    if text is not None and (text != before or not own.is_file()):
        own.parent.mkdir(exist_ok=True)
        own.write_bytes(text)
    return ["CLAUDE.md", *changed] if text != before else changed


# --- Skills of plugins ---------------------------------------------------------------------------
# Only skills: a plugin can also bring hooks, MCP servers and programs, and control is where Claude can be reached. What is
# copied becomes a marketplace of its own in STATE, which Claude Code's user settings in control name and turn on. Hooks that a
# SKILL.md declares are copied with it; allowManagedHooksOnly in the policy keeps them from running.

def read_object(path: Path) -> dict:
    """A JSON object, or an empty one when there is no such file. A file that is there and can't be read is an error."""
    try:
        data = json.loads(path.read_text(encoding="utf-8-sig"))
    except (FileNotFoundError, NotADirectoryError):
        return {}
    if not isinstance(data, dict):
        raise ValueError(f"{path.name} doesn't hold a JSON object")
    return data


def subfolders(folder: Path) -> list[Path]:
    return sorted(p for p in folder.iterdir() if p.is_dir() and not p.name.startswith(".")) if folder.is_dir() else []


def skill_files(folder: Path) -> dict[str, Path]:
    """The files of a skill. Links are left out, because they can lead outside the plugin."""
    return {p.relative_to(folder).as_posix(): p for p in sorted(folder.rglob("*"))
            if not p.is_symlink() and p.is_file() and not {".git", ".claude-plugin"} & set(p.relative_to(folder).parts)}


def skill_name(folder: Path) -> str:
    """What SKILL.md calls the skill, or else the name of its folder."""
    head = re.match(r"---[ \t]*\r?\n(.*?)\r?\n---", (folder / "SKILL.md").read_text(encoding="utf-8-sig", errors="replace"), re.S)
    name = re.search(r"^name:[ \t]*(.*?)[ \t]*\r?$", head[1], re.M) if head else None
    return (name[1].strip("\"'") if name else "") or folder.name


def plugin_skills(root: Path, more: object = None) -> list[Path]:
    """The folders of a plugin's skills: those in skills/, and those its manifest or its marketplace names."""
    named = []
    for value in read_object(root / ".claude-plugin" / "plugin.json").get("skills"), more:
        named += [value] if isinstance(value, str) else [v for v in value if isinstance(v, str)] if isinstance(value, list) else []
    found = []
    for place in ["skills", *named]:
        folder = root / place
        if not folder.resolve().is_relative_to(root.resolve()):
            continue
        found += [folder] if (folder / "SKILL.md").is_file() else [p for p in subfolders(folder) if (p / "SKILL.md").is_file()]
    if not found and not named and not (root / "skills").is_dir() and (root / "SKILL.md").is_file():
        found = [root]
    return list(dict.fromkeys(p.resolve() for p in found))


def enabled_plugins(shared: Path, folder: str) -> tuple[list[tuple[str, list[Path]]], list[str]]:
    """The plugins that are on on your machine with the folders of their skills, and what was left out and why."""
    base, settings = shared / "plugins", read_object(shared / "settings.json")
    listed = settings.get("enabledPlugins")
    on = listed if isinstance(listed, dict) else {}
    found, left_out = [], []
    installed = read_object(base / "installed_plugins.json").get("plugins")
    for key, records in sorted((installed if isinstance(installed, dict) else {}).items()):
        if on.get(key) is not True:
            continue
        name, _, market = key.partition("@")
        records = [r for r in (records if isinstance(records, list) else [records]) if isinstance(r, dict)]
        record = next((r for r in records if r.get("scope") == "user"), records[-1] if records else {})
        place = below_home(str(record.get("installPath") or ""), folder)
        if not place or not place.startswith("plugins/") or not (shared / place).is_dir():
            left_out.append(f"The skills of plugin {key} aren't here, because its folder isn't among those you share.")
            continue
        offered = read_object(base / "marketplaces" / market / ".claude-plugin" / "marketplace.json").get("plugins")
        entry = next((p for p in offered if isinstance(p, dict) and p.get("name") == name), {}) if isinstance(offered, list) else {}
        found.append((name, plugin_skills(shared / place, entry.get("skills"))))
    return found, left_out


def own_skills() -> dict[str, Path]:
    """The skills control has already, by name: those sbx mounts, and those of the plugins it syncs from claude.ai by itself."""
    found: dict[str, Path] = {}
    top = str(HOME / "skills")
    for place, below, files in os.walk(top, followlinks=True):
        if "SKILL.md" in files:
            found.setdefault(skill_name(Path(place)).casefold(), Path(place))
            below.clear()
        elif len(Path(place).relative_to(top).parts) >= 5:
            below.clear()
        else:
            below[:] = sorted(n for n in below if not n.startswith("."))
    for account in subfolders(HOME / "plugins" / "synced"):
        for plugin in subfolders(account):
            for skill in plugin_skills(plugin):
                found.setdefault(skill_name(skill).casefold(), skill)
    return found


def tree_digest(folder: Path) -> str:
    return digest({name: path.read_bytes() for name, path in skill_files(folder).items()})


def write_marketplace(plugins: dict[str, dict[str, Path]]) -> None:
    new = STATE / f".plugins.{uuid.uuid4().hex}"
    try:
        for plugin, skills in plugins.items():
            for name, source in skills.items():
                for path, file in skill_files(source).items():
                    target = new / "plugins" / plugin / "skills" / name / path
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_bytes(file.read_bytes())
            manifest = new / "plugins" / plugin / ".claude-plugin" / "plugin.json"
            manifest.parent.mkdir(parents=True)
            manifest.write_text(json.dumps({"name": plugin, "description": "Skills of your plugin on your machine"}), encoding="utf-8")
        listing = new / ".claude-plugin" / "marketplace.json"
        listing.parent.mkdir(parents=True)
        listing.write_text(json.dumps({"name": MARKET, "owner": {"name": "host-environment"},
                                       "plugins": [{"name": p, "source": f"./plugins/{p}"} for p in plugins]}), encoding="utf-8")
        replace(STATE / "plugins", new)
    finally:
        shutil.rmtree(new, ignore_errors=True)


def turn_on(plugins: list[str]) -> None:
    """Names the marketplace and its plugins in control's own user settings, and leaves everything else there as it is."""
    path = HOME / "settings.json"
    settings = read_object(path)
    before = json.dumps(settings)
    old = settings.get("enabledPlugins") if isinstance(settings.get("enabledPlugins"), dict) else {}
    markets = settings.get("extraKnownMarketplaces") if isinstance(settings.get("extraKnownMarketplaces"), dict) else {}
    # One that was turned off in control stays off.
    on = {k: v for k, v in old.items() if not k.endswith(f"@{MARKET}")} | {f"{p}@{MARKET}": old.get(f"{p}@{MARKET}", True) for p in plugins}
    markets = {k: v for k, v in markets.items() if k != MARKET}
    if plugins:
        markets[MARKET] = {"source": {"source": "directory", "path": str(STATE / "plugins")}}
    for key, value in ("enabledPlugins", on), ("extraKnownMarketplaces", markets):
        if value:
            settings[key] = value
        else:
            settings.pop(key, None)
    if json.dumps(settings) != before:
        HOME.mkdir(parents=True, exist_ok=True)
        new = HOME / f".settings.{uuid.uuid4().hex}"
        new.write_text(json.dumps(settings, indent=2), encoding="utf-8")
        new.replace(path)


def load_plugins(shared: Path, folder: str) -> tuple[bool, list[str]]:
    """Brings the skills of your plugins that control doesn't have yet. Returns whether they changed, and what to tell once."""
    if "plugins" not in names(shared):
        return False, []
    STATE.mkdir(parents=True, exist_ok=True)
    try:
        found, notes = enabled_plugins(shared, folder)
        present = own_skills()
        # Names, sizes and times are enough to see a change without reading every file at each prompt.
        looked_at = [f"{plugin} {path} {(s := path.stat()).st_size} {s.st_mtime_ns}" for plugin, folders in found for f in folders
                     for path in skill_files(f).values()]
        looked_at += [f"{name} {(s := (path / 'SKILL.md').stat()).st_size} {s.st_mtime_ns}" for name, path in sorted(present.items())]
        state = hashlib.sha256("\n".join([*looked_at, *notes]).encode("utf-8", "surrogateescape")).hexdigest()
        seen = STATE / "plugins-seen.txt"
        if (STATE / "plugins").is_dir() and seen.is_file() and seen.read_text(encoding="utf-8") == state:
            return False, []
        chosen: dict[str, dict[str, Path]] = {}
        copied: set[tuple[str, str]] = set()
        for plugin, folders in found:
            plugin = re.sub(r"[^A-Za-z0-9_-]+", "-", plugin).strip("-") or "plugin"
            for source in folders:
                name = skill_name(source)
                content = tree_digest(source)
                if name.casefold() in present:
                    if tree_digest(present[name.casefold()]) != content:
                        notes.append(f"Skill {name} of plugin {plugin} differs from the one control already has, which is used. "
                                     "If that one is old, run 'sbx skills import' on your machine.")
                    continue
                target = re.sub(r"[^A-Za-z0-9_-]+", "-", name).strip("-") or "skill"
                if (name.casefold(), content) in copied or target in chosen.get(plugin, {}):
                    continue
                copied.add((name.casefold(), content))
                chosen.setdefault(plugin, {})[target] = source
        old = contents(STATE / "plugins") if (STATE / "plugins").is_dir() else {}
        write_marketplace(chosen)
        turn_on(list(chosen))
        changed = contents(STATE / "plugins") != old and bool(chosen or old.keys() - {".claude-plugin/marketplace.json"})
        seen.write_text(state, encoding="utf-8")
    except (OSError, ValueError, shutil.Error) as e:
        return False, once("plugins-told.txt", [f"The skills of your plugins could not be copied, so the last copy is used: {e}"])
    return changed, once("plugins-told.txt", notes)


def once(file: str, notes: list[str]) -> list[str]:
    """The notes, unless they are the same as last time."""
    told, text = STATE / file, "\n".join(notes)
    if text == (told.read_text(encoding="utf-8") if told.is_file() else ""):
        return []
    told.write_text(text, encoding="utf-8")
    return notes


# --- Reading hooks -------------------------------------------------------------------------------

class Unusable(Exception):
    """Why a hook can't run in control."""


def split(command: str) -> list[str]:
    """The words of a command that needs no shell. Not shlex: a backslash is part of a Windows path."""
    if re.search(r"[;&|<>`\r\n]|\$\(", command) or re.search(r"[\"']", re.sub(r"\"[^\"]*\"|'[^']*'", "", command)):
        raise Unusable("it needs a shell")
    return [re.sub(r"[\"']", "", m.group()) for m in re.finditer(r"(?:\"[^\"]*\"|'[^']*'|[^\s\"'])+", command)]


def below_home(word: str, folder: str) -> str | None:
    """The path below the user's .claude folder that a word names, however Windows or a shell writes that folder."""
    text = word.replace("\\", "/")
    for start in ("~/.claude", "$HOME/.claude", "${HOME}/.claude", "$env:USERPROFILE/.claude", "%USERPROFILE%/.claude",
                  folder.replace("\\", "/").rstrip("/")):
        if text.lower().startswith(start.lower() + "/"):
            rest = text[len(start) + 1:]
            return None if any(part in ("", ".", "..") for part in rest.split("/")) else rest
    return None


def parse(hook: dict, folder: str) -> dict:
    """A hook of settings.json as control can run it."""
    if hook.get("type") != "command" or not isinstance(hook.get("command"), str) or not hook["command"].strip():
        raise Unusable("it isn't a command")
    other = sorted(set(hook) - {"type", "command", "args", "timeout", "statusMessage", "shell"})
    if other:
        raise Unusable(f"it uses {', '.join(other)}")
    words = [hook["command"], *map(str, hook["args"])] if isinstance(hook.get("args"), list) else split(hook["command"])
    program = PROGRAMS.get(re.sub(r"\.exe$", "", re.split(r"[\\/]", words[0])[-1].lower()))
    if program:
        run, words = [program], words[1:]
        while words and re.fullmatch(r"-[A-Za-z]", words[0]):
            run.append(words.pop(0))
    else:                # the script can be the command itself
        run = ["python3" if words[0].endswith(".py") else "bash"]
    script = below_home(words[0], folder) if words else None
    if not script or not script.endswith((".py", ".sh")):
        raise Unusable("it doesn't run a .py or .sh script from your Claude folder with Python or bash")
    if any(re.search(r"[$%]", word) for word in words[1:]):
        raise Unusable("its arguments use variables")
    timeout = hook.get("timeout")
    limit = min(max(int(timeout), 1), MAX_TIMEOUT) if isinstance(timeout, (int, float)) else MAX_TIMEOUT
    return {"run": run, "script": script, "args": words[1:], "timeout": limit}


def scripts_beside(script: str, shared: Path) -> dict[str, bytes]:
    """A hook's script and the scripts in its folder, which it may import. sbx itself mounts skills in ~/.claude."""
    parent = Path(script).parent
    for root in (shared, HOME):
        try:
            if stat.S_ISREG((root / script).stat().st_mode):
                break
        except (FileNotFoundError, NotADirectoryError):
            pass         # any other error means it is there and can't be read, so the accepted hooks stay
    else:
        raise Unusable(f"{script} isn't shared with control, or doesn't exist")
    found = {}
    for file in sorted((root / parent).iterdir()):
        if file.suffix not in (".py", ".sh") or not file.is_file():
            continue
        if file.is_symlink() or file.stat().st_size > MAX_SCRIPT:
            if file.name == Path(script).name:
                raise Unusable(f"{script} is a link or over 1 MB")
            continue
        found[str(parent / file.name)] = file.read_bytes()
    return found


def read_hooks(shared: Path, folder: str) -> tuple[dict[str, bytes], list[str]]:
    """The files control would run hooks from, and what was left out and why."""
    settings = json.loads((shared / "settings.json").read_text(encoding="utf-8-sig"))
    listed = settings.get("hooks") if isinstance(settings, dict) and settings.get("disableAllHooks") is not True else None
    hooks: dict[str, list] = {}
    scripts: dict[str, bytes] = {}
    skipped = []
    for event, groups in sorted((listed if isinstance(listed, dict) else {}).items()):
        for group in groups if isinstance(groups, list) else []:
            for hook in group.get("hooks") or [] if isinstance(group, dict) else []:
                try:
                    if event not in EVENTS:
                        raise Unusable("control doesn't run hooks for this event")
                    made = parse(hook if isinstance(hook, dict) else {}, folder)
                    scripts.update(scripts_beside(made["script"], shared))
                except Unusable as e:
                    skipped.append(f"{event}: {e}")
                    continue
                hooks.setdefault(event, []).append({"matcher": str(group.get("matcher") or ""), **made})
    if not hooks:
        return {}, skipped
    return {"hooks.json": json.dumps(hooks, indent=1, sort_keys=True).encode(),
            **{f"hooks/{name}": scripts[name] for name in sorted(scripts)}}, skipped


# --- Accepting hooks -----------------------------------------------------------------------------

def digest(files: dict[str, bytes]) -> str:
    lines = [f"{name} {hashlib.sha256(files[name]).hexdigest()}" for name in sorted(files)]
    return hashlib.sha256("\n".join(lines).encode()).hexdigest()


def accepted() -> dict[str, bytes]:
    root = STATE / "accepted"
    # Only what accept() writes there: Python leaves a cache beside a script, and a hook may keep a file of its own.
    return {str(p.relative_to(root)): p.read_bytes() for p in root.rglob("*")
            if p.is_file() and (p.suffix in (".py", ".sh") or p == root / "hooks.json")} if root.is_dir() else {}


def accept(files: dict[str, bytes]) -> None:
    new = STATE / f"new.{uuid.uuid4().hex}"
    new.mkdir(parents=True)
    for name, content in files.items():
        (new / name).parent.mkdir(parents=True, exist_ok=True)
        (new / name).write_bytes(content)
    replace(STATE / "accepted", new)


def ask(new: dict[str, bytes], old: dict[str, bytes]) -> bool:
    say("\nThe hooks in your Claude settings are new or have changed. In control they would run:")
    for event, hooks in json.loads(new["hooks.json"]).items():
        for h in hooks:
            say(f"  on {event}{' (' + h['matcher'] + ')' if h['matcher'] else ''}: {' '.join([*h['run'], h['script'], *h['args']])}")
    for name in sorted((set(new) | set(old)) - {"hooks.json"}):
        if new.get(name) != old.get(name):
            say(f"  {'new' if name not in old else 'removed' if name not in new else 'changed'} script: {name.removeprefix('hooks/')}")
    if not sys.stdin.isatty():
        say("Nobody can answer here, so they aren't used yet. Start a session with 'sbx run' to accept them.")
        return False
    say("\nThey run without asking, where Claude can be reached. You won't be asked again until they change.")
    print("Type yes to accept them: ", end="", file=sys.stderr, flush=True)
    try:
        return sys.stdin.readline().strip() == "yes"
    except KeyboardInterrupt:
        return False


def load_hooks(shared: Path, folder: str) -> None:
    if "settings.json" not in names(shared):
        return
    try:
        new, skipped = read_hooks(shared, folder)
    except OSError as e:
        return stale(Path(e.filename or shared / "settings.json"), e)
    except ValueError:
        return say("Your settings.json isn't valid JSON, so the hooks accepted before are used.")
    # Said once, not at every start.
    told, text = STATE / "left-out.txt", "\n".join(skipped)
    STATE.mkdir(parents=True, exist_ok=True)
    if text != (told.read_text(encoding="utf-8") if told.is_file() else ""):
        for line in skipped:
            say(f"A hook that can't run in control: {line}")
        told.write_text(text, encoding="utf-8")
    old = accepted()
    if digest(new) == digest(old):
        return
    if not new or ask(new, old):
        accept(new)
        return
    (STATE / "told.txt").write_text(digest(new), encoding="utf-8")
    if old:
        say("The hooks you accepted before are used.")


# --- During a session ----------------------------------------------------------------------------

def refresh(shared: Path, folder: str) -> str:
    """Copies what changed on your machine since the last time, and returns what to tell the user."""
    notes, unreadable = [], []
    for name in sorted({"CLAUDE.md", "settings.json"} & names(shared)):
        try:
            (shared / name).read_bytes()
        except OSError as e:
            unreadable.append(f"Control can't read your {name} on your machine ({e.strerror}), so it uses what it read before. A program that "
                              "replaces the file when it saves does this. Stop control with 'sbx stop' and start it again with 'sbx run'.")
    STATE.mkdir(parents=True, exist_ok=True)
    notes += once("unreadable.txt", unreadable)
    changed = load_folders(shared)
    if changed:
        notes.append(f"Copied from your Claude folder on your machine: {', '.join(changed)}. "
                     "/reload-skills loads changed commands into this session; a new session loads everything.")
    if any("settings.json" in line for line in unreadable):
        return "\n".join(notes)
    changed_skills, told_now = load_plugins(shared, folder)
    if changed_skills:
        notes.append("Copied the skills of your plugins on your machine. /reload-plugins loads them into this session.")
    notes += told_now
    if "settings.json" not in names(shared):
        return "\n".join(notes)
    try:
        new, _ = read_hooks(shared, folder)
    except (OSError, ValueError):
        return "\n".join(notes)      # load says so at the next start; the accepted hooks stay
    old, told = accepted(), STATE / "told.txt"
    if old and not new:
        accept(new)
        notes.append("Your hooks on your machine were removed, so they no longer run here.")
    elif digest(new) != digest(old) and digest(new) != (told.read_text(encoding="utf-8") if told.is_file() else ""):
        STATE.mkdir(parents=True, exist_ok=True)
        told.write_text(digest(new), encoding="utf-8")
        notes.append("Your hooks on your machine are new or have changed. They run here only after you accept them: exit, start control "
                     "again with 'sbx run' and type yes. Until then, only hooks you accepted before run.")
    return "\n".join(notes)


# --- Running hooks -------------------------------------------------------------------------------

def matches(event: str, matcher: str, payload: dict) -> bool:
    field = EVENTS.get(event)
    if not field or matcher in ("", "*"):
        return True
    value = str(payload.get(field) or "")
    if re.fullmatch(r"[A-Za-z0-9_|, -]+", matcher):
        return value in re.split(r"\s*[|,]\s*", matcher)
    try:
        return re.search(matcher, value) is not None
    except re.error:
        return False     # one bad matcher must not silence the other hooks


def run(folder: Path, hook: dict, data: bytes) -> tuple[int, str, str]:
    """Exit code, output and errors of one hook. A hook that can't run is a failed one, never a stop."""
    try:
        done = subprocess.run([*hook["run"], str(folder / "hooks" / hook["script"]), *hook["args"]], input=data,
                              capture_output=True, timeout=hook["timeout"])
    except (OSError, ValueError, subprocess.TimeoutExpired) as e:
        return 1, "", f"{hook['script']}: {type(e).__name__}: {e}"
    return done.returncode, done.stdout.decode("utf-8", "replace").strip(), done.stderr.decode("utf-8", "replace").strip()


def combine(event: str, results: list[tuple[int, str, str]]) -> tuple[dict, str, int]:
    """One answer from all hooks: what to print, what to say on standard error, and the exit code."""
    out: dict = {}
    context, messages, errors, stops = [], [], [], []
    for code, text, error in results:
        if code == 2:
            stops.append(error)
            continue
        if code != 0:
            errors.append(error)
            continue
        try:
            answer = json.loads(text) if text else {}
        except ValueError:
            answer = None
        if not isinstance(answer, dict):
            if event in TEXT_IS_CONTEXT:
                context.append(text)
            continue
        specific = answer.get("hookSpecificOutput")
        if isinstance(specific, dict) and isinstance(specific.get("additionalContext"), str):
            context.append(specific["additionalContext"])
        if isinstance(answer.get("systemMessage"), str):
            messages.append(answer["systemMessage"])
        if answer.get("decision") == "block" and "decision" not in out:
            out.update(decision="block", reason=str(answer.get("reason") or ""))
        if answer.get("continue") is False and "continue" not in out:
            out.update({"continue": False, "stopReason": str(answer.get("stopReason") or "")})
    if stops:
        return {}, "\n".join(stops), 2
    if context:
        out["hookSpecificOutput"] = {"hookEventName": event, "additionalContext": "\n\n".join(context)}
    if messages:
        out["systemMessage"] = "\n".join(messages)
    return out, "\n".join(errors), 1 if errors and not out else 0


def hook(event: str, data: bytes) -> tuple[dict, str, int]:
    folder = STATE / "accepted"
    if not (folder / "hooks.json").is_file():
        return {}, "", 0
    payload = json.loads(data or b"{}")
    chosen = [h for h in json.loads((folder / "hooks.json").read_bytes()).get(event, []) if matches(event, h["matcher"], payload)]
    if not chosen:
        return {}, "", 0
    with ThreadPoolExecutor(len(chosen)) as pool:
        return combine(event, list(pool.map(lambda h: run(folder, h, data), chosen)))


def main() -> int:
    try:
        if sys.argv[1] == "load":
            shared = Path(sys.argv[2])
            load_folders(shared)
            folder = json.loads(Path(sys.argv[3]).read_text(encoding="utf-8"))["folder"]
            for note in load_plugins(shared, folder)[1]:
                say(note)
            load_hooks(shared, folder)
            return 0
        data, note = sys.stdin.buffer.read(), ""
        if len(sys.argv) > 4:
            try:
                note = refresh(Path(sys.argv[3]), json.loads(Path(sys.argv[4]).read_text(encoding="utf-8"))["folder"])
            except (OSError, ValueError, KeyError, TypeError) as e:
                say(f"host-environment: your changes on your machine could not be copied: {e}")   # the hooks still run
        out, error, code = hook(sys.argv[2], data)
        if note and code != 2:       # 2 stops something, and Claude Code then reads no output
            # Standard error is shown only when the exit code says something failed, which would hide the note.
            out["systemMessage"] = "\n".join(t for t in (out.get("systemMessage"), note, error if code else "") if t)
            code = 0
    except (OSError, ValueError, KeyError, TypeError) as e:
        print(f"host-environment: {type(e).__name__}: {e}", file=sys.stderr)
        return 1             # reported, and stops nothing
    if out:
        print(json.dumps(out))
    if error:
        print(error, file=sys.stderr)
    return code


if __name__ == "__main__":
    sys.exit(main())
