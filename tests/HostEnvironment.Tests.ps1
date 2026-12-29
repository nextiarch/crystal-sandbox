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

# What Windows does for hostEnvironment. tests/python/test_host_environment.py tests what happens in control.
BeforeAll {
    $script:repository = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repository 'automation' 'Plan.ps1')
    . (Join-Path $repository 'automation' 'AcceptanceTests.ps1')
    . (Join-Path $repository 'harnesses' 'claude' 'harness.ps1')
    $script:harness = Get-Harness

    function Save-Text([string]$Path, [string]$Text) {
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path)) | Out-Null
        [IO.File]::WriteAllText($Path, $Text)
    }
    function Get-TestPlan($HostEnvironment) {
        $file = Join-Path $base 'settings.json'
        $agent = $HostEnvironment ? @{ name = 'one'; hostEnvironment = $HostEnvironment } : @{ name = 'one' }
        Save-Text $file (ConvertTo-Json -Depth 10 @{
                schemaVersion = 1
                host          = @{ root = (Join-Path $base 'agents'); scripts = (Join-Path $base 'copy'); logs = (Join-Path $base 'logs') }
                agents        = @($agent)
            })
        Get-SetupPlan -ConfigPath $file -Repository $repository
    }
    function Get-PlanText($Plan, [string]$Installed) {
        $found = @($Plan.ControlFiles | Where-Object Installed -CEQ $Installed)
        if ($found.Count -ne 1) { throw "$Installed is there $($found.Count) times" }
        [Text.Encoding]::UTF8.GetString($found[0].Content)
    }
}

