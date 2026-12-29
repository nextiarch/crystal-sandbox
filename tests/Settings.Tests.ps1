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
    . (Join-Path $repository 'automation' 'Settings.ps1')
    $script:core = Get-CoreSetting
    $script:file = Join-Path $TestDrive 'settings.json'
    $script:base = Join-Path $TestDrive 'host'

    function Get-TestSetting {
        @{
            schemaVersion = 1
            host          = @{ root = (Join-Path $base 'agents'); scripts = (Join-Path $base 'scripts'); logs = (Join-Path $base 'logs') }
            defaults      = @{}
            agents        = @(@{ name = 'one' })
        }
    }
    function Read-Setting($Setting) {
        if ($Setting -isnot [string]) { $Setting = ConvertTo-Json $Setting -Depth 10 }
        Set-Content -LiteralPath $file -Value $Setting
        Get-CrystalSandboxSetting -Path $file -Repository $repository
    }
    # The refusal, or a failure when the settings are accepted.
    function Get-Refusal($Setting) {
        try { $null = Read-Setting $Setting } catch { return "$_" }
        throw 'the settings were accepted'
    }
}

Describe 'Accepted settings' {
    BeforeEach { $script:setting = Get-TestSetting }

    It 'gives an agent nothing beyond the core when nothing is set' {
        $read = Read-Setting $setting
        $agent = $read.Agents[0]
        @($agent.Worker.Allow).Count | Should -Be 0
        $agent.GitHub | Should -BeNullOrEmpty
        $agent.Worker.Deny | Should -Be $core.workerDenyCommon
        $agent.Control.Allow | Should -Be (Get-Harness).ControlAllow
        $agent.MustBeBlocked | Should -Be $core.mustBeBlocked
        @($agent.Control.McpServers).Count | Should -Be 0
        @($agent.AllowTools).Count | Should -Be 0
        @($agent.RemoteMcpServers).Count | Should -Be 0
        @($agent.Packages).Count | Should -Be 0
        @($agent.Addons).Count | Should -Be 0
        $read.SshAgentForwardingOff | Should -BeFalse
    }
    It 'opens for a worker what github asks for, and nothing else' {
        $setting.defaults = @{ github = @{ cli = $false; credential = 'none' } }
        $setting.agents = @(@{ name = 'one'; github = @{ cli = $true; credential = 'host-gh' } }, @{ name = 'two' }, @{ name = 'three'; github = $false })
        $one, $two, $three = (Read-Setting $setting).Agents
        $one.GitHub.Cli | Should -BeTrue
        $one.GitHub.Credential | Should -BeExactly 'host-gh'
        $one.Worker.Allow | Should -Be @('github.com:443', 'api.github.com:443', 'results-receiver.actions.githubusercontent.com:443')
        $two.GitHub.Cli | Should -BeFalse
        $two.GitHub.Credential | Should -BeExactly 'none'
        $two.Worker.Allow | Should -Be @('github.com:443')
        $three.GitHub | Should -BeNullOrEmpty
        @($three.Worker.Allow).Count | Should -Be 0
        foreach ($agent in $one, $two, $three) {
            $agent.Worker.Deny | Should -Be $core.workerDenyCommon
            $agent.Worker.MustBeBlocked | Should -Be $core.mustBeBlocked
            $agent.Control.Allow | Should -Be (Get-Harness).ControlAllow
        }
    }
    It 'leaves a user who sets up GitHub alone free to do so' {
        $setting.defaults = @{ workerAllow = @('github.com:443', 'api.github.com:443', 'gitlab.example.com:443'); packages = @('gh') }
        $agent = (Read-Setting $setting).Agents[0]
        $agent.GitHub | Should -BeNullOrEmpty
        $agent.Worker.Allow | Should -Be @('github.com:443', 'api.github.com:443', 'gitlab.example.com:443')
        $agent.Packages | Should -Be @('gh')
    }
    It 'turns SSH agent forwarding off only when asked' {
        $setting.host.sshAgentForwarding = 'off'
        (Read-Setting $setting).SshAgentForwardingOff | Should -BeTrue
    }
    It 'refuses github where the settings deny a host it needs: <_>' -ForEach 'api.github.com', '**.github.com', '**.githubusercontent.com' {
        $setting.agents = @(@{ name = 'one'; github = @{ cli = $true; credential = 'none' }; workerDeny = @($_) })
        Get-Refusal $setting | Should -BeLike "*agents?0?.github needs*$_*Nothing was changed."
        $setting.agents = @(@{ name = 'one'; workerDeny = @('github.com') })
        $setting.defaults = @{ github = @{ cli = $false; credential = 'none' } }
        Get-Refusal $setting | Should -BeLike '*defaults.github needs github.com:443*'
    }
    It 'refuses github with <what>' -ForEach @(
        @{ What = 'true'; Value = $true; Message = '*defaults.github*cli and credential, or false*' }
        @{ What = 'no credential'; Value = @{ cli = $true }; Message = '*defaults.github must have credential*' }
        @{ What = 'another credential'; Value = @{ cli = $true; credential = 'token' }; Message = '*defaults.github.credential*host-gh, own or none*' }
        @{ What = 'text for cli'; Value = @{ cli = 'yes'; credential = 'none' }; Message = '*defaults.github.cli*true or false*' }
        @{ What = 'an unknown key'; Value = @{ cli = $true; credential = 'none'; host = 'x' }; Message = "*defaults.github.host isn't a setting*" }
    ) {
        $setting.defaults = @{ github = $value }
        Get-Refusal $setting | Should -BeLike $message
    }
    It 'derives sandbox names and folders from the name of the agent' {
        $agent = (Read-Setting $setting).Agents[0]
        $agent.Control.Name | Should -BeExactly 'one-control'
        $agent.Worker.Name | Should -BeExactly 'one-worker'
        $folder = Join-Path ([IO.Path]::GetFullPath($setting.host.root)) 'one'
        $agent.Folder | Should -BeExactly $folder
        $agent.Project | Should -BeExactly (Join-Path $folder 'project')
        $agent.Requests | Should -BeExactly (Join-Path $folder 'requests')
        $agent.Results | Should -BeExactly (Join-Path $folder 'results')
        $agent.Record | Should -BeExactly (Join-Path $folder 'record')
        $agent.ControlStart | Should -BeExactly (Join-Path $folder 'control')
        $agent.WorkerStart | Should -BeExactly (Join-Path $folder 'worker')
    }
    It 'uses the defaults, and lets an agent replace each one' {
        $setting.defaults = @{
            sources = @('npm'); packages = @('nodejs-24', 'g++'); mcpServers = @('shared'); remoteMcpServers = @('https://mcp.example.com/mcp'); allowTools = @('mcp__mcp-gateway__shared-read')
            workerAllow = @('git.example.com:443'); workerDeny = @('**.bad.example')
        }
        $setting.agents = @(@{ name = 'one' }, @{ name = 'two'; sources = @('pypi'); packages = @(); mcpServers = @('own'); remoteMcpServers = @(); allowTools = @(); workerAllow = @(); workerDeny = @() })
        $one, $two = (Read-Setting $setting).Agents
        $one.Worker.Allow | Should -Be @('registry.npmjs.org:443', 'git.example.com:443')
        $one.Worker.Deny | Should -Be (@($core.workerDenyCommon) + '**.bad.example')
        $one.Packages | Should -Be @('nodejs-24', 'g++')
        $one.Control.McpServers | Should -Be @('shared')
        $one.RemoteMcpServers | Should -Be @('https://mcp.example.com/mcp')
        $one.AllowTools | Should -Be @('mcp__mcp-gateway__shared-read')
        $two.Sources | Should -Be @('pypi')
        $two.Worker.Allow | Should -Be @('pypi.org:443', 'files.pythonhosted.org:443')
        $two.Worker.Deny | Should -Be $core.workerDenyCommon
        @($two.Packages).Count | Should -Be 0
        $two.Control.McpServers | Should -Be @('own')
        @($two.RemoteMcpServers).Count | Should -Be 0
        @($two.AllowTools).Count | Should -Be 0
    }
    It 'gives an agent every add-on, or only those it names' {
        $setting.addons = @('addons/first', (Join-Path $base 'second'))
        $setting.agents = @(@{ name = 'all' }, @{ name = 'some'; addons = @('addons/first') }, @{ name = 'none'; addons = @() })
        $all, $some, $none = (Read-Setting $setting).Agents
        $first = Join-Path $repository 'addons' 'first'
        $all.Addons | Should -Be @($first, [IO.Path]::GetFullPath((Join-Path $base 'second')))
        $some.Addons | Should -Be @($first)
        @($none.Addons).Count | Should -Be 0
    }
    It "uses the core's image for every job that has no other" {
        $images = (Read-Setting $setting).Agents[0].Images
        $images.Keys | Sort-Object | Should -Be @('control', 'harness', 'probe', 'worker')
        $images.harness | Should -BeExactly (Get-Harness).Image
        foreach ($job in $core.images.Keys) { $images[$job] | Should -BeExactly $core.images[$job] }
    }
    It "replaces the core's image for every agent when its name is used" {
        $reference = 'registry.example.com:5000/team/claude:2.1@sha256:' + 'a' * 64
        $setting.images = @{ claude = $reference }
        $setting.agents = @(@{ name = 'one' }, @{ name = 'two' })
        foreach ($agent in (Read-Setting $setting).Agents) {
            $agent.Images.harness | Should -BeExactly $reference
            $agent.Images.worker | Should -BeExactly $core.images.worker
        }
    }
    It 'takes any number of images, and lets each agent choose for each job' {
        $setting.images = @{}
        foreach ($i in 1..50) { $setting.images["image-$i"] = "registry.example.com/image:$i" }
        $setting.defaults.images = @{ worker = 'image-1'; probe = 'image-2' }
        $setting.agents = @(@{ name = 'one' }, @{ name = 'two'; images = @{ worker = 'image-50' } }, @{ name = 'three'; images = @{ worker = 'worker' } })
        $read = Read-Setting $setting
        $read.Agents[0].Images.worker | Should -BeExactly 'registry.example.com/image:1'
        $read.Agents[1].Images.worker | Should -BeExactly 'registry.example.com/image:50'
        $read.Agents[1].Images.probe | Should -BeExactly 'registry.example.com/image:2'
        $read.Agents[2].Images.worker | Should -BeExactly $core.images.worker
    }
    It 'lists the images no agent uses, so that a misspelt name shows' {
        $setting.images = @{ clade = 'registry.example.com/claude:1'; java = 'registry.example.com/java:1' }
        $setting.agents[0].images = @{ worker = 'java' }
        (Read-Setting $setting).UnusedImages | Should -Be @('clade')
    }
    It 'expands variables in folders' {
        $env:CW_TEST_ROOT = $base
        try {
            $setting.host.root = '%CW_TEST_ROOT%/agents'
            (Read-Setting $setting).Host.Root | Should -BeExactly ([IO.Path]::GetFullPath((Join-Path $base 'agents')))
        }
        finally { Remove-Item Env:CW_TEST_ROOT }
    }
    It 'accepts the example in the design document' {
        $design = Get-Content -LiteralPath (Join-Path $repository 'docs' 'configuration.md') -Raw
        $example = [regex]::Match($design, '(?s)```json\r?\n(\{\s*"schemaVersion": 1,\s*"host".*?)```').Groups[1].Value
        $example | Should -Not -BeNullOrEmpty
        (Read-Setting $example).Agents[0].Name | Should -BeExactly 'example'
    }
    It 'accepts the settings a new user starts from, which bring no add-on, package or server but the one for packages' {
        $example = Get-Content -LiteralPath (Join-Path $repository 'automation' 'settings.example.json') -Raw
        $read = Read-Setting $example
        $read.Host.Root | Should -BeExactly (Join-Path ([Environment]::GetFolderPath('UserProfile')) 'Sandboxes')
        $read.Agents | Should -HaveCount 1
        $agent = $read.Agents[0]
        @($agent.Addons).Count + @($agent.Packages).Count + @($agent.Sources).Count | Should -Be 0
        $agent.Control.McpServers | Should -Be @('packages-example')
        @($agent.ArtifactRepository.Allow.Values | ForEach-Object { $_ }).Count | Should -Be 0
        $agent.GitHub.Cli | Should -BeFalse
        $agent.GitHub.Credential | Should -BeExactly 'none'
        $read.SshAgentForwardingOff | Should -BeTrue
    }
    It 'shows the same settings in <_> as in the example file' -ForEach 'docs/configuration.md' {
        $shown = [regex]::Match((Get-Content -LiteralPath (Join-Path $repository $_) -Raw), '(?s)```json\r?\n(\{\s*"schemaVersion": 1,\s*"host".*?)```').Groups[1].Value
        $file = Get-Content -LiteralPath (Join-Path $repository 'automation' 'settings.example.json') -Raw
        ($shown | ConvertFrom-Json | ConvertTo-Json -Depth 10) | Should -BeExactly ($file | ConvertFrom-Json | ConvertTo-Json -Depth 10)
    }
}

