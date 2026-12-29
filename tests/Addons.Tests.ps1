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

BeforeAll {
    $script:repository = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repository 'automation' 'Addons.ps1')
    $script:core = Get-CoreSetting
    $script:corePolicy = Get-Content -LiteralPath (Join-Path $repository 'harnesses' 'claude' 'policy.json') -Raw | ConvertFrom-Json -AsHashtable

    function Get-TestAddon([string]$Name = 'notes') {
        [ordered]@{
            schemaVersion = 1
            name          = $Name
            description   = 'Keeps notes'
            files         = @('scripts/start.py')
            hooks         = @{ SessionStart = @(@{ run = @('python3', '-I', 'scripts/start.py', '--quiet'); timeout = 15 }) }
            permissions   = @{ allow = @("mcp__mcp-gateway__$Name-read"); ask = @("mcp__mcp-gateway__$Name-write"); deny = @("mcp__mcp-gateway__$Name-drop") }
            instructions  = 'guide.md'
            mcpServers    = @("$Name-server")
            controlAllow  = @("$Name.example.com:443")
            workerDeny    = @("**.$Name.example.com")
            tests         = @(@{ name = 'It is there'; in = 'control'; run = @('test', '-r', "/opt/addons/$Name/scripts/start.py"); expect = 'ok' })
        }
    }
    # Writes an add-on to a folder of its own and returns the folder.
    function Save-Addon($Addon) {
        $folder = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory -Path (Join-Path $folder 'scripts') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $folder 'addon.json') ($Addon -is [string] ? $Addon : (ConvertTo-Json $Addon -Depth 10))
        Set-Content -LiteralPath (Join-Path $folder 'scripts' 'start.py') "print('hello')"
        Set-Content -LiteralPath (Join-Path $folder 'guide.md') 'Use the notes.'
        $folder
    }
    function Get-Refusal([scriptblock]$Action) {
        try { $null = & $Action } catch { return "$_" }
        throw 'it was accepted'
    }
    # The plan of one agent that uses these add-ons.
    function Get-TestPlan([object[]]$Addon = @(), [hashtable]$Default = @{}) {
        $folders = @($Addon | ForEach-Object { Save-Addon $_ })
        $file = Join-Path $TestDrive "$([guid]::NewGuid()).json"
        @{
            schemaVersion = 1
            host          = @{ root = (Join-Path $TestDrive 'agents'); scripts = (Join-Path $TestDrive 'copy'); logs = (Join-Path $TestDrive 'logs') }
            addons        = $folders
            defaults      = $Default
            agents        = @(@{ name = 'one' })
        } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $file
        $setting = Get-CrystalSandboxSetting -Path $file -Repository $repository
        Get-AgentPlan -Agent $setting.Agents[0] -Repository $repository
    }
    function Get-PlanText($Plan, [string]$Installed) {
        $found = @($Plan.ControlFiles | Where-Object Installed -CEQ $Installed)
        if ($found.Count -ne 1) { throw "$Installed is there $($found.Count) times" }
        [Text.Encoding]::UTF8.GetString($found[0].Content)
    }
    function Get-PlanPolicy($Plan) { Get-PlanText $Plan '/etc/claude-code/managed-settings.json' | ConvertFrom-Json -AsHashtable }
}

