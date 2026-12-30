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

"""package-server: gets packages and images from the artifact repository for one agent's worker.

Usage: package-server PACKAGES PROJECT

The MCP gateway starts it on the host, in a container, and attaches it to control only. It reads the
addresses of the repository from REPOSITORY_NPM, REPOSITORY_PYPI, REPOSITORY_POWERSHELL and REPOSITORY_DOCKER,
and writes only to PACKAGES, which the worker sees read-only. PROJECT is read-only here, and its content is untrusted.

npm and pip only work out which files are needed. They run no code of a package. This program then
downloads each file and checks its hash, so that one answer can name every file the repository refuses.
"""
import base64
import hashlib
import io
import json
import os
import platform
import re
import stat
import subprocess  # nosec B404: npm and pip, with checked arguments and no shell
import sys
import tarfile
import tempfile
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ElementTree  # nosec B405: read_feed refuses a document type, which the known attacks need

VERSIONS = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")
MAX_JSON = 100_000_000   # bytes of metadata
MAX_INPUT = 50_000_000   # bytes of a lock file
CHUNK = 1 << 20
WAIT = 60                # seconds without any data
RESOLVE_WAIT = 600       # seconds for npm or pip to work out the dependencies
PUBLIC_NPM = "https://registry.npmjs.org"   # npm replaces this host with the registry it is set to use
CPU = {"x86_64": ("x64", "amd64", "x86_64"), "aarch64": ("arm64", "arm64", "aarch64")}

NPM_NAME = r"(?:@[a-z0-9~-][a-z0-9._~-]*/)?[A-Za-z0-9~-][A-Za-z0-9._~-]*"
NPM_SPEC = re.compile(rf"({NPM_NAME})(?:@([A-Za-z0-9.^~<>=|*+ -]+))?")
NPM_VERSION = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.+-]+)?")
PYPI_SPEC = re.compile(r"[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?(?:\[[A-Za-z0-9,._ -]+\])?\s*(?:[<>=!~][A-Za-z0-9.*+!<>=~, -]*)?(?:;[^@/\\]*)?")
MODULE_VERSION = r"[0-9]+(?:\.[0-9]+){0,3}(?:-[0-9A-Za-z.-]+)?"
MODULE_SPEC = re.compile(rf"([A-Za-z0-9_][A-Za-z0-9._-]*)(?:@({MODULE_VERSION}))?")
MAX_PAGES = 100          # of the list of versions of one module
MAX_MODULES = 500        # in one request, with the modules they need
ATOM, DATA = "{http://www.w3.org/2005/Atom}", "{http://schemas.microsoft.com/ado/2007/08/dataservices}"
FILE_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+-]*")
IMAGE = re.compile(r"([a-z0-9]+(?:[._-]+[a-z0-9]+)*(?:/[a-z0-9]+(?:[._-]+[a-z0-9]+)*)*)(?::([A-Za-z0-9_][A-Za-z0-9._-]{0,127}))?(?:@(sha256:[0-9a-f]{64}))?")
DIGEST = re.compile(r"sha256:[0-9a-f]{64}")

S, LIST = {"type": "string"}, {"type": "array", "items": {"type": "string"}, "minItems": 1, "maxItems": 200}
PYTHON = {**S, "description": "The worker's Python version, such as 3.14. 'python3 -V' in the worker shows it. For PyPI only."}
TOOLS = [
    {"name": "fetch_packages",
     "description": "Get npm or PyPI packages or PowerShell modules with their dependencies from the artifact repository, for the worker. "
                    "Afterwards 'npm install', 'pip install' or 'Install-PSResource' in the worker finds them.",
     "inputSchema": {"type": "object", "required": ["ecosystem", "packages"], "properties": {
         "ecosystem": {**S, "enum": ["npm", "pypi", "powershell"]},
         "packages": {**LIST, "description": "Names, each with an optional version: express@5, requests>=2.32, Pester@6.3.0."},
         "python_version": PYTHON}}},
    {"name": "fetch_project",
     "description": "Get everything that a package-lock.json or requirements.txt in the project names, for the worker.",
     "inputSchema": {"type": "object", "required": ["path"], "properties": {
         "path": {**S, "description": "Path below /project, such as /project/site/package-lock.json."},
         "python_version": PYTHON}}},
    {"name": "fetch_image",
     "description": "Get a container image from the artifact repository, for Docker in the worker. "
                    "The answer has the 'docker load' command to run there.",
     "inputSchema": {"type": "object", "required": ["image"], "properties": {
         "image": {**S, "description": "Such as postgres:18 or grafana/grafana."}}}},
    {"name": "list_packages",
     "description": "List the packages and images that the worker already has in /packages.",
     "inputSchema": {"type": "object", "properties": {}}},
]


