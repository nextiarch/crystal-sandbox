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
    Prepare the host for the crystal-sandbox design and run the setup checks for an agent. With -Full, also create and test its sandboxes.

.DESCRIPTION
    Safe to run again: every step looks at the current state first and does only what is missing. If a run
    stops part way, run it again.

      1. Says so if all sandboxes share a GitHub secret. It never sets or removes a shared one.
      2. Turns SSH agent forwarding off, if host.sshAgentForwarding is off in the settings.
      3. Saves all network rules to a file, resets them and chooses Locked Down, unless that is already so.
      4. Gives each existing sandbox outside the agents its hosts back from sbx-restore-NAME.txt in host.logs. A
         sandbox without that file gets none: under Locked Down it asks for approval when it first uses a host.
      5. Runs Setup-CrystalSandbox.ps1 -CheckOnly for the agent.

    Steps 2 and 3 STOP EVERY RUNNING SANDBOX when they have something to change. The script first lists those changes and
    goes on only if you type yes. Save your work first.
    The global Anthropic sign-in is left alone. Everything is logged to crystal-sandbox-log.txt in host.logs.

.PARAMETER ConfigPath
    The configuration file. Default: settings.local.json beside this script. If that file doesn't exist, it is made from
    settings.example.json, with one agent named by -Agent, or 'example'. Any other missing file is an error. Keys used here: host and agents;
    Setup-CrystalSandbox.ps1 lists the rest.

.PARAMETER Agent
    The agent whose setup to check, and with -Full whose sandboxes to create. May be left out when the settings have only one.

.PARAMETER Full
    After the checks pass: create both sandboxes, check the worker's runner started and run the tests.

.PARAMETER RebuildControl
    With -Full: if control was built from older files, remove it and create it again. Its conversations are lost.

.PARAMETER AcceptAddons
    With -Full: accept new and changed add-ons without asking. See Setup-CrystalSandbox.ps1.

.PARAMETER AcceptHostChanges
    Make the changes of steps 2 and 3 without asking. They are still shown.

.EXAMPLE
    ./Install-CrystalSandbox.ps1
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'settings.local.json'),
    [string]$Agent,
    [switch]$Full,
    [switch]$RebuildControl,
    [switch]$AcceptAddons,
    [switch]$AcceptHostChanges
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Common.ps1')
$ConfigPath = Resolve-FullPath $ConfigPath
$repository = Split-Path -Parent $PSScriptRoot
# Before the settings file is made, so that nothing is written on a system that isn't supported.
if (-not (Test-Path -LiteralPath $ConfigPath)) { Assert-PlatformSupported }
if (Initialize-SettingFile -Path $ConfigPath -Repository $repository -Name $Agent) { Write-Host "Made $ConfigPath with default settings, because it didn't exist." }
$p = Get-SetupPlan -ConfigPath $ConfigPath -Repository $repository -Name $Agent
# Every agent's sandboxes get their rules from Setup-CrystalSandbox.ps1, never from a restore file.
$agentSandboxes = (Get-HostLayout -ConfigPath $ConfigPath -Repository $repository).Sandboxes
$Root = $p.Logs
$WorkerName = $p.Worker.Name

# 'Locked', 'Open', or 'Unknown' when sbx gives no clear answer, as before a preset is chosen.
function Get-GlobalPolicy {
    try { $open = @($p.MustBeBlocked | Where-Object { (Get-NetworkDecision $_) -eq 'Allowed' }) }
    catch { return 'Unknown' }
    $open.Count -gt 0 ? 'Open' : 'Locked'
}