Describe 'Reading an add-on' {
    It 'returns what it adds, with full paths in its hooks' {
        $addon = Get-Addon (Save-Addon (Get-TestAddon))
        $addon.Name | Should -BeExactly 'notes'
        $addon.Hooks[0].Event | Should -BeExactly 'SessionStart'
        $addon.Hooks[0].Command | Should -BeExactly 'python3 -I /opt/addons/notes/scripts/start.py --quiet'
        $addon.Hooks[0].Timeout | Should -Be 15
        [Text.Encoding]::UTF8.GetString($addon.Files['scripts/start.py']) | Should -BeLike "print('hello')*"
        $addon.Instructions | Should -BeExactly 'Use the notes.'
        $addon.Allow | Should -Be @('mcp__mcp-gateway__notes-read')
    }
    It 'needs only a version, a name and a description' {
        $addon = Get-Addon (Save-Addon @{ schemaVersion = 1; name = 'empty'; description = 'Nothing' })
        @($addon.Hooks).Count + @($addon.Allow).Count + @($addon.McpServers).Count + $addon.Files.Count | Should -Be 0
    }
    It 'accepts the example in the design document' {
        $design = Get-Content -LiteralPath (Join-Path $repository 'docs' 'addons.md') -Raw
        $example = [regex]::Match($design, '(?s)```json\r?\n(\{\s*"schemaVersion": 1,\s*"name".*?)```').Groups[1].Value
        $folder = Save-Addon $example
        foreach ($name in 'session_start.py', 'prompt_clock.py', 'session_save.py') { Set-Content -LiteralPath (Join-Path $folder 'scripts' $name) '' }
        (Get-Addon $folder).Hooks.Count | Should -Be 4
    }
    It 'gives the same hash for the same files, and another when <what> changes' -ForEach @(
        @{ What = 'a script'; Change = { Add-Content -LiteralPath (Join-Path $folder 'scripts' 'start.py') '#' } }
        @{ What = 'the instructions'; Change = { Add-Content -LiteralPath (Join-Path $folder 'guide.md') 'more' } }
        @{ What = 'addon.json'; Change = { Add-Content -LiteralPath (Join-Path $folder 'addon.json') ' ' } }
    ) {
        $folder = Save-Addon (Get-TestAddon)
        $before = (Get-Addon $folder).Hash
        (Get-Addon $folder).Hash | Should -BeExactly $before
        $before | Should -MatchExactly '^[a-f0-9]{64}$'
        . $change
        (Get-Addon $folder).Hash | Should -Not -Be $before
    }
    It 'describes everything it adds, for the person who must confirm it' {
        $text = (Get-AddonSummary (Get-Addon (Save-Addon (Get-TestAddon)))) -join "`n"
        foreach ($part in 'notes', 'Keeps notes', 'SessionStart', 'python3 -I /opt/addons/notes/scripts/start.py --quiet', 'mcp__mcp-gateway__notes-read',
            'mcp__mcp-gateway__notes-write', 'mcp__mcp-gateway__notes-drop', 'notes-server', 'notes.example.com:443', '**.notes.example.com', 'guide.md', 'It is there') {
            $text.Contains($part) | Should -BeTrue -Because "it should show $part"
        }
    }
}

