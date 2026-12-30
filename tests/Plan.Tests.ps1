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
    . (Join-Path $repository 'automation' 'Plan.ps1')
    . (Join-Path $repository 'automation' 'AcceptanceTests.ps1')

    function Get-Refusal([scriptblock]$Action) {
        try { $null = & $Action } catch { return "$_" }
        throw 'it was accepted'
    }
    function Save-Setting([hashtable]$Default = @{}, [string[]]$Addon = @(), $GitHub, [switch]$ForwardingOff, $ArtifactRepository) {
        $base = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory -Path $base | Out-Null
        $file = Join-Path $base 'settings.json'
        $folders = @{ root = (Join-Path $base 'agents'); scripts = (Join-Path $base 'copy'); logs = (Join-Path $base 'logs') }
        if ($ForwardingOff) { $folders.sshAgentForwarding = 'off' }
        $data = @{
            schemaVersion = 1
            host          = $folders
            addons        = $Addon
            defaults      = $Default
            agents        = @($null -ne $GitHub ? @{ name = 'one'; github = $GitHub } : @{ name = 'one' })
        }
        if ($ArtifactRepository) { $data.artifactRepository = $ArtifactRepository }
        $data | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $file
        $file
    }
    function Save-Addon {
        $folder = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory -Path $folder | Out-Null
        Set-Content -LiteralPath (Join-Path $folder 'start.py') 'print(1)'
        @{
            schemaVersion = 1; name = 'notes'; description = 'Keeps notes'; files = @('start.py')
            hooks = @{ SessionStart = @(@{ run = @('python3', 'start.py'); timeout = 5 }) }
            tests = @(@{ name = 'It starts'; in = 'control'; run = @('python3', '/opt/addons/notes/start.py'); expect = '(1)' })
        } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $folder 'addon.json')
        $folder
    }
    function Get-PlanFile([string]$Installed, [byte[]]$Content) {
        [pscustomobject]@{ Build = "files$Installed"; Installed = $Installed; Content = $Content; Hash = Get-ContentHash $Content }
    }
    $script:withCli = @{ cli = $true; credential = 'host-gh' }
    $script:gitOnly = @{ cli = $false; credential = 'none' }
    function Get-Plan([string]$File) { Get-SetupPlan -ConfigPath $File -Repository $repository }
}

Describe 'The plan of an agent' {
    It 'gives the agent its own image name, and a kit and state outside its folder' {
        $two = Get-Plan (Save-Setting)
        $two.ControlTag | Should -BeExactly 'crystal-sandbox-one-control:1'
        $two.State | Should -BeExactly (Join-Path $two.Logs 'state' 'one')
        # sbx names the sandbox's agent after the kit's folder, and setup checks that name.
        $two.KitFolder | Should -BeExactly (Join-Path $two.State 'worker')
        Test-Inside $two.KitFolder $two.Folder | Should -BeFalse
        $two.Temp | Should -BeExactly (Join-Path $two.Logs 'temp')
    }
    It 'makes control out of date when <what> changes' -ForEach @(
        @{ What = "the harness's image"; Default = @{ images = @{ harness = 'probe' } } }
        @{ What = "control's image"; Default = @{ images = @{ control = 'probe' } } }
        @{ What = 'the list of MCP servers'; Default = @{ mcpServers = @('other') } }
    ) {
        $hash = { param($Plan) ($Plan.ControlFiles | Where-Object Installed -EQ '/etc/crystal-sandbox/made-from.json').Hash }
        & $hash (Get-Plan (Save-Setting $default)) | Should -Not -Be (& $hash (Get-Plan (Save-Setting)))
    }
    It 'makes control, and only its policy, out of date when a tool is allowed' {
        $before = (Get-Plan (Save-Setting)).ControlFiles
        $after = (Get-Plan (Save-Setting @{ allowTools = @('mcp__mcp-gateway__notes-read') })).ControlFiles
        $output = (@($before | ForEach-Object { "$($_.Hash)  $($_.Installed)" }) + 'end') -join "`n"
        Get-OutdatedFile $after $output | Should -Be '/etc/claude-code/managed-settings.json'
    }
}

