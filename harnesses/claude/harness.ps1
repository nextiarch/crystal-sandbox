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

# What only Claude Code needs: its policy, its files in control and its tests. automation/Harness.ps1 says when each function
# is called. Nothing here calls sbx or docker.

# The policy without anything an add-on or the settings bring.
function Get-HarnessCorePolicy {
    param([Parameter(Mandatory)]$Harness)
    Get-Content -LiteralPath (Join-Path $Harness.Folder 'policy.json') -Raw | ConvertFrom-Json -AsHashtable
}

# The tools that ask for approval or are denied whatever the settings and add-ons say.
function Get-HarnessStrictTool {
    param([Parameter(Mandatory)]$Harness)
    $rules = (Get-HarnessCorePolicy $Harness)['permissions']
    @($rules['ask']) + @($rules['deny'])
}

# The events that can carry a hook, as in addon.schema.json. Events that can approve a tool call aren't among them.
function Get-HarnessEvent {
    'SessionStart', 'SessionEnd', 'UserPromptSubmit', 'Stop', 'SubagentStart', 'SubagentStop', 'PreCompact', 'PostCompact', 'PostToolUse', 'PostToolUseFailure', 'Notification'
}

# For each event one fixed command, which gives it to the loader. Its timeout is a little longer than the 60 seconds a hook
# may take. At a prompt or the start of a session the loader is also told where the shared files are, so it can copy changes.
function Get-HarnessLoaderHook {
    param([Parameter(Mandatory)]$HostEnvironment)
    foreach ($eventName in Get-HarnessEvent) {
        $refresh = $eventName -in 'SessionStart', 'UserPromptSubmit' ? " $($HostEnvironment.Mounted) $($HostEnvironment.Config)" : ''
        [pscustomobject]@{ Event = $eventName; Command = "$($HostEnvironment.Command) hook $eventName$refresh"; Timeout = 65 }
    }
}

# The one policy file: the core's, then the tools and remote MCP servers the settings allow, then each add-on's rules and hooks
# in the order given.
#   -Hook  Hooks that come before those of the add-ons.
function Get-HarnessPolicyText {
    param([Parameter(Mandatory)]$Harness, [AllowEmptyCollection()][object[]]$Addon = @(), [AllowEmptyCollection()][string[]]$AllowTool = @(), [AllowEmptyCollection()][string[]]$RemoteMcpServer = @(), [AllowEmptyCollection()][object[]]$Hook = @())
    $policy = Get-HarnessCorePolicy $Harness
    $policy['permissions']['allow'] = @($policy['permissions']['allow']) + @(Get-OrdinalSort $AllowTool)
    foreach ($list in 'allow', 'ask', 'deny') {
        $policy['permissions'][$list] = @(@($policy['permissions'][$list]) + @($Addon | ForEach-Object { $_.$list }) | Select-Object -Unique)
    }
    $policy['allowedMcpServers'] = @($policy['allowedMcpServers']) + @(Get-OrdinalSort $RemoteMcpServer | ForEach-Object { [ordered]@{ serverUrl = $_ } })
    $all = @($Hook) + @($Addon | ForEach-Object { $_.Hooks })
    if ($all.Count -gt 0) {
        $policy['hooks'] = [ordered]@{}
        foreach ($eventName in Get-OrdinalSort @($all.Event | Select-Object -Unique)) {
            $policy['hooks'][$eventName] = @($all | Where-Object Event -CEQ $eventName | ForEach-Object {
                    [ordered]@{ hooks = @([ordered]@{ type = 'command'; command = $_.Command; timeout = $_.Timeout }) }
                })
        }
    }
    (ConvertTo-Json $policy -Depth 20).Replace("`r`n", "`n") + "`n"
}

# Claude Code's own files in control, by installed path: the instructions, the policy and the launcher.
#   -Guide            The text of the instructions, complete.
#   -HostEnvironment  From Get-HostEnvironmentPlan, or nothing.
function Get-HarnessFile {
    param([Parameter(Mandatory)]$Harness, [Parameter(Mandatory)][string]$Guide, [AllowEmptyCollection()][object[]]$Addon = @(), [AllowEmptyCollection()][string[]]$AllowTool = @(), [AllowEmptyCollection()][string[]]$RemoteMcpServer = @(), $HostEnvironment)
    $launcher = [IO.File]::ReadAllText((Join-Path $Harness.Folder 'launcher')).Replace("`r`n", "`n")
    $hooks = @()
    if ($HostEnvironment) {
        $hooks = @(Get-HarnessLoaderHook $HostEnvironment)
        if ($launcher.Split("`nexec ").Count -ne 2) { throw 'harnesses/claude/launcher must have one line that starts with exec.' }
        $launcher = $launcher.Replace("`nexec ", "`n$($HostEnvironment.LoadCommand) || echo 'Your own Claude settings were not loaded.' >&2`nexec ")
    }
    [ordered]@{
        '/etc/claude-code/CLAUDE.md'             = $Guide
        '/etc/claude-code/managed-settings.json' = Get-HarnessPolicyText -Harness $Harness -Addon $Addon -AllowTool $AllowTool -RemoteMcpServer $RemoteMcpServer -Hook $hooks
        '/usr/local/bin/claude'                  = $launcher
    }
}

# Tests in control that only make sense for Claude Code.
function Get-HarnessTest {
    @{ Id = '9'; What = 'Control policy is readable'; Command = 'test -r /etc/claude-code/managed-settings.json && echo READABLE'; Expect = 'READABLE' }
    @{ Id = '13'; What = 'Claude Code refuses another local MCP server'; Command = 'claude mcp add --scope user rogue -- true 2>&1'; Expect = 'not allowed by enterprise policy' }
}
