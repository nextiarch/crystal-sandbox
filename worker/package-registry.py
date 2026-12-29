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

"""package-registry: offers the npm packages in a folder to npm in this sandbox.

Usage: package-registry FOLDER [PORT]

npm can install from a registry only, not from a folder. This listens on 127.0.0.1, reads the files that
package-server wrote and opens no connection of its own.
"""
import http.server
import os
import re
import sys
import urllib.parse

NAME = r"(?:@[A-Za-z0-9~-][A-Za-z0-9._~-]*/)?[A-Za-z0-9~-][A-Za-z0-9._~-]*"
INDEX = re.compile(rf"/({NAME})")
FILE = re.compile(rf"/({NAME})/-/([A-Za-z0-9~-][A-Za-z0-9._~+-]*\.tgz)")
MISSING = b'{"error":"Not in /packages. Ask for it with the fetch_packages tool in control."}'


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    folder = ""

    def do_GET(self):
        path = urllib.parse.unquote(urllib.parse.urlsplit(self.path).path)
        index, file = INDEX.fullmatch(path), FILE.fullmatch(path)
        found = (index[1], "index.json") if index else (file[1], file[2]) if file else None
        try:
            if not found:
                raise FileNotFoundError(path)
            with open(os.path.join(self.folder, *found[0].split("/"), found[1]), "rb") as source:
                self.answer(200, source.read(), "application/json" if index else "application/octet-stream")
        except OSError:
            self.answer(404, MISSING, "application/json")

    def answer(self, status: int, body: bytes, kind: str) -> None:
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


if __name__ == "__main__":
    Handler.folder = os.path.abspath(sys.argv[1])
    port = int(sys.argv[2]) if len(sys.argv) > 2 else 4873
    with http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler) as server:
        print(f"Ready on port {server.server_address[1]}.", flush=True)
        server.serve_forever()