class Refused(Exception):
    """A message for the agent: something in the request, or an answer of the repository."""


class NoForwardedToken(urllib.request.HTTPRedirectHandler):
    """A registry can send a download to another host. The token for the registry must not go there."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        new = super().redirect_request(req, fp, code, msg, headers, newurl)
        if new and urllib.parse.urlsplit(newurl).netloc != urllib.parse.urlsplit(req.full_url).netloc:
            new.remove_header("Authorization")
        return new


opener = urllib.request.build_opener(NoForwardedToken())


def request(url: str, headers: dict | None = None):
    if not url.startswith(("https://", "http://")):
        raise Refused(f"{url} isn't a web address.")
    return opener.open(urllib.request.Request(url, headers=headers or {}), timeout=WAIT)


def get_json(url: str, headers: dict | None = None):
    with request(url, headers) as answer:
        data = answer.read(MAX_JSON + 1)
    if len(data) > MAX_JSON:
        raise Refused(f"The answer for {url} is too large.")
    return json.loads(data), data


def save(folder: str, name: str, source, check) -> int:
    """Copy source to folder/name. The file appears there only when it is complete and check(hashes) accepts it."""
    os.makedirs(folder, mode=0o755, exist_ok=True)
    hashes = {h: hashlib.new(h, usedforsecurity=h != "sha1") for h in ("sha1", "sha256", "sha384", "sha512")}
    size = 0
    handle, part = tempfile.mkstemp(prefix=".part-", dir=folder)
    try:
        with os.fdopen(handle, "wb") as out:
            while chunk := source.read(CHUNK):
                size += len(chunk)
                out.write(chunk)
                for value in hashes.values():
                    value.update(chunk)
        check(hashes)
        os.chmod(part, 0o644)
        os.replace(part, os.path.join(folder, name))
    finally:
        if os.path.exists(part):
            os.unlink(part)
    return size


def save_json(folder: str, name: str, value) -> None:
    save(folder, name, io.BytesIO(json.dumps(value, separators=(",", ":")).encode()), lambda hashes: None)


class Fetch:
    """What one call got, what was there already, and what it could not get, for the answer."""

    def __init__(self):
        self.got, self.had, self.refused, self.failed = [], [], [], []

    def attempt(self, label: str, action) -> bool:
        try:
            (self.got if action() else self.had).append(label)
            return True
        except (OSError, ValueError, KeyError, Refused) as problem:
            self.note(label, problem)
        return False

    def note(self, label: str, problem: Exception) -> None:
        if not isinstance(problem, urllib.error.HTTPError):
            self.failed.append(f"{label}: {problem}")
            return
        if problem.code in (401, 403):
            self.refused.append(label)
        else:
            self.failed.append(f"{label}: the repository answered {problem.code}")
        problem.close()

    def answer(self, after: str) -> tuple[str, bool]:
        lines = [f"{len(self.got)} new, {len(self.had)} already there."]
        if self.got:
            lines.append("New: " + shorten(self.got))
        if self.refused:
            lines.append(f"The artifact repository refuses {len(self.refused)}: {shorten(self.refused, 400)}")
            lines.append("Its owner decides what it serves. Tell the user these names; don't look for another way to get them.")
        if self.failed:
            lines.append("Failed: " + shorten(self.failed))
        bad = bool(self.refused or self.failed)
        lines.append("Incomplete, so an installation will fail." if bad else after)
        return "\n".join(lines), bad


def shorten(names: list, limit: int = 60) -> str:
    names = sorted(set(names))
    return ", ".join(names[:limit]) + (f" and {len(names) - limit} more" if len(names) > limit else "")


def address(kind: str) -> str:
    value = os.environ.get("REPOSITORY_" + kind.upper(), "").rstrip("/")
    if not value:
        raise Refused(f"The settings name no {kind} address of an artifact repository.")
    return value


def resolve(command: list, what: str) -> str:
    """Run npm or pip in an empty folder, which runs no code of a package, and return what it prints."""
    with tempfile.TemporaryDirectory() as home:
        env = {"PATH": os.environ["PATH"], "HOME": home, "NO_PROXY": os.environ.get("NO_PROXY", "")}
        if what == "npm":
            with open(os.path.join(home, "package.json"), "w", encoding="utf-8") as f:
                json.dump({"name": "fetch", "version": "1.0.0", "private": True}, f)
        try:
            run = subprocess.run(command, cwd=home, env=env, capture_output=True, text=True,  # nosec B603
                                 timeout=RESOLVE_WAIT, stdin=subprocess.DEVNULL, check=False)
        except subprocess.TimeoutExpired:
            raise Refused(f"{what} didn't work out the dependencies within {RESOLVE_WAIT} seconds.") from None
        if run.returncode:
            raise Refused(f"{what} couldn't work out the dependencies:\n{run.stderr.strip()[-3000:]}")
        if what == "npm":
            with open(os.path.join(home, "package-lock.json"), encoding="utf-8") as f:
                return f.read()
        return run.stdout


# --- npm ------------------------------------------------------------------------------------------

def check_integrity(expected: list):
    """A check for save: the strongest hash of each expected value must match. No value is an error."""
    def check(hashes: dict) -> None:
        if not expected:
            raise Refused("it has no published hash")
        for value in expected:
            known = [part.partition("-") for part in value.split() if part.partition("-")[0] in hashes]
            if not known:
                raise Refused("it has no published hash of a known kind")
            best = max((part[0] for part in known), key=lambda kind: int(kind[3:]))
            wanted = {part[2].partition("?")[0] for part in known if part[0] == best}
            if base64.b64encode(hashes[best].digest()).decode() not in wanted:
                raise Refused("its content doesn't match its published hash")
    return check


def version_key(version: str) -> tuple:
    core, _, pre = version.partition("+")[0].partition("-")
    parts = tuple((0, int(p), "") if p.isdigit() else (1, 0, p) for p in pre.split(".")) if pre else ()
    return not pre, tuple(int(p) for p in core.split(".")), parts


KEPT = ("name", "version", "dependencies", "optionalDependencies", "peerDependencies", "peerDependenciesMeta", "bundleDependencies",
        "bundledDependencies", "bin", "directories", "engines", "os", "cpu", "libc", "hasInstallScript", "deprecated")


class Npm:
    def __init__(self, packages: str):
        self.folder = os.path.join(packages, "npm")
        self.upstream: dict = {}

    def get(self, name: str, version: str, integrity: str | None) -> bool:
        base = name.rpartition("/")[2]
        file = f"{base}-{version}.tgz"
        folder = os.path.join(self.folder, *name.split("/"))
        index = os.path.join(folder, "index.json")
        known = {"name": name, "dist-tags": {}, "versions": {}}
        if os.path.exists(index):
            with open(index, encoding="utf-8") as f:
                known = json.load(f)
        if version in known["versions"] and os.path.exists(os.path.join(folder, file)):
            had = known["versions"][version]["dist"].get("integrity")
            if integrity and had and not set(integrity.split()) & set(had.split()):
                raise Refused("the lock file names another content for this version")
            return False
        if name not in self.upstream:
            self.upstream[name] = get_json(f"{address('npm')}/{name.replace('/', '%2f')}")[0]
        published = self.upstream[name]
        entry = published["versions"].get(version)
        if not entry:
            raise Refused("the repository has no such version")
        dist = entry["dist"]
        own = dist.get("integrity") or ("sha1-" + base64.b64encode(bytes.fromhex(dist["shasum"])).decode() if dist.get("shasum") else None)
        url = dist["tarball"]
        if not url.startswith(address("npm") + "/"):
            url = f"{address('npm')}/{name}/-/{file}"
        with request(url) as source:
            save(folder, file, source, check_integrity([value for value in (own, integrity) if value]))
        kept = {key: entry[key] for key in KEPT if key in entry}
        kept["dist"] = {"tarball": f"{PUBLIC_NPM}/{name}/-/{file}", "integrity": own}
        known["versions"][version] = kept
        latest = published.get("dist-tags", {}).get("latest")
        known["dist-tags"] = {"latest": latest if latest in known["versions"] else max(known["versions"], key=version_key)}
        save_json(folder, "index.json", known)
        return True


def fits(entry: dict) -> bool:
    """Whether the worker's system can use an optional package, by the rules of npm for os, cpu and libc."""
    own = {"os": "linux", "cpu": CPU.get(platform.machine(), ("?",))[0], "libc": "glibc"}
    for key, value in own.items():
        listed = entry.get(key) or []
        listed = [listed] if isinstance(listed, str) else listed
        if "!" + value in listed or ([x for x in listed if not x.startswith("!")] and value not in listed and "any" not in listed):
            return False
    return True


