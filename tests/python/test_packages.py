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

"""package-server and package-registry: what they accept, write and refuse. The parts that need npm, pip or a repository are
tried against a real one by hand; here a small server on this machine gives the files."""
import base64
import hashlib
import http.server
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("package_server", ROOT / "packages" / "package-server.py")
server = importlib.util.module_from_spec(spec)
spec.loader.exec_module(server)
CONTENT = b"a package"
GOOD = "sha512-" + base64.b64encode(hashlib.sha512(CONTENT).digest()).decode()
OTHER = "sha512-" + base64.b64encode(hashlib.sha512(b"other").digest()).decode()


def module(name, version, needs="", published="2026-01-01T00:00:00", digest=GOOD):
    """An entry of a NuGet v2 feed, in the form of the PowerShell Gallery."""
    return (f'<entry><title type="text">{name}</title><content type="application/zip" src="HOST/{name}/{version}" /><m:properties><d:Id>{name}</d:Id>'
            f"<d:Version>{version}</d:Version><d:NormalizedVersion>{version}</d:NormalizedVersion><d:Dependencies>{needs}</d:Dependencies>"
            f"<d:Published>{published}</d:Published><d:PackageHash>{digest.partition('-')[2]}</d:PackageHash><d:PackageHashAlgorithm>SHA512</d:PackageHashAlgorithm></m:properties></entry>")


FEEDS = {
    "Paged": [module("Paged", "1.9.0") + module("Paged", "2.0.0-beta1"), module("Paged", "1.10.0") + module("Paged", "3.0.0", published="1900-01-01T00:00:00")],
    "Needy": [module("Needy", "1.0.0", "paged:[1.0.0, 1.10.0):|Refused::")],
    "Refused": [module("Refused", "1.0.0")],
    "Changed": [module("Changed", "1.0.0", digest=OTHER)],
    "Unhashed": [module("Unhashed", "1.0.0", digest="")],
    "Escaping": [module("Escaping", "1.0.0", "../../x:[1.0.0, ):")],
    "Typed": ['<!DOCTYPE x [<!ENTITY a "b">]>'],
}


