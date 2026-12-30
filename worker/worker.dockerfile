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

# Runs the code Claude writes. No Claude Code; keeps Docker and sudo.
# What it can reach is decided by the sandbox's network policy, not by this image.
# Setup makes the kit from this file: it fills in the line FROM, and adds packages.txt and made-from.json.
FROM sbx/shell:latest
USER root
# The packages from the settings, and what this image was made from, which setup compares with the settings.
# The folder is made first: COPY would give a folder it makes the mode of the files, which nobody else could open.
RUN mkdir -p -m 0755 /etc/crystal-sandbox
COPY --chown=root:root --chmod=0644 packages.txt made-from.json /etc/crystal-sandbox/
# Some packages replace files the base image changed, such as /etc/pam.d/su: keep the image's copy without asking.
RUN set -eu; \
    for tool in python3 git curl flock pgrep docker; do \
      command -v "$tool" >/dev/null || { echo "The image chosen for the worker has no $tool." >&2; exit 1; }; \
    done; \
    id agent >/dev/null; \
    if [ -s /etc/crystal-sandbox/packages.txt ]; then \
      apt-get update; \
      xargs -r -a /etc/crystal-sandbox/packages.txt apt-get install -y --no-install-recommends \
        -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold; \
      rm -rf /var/lib/apt/lists/*; \
    fi; \
    if command -v claude; then echo "The image or a package brings in Claude Code, which a worker must not have." >&2; exit 1; fi
# PowerShell, from Microsoft's own package repository, as its install page for Debian describes. An image that has it keeps
# its own. The repository is removed again: a worker can't reach it, and apt-get update would fail there.
# The package adds itself to /etc/shells, which Docker's image doesn't have.
RUN set -eu; \
    if ! command -v pwsh >/dev/null; then \
      . /etc/os-release; \
      curl -fsSL -o /tmp/microsoft.deb "https://packages.microsoft.com/config/$ID/$VERSION_ID/packages-microsoft-prod.deb" \
        || { echo "Microsoft has no package repository for $ID $VERSION_ID. Choose a worker image that has PowerShell." >&2; exit 1; }; \
      [ -e /etc/shells ] || printf '/bin/sh\n/bin/bash\n' > /etc/shells; \
      dpkg -i /tmp/microsoft.deb; \
      apt-get update; \
      apt-get install -y --no-install-recommends powershell; \
      apt-get purge -y packages-microsoft-prod; \
      rm -rf /tmp/microsoft.deb /var/lib/apt/lists/*; \
    fi
# Otherwise each start tries hosts that the worker can't reach.
ENV POWERSHELL_TELEMETRY_OPTOUT=1 POWERSHELL_UPDATECHECK=Off
# Setup turns this on, with the settings for npm, pip and uv, when the packages come from an artifact repository.
ENV CRYSTAL_SANDBOX_PACKAGES=off
COPY --chown=root:root --chmod=0755 worker-runner.py /usr/local/bin/worker-runner
COPY --chown=root:root --chmod=0755 package-registry.py /usr/local/bin/package-registry
USER agent
# Setup reads the record as this user. Without this, a wrong permission would make every worker look out of date.
RUN test -r /etc/crystal-sandbox/made-from.json
RUN pwsh -NoProfile -NonInteractive -Command '$PSVersionTable.PSVersion.ToString()'
# PowerShell keeps its list of repositories in a file of this user, and has no variable for it.
RUN if [ "$CRYSTAL_SANDBOX_PACKAGES" = on ]; then \
      pwsh -NoProfile -NonInteractive -Command '$ErrorActionPreference = "Stop"; \
        Get-PSResourceRepository | ForEach-Object { Unregister-PSResourceRepository -Name $_.Name }; \
        Register-PSResourceRepository -Name packages -Uri /packages/powershell -ApiVersion Local -Trusted'; \
    fi