def fetch_lock(text: str, packages: str) -> tuple[str, bool]:
    lock = json.loads(text)
    if not isinstance(lock, dict) or not isinstance(lock.get("packages"), dict):
        raise Refused("This isn't a package-lock.json of npm 7 or later. 'npm install --package-lock-only' makes one.")
    npm, fetch, seen = Npm(packages), Fetch(), set()
    for place, entry in sorted(lock["packages"].items()):
        if "node_modules/" not in place or entry.get("link") or entry.get("inBundle") or (entry.get("optional") and not fits(entry)):
            continue
        name = entry.get("name") or place.rpartition("node_modules/")[2]
        version = str(entry.get("version", ""))
        label = f"{name}@{version}"
        if label in seen:
            continue
        seen.add(label)
        source = str(entry.get("resolved", ""))
        if not re.fullmatch(NPM_NAME, name) or not NPM_VERSION.fullmatch(version) or (source and not source.startswith(("https://", "http://"))):
            fetch.failed.append(f"{label[:200]}: it doesn't come from an npm registry")
            continue
        fetch.attempt(label, lambda n=name, v=version, i=entry.get("integrity"): npm.get(n, v, i))
    return fetch.answer("Run 'npm ci' or 'npm install' in the worker.")


def fetch_npm(specs: list, packages: str) -> tuple[str, bool]:
    for spec in specs:
        if not NPM_SPEC.fullmatch(spec):
            raise Refused(f"'{spec[:200]}' isn't the name of an npm package with an optional version.")
    lock = resolve(["npm", "install", "--package-lock-only", "--ignore-scripts", "--no-audit", "--no-fund", "--no-update-notifier",
                    "--registry", address("npm") + "/", "--", *specs], "npm")
    return fetch_lock(lock, packages)


