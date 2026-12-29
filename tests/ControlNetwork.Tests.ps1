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

# What setup makes of the hosts the agent of sbx opens in control. The files in data are the network allows 'sbx policy ls --wide'
# printed for a control with each harness on 2026-12-26.
BeforeAll {
    $script:repository = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repository 'automation' 'Common.ps1')
    $script:printed = @(Get-Content -LiteralPath (Join-Path $PSScriptRoot 'data' 'policy-ls-opencode.txt'))
    $script:planned = @((Get-Harness 'opencode').ControlAllow)
}

Describe 'Reading what sbx allows' {
    It 'finds every host of a rule over several lines' {
        $hosts = @(Read-PolicyHost $printed)
        $hosts.Count | Should -Be 29
        $hosts[0] | Should -BeExactly '*.githubusercontent.com:443'
        $hosts | Should -Contain 'deb.debian.org:80'
        $hosts[-1] | Should -BeExactly 'vertexai.googleapis.com:443'
    }
    It 'finds nothing in nothing' { @(Read-PolicyHost @('', '')).Count | Should -Be 0 }
    It 'refuses output of another form' {
        { Read-PolicyHost @('api.github.com allow') } | Should -Throw '*no column RESOURCES*'
        { Read-PolicyHost ($printed + 'more to come') } | Should -Throw "*Can't read this line*"
        { Read-PolicyHost ($printed + ($printed[3] -replace '\S+$', 'a|b')) } | Should -Throw "*Can't read the host*"
    }
}

Describe 'Hosts that are not planned' {
    It 'are all but the one OpenCode needs' {
        $found = @(Get-UnplannedHost -Allowed @(Read-PolicyHost $printed) -Planned $planned)
        $found.Count | Should -Be 28
        $found.Host | Should -Not -Contain 'api.anthropic.com:443'
        @($found | Where-Object Covers).Count | Should -Be 0
    }
    It 'are the Chrome bridge and the package sources for Claude Code, whose hosts come from two rules' {
        $hosts = @(Read-PolicyHost @(Get-Content -LiteralPath (Join-Path $PSScriptRoot 'data' 'policy-ls-claude.txt')))
        $hosts.Count | Should -Be 9
        $found = @(Get-UnplannedHost -Allowed $hosts -Planned (Get-Harness 'claude').ControlAllow)
        $found.Host | Should -Be @('bridge.claudeusercontent.com:443', 'deb.debian.org:80', 'dhi.io:80')
        @($found | Where-Object Covers).Count | Should -Be 0
    }
    It 'says whether <Rule> also opens a planned host: <Covers>' -ForEach @(
        @{ Rule = '*.anthropic.com:443'; Covers = $true }
        @{ Rule = '**.anthropic.com'; Covers = $true }
        @{ Rule = 'api.anthropic.com'; Covers = $true }
        @{ Rule = '**'; Covers = $true }
        @{ Rule = 'api.anthropic.com:80'; Covers = $false }
        @{ Rule = 'console.anthropic.com:443'; Covers = $false }
    ) {
        (Get-UnplannedHost -Allowed $Rule -Planned 'api.anthropic.com:443').Covers | Should -Be $Covers
    }
}

Describe 'Hosts that are open without being planned' {
    BeforeEach { Mock Invoke-Sbx { $printed } }
    It 'are none when all are denied' {
        Mock Get-NetworkDecision { 'Blocked' }
        Get-OpenUnplannedHost -Sandbox 'a-control' -Planned $planned | Should -BeNullOrEmpty
        Should -Invoke Get-NetworkDecision -Times 1 -Exactly -ParameterFilter { $Target -eq 'crystal-sandbox-test.githubusercontent.com:443' -and $Sandbox -eq 'a-control' }
        Should -Invoke Get-NetworkDecision -Times 1 -Exactly -ParameterFilter { $Target -eq 'deb.debian.org:80' }
        Should -Invoke Get-NetworkDecision -Times 0 -Exactly -ParameterFilter { $Target -eq 'api.anthropic.com:443' }
    }
    It 'are named when a deny is missing' {
        Mock Get-NetworkDecision { $Target -eq 'openrouter.ai:443' ? 'Allowed' : 'Blocked' }
        Get-OpenUnplannedHost -Sandbox 'a-control' -Planned $planned | Should -Be 'openrouter.ai:443'
    }
    It 'include <_>, which no deny can close or no question settles' -ForEach '*.anthropic.com:443', '10.0.0.0/8', '**' {
        $script:rule = $_
        Mock Invoke-Sbx { 'STATUS  RESOURCES'; "active  $rule" }
        Mock Get-NetworkDecision { 'Blocked' }
        Get-OpenUnplannedHost -Sandbox 'a-control' -Planned $planned | Should -Be $_
    }
}