Describe 'hostEnvironment' {
    BeforeEach {
        $script:base = Join-Path $TestDrive ([guid]::NewGuid())
        $script:claude = Join-Path $base 'home' '.claude'
        Save-Text (Join-Path $claude 'CLAUDE.md') 'My rules'
        Save-Text (Join-Path $claude 'rules' 'a.md') 'a'
        Save-Text (Join-Path $claude '.credentials.json') '{}'
    }

    It 'shares what the settings list, whatever it is' {
        $plan = Get-TestPlan @{ folder = $claude; share = @('rules/a.md', 'history.jsonl', 'plugins') }
        Save-Text (Join-Path $claude 'history.jsonl') '{}'
        $plan.HostEnvironment.Share | Should -Be @('rules/a.md', 'history.jsonl', 'plugins')
        $mount = Get-HostEnvironmentMount $plan.HostEnvironment $harness
        $mount.Mounts.Target | Should -Be @('/link/host-environment/rules/a.md', '/link/host-environment/history.jsonl')
        $mount.Mounts[0].Source | Should -BeExactly ([IO.Path]::GetFullPath((Join-Path $claude 'rules' 'a.md')))
        $mount.Missing | Should -Be @('plugins')
        $mount.Private | Should -Be @('history.jsonl')
        $mount.Problem.Count | Should -Be 0
    }
    It 'refuses to share the sign-in: <What>' -ForEach @(
        @{ What = 'the file'; Up = $false; Share = '.credentials.json' }
        @{ What = 'the file in other letters'; Up = $false; Share = '.Credentials.JSON' }
        @{ What = 'the folder that holds it'; Up = $true; Share = '.claude' }
        @{ What = 'the file, before it exists'; Up = $false; Share = 'backups/.credentials.json' }
    ) {
        $mount = Get-HostEnvironmentMount (Get-TestPlan @{ folder = ($up ? (Split-Path -Parent $claude) : $claude); share = @($share, 'x') }).HostEnvironment $harness
        $mount.Problem | Should -HaveCount 1
        $mount.Problem[0] | Should -BeLike "*can't share $share*sign-in*"
        $mount.Mounts | Should -BeNullOrEmpty
    }
    It 'warns about what plugins stored only when that is shared' {
        [IO.Directory]::CreateDirectory((Join-Path $claude 'plugins' 'data' 'x')) | Out-Null
        [IO.Directory]::CreateDirectory((Join-Path $claude 'plugins' 'cache')) | Out-Null
        foreach ($case in @{ Name = 'plugins'; Count = 1 }, @{ Name = 'plugins/data/x'; Count = 1 }, @{ Name = 'plugins/cache'; Count = 0 }) {
            $mount = Get-HostEnvironmentMount (Get-TestPlan @{ folder = $claude; share = @($case.Name) }).HostEnvironment $harness
            $mount.Private.Count | Should -Be $case.Count -Because $case.Name
            $mount.Mounts.Count | Should -Be 1
        }
    }
    It 'has a default list without the sign-in or conversations' {
        $plan = Get-TestPlan @{ folder = $claude }
        $plan.HostEnvironment.Share | Should -Be @('CLAUDE.md', 'settings.json', 'rules', 'agents', 'commands', 'hooks')
        (Get-HostEnvironmentMount $plan.HostEnvironment $harness).Private.Count | Should -Be 0
    }
    It 'shares nothing, without a problem, when the folder is missing' {
        $mount = Get-HostEnvironmentMount (Get-TestPlan @{ folder = (Join-Path $base 'none') }).HostEnvironment $harness
        $mount.Problem.Count | Should -Be 0
        $mount.Mounts.Count | Should -Be 0
        $mount.Missing | Should -Be @('CLAUDE.md', 'settings.json')
        $mount.Create | Should -Be @('rules', 'agents', 'commands', 'hooks')
    }
    It 'makes the missing folders, empty, and then shares them' {
        $setting = (Get-TestPlan @{ folder = $claude }).HostEnvironment
        $before = Get-HostEnvironmentMount $setting $harness
        $before.Create | Should -Be @('agents', 'commands', 'hooks')
        Test-Path (Join-Path $claude 'agents') | Should -BeFalse
        New-HostEnvironmentFolder $setting $before.Create | Should -BeNullOrEmpty
        $after = Get-HostEnvironmentMount $setting $harness
        $after.Create.Count | Should -Be 0
        $after.Missing | Should -Be @('settings.json')
        $after.Mounts.Target | Should -Be @('/link/host-environment/CLAUDE.md', '/link/host-environment/rules', '/link/host-environment/agents', '/link/host-environment/commands', '/link/host-environment/hooks')
        Get-Content (Join-Path $claude 'rules' 'a.md') | Should -Be 'a'
        @(Get-ChildItem (Join-Path $claude 'agents')).Count | Should -Be 0
    }
    It 'makes the Claude folder too when that is missing' {
        $setting = (Get-TestPlan @{ folder = (Join-Path $base 'none' '.claude') }).HostEnvironment
        New-HostEnvironmentFolder $setting @('rules') | Should -BeNullOrEmpty
        (Get-HostEnvironmentMount $setting $harness).Mounts.Target | Should -Be @('/link/host-environment/rules')
    }
    It 'goes on without a folder that cannot be made' {
        Save-Text (Join-Path $base 'file') 'x'
        $setting = [pscustomobject]@{ Folder = (Join-Path $base 'file'); Share = @('rules') }
        New-HostEnvironmentFolder $setting @('rules') | Should -BeLike '*rules could not be made: ?*'
    }
    It 'makes nothing behind a link' -Skip:$IsWindows {
        New-Item -ItemType SymbolicLink -Path (Join-Path $base 'linked') -Target $claude | Out-Null
        $mount = Get-HostEnvironmentMount ([pscustomobject]@{ Folder = (Join-Path $base 'linked'); Share = @('agents') }) $harness
        $mount.Create.Count | Should -Be 0
        $mount.Missing | Should -Be @('agents')
    }
    It 'reports a shared item that is a link' -Skip:$IsWindows {
        New-Item -ItemType SymbolicLink -Path (Join-Path $claude 'agents') -Target (Join-Path $claude 'rules') | Out-Null
        $mount = Get-HostEnvironmentMount (Get-TestPlan @{ folder = $claude; share = @('agents') }).HostEnvironment $harness
        $mount.Problem | Should -BeLike '*agents*is a link*'
        $mount.Mounts.Count | Should -Be 0
    }
    It 'refuses to share <_>' -ForEach '..', '.', '../x', 'a/../b', 'a/..', './a', '/etc', 'C:/x', 'a\b', 'a b', 'a/', 'a//b', 'a:b', 'a*', "a`n", '' {
        $name = $_
        { Get-TestPlan @{ folder = $claude; share = @($name) } } | Should -Throw '*hostEnvironment.share*Nothing was changed.'
    }
    It 'refuses <what>' -ForEach @(
        @{ What = 'a relative folder'; Value = @{ folder = 'relative' }; Message = '*hostEnvironment.folder must be a full path*' }
        @{ What = 'an empty list'; Value = @{ share = @() }; Message = '*hostEnvironment*' }
        @{ What = 'an unknown key'; Value = @{ mode = 'rw' }; Message = "*mode isn't a setting*" }
        @{ What = 'an item inside another'; Value = @{ share = @('rules', 'rules/a.md') }; Message = '*rules/a.md*rules already covers*' }
    ) {
        $setting = @{ folder = $claude }
        foreach ($key in $value.Keys) { $setting[$key] = $value[$key] }
        { Get-TestPlan $setting } | Should -Throw $message
    }
    It 'refuses a folder that an agent can write to' {
        { Get-TestPlan @{ folder = (Join-Path $base 'agents' 'one' 'project' '.claude') } } | Should -Throw '*overlaps*'
    }
    It 'gives control the loader, a launcher that runs it first, and one fixed hook for each event' {
        $plan = Get-TestPlan @{ folder = $claude }
        Get-PlanText $plan '/opt/host-environment/loader.py' | Should -BeLike '#!/usr/bin/env python3*'
        Get-PlanText $plan '/usr/local/bin/claude' | Should -MatchExactly '(?s)\A#!/bin/sh\n((#[^\n]*)?\n)*python3 -I /opt/host-environment/loader\.py load /link/host-environment /etc/crystal-sandbox/host-environment\.json \|\| echo [^\n]+\nexec /opt/claude/claude --tools='
        $config = Get-PlanText $plan '/etc/crystal-sandbox/host-environment.json' | ConvertFrom-Json
        $config.folder | Should -BeExactly ([IO.Path]::GetFullPath($claude))
        $config.harness | Should -BeExactly 'claude'
        $config.share | Should -Be $harness.Share
        $policy = Get-PlanText $plan '/etc/claude-code/managed-settings.json' | ConvertFrom-Json -AsHashtable
        $policy['allowManagedHooksOnly'] | Should -BeTrue
        $policy['hooks'].Keys | Sort-Object | Should -Be (Get-HarnessEvent | Sort-Object)
        $policy['hooks']['Stop'][0]['hooks'][0]['command'] | Should -BeExactly 'python3 -I /opt/host-environment/loader.py hook Stop'
        foreach ($name in 'SessionStart', 'UserPromptSubmit') {
            $policy['hooks'][$name][0]['hooks'][0]['command'] | Should -BeExactly "python3 -I /opt/host-environment/loader.py hook $name /link/host-environment /etc/crystal-sandbox/host-environment.json"
        }
    }
    It 'makes control out of date when the list changes, and not when a shared file does' {
        $before = (Get-TestPlan @{ folder = $claude }).ControlFiles.Hash
        Save-Text (Join-Path $claude 'settings.json') '{ "hooks": {} }'
        (Get-TestPlan @{ folder = $claude }).ControlFiles.Hash | Should -Be $before
        (Get-TestPlan @{ folder = $claude; share = @('rules') }).ControlFiles.Hash | Should -Not -Be $before
    }
    It 'adds nothing to control without the setting' {
        $plan = Get-TestPlan
        $plan.HostEnvironment | Should -BeNullOrEmpty
        $plan.ControlFiles.Installed | Should -Not -Contain '/opt/host-environment/loader.py'
        ($plan.ControlFiles | Where-Object Installed -EQ '/usr/local/bin/claude').Hash | Should -Be (Get-FileHash -LiteralPath (Join-Path $repository 'harnesses' 'claude' 'launcher')).Hash
    }
    It 'has the events an add-on can use' {
        $schema = Get-Content -LiteralPath (Join-Path $repository 'automation' 'addon.schema.json') -Raw | ConvertFrom-Json -AsHashtable
        Get-HarnessEvent | Sort-Object | Should -Be ($schema['properties']['hooks']['properties'].Keys | Sort-Object)
    }
    It 'is tested in a real agent: loading works, and nothing shared can be written' {
        $tests = @(Get-AcceptanceTest (Get-TestPlan @{ folder = $claude; share = @('rules') }) 'mark') | Where-Object What -Like '*your own settings'
        $tests.Count | Should -Be 2
        "$($tests.Run)" | Should -BeLike '*/link/host-environment/rules*'
    }
}