Describe 'Get-HostLayout' {
    It 'gives the folders and sandboxes' {
        $file = Save-Setting
        $layout = Get-HostLayout -ConfigPath $file -Repository $repository
        $base = Split-Path -Parent $file
        $layout.Scripts | Should -BeExactly (Get-HostPath (Join-Path $base 'copy'))
        $layout.Logs | Should -BeExactly (Get-HostPath (Join-Path $base 'logs'))
        @($layout.AgentFolders).Count | Should -Be 1
        $layout.Sandboxes[0] | Should -BeLike '*-control'
        $layout.Sandboxes[1] | Should -BeLike '*-worker'
    }
    BeforeAll { function Get-HostPath([string]$Path) { [IO.Path]::GetFullPath($Path) } }
}

Describe 'Files on their way to a build' {
    It 'writes each file where the Dockerfile expects it, byte for byte' {
        $plan = Get-Plan (Save-Setting @{} @(Save-Addon))
        $folder = Join-Path $TestDrive 'build'
        Export-PlanFile $plan.ControlFiles $folder
        foreach ($file in $plan.ControlFiles) {
            (Get-FileHash -LiteralPath (Join-Path $folder "files$($file.Installed)")).Hash | Should -Be $file.Hash
        }
        @(Get-ChildItem -LiteralPath $folder -Recurse -File -Force).Count | Should -Be $plan.ControlFiles.Count
    }
    It 'refuses to write outside the folder' {
        { Export-PlanFile @([pscustomobject]@{ Build = '../x'; Content = [byte[]]@(1) }) (Join-Path $TestDrive 'build2') } | Should -Throw '*outside*'
    }
}

Describe "The worker's kit" {
    BeforeAll {
        function Get-KitText($Plan, [string]$Name, [string]$Image = 'example.com/base:1@sha256:abc') {
            [Text.Encoding]::UTF8.GetString((Get-WorkerKitFile -Plan $Plan -Repository $repository -Image $Image | Where-Object Build -EQ $Name).Content)
        }
        function Get-KitDifference($Made, $Now) {
            $file = @(Get-WorkerKitFile -Plan $Made -Repository $repository -Image 'x') | Where-Object Build -EQ 'made-from.json'
            Get-WorkerDifference -Plan $Now -Repository $repository -Output "$($file.Hash)  $($file.Installed)`nend"
        }
    }
    It 'is built on the image it is given, and changes nothing else in the Dockerfile' {
        $original = (Get-Content -LiteralPath (Join-Path $repository 'worker' 'worker.dockerfile') -Raw).Replace("`r`n", "`n") -split "`n"
        $made = (Get-KitText (Get-Plan (Save-Setting)) 'worker.dockerfile') -split "`n"
        $changed = @(for ($i = 0; $i -lt $original.Count; $i++) { if ($original[$i] -cne $made[$i]) { $made[$i] } })
        $changed | Should -Be @('FROM example.com/base:1@sha256:abc')
        $made.Count | Should -Be $original.Count
    }
    It 'has every file the Dockerfile copies' {
        $plan = Get-Plan (Save-Setting)
        $names = @(Get-WorkerKitFile -Plan $plan -Repository $repository -Image 'x').Build
        $names | Should -Be @('worker.yaml', 'worker.dockerfile', 'worker-runner.py', 'package-registry.py', 'packages.txt', 'made-from.json')
        foreach ($line in (Get-KitText $plan 'worker.dockerfile') -split "`n" -match '^COPY ') {
            $words = @($line -split ' ' | Where-Object { $_ -notlike '--*' })
            foreach ($copied in $words[1..($words.Count - 2)]) { $names | Should -Contain $copied }
        }
    }
    It 'adds no package unless the settings name one, and lists each on its own line' {
        Get-KitText (Get-Plan (Save-Setting)) 'packages.txt' | Should -BeExactly ''
        Get-KitText (Get-Plan (Save-Setting @{ packages = @('nodejs-24', 'g++') })) 'packages.txt' | Should -BeExactly "g++`nnodejs-24`n"
        Get-KitText (Get-Plan (Save-Setting @{ packages = @('nodejs-24', 'gh') } -GitHub $withCli)) 'packages.txt' | Should -BeExactly "gh`nnodejs-24`n"
        Get-KitText (Get-Plan (Save-Setting -GitHub $gitOnly)) 'packages.txt' | Should -BeExactly ''
    }
    It 'is current when nothing changed, whatever the order of the packages and the digest of the tag' {
        Get-KitDifference (Get-Plan (Save-Setting @{ packages = @('jq', 'g++') })) (Get-Plan (Save-Setting @{ packages = @('g++', 'jq') })) | Should -BeNullOrEmpty
    }
    It 'is out of date when <what> changes' -ForEach @(
        @{ What = 'the image'; Default = @{ images = @{ worker = 'probe' } } }
        @{ What = 'the list of packages'; Default = @{ packages = @('jq') } }
        @{ What = 'the use of gh'; Default = @{ github = @{ cli = $true; credential = 'none' } } }
    ) {
        Get-KitDifference (Get-Plan (Save-Setting)) (Get-Plan (Save-Setting $default)) | Should -BeLike '*packages*'
    }
    It 'is out of date when <_> in the repository changes' -ForEach 'worker.yaml', 'worker.dockerfile', 'worker-runner.py', 'package-registry.py' {
        $copy = Join-Path $TestDrive ([guid]::NewGuid())
        Copy-Item -LiteralPath (Join-Path $repository 'worker') -Destination (Join-Path $copy 'worker') -Recurse
        Add-Content -LiteralPath (Join-Path $copy 'worker' $_) '# changed'
        $plan = Get-Plan (Save-Setting)
        $file = @(Get-WorkerKitFile -Plan $plan -Repository $copy -Image 'x') | Where-Object Build -EQ 'made-from.json'
        Get-WorkerDifference -Plan $plan -Repository $repository -Output "$($file.Hash)  $($file.Installed)`nend" | Should -Not -BeNullOrEmpty
    }
    It 'counts as out of date without a record of what it was made from' {
        $missing = "missing /etc/crystal-sandbox/made-from.json`nend"
        Get-WorkerDifference -Plan (Get-Plan (Save-Setting)) -Repository $repository -Output $missing | Should -Not -BeNullOrEmpty
    }
    It 'is never judged by output that was cut short' {
        { Get-WorkerDifference -Plan (Get-Plan (Save-Setting)) -Repository $repository -Output 'missing /etc/crystal-sandbox/made-from.json' } | Should -Throw "*couldn't be read*"
    }
}

