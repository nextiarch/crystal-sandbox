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

@{
    # Permissions of the Cloudflare MCP sign-in. Names are from github.com/cloudflare/mcp (src/auth).
    # Never add a write, edit, run or admin scope for Workers, Pages, Builds, Containers or Snippets (each can
    # deploy code), or any Workers AI, AI Gateway or AI Search scope (each can be a way to a model).
    Scopes = @(
        'user:read', 'account:read', 'offline_access'                                 # required by the server
        'zone.read', 'dns.read', 'dns.write'                                          # zones and DNS records
        'teams-connector-cloudflared.read', 'teams-connector-cloudflared.write'       # tunnels
        'teams-networks.read', 'teams-networks.write'                                 # routes and virtual networks
        'access.read', 'access.write'                                                 # Access apps and policies
        'teams.read'                                                                  # other Zero Trust settings
        'dynamic-redirect.read', 'dynamic-redirect.write'                             # redirect rules
        'page.read'                                                                   # Pages status and logs
    )
}