Describe 'Refused add-ons' {
    BeforeEach { $script:addon = Get-TestAddon }

    It 'refuses <what>' -ForEach @(
        @{ What = 'an unknown key'; Change = { $addon.disableBypassPermissionsMode = 'enable' }; Message = "*disableBypassPermissionsMode isn't a setting*" }
        @{ What = 'a permission mode'; Change = { $addon.permissions.defaultMode = 'acceptEdits' }; Message = "*permissions.defaultMode isn't a setting*" }
        @{ What = 'hosts for the worker'; Change = { $addon.workerAllow = @('example.com') }; Message = "*workerAllow isn't a setting*" }
        @{ What = 'another version'; Change = { $addon.schemaVersion = 2 }; Message = '*schemaVersion must be 1*' }
        @{ What = 'no name'; Change = { $addon.Remove('name') }; Message = '*must have name*' }
        @{ What = 'a name that is a path'; Change = { $addon.name = '../x' }; Message = "*name isn't accepted*" }
        @{ What = 'a description with a line break'; Change = { $addon.description = "a`nb" }; Message = "*description isn't accepted*" }
        @{ What = 'a description with a terminal code'; Change = { $addon.description = "a$([char]27)[2Jb" }; Message = "*description isn't accepted*" }
        @{ What = 'a description that reverses text'; Change = { $addon.description = "a$([char]0x202e)b" }; Message = "*description isn't accepted*" }
        @{ What = 'a hook that is not one of its files'; Change = { $addon.hooks.SessionStart[0].run = @('python3', '-I', 'scripts/other.py') }; Message = '*hooks.SessionStart?0?.run*files*' }
        @{ What = 'a hook that runs code from its arguments'; Change = { $addon.hooks.SessionStart[0].run = @('python3', '-c', 'print', 'scripts/start.py') }; Message = '*hooks.SessionStart?0?.run*files*' }
        @{ What = 'a hook with joined options'; Change = { $addon.hooks.SessionStart[0].run = @('python3', '-cimport', 'scripts/start.py') }; Message = '*hooks.SessionStart?0?.run*files*' }
        @{ What = 'a hook with another program'; Change = { $addon.hooks.SessionStart[0].run = @('curl', 'scripts/start.py') }; Message = '*hooks.SessionStart?0?.run*python3*' }
        @{ What = 'a hook without a script'; Change = { $addon.hooks.SessionStart[0].run = @('python3', '-I') }; Message = '*hooks.SessionStart?0?.run*files*' }
        @{ What = 'a hook without a timeout'; Change = { $addon.hooks.SessionStart[0].Remove('timeout') }; Message = '*must have timeout*' }
        @{ What = 'a hook that can take an hour'; Change = { $addon.hooks.SessionStart[0].timeout = 3600 }; Message = '*timeout*1 to 60*' }
        @{ What = 'the same tool allowed and asked for'; Change = { $addon.permissions.ask = $addon.permissions.allow }; Message = '*permissions.allow?0?*' }
        @{ What = 'a test that starts with an option'; Change = { $addon.tests[0].run = @('--privileged', 'x') }; Message = '*tests?0?.run*hyphen*' }
        @{ What = 'a test in another place'; Change = { $addon.tests[0].in = 'host' }; Message = "*tests?0?.in isn't accepted*" }
        @{ What = 'a file that is missing'; Change = { $addon.files += 'scripts/none.py' }; Message = "*scripts/none.py*doesn't exist*" }
        @{ What = 'instructions that are missing'; Change = { $addon.instructions = 'none.md' }; Message = "*none.md*doesn't exist*" }
        @{ What = 'a folder as a file'; Change = { $addon.files += 'scripts' }; Message = '*scripts*' }
    ) {
        . $change
        $folder = Save-Addon $addon
        $refusal = Get-Refusal { Get-Addon $folder }
        $refusal | Should -BeLike $message
        $refusal | Should -BeLike "$(Join-Path $folder 'addon.json'):*Nothing was changed."
    }
    It 'refuses a hook on <_>, which can approve a tool call or is not known' -ForEach 'PermissionRequest', 'PreToolUse', 'PermissionDenied', 'Elicitation', 'sessionstart', 'Other' {
        $addon.hooks = @{ $_ = @(@{ run = @('python3', 'scripts/start.py'); timeout = 5 }) }
        $folder = Save-Addon $addon
        Get-Refusal { Get-Addon $folder } | Should -BeLike "*hooks.$_ isn't a setting*SessionStart*"
    }
    It 'refuses the tool <_>' -ForEach 'Bash', 'Read', 'Write', '*', 'mcp__mcp-gateway', 'mcp__mcp-gateway__', 'mcp__mcp-gateway__*', 'mcp__*', 'mcp__a__b(x)', 'mcp__a__b*', 'mcp____b', "mcp__a__b`n", 'mcp__a__b c', '' {
        foreach ($list in 'allow', 'ask', 'deny') {
            $addon = Get-TestAddon
            $addon.permissions[$list] = @($_)
            $folder = Save-Addon $addon
            Get-Refusal { Get-Addon $folder } | Should -BeLike "*permissions.$list*Nothing was changed."
        }
    }
    It 'refuses the file <_>' -ForEach '../secret', 'scripts/../../secret', '/etc/passwd', 'C:/x', 'C:\x', 'scripts\start.py', './scripts/start.py', '.', '..', 'a//b', 'a b', '-x', 'a:b', "a`n", 'scripts/', '' {
        $addon.files = @($_)
        $addon.Remove('hooks')
        $folder = Save-Addon $addon
        Get-Refusal { Get-Addon $folder } | Should -BeLike "*files*isn't accepted*"
    }
    It 'refuses the hook argument <_>' -ForEach ';id', '$(id)', '`id`', 'a b', '&', '|', '>x', "'", '"', "a`nb", '*', '~', '{a}', '#', '\' {
        $addon.hooks.SessionStart[0].run += $_
        $folder = Save-Addon $addon
        Get-Refusal { Get-Addon $folder } | Should -BeLike "*hooks.SessionStart?0?.run?4? isn't accepted*"
    }
    It 'refuses to open <_> for control' -ForEach 'github.com:443', 'raw.githubusercontent.com', 'x.ngrok.io:443', 'x.trycloudflare.com', 'host.docker.internal:3000', '10.0.0.1', '**.example.com' {
        $addon.controlAllow = @($_)
        $folder = Save-Addon $addon
        Get-Refusal { Get-Addon $folder } | Should -BeLike '*controlAllow?0?*'
    }
    It 'refuses a credential without printing it' {
        $value = 'ghp' + '_' + 'a1' * 18
        $addon.tests[0].run += $value
        $folder = Save-Addon $addon
        $refusal = Get-Refusal { Get-Addon $folder }
        $refusal | Should -BeLike '*tests?0?.run?3? looks like a credential*'
        $refusal.Contains($value) | Should -BeFalse
    }
    It 'refuses a file over 1 MB' {
        $folder = Save-Addon $addon
        [IO.File]::WriteAllBytes((Join-Path $folder 'scripts' 'start.py'), [byte[]]::new(1MB + 1))
        Get-Refusal { Get-Addon $folder } | Should -BeLike '*scripts/start.py*1 MB*'
    }
    It 'refuses instructions that are not UTF-8 text' {
        $folder = Save-Addon $addon
        [IO.File]::WriteAllBytes((Join-Path $folder 'guide.md'), [byte[]](0x41, 0xff, 0xfe))
        Get-Refusal { Get-Addon $folder } | Should -BeLike '*guide.md*UTF-8*'
    }
    It 'refuses a folder without addon.json' {
        Get-Refusal { Get-Addon (Join-Path $TestDrive 'nothing') } | Should -BeLike "*addon.json*doesn't exist*Nothing was changed."
    }
}