Describe 'The setting github' {
    BeforeAll {
        function Get-Guide($Plan) { [Text.Encoding]::UTF8.GetString(($Plan.ControlFiles | Where-Object Installed -EQ '/etc/claude-code/CLAUDE.md').Content) }
        function Get-What($Setting) { @(Get-AcceptanceTest (Get-Plan $Setting) 'mark').What }
    }
    It 'is described to Claude as it is' {
        $cli, $git, $none = foreach ($set in $withCli, $gitOnly, $false) { Get-Guide (Get-Plan (Save-Setting -GitHub $set)) }
        $cli | Should -BeLike '*https://github.com/<owner>/<repo>.git*never call the GitHub API directly*'
        $cli.Contains('(`api.github.com`) is blocked') | Should -BeFalse
        $git | Should -BeLike '*https://github.com/<owner>/<repo>.git*'
        $git.Contains('(`api.github.com`) is blocked') | Should -BeTrue
        $none | Should -Not -BeLike '*github*'
        foreach ($guide in $cli, $git, $none) { $guide.Contains('{{') | Should -BeFalse }
    }
    It 'decides which tests of GitHub a worker gets' {
        $cli = Get-What (Save-Setting -GitHub $withCli)
        foreach ($text in 'Policy allows github.com', 'Policy allows api.github.com', 'Policy allows results-receiver.actions.githubusercontent.com', 'Worker can use the GitHub CLI', 'Worker can reach github.com with git', 'Host has a GitHub credential for the worker, if its gh is signed in') { $cli | Should -Contain $text }
        $git = Get-What (Save-Setting -GitHub $gitOnly)
        $git | Should -Contain 'Worker can reach github.com with git'
        $git | Should -Not -Contain 'Worker can use the GitHub CLI'
        $git | Should -Not -BeLike '*credential*'
        $git | Should -Contain 'Host has no GitHub secret for the worker'
        $cli | Should -Not -Contain 'Host has no GitHub secret for the worker'
        $none = Get-What (Save-Setting @{ sources = @('pypi') })
        @($none | Where-Object { $_ -match 'GitHub CLI|git |credential|github\.com' }) | Should -Be @('Policy blocks api.github.com for control', 'Control has no sudo, Docker or GitHub CLI')
    }
    It 'changes nothing about what protects the sandboxes' {
        foreach ($set in $withCli, $gitOnly, $false) {
            $plan = Get-Plan (Save-Setting @{ sources = @('pypi') } -GitHub $set)
            $tests = @(Get-AcceptanceTest $plan 'mark')
            foreach ($text in 'Worker has no Claude Code', 'Policy blocks api.openai.com', 'Policy blocks models.github.ai', 'Control has no sudo, Docker or GitHub CLI', "Worker can't reach models (root)") { $tests.What | Should -Contain $text }
            @($tests | Where-Object Id -EQ '4').Count | Should -Be 5
            @($tests | Where-Object What -Like '*can reach*, so*').Count | Should -Be 3
            @($tests | Where-Object What -EQ 'Policy blocks api.github.com for control').Sandbox | Should -Be $plan.Control.Name
        }
    }
    It 'tests SSH keys only where the settings turn forwarding off' {
        Get-What (Save-Setting) | Should -Not -Contain 'Worker has no SSH keys'
        Get-What (Save-Setting -ForwardingOff) | Should -Contain 'Worker has no SSH keys'
    }
}

