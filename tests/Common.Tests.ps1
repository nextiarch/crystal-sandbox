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

# Invoke-WithLimit, with this PowerShell as the program it runs, so the tests are the same on Windows and Linux.
BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'automation' 'Common.ps1')
    function Invoke-Script([string]$Script, [int]$Seconds = 60, [hashtable]$More = @{}) {
        Invoke-WithLimit pwsh '-NoProfile', '-NonInteractive', '-Command', $Script -Seconds $Seconds @More
    }
}

Describe 'Invoke-WithLimit' {
    It 'returns the output and the exit code' {
        $run = Invoke-Script '[Console]::Out.Write("one`ntwo`n"); [Console]::Error.Write("three"); exit 3'
        $run.Output | Should -BeExactly "one`ntwo`nthree"
        $run.ExitCode | Should -Be 3
        $run.TimedOut | Should -BeFalse
    }
    It 'passes arguments on unchanged' {
        $text = 'a "quoted" $word; and \ more'
        (Invoke-WithLimit pwsh '-NoProfile', '-NonInteractive', '-Command', "[Console]::Out.Write('$text')" -Seconds 60).Output | Should -BeExactly $text
    }
    It 'gives the text as input, and ends the input' {
        (Invoke-Script '[Console]::Out.Write([Console]::In.ReadToEnd())' -More @{ InputText = "line 1`nline 2" }).Output | Should -BeExactly "line 1`nline 2"
    }
    It 'ends the input when there is none' {
        $run = Invoke-Script '[Console]::Out.Write("[" + [Console]::In.ReadToEnd() + "]")'
        $run.Output | Should -BeExactly '[]'
        $run.TimedOut | Should -BeFalse
    }
    It 'gives a file as input' {
        $file = Join-Path $TestDrive 'input.bin'
        [IO.File]::WriteAllBytes($file, [byte[]]::new(300000))
        $run = Invoke-Script '$m = [IO.MemoryStream]::new(); [Console]::OpenStandardInput().CopyTo($m); [Console]::Out.Write($m.Length)' -More @{ InputPath = $file }
        $run.Output | Should -BeExactly '300000'
    }
    It 'does not fail when the program ends without reading its input' {
        $file = Join-Path $TestDrive 'unread.bin'
        [IO.File]::WriteAllBytes($file, [byte[]]::new(3000000))
        (Invoke-Script 'exit 4' -More @{ InputPath = $file }).ExitCode | Should -Be 4
    }
    It 'stops a program that takes too long, and keeps what it said' {
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $run = Invoke-Script '[Console]::Out.Write("started"); [Console]::Out.Flush(); Start-Sleep 120' -Seconds 10
        $clock.Elapsed.TotalSeconds | Should -BeLessThan 40
        $run.TimedOut | Should -BeTrue
        $run.ExitCode | Should -BeNullOrEmpty
        $run.Output | Should -BeExactly 'started'
    }
    It 'stops a program that never reads a large input' {
        $file = Join-Path $TestDrive 'stuck.bin'
        [IO.File]::WriteAllBytes($file, [byte[]]::new(3000000))
        (Invoke-Script 'Start-Sleep 120' -Seconds 5 -More @{ InputPath = $file }).TimedOut | Should -BeTrue
    }
    It 'says when the program does not exist' {
        { Invoke-WithLimit no-such-program-here 'x' -Seconds 5 } | Should -Throw '*no-such-program-here*'
    }
}

Describe 'Get-NetworkDecision' {
    It 'reads <Text> as <Expected>' -ForEach @(
        @{ Text = 'Allowed by rule x'; Expected = 'Allowed' }, @{ Text = 'Blocked by default'; Expected = 'Blocked' }, @{ Text = 'not allowed'; Expected = 'Blocked' }
    ) {
        Mock Invoke-WithLimit { [pscustomobject]@{ Output = $Text; ExitCode = 0; TimedOut = $false } }
        Get-NetworkDecision 'example.com' -Sandbox 'a-worker' | Should -Be $Expected
        Should -Invoke Invoke-WithLimit -ParameterFilter { ($Arguments -join ' ') -eq '--no-input policy check network --sandbox a-worker example.com' }
    }
    It 'is an error when sbx gives no answer in time' {
        Mock Invoke-WithLimit { [pscustomobject]@{ Output = ''; ExitCode = $null; TimedOut = $true } }
        { Get-NetworkDecision 'example.com' } | Should -Throw "*didn't say within 60 s*"
    }
}