if (($RebuildControl -or $AcceptAddons) -and -not $Full) { throw '-RebuildControl and -AcceptAddons need -Full.' }
Assert-PlatformSupported
$failed = $false
Initialize-PlatformFolder $Root
Start-Transcript -LiteralPath (Join-Path $Root 'crystal-sandbox-log.txt') -Force | Out-Null
try {
    Assert-HostReady

    Assert-NotGoverned ((Invoke-Sbx 'policy', 'ls') -join "`n")

    # Work out every sandbox's hosts before changing anything.
    $hosts = [ordered]@{}
    $others = @(Invoke-Sbx 'ls', '-q' | ForEach-Object Trim | Where-Object { $_ -and $_ -notin $agentSandboxes })
    foreach ($name in $others) {
        $file = Join-Path $Root "sbx-restore-$name.txt"
        if (-not (Test-Path -LiteralPath $file)) { continue }
        $hosts[$name] = @(Get-Content -LiteralPath $file | ForEach-Object Trim | Where-Object { $_ })
        if ($hosts[$name].Count -eq 0) { throw "$file is empty." }
    }

    Write-Host "`n1. GitHub secret"
    $shared = @(Invoke-Sbx 'secret', 'ls', '--global', '--service', 'github', '-q' | Where-Object { $_.Trim() }).Count -gt 0
    Write-Host "   $((Get-SharedSecretNote -Shared $shared) ?? 'The sandboxes share none')"

    # Everything steps 2 and 3 will change, before either changes anything.
    $forwarding = "$(Invoke-Sbx 'settings', 'get', 'ssh.agentForwardingEnabled')".Trim()
    $policy = Get-GlobalPolicy
    $changes = @(Get-HostChange -ForwardingOff $p.SshAgentForwardingOff -Forwarding $forwarding -Policy $policy)
    if ($changes.Count -gt 0) {
        Write-Host "`nThis affects every sandbox on this machine:"
        $changes | ForEach-Object { Write-Host "  - $_" }
        if (-not $AcceptHostChanges -and (Read-Host "`nSave your work in other sandboxes first. Type yes to go on") -cne 'yes') { throw 'The changes were not accepted. No sandbox was changed.' }
    }

    Write-Host "`n2. SSH agent forwarding"
    if (-not $p.SshAgentForwardingOff) { Write-Host "   Left as it is ('$forwarding'); host.sshAgentForwarding isn't in the settings" }
    elseif ($forwarding -ne 'false') {
        Invoke-Sbx 'settings', 'set', 'ssh.agentForwardingEnabled', 'false' | Out-Host
        Invoke-Sbx 'daemon', 'restart' | Out-Host
        Write-Host '   Turned off'
    }
    else { Write-Host '   Already off' }

    Write-Host "`n3. Locked Down"
    if ($policy -eq 'Locked') { Write-Host '   Already locked down' }
    else {
        if ($policy -eq 'Open') {
            $backup = Join-Path $Root "sbx-rules-$(Get-Date -Format 'yyyyMMdd-HHmmss').txt"
            Invoke-Sbx 'policy', 'ls', '--wide' | Set-Content -LiteralPath $backup
            if ((Get-Item -LiteralPath $backup).Length -eq 0) { throw 'The saved rules are empty, so nothing was reset.' }
            Write-Host "   Saved the rules to $backup"
            Invoke-Sbx 'policy', 'reset', '--force' | Out-Host
        }
        # An unknown state never causes a reset. It is what a run that stopped after the reset leaves.
        Invoke-Sbx 'policy', 'init', 'deny-all' | Out-Host
        if ((Get-GlobalPolicy) -ne 'Locked') { throw "The network isn't locked down after 'sbx policy init deny-all'." }
        Write-Host '   Locked down'
    }

    Write-Host "`n4. Other sandboxes on this machine (from sbx ls, not in your settings)"
    foreach ($name in $others) {
        if (-not $hosts.Contains($name)) { Write-Host "   ${name}: left as it is; $Root has no sbx-restore-$name.txt with hosts to allow"; continue }
        $added = @(Add-NetworkRule -Sandbox $name -Decision allow -Hosts $hosts[$name]).Count
        Write-Host "   ${name}: $added hosts added, $($hosts[$name].Count - $added) already there"
    }
    if ($others.Count -eq 0) { Write-Host '   None' }

    Write-Host "`n5. Setup checks"
    $setup = @{ ConfigPath = $ConfigPath; Agent = $p.Name }
    & (Join-Path $PSScriptRoot 'Setup-CrystalSandbox.ps1') @setup -CheckOnly
    if ($LASTEXITCODE -ne 0) { throw 'The setup checks found problems; they are listed above.' }

    if ($Full) {
        Write-Host "`n6. Sandboxes"
        & (Join-Path $PSScriptRoot 'Setup-CrystalSandbox.ps1') @setup -RebuildControl:$RebuildControl -AcceptAddons:$AcceptAddons
        Write-Host "`n7. Worker and tests"
        # sbx exec starts the worker if it is stopped; the kit's startup hook then starts worker-runner. pgrep exits 0
        # once it is running; the [w] keeps the pattern from matching the shell that runs pgrep.
        for ($i = 0; $i -lt 30; $i++) {
            & sbx --no-input exec $WorkerName sh -c "pgrep -f 'bin/[w]orker-runner'" 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) { break }
            Start-Sleep -Seconds 2
        }
        if ($LASTEXITCODE -ne 0) { throw "worker-runner isn't running in $WorkerName. See: sbx exec $WorkerName cat /var/log/sbx-kit-startup.log /tmp/worker-runner.log" }
        Write-Host '   worker-runner is running'
        & (Join-Path $PSScriptRoot 'Test-CrystalSandbox.ps1') -ConfigPath $ConfigPath -Agent $p.Name
        if ($LASTEXITCODE -ne 0) { throw 'Some acceptance tests failed; they are listed above.' }
    }
    Write-Host "`nDone."
}
catch { $failed = $true; Write-Host "`nSTOPPED: $_`nFix that and run this script again; finished steps are skipped." }
finally { Stop-Transcript | Out-Null }
exit ([int]$failed)