Describe 'Choosing an agent' {
    BeforeAll {
        $setting = Get-TestSetting
        $script:single = Read-Setting $setting
        $setting.agents = @(@{ name = 'one' }, @{ name = 'two' })
        $script:several = Read-Setting $setting
    }
    It 'takes the only agent' { (Select-CrystalSandboxAgent $single).Name | Should -BeExactly 'one' }
    It 'takes the agent that is named' { (Select-CrystalSandboxAgent $several 'two').Name | Should -BeExactly 'two' }
    It 'asks which when there are several' { { Select-CrystalSandboxAgent $several } | Should -Throw '*-Agent: one, two*' }
    It 'refuses a name that is not there' { { Select-CrystalSandboxAgent $several 'three' } | Should -Throw "*no agent named 'three'*one, two*" }
}

Describe 'The file that checks the settings' {
    It 'stops setup when it holds <What>' -ForEach @(
        @{ What = 'settings, which accept everything'; Text = '{"schemaVersion":1,"agents":[]}' }
        @{ What = 'a schema that lets unknown keys through'; Text = '{"type":"object","properties":{}}' }
        @{ What = 'no JSON'; Text = 'x' }
    ) {
        Mock Get-Content { "$LiteralPath" -like '*settings.schema.json' ? $Text : [IO.File]::ReadAllText("$LiteralPath") }
        Get-Refusal (Get-TestSetting) | Should -BeLike "*settings.schema.json*isn't the schema that comes with crystal-sandbox*Nothing was changed."
    }
}

