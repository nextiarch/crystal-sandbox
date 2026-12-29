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

# Every script finds a relative -ConfigPath in the folder PowerShell is in. The settings here are refused as soon as they are
# read, so no script gets as far as calling sbx or docker.
Describe 'A relative -ConfigPath' {
    BeforeAll {
        $script:automation = Join-Path (Split-Path -Parent $PSScriptRoot) 'automation'
        Set-Content -LiteralPath (Join-Path $TestDrive 'settings.local.json') '{ "schemaVersion": 2 }'
        Push-Location -LiteralPath $TestDrive
    }
    AfterAll { Pop-Location }

    It 'is read by <_>' -ForEach 'Install-CrystalSandbox.ps1', 'Setup-CrystalSandbox.ps1', 'Test-CrystalSandbox.ps1', 'Test-WorkerKit.ps1', 'Copy-CrystalSandbox.ps1' {
        $script = Join-Path $automation $_
        { & $script -ConfigPath (Join-Path '.' 'settings.local.json') 6>$null } | Should -Throw '*schemaVersion must be 1*'
    }
}

Describe 'Settings that do not exist' {
    BeforeEach {
        # A copy of the repository, so that no test makes settings in the real one.
        $script:copy = Join-Path $TestDrive ([guid]::NewGuid())
        foreach ($folder in 'automation', 'control', 'harnesses', 'packages', 'worker') {
            Copy-Item -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) $folder) -Destination (Join-Path $copy $folder) -Recurse -Exclude '*.local.json'
        }
        # The copy supports the system that the tests run on, because the installer makes no settings on another.
        $script:platform = Join-Path $copy 'automation' 'platform'
        foreach ($name in 'macos', 'linux') { Copy-Item -LiteralPath (Join-Path $platform 'windows.ps1') -Destination (Join-Path $platform "$name.ps1") }
        $script:install = Join-Path $copy 'automation' 'Install-CrystalSandbox.ps1'
        $script:made = Join-Path $copy 'automation' 'settings.local.json'
    }

    # -RebuildControl without -Full is refused after the settings are read and before anything on the machine is touched.
    It 'are made from the example, with the agent that was asked for' {
        { & $install -Agent 'site' -RebuildControl 6>$null } | Should -Throw '*need -Full*'
        $read = Get-Content -LiteralPath $made -Raw | ConvertFrom-Json -AsHashtable
        $read['schemaVersion'] | Should -Be 1
        @($read['agents'])[0]['name'] | Should -BeExactly 'site'
    }
    It 'are the example as it is without -Agent, and are kept from then on' {
        { & $install -RebuildControl 6>$null } | Should -Throw '*need -Full*'
        Get-Content -LiteralPath $made -Raw | Should -BeExactly (Get-Content -LiteralPath (Join-Path $copy 'automation' 'settings.example.json') -Raw)
        Add-Content -LiteralPath $made ' '
        $before = (Get-FileHash -LiteralPath $made).Hash
        { & $install -RebuildControl 6>$null } | Should -Throw '*need -Full*'
        (Get-FileHash -LiteralPath $made).Hash | Should -Be $before
    }
    It 'are not made for a name that is refused' {
        { & $install -Agent 'Not A Name' -RebuildControl 6>$null } | Should -Throw '*Nothing was changed*'
        $made | Should -Not -Exist
    }
    It 'are not made on a system that is not supported' {
        Remove-Item -Path (Join-Path $platform '*.ps1')
        { & $install -Agent 'site' -RebuildControl 6>$null } | Should -Throw "*doesn't support this system*"
        $made | Should -Not -Exist
    }
    It 'stay an error at any other path' {
        $other = Join-Path $copy 'automation' 'setings.local.json'
        { & $install -ConfigPath $other -RebuildControl 6>$null } | Should -Throw "*doesn't exist*"
        $other | Should -Not -Exist
        $made | Should -Not -Exist
    }
}

Describe 'A settings file that holds only an agent' {
    It 'is refused with where to put it' {
        $file = Join-Path $TestDrive 'agent.local.json'
        Set-Content -LiteralPath $file '{ "name": "example", "githubCli": true }'
        $script = Join-Path (Split-Path -Parent $PSScriptRoot) 'automation' 'Install-CrystalSandbox.ps1'
        { & $script -ConfigPath $file 6>$null } | Should -Throw '*inside its agents*'
    }
}
