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

# What every harness has to have. automation/Harness.ps1 describes the parts.
BeforeDiscovery {
    . (Join-Path (Split-Path -Parent $PSScriptRoot) 'automation' 'Harness.ps1')
    $script:names = @(Get-HarnessName | ForEach-Object { @{ Name = $_ } })
}
BeforeAll {
    $script:repository = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repository 'automation' 'Plan.ps1')
}

Describe 'Harness <name>' -ForEach $names {
    BeforeAll { $script:harness = Get-Harness $name }

    It 'says what setup needs to know' {
        foreach ($key in 'Title', 'Image', 'SandboxAgent') { $harness.$key | Should -Not -BeNullOrEmpty }
        $harness.ControlAllow.Count | Should -BeGreaterThan 0
        # Both, or neither when the policy names the bridge.
        ($harness.BridgeCheck.Count -gt 0) | Should -Be ($harness.BridgeAdd.Count -gt 0)
        # A default list only makes sense with a loader, and a loader needs one.
        ($harness.Share.Count -gt 0) | Should -Be $harness.HasLoader
        $harness.Image | Should -BeLike '*:*'
        $harness.Image | Should -Not -BeLike '*@*'
    }
    It 'has every file' {
        foreach ($file in 'harness.ps1', 'Dockerfile', $harness.Guide) { Join-Path $harness.Folder $file | Should -Exist }
        $dockerfile = Get-Content -LiteralPath (Join-Path $harness.Folder 'Dockerfile') -Raw
        foreach ($argument in 'HARNESS_IMAGE', 'CONTROL_IMAGE') { $dockerfile | Should -MatchExactly "(?m)^ARG $argument$" }
    }
    It 'needs no host that code can be sent to or run from' {
        foreach ($allowed in $harness.ControlAllow) {
            foreach ($never in (Get-CoreSetting)['controlNever']) { Test-HostDenied $allowed $never | Should -BeFalse -Because "$allowed is covered by $never" }
        }
    }
    It 'needs only hosts that no worker may reach' {
        foreach ($allowed in $harness.ControlAllow) {
            @((Get-CoreSetting)['workerDenyCommon'] | Where-Object { Test-HostDenied $allowed $_ }).Count | Should -BeGreaterThan 0 -Because "a worker must not reach $allowed"
        }
    }
    It 'locks some tools, and tests itself' {
        @(Invoke-Harness $harness 'Get-HarnessStrictTool' @{ Harness = $harness }).Count | Should -BeGreaterThan 0
        foreach ($test in Invoke-Harness $harness 'Get-HarnessTest') { foreach ($key in 'Id', 'What', 'Command', 'Expect') { $test[$key] | Should -Not -BeNullOrEmpty } }
    }
}

Describe 'Finding a harness' {
    It 'uses Claude Code when no name is given' { (Get-Harness).Name | Should -BeExactly 'claude' }
    It 'refuses a name it does not know' {
        { Get-Harness 'none' } | Should -Throw "*no harness 'none'*claude*"
        { Get-Harness '../control' } | Should -Throw '*no harness*'
    }
}