Describe 'Links' {
    BeforeAll {
        # Pester removes symbolic links before it empties the test drive, but follows a junction, here back into the same folder.
        $script:folderLinks = [Collections.Generic.List[string]]::new()
        function Add-FolderLink([string]$Path, [string]$Target) {
            New-Item -ItemType ($IsWindows ? 'Junction' : 'SymbolicLink') -Path $Path -Target $Target | Out-Null
            $folderLinks.Add($Path)
        }
    }
    AfterEach {
        foreach ($link in $folderLinks) { [IO.Directory]::Delete($link) }
        $folderLinks.Clear()
    }

    It 'refuses an add-on folder that is a link' {
        $link = Join-Path $TestDrive 'link-to-addon'
        Add-FolderLink $link (Save-Addon (Get-TestAddon))
        Get-Refusal { Get-Addon $link } | Should -BeLike '*link-to-addon*is a link*'
    }
    It 'refuses an add-on folder below a link' {
        $real = Save-Addon (Get-TestAddon)
        $link = Join-Path $TestDrive 'link-to-parent'
        Add-FolderLink $link (Split-Path -Parent $real)
        Get-Refusal { Get-Addon (Join-Path $link (Split-Path -Leaf $real)) } | Should -BeLike '*link-to-parent*is a link*'
    }
    It 'refuses a file below a linked folder' {
        $folder = Save-Addon (Get-TestAddon)
        $elsewhere = Save-Addon (Get-TestAddon)
        Remove-Item -LiteralPath (Join-Path $folder 'scripts') -Recurse
        Add-FolderLink (Join-Path $folder 'scripts') (Join-Path $elsewhere 'scripts')
        Get-Refusal { Get-Addon $folder } | Should -BeLike '*scripts*is a link*'
    }
    It 'refuses <_> that is a link' -Skip:$IsWindows -ForEach 'addon.json', 'guide.md', 'scripts/start.py' {
        $folder = Save-Addon (Get-TestAddon)
        $path = Join-Path $folder $_
        Move-Item -LiteralPath $path -Destination "$path.real"
        New-Item -ItemType SymbolicLink -Path $path -Target "$path.real" | Out-Null
        Get-Refusal { Get-Addon $folder } | Should -BeLike "*$_*is a link*"
    }
    It "refuses an agent's folder below a link, which would hide what it overlaps" {
        $real = Join-Path $TestDrive 'real-root'
        New-Item -ItemType Directory -Path $real | Out-Null
        Add-FolderLink (Join-Path $TestDrive 'agents') $real
        Get-Refusal { Get-TestPlan } | Should -BeLike '*agents*is a link*'
    }
}

