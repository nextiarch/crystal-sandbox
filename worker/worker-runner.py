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

"""worker-runner: runs in the worker and carries out requests left in a shared folder.

Usage: worker-runner REQUESTS RESULTS PROJECT

It contains no MCP and opens no network connection. REQUESTS is mounted read-only here and RESULTS is
mounted read-only in the control sandbox, so each folder carries information one way. For request
<id>.json it creates <id>.started, then <id>.json with the result. When the request file
disappears, the command is stopped if it is still running and the result is deleted.
"""
import json
import os
import signal
import subprocess
import sys
import tempfile
import threading
import time
import uuid

MAX_OUTPUT = 30_000      # bytes returned from a command
MAX_READ = 100_000       # characters returned from a file
MAX_TIMEOUT = 3600       # seconds
POLL = 0.2

requests, results, project = (os.path.abspath(p) for p in sys.argv[1:4])
lock = threading.Lock()
folders = threading.Lock()     # held while making folders, so two writes don't make the same one
running: dict = {}       # id -> process
gone: set = set()        # ids withdrawn before their process started


def resolve(path: str) -> str:
    return os.path.join(project, os.path.expanduser(path))


def kill(proc: subprocess.Popen) -> None:
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass


def clip(data, size: int) -> str:
    """Keep the start and end of a command's output, where the useful parts are."""
    half = MAX_OUTPUT // 2
    data.seek(0)
    if size <= MAX_OUTPUT:
        return data.read().decode("utf-8", "replace")
    head = data.read(half).decode("utf-8", "replace")
    data.seek(size - half)
    return f"{head}\n[... {size - 2 * half} bytes omitted ...]\n{data.read().decode('utf-8', 'replace')}"


def run(rid: str, a: dict) -> tuple[str, bool]:
    limit = min(max(int(a.get("timeout") or 120), 1), MAX_TIMEOUT)
    # A file, not a pipe: a background child that keeps the output open can't hang the request.
    with tempfile.TemporaryFile() as out:
        proc = subprocess.Popen(["bash", "-c", a["command"]], cwd=resolve(a.get("cwd") or ""),
                                stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT,
                                start_new_session=True)
        with lock:
            running[rid] = proc
            withdrawn = rid in gone
        if withdrawn:
            kill(proc)
        try:
            status = f"exit code {proc.wait(timeout=limit)}"
        except subprocess.TimeoutExpired:
            kill(proc)
            proc.wait()
            status = f"timed out after {limit} s and was stopped"
        finally:
            with lock:
                running.pop(rid, None)
        return f"[{status}]\n{clip(out, out.seek(0, os.SEEK_END))}", proc.returncode != 0


def read(rid: str, a: dict) -> tuple[str, bool]:
    start, count = max(int(a.get("offset") or 1), 1), max(int(a.get("limit") or 2000), 1)
    with open(resolve(a["path"]), encoding="utf-8", errors="replace", newline="") as f:
        lines = f.readlines()
    text = "".join(lines[start - 1:start - 1 + count])
    if len(text) > MAX_READ:
        return f"That range is {len(text)} characters; at most {MAX_READ} fit. Ask for fewer lines.", True
    end = min(start - 1 + count, len(lines))
    return text if start == 1 and end == len(lines) else f"[lines {start}-{end} of {len(lines)}]\n{text}", False


# Control can go on seeing a path as missing if it looked there before the path was created. A path that arrives by
# rename does appear, so new folders and files are made under another name first.
def beside(path: str) -> str:
    return os.path.join(os.path.dirname(path), f".{uuid.uuid4().hex}.tmp")


def make_folder(path: str) -> None:
    if os.path.isdir(path):
        return
    make_folder(os.path.dirname(path))
    if os.path.isdir(path):      # it was a path such as new/..
        return
    temp = beside(path)
    os.mkdir(temp)
    try:
        os.rename(temp, path)
    except OSError:
        os.rmdir(temp)
        raise


def make_file(path: str, data: bytes) -> None:
    temp = beside(path)
    try:
        with open(temp, "xb") as f:
            f.write(data)
        os.rename(temp, path)
    except OSError:
        if os.path.lexists(temp):
            os.unlink(temp)
        raise


def write(rid: str, a: dict) -> tuple[str, bool]:
    path = resolve(a["path"])
    if ("content" in a) == ("old_text" in a):
        return "Give either content, or old_text and new_text.", True
    if "content" in a:
        text = a["content"]
        with folders:
            make_folder(os.path.dirname(path))
    else:
        if "new_text" not in a or not a["old_text"]:
            return "old_text must not be empty, and new_text is required.", True
        with open(path, encoding="utf-8", newline="") as f:
            current = f.read()
        found = current.count(a["old_text"])
        if found != 1:
            return f"old_text occurs {found} times; it must occur exactly once. Nothing was changed.", True
        text = current.replace(a["old_text"], a["new_text"])
    data = text.encode("utf-8")
    if os.path.lexists(path):    # in place, which keeps its mode and any link
        with open(path, "wb") as f:
            f.write(data)
    else:
        make_file(path, data)
    return f"Wrote {len(data)} bytes to {path}", False


ACTIONS = {"worker_run": run, "worker_read": read, "worker_write": write}


def publish(name: str, value: dict) -> None:
    """Write then rename, so the other side never sees half a file."""
    temp = os.path.join(results, name + ".tmp")
    with open(temp, "w", encoding="utf-8") as f:
        json.dump(value, f)
    os.replace(temp, os.path.join(results, name))


def remove(name: str) -> None:
    try:
        os.unlink(os.path.join(results, name))
    except FileNotFoundError:
        pass


def carry_out(rid: str) -> None:
    try:
        with open(os.path.join(requests, rid + ".json"), encoding="utf-8") as f:
            request = json.load(f)
        args = request["arguments"]
        print(time.strftime("%H:%M:%S"), request["tool"], (args.get("command") or args.get("path") or "")[:200], flush=True)
        text, failed = ACTIONS[request["tool"]](rid, args)
    except KeyError as e:
        text, failed = f"Unknown tool or missing argument: {e}", True
    except (OSError, ValueError, TypeError, AttributeError) as e:
        text, failed = f"{type(e).__name__}: {e}", True
    publish(rid + ".json", {"text": text, "failed": failed})


def pending() -> set:
    return {n[:-5] for n in os.listdir(requests) if n.endswith(".json")}


def main() -> None:
    for name in os.listdir(results):
        if name.endswith((".json", ".started", ".tmp")):
            remove(name)
    seen: dict = {}      # id -> thread
    for rid in pending():       # left from before a restart: never run something twice
        publish(rid + ".json", {"text": "The worker restarted before this finished. Check its state, then retry.", "failed": True})
        seen[rid] = None
    print(f"Ready. Project: {project}", flush=True)
    while True:
        now = pending()
        for rid in now - seen.keys():
            publish(rid + ".started", {})
            seen[rid] = threading.Thread(target=carry_out, args=(rid,), daemon=True)
            seen[rid].start()
        for rid in seen.keys() - now:
            with lock:
                gone.add(rid)
                proc = running.get(rid)
            if proc:
                kill(proc)
            if seen[rid] is None or not seen[rid].is_alive():
                remove(rid + ".json")
                remove(rid + ".started")
                gone.discard(rid)
                del seen[rid]
        time.sleep(POLL)


if __name__ == "__main__":
    main()
