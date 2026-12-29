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

# Claude Code as the harness in control. automation/Harness.ps1 says what each key is for.
@{
    'title'        = 'Claude Code'
    'image'        = 'sbx/claude:latest'     # Claude Code is copied out of it into control
    'sandboxAgent' = 'claude'                # what 'sbx create' calls it
    # What each is for: code.claude.com/docs/en/network-config. Setup denies the others the agent of sbx opens, such as the bridge
    # to the Chrome extension, through which control could act in the user's browser.
    'controlAllow' = @(
        'api.anthropic.com:443', 'platform.claude.com:443', 'claude.ai:443', 'claude.com:443' # the model and signing in
        'mcp-proxy.anthropic.com:443'                                                         # connectors of claude.ai
        'downloads.claude.ai:443'                                                             # plugins
    )

    # The policy limits remote MCP servers, connectors of claude.ai among them, to the addresses in the settings.
    'remoteMcpServers' = $true

    # Commands run in control after it is created. The first succeeds when Claude Code knows the bridge, the second adds it.
    'bridgeCheck'  = @('claude', 'mcp', 'get', 'worker')
    'bridgeAdd'    = @('claude', 'mcp', 'add', '--scope', 'user', 'worker', '--', 'python3', '-I', '/opt/worker-bridge/worker-bridge.py', '/link/requests', '/link/results', '/link/record')

    # For hostEnvironment. 'share' is what control gets when the settings don't say.
    'share'        = @('CLAUDE.md', 'settings.json', 'rules', 'agents', 'commands', 'hooks')
    # Folders Claude Code or its hooks use. sbx fixes the mounts when it creates a sandbox, so setup makes a shared one that
    # doesn't exist yet as an empty folder: then control sees what is put in it later.
    'folders'      = @('rules', 'agents', 'commands', 'hooks', 'output-styles', 'workflows')
    # Files with the sign-in. Setup refuses to share one, or a folder with one in it.
    'signInFiles'  = @('.credentials.json')
    # Known to hold conversations or what plugins stored. Setup warns when one is shared.
    'private'      = @('projects', 'history.jsonl', 'file-history', 'backups', 'debug', 'plugins/data')
}