# --- PyPI -----------------------------------------------------------------------------------------

def fetch_pypi(specs: list, python: str | None, packages: str) -> tuple[str, bool]:
    if not python or not re.fullmatch(r"3\.[0-9]{1,2}", python):
        raise Refused("PyPI needs python_version, the worker's version, such as 3.14. 'python3 -V' in the worker shows it.")
    for spec in specs:
        if not PYPI_SPEC.fullmatch(spec):
            raise Refused(f"'{spec[:200]}' isn't the name of a PyPI package with an optional version. Addresses and options aren't accepted.")
    machine = CPU.get(platform.machine(), ("", "", platform.machine()))[2]
    systems = [f"manylinux_2_{minor}_{machine}" for minor in range(41, 4, -1)] + [f"{old}_{machine}" for old in ("manylinux2014", "manylinux2010", "manylinux1", "linux")]
    index = address("pypi")
    trusted = ["--trusted-host", urllib.parse.urlsplit(index).netloc] if index.startswith("http://") else []
    report = json.loads(resolve(
        [sys.executable, "-I", "-m", "pip", "--isolated", "install", "--dry-run", "--quiet", "--report", "-", "--ignore-installed", "--no-cache-dir",
         "--disable-pip-version-check", "--only-binary", ":all:", "--python-version", python, *trusted, "--index-url", index + "/",
         *(part for system in systems for part in ("--platform", system)), "--", *specs], "pip"))
    folder, fetch = os.path.join(packages, "pypi"), Fetch()
    for item in report["install"]:
        info = item["download_info"]
        name = urllib.parse.unquote(urllib.parse.urlsplit(info["url"]).path.rpartition("/")[2])
        wanted = info.get("archive_info", {}).get("hashes", {}).get("sha256")

        def get(url=info["url"], name=name, wanted=wanted) -> bool:
            if not FILE_NAME.fullmatch(name) or not name.endswith(".whl"):
                raise Refused("it isn't a wheel")
            if not wanted:
                raise Refused("it has no published hash")
            if os.path.exists(os.path.join(folder, name)):
                return False

            def check(hashes: dict) -> None:
                if hashes["sha256"].hexdigest() != wanted:
                    raise Refused("its content doesn't match its published hash")
            with request(url) as source:
                save(folder, name, source, check)
            return True
        fetch.attempt(f"{item['metadata']['name']}=={item['metadata']['version']}", get)
    return fetch.answer("Run 'pip install' in the worker.")