Describe 'A loader of the user''s own' {
    BeforeEach {
        $script:base = Join-Path $TestDrive ([guid]::NewGuid())
        $script:own = Join-Path $base 'tools' 'load.py'
        Save-Text $own 'print("mine")'
        $script:setting = @{ folder = (Join-Path $base 'dotfiles'); share = @('any/thing.toml'); loader = $own }
    }

    It 'takes the place of the harness''s, and is called in the same way' {
        $plan = Get-TestPlan $setting
        Get-PlanText $plan '/opt/host-environment/loader.py' | Should -BeExactly 'print("mine")'
        Get-PlanText $plan '/usr/local/bin/claude' | Should -BeLike "*`npython3 -I /opt/host-environment/loader.py load /link/host-environment /etc/crystal-sandbox/host-environment.json || *"
        (Get-PlanText $plan '/etc/crystal-sandbox/host-environment.json' | ConvertFrom-Json).share | Should -Be @('any/thing.toml')
    }
    It 'has to be accepted, and again after a change, which also makes control out of date' {
        $plan = Get-TestPlan $setting
        $item = @(Get-AddonToConfirm $plan)
        $item.Count | Should -Be 1
        $item[0].State | Should -Be 'new'
        $item[0].Source | Should -BeExactly ([IO.Path]::GetFullPath($own))
        Save-AcceptedAddon $plan
        @(Get-AddonToConfirm (Get-TestPlan $setting)).Count | Should -Be 0
        Save-Text $own 'print("changed")'
        $after = Get-TestPlan $setting
        @(Get-AddonToConfirm $after).State | Should -Be @('changed')
        $after.ControlFiles.Hash | Should -Not -Be $plan.ControlFiles.Hash
    }
    It 'needs no answer when the harness''s own is used' {
        $setting.Remove('loader')
        @(Get-AddonToConfirm (Get-TestPlan $setting)).Count | Should -Be 0
    }
    It 'is refused when it <what>' -ForEach @(
        @{ What = 'is a relative path'; Change = { $setting.loader = 'load.py' }; Message = '*hostEnvironment.loader must be a full path*' }
        @{ What = 'is missing'; Change = { $setting.loader = "$own.none" }; Message = "*hostEnvironment.loader names*doesn't exist*Nothing was changed." }
        @{ What = 'is too large'; Change = { [IO.File]::WriteAllBytes($own, [byte[]]::new(1MB + 1)) }; Message = '*hostEnvironment.loader*over 1 MB*' }
        @{ What = 'is where an agent can write'; Change = { $setting.loader = Join-Path $base 'agents' 'one' 'project' 'load.py' }; Message = '*overlaps*' }
    ) {
        . $change
        { Get-TestPlan $setting } | Should -Throw $message
    }
    It 'is refused when it is a link' -Skip:$IsWindows {
        New-Item -ItemType SymbolicLink -Path "$own.link" -Target $own | Out-Null
        $setting.loader = "$own.link"
        { Get-TestPlan $setting } | Should -Throw '*hostEnvironment.loader*is a link*'
    }
}