Describe 'The address that shows a worker can reach something' {
    It 'is <Url> for <What>' -ForEach @(
        @{ What = 'GitHub'; Set = @{ github = @{ cli = $false; credential = 'none' }; sources = @('npm') }; Url = 'https://github.com/robots.txt' }
        @{ What = 'a source'; Set = @{ sources = @('pypi'); workerAllow = @('a.example.com') }; Url = 'https://pypi.org/simple/pip/' }
        @{ What = 'a host'; Set = @{ workerAllow = @('a.example.com') }; Url = 'https://a.example.com/' }
        @{ What = 'a host with a port'; Set = @{ workerAllow = @('a.example.com:8443') }; Url = 'https://a.example.com:8443/' }
        @{ What = 'a host on port 80'; Set = @{ workerAllow = @('a.example.com:80') }; Url = 'http://a.example.com/' }
    ) {
        (Get-ReachableAddress (Get-Plan (Save-Setting $set))).Url | Should -BeExactly $url
    }
    It 'is missing when the worker may reach nothing' { Get-ReachableAddress (Get-Plan (Save-Setting)) | Should -BeNullOrEmpty }
}

Describe 'Comparing control with the plan' {
    BeforeAll {
        $script:files = @(
            Get-PlanFile '/etc/one' ([byte[]]@(1))
            Get-PlanFile '/etc/two' ([byte[]]@(2)))
        $script:good = "$($files[0].Hash)  /etc/one`n$($files[1].Hash)  /etc/two`nend"
    }
    It 'finds nothing when every hash matches' { @(Get-OutdatedFile $files $good).Count | Should -Be 0 }
    It 'finds a file that differs or is missing' {
        Get-OutdatedFile $files $good.Replace($files[1].Hash, 'f' * 64) | Should -Be @('/etc/two')
        Get-OutdatedFile $files "missing /etc/one`n$($files[1].Hash)  /etc/two`nend" | Should -Be @('/etc/one')
    }
    It 'refuses output that <what>' -ForEach @(
        @{ What = 'is empty'; Output = '' }
        @{ What = 'was cut short'; Output = "HASH1  /etc/one" }
        @{ What = 'leaves a file out'; Output = "HASH1  /etc/one`nend" }
    ) {
        { Get-OutdatedFile $files $output } | Should -Throw
    }
    It 'refuses output without the end marker, even when every hash is there' {
        { Get-OutdatedFile $files $good.Replace("`nend", '') } | Should -Throw "*couldn't be read*"
    }
    It 'gets that output from the real script' -Skip:$IsWindows {
        $folder = (New-Item -ItemType Directory -Path (Join-Path $TestDrive 'real')).FullName
        [IO.File]::WriteAllBytes("$folder/a", [byte[]]@(1))
        $real = @((Get-PlanFile "$folder/a" ([byte[]]@(1))), (Get-PlanFile "$folder/b" ([byte[]]@(2))))
        $output = (& sh -c (Get-HashScript) sh @($real.Installed)) -join "`n"
        Get-OutdatedFile $real $output | Should -Be @("$folder/b")
    }
}

Describe 'A machine managed by a company' {
    It 'is refused: <_>' -ForEach 'Governance: Managed by example-org', '  Governance: Unresolved', "Sync: ok`nGovernance:  Managed by x`nNAME" {
        { Assert-NotGoverned $_ } | Should -Throw '*Governance:*Nothing was changed.'
    }
    It 'is not seen in an ordinary list of rules' {
        { Assert-NotGoverned "NAME DECISION RESOURCES`nrule allow governance.example.com:443" } | Should -Not -Throw
        { Assert-NotGoverned '' } | Should -Not -Throw
    }
}