def read_requirements(text: str) -> list:
    specs = []
    for line in text.replace("\\\r\n", " ").replace("\\\n", " ").splitlines():
        line = re.sub(r"(^|\s)#.*", "", line)
        line = re.sub(r"\s--hash=\S+", "", line).strip()   # pip checks these in the worker
        if line:
            specs.append(line)
    if not specs:
        raise Refused("The file names no package.")
    return specs


# --- PowerShell -----------------------------------------------------------------------------------
# The PowerShell Gallery offers the NuGet v2 protocol only: https://learn.microsoft.com/powershell/gallery/

def read_feed(url: str) -> tuple[list, str]:
    """The modules that one page of the feed describes, and the address of its next page."""
    with request(url) as answer:
        data = answer.read(MAX_JSON + 1)
    if len(data) > MAX_JSON:
        raise Refused(f"The answer for {url} is too large.")
    text = data.decode("utf-8-sig")
    if "<!DOCTYPE" in text or "<!ENTITY" in text:
        raise Refused(f"The answer for {url} has a document type, which a feed doesn't need.")
    try:
        root = ElementTree.fromstring(text)  # nosec B314: see the import
    except ElementTree.ParseError:
        raise Refused(f"The answer for {url} isn't a NuGet feed.") from None
    found = []
    for entry in [root] if root.tag == ATOM + "entry" else root.findall(ATOM + "entry"):
        item = {part.tag[len(DATA):]: (part.text or "").strip() for part in entry.iter() if part.tag.startswith(DATA)}
        content = entry.find(ATOM + "content")
        item["Id"] = item.get("Id") or (entry.findtext(ATOM + "title") or "").strip()
        item["Version"] = item.get("NormalizedVersion") or item.get("Version", "")
        item["Source"] = content.get("src", "") if content is not None else ""
        found.append(item)
    following = [link.get("href", "") for link in root.findall(ATOM + "link") if link.get("rel") == "next"]
    return found, following[0] if following else ""


def module_key(version: str) -> tuple:
    core, _, pre = version.partition("-")
    numbers = [int(part) for part in core.split(".")]
    parts = tuple((0, int(p), "") if p.isdigit() else (1, 0, p.lower()) for p in pre.split(".")) if pre else ()
    return tuple(numbers + [0] * (4 - len(numbers))), not pre, parts


def in_range(text: str):
    """A test for versions, from the NuGet notation: 1.0 is a minimum, [1.0] is exact, and [1.0, 2.0) has two ends."""
    text = text.strip()
    if not text:
        return lambda version: True
    if re.fullmatch(MODULE_VERSION, text):
        return lambda version: module_key(version) >= module_key(text)
    ends = [end.strip() for end in text[1:-1].split(",")]
    if text[0] not in "[(" or text[-1] not in "])" or len(ends) > 2 or not all(re.fullmatch(MODULE_VERSION, end) for end in ends if end):
        raise Refused(f"'{text[:100]}' isn't a range of versions")
    low, high = ends[0], ends[-1]

    def test(version: str) -> bool:
        key = module_key(version)
        above = not low or key > module_key(low) or (text[0] == "[" and key == module_key(low))
        below = not high or key < module_key(high) or (text[-1] == "]" and key == module_key(high))
        return above and below
    return test