Describe 'An agent without add-ons' {
    It "gets the core's policy, instructions and files, and nothing else" {
        $plan = Get-TestPlan
        ConvertTo-Json (Get-PlanPolicy $plan) -Depth 20 | Should -BeExactly (ConvertTo-Json $corePolicy -Depth 20)
        $guide = (Get-Content -LiteralPath (Join-Path $repository 'harnesses' 'claude' 'CLAUDE.md') -Raw).Replace("`r`n", "`n")
        # What the setting github decides, here without it.
        $guide = $guide.Replace('{{repository}}', '<address of the repository>').Replace('{{git}}', 'It can use git with the hosts the user has allowed.')
        Get-PlanText $plan '/etc/claude-code/CLAUDE.md' | Should -BeExactly $guide
        $plan.ControlFiles.Installed | Should -Be @('/etc/claude-code/CLAUDE.md', '/etc/claude-code/managed-settings.json', '/etc/crystal-sandbox/made-from.json', '/opt/worker-bridge/worker-bridge.py', '/usr/local/bin/claude')
        $plan.Control.Allow | Should -Be (Get-Harness).ControlAllow
        $plan.Worker.Deny | Should -Be $core.workerDenyCommon
        @($plan.Addons).Count | Should -Be 0
    }
}

Describe 'Remote MCP servers' {
    It 'are only the gateway when the settings name none' {
        $policy = Get-PlanPolicy (Get-TestPlan)
        $policy.allowManagedMcpServersOnly | Should -BeTrue
        @($policy.allowedMcpServers | Where-Object { $_.ContainsKey('serverUrl') }).serverUrl | Should -Be @('http://mcp-gateway.docker.internal/*')
        @($policy.allowedMcpServers | Where-Object { -not $_.ContainsKey('serverUrl') }).Count | Should -Be 1
    }
    It 'are added to the policy by address, in a fixed order, and change nothing else in it' {
        $policy = Get-PlanPolicy (Get-TestPlan @() @{ remoteMcpServers = @('https://b.example.com/mcp', 'https://a.example.com') })
        @($policy.allowedMcpServers | ForEach-Object { $_['serverUrl'] } | Where-Object { $_ }) | Should -Be @('http://mcp-gateway.docker.internal/*', 'https://a.example.com', 'https://b.example.com/mcp')
        $policy.allowedMcpServers = $corePolicy.allowedMcpServers
        ConvertTo-Json $policy -Depth 20 | Should -BeExactly (ConvertTo-Json $corePolicy -Depth 20)
    }
}

