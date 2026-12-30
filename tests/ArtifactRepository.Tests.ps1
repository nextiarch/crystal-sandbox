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
    . (Join-Path $repository 'automation' 'Common.ps1')
    . (Join-Path $repository 'automation' 'ArtifactRepository.ps1')
    . (Join-Path $repository 'automation' 'AcceptanceTests.ps1')

    function Get-TestPlan($ArtifactRepository, [hashtable]$Default = @{}) {
        $base = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory -Path $base | Out-Null
        $file = Join-Path $base 'settings.json'
        $data = @{
            schemaVersion = 1; defaults = $Default; agents = @(@{ name = 'one' })
            host = @{ root = (Join-Path $base 'agents'); scripts = (Join-Path $base 'copy'); logs = (Join-Path $base 'logs') }
        }
        if ($null -ne $ArtifactRepository) { $data.artifactRepository = $ArtifactRepository }
        $data | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $file
        Get-SetupPlan -ConfigPath $file -Repository $repository
    }
    function Test-Served([string]$Kind, [string[]]$Name, [string]$Path) {
        @(Get-NexusMatcher $Kind $Name | Where-Object { $Path -cmatch $_ }).Count -gt 0
    }
}

Describe 'The rules of Nexus' {
    It '<Kind> with <Names> gives <Served> for <Path>' -ForEach @(
        @{ Kind = 'npm'; Names = @(); Path = '/ollama'; Served = $true }
        @{ Kind = 'npm'; Names = @(); Path = '/@types%2fnode'; Served = $true }
        @{ Kind = 'npm'; Names = @(); Path = '/ollama/-/ollama-0.5.0.tgz'; Served = $false }
        @{ Kind = 'npm'; Names = @('left-pad'); Path = '/left-pad/-/left-pad-1.3.0.tgz'; Served = $true }
        @{ Kind = 'npm'; Names = @('left-pad'); Path = '/left-pad-x/-/left-pad-x-1.0.0.tgz'; Served = $false }
        @{ Kind = 'npm'; Names = @('lodash.merge'); Path = '/lodashxmerge/-/lodashxmerge-1.0.0.tgz'; Served = $false }
        @{ Kind = 'npm'; Names = @('@types/*'); Path = '/@types/node/-/node-24.0.0.tgz'; Served = $true }
        @{ Kind = 'npm'; Names = @('@types/*'); Path = '/@other/node/-/node-24.0.0.tgz'; Served = $false }
        @{ Kind = 'npm'; Names = @('*'); Path = '/@scope/name/-/name-1.0.0.tgz'; Served = $false }
        @{ Kind = 'pypi'; Names = @(); Path = '/simple/vllm/'; Served = $true }
        @{ Kind = 'pypi'; Names = @(); Path = '/packages/vllm/1.0/vllm-1.0-py3-none-any.whl.metadata'; Served = $true }
        @{ Kind = 'pypi'; Names = @('requests'); Path = '/packages/vllm/1.0/vllm-1.0-py3-none-any.whl'; Served = $false }
        @{ Kind = 'pypi'; Names = @('Charset_Normalizer'); Path = '/packages/charset-normalizer/3.0/charset_normalizer-3.0-py3-none-any.whl'; Served = $true }
        @{ Kind = 'powershell'; Names = @(); Path = '/FindPackagesById()'; Served = $true }
        @{ Kind = 'powershell'; Names = @(); Path = "/Packages(Id='posh-git',Version='1.1.0')"; Served = $true }
        @{ Kind = 'powershell'; Names = @('Pester'); Path = '/Pester/6.3.0'; Served = $true }
        @{ Kind = 'powershell'; Names = @('Pester'); Path = '/pester/6.3.0'; Served = $true }
        @{ Kind = 'powershell'; Names = @('Pester'); Path = '/Pester-Extra/1.0.0'; Served = $false }
        @{ Kind = 'powershell'; Names = @('Pester'); Path = '/posh-git/1.1.0'; Served = $false }
        @{ Kind = 'powershell'; Names = @('Pester'); Path = '/posh-git.1.1.0.nupkg'; Served = $false }
        @{ Kind = 'powershell'; Names = @('Pester'); Path = '/FindPackagesById()/posh-git/1.1.0'; Served = $false }
        @{ Kind = 'powershell'; Names = @('Az.*'); Path = '/Az.Accounts/5.0.0'; Served = $true }
        @{ Kind = 'powershell'; Names = @('Az.*'); Path = '/AzXAccounts/5.0.0'; Served = $false }
        @{ Kind = 'docker'; Names = @(); Path = '/v2/library/postgres/manifests/18'; Served = $false }
        @{ Kind = 'docker'; Names = @('postgres'); Path = '/v2/library/postgres/manifests/18'; Served = $true }
        @{ Kind = 'docker'; Names = @('postgres'); Path = '/v2/ai/postgres/manifests/18'; Served = $false }
        @{ Kind = 'docker'; Names = @('grafana/grafana'); Path = '/v2/grafana/grafana/blobs/sha256:ab'; Served = $true }
        @{ Kind = 'docker'; Names = @('grafana/grafana'); Path = '/v2/ai/smollm2/blobs/sha256:ab'; Served = $false }
    ) { Test-Served $Kind $Names $Path | Should -Be $Served }
}