def find_module(name: str, version: str, wanted: str) -> dict:
    """What the feed says about one version of a module, or else about the newest one in a range that is no preview."""
    if version:
        url = f"{address('powershell')}/Packages(Id='{name}',Version='{version}')"
    else:
        url = f"{address('powershell')}/FindPackagesById()?id='{name}'"
    fits, found, pages = in_range(wanted), [], 0
    while url:
        pages += 1
        if pages > MAX_PAGES:
            raise Refused(f"its list of versions has more than {MAX_PAGES} pages")
        items, url = read_feed(url)
        found += [item for item in items if item["Id"].lower() == name.lower() and re.fullmatch(MODULE_VERSION, item["Version"])]
    if version:
        found = [item for item in found if module_key(item["Version"]) == module_key(version)]
    else:
        # The Gallery gives a version that its owner withdrew the year 1900.
        found = [item for item in found if "-" not in item["Version"] and not item.get("Published", "").startswith("1900-") and fits(item["Version"])]
    if not found:
        raise Refused("the repository has no such version")
    return max(found, key=lambda item: module_key(item["Version"]))


def fetch_powershell(specs: list, packages: str) -> tuple[str, bool]:
    waiting = []
    for spec in specs:
        match = MODULE_SPEC.fullmatch(spec)
        if not match:
            raise Refused(f"'{spec[:200]}' isn't the name of a PowerShell module with an optional version.")
        waiting.append((match[1], match[2] or "", ""))
    address("powershell")
    folder, fetch, asked, done = os.path.join(packages, "powershell"), Fetch(), set(), set()
    while waiting:
        name, version, wanted = waiting.pop(0)
        if (name.lower(), version, wanted) in asked:
            continue
        asked.add((name.lower(), version, wanted))
        if len(asked) > MAX_MODULES:
            raise Refused(f"The request needs more than {MAX_MODULES} modules.")
        try:
            item = find_module(name, version, wanted)
            # Such as Az.Accounts:[2.12.0, ):|Pester:: with a name, a range and a framework in each part.
            for part in filter(None, item.get("Dependencies", "").split("|")):
                needed, _, rest = part.partition(":")
                if not MODULE_SPEC.fullmatch(needed):
                    raise Refused("it needs a module with a name that isn't valid")
                waiting.append((needed, "", rest.partition(":")[0].strip()))
        except (OSError, ValueError, KeyError, Refused) as problem:
            fetch.note(f"{name}@{version}" if version else f"{name} {wanted}".strip(), problem)
            continue
        file = f"{item['Id']}.{item['Version']}.nupkg"
        if file.lower() in done:
            continue
        done.add(file.lower())

        def get(item=item, file=file) -> bool:
            if os.path.exists(os.path.join(folder, file)):
                return False
            kind, published = item.get("PackageHashAlgorithm", "").lower(), item.get("PackageHash", "")
            if kind not in ("sha256", "sha512") or not published:
                raise Refused("it has no published hash of a known kind")

            def check(hashes: dict) -> None:
                if base64.b64encode(hashes[kind].digest()).decode() != published:
                    raise Refused("its content doesn't match its published hash")
            with request(item["Source"]) as source:
                save(folder, file, source, check)
            return True
        fetch.attempt(f"{item['Id']}@{item['Version']}", get)
    return fetch.answer("Run 'Install-PSResource' in the worker.")


# --- Images ---------------------------------------------------------------------------------------

INDEXES = ("application/vnd.oci.image.index.v1+json", "application/vnd.docker.distribution.manifest.list.v2+json")
MANIFESTS = ("application/vnd.oci.image.manifest.v1+json", "application/vnd.docker.distribution.manifest.v2+json")


class Registry:
    """The pull half of the registry protocol, for one image, without an account."""

    def __init__(self, name: str):
        parts = urllib.parse.urlsplit(address("docker"))
        self.host = f"{parts.scheme}://{parts.netloc}"
        self.base = f"{self.host}/v2{parts.path}/{name}"
        self.headers = {"Accept": ", ".join(INDEXES + MANIFESTS)}

    def open(self, path: str):
        try:
            return request(self.base + path, self.headers)
        except urllib.error.HTTPError as problem:
            challenge = problem.headers.get("WWW-Authenticate", "")
            if problem.code != 401 or not challenge.lower().startswith("bearer ") or "Authorization" in self.headers:
                raise
        fields = dict(re.findall(r'(\w+)="([^"]*)"', challenge))
        realm = fields.pop("realm", "")
        if not realm.startswith("https://") and urllib.parse.urlsplit(realm).netloc != urllib.parse.urlsplit(self.host).netloc:
            raise Refused("the repository names a sign-in address without https")
        query = urllib.parse.urlencode({key: fields[key] for key in ("service", "scope") if key in fields})
        token = get_json(f"{realm}?{query}")[0]
        self.headers["Authorization"] = "Bearer " + (token.get("token") or token["access_token"])
        return request(self.base + path, self.headers)

    def manifest(self, reference: str) -> tuple[dict, bytes, str]:
        with self.open("/manifests/" + reference) as answer:
            data = answer.read(MAX_JSON)
        digest = "sha256:" + hashlib.sha256(data).hexdigest()
        if reference.startswith("sha256:") and digest != reference:
            raise Refused("the manifest doesn't match its digest")
        return json.loads(data), data, digest


