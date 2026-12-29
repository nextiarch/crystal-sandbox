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

"""worker-bridge: gives Claude Code, in the control sandbox, three tools that act on the worker.

Usage: worker-bridge REQUESTS RESULTS RECORD

Claude Code starts it as a local MCP server. It runs nothing itself: it leaves a request in one
shared folder and waits for the answer in the other. Root owns this file in the control sandbox.

RECORD is a folder that the worker has no access to. Each call gets a line of JSON there before the
worker can see it, and another when it ends. A call that cannot be recorded is not sent.
"""
import datetime
import json
import os
import stat
import sys
import threading
import time
import uuid

START_WAIT = 15          # seconds for the worker to pick up a request
MAX_TIMEOUT = 3600       # seconds, as in worker-runner
MAX_RESULT = 2_000_000   # bytes
POLL = 0.1
VERSIONS = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")

S, I = {"type": "string"}, {"type": "integer"}
TOOLS = [
    {"name": "worker_run",
     "description": "Run a bash command in the worker sandbox. Returns the exit code and combined "
                    "output. The worker has no MCP and no model access, and reaches only the hosts the user allowed.",
     "inputSchema": {"type": "object", "required": ["command"], "properties": {
         "command": S,
         "cwd": {**S, "description": "Working directory. Default: the project."},
         "timeout": {**I, "description": f"Seconds, default 120, at most {MAX_TIMEOUT}."}}}},
    {"name": "worker_read",
     "description": "Read a text file in the worker sandbox. Relative paths start at the project.",
     "inputSchema": {"type": "object", "required": ["path"], "properties": {
         "path": S,
         "offset": {**I, "description": "First line, from 1."},
         "limit": {**I, "description": "Number of lines, default 2000."}}}},
    {"name": "worker_write",
     "description": "Write a file in the worker sandbox. Give content to create or replace the whole "
                    "file, or old_text and new_text to replace text that occurs exactly once.",
     "inputSchema": {"type": "object", "required": ["path"], "properties": {
         "path": S, "content": S, "old_text": S, "new_text": S}}},
]

requests, results, records = (os.path.abspath(p) for p in sys.argv[1:4])
# One file for each bridge, so that two sessions in one control never write to the same file.
record_file = os.path.join(records, f"{time.strftime('%Y%m%dT%H%M%SZ', time.gmtime())}-{uuid.uuid4().hex[:8]}.jsonl")
record_lock = threading.Lock()
out_lock = threading.Lock()
lock = threading.Lock()
active: dict = {}        # MCP request id -> Event set when it is cancelled


def send(message: dict) -> None:
    with out_lock:
        sys.stdout.write(json.dumps(message) + "\n")
        sys.stdout.flush()


def reply(rid, result: dict) -> None:
    send({"jsonrpc": "2.0", "id": rid, "result": result})


def fetch(path: str):
    """Read a result. The worker is untrusted, so refuse links, special files and huge files."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return None
    with os.fdopen(fd, "rb") as f:
        info = os.fstat(f.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_size > MAX_RESULT:
            raise ValueError("the worker returned something that isn't a normal result file")
        value = json.loads(f.read(MAX_RESULT))
    return str(value["text"]), bool(value["failed"])


def record(name: str, event: str, **details) -> None:
    now = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="milliseconds")
    line = json.dumps({"time": now, "id": name, "event": event, **details}) + "\n"
    with record_lock, open(record_file, "a", encoding="utf-8") as f:
        f.write(line)


def recorded(tool: str, args: dict, cancelled: threading.Event) -> tuple[str, bool]:
    name = uuid.uuid4().hex
    try:
        record(name, "called", tool=tool, arguments=args)
    except OSError as e:
        return f"The call was not sent, because it could not be recorded ({e}). Ask the user to check the folder 'record' of this agent on the host.", True
    begun = time.monotonic()
    try:
        text, failed = ask(name, tool, args, cancelled)
    except (OSError, ValueError, TypeError, KeyError) as e:
        text, failed = f"{type(e).__name__}: {e}", True
    details = {"failed": failed, "seconds": round(time.monotonic() - begun, 1)}
    if tool == "worker_run" or failed:      # the first line holds the exit code, or the reason
        details["answer"] = text.split("\n", 1)[0][:300]
    try:
        record(name, "ended", **details)
    except OSError as e:
        text += f"\n[The end of this call could not be recorded: {e}]"
    return text, failed


def ask(name: str, tool: str, args: dict, cancelled: threading.Event) -> tuple[str, bool]:
    request, result = os.path.join(requests, name + ".json"), os.path.join(results, name)
    limit = min(max(int(args.get("timeout") or 120), 1), MAX_TIMEOUT) + 30
    begun = time.monotonic()
    started = False
    try:
        with open(request + ".tmp", "w", encoding="utf-8") as f:
            json.dump({"tool": tool, "arguments": args}, f)
        os.replace(request + ".tmp", request)
        while not cancelled.wait(POLL):
            answer = fetch(result + ".json")
            if answer:
                return answer
            waited = time.monotonic() - begun
            started = started or os.path.lexists(result + ".started")
            if not started and waited > START_WAIT:
                return "The worker didn't pick up the request. Ask the user to check that the worker sandbox is running (sbx ls); starting it starts worker-runner.", True
            if waited > limit:
                return "The worker stopped answering. The request was withdrawn.", True
        return "Cancelled.", True
    finally:
        for path in (request + ".tmp", request):     # withdrawing it also stops the command
            try:
                os.unlink(path)
            except FileNotFoundError:
                pass


def call(rid, params: dict, cancelled: threading.Event) -> None:
    try:
        if params.get("name") not in {t["name"] for t in TOOLS}:
            raise ValueError(f"unknown tool {params.get('name')}")
        text, failed = recorded(params["name"], params.get("arguments") or {}, cancelled)
    except (OSError, ValueError, TypeError, KeyError) as e:
        text, failed = f"{type(e).__name__}: {e}", True
    with lock:
        active.pop(rid, None)
    if not cancelled.is_set():
        reply(rid, {"content": [{"type": "text", "text": text}], "isError": failed})


def handle(message: dict) -> None:
    method, rid, params = message.get("method"), message.get("id"), message.get("params") or {}
    if method == "notifications/cancelled":
        with lock:
            event = active.get(params.get("requestId"))
        if event:
            event.set()
    elif rid is None or method is None:
        return
    elif method == "initialize":
        asked = params.get("protocolVersion")
        reply(rid, {"protocolVersion": asked if asked in VERSIONS else VERSIONS[0],
                    "capabilities": {"tools": {}}, "serverInfo": {"name": "worker", "version": "1.0.0"}})
    elif method == "ping":
        reply(rid, {})
    elif method == "tools/list":
        reply(rid, {"tools": TOOLS})
    elif method == "tools/call":
        event = threading.Event()
        with lock:
            active[rid] = event
        threading.Thread(target=call, args=(rid, params, event)).start()
    else:
        send({"jsonrpc": "2.0", "id": rid, "error": {"code": -32601, "message": f"Unknown method {method}"}})


def main() -> None:
    for line in sys.stdin:
        if not line.strip():
            continue
        try:
            message = json.loads(line)
        except ValueError:
            send({"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Invalid JSON"}})
            continue
        if isinstance(message, dict):
            handle(message)
    with lock:           # Claude Code has gone: withdraw what is still open
        for event in active.values():
            event.set()


if __name__ == "__main__":
    main()