Describe 'The setting artifactRepository' {
    It 'with allow uses the Nexus of setup, and attaches a package server of its own to control' {
        $plan = Get-TestPlan @{ allow = @{ npm = @('express') } } @{ mcpServers = @('notes') }
        $plan.ArtifactRepository.Managed | Should -BeTrue
        $plan.ArtifactRepository.Allow.npm | Should -Be @('express')
        @($plan.ArtifactRepository.Allow.docker).Count | Should -Be 0
        $plan.Control.McpServers | Should -Be @('notes', 'packages-one')
    }
    It 'with addresses uses those, and starts no Nexus' {
        $plan = Get-TestPlan @{ addresses = @{ npm = 'https://packages.example.com/npm' } }
        $plan.ArtifactRepository.Managed | Should -BeFalse
        $text = Get-PackageServerArgument $plan
        $text | Should -BeLike '*-e,REPOSITORY_NPM=https://packages.example.com/npm,*'
        $text | Should -Not -BeLike '*--network*'
    }
    It 'gives the worker no host to reach' {
        (Get-TestPlan @{ addresses = @{ npm = 'https://packages.example.com/npm' } }).Worker.Allow | Should -BeNullOrEmpty
        (Get-TestPlan @{ allow = @{} }).Worker.Allow | Should -BeNullOrEmpty
    }
    It 'is refused with <What>' -ForEach @(
        @{ What = 'neither allow nor addresses'; Set = @{}; Default = @{}; Message = '*needs either allow*' }
        @{ What = 'both'; Set = @{ allow = @{}; addresses = @{ npm = 'https://a.example.com/npm' } }; Default = @{}; Message = '*needs either allow*' }
        @{ What = 'public sources as well'; Set = @{ allow = @{} }; Default = @{ sources = @('npm') }; Message = "*defaults.sources can't be used with artifactRepository*" }
        @{ What = 'an address without https'; Set = @{ addresses = @{ npm = 'http://a.example.com/npm' } }; Default = @{}; Message = '*artifactRepository.addresses.npm*' }
        @{ What = 'a path as a name'; Set = @{ allow = @{ npm = @('../x') } }; Default = @{}; Message = '*artifactRepository.allow.npm*' }
        @{ What = 'a path as the name of a module'; Set = @{ allow = @{ powershell = @('a/b') } }; Default = @{}; Message = '*artifactRepository.allow.powershell*' }
    ) { { Get-TestPlan $Set $Default } | Should -Throw $Message }
    It 'mounts the project read-only in the package server, and gives it no way out' {
        $plan = Get-TestPlan @{ allow = @{} }
        $text = Get-PackageServerArgument $plan
        $text | Should -BeLike "*,$($plan.Project):/project:ro,*"
        $text | Should -BeLike '*,mcp/crystal-sandbox/package-server:latest'
        foreach ($part in '--pull,never', '--network,crystal-sandbox-packages', '--read-only', '--cap-drop,ALL', 'no-new-privileges') { $text | Should -BeLike "*$part*" }
    }
    It 'is refused for a folder with a comma, which sbx would split' {
        $plan = Get-TestPlan @{ allow = @{} }
        $plan.PackageFolder = '/a,b/packages'
        { Get-PackageServerArgument $plan } | Should -Throw '*comma*'
    }
    It 'sets the clients in the worker, and makes an older worker out of date' {
        $without, $with = (Get-TestPlan $null), (Get-TestPlan @{ allow = @{} })
        $text = foreach ($plan in $without, $with) { [Text.Encoding]::UTF8.GetString((Get-WorkerKitFile -Plan $plan -Repository $repository -Image 'x' | Where-Object Build -EQ 'worker.dockerfile').Content) }
        $text[0] | Should -Match '(?m)^ENV CRYSTAL_SANDBOX_PACKAGES=off$'
        $text[1] | Should -Match '(?m)^ENV CRYSTAL_SANDBOX_PACKAGES=on .*PIP_NO_INDEX=1'
        $record = Get-WorkerKitFile -Plan $without -Repository $repository -Image 'x' | Where-Object Build -EQ 'made-from.json'
        Get-WorkerDifference -Plan $with -Repository $repository -Output "$($record.Hash)  $($record.Installed)`nend" | Should -Not -BeNullOrEmpty
    }
    It 'tells the agent how to get packages, and tests the worker' {
        $plan = Get-TestPlan @{ allow = @{} }
        [Text.Encoding]::UTF8.GetString(($plan.ControlFiles | Where-Object Installed -Like '*/CLAUDE.md').Content) | Should -BeLike '*fetch_project*'
        @(Get-AcceptanceTest $plan 'mark').What | Should -Contain "Worker root can't write the packages"
        @(Get-AcceptanceTest $plan 'mark').What | Should -Contain 'PowerShell in the worker looks for modules only in the packages'
    }
}