Describe 'Refused settings' {
    BeforeEach { $script:setting = Get-TestSetting }

    It 'names the file, the key and the problem, and says nothing was changed' {
        $setting.agents[0].name = 'Bad Name'
        Get-Refusal $setting | Should -BeExactly "${file}: agents[0].name isn't accepted. Lower-case letters, digits and hyphens, starting with a letter or digit, at most 40. Nothing was changed."
    }
    It 'reports every problem at once' {
        $setting.agents[0].name = 'Bad Name'
        $setting.defaults.packages = @('git', '--bad')
        $refusal = Get-Refusal $setting
        $refusal | Should -BeLike '*agents`[0`].name*'
        $refusal | Should -BeLike '*defaults.packages`[1`]*'
    }
    It 'reports every problem in the values at once, each once' {
        $setting.host.logs = 'logs'
        $setting.addons = @('addons/a', 'addons/x/../a')
        $setting.defaults = @{ sources = @('cargo'); workerAllow = @('api.anthropic.com', 'runtime.sagemaker.us-east-1.amazonaws.com'); images = @{ worker = 'none' } }
        $setting.agents = @(@{ name = 'one'; harness = 'other'; addons = @('addons/b') }, @{ name = 'one' })
        $refusal = Get-Refusal $setting
        foreach ($part in 'host.logs must be a full path.', 'addons[1] is already', "defaults.sources[0] isn't", 'defaults.workerAllow[0] can', 'defaults.workerAllow[1] can',
            "defaults.images.worker names", "agents[0].harness isn't", 'agents[0].addons[0] must', "agents[1].name 'one' is already") {
            [regex]::Matches($refusal, [regex]::Escape($part)).Count | Should -Be 1 -Because "$part is in: $refusal"
        }
        $refusal | Should -BeLike "${file}: *Nothing was changed."
        [regex]::Matches($refusal, 'Nothing was changed').Count | Should -Be 1
    }
    It 'reports the other problems when no folder can be used' {
        $setting.host = @{ root = 'a'; scripts = 'b'; logs = '%CW_TEST_NOT_SET%' }
        $setting.addons = @('addons/a')
        $setting.agents[0].hostEnvironment = @{ folder = 'c'; loader = 'd.py' }
        Set-Content -LiteralPath $file -Value (ConvertTo-Json $setting -Depth 10)
        $refusal = try { Get-CrystalSandboxSetting -Path $file } catch { "$_" }
        foreach ($key in 'host.root must', 'host.scripts must', 'host.logs: ', 'hostEnvironment.folder must', 'hostEnvironment.loader must') { $refusal.Contains($key) | Should -BeTrue -Because "$key is in: $refusal" }
    }
    It 'refuses a missing file' {
        { Get-CrystalSandboxSetting -Path (Join-Path $TestDrive 'none.json') -Repository $repository } | Should -Throw "*none.json*doesn't exist*Nothing was changed."
    }
    It 'refuses text that is <what>' -ForEach @(
        @{ What = 'empty'; Text = '' }
        @{ What = 'cut off'; Text = '{ "schemaVersion": 1, "host": ' }
        @{ What = 'a list'; Text = '[]' }
        @{ What = 'null'; Text = 'null' }
    ) {
        Get-Refusal $text | Should -BeLike '*JSON*Nothing was changed.'
    }
    It 'does not repeat the text of a file it cannot read' {
        Get-Refusal '{ "schemaVersion": 1, "x": private-text }' | Should -Not -BeLike '*private-text*'
    }
    It 'refuses a key that appears twice' {
        $text = (ConvertTo-Json $setting -Depth 10) -replace '"defaults"', '"addons": [], "addons": [], "defaults"'
        Get-Refusal $text | Should -BeLike '*key*twice*'
    }
    It 'refuses schemaVersion <_>' -ForEach 'missing', 0, 2, '1', $true {
        if ($_ -eq 'missing') { $setting.Remove('schemaVersion') } else { $setting.schemaVersion = $_ }
        Get-Refusal $setting | Should -BeLike '*schemaVersion must be 1*docs/configuration.md*'
    }
    It 'refuses <what>' -ForEach @(
        @{ What = 'an unknown key'; Change = { $setting.mounts = 'x' }; Message = "*mounts isn't a setting*" }
        @{ What = 'an unknown key in an agent'; Change = { $setting.agents[0].mounts = 'x' }; Message = "*agents?0?.mounts isn't a setting*" }
        @{ What = 'a key in the wrong case'; Change = { $setting.Addons = @(); $setting.Remove('defaults'); $setting.Defaults = @{} }; Message = "*isn't a setting*" }
        @{ What = 'a host object without logs'; Change = { $setting.host.Remove('logs') }; Message = '*host must have logs*' }
        @{ What = 'no host object'; Change = { $setting.Remove('host') }; Message = '*must have host*' }
        @{ What = 'no agents'; Change = { $setting.agents = @() }; Message = '*agents*at least one*' }
        @{ What = 'an agent without a name'; Change = { $setting.agents = @(@{ packages = @() }) }; Message = '*agents?0? must have name*' }
        @{ What = 'the same agent twice'; Change = { $setting.agents = @(@{ name = 'one' }, @{ name = 'one'; packages = @('git') }) }; Message = '*agents?1?.name*already*' }
        @{ What = 'text where a list belongs'; Change = { $setting.defaults.packages = 'git' }; Message = "*defaults.packages isn't accepted*" }
        @{ What = 'a value listed twice'; Change = { $setting.defaults.packages = @('git', 'git') }; Message = '*defaults.packages*each once*' }
        @{ What = 'an unknown harness'; Change = { $setting.agents[0].harness = 'other' }; Message = "*agents?0?.harness isn't a known harness*claude*" }
        @{ What = 'an unknown harness in defaults'; Change = { $setting.defaults.harness = 'other' }; Message = "*defaults.harness isn't a known harness*" }
        @{ What = 'an image that is not listed'; Change = { $setting.defaults.images = @{ worker = 'none' } }; Message = '*defaults.images.worker*none*claude, control, opencode, probe, worker*' }
        @{ What = 'an image that is not listed in an agent'; Change = { $setting.agents[0].images = @{ worker = 'none' } }; Message = '*agents?0?.images.worker*none*' }
        @{ What = 'an image for an unknown job'; Change = { $setting.agents[0].images = @{ helper = 'worker' } }; Message = "*agents?0?.images.helper isn't a setting*" }
        @{ What = 'an image reference where a name belongs'; Change = { $setting.agents[0].images = @{ worker = 'debian:latest' } }; Message = "*agents?0?.images.worker isn't accepted*" }
        @{ What = 'an image name with a space'; Change = { $setting.images = @{ 'a b' = 'debian:latest' } }; Message = "*images.a b isn't accepted*name*" }
        @{ What = 'another value for SSH agent forwarding'; Change = { $setting.host.sshAgentForwarding = 'on' }; Message = '*host.sshAgentForwarding*Only off*' }
        @{ What = 'an unknown source'; Change = { $setting.defaults.sources = @('npm', 'cargo') }; Message = '*defaults.sources?1?*debian, docker-hub, npm, pypi*' }
        @{ What = 'an unknown source in an agent'; Change = { $setting.agents[0].sources = @('cargo') }; Message = '*agents?0?.sources?0?*debian, docker-hub, npm, pypi*' }
        @{ What = 'a relative folder'; Change = { $setting.host.root = 'agents' }; Message = '*host.root*full path*' }
        @{ What = 'a variable that is not set'; Change = { $setting.host.logs = '%CW_TEST_NOT_SET%/logs' }; Message = '*host.logs*%CW_TEST_NOT_SET%*not set*' }
        @{ What = 'an agent add-on that is not in addons'; Change = { $setting.agents[0].addons = @('addons/other') }; Message = '*agents?0?.addons?0?*addons*' }
        @{ What = 'one add-on written two ways'; Change = { $setting.addons = @('addons/a', 'addons/x/../a') }; Message = '*addons?1?*already*' }
    ) {
        . $change
        $refusal = Get-Refusal $setting
        $refusal | Should -BeLike $message
        $refusal | Should -BeLike '*Nothing was changed.'
    }
    It 'refuses an agent folder that overlaps <what>' -ForEach @(
        @{ What = 'the scripts'; Change = { $setting.host.scripts = Join-Path $setting.host.root 'one' 'x' } }
        @{ What = 'the logs'; Change = { $setting.host.logs = $setting.host.root } }
        @{ What = 'an add-on inside it'; Change = { $setting.addons = @(Join-Path $setting.host.root 'one' 'project' 'addon') } }
        @{ What = 'an add-on around it'; Change = { $setting.addons = @($setting.host.root) } }
        @{ What = "another agent's add-on"; Change = {
                $setting.addons = @(Join-Path $setting.host.root 'one' 'addon')
                $setting.agents = @(@{ name = 'one'; addons = @() }, @{ name = 'two' })
            }
        }
        @{ What = 'the repository'; Change = { $setting.host.root = Split-Path -Parent $repository; $setting.agents[0].name = Split-Path -Leaf $repository } }
    ) {
        . $change
        Get-Refusal $setting | Should -BeLike '*agents`[0`]*overlaps*'
    }
    It "refuses a settings file in another agent's folder" {
        $folder = Join-Path $setting.host.root 'two' 'project'
        New-Item -ItemType Directory -Force -Path $folder | Out-Null
        $inside = Join-Path $folder 'settings.json'
        $setting.agents = @(@{ name = 'one' }, @{ name = 'two' })
        ConvertTo-Json $setting -Depth 10 | Set-Content -LiteralPath $inside
        { Get-CrystalSandboxSetting -Path $inside -Repository $repository } | Should -Throw '*agents`[1`]*overlaps*settings.json*Nothing was changed.'
    }
    It 'refuses the agent name <_>' -ForEach '', 'One', '-one', 'one_two', '../one', 'one two', "one`n", ('a' * 41) {
        $setting.agents[0].name = $_
        Get-Refusal $setting | Should -BeLike "*agents?0?.name isn't accepted*"
    }
    It 'refuses the source name <_>' -ForEach '', "npm`n", 'NPM' {
        $setting.defaults.sources = @($_)
        Get-Refusal $setting | Should -BeLike "*defaults.sources?0? isn't accepted*"
    }
    It 'says that <what> may be the cause' -ForEach @(
        @{ What = 'a comment'; Old = '^\{'; New = '{ /* note */' }
        @{ What = 'an extra comma'; Old = '\}\s*$'; New = ',}' }
    ) {
        $text = (ConvertTo-Json $setting -Depth 10) -replace $old, $new
        Get-Refusal $text | Should -BeLike "*$what*"
    }
    It 'names an unknown key written <_>' -ForEach "a/b'c", 'a~b', 'a b' {
        $setting[$_] = 1
        (Get-Refusal $setting).Contains("$_ isn't a setting.") | Should -BeTrue
    }
    It 'says so when a key has no name' {
        $setting[''] = 1
        Get-Refusal $setting | Should -BeLike "*A key without a name isn't a setting.*"
    }
    It 'refuses the package <_>' -ForEach '-y', '--allow-unauthenticated', 'git=1.0', 'git/trixie', './x.deb', 'git vim', 'git;id', '$(id)', 'git-', 'Git', 'g', '', "git`n", "git`nRUN id", 'git*' {
        $setting.defaults.packages = @($_)
        Get-Refusal $setting | Should -BeLike "*defaults.packages*Nothing was changed."
    }
    It 'refuses to allow <_>' -ForEach '**.example.com', '*.example.com', 'https://example.org', 'example.org/path', '10.0.0.1', '160.79.104.10:443', '0x7f.0x1', '::1', 'localhost', 'Example.org', 'example.org:0', 'example.org:65536', 'example.org,evil.test', "example.org`n", '-x.example.org', 'user@example.org', 'example.org.', '' {
        $setting.defaults.workerAllow = @($_)
        Get-Refusal $setting | Should -BeLike "*defaults.workerAllow*Nothing was changed."
    }
    It 'refuses to deny <_>' -ForEach '**', '**.', '*.example.com', 'https://example.org', "example.org`n" {
        $setting.defaults.workerDeny = @($_)
        Get-Refusal $setting | Should -BeLike "*defaults.workerDeny*Nothing was changed."
    }
    It 'refuses to allow <_>, which the core blocks' -ForEach 'api.anthropic.com', 'api.anthropic.com:443', 'claude.ai:443', 'x.workers.dev', 'models.github.ai', 'storage.googleapis.com' {
        $setting.agents[0].workerAllow = @($_)
        Get-Refusal $setting | Should -BeLike '*agents`[0`].workerAllow`[0`]*blocked*'
    }
    It 'refuses to allow a host that the settings deny' {
        $setting.defaults = @{ workerAllow = @('a.example.org:443'); workerDeny = @('**.example.org') }
        Get-Refusal $setting | Should -BeLike '*defaults.workerAllow`[0`]*blocked*'
    }
    It 'allows a host whose name only resembles a blocked one' {
        $setting.defaults.workerAllow = @('notclaude.ai:443', 'claude.ai.example.org:443')
        (Read-Setting $setting).Agents[0].Worker.Allow | Should -Contain 'notclaude.ai:443'
    }
    It 'refuses the image <_>' -ForEach '-x', 'a b', 'image:', 'image@sha256:abc', "image`nRUN id", 'Image', 'https://x/y', '' {
        $setting.images = @{ worker = $_ }
        Get-Refusal $setting | Should -BeLike "*images.worker*Nothing was changed."
    }
    It 'refuses the MCP server <_>' -ForEach '--x', 'a b', 'a,b', '', "a`n" {
        $setting.defaults.mcpServers = @($_)
        Get-Refusal $setting | Should -BeLike "*defaults.mcpServers*Nothing was changed."
    }
    It 'accepts the remote MCP server <_>' -ForEach 'https://mcp.example.com', 'https://mcp.example.com/', 'https://mcp.example.com:8443/v1/mcp' {
        $setting.defaults.remoteMcpServers = @($_)
        (Read-Setting $setting).Agents[0].RemoteMcpServers | Should -Be @($_)
    }
    It 'refuses the remote MCP server <_>' -ForEach 'https://*', 'https://*.example.com', 'https://mcp.example.com/*', 'http://mcp.example.com', 'mcp.example.com', 'https://192.0.2.1/mcp', 'https://localhost/mcp', 'https://user@mcp.example.com', 'https://mcp.example.com/mcp?key=x', 'https://mcp.example.com/a b', "https://mcp.example.com`n", '' {
        $setting.defaults.remoteMcpServers = @($_)
        Get-Refusal $setting | Should -BeLike "*defaults.remoteMcpServers*Nothing was changed."
        $setting.defaults = @{}
        $setting.agents[0].remoteMcpServers = @($_)
        Get-Refusal $setting | Should -BeLike "*agents?0?.remoteMcpServers*Nothing was changed."
    }
    It 'refuses remote MCP servers for a harness whose policy cannot limit them' {
        $setting.agents[0].harness = 'opencode'
        $setting.agents[0].remoteMcpServers = @('https://mcp.example.com/mcp')
        Get-Refusal $setting | Should -BeLike "*agents?0?.remoteMcpServers*opencode*Nothing was changed."
    }
    It 'refuses to let the tool <_> run without asking' -ForEach 'Bash', 'Read', '*', 'mcp__mcp-gateway', 'mcp__mcp-gateway__', 'mcp__mcp-gateway__*', 'mcp__*', 'mcp__a__b*', 'mcp__a__b(x)', 'mcp__a__b c', "mcp__a__b`n", '' {
        $setting.defaults.allowTools = @($_)
        Get-Refusal $setting | Should -BeLike "*defaults.allowTools*Nothing was changed."
        $setting.defaults = @{}
        $setting.agents[0].allowTools = @($_)
        Get-Refusal $setting | Should -BeLike "*agents?0?.allowTools*Nothing was changed."
    }
}