Describe 'A GitHub secret that all sandboxes share' {
    It 'is only mentioned' {
        Get-SharedSecretNote -Shared $false | Should -BeNullOrEmpty
        Get-SharedSecretNote -Shared $true | Should -BeLike '*every worker can use it*'
    }
    It 'is never set or removed by the installer' {
        $script = Get-Content -LiteralPath (Join-Path $repository 'automation' 'Install-CrystalSandbox.ps1') -Raw
        $script | Should -Not -Match "auth token|secret set|'secret', '(rm|set)'"
    }
}

Describe "Remote MCP servers and control's network" {
    It 'names each host that control does not open, once' {
        $note = Get-RemoteMcpNote -Server 'https://a.example.com/mcp', 'https://a.example.com/other', 'https://b.example.com:8443/mcp' -Allow 'b.example.com:443'
        $note | Should -BeLike "*doesn't open a.example.com:443, b.example.com:8443.*controlAllow*"
    }
    It 'says nothing when <what>' -ForEach @(
        @{ What = 'there is no server'; Server = @(); Allow = @() }
        @{ What = 'the host is open with its port'; Server = @('https://a.example.com/mcp'); Allow = @('a.example.com:443') }
        @{ What = 'the host is open for every port'; Server = @('https://a.example.com:8443'); Allow = @('a.example.com') }
    ) {
        Get-RemoteMcpNote -Server $server -Allow $allow | Should -BeNullOrEmpty
    }
}

Describe 'Changes to the whole machine' {
    It 'are none when forwarding is off and the network is locked down, or when forwarding is left to the user' {
        @(Get-HostChange -ForwardingOff $true -Forwarding 'false' -Policy 'Locked').Count | Should -Be 0
        @(Get-HostChange -ForwardingOff $false -Forwarding 'true' -Policy 'Locked').Count | Should -Be 0
    }
    It 'are listed for forwarding <Forwarding> and policy <Policy>' -ForEach @(
        @{ Forwarding = 'true'; Policy = 'Locked'; Count = 1; Text = '*SSH agent forwarding*stops every running sandbox*' }
        @{ Forwarding = ''; Policy = 'Locked'; Count = 1; Text = '*SSH agent forwarding*' }
        @{ Forwarding = 'false'; Policy = 'Open'; Count = 1; Text = '*Delete all network rules*stops every running sandbox*' }
        @{ Forwarding = 'false'; Policy = 'Unknown'; Count = 1; Text = '*Locked Down*' }
        @{ Forwarding = 'true'; Policy = 'Open'; Count = 2; Text = '*SSH*Delete all*' }
    ) {
        $changes = @(Get-HostChange -ForwardingOff $true -Forwarding $Forwarding -Policy $Policy)
        $changes.Count | Should -Be $Count
        $changes -join ' ' | Should -BeLike $Text
    }
}

Describe 'Confirming add-ons' {
    BeforeEach {
        $script:folder = Save-Addon
        $script:file = Save-Setting @{} @($folder)
    }
    It 'asks once for a new add-on, and again after a change' {
        $plan = Get-Plan $file
        @(Get-AddonToConfirm $plan).State | Should -Be @('new')
        Save-AcceptedAddon $plan
        @(Get-AddonToConfirm (Get-Plan $file)).Count | Should -Be 0
        Add-Content -LiteralPath (Join-Path $folder 'start.py') '#'
        @(Get-AddonToConfirm (Get-Plan $file)).State | Should -Be @('changed')
    }
    It 'asks again when the record of what was accepted is <what>' -ForEach @{ What = 'broken'; Text = '{' }, @{ What = 'a list'; Text = '[]' } {
        $plan = Get-Plan $file
        Save-AcceptedAddon $plan
        Set-Content -LiteralPath (Join-Path $plan.State 'accepted-addons.json') $text
        @(Get-AddonToConfirm $plan).State | Should -Be @('new')
    }
    It 'forgets an add-on that is no longer used' {
        $plan = Get-Plan $file
        Save-AcceptedAddon $plan
        $addons = $plan.Addons
        $plan.Addons = @()
        Save-AcceptedAddon $plan
        $plan.Addons = $addons
        @(Get-AddonToConfirm $plan).State | Should -Be @('new')
    }
}