Describe 'Removing network rules' {
    BeforeAll {
        # sbx as it behaved on a host: 'policy rm' with an ID removes the rule. With a host too, it takes that host out of the rule, and
        # when it was the only one, the rule goes and sbx still ends with an error.
        function Get-FakeRule([string]$Id, [string]$Decision, [string[]]$Hosts, [string]$Via = 'added', [string]$Scope = 'sandbox:one-worker') {
            @{ id = $Id; scope = $Scope; decision = $Decision; resources = $Hosts; provenance = @{ created_via = $Via } }
        }
    }
    BeforeEach {
        $script:rules = @(
            Get-FakeRule '1' 'allow' @('old.example.com:443', 'kept.example.com:443')
            Get-FakeRule '2' 'deny' @('old.example.com:443', 'model.example.com')
            Get-FakeRule '3' 'allow' @('old.example.com:443') 'approval'
            Get-FakeRule '4' 'allow' @('old.example.com:443') 'added' 'global'
            # The global default, with the fields that sbx printed for it on a host.
            @{ id = '5'; scope = 'global'; decision = 'deny'; resources = @('**'); policy_name = 'default'; origin = 'default'; reason = 'default' })
        $script:removals = [Collections.Generic.List[string]]::new()
        $script:works = $true
        Mock Out-Host { }
        Mock Invoke-Sbx {
            $words = @($Arguments)
            if ($words[1] -eq 'ls') { return ConvertTo-Json @{ rules = $script:rules } -Depth 5 }
            $script:removals.Add($words -join ' ')
            if (-not $script:works) { return }
            $id = $words[$words.IndexOf('--id') + 1]
            $names = @(if ($words -contains '--resource') { $words[$words.IndexOf('--resource') + 1] -split ',' })
            $rule = $script:rules | Where-Object { $_.id -eq $id }
            $rule.resources = @($rule.resources | Where-Object { $names.Count -gt 0 -and $_ -notin $names })
            if ($rule.resources.Count -gt 0) { return }
            $script:rules = @($script:rules | Where-Object { $_.id -ne $id })
            if ($names.Count -gt 0) { throw 'error: remove network rule: remove-resource: not found' }
        }
    }
    It 'takes only the named host out of the allow rule, and keeps the deny, the approval and the global rule' {
        Close-NetworkHost -Sandbox 'one-worker' -Hosts 'old.example.com:443' | Should -Be @('old.example.com:443')
        $script:removals | Should -Be @('policy rm network --sandbox one-worker --id 1 --resource old.example.com:443 --force')
        $script:rules[0].resources | Should -Be @('kept.example.com:443')
        $script:rules[1].resources | Should -Be @('old.example.com:443', 'model.example.com')
    }
    It 'removes a rule by its ID alone when no host in it stays' {
        $script:rules += Get-FakeRule '6' 'allow' @('alone.example.com:443')
        Close-NetworkHost -Sandbox 'one-worker' -Hosts 'alone.example.com:443' | Should -Be @('alone.example.com:443')
        $script:removals | Should -Be @('policy rm network --sandbox one-worker --id 6 --force')
        $script:rules.id | Should -Be @('1', '2', '3', '4', '5')
    }
    It 'does nothing for <What>' -ForEach @(@{ What = 'no host'; Hosts = @() }, @{ What = 'a host without a rule'; Hosts = @('gone.example.com:443') }, @{ What = 'a host that is only denied'; Hosts = @('model.example.com') }) {
        Close-NetworkHost -Sandbox 'one-worker' -Hosts $Hosts | Should -BeNullOrEmpty
        $script:removals.Count | Should -Be 0
    }
    It 'is an error when the rule is still there' {
        $script:works = $false
        { Close-NetworkHost -Sandbox 'one-worker' -Hosts 'old.example.com:443' } | Should -Throw '*still there: allow old.example.com:443*'
    }
    It 'is an error when a deny went with it' {
        Mock Invoke-Sbx { $script:rules = @(Get-FakeRule '1' 'allow' @('kept.example.com:443')) } -ParameterFilter { $Arguments[1] -eq 'rm' }
        { Close-NetworkHost -Sandbox 'one-worker' -Hosts 'old.example.com:443' } | Should -Throw '*missing: deny old.example.com:443*'
    }
    It 'lists only what was added for this sandbox, beside a global default without provenance' {
        @(Get-SandboxAddedRule 'one-worker').Id | Select-Object -Unique | Should -Be @('1', '2')
    }
    It 'is an error when sbx prints <What>' -ForEach @(@{ What = 'a rule of the sandbox without its provenance'; Text = '{"rules":[{"id":"1","scope":"sandbox:one-worker","decision":"allow","resources":["a.example.com"]}]}' }, @{ What = 'no JSON'; Text = 'No rules' }, @{ What = 'no list'; Text = '{}' }, @{ What = 'a rule without its scope'; Text = '{"rules":[{"id":"1"}]}' }) {
        Mock Invoke-Sbx { $Text }
        { Get-SandboxAddedRule 'one-worker' } | Should -Throw "*Can't read the network rules*"
    }
}

