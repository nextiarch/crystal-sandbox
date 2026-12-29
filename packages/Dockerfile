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

# The package MCP server. Setup builds it on the host, and the MCP gateway runs it there for control.
# npm and pip work out dependencies in it. They run no code of a package.
FROM node:lts-slim AS node

FROM python:slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates libatomic1 libstdc++6 \
 && rm -rf /var/lib/apt/lists/*
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
 && npm --version \
 && python3 -I -m pip --version
COPY --chown=root:root --chmod=0755 package-server.py /usr/local/bin/package-server
USER 1000:1000
ENTRYPOINT ["python3", "-I", "/usr/local/bin/package-server", "/packages", "/project"]
