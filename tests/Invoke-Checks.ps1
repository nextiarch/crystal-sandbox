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

<#
.SYNOPSIS
    Run every check that needs no sandbox. Exits 1 if any check fails.

.DESCRIPTION
      Repository  No dependency folder or generated file is tracked in git.
      Personal    Nothing that belongs to one person's setup is in a file; see personal.psd1. Names of people and agents
                  are looked for only when tests/names.local.txt lists them, so not in GitHub Actions.
      Lint        PSScriptAnalyzer, failing on errors and warnings.
      PowerShell  Pester unit tests, with a minimum coverage of the code listed below.
      Python      Unit tests of worker-bridge, worker-runner and Claude Code's loader.
      Bandit      Unsafe calls in the Python code, medium severity and above.
      Gitleaks    Secrets anywhere in the git history. Uses Docker when gitleaks isn't installed.

    A check whose tool is missing fails. It is never skipped by itself.

.PARAMETER Skip
    Checks not to run. They are listed as SKIPPED.

.PARAMETER InstallModules
    First install the PowerShell modules in requirements.psd1 for the current user.

.EXAMPLE
    ./tests/Invoke-Checks.ps1
#>
[CmdletBinding()]
param(
    [ValidateSet('Repository', 'Personal', 'Lint', 'PowerShell', 'Python', 'Bandit', 'Gitleaks')][string[]]$Skip = @(),
    [switch]$InstallModules
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repository = Split-Path -Parent $PSScriptRoot
$results = Join-Path $PSScriptRoot 'results'
$minimumCoverage = 80
$covered = 'Config.ps1', 'Input.ps1', 'Settings.ps1', 'Addons.ps1', 'Harness.ps1', 'HostEnvironment.ps1', 'Plan.ps1', 'AcceptanceTests.ps1', 'Platform.ps1', 'platform/windows.ps1', 'Copy-CrystalSandbox.ps1' | ForEach-Object { Join-Path $repository 'automation' $_ }
$covered += 'claude', 'opencode' | ForEach-Object { Join-Path $repository 'harnesses' $_ 'harness.ps1' }
$modules = Import-PowerShellDataFile (Join-Path $PSScriptRoot 'requirements.psd1')

if ($InstallModules) {
    # A worker has no PowerShell Gallery. It has the modules that came through its artifact repository.
    $from = @(Get-PSResourceRepository).Name -contains 'PSGallery' ? 'PSGallery' : 'packages'
    foreach ($name in $modules.Keys) { Install-PSResource -Name $name -Version $modules[$name] -Repository $from -Scope CurrentUser -TrustRepository }
}

# Runs a program, shows its output, and fails on a non-zero exit code.
function Invoke-Tool([string]$Command, [string[]]$Arguments) {
    & $Command @Arguments 2>&1 | ForEach-Object { Write-Host "  $_" }
    if ($LASTEXITCODE -ne 0) { throw "$Command exited with $LASTEXITCODE" }
}

$checks = [ordered]@{
    Repository = {
        $tracked = @(& git -C $repository ls-files)
        if ($LASTEXITCODE -ne 0) { throw "git exited with $LASTEXITCODE" }
        $bad = @($tracked | Where-Object { $_ -match '(^|/)(node_modules|\.venv|venv|__pycache__|dist|build|results)/|\.pyc$|\.log$|(^|/)\.env$' })
        if ($bad.Count -gt 0) { throw "tracked but generated or private: $($bad -join ', ')" }
    }
    Personal   = {
        . (Join-Path $PSScriptRoot 'PersonalText.ps1')
        # Also files that aren't committed yet, unless git ignores them.
        $files = @(& git -C $repository -c core.quotePath=false ls-files --cached --others --exclude-standard | Sort-Object -Unique | Where-Object { Test-Path -LiteralPath (Join-Path $repository $_) -PathType Leaf })
        if ($LASTEXITCODE -ne 0) { throw "git exited with $LASTEXITCODE" }
        if ($files.Count -eq 0) { throw 'no files to search' }
        $list = Join-Path $PSScriptRoot 'names.local.txt'
        $names = @(if (Test-Path -LiteralPath $list) { Get-Content -LiteralPath $list | ForEach-Object Trim | Where-Object { $_ } })
        Write-Host "  $($files.Count) files, $($names.Count) names from names.local.txt"
        $found = @(Find-PersonalText -Repository $repository -File $files -List (Import-PowerShellDataFile (Join-Path $PSScriptRoot 'personal.psd1')) -Name $names)
        $found | ForEach-Object { Write-Host "  $_" }
        if ($found.Count -gt 0) { throw "$($found.Count) findings" }
    }
    Lint       = {
        Import-Module PSScriptAnalyzer -RequiredVersion $modules.PSScriptAnalyzer
        $found = @(foreach ($folder in 'automation', 'harnesses', 'addons', 'tests') {
                Invoke-ScriptAnalyzer -Path (Join-Path $repository $folder) -Recurse -Settings (Join-Path $PSScriptRoot 'PSScriptAnalyzerSettings.psd1')
            })
        $found | ForEach-Object { Write-Host "  $($_.ScriptName):$($_.Line) $($_.RuleName): $($_.Message)" }
        if ($found.Count -gt 0) { throw "$($found.Count) findings" }
    }
    PowerShell = {
        Import-Module Pester -RequiredVersion $modules.Pester
        New-Item -ItemType Directory -Force -Path $results | Out-Null
        $configuration = New-PesterConfiguration
        $configuration.Run.Path = $PSScriptRoot
        $configuration.Run.PassThru = $true
        $configuration.Output.Verbosity = 'Normal'
        $configuration.TestResult.Enabled = $true
        $configuration.TestResult.OutputPath = Join-Path $results 'pester.xml'
        $configuration.CodeCoverage.Enabled = $true
        $configuration.CodeCoverage.Path = $covered
        $configuration.CodeCoverage.OutputPath = Join-Path $results 'coverage.xml'
        $configuration.CodeCoverage.CoveragePercentTarget = $minimumCoverage
        $run = Invoke-Pester -Configuration $configuration
        if ($run.Result -ne 'Passed') { throw "$($run.FailedCount) tests, $($run.FailedBlocksCount) blocks and $($run.FailedContainersCount) files failed" }
        if ($run.PassedCount -eq 0) { throw 'no tests ran' }
        $percent = $run.CodeCoverage.CoveragePercent
        if ($percent -lt $minimumCoverage) { throw ('coverage is {0:n1}%, below {1}%' -f $percent, $minimumCoverage) }
        Write-Host ('  {0} tests passed, coverage {1:n1}%' -f $run.PassedCount, $percent)
    }
    Python     = {
        $python = (Get-Command python3, python -ErrorAction SilentlyContinue | Select-Object -First 1)
        if (-not $python) { throw 'Python 3 is not on the PATH' }
        Invoke-Tool $python.Source @('-B', '-m', 'unittest', 'discover', '-s', (Join-Path $PSScriptRoot 'python'))
    }
    Bandit     = { Invoke-Tool 'bandit' @('-q', '-ll', '-r', (Join-Path $repository 'control'), (Join-Path $repository 'harnesses'), (Join-Path $repository 'packages'), (Join-Path $repository 'worker')) }
    Gitleaks   = {
        if (Get-Command gitleaks -ErrorAction SilentlyContinue) { Invoke-Tool 'gitleaks' @('git', $repository, '--no-banner', '--redact') }
        else {
            # The repository belongs to another user inside the container, which git refuses unless it is told to trust it.
            Invoke-Tool 'docker' @('run', '--rm', '-v', "${repository}:/repo:ro", '-e', 'GIT_CONFIG_COUNT=1', '-e', 'GIT_CONFIG_KEY_0=safe.directory',
                '-e', 'GIT_CONFIG_VALUE_0=/repo', 'zricethezav/gitleaks:latest', 'git', '/repo', '--no-banner', '--redact')
        }
    }
}

$summary = foreach ($name in $checks.Keys) {
    if ($name -in $Skip) { [pscustomobject]@{ Check = $name; Result = 'SKIPPED'; Detail = 'asked for with -Skip' }; continue }
    Write-Host "`n$name"
    try { & $checks[$name] | Out-Host; [pscustomobject]@{ Check = $name; Result = 'pass'; Detail = '' } }
    catch { [pscustomobject]@{ Check = $name; Result = 'FAIL'; Detail = "$_" } }
}
$summary | Format-Table -AutoSize -Wrap | Out-Host
exit ([int](@($summary | Where-Object Result -EQ 'FAIL').Count -gt 0))