Describe "The worker's GitHub credential" {
    # What it decides. That sbx takes the token is seen only on a real machine.
    BeforeAll {
        function Get-FakePlan($GitHub) { [pscustomobject]@{ GitHub = $GitHub; Worker = [pscustomobject]@{ Name = 'one-worker' } } }
        $script:hostGh = [pscustomobject]@{ Cli = $false; Credential = 'host-gh' }
        function gh { $global:LASTEXITCODE = $script:signedIn ? 0 : 1; 'the-token' }
        function sbx { $script:given.Add("$args <- $(@($input) -join '')"); $global:LASTEXITCODE = $script:sbxFails ? 1 : 0 }
    }
    BeforeEach {
        $script:signedIn = $true
        $script:sbxFails = $false
        $script:stays = $false
        $script:own = @()
        $script:shared = @()
        $script:given = [Collections.Generic.List[string]]::new()
        Mock Out-Host { }
        Mock Invoke-Sbx {
            $line = $Arguments -join ' '
            if ($line -like 'secret ls --global*') { return $script:shared }
            if ($line -like 'secret ls --sandbox one-worker *') { return $script:own }
            $script:given.Add($line)
            if ($line -like 'secret rm *' -and -not $script:stays) { $script:own = @() }
        }
    }
    It 'comes from gh on this machine, and is never shown' {
        $said = Sync-GitHubCredential (Get-FakePlan $hostGh)
        $given | Should -Be @('--no-input secret set github --sandbox one-worker <- the-token')
        $said.Action | Should -BeExactly 'stored'
        $said.Message | Should -BeLike 'Stored a GitHub secret for one-worker*'
        $said.Message | Should -Not -BeLike '*the-token*'
    }
    It 'stays when the worker has one and the settings say <_>' -ForEach 'host-gh', 'own' {
        $script:own = @('github')
        $said = Sync-GitHubCredential (Get-FakePlan ([pscustomobject]@{ Cli = $false; Credential = $_ }))
        $said.Action | Should -BeExactly 'kept'
        $given.Count | Should -Be 0
    }
    It 'is left out, without an error, when gh is not signed in' {
        $script:signedIn = $false
        (Sync-GitHubCredential (Get-FakePlan $hostGh)).Message | Should -BeLike 'No GitHub secret was stored*gh auth login*'
        $given.Count | Should -Be 0
    }
    It 'is left out, without an error, when gh is not installed' {
        Mock Get-Command { } -ParameterFilter { $Name -eq 'gh' }
        (Sync-GitHubCredential (Get-FakePlan $hostGh)).Message | Should -BeLike 'No GitHub secret was stored*'
        $given.Count | Should -Be 0
    }
    It 'is asked for, and never taken from gh, when the user stores it and it is missing' {
        $said = Sync-GitHubCredential (Get-FakePlan ([pscustomobject]@{ Cli = $false; Credential = 'own' }))
        $said.Action | Should -BeExactly 'missing'
        $said.Message | Should -BeLike '*sbx secret set github --sandbox one-worker*'
        $given.Count | Should -Be 0
    }
    Context 'when the settings say <What>' -ForEach @(
        @{ What = 'none'; GitHub = [pscustomobject]@{ Cli = $true; Credential = 'none' } }, @{ What = 'nothing about GitHub'; GitHub = $null }
    ) {
        It 'is removed, from that worker only' {
            $script:own = @('github')
            $said = @(Sync-GitHubCredential (Get-FakePlan $gitHub))
            $given | Should -Be @('secret rm github --sandbox one-worker --force')
            $said.Action | Should -Be @('removed')
            $said[0].Message | Should -BeLike '*github.credential to own*'
        }
        It 'needs nothing when there is none' {
            Sync-GitHubCredential (Get-FakePlan $gitHub) | Should -BeNullOrEmpty
            $given.Count | Should -Be 0
        }
        It 'is an error when it is still there afterwards' {
            $script:own = @('github')
            $script:stays = $true
            { Sync-GitHubCredential (Get-FakePlan $gitHub) } | Should -Throw '*still has a GitHub secret for one-worker*'
        }
        It 'leaves a secret that all sandboxes share, and says so' {
            $script:shared = @('github')
            $said = @(Sync-GitHubCredential (Get-FakePlan $gitHub))
            $said.Action | Should -Be @('shared')
            $given.Count | Should -Be 0
        }
    }
    It 'is an error when the settings say something else' {
        { Sync-GitHubCredential (Get-FakePlan ([pscustomobject]@{ Cli = $false; Credential = 'token' })) } | Should -Throw "*'token'*"
    }
    It 'is an error when sbx refuses it' {
        $script:sbxFails = $true
        { Sync-GitHubCredential (Get-FakePlan $hostGh) } | Should -Throw '*did not store the GitHub secret*'
    }
}
