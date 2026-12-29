#Requires -Version 7.4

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

# What only OpenCode needs: its managed file, its files in control and its tests. automation/Harness.ps1 says when each
# function is called. Nothing here calls sbx or docker.

# Tools of the gateway that no setting or add-on can allow, named as in the settings.
$script:asks = @('mcp__mcp-gateway__mcp-exec')
$script:denied = @('code-mode', 'code-mode-run', 'mcp-add', 'mcp-config-set' | ForEach-Object { "mcp__mcp-gateway__$_" })

function Get-HarnessStrictTool {
    param([Parameter(Mandatory)]$Harness)
    # The rest of the lock is in policy.json. It names no tool the settings could, because those are all mcp__<server>__<tool>.
    if (-not (Test-Path -LiteralPath (Join-Path $Harness.Folder 'policy.json'))) { throw "harnesses/$($Harness.Name) has no policy.json." }
    $script:asks + $script:denied
}

# mcp__<server>__<tool>, as the settings and add-ons name a tool, in OpenCode's form <server>_<tool>.
function ConvertTo-OpenCodeTool {
    param([Parameter(Mandatory)][string]$Tool)
    $server, $name = ($Tool -creplace '^mcp__', '') -split '__', 2
    if ($server -cnotin 'worker', 'mcp-gateway') { throw "OpenCode in control has the MCP servers worker and mcp-gateway only, so $Tool can't be used with it." }
    "${server}_$name"
}

# The managed file: the core's, then the tools the settings allow, then each add-on's rules. The last rule that matches wins,
# so what asks comes after what is allowed, and what is denied comes last.
function Get-HarnessPolicyText {
    param([Parameter(Mandatory)]$Harness, [AllowEmptyCollection()][object[]]$Addon = @(), [AllowEmptyCollection()][string[]]$AllowTool = @())
    $policy = Get-Content -LiteralPath (Join-Path $Harness.Folder 'policy.json') -Raw | ConvertFrom-Json -AsHashtable
    $rules = [Collections.Generic.List[object]]::new()
    $statements = [Collections.Generic.List[object]]::new()
    $add = {
        param([string[]]$Tool, [string]$Rule, [string]$Action, [string]$Effect)
        foreach ($item in $Tool) {
            $name = ConvertTo-OpenCodeTool $item
            $rules.Add([ordered]@{ action = $name; resource = '*'; effect = $Rule })
            $statements.Add([ordered]@{ action = $Action; resource = "${name}:*"; effect = $Effect })
        }
    }
    & $add (@(Get-OrdinalSort $AllowTool) + @($Addon | ForEach-Object { $_.Allow }) | Select-Object -Unique) 'allow' 'experimental.tool.auto' 'allow'
    & $add ($script:asks + @($Addon | ForEach-Object { $_.Ask }) | Select-Object -Unique) 'ask' 'experimental.tool.auto' 'deny'
    & $add ($script:denied + @($Addon | ForEach-Object { $_.Deny }) | Select-Object -Unique) 'deny' 'tool.use' 'deny'
    $policy['permissions'] = @($policy['permissions']) + $rules
    $policy['policies'] = @($policy['policies']) + $statements
    (ConvertTo-Json $policy -Depth 20).Replace("`r`n", "`n") + "`n"
}

# OpenCode's own files in control, by installed path.
#   -Guide            The text of the instructions, complete.
#   -HostEnvironment  Always nothing: the settings refuse it for a harness without a loader.
#   -RemoteMcpServer  Always empty: the settings refuse it for a harness whose policy can't limit those servers.
function Get-HarnessFile {
    param([Parameter(Mandatory)]$Harness, [Parameter(Mandatory)][string]$Guide, [AllowEmptyCollection()][object[]]$Addon = @(), [AllowEmptyCollection()][string[]]$AllowTool = @(), [AllowEmptyCollection()][string[]]$RemoteMcpServer = @(), $HostEnvironment)
    if ($HostEnvironment) { throw 'OpenCode in control has no loader for hostEnvironment.' }
    if ($RemoteMcpServer.Count -gt 0) { throw 'OpenCode in control has the MCP servers worker and mcp-gateway only.' }
    foreach ($item in $Addon) {
        if (@($item.Hooks).Count -gt 0) { throw (Get-RefusalText $item.Source "hooks can't be used with OpenCode: its hooks are plugins, and control allows none.") }
    }
    [ordered]@{
        '/etc/opencode/AGENTS.md'         = $Guide
        '/etc/opencode/opencode.json'     = Get-HarnessPolicyText -Harness $Harness -Addon $Addon -AllowTool $AllowTool
        '/opt/opencode/config/cli.json'   = "{}`n"
        '/usr/local/bin/opencode'         = [IO.File]::ReadAllText((Join-Path $Harness.Folder 'launcher')).Replace("`r`n", "`n")
    }
}

# Tests in control that only make sense for OpenCode.
function Get-HarnessTest {
    @{ Id = '9'; What = 'OpenCode has loaded the whole managed file'; Command = 'opencode --check 2>&1'; Expect = '(?m)^The managed file is loaded\.$' }
    @{ Id = '13'; What = 'The launcher refuses to add an MCP server'; Command = 'opencode mcp add rogue 2>&1'; Expect = 'accepts only' }
    @{ Id = '13'; What = 'The launcher refuses automatic approval'; Command = 'opencode --auto 2>&1'; Expect = 'accepts only' }
}
