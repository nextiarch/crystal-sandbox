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

BeforeDiscovery {
    $script:shipped = @(Get-ChildItem -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) 'addons') -Directory).Name
}
BeforeAll {
    $script:repository = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repository 'automation' 'Addons.ps1')
}

Describe 'The add-ons in this repository' {
    It '<_> is accepted, and named after its folder' -ForEach $shipped {
        (Get-Addon (Join-Path $repository 'addons' $_)).Name | Should -BeExactly $_
    }
    It 'include cloudflare and aws' { (Get-ChildItem -LiteralPath (Join-Path $repository 'addons') -Directory).Name | Should -Be @('aws', 'cloudflare') }
    It 'work together in one agent' {
        $file = Join-Path $TestDrive 'settings.json'
        @{
            schemaVersion = 1
            host          = @{ root = (Join-Path $TestDrive 'agents'); scripts = (Join-Path $TestDrive 'copy'); logs = (Join-Path $TestDrive 'logs') }
            addons        = @('addons/cloudflare', 'addons/aws')
            agents        = @(@{ name = 'one' })
        } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $file
        $setting = Get-CrystalSandboxSetting -Path $file -Repository $repository
        $plan = Get-AgentPlan -Agent $setting.Agents[0] -Repository $repository
        $plan.Control.McpServers | Should -Be @('aws-mcp', 'cloudflare')
        $policy = Invoke-Harness $plan.Harness 'Get-HarnessPolicyText' @{ Harness = $plan.Harness; Addon = $plan.Addons } | ConvertFrom-Json
        # Whatever acts on an account, sends something out or reads stored data waits for the person.
        foreach ($tool in 'execute', 'call_aws', 'd1_studio', 'submit_feedback', 'cloudflare-revoke-auth') {
            $policy.permissions.ask | Should -Contain "mcp__mcp-gateway__$tool"
            $policy.permissions.allow | Should -Not -Contain "mcp__mcp-gateway__$tool"
        }
    }
}

Describe 'The scopes of the Cloudflare sign-in' {
    It 'include none that can deploy code or run a model' {
        $scopes = (Import-PowerShellDataFile (Join-Path $repository 'addons' 'cloudflare' 'cloudflare-scopes.psd1')).Scopes
        $scopes.Count | Should -BeGreaterThan 3
        $scopes | Where-Object { $_ -match '^(workers|pages?|builds?|containers?|snippets?)\b.*[.:](write|edit|run|admin)$|^(ai|aig|ai-search|ai-gateway|workers-ai)\b' } | Should -BeNullOrEmpty
    }
}