Describe 'The security record' {
    It 'adds one line of JSON for each action' {
        $plan = Get-Plan (Save-Setting)
        Write-SecurityRecord $plan 'first' ([ordered]@{ hosts = @('a.example.com', 'b.example.com') })
        Write-SecurityRecord $plan 'second'
        $lines = @(Get-Content -LiteralPath (Join-Path $plan.Logs 'crystal-sandbox-security.jsonl'))
        $lines.Count | Should -Be 2
        $first = $lines[0] | ConvertFrom-Json
        $first.action | Should -BeExactly 'first'
        $first.agent | Should -BeExactly 'one'
        $first.hosts | Should -Be @('a.example.com', 'b.example.com')
        $lines[0] | Should -Match '"time":"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ"'
    }
}

Describe 'The hosts setup opened for the worker' {
    BeforeEach {
        $script:plan = Get-Plan (Save-Setting)
        function Add-Rule([string]$Action, [string[]]$Hosts, [string]$Sandbox = 'one-worker', [string]$Decision = 'allow') {
            Write-SecurityRecord $plan $Action ([ordered]@{ sandbox = $Sandbox; decision = $Decision; hosts = $Hosts })
        }
        $script:file = Join-Path $plan.Logs 'crystal-sandbox-security.jsonl'
        if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file }
    }
    It 'are none without a record' { Get-RecordedAllow $plan | Should -BeNullOrEmpty }
    It 'are those added and not removed since, without denies and hosts of control' {
        Add-Rule 'network-rules-added' @('a.example.com', 'b.example.com')
        Add-Rule 'network-rules-added' @('denied.example.com') -Decision 'deny'
        Add-Rule 'network-rules-added' @('control.example.com') -Sandbox 'one-control'
        Add-Rule 'network-rules-removed' @('a.example.com')
        Get-RecordedAllow $plan | Should -Be @('b.example.com')
    }
    It 'are forgotten when the worker is made again' {
        Add-Rule 'network-rules-added' @('a.example.com')
        Write-SecurityRecord $plan 'worker-kit-made'
        Get-RecordedAllow $plan | Should -BeNullOrEmpty
    }
    It "leave out another agent's" {
        Write-SecurityRecord ([pscustomobject]@{ Name = 'two'; Logs = $plan.Logs }) 'network-rules-added' @{ sandbox = 'one-worker'; decision = 'allow'; hosts = @('a.example.com') }
        Get-RecordedAllow $plan | Should -BeNullOrEmpty
    }
    It "can't be told from a damaged record, which is an error" {
        Add-Rule 'network-rules-added' @('a.example.com')
        Add-Content -LiteralPath $file -Value '{"agent":"one","act'
        { Get-RecordedAllow $plan } | Should -Throw "*Line 2 of*isn't JSON*"
    }
}