Describe 'A value that looks like a credential' {
    # Joined here, so that no file in the repository contains one.
    It 'is refused without being printed: <what>' -ForEach @(
        @{ What = 'GitHub token'; Value = 'ghp' + '_' + 'a1' * 18 }
        @{ What = 'GitHub fine-grained token'; Value = 'github' + '_pat_' + 'a1' * 20 }
        @{ What = 'Anthropic key'; Value = 'sk' + '-ant-' + 'a1' * 20 }
        @{ What = 'AWS key ID'; Value = 'AK' + 'IA' + 'A1' * 8 }
        @{ What = 'Slack token'; Value = 'xo' + 'xb-' + '12' * 12 }
        @{ What = 'JSON web token'; Value = 'ey' + 'J' + 'a1' * 10 + '.' + 'eyJ' + 'a1' * 10 + '.' + 'b2' * 10 }
        @{ What = 'private key'; Value = '-----BEGIN ' + 'PRIVATE KEY-----' }
        @{ What = 'password in a URL'; Value = 'https://someone:' + 'hunter2hunter2' + '@example.org' }
    ) {
        $setting = Get-TestSetting
        $setting.defaults.mcpServers = @($value)
        $refusal = Get-Refusal $setting
        $refusal | Should -BeLike '*defaults.mcpServers`[0`]*credential*'
        $refusal.Contains($value) | Should -BeFalse
    }
    It 'is found inside a folder path, before anything else is reported' {
        $setting = Get-TestSetting
        $value = 'ghp' + '_' + 'a1' * 18
        $setting.host.root = "/x/$value"
        $refusal = Get-Refusal $setting
        $refusal | Should -BeLike '*host.root*credential*'
        $refusal.Contains($value) | Should -BeFalse
    }
}