Describe 'Tools the settings allow' {
    It 'are added to the policy after the core, in a fixed order, and change nothing else in it' {
        $tools = 'mcp__mcp-gateway__b-read', 'mcp__mcp-gateway__a-read'
        $policy = Get-PlanPolicy (Get-TestPlan @() @{ allowTools = $tools })
        $policy.permissions.allow | Should -Be (@($corePolicy.permissions.allow) + 'mcp__mcp-gateway__a-read' + 'mcp__mcp-gateway__b-read')
        $policy.permissions.allow = $corePolicy.permissions.allow
        ConvertTo-Json $policy -Depth 20 | Should -BeExactly (ConvertTo-Json $corePolicy -Depth 20)
    }
    It 'are listed once when an add-on allows them too' {
        $policy = Get-PlanPolicy (Get-TestPlan @(Get-TestAddon) @{ allowTools = @('mcp__mcp-gateway__notes-read') })
        $policy.permissions.allow | Should -Be (@($corePolicy.permissions.allow) + 'mcp__mcp-gateway__notes-read')
    }
    It "can't include <tool>, which <holder> asks for or denies" -ForEach @(
        @{ Tool = 'mcp__mcp-gateway__mcp-exec'; Holder = 'the core' }
        @{ Tool = 'mcp__mcp-gateway__mcp-add'; Holder = 'the core' }
        @{ Tool = 'mcp__mcp-gateway__notes-write'; Holder = 'add-on notes' }
        @{ Tool = 'mcp__mcp-gateway__notes-drop'; Holder = 'add-on notes' }
    ) {
        $refusal = Get-Refusal { Get-TestPlan @(Get-TestAddon) @{ allowTools = @('mcp__mcp-gateway__other', $tool) } }
        $refusal | Should -BeLike "*.json: defaults.allowTools?1? can't allow $tool, because $holder asks for approval or denies it. Nothing was changed."
    }
    It 'are all named when several are refused' {
        $refusal = Get-Refusal { Get-TestPlan @(Get-TestAddon) @{ allowTools = @('mcp__mcp-gateway__mcp-exec', 'mcp__mcp-gateway__notes-drop') } }
        $refusal | Should -BeLike "*defaults.allowTools?0? can't allow*defaults.allowTools?1? can't allow*Nothing was changed."
    }
}

Describe 'An agent with add-ons' {
    It 'adds each add-on to the policy after the core, and keeps every lock' {
        $policy = Get-PlanPolicy (Get-TestPlan @((Get-TestAddon 'second'), (Get-TestAddon 'first')))
        $policy.permissions.allow | Should -Be (@($corePolicy.permissions.allow) + 'mcp__mcp-gateway__first-read' + 'mcp__mcp-gateway__second-read')
        $policy.permissions.ask | Should -Be (@($corePolicy.permissions.ask) + 'mcp__mcp-gateway__first-write' + 'mcp__mcp-gateway__second-write')
        $policy.permissions.deny | Should -Be (@($corePolicy.permissions.deny) + 'mcp__mcp-gateway__first-drop' + 'mcp__mcp-gateway__second-drop')
        $policy.hooks.Keys | Should -Be @('SessionStart')
        $policy.hooks.SessionStart.hooks.command | Should -Be @('python3 -I /opt/addons/first/scripts/start.py --quiet', 'python3 -I /opt/addons/second/scripts/start.py --quiet')
        $policy.hooks.SessionStart[0].hooks[0].type | Should -BeExactly 'command'
        $policy.hooks.SessionStart[0].hooks[0].timeout | Should -Be 15
        foreach ($key in $corePolicy.Keys | Where-Object { $_ -ne 'permissions' }) {
            ConvertTo-Json $policy[$key] -Depth 20 | Should -BeExactly (ConvertTo-Json $corePolicy[$key] -Depth 20)
        }
        foreach ($lock in 'disableBypassPermissionsMode', 'disableAutoMode') { $policy.permissions[$lock] | Should -BeExactly 'disable' }
    }
    It 'adds the instructions under the name of the add-on, and its files where the hooks expect them' {
        $plan = Get-TestPlan (Get-TestAddon)
        Get-PlanText $plan '/etc/claude-code/CLAUDE.md' | Should -BeLike "# Control sandbox*`n`n## Add-on: notes`n`nUse the notes.`n"
        Get-PlanText $plan '/opt/addons/notes/scripts/start.py' | Should -BeLike "print('hello')*"
        ($plan.ControlFiles | Where-Object Installed -EQ '/opt/addons/notes/scripts/start.py').Build | Should -BeExactly 'files/opt/addons/notes/scripts/start.py'
    }
    It 'adds servers and hosts once' {
        $addon = Get-TestAddon
        $addon.mcpServers = @('shared', 'own')
        $plan = Get-TestPlan $addon @{ mcpServers = @('shared') }
        $plan.Control.McpServers | Should -Be @('shared', 'own')
        $plan.Control.Allow | Should -Be (@((Get-Harness).ControlAllow) + 'notes.example.com:443')
        $plan.Worker.Deny | Should -Be (@($core.workerDenyCommon) + '**.notes.example.com')
    }
    It 'gives identical files whatever order the add-ons are listed in' {
        $hashes = foreach ($order in @('b', 'a', 'c'), @('c', 'b', 'a')) {
            $plan = Get-TestPlan @($order | ForEach-Object { Get-TestAddon $_ })
            ($plan.ControlFiles | ForEach-Object { "$($_.Installed) $($_.Hash)" }) -join "`n"
        }
        $hashes[0] | Should -BeExactly $hashes[1]
    }
    It 'gives each file its SHA-256, and text with LF only and a final line break' {
        $plan = Get-TestPlan (Get-TestAddon)
        foreach ($file in $plan.ControlFiles) {
            $file.Hash | Should -BeExactly ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([byte[]]$file.Content)).ToLowerInvariant())
        }
        foreach ($name in 'managed-settings.json', 'CLAUDE.md') {
            $text = Get-PlanText $plan "/etc/claude-code/$name"
            $text.Contains("`r") | Should -BeFalse
            $text | Should -MatchExactly '[^\n]\n\z'
        }
    }
    It 'refuses <what>' -ForEach @(
        @{ What = 'two add-ons with one name'; Change = { $second.name = 'first' }; Message = "*name 'first' is already used*" }
        @{ What = 'allowing a tool another asks for'; Change = { $second.permissions.allow = @('mcp__mcp-gateway__first-write') }; Message = '*mcp__mcp-gateway__first-write*first*' }
        @{ What = 'allowing a tool another denies'; Change = { $second.permissions.allow = @('mcp__mcp-gateway__first-drop') }; Message = '*mcp__mcp-gateway__first-drop*first*' }
        @{ What = 'denying a tool an earlier one allows'; Change = { $second.permissions.deny = @('mcp__mcp-gateway__first-read') }; Message = '*mcp__mcp-gateway__first-read*' }
        @{ What = 'allowing what the core asks for'; Change = { $second.permissions.allow = @('mcp__mcp-gateway__mcp-exec') }; Message = '*mcp__mcp-gateway__mcp-exec*core*' }
        @{ What = 'allowing what the core denies'; Change = { $second.permissions.allow = @('mcp__mcp-gateway__mcp-add') }; Message = '*mcp__mcp-gateway__mcp-add*core*' }
        @{ What = 'denying a host the worker is given'; Change = { $second.workerDeny = @('**.npmjs.org') }; Message = '*npmjs.org*registry.npmjs.org:443*' }
    ) {
        $first = Get-TestAddon 'first'
        $second = Get-TestAddon 'second'
        . $change
        $refusal = Get-Refusal { Get-TestPlan @($first, $second) @{ sources = @('npm') } }
        $refusal | Should -BeLike $message
        $refusal | Should -BeLike '*Nothing was changed.'
    }
}

