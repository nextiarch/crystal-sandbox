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

# OpenCode's managed file and what setup refuses for it. tests/opencode tests the lock itself, with the real OpenCode.
BeforeAll {
    $script:repository = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repository 'automation' 'Plan.ps1')
    $script:harness = Get-Harness 'opencode'

    function Get-Policy([object[]]$Addon = @(), [string[]]$AllowTool = @()) {
        Invoke-Harness $harness 'Get-HarnessPolicyText' @{ Harness = $harness; Addon = $Addon; AllowTool = $AllowTool } | ConvertFrom-Json -AsHashtable
    }
    # What the policies say about a tool, as OpenCode decides it: the last statement that matches wins.
    function Get-Decision($Policy, [string]$Action, [string]$Resource) {
        $last = @($Policy['policies'] | Where-Object { $_['action'] -ceq $Action -and $Resource -clike $_['resource'] })[-1]
        $last ? $last['effect'] : 'allow'
    }
    function Get-Rule($Policy, [string]$Tool) { @($Policy['permissions'] | Where-Object { $Tool -clike $_['action'] })[-1]['effect'] }
    function Get-AddonRule([string[]]$Allow = @(), [string[]]$Ask = @(), [string[]]$Deny = @(), [object[]]$Hooks = @()) {
        [pscustomobject]@{ Name = 'example'; Source = 'addon.json'; Allow = $Allow; Ask = $Ask; Deny = $Deny; Hooks = $Hooks }
    }
}

Describe 'The managed file of OpenCode' {
    It 'denies <_>, in the rules and in the policies' -ForEach 'shell', 'edit', 'execute', 'webfetch', 'websearch', 'some_new_tool' {
        $policy = Get-Policy
        Get-Rule $policy $_ | Should -BeExactly 'deny'
        Get-Decision $policy 'tool.use' "${_}:x" | Should -BeExactly 'deny'
    }
    It 'allows reading files of the project only' {
        $policy = Get-Policy
        Get-Decision $policy 'tool.use' 'read:x' | Should -BeExactly 'allow'
        Get-Decision $policy 'tool.use' 'external_directory:/project/x' | Should -BeExactly 'allow'
        Get-Decision $policy 'tool.use' 'external_directory:/proc/1' | Should -BeExactly 'deny'
    }
    It 'allows no <_> by default' -ForEach 'plugin.use', 'mcp.use', 'provider.use', 'integration.connect', 'integration.use' {
        Get-Decision (Get-Policy) $_ 'anything' | Should -BeExactly 'deny'
    }
    It 'keeps the name worker for the bridge, outside Code Mode' {
        $server = (Get-Policy)['mcp']['servers']['worker']
        $server['command'] | Should -Contain '/opt/worker-bridge/worker-bridge.py'
        $server['codemode'] | Should -BeFalse
    }
    It 'asks for a tool of the gateway that nobody named' {
        $policy = Get-Policy
        Get-Rule $policy 'mcp-gateway_x' | Should -BeExactly 'ask'
        Get-Decision $policy 'tool.use' 'mcp-gateway_x:*' | Should -BeExactly 'allow'
        Get-Decision $policy 'experimental.tool.auto' 'mcp-gateway_x:*' | Should -BeExactly 'deny'
    }
    It 'runs a tool from allowTools without asking' {
        $policy = Get-Policy -AllowTool 'mcp__mcp-gateway__read-data'
        Get-Rule $policy 'mcp-gateway_read-data' | Should -BeExactly 'allow'
        Get-Decision $policy 'experimental.tool.auto' 'mcp-gateway_read-data:*' | Should -BeExactly 'allow'
        Get-Decision $policy 'experimental.tool.auto' 'mcp-gateway_read-data2:*' | Should -BeExactly 'deny'
    }
    It 'takes the stricter rule when add-ons differ' {
        $policy = Get-Policy -Addon (Get-AddonRule -Allow 'mcp__mcp-gateway__a', 'mcp__mcp-gateway__b'), (Get-AddonRule -Ask 'mcp__mcp-gateway__a' -Deny 'mcp__mcp-gateway__b')
        Get-Decision $policy 'experimental.tool.auto' 'mcp-gateway_a:*' | Should -BeExactly 'deny'
        Get-Decision $policy 'tool.use' 'mcp-gateway_b:*' | Should -BeExactly 'deny'
    }
    It 'always asks for mcp-exec and denies code-mode and code-mode-run' {
        $policy = Get-Policy
        Get-Rule $policy 'mcp-gateway_mcp-exec' | Should -BeExactly 'ask'
        Get-Decision $policy 'tool.use' 'mcp-gateway_code-mode:*' | Should -BeExactly 'deny'
        Get-Decision $policy 'tool.use' 'mcp-gateway_code-mode-run:*' | Should -BeExactly 'deny'
        Invoke-Harness $harness 'Get-HarnessStrictTool' @{ Harness = $harness } | Should -Contain 'mcp__mcp-gateway__mcp-exec'
    }
    It 'refuses a tool of a server control does not have' {
        { Get-Policy -AllowTool 'mcp__other__x' } | Should -Throw '*worker and mcp-gateway only*'
    }
}

Describe 'What OpenCode cannot have yet' {
    It 'refuses an add-on with a hook' {
        $addon = Get-AddonRule -Hooks ([pscustomobject]@{ Event = 'Stop'; Command = 'sh x'; Timeout = 5 })
        { Invoke-Harness $harness 'Get-HarnessFile' @{ Harness = $harness; Guide = 'x'; Addon = @($addon) } } | Should -Throw '*hooks*OpenCode*'
    }
    It 'refuses hostEnvironment' {
        $settings = Get-Content -LiteralPath (Join-Path $repository 'automation' 'settings.example.json') -Raw | ConvertFrom-Json -AsHashtable
        $settings['agents'] = @(@{ name = 'one'; harness = 'opencode'; hostEnvironment = @{ folder = (Join-Path $TestDrive 'home') } })
        $path = Join-Path $TestDrive 'settings.json'
        ConvertTo-Json $settings -Depth 20 | Set-Content -LiteralPath $path
        { Get-CrystalSandboxSetting -Path $path -Repository $repository } | Should -Throw '*hostEnvironment*opencode*'
    }
}