Describe 'core.psd1' {
    It 'denies every worker Anthropic, the MCP gateway, the host and what must be blocked' {
        foreach ($required in 'anthropic.com', '**.anthropic.com', 'claude.ai', 'claude.com', '160.79.104.0/23', '153.61.224.0/22', '2607:6bc0::/48', 'claude.googleapis.com', 'mcp-gateway.docker.internal', 'host.docker.internal') { $core.workerDenyCommon | Should -Contain $required }
        foreach ($name in 'api.anthropic.com', 'api.openai.com', 'api.githubcopilot.com', 'models.github.ai', 'example.com') { $core.mustBeBlocked | Should -Contain $name }
    }
    It 'names its images by tag, without a digest' {
        $core.images.Values | Should -Not -BeLike '*@*'
        $core.images.Values | Should -BeLike '*:*'
    }
    It 'blocks no address of GitHub but those of its models, because access to GitHub is for the user to decide' {
        @(@($core.workerDenyCommon) + @($core.mustBeBlocked) | Where-Object { $_ -like '*github*' } | Sort-Object -Unique) | Should -Be @('**.githubcopilot.com', 'api.githubcopilot.com', 'models.github.ai')
    }
}

Describe 'Hosts of AWS and Azure for a worker' {
    It 'can be <_>, when the settings allow it' -ForEach @(
        'pkgs.dev.azure.com:443', 'dev.azure.com:443', '123456789012.dkr.ecr.us-east-1.amazonaws.com:443'
        'example-123456789012.d.codeartifact.us-east-1.amazonaws.com:443', 'git-codecommit.us-east-1.amazonaws.com:443'
    ) {
        $setting = Get-TestSetting
        $setting.defaults = @{ workerAllow = @($_) }
        (Read-Setting $setting).Agents[0].Worker.Allow | Should -Contain $_
    }
    It 'can not be the model endpoint <_>' -ForEach @(
        'bedrock-runtime.eu-west-1.amazonaws.com:443', 'bedrock-runtime-fips.us-west-2.amazonaws.com', 'bedrock-mantle.us-east-1.api.aws:443'
        'example.gateway.bedrock-agentcore.us-east-1.amazonaws.com:443', 'runtime.sagemaker.us-east-1.amazonaws.com:8443'
        'vpce-1-a.runtime.sagemaker.us-east-1.vpce.amazonaws.com:443', 'vpce-1-a.runtime-fips.sagemaker.us-east-1.vpce.amazonaws.com', 'x.runtime.sagemaker.us-east-1.api.aws'
        'aws-external-anthropic.us-east-1.api.aws:443', 'claude.googleapis.com:443', 'vertexai.googleapis.com', 'chatgpt.com', 'api.studio.nebius.com:443', 'api2.cursor.sh', 'api.factory.ai', 'opencode.ai'
        'hf.co', 'ollama.com:443', 'registry.ollama.ai'
        'example.openai.azure.com:443', 'example.services.ai.azure.com:443', 'example.cognitiveservices.azure.com:443'
    ) {
        $setting = Get-TestSetting
        $setting.defaults = @{ workerAllow = @($_) }
        Get-Refusal $setting | Should -BeLike "*defaults.workerAllow*can't allow $_*"
    }
}