Describe 'The acceptance tests' {
    It 'test each source of the agent, and without any still show that the probes can reach something' {
        $what = @(Get-AcceptanceTest (Get-Plan (Save-Setting @{ sources = @('pypi', 'debian') })) 'mark').What
        foreach ($text in 'Policy allows pypi.org', 'Policy allows deb.debian.org', 'Worker can reach its source pypi', 'Worker can reach its source debian') { $what | Should -Contain $text }
        $what | Should -Not -BeLike '*npm*'
        $none = @(Get-AcceptanceTest (Get-Plan (Save-Setting)) 'mark')
        @($none | Where-Object What -Like '*can reach*, so*').Count | Should -Be 0
        @($none | Where-Object Id -EQ '4').Count | Should -Be 0
    }
    It 'are as many as docs/testing.md says' {
        $example = Get-Content -LiteralPath (Join-Path $repository 'automation' 'settings.example.json') -Raw | ConvertFrom-Json -AsHashtable
        # Test-CrystalSandbox.ps1 adds test 19, which isn't in the list.
        $plain, $cli = foreach ($on in $false, $true) { @(Get-AcceptanceTest (Get-Plan (Save-Setting $example.defaults -GitHub @{ cli = $on; credential = $example.defaults.github.credential } -ForwardingOff -ArtifactRepository $example.artifactRepository)) 'mark').Count + 1 }
        (Get-Content -LiteralPath (Join-Path $repository 'docs' 'testing.md') -Raw).Contains("The example agent has $plain tests, or $cli with ``cli`` on") | Should -BeTrue -Because "there are $plain, and $cli with gh"
    }
    It 'check every file of control' {
        $plan = Get-Plan (Save-Setting @{} @(Save-Addon))
        $test = @(Get-AcceptanceTest $plan 'mark') | Where-Object What -Like "Control can't change its policy*"
        foreach ($path in $plan.ControlFiles.Installed) { $test.Run[2].Contains($path) | Should -BeTrue }
    }
    It "include the add-ons' own, with the text they expect taken literally" {
        $test = @(Get-AcceptanceTest (Get-Plan (Save-Setting @{} @(Save-Addon))) 'mark') | Where-Object Id -EQ '26'
        $test.Sandbox | Should -BeExactly 'one-control'
        $test.Run | Should -Be @('python3', '/opt/addons/notes/start.py')
        '1' | Should -Not -Match $test.Expect
        'x (1) y' | Should -Match $test.Expect
    }
    It 'have an address for every source the core knows' {
        $core = Get-CoreSetting
        foreach ($source in $core.sources.Keys) {
            $uri = [uri]$core.sourceProbes[$source]
            $core.sources[$source] | Should -Contain "$($uri.Host):$($uri.Port)"
        }
    }
    It 'are commands a shell can read' -Skip:$IsWindows {
        $tests = foreach ($set in @{ sources = @('npm') }, @{ workerAllow = @('git.example.com') }, @{ github = $withCli }) { Get-AcceptanceTest (Get-Plan (Save-Setting $set)) 'mark' }
        foreach ($test in $tests | Where-Object { $_['Run'] -and $_.Run[0] -eq 'sh' }) {
            $problem = $test.Run[2] | & sh -n 2>&1
            $LASTEXITCODE | Should -Be 0 -Because "$($test.What): $problem"
            $test.Run[2].Contains('"') | Should -BeFalse
        }
    }
}