class Files(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        host = f"http://127.0.0.1:{self.server.server_address[1]}"
        name = self.path.split("/")[1]
        if self.path.startswith("/powershell/"):
            return self.feed(host, urllib.parse.unquote(self.path[len("/powershell"):]))
        if name == "refused" and "/-/" in self.path:
            return self.send_error(403)
        if "/-/" in self.path:
            return self.answer(CONTENT)
        version = {"name": name, "version": "1.0.0", "scripts": {"install": "x"}, "bin": "b.js",
                   "dist": {"tarball": f"{host}/{name}/-/{name}-1.0.0.tgz", "integrity": OTHER if name == "changed" else GOOD}}
        return self.answer(json.dumps({"name": name, "dist-tags": {"latest": "1.0.0"}, "versions": {"1.0.0": version}}).encode())

    def feed(self, host, path):
        self.server.asked.append(path)
        if not path.startswith(("/FindPackagesById()", "/Packages(")):
            return self.send_error(403) if path.startswith("/Refused/") else self.answer(CONTENT)
        name = path.split("'")[1]
        pages = FEEDS.get(next((known for known in FEEDS if known.lower() == name.lower()), ""), [""])
        if path.startswith("/Packages("):
            wanted = f"<d:Version>{path.split(chr(39))[3]}</d:Version>"
            found = [part + "</entry>" for part in "".join(pages).split("</entry>") if wanted in part]
            if not found:
                return self.send_error(404)
            pages, page = found, 0
        else:
            page = int(path.partition("&$skip=")[2] or 0)
        following = f'<link rel="next" href="HOST/FindPackagesById()?id=%27{name}%27&amp;$skip={page + 1}" />' if page + 1 < len(pages) else ""
        text = ('<feed xmlns="http://www.w3.org/2005/Atom" xmlns:d="http://schemas.microsoft.com/ado/2007/08/dataservices" '
                f'xmlns:m="http://schemas.microsoft.com/ado/2007/08/dataservices/metadata">{pages[page]}{following}</feed>')
        return self.answer(("\ufeff" + text).replace("HOST", host + "/powershell").encode())

    def answer(self, body):
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


def lock(*names, **more):
    return json.dumps({"lockfileVersion": 3, "packages": {"": {}, **{f"node_modules/{n}": {"version": "1.0.0", "integrity": GOOD, **more} for n in names}}})


class PackageServer(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.packages, self.project = Path(folder.name, "packages"), Path(folder.name, "project")
        self.packages.mkdir()
        self.project.mkdir()
        self.web = web = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Files)
        web.asked = []
        threading.Thread(target=web.serve_forever, daemon=True).start()
        self.addCleanup(web.server_close)
        self.addCleanup(web.shutdown)
        change = mock.patch.dict(os.environ, {"REPOSITORY_NPM": f"http://127.0.0.1:{web.server_address[1]}",
                                                "REPOSITORY_POWERSHELL": f"http://127.0.0.1:{web.server_address[1]}/powershell/", "NO_PROXY": "127.0.0.1", "no_proxy": "127.0.0.1"})
        change.start()
        self.addCleanup(change.stop)

    def call(self, name, **args):
        return server.call(name, args, str(self.packages), str(self.project))

    def test_gets_what_a_lock_file_names_once(self):
        (self.project / "package-lock.json").write_text(lock("one", "@a/two"))
        text, failed = self.call("fetch_project", path="/project/package-lock.json")
        self.assertFalse(failed, text)
        index = json.loads((self.packages / "npm/one/index.json").read_text())
        self.assertEqual(index["versions"]["1.0.0"]["dist"]["tarball"], "https://registry.npmjs.org/one/-/one-1.0.0.tgz")
        self.assertNotIn("scripts", index["versions"]["1.0.0"])
        self.assertIn("0 new, 2 already", self.call("fetch_project", path="package-lock.json")[0])

    def test_names_everything_refused_and_keeps_nothing_of_it(self):
        text, failed = server.fetch_lock(lock("one", "refused"), str(self.packages))
        self.assertTrue(failed)
        self.assertIn("refuses 1: refused@1.0.0", text)
        self.assertFalse((self.packages / "npm/refused/index.json").exists())
        self.assertTrue((self.packages / "npm/one/one-1.0.0.tgz").exists())

    def test_refuses_content_that_does_not_match_a_hash(self):
        for text in (lock("changed"), lock("one", integrity=OTHER)):
            answer, failed = server.fetch_lock(text, str(self.packages))
            self.assertTrue(failed)
            self.assertIn("doesn't match its published hash", answer)
        self.assertEqual([f for _, _, files in os.walk(self.packages) for f in files], [])

    def test_refuses_names_that_leave_the_folder(self):
        for name in ("../../x", "a/../../b", ".hidden", "a/b/c"):
            text, failed = server.fetch_lock(json.dumps({"packages": {"node_modules/x": {"name": name, "version": "1.0.0", "integrity": GOOD}}}), str(self.packages))
            self.assertTrue(failed, name)
            self.assertIn("doesn't come from an npm registry", text)

    def test_skips_optional_packages_for_other_systems(self):
        text, failed = server.fetch_lock(lock("one", optional=True, os=["darwin"]), str(self.packages))
        self.assertFalse(failed)
        self.assertIn("0 new, 0 already", text)

    def test_refuses_options_addresses_and_foreign_registries(self):
        for args in ({"ecosystem": "npm", "packages": ["--registry=https://x"]}, {"ecosystem": "npm", "packages": ["git+https://x/y"]},
                     {"ecosystem": "npm", "packages": ["a@npm:b"]}, {"ecosystem": "npm", "packages": ["./x"]},
                     {"ecosystem": "pypi", "packages": ["-r x.txt"], "python_version": "3.14"}, {"ecosystem": "pypi", "packages": ["a @ https://x"], "python_version": "3.14"},
                     {"ecosystem": "pypi", "packages": ["a"], "python_version": "3.14 --pre"}, {"ecosystem": "pypi", "packages": ["a"]},
                     {"ecosystem": "powershell", "packages": ["a/b"]}, {"ecosystem": "powershell", "packages": ["a',Version='1"]},
                     {"ecosystem": "powershell", "packages": ["a@latest"]}, {"ecosystem": "npm", "packages": []}, {"ecosystem": "npm", "packages": "a"}, {"ecosystem": "gem", "packages": ["a"]}):
            with self.subTest(args), mock.patch.object(server.subprocess, "run", side_effect=AssertionError("it ran")):
                self.assertTrue(self.call("fetch_packages", **args)[1])
        for image in ("ghcr.io/a/b", "localhost:5000/a", "../a", "A", ""):
            with self.subTest(image):
                self.assertIn("isn't the name of an image", self.call("fetch_image", image=image)[0])

    def modules(self):
        folder = self.packages / "powershell"
        return sorted(os.listdir(folder)) if folder.is_dir() else []

    def test_gets_the_newest_module_that_is_no_preview_and_not_withdrawn(self):
        text, failed = self.call("fetch_packages", ecosystem="powershell", packages=["paged"])
        self.assertFalse(failed, text)
        self.assertIn("1 new, 0 already there.\nNew: Paged@1.10.0", text)
        self.assertEqual(self.modules(), ["Paged.1.10.0.nupkg"])
        self.assertIn("0 new, 1 already", self.call("fetch_packages", ecosystem="powershell", packages=["Paged"])[0])
        self.assertIn("powershell Paged.1.10.0.nupkg", self.call("list_packages")[0])

    def test_gets_the_module_version_that_was_asked_for(self):
        self.assertFalse(self.call("fetch_packages", ecosystem="powershell", packages=["Paged@2.0.0-beta1"])[1])
        self.assertEqual(self.modules(), ["Paged.2.0.0-beta1.nupkg"])
        text, failed = self.call("fetch_packages", ecosystem="powershell", packages=["Paged@9.0"])
        self.assertTrue(failed)
        self.assertIn("Paged@9.0: the repository answered 404", text)

    def test_gets_what_a_module_needs_and_names_what_is_refused(self):
        text, failed = self.call("fetch_packages", ecosystem="powershell", packages=["Needy"])
        self.assertTrue(failed)
        self.assertIn("refuses 1: Refused@1.0.0", text)
        self.assertEqual(self.modules(), ["Needy.1.0.0.nupkg", "Paged.1.9.0.nupkg"])

    def test_keeps_no_module_without_its_published_hash(self):
        for name, reason in (("Changed", "doesn't match its published hash"), ("Unhashed", "no published hash"), ("Escaping", "name that isn't valid"),
                             ("Typed", "document type"), ("Missing", "no such version")):
            with self.subTest(name):
                text, failed = self.call("fetch_packages", ecosystem="powershell", packages=[name])
                self.assertTrue(failed)
                self.assertIn(reason, text)
        self.assertEqual(self.modules(), [])

    def test_asks_only_what_the_rules_of_nexus_allow(self):
        self.call("fetch_packages", ecosystem="powershell", packages=["Paged", "Paged@1.9.0"])
        self.assertEqual({path.partition("?")[0] for path in self.web.asked},
                         {"/FindPackagesById()", "/Packages(Id='Paged',Version='1.9.0')", "/Paged/1.10.0", "/Paged/1.9.0"})

    def test_reads_ranges_of_versions(self):
        for text, inside, outside in (("", ["0.1"], []), ("1.2", ["1.2.0", "3.0"], ["1.1.9"]), ("[1.2]", ["1.2.0.0"], ["1.2.1"]), ("[1.0, 2.0)", ["1.0", "1.10"], ["2.0", "0.9"]),
                                      ("(1.0, ]", ["1.0.0.1"], ["1.0"]), ("(, 2.0]", ["2.0"], ["2.0.1"])):
            with self.subTest(text):
                fits = server.in_range(text)
                self.assertTrue(all(map(fits, inside)))
                self.assertFalse(any(map(fits, outside)))
        for text in ("1.0,2.0", "[1.0", "[a, b]", "[1,2,3]"):
            with self.subTest(text), self.assertRaises(server.Refused):
                server.in_range(text)

    def test_reads_only_normal_files_of_the_project(self):
        (self.project / "link.json").symlink_to("/etc/hostname")
        os.mkfifo(self.project / "pipe.json")
        for path in ("/project/link.json", "/project/../../etc/hostname", "/etc/hostname", "/project/pipe.json", "/project/missing.json"):
            with self.subTest(path):
                self.assertTrue(self.call("fetch_project", path=path)[1])

    def test_requirements_lose_comments_and_hashes_and_keep_options_to_be_refused(self):
        self.assertEqual(server.read_requirements("a==1 \\\n  --hash=sha256:00  # x\n\n# y\nb>=2\n--index-url https://x\n"), ["a==1", "b>=2", "--index-url https://x"])

    def test_orders_versions_as_npm_does(self):
        self.assertEqual(max(["1.0.0-rc.10", "1.0.0-rc.9"], key=server.version_key), "1.0.0-rc.10")
        self.assertEqual(max(["1.10.0", "1.9.0", "2.0.0-beta"], key=server.version_key), "1.10.0")

    def test_answers_the_protocol(self):
        lines = [{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}}, {"jsonrpc": "2.0", "method": "notifications/initialized"},
                 {"jsonrpc": "2.0", "id": 2, "method": "tools/list"}, {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "list_packages"}},
                 {"jsonrpc": "2.0", "id": 4, "method": "nothing"}]
        run = subprocess.run([sys.executable, "-I", "-B", str(ROOT / "packages/package-server.py"), str(self.packages), str(self.project)],
                             input="\n".join(map(json.dumps, lines)) + "\nnot json\n", capture_output=True, text=True, timeout=30, check=True)
        answers = [json.loads(line) for line in run.stdout.splitlines()]
        self.assertEqual([a["id"] for a in answers], [1, 2, 3, 4, None])
        self.assertEqual([t["name"] for t in answers[1]["result"]["tools"]], ["fetch_packages", "fetch_project", "fetch_image", "list_packages"])
        self.assertEqual(answers[2]["result"]["content"][0]["text"], "Nothing yet.")


