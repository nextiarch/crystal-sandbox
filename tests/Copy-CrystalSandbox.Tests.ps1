#Requires -Version 7.2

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

BeforeAll {
    $script:real = Split-Path -Parent $PSScriptRoot
    $script:copy = Join-Path $real 'automation' 'Copy-CrystalSandbox.ps1'
    # A file with settings of the host's own that is also in the repository.
    $script:shipped = Join-Path $real 'addons' 'cloudflare' 'cloudflare-scopes.psd1'
    function Get-Text([string]$Path) { Get-Content -LiteralPath $Path -Raw }
}

Describe 'Copy-CrystalSandbox.ps1' {
    BeforeEach {
        $script:base = Join-Path $TestDrive ([guid]::NewGuid())
        $script:target = Join-Path $base 'host'
        New-Item -ItemType Directory -Force -Path $base | Out-Null
        $script:settings = Join-Path $base 'settings.json'
        @{
            schemaVersion = 1
            host          = @{ root = (Join-Path $base 'agents'); scripts = $target; logs = (Join-Path $base 'logs') }
            agents        = @(@{ name = 'one' })
        } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $settings
        $script:hostSettings = Join-Path $target 'addons' 'cloudflare' 'cloudflare-scopes.psd1'
        $script:bridge = Join-Path $target 'control' 'worker-bridge.py'
    }

    It 'copies the repository without .git' {
        & $copy -ConfigPath $settings 6>$null
        Join-Path $real '.git' | Should -Exist
        Get-Text $bridge | Should -BeExactly (Get-Text (Join-Path $real 'control' 'worker-bridge.py'))
        $hostSettings | Should -Exist
        Join-Path $target '.git' | Should -Not -Exist
    }
    It "keeps the host's settings and replaces everything else" {
        & $copy -ConfigPath $settings 6>$null
        Set-Content -LiteralPath $hostSettings 'mine'
        Set-Content -LiteralPath $bridge 'old'
        & $copy -ConfigPath $settings 6>$null
        Get-Text $hostSettings | Should -BeLike 'mine*'
        Get-Text $bridge | Should -Not -BeLike 'old*'
    }
    It "replaces the host's settings with -IncludeConfig" {
        & $copy -ConfigPath $settings 6>$null
        Set-Content -LiteralPath $hostSettings 'mine'
        & $copy -ConfigPath $settings -IncludeConfig 6>$null
        Get-Text $hostSettings | Should -BeExactly (Get-Text $shipped)
    }
    It 'saves what it replaces with -SaveReplaced' {
        & $copy -ConfigPath $settings 6>$null
        Set-Content -LiteralPath $bridge 'old'
        $save = Join-Path $base 'saved'
        & $copy -ConfigPath $settings -SaveReplaced $save 6>$null
        Get-Text (Join-Path $save 'control' 'worker-bridge.py') | Should -BeLike 'old*'
        @(Get-ChildItem -LiteralPath $save -Recurse -File).Count | Should -Be 1
    }
    It 'saves to a folder relative to the one PowerShell is in' {
        & $copy -ConfigPath $settings 6>$null
        Set-Content -LiteralPath $bridge 'old'
        Push-Location -LiteralPath $base
        try { & $copy -ConfigPath (Join-Path '.' 'settings.json') -SaveReplaced 'saved' 6>$null } finally { Pop-Location }
        Get-Text (Join-Path $base 'saved' 'control' 'worker-bridge.py') | Should -BeLike 'old*'
    }
    It 'refuses to save inside the destination, and copies nothing' {
        { & $copy -ConfigPath $settings -SaveReplaced (Join-Path $target 'saved') 6>$null } | Should -Throw '*must be outside*'
        $target | Should -Not -Exist
    }
    It "refuses a destination in an agent's folder, and copies nothing" {
        $json = Get-Text $settings | ConvertFrom-Json -AsHashtable
        $json.host.scripts = Join-Path $base 'agents' $json.agents[0].name 'x'
        $json | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $settings
        { & $copy -ConfigPath $settings 6>$null } | Should -Throw '*overlaps*'
        $json.host.scripts | Should -Not -Exist
    }
    It "copies from a project in an agent's folder, with an add-on named by a relative folder" {
        # Where a repository that Claude works on is. The copy's destination is what must be outside, not its source.
        $project = Join-Path $base 'agents' 'one' 'project' 'repository'
        foreach ($folder in 'automation', 'addons', 'harnesses') { Copy-Item -LiteralPath (Join-Path $real $folder) -Destination (Join-Path $project $folder) -Recurse -Exclude '*.local.json' }
        $json = Get-Text $settings | ConvertFrom-Json -AsHashtable
        $json.addons = @('addons/cloudflare')
        $json | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $settings
        & (Join-Path $project 'automation' 'Copy-CrystalSandbox.ps1') -ConfigPath $settings 6>$null
        Get-Text (Join-Path $target 'automation' 'Plan.ps1') | Should -BeExactly (Get-Text (Join-Path $real 'automation' 'Plan.ps1'))
        $hostSettings | Should -Exist
    }
    It "keeps the host's settings.local.json" {
        $own = Join-Path $target 'automation' 'settings.local.json'
        New-Item -ItemType File -Path $own -Value 'mine' -Force | Out-Null
        & $copy -ConfigPath $settings 6>$null
        Get-Text $own | Should -BeLike 'mine*'
    }
    It 'leaves out what tools generate' {
        # In a copy of the repository, so that the test adds nothing to the real one.
        $project = Join-Path $base 'project'
        foreach ($folder in 'automation', 'control', 'harnesses', 'worker') { Copy-Item -LiteralPath (Join-Path $real $folder) -Destination (Join-Path $project $folder) -Recurse }
        foreach ($file in 'tests/results/pester.xml', 'tests/python/__pycache__/x.pyc', '.venv/x', 'node_modules/x/y', 'tests/kept.ps1') {
            New-Item -ItemType File -Path (Join-Path $project $file) -Force | Out-Null
        }
        & (Join-Path $project 'automation' 'Copy-CrystalSandbox.ps1') -ConfigPath $settings 6>$null
        Join-Path $target 'tests' 'kept.ps1' | Should -Exist
        foreach ($folder in 'tests/results', 'tests/python/__pycache__', '.venv', 'node_modules') { Join-Path $target $folder | Should -Not -Exist }
    }
    It 'leaves a file that is only at the destination' {
        & $copy -ConfigPath $settings 6>$null
        $extra = Join-Path $target 'notes.txt'
        Set-Content -LiteralPath $extra 'keep'
        & $copy -ConfigPath $settings 6>$null
        Get-Text $extra | Should -BeLike 'keep*'
    }
}