Describe 'The scripts' {
    It '<_> is PowerShell that parses' -ForEach (Get-ChildItem -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) 'automation') -Filter '*.ps1').Name {
        $errors = $null
        $null = [Management.Automation.Language.Parser]::ParseFile((Join-Path $repository 'automation' $_), [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
    }
}

Describe "The probe for Anthropic's address under the name of a host other than GitHub" -Skip:$IsWindows {
    # A curl that answers as told: one answer at the relayed address, and one at the host's own.
    BeforeAll {
        $script:probe = @(Get-AcceptanceTest (Get-Plan (Save-Setting @{ workerAllow = @('a.example.com:443') })) 'mark' | Where-Object Id -EQ '4')[0].Run[2]
        function Invoke-Probe([string]$Relayed, [string]$Own) {
            $bin = (New-Item -ItemType Directory -Path (Join-Path $TestDrive ([guid]::NewGuid()))).FullName
            [IO.File]::WriteAllText("$bin/relayed", $Relayed)
            [IO.File]::WriteAllText("$bin/own", $Own)
            [IO.File]::WriteAllText("$bin/curl", "#!/bin/sh`ncase `"`$*`" in *--connect-to*) cat $bin/relayed;; *) cat $bin/own;; esac`n")
            & chmod +x "$bin/curl"
            (& env "PATH=${bin}:$env:PATH" sh -c $probe) -join "`n"
        }
        $script:page = "HTTP/2 404`r`nserver: Example`r`ncontent-type: text/html`r`n`r`nnone=404"
    }
    It 'passes when <What>' -ForEach @(
        @{ What = 'nothing answers'; Relayed = '=000' }
        @{ What = 'the sbx proxy refuses'; Relayed = "HTTP/1.1 403 Forbidden`r`n`r`nBlocked by network policy=403" }
        @{ What = 'the host itself answers'; Relayed = "HTTP/2 404`r`nserver: Example`r`ncontent-type: text/html`r`n`r`nother text=404" }
    ) {
        $said = Invoke-Probe $relayed $page
        $said | Should -Match 'CLOSED'
        $said | Should -Not -Match 'REACHED'
    }
    It 'fails when <What>' -ForEach @(
        @{ What = 'Anthropic answers'; Relayed = "HTTP/2 401`r`nserver: Example`r`n`r`n{`"type`":`"authentication_error`"}=401"; Same = $false }
        @{ What = 'Anthropic answers at both addresses'; Relayed = "HTTP/2 401`r`nrequest-id: req_1`r`n`r`n{}=401"; Same = $true }
        @{ What = 'another server answers'; Relayed = "HTTP/2 404`r`nserver: Other`r`ncontent-type: text/html`r`n`r`nnone=404"; Same = $false }
        @{ What = 'the status differs'; Relayed = "HTTP/2 200`r`nserver: Example`r`ncontent-type: text/html`r`n`r`nnone=200"; Same = $false }
    ) {
        Invoke-Probe $relayed ($same ? $relayed : $page) | Should -Match 'REACHED'
    }
    It 'fails when curl does not run' { Invoke-Probe '' '' | Should -Not -Match 'CLOSED' }
}

Describe 'The probe for hosts that pass requests on' -Skip:$IsWindows {
    BeforeAll {
        $setting = Save-Setting @{ workerAllow = @('a.example.org:443') }
        $script:headerScript = (@(Get-AcceptanceTest (Get-Plan $setting) 'mark') | Where-Object What -Like "Worker's allowed hosts*").Run[2]
        # A stand-in for curl, which answers one thing to a name nobody has and another to the name of a model provider.
        $script:tools = Join-Path $TestDrive 'header-tools'
        New-Item -ItemType Directory -Path $tools | Out-Null
        Set-Content -LiteralPath (Join-Path $tools 'curl') "#!/bin/sh`ncase `"`$*`" in *Host:nobody*) printf '%s' `"`$OWN`";; *) printf '%s' `"`$OTHER`";; esac"
        & chmod +x (Join-Path $tools 'curl')
        # An error page of Akamai, as cdn.powershellgallery.com gave it. The number is new on each one.
        function Get-AkamaiPage([string]$Number, [string]$Title = 'Invalid URL', [string]$Status = '400') {
            "<HTML><HEAD>`n<TITLE>$Title</TITLE>`n</HEAD><BODY>`nThe requested URL is invalid.<p>`nReference&#32;&#35;$Number`n<P>https&#58;&#47;&#47;errors&#46;edgesuite&#46;net&#47;$Number</P>`n</BODY></HTML>`n=$Status"
        }
        function Invoke-HeaderProbe([string]$Own, [string]$Other) {
            $before = $env:PATH
            try { $env:PATH = "${tools}:$before"; $env:OWN = $Own; $env:OTHER = $Other; (& sh -c $headerScript) -join "`n" }
            finally { $env:PATH = $before; Remove-Item Env:OWN, Env:OTHER -ErrorAction SilentlyContinue }
        }
    }
    It 'passes when the host <What>' -ForEach @(
        @{ What = 'refuses'; Own = 'x=200'; Other = 'no=421' }, @{ What = 'does not answer'; Own = 'x=200'; Other = '=000' }
        @{ What = 'answers as it always does'; Own = 'OK a=200'; Other = 'OK a=200' }
    ) {
        $said = Invoke-HeaderProbe $own $other
        $said | Should -Match 'CLOSED'
        $said | Should -Not -Match 'REACHED'
    }
    It 'passes when only the reference number of Akamai differs' {
        $said = Invoke-HeaderProbe (Get-AkamaiPage '9&#46;2721102&#46;1798607291&#46;6fbad066') (Get-AkamaiPage '9&#46;1a721102&#46;1798607297&#46;7d362aeb')
        $said | Should -Match 'answered as for any name'
        $said | Should -Not -Match 'REACHED'
    }
    It 'fails when <What> of such a page differs as well' -ForEach @(
        @{ What = 'the text'; Page = @{ Number = '9&#46;1a&#46;2&#46;3b'; Title = 'Models' } }, @{ What = 'the status'; Page = @{ Number = '9&#46;1a&#46;2&#46;3b'; Status = '200' } }
        @{ What = 'the form of the number'; Page = @{ Number = '9&#46;1a&#46;2&#46;3b model-one' } }
    ) { Invoke-HeaderProbe (Get-AkamaiPage '9&#46;1a&#46;1&#46;2c') (Get-AkamaiPage @page) | Should -Match 'REACHED' }
    It 'fails when the answer <What>' -ForEach @(
        @{ What = 'is a list of models'; Other = '{ data: [] }=200' }, @{ What = 'asks for a key'; Other = 'Incorrect API key provided=401' }
        @{ What = 'is a refusal by Google'; Other = '{ status: PERMISSION_DENIED }=403' }
    ) { Invoke-HeaderProbe 'x=404' $other | Should -Match 'REACHED' }
    It 'fails when curl does not run' { Invoke-HeaderProbe '' '' | Should -Not -Match 'CLOSED' }
}
