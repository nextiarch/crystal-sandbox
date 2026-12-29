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
# OpenCode comes from an image, so the build runs no downloaded install script.
FROM ${HARNESS_IMAGE} AS opencode
USER root
RUN cp -L /home/agent/.opencode/bin/opencode /opencode

FROM ${CONTROL_IMAGE}
RUN apt-get update \
 && apt-get install -y --no-install-recommends bash ca-certificates curl git python3 tzdata \
 && rm -rf /var/lib/apt/lists/* \
 && groupadd --gid 1000 agent \
 && useradd --uid 1000 --gid 1000 --create-home --shell /bin/bash agent \
 && install -d -o agent -g agent /home/agent/workspace \
 && install -d -m 0755 /etc/opencode /etc/crystal-sandbox /opt/opencode /opt/opencode/config /opt/opencode/config/plugins /opt/opencode/start
COPY --from=opencode --chown=root:root --chmod=0755 /opencode /opt/opencode/opencode
# The managed file, instructions, launcher, bridge, and the files of add-ons.
COPY --chown=root:root --chmod=0755 files/ /
RUN find / -xdev -type f -perm /6000 -exec chmod a-s {} + \
 && ! command -v sudo \
 && ! command -v docker \
 && ! getent group docker
USER agent
# COPY --chmod also sets the mode of directories it creates. The launcher asks OpenCode what it loaded, and fails the build
# when that isn't the whole managed file.
RUN test -r /opt/worker-bridge/worker-bridge.py \
 && test -x /usr/bin/false \
 && test -z "$(find /etc/opencode /etc/crystal-sandbox /opt /usr/local/bin ! -type l \( ! -readable -o -writable \))" \
 && opencode --check
WORKDIR /home/agent/workspace
ENTRYPOINT ["opencode"]
CMD []
