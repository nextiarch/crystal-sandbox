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
    $script:repository = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repository 'automation' 'Config.ps1')
}

Describe 'Expand-ConfigValue' {
    BeforeAll { $env:CW_TEST_VALUE = 'expanded' }
    AfterAll { Remove-Item Env:CW_TEST_VALUE }

    It 'replaces every variable in a text, and leaves other text alone' {
        Expand-ConfigValue '%CW_TEST_VALUE%/x/%CW_TEST_VALUE%' | Should -BeExactly 'expanded/x/expanded'
        Expand-ConfigValue 'plain 100%' | Should -BeExactly 'plain 100%'
    }
    It 'refuses a variable that is not set' {
        { Expand-ConfigValue '%CW_TEST_NOT_SET%' } | Should -Throw '*%CW_TEST_NOT_SET%*not set*'
    }
    It "puts the user's own folder where a path starts with ~" {
        $own = [Environment]::GetFolderPath('UserProfile')
        Expand-ConfigValue '~' | Should -BeExactly $own
        Expand-ConfigValue '~/a/%CW_TEST_VALUE%' | Should -BeExactly "$own/a/expanded"
        Expand-ConfigValue '~\a' | Should -BeExactly "$own\a"
        Expand-ConfigValue 'a/~/b' | Should -BeExactly 'a/~/b'
    }
    It "refuses another user's folder" {
        { Expand-ConfigValue '~other/a' } | Should -Throw '*~other/a*Only ~ alone*'
    }
}

Describe 'Resolve-FullPath' {
    BeforeEach {
        Push-Location -LiteralPath $TestDrive
        $script:here = (Get-Location).ProviderPath
    }
    AfterEach { Pop-Location }

    It "starts a relative path at PowerShell's folder, not the process's" {
        [Environment]::CurrentDirectory | Should -Not -Be $here
        Resolve-FullPath 'settings.local.json' | Should -BeExactly (Join-Path $here 'settings.local.json')
        Resolve-FullPath (Join-Path '.' 'automation' '..' 'x.json') | Should -BeExactly (Join-Path $here 'x.json')
    }
    It 'keeps a full path' {
        $full = Join-Path $here 'missing' 'x.json'
        Resolve-FullPath $full | Should -BeExactly $full
    }
}

Describe 'Test-Inside' {
    It '<child> in <parent>: <expected>' -ForEach @(
        @{ Child = 'a/b/c'; Parent = 'a/b'; Expected = $true }
        @{ Child = 'a/b'; Parent = 'a/b'; Expected = $true }
        @{ Child = 'A/B/c'; Parent = 'a/b'; Expected = $true }
        @{ Child = 'a/bc'; Parent = 'a/b'; Expected = $false }
        @{ Child = 'a'; Parent = 'a/b'; Expected = $false }
    ) {
        $full = { param($Path) [IO.Path]::GetFullPath((Join-Path $TestDrive $Path)) }
        Test-Inside (& $full $child) (& $full $parent) | Should -Be $expected
    }
}