class PackageRegistry(unittest.TestCase):
    def test_serves_only_indexes_and_archives(self):
        with tempfile.TemporaryDirectory() as folder:
            os.makedirs(Path(folder, "npm/@a/b"))
            Path(folder, "npm/@a/b/index.json").write_text("{}")
            Path(folder, "npm/@a/b/b-1.0.0.tgz").write_bytes(CONTENT)
            Path(folder, "secret.tgz").write_bytes(b"no")
            process = subprocess.Popen([sys.executable, "-I", "-B", str(ROOT / "worker/package-registry.py"), str(Path(folder, "npm")), "0"], stdout=subprocess.PIPE, text=True)
            try:
                port = process.stdout.readline().strip(" .\n").rpartition(" ")[2]
                opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
                for path in ("/@a/b", "/@a%2fb", "/@a/b/-/b-1.0.0.tgz"):
                    self.assertEqual(opener.open(f"http://127.0.0.1:{port}{path}", timeout=5).status, 200, path)
                for path in ("/", "/x", "/../secret.tgz", "/@a/b/-/../../../secret.tgz", "/@a/b/-/%2e%2e%2f%2e%2e%2f%2e%2e%2fsecret.tgz", "/@a/b/-/index.json"):
                    with self.assertRaises(urllib.error.HTTPError) as caught:
                        opener.open(f"http://127.0.0.1:{port}{path}", timeout=5)
                    self.assertEqual(caught.exception.code, 404, path)
                    caught.exception.close()
            finally:
                process.kill()
                process.wait()
                process.stdout.close()


if __name__ == "__main__":
    unittest.main()