Describe 'The policy of Claude Code' {
    It 'has every lock' {
        foreach ($lock in 'allowManagedPermissionRulesOnly', 'allowManagedHooksOnly', 'allowManagedMcpServersOnly', 'disableSideloadFlags', 'disableSkillShellExecution') { $corePolicy[$lock] | Should -BeTrue }
        $corePolicy.permissions.disableBypassPermissionsMode | Should -BeExactly 'disable'
        $corePolicy.permissions.disableAutoMode | Should -BeExactly 'disable'
    }
    It 'denies the tools that run commands, write files, publish or attach servers' {
        foreach ($tool in 'Bash', 'Cd', 'PowerShell', 'Write', 'Edit', 'NotebookEdit', 'WebFetch', 'Artifact', 'mcp__mcp-gateway__mcp-add', 'mcp__mcp-gateway__code-mode', 'mcp__mcp-gateway__code-mode-run') { $corePolicy.permissions.deny | Should -Contain $tool }
    }
    It 'keeps the session survey, which can ask to upload the transcript, from appearing' {
        $corePolicy.ContainsKey('feedbackSurveyRate') | Should -BeTrue
        $corePolicy['feedbackSurveyRate'] | Should -Be 0
    }
    It 'allows no gateway tool or connector' {
        $corePolicy.permissions.allow | Should -Be @('Read', 'Skill', 'Agent', 'WebSearch', 'mcp__worker')
    }
}
