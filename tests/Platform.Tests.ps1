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

# The rules of docs/development.md. The file for Windows is tested on every system, because it is only read here.
BeforeDiscovery {
    $automation = Join-Path (Split-Path -Parent $PSScriptRoot) 'automation'
    $script:platforms = @((Get-ChildItem -LiteralPath (Join-Path $automation 'platform') -File).Name)
    # Each script that calls sbx itself, or through Common.ps1.
    $script:starters = 'Install-CrystalSandbox.ps1', 'Setup-CrystalSandbox.ps1', 'Test-CrystalSandbox.ps1', 'Test-WorkerKit.ps1'
}
BeforeAll {
    $script:automation = Join-Path (Split-Path -Parent $PSScriptRoot) 'automation'
    . (Join-Path $automation 'Plan.ps1')
    . (Join-Path $automation 'Platform.ps1')
    . (Join-Path $automation 'platform' 'windows.ps1')
}

Describe 'What differs between systems' {
    It 'is in functions that <_> has too' -ForEach $platforms {
        $tree = [Management.Automation.Language.Parser]::ParseFile((Join-Path $automation 'platform' $_), [ref]$null, [ref]$null)
        $names = @($tree.EndBlock.Statements | ForEach-Object Name | Sort-Object)
        $names | Should -Be @('Get-PlatformInfo', 'Get-PlatformProblem', 'Initialize-PlatformFolder')
    }
    It 'is nowhere else' {
        $found = @(Get-ChildItem -LiteralPath $automation -File | Where-Object Name -NE 'Platform.ps1' |
                Select-String -CaseSensitive -Pattern '\$Is(Windows|MacOS|Linux)\b|USERPROFILE|OSVersion|RuntimeInformation|GetTempPath' | ForEach-Object { "$($_.Filename):$($_.LineNumber)" })
        $found | Should -BeNullOrEmpty
    }
}

Describe 'A system without a file' {
    It 'stops, names itself and says that nothing was changed' {
        { Assert-PlatformSupported -File (Join-Path $TestDrive 'none.ps1') } | Should -Throw "*support this system yet: $([Runtime.InteropServices.RuntimeInformation]::OSDescription)*No sandbox was changed.*"
    }
    It 'is every one but Windows' {
        if ($IsWindows) { { Assert-PlatformSupported } | Should -Not -Throw } else { { Assert-PlatformSupported } | Should -Throw "*doesn't support*" }
    }
    It 'stops <_> before it calls sbx or docker' -ForEach $starters {
        $tree = [Management.Automation.Language.Parser]::ParseFile((Join-Path $automation $_), [ref]$null, [ref]$null)
        # Calls in a function run later, when something calls the function.
        $calls = @($tree.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] }, $true) | Where-Object {
                for ($up = $_.Parent; $up; $up = $up.Parent) { if ($up -is [Management.Automation.Language.FunctionDefinitionAst]) { return $false } }
                $true
            } | ForEach-Object { $_.GetCommandName() })
        # The last call, because the installer has an earlier one that runs only when it makes the settings.
        $stop = [array]::LastIndexOf($calls, 'Assert-PlatformSupported')
        $stop | Should -BeGreaterThan -1
        $first = @('sbx', 'docker', 'gh', 'Invoke-Sbx', 'Invoke-WithLimit', 'Assert-HostReady', 'Assert-NotGoverned', 'Resolve-ImageDigest', 'Get-GlobalPolicy', 'Get-NetworkDecision', 'Initialize-PlatformFolder' |
                ForEach-Object { [array]::IndexOf($calls, $_) } | Where-Object { $_ -ge 0 } | Sort-Object)[0]
        $first | Should -BeGreaterThan $stop
    }
}

Describe 'Windows' {
    It 'needs nothing more on Windows 11 with an x64 processor' {
        @(Get-PlatformProblem -Build 22000 -Processor 'X64') | Should -BeNullOrEmpty
    }
    It 'names an older version and another processor' {
        $problems = @(Get-PlatformProblem -Build 19045 -Processor 'Arm64')
        $problems | Should -HaveCount 2
        $problems[0] | Should -BeLike '*Windows 11 is needed*19045*'
        $problems[1] | Should -BeLike '*x64*Arm64*'
    }
    It 'compares paths without regard to case' { (Get-PlatformInfo).CaseSensitive | Should -BeFalse }
    It 'makes a folder with those above it, and keeps one that exists' {
        $folder = Join-Path $TestDrive 'above' 'folder'
        Initialize-PlatformFolder $folder
        Set-Content -LiteralPath (Join-Path $folder 'x') 'kept'
        Initialize-PlatformFolder $folder | Should -BeNullOrEmpty
        Get-Content -LiteralPath (Join-Path $folder 'x') | Should -Be 'kept'
    }
}

Describe 'Docker on this machine' {
    It 'is ready when its server runs Linux containers' { Get-DockerProblem -Output "linux`n" -Answered $true | Should -BeNullOrEmpty }
    It 'has to answer' { Get-DockerProblem -Output 'cannot connect' -Answered $false | Should -BeLike "*doesn't answer*cannot connect*" }
    It 'has to run Linux containers' { Get-DockerProblem -Output 'windows' -Answered $true | Should -BeLike '*Linux containers*windows*' }
}
