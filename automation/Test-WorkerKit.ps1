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

<#
.SYNOPSIS
    Try the worker kit in a scratch sandbox, without touching any agent's worker.

.DESCRIPTION
    Safe to run again: it removes the scratch sandbox of an earlier run and makes a new one from the current kit, then runs every check.
    The scratch sandbox gets its own empty request, result and project folders, so it can never pick up a control's
    requests. It is built from the kit of -Agent, and the sandbox and its folder, in temp below host.logs, are both called
    worker-kit-test. It is left in place for inspection; remove it with the command printed at the end.

    Checks, each reported PASS or FAIL:
      1. The startup hook started worker-runner (pgrep), and its log says Ready.
      2. A request left in the request folder gets a result.
      3. A second runner can't start: the lock holder makes it exit with 75.
      4. The sandbox is still running after every session has ended (long-running@1).
      5. After sbx stop and a start, the hook started worker-runner again (startup runs every boot).
    It also reports whether Docker Engine answers in the sandbox, which the current worker has.

.PARAMETER ConfigPath
    The configuration file. Default: settings.local.json beside this script.

.PARAMETER Agent
    The agent whose worker image and packages are tried. May be left out when there is only one.

.PARAMETER SessionGap
    Seconds to wait with no session open before check 4.
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'settings.local.json'),
    [string]$Agent,
    [int]$SessionGap = 120
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Common.ps1')
$repository = Split-Path -Parent $PSScriptRoot
$plan = Get-SetupPlan -ConfigPath $ConfigPath -Repository $repository -Name $Agent
Assert-PlatformSupported
$Name = 'worker-kit-test'
$TestRoot = Join-Path $plan.Temp $Name
Initialize-PlatformFolder $plan.Temp
$kit = Join-Path $TestRoot 'kit' 'worker'
Export-PlanFile @(Get-WorkerKitFile -Plan $plan -Repository $repository -Image (Resolve-ImageDigest $plan.Images.worker)) $kit
$failed = 0

function Report([string]$Check, [bool]$Ok, [string]$Detail) {
    Write-Host ("{0} {1}{2}" -f ($Ok ? 'PASS' : 'FAIL'), $Check, ($Detail ? " -- $Detail" : ''))
    if (-not $Ok) { $script:failed++ }
}

# Runs a command in the scratch sandbox (starting it if stopped) and returns its exit code and output.
function Invoke-InSandbox([string[]]$Command) {
    $text = (& sbx --no-input exec $Name @Command 2>&1 | ForEach-Object { "$_" }) -join "`n"
    [pscustomobject]@{ Code = $LASTEXITCODE; Text = $text }
}

function Test-Runner {
    for ($i = 0; $i -lt 30; $i++) {
        $probe = Invoke-InSandbox 'sh', '-c', "pgrep -fa 'bin/[w]orker-runner'"
        if ($probe.Code -eq 0) { return $probe }
        Start-Sleep -Seconds 2
    }
    $probe
}

function Get-SandboxLine { @(Invoke-Sbx 'ls') | Where-Object { $_ -match "^\s*$([regex]::Escape($Name))\s" } }

$folders = @{}
foreach ($part in 'worker', 'requests', 'results', 'project') {
    $folders[$part] = Join-Path $TestRoot $part
    New-Item -ItemType Directory -Force -Path $folders[$part] | Out-Null
}

# Only this script uses that sandbox, and an existing one can come from an older kit.
if (@(Invoke-Sbx 'ls', '-q') -contains $Name) { Invoke-Sbx 'rm', $Name, '--force' | Write-Host }
Write-Host "Creating $Name from $kit (builds the kit first)..."
Invoke-Sbx 'create', '--name', $Name, '--static-mcp', 'none', '--skills', 'off', $kit, $folders.worker,
    "$($folders.requests):/link/requests:ro", "$($folders.results):/link/results", "$($folders.project):/project" | Write-Host

# 1
$probe = Test-Runner
$log = Invoke-InSandbox 'cat', '/tmp/worker-runner.log'
Report 'startup hook started worker-runner' ($probe.Code -eq 0) $probe.Text
if ($probe.Code -ne 0) {
    # Where sbx records every startup command's output (docs.docker.com/sandboxes/kits/author/debug/).
    Write-Host "Startup log:`n$((Invoke-InSandbox 'cat', '/var/log/sbx-kit-startup.log').Text)"
}
Report 'runner log says Ready' ($log.Text -match 'Ready\. Project: /project') (($log.Text -split "`n" | Select-Object -Last 3) -join ' | ')

# 2
$id = [guid]::NewGuid().ToString('N')
$request = Join-Path $folders.requests "$id.json"
@{ tool = 'worker_run'; arguments = @{ command = 'echo kit-ok' } } | ConvertTo-Json | Set-Content -LiteralPath "$request.tmp"
Move-Item -LiteralPath "$request.tmp" -Destination $request
$result = Join-Path $folders.results "$id.json"
for ($i = 0; $i -lt 30 -and -not (Test-Path -LiteralPath $result); $i++) { Start-Sleep -Seconds 1 }
$answer = (Test-Path -LiteralPath $result) ? (Get-Content -LiteralPath $result -Raw | ConvertFrom-Json) : $null
Report 'request gets a result' ($answer -and $answer.text -match 'kit-ok') ($answer ? $answer.text.Trim() : 'no result in 30 s')
Remove-Item -LiteralPath $request -Force -ErrorAction SilentlyContinue

# 3
$second = Invoke-InSandbox 'flock', '-n', '-E', '75', '/tmp/worker-runner.lock', 'true'
Report 'second runner refused by the lock' ($second.Code -eq 75) "exit code $($second.Code)"

# Docker Engine, for information
$docker = Invoke-InSandbox 'docker', 'info', '--format', '{{.ServerVersion}}'
Write-Host ("INFO Docker Engine in the sandbox: {0}" -f (($docker.Code -eq 0) ? "answers, $($docker.Text)" : "doesn't answer ($($docker.Text))"))

# 4
Write-Host "Waiting $SessionGap s with no session open..."
Start-Sleep -Seconds $SessionGap
$line = Get-SandboxLine
Report 'still running with no session' ("$line" -match '\brunning\b') "$line".Trim()

# 5
Invoke-Sbx 'stop', $Name | Write-Host
$line = Get-SandboxLine
Write-Host "INFO after sbx stop: $("$line".Trim())"
$probe = Test-Runner
Report 'runner started again after stop and start' ($probe.Code -eq 0) $probe.Text

Write-Host "`n$failed check(s) failed. The sandbox is left for inspection. Remove it with: sbx rm $Name"
Write-Host "Its folders are in $TestRoot."
exit ([int]($failed -gt 0))