Describe 'Registering the package server' {
    BeforeEach {
        $script:plan = Get-TestPlan @{ allow = @{} }
        $script:calls = [Collections.Generic.List[string]]::new()
        function docker { $global:LASTEXITCODE = 0 }
        Mock Invoke-Sbx { $script:calls.Add(($Arguments[0..2] + $Arguments[-2..-1] | Select-Object -Unique) -join ' ') }
        Mock Out-Host { }
    }
    It 'loads it again into a control that exists, after registering it' {
        Register-PackageServer $plan $repository -LoadInto 'one-control'
        $calls.Count | Should -Be 2
        $calls[0] | Should -BeLike 'mcp add packages-one *'
        $calls[1] | Should -Be 'mcp load packages-one --sandbox one-control'
    }
    It 'only registers it when control is still to be made' {
        Register-PackageServer $plan $repository -LoadInto ''
        $calls.Count | Should -Be 1
    }
}

Describe 'Setting up Nexus' {
    BeforeEach {
        $script:from = (Get-TestPlan @{ allow = @{ npm = @('express') } }).ArtifactRepository
        $script:login = [pscredential]::new('admin', [securestring]::new())
        $script:calls = [Collections.Generic.List[string]]::new()
        $script:rules = @()
        $script:refusal = 403
        Mock Invoke-Nexus {
            if ($StatusOnly) { return $script:refusal }
            if ($Method -ne 'GET') { $script:calls.Add("$Method $Path"); return }
            switch -Wildcard ($Path) {
                '*/eula' { [pscustomobject]@{ accepted = $script:accepted; disclaimer = 'terms' } }
                '*/anonymous' { [pscustomobject]@{ enabled = $true } }
                '*/active' { 'NexusAuthenticatingRealm', 'DockerToken' }
                '*/routing-rules' { $script:rules }
            }
        }
        Mock Write-Host { }
    }
    It 'makes a rule and a proxy for each kind' {
        Publish-NexusRule $from $login | Should -Be @('docker', 'npm', 'powershell', 'pypi')
        @($calls -like 'POST */routing-rules').Count | Should -Be 4
        @($calls -like 'POST */proxy').Count | Should -Be 4
        $calls | Should -Contain 'POST /service/rest/v1/repositories/nuget/proxy'
    }
    It 'changes only a rule that differs' {
        $script:rules = foreach ($kind in 'npm', 'pypi', 'powershell', 'docker') { [pscustomobject]@{ name = "crystal-sandbox-$kind"; mode = $kind -eq 'pypi' ? 'BLOCK' : 'ALLOW'; matchers = @(Get-NexusMatcher $kind $from.Allow[$kind]) } }
        Publish-NexusRule $from $login | Should -Be @('pypi')
    }
    It 'stops when Nexus serves a package that no list names' {
        $script:refusal = 404
        { Publish-NexusRule $from $login } | Should -Throw "*rules don't hold*"
    }
    It 'asks for an unlisted module in both forms of its address' {
        Publish-NexusRule $from $login
        foreach ($form in '*/crystal-sandbox-unlisted/1.0.0', '*/crystal-sandbox-unlisted.1.0.0.nupkg') { Should -Invoke Invoke-Nexus -Times 1 -Exactly -ParameterFilter { $StatusOnly -and $Path -like $form } }
    }
    It 'accepts the licence only when the user types accept' {
        $script:accepted = $false
        Mock Read-Host { 'yes' }
        { Confirm-NexusLicense $from $login } | Should -Throw '*not accepted*'
        $calls.Count | Should -Be 0
        Mock Read-Host { 'accept' }
        Confirm-NexusLicense $from $login | Should -BeTrue
        $calls | Should -Be @('POST /service/rest/v1/system/eula')
    }
    It "doesn't ask again once it is accepted" {
        $script:accepted = $true
        Mock Read-Host { throw 'asked' }
        Confirm-NexusLicense $from $login | Should -BeFalse
    }
}