def fetch_image(text: str, packages: str) -> tuple[str, bool]:
    match = IMAGE.fullmatch(text)
    if not match or "." in text.partition("/")[0] and "/" in text:
        raise Refused(f"'{text[:200]}' isn't the name of an image without a registry, such as postgres:18.")
    short, tag, digest = match.groups()
    name = short if "/" in short else "library/" + short
    registry = Registry(name)
    fetch = Fetch()
    result = {}

    def get() -> bool:
        manifest, data, found = registry.manifest(digest or tag or "latest")
        if "manifests" in manifest:
            machine = CPU.get(platform.machine(), ("", "?"))[1]
            fitting = [m["digest"] for m in manifest["manifests"]
                       if m.get("platform", {}).get("os") == "linux" and m.get("platform", {}).get("architecture") == machine]
            if not fitting:
                raise Refused(f"it has no variant for linux/{machine}")
            manifest, data, found = registry.manifest(fitting[0])
        if manifest.get("mediaType", MANIFESTS[0]) not in MANIFESTS or "config" not in manifest:
            raise Refused("it isn't a container image")
        file = f"{name.replace('/', '_')}_{tag or 'latest'}_{found[7:19]}.tar"
        result["file"] = file
        folder = os.path.join(packages, "docker")
        if os.path.exists(os.path.join(folder, file)):
            return False
        blobs = {b["digest"]: b for b in [manifest["config"], *manifest["layers"]]}
        if not all(DIGEST.fullmatch(d) for d in blobs):
            raise Refused("its manifest names a digest of an unknown kind")
        os.makedirs(folder, mode=0o755, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix=".part-", dir=folder) as work:
            for blob in blobs:
                def check(hashes: dict, blob=blob) -> None:
                    if hashes["sha256"].hexdigest() != blob[7:]:
                        raise Refused("a layer doesn't match its digest")
                with registry.open("/blobs/" + blob) as source:
                    save(work, blob[7:], source, check)
            tags = [f"{short}:{tag or 'latest'}"] if tag or not digest else []
            path = "blobs/sha256/"
            described = {"mediaType": manifest.get("mediaType", MANIFESTS[0]), "digest": found, "size": len(data)}
            if tags:
                described["annotations"] = {"io.containerd.image.name": f"docker.io/{name}:{tag or 'latest'}", "org.opencontainers.image.ref.name": tag or "latest"}
            files = {"oci-layout": {"imageLayoutVersion": "1.0.0"},
                     "index.json": {"schemaVersion": 2, "manifests": [described]},
                     "manifest.json": [{"Config": path + manifest["config"]["digest"][7:], "RepoTags": tags,
                                        "Layers": [path + layer["digest"][7:] for layer in manifest["layers"]]}]}
            whole = os.path.join(work, "image")
            with tarfile.open(whole, "w") as tar:
                for inner, value in [(path + found[7:], data)] + [(key, json.dumps(value).encode()) for key, value in files.items()]:
                    header = tarfile.TarInfo(inner)
                    header.size, header.mode = len(value), 0o644
                    tar.addfile(header, io.BytesIO(value))
                for blob in blobs:
                    header = tarfile.TarInfo(path + blob[7:])
                    with open(os.path.join(work, blob[7:]), "rb") as source:
                        header.size, header.mode = os.fstat(source.fileno()).st_size, 0o644
                        tar.addfile(header, source)
            os.chmod(whole, 0o644)
            os.replace(whole, os.path.join(folder, file))
        return True
    fetch.attempt(text, get)
    return fetch.answer(f"Run 'docker load -i /packages/docker/{result.get('file')}' in the worker.")


