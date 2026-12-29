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

# Built by Setup-CrystalSandbox.ps1, which passes both images by digest and puts the files in files/, laid out as in control.
ARG HARNESS_IMAGE
ARG CONTROL_IMAGE
# Claude Code comes from an image, so the build runs no downloaded install script.
FROM ${HARNESS_IMAGE} AS claude
USER root
RUN cp -L /home/agent/.local/bin/claude /claude

FROM ${CONTROL_IMAGE}
RUN apt-get update \
 && apt-get install -y --no-install-recommends bash ca-certificates curl git python3 tzdata \
 && rm -rf /var/lib/apt/lists/* \
 && groupadd --gid 1000 agent \
 && useradd --uid 1000 --gid 1000 --create-home --shell /bin/bash agent \
 && install -d -o agent -g agent /home/agent/workspace \
 && install -d -m 0755 /etc/claude-code /etc/crystal-sandbox /opt/claude
COPY --from=claude --chown=root:root --chmod=0755 /claude /opt/claude/claude
# The policy, instructions, launcher, bridge, and the files of hooks or add-ons.
COPY --chown=root:root --chmod=0755 files/ /
RUN find / -xdev -type f -perm /6000 -exec chmod a-s {} + \
 && ! command -v sudo \
 && ! command -v docker \
 && ! getent group docker
ENV DISABLE_AUTOUPDATER=1
USER agent
# COPY --chmod also sets the mode of directories it creates. If agent cannot read the policy, Claude Code runs without it.
RUN python3 -I -c "import json; json.load(open('/etc/claude-code/managed-settings.json'))" \
 && test -r /opt/worker-bridge/worker-bridge.py \
 && test -x /usr/local/bin/claude \
 && test -z "$(find /etc/claude-code /etc/crystal-sandbox /opt /usr/local/bin ! -type l \( ! -readable -o -writable \))"
WORKDIR /home/agent/workspace
ENTRYPOINT ["claude"]
CMD []