# --- Tools ----------------------------------------------------------------------------------------

def read_project(path: str, project: str) -> tuple[str, str]:
    """A file of the project. The worker writes there, so refuse links out of it, special files and huge files."""
    inside = os.path.realpath(os.path.join(project, os.path.relpath(path, "/project") if os.path.isabs(path) else path))
    if os.path.commonpath([inside, os.path.realpath(project)]) != os.path.realpath(project):
        raise Refused("The path must be below /project.")
    with open(os.open(inside, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as f:
        info = os.fstat(f.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_size > MAX_INPUT:
            raise Refused("That isn't a normal file of a usable size.")
        return os.path.basename(inside), f.read(MAX_INPUT).decode("utf-8")


def list_packages(packages: str) -> tuple[str, bool]:
    lines = []
    for folder, _, files in os.walk(os.path.join(packages, "npm")):
        if "index.json" in files:
            with open(os.path.join(folder, "index.json"), encoding="utf-8") as f:
                index = json.load(f)
            lines += [f"npm {index['name']}@{version}" for version in index["versions"]]
    for kind in ("pypi", "powershell", "docker"):
        folder = os.path.join(packages, kind)
        lines += [f"{kind} {name}" for name in (os.listdir(folder) if os.path.isdir(folder) else []) if not name.startswith(".")]
    return "\n".join(sorted(lines)[:2000]) or "Nothing yet.", False


def strings(value, what: str) -> list:
    if not isinstance(value, list) or not value or len(value) > 200 or not all(isinstance(item, str) for item in value):
        raise Refused(f"{what} must be a list of 1 to 200 names.")
    return [item.strip() for item in value]


def call(name: str, args: dict, packages: str, project: str) -> tuple[str, bool]:
    try:
        python = args.get("python_version")
        if name == "fetch_packages":
            specs = strings(args.get("packages"), "packages")
            if args.get("ecosystem") == "npm":
                return fetch_npm(specs, packages)
            if args.get("ecosystem") == "pypi":
                return fetch_pypi(specs, python, packages)
            if args.get("ecosystem") == "powershell":
                return fetch_powershell(specs, packages)
            raise Refused("ecosystem must be npm, pypi or powershell.")
        if name == "fetch_project":
            file, text = read_project(str(args.get("path") or ""), project)
            if file.endswith(".json"):
                return fetch_lock(text, packages)
            if file.endswith(".txt"):
                return fetch_pypi(read_requirements(text), python, packages)
            raise Refused("The path must name a package-lock.json or a requirements file ending in .txt.")
        if name == "fetch_image":
            return fetch_image(str(args.get("image") or "").strip(), packages)
        if name == "list_packages":
            return list_packages(packages)
        return f"Unknown tool {name}", True
    except (Refused, OSError, ValueError, KeyError, TypeError, AttributeError) as problem:
        return f"{type(problem).__name__}: {problem}" if not isinstance(problem, Refused) else str(problem), True


def send(message: dict) -> None:
    sys.stdout.write(json.dumps(message) + "\n")
    sys.stdout.flush()


def main() -> None:
    packages, project = (os.path.abspath(path) for path in sys.argv[1:3])
    # One request after the other: two that write the same index would lose an entry.
    for line in sys.stdin:
        try:
            message = json.loads(line)
        except ValueError:
            send({"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Invalid JSON"}})
            continue
        if not isinstance(message, dict) or message.get("id") is None or not message.get("method"):
            continue
        method, params, reply = message["method"], message.get("params") or {}, {"jsonrpc": "2.0", "id": message["id"]}
        if method == "initialize":
            asked = params.get("protocolVersion")
            reply["result"] = {"protocolVersion": asked if asked in VERSIONS else VERSIONS[0], "capabilities": {"tools": {}},
                               "serverInfo": {"name": "packages", "version": "1.0.0"}}
        elif method == "ping":
            reply["result"] = {}
        elif method == "tools/list":
            reply["result"] = {"tools": TOOLS}
        elif method == "tools/call":
            text, failed = call(params.get("name"), params.get("arguments") or {}, packages, project)
            reply["result"] = {"content": [{"type": "text", "text": text}], "isError": failed}
        else:
            reply["error"] = {"code": -32601, "message": f"Unknown method {method}"}
        send(reply)


if __name__ == "__main__":
    main()
