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
    Create the sandbox pair of one agent: <agent>-control, where the agent runs, and <agent>-worker, which it uses to write and
    execute code. Both are described in docs/architecture.md. Also create the agent's folder.

.DESCRIPTION
    Run on the host in PowerShell 7.4 or later (pwsh). Everything about the agent comes from the settings file
    (see -ConfigPath); docs/configuration.md describes it. Sandbox names, the agent's folder
    <host.root>\<agent> and the mounts follow from the agent's name.

    The Locked Down network preset must be on first, and SSH agent forwarding off if the settings say so. Changing them
    affects every sandbox, so this script checks them and stops instead of changing them; Install-CrystalSandbox.ps1
    changes them after asking. It also stops on a machine where a company manages Docker Sandboxes.

    It then asks you to confirm each add-on that is new or has changed, builds the control image and the worker kit,
    creates both sandboxes and checks the worker's network policy. Safe to run again: it keeps a sandbox that already
    exists, checks it and adds what is missing. If control's mounts or files differ from the settings, add-ons and files
    here, it stops and asks for -RebuildControl. If the worker's mounts, image, packages or kit differ, it stops and asks
    you to remove the worker, which holds no conversations.

    Each decision about security is added as a line of JSON to crystal-sandbox-security.jsonl in host.logs: add-ons
    accepted or refused, images built and from what, and network rules added or removed.

.PARAMETER ConfigPath
    The settings file. Default: settings.local.json beside this script. It and this script must be outside every
    folder a sandbox mounts, since code in the worker could otherwise change them.

.PARAMETER Agent
    The agent whose sandboxes to set up, by name. May be left out when the settings have only one.

.PARAMETER RebuildControl
    If control is out of date, remove it and create it again from a new image. Its conversations and anything
    else stored inside it are lost; the project is not. Does nothing when control is up to date.

.PARAMETER AcceptAddons
    Accept new and changed add-ons, and a new or changed loader of hostEnvironment, without asking. They are still shown and recorded. An add-on's hooks run where a model
    can be reached, so use this only for add-ons you have read.

.PARAMETER CheckOnly
    Run the checks and stop. Changes nothing.

.EXAMPLE
    ./Setup-CrystalSandbox.ps1 -CheckOnly
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'settings.local.json'),
    [string]$Agent,
    [switch]$RebuildControl,
    [switch]$AcceptAddons,
    [switch]$CheckOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Common.ps1')
. (Join-Path $PSScriptRoot 'ArtifactRepository.ps1')
$repository = Split-Path -Parent $PSScriptRoot
$ConfigPath = Resolve-FullPath $ConfigPath
$p = Get-SetupPlan -ConfigPath $ConfigPath -Repository $repository -Name $Agent
$WorkerName = $p.Worker.Name
$ControlName = $p.Control.Name
$McpServers = @($p.Control.McpServers)
$project = $p.Project

# --- Checks ---------------------------------------------------------------------------------------
Assert-PlatformSupported
Assert-HostReady
Assert-NotGoverned ((Invoke-Sbx 'policy', 'ls') -join "`n")

$problems = [Collections.Generic.List[string]]::new()
# Setup registers the package MCP server itself, further down.
foreach ($server in $McpServers | Where-Object { -not $p.ArtifactRepository -or $_ -cne $p.ArtifactRepository.Server }) {
    try { Invoke-Sbx 'mcp', 'inspect', $server | Out-Null }
    catch { $problems.Add("MCP server $server could not be inspected. See 'sbx mcp ls', then register it or take it out of the settings or add-on that names it.") }
}
$hostEnvironment = $p.HostEnvironment ? (Get-HostEnvironmentMount $p.HostEnvironment $p.Harness) : $null
if ($hostEnvironment) { $hostEnvironment.Problem | ForEach-Object { $problems.Add($_) } }
$existing = @(Invoke-Sbx 'ls', '-q')
foreach ($name in $WorkerName, $ControlName) {
    if ($existing -contains $name) { Write-Host "$name already exists and is kept." }
}
$open = @($p.MustBeBlocked | Where-Object { (Get-NetworkDecision $_) -eq 'Allowed' })
if ($open.Count -gt 0) {
    $problems.Add(@"
Every sandbox can reach: $($open -join ', ')
    The worker needs the Locked Down preset. If no preset is set: sbx policy init deny-all
    Otherwise save your rules with 'sbx policy ls --wide', then run 'sbx policy reset' and choose Locked Down.
    The reset deletes all custom rules and stops running sandboxes.
"@)
}
if ($p.SshAgentForwardingOff) {
    $forwarding = "$(Invoke-Sbx 'settings', 'get', 'ssh.agentForwardingEnabled')".Trim()
    if ($forwarding -ne 'false') {
        $problems.Add("SSH agent forwarding is '$forwarding', and host.sshAgentForwarding is off. Install-CrystalSandbox.ps1 turns it off, or run: sbx settings set ssh.agentForwardingEnabled false; sbx daemon restart")
    }
}

if ($problems.Count -gt 0) {
    Write-Host "Nothing was changed. Fix these first:`n"
    $problems | ForEach-Object { Write-Host "  - $_" }
    exit 1
}
if ($p.UnusedImages.Count -gt 0) { Write-Host "Images no agent uses (a misspelt name ends up here): $($p.UnusedImages -join ', ')" }
if ($hostEnvironment) {
    $shared = @($hostEnvironment.Mounts | ForEach-Object { $_.Target -replace '^/link/host-environment/' }) -join ', '
    Write-Host "Shared with control from $($p.HostEnvironment.Folder), read-only: $($shared ? $shared : 'nothing')"
    if ($hostEnvironment.Create.Count -gt 0) { Write-Host "Setup makes these as empty folders there, so that control gets what you add later: $($hostEnvironment.Create -join ', ')" }
    if ($hostEnvironment.Missing.Count -gt 0) { Write-Host "Not shared, because it doesn't exist there: $($hostEnvironment.Missing -join ', '). If you add it later, control has to be made again." }
    if ($hostEnvironment.Private.Count -gt 0) { Write-Warning "Your settings share $($hostEnvironment.Private -join ', ') with control. That can hold past conversations or what your plugins stored, and $($p.Harness.Title) can read it there." }
}
if ($p.RemoteMcpServers.Count -gt 0) {
    Write-Host "Remote MCP servers the settings let control use: $($p.RemoteMcpServers -join ', ')"
    $note = Get-RemoteMcpNote -Server $p.RemoteMcpServers -Allow $p.Control.Allow
    if ($note) { Write-Host $note }
}
if ($p.AllowTools.Count -gt 0) { Write-Host "Tools the settings let run without asking: $($p.AllowTools -join ', ')" }

# --- Add-ons ----------------------------------------------------------------------------------------
$confirm = @(Get-AddonToConfirm $p)
foreach ($item in $confirm) {
    Write-Host "`n$($item.Title) is $($item.State), from $($item.Source):"
    $item.Summary | ForEach-Object { Write-Host "  $_" }
}
if ($CheckOnly) {
    if ($confirm.Count -gt 0) { Write-Host "`nSetup will ask you to confirm $($confirm.Count) of them." }
    Write-Host 'Checks passed.'
    # Install-CrystalSandbox.ps1 reads the exit code, which is otherwise that of the last sbx call.
    exit 0
}
Initialize-PlatformFolder $p.Logs
if ($confirm.Count -gt 0) {
    $answer = $AcceptAddons ? 'yes' : (Read-Host "`nThese run in control or change what it may do. Type yes to accept")
    $action = $answer -ceq 'yes' ? 'addon-accepted' : 'addon-refused'
    foreach ($item in $confirm) {
        Write-SecurityRecord $p $action ([ordered]@{ addon = $item.Name; state = $item.State; hash = $item.Hash; asked = -not $AcceptAddons })
    }
    if ($answer -cne 'yes') { throw 'They were not accepted. Nothing was changed.' }
    Save-AcceptedAddon $p
}
Write-Host 'Checks passed.'

if ($hostEnvironment -and $hostEnvironment.Create.Count -gt 0) {
    New-HostEnvironmentFolder $p.HostEnvironment $hostEnvironment.Create | ForEach-Object { Write-Warning "$_ Control does without it." }
    $hostEnvironment = Get-HostEnvironmentMount $p.HostEnvironment $p.Harness
    if ($hostEnvironment.Problem.Count -gt 0) { throw ($hostEnvironment.Problem -join "`n") }
}

# --- Do the sandboxes' mounts match the settings? ---------------------------------------------------
# sbx fixes a sandbox's mounts when it creates it and refuses 'sbx exec' once a mounted folder is gone, so they
# are read from 'sbx inspect', which works either way. Returns one line per difference, or nothing.
function Get-MountDifference([string]$Name, [string]$Workspace, [object[]]$Expected) {
    $info = (Invoke-Sbx 'inspect', $Name, '--format', 'json') -join "`n" | ConvertFrom-Json -AsHashtable
    # A missing key means the format changed. Stop rather than take every sandbox for an outdated one.
    foreach ($key in 'workspace', 'additional_workspaces') {
        if (-not $info.ContainsKey($key)) { throw "'sbx inspect $Name --format json' has no '$key', so its mounts can't be checked." }
    }
    $describe = { param($Dir, $Target, $ReadOnly) '{0} -> {1} ({2})' -f [IO.Path]::GetFullPath($Dir).TrimEnd('\', '/'), $Target, ($ReadOnly ? 'ro' : 'rw') }
    $want = @(& $describe $Workspace 'workspace' $false) + @($Expected | ForEach-Object { & $describe $_[0] $_[1] $_[2] })
    $have = @(& $describe $info.workspace 'workspace' $false) + @($info.additional_workspaces | Where-Object { $_ } |
            ForEach-Object { & $describe $_['dir'] $_['target'] ([bool]$_['read_only']) })
    foreach ($difference in Compare-Object $want $have -CaseSensitive:(Get-PlatformInfo).CaseSensitive) {
        ($difference.SideIndicator -eq '<=') ? "missing $($difference.InputObject)" : "unexpected $($difference.InputObject)"
    }
}
$requests, $results, $controlFolder, $workerFolder = $p.Requests, $p.Results, $p.ControlStart, $p.WorkerStart

if ($existing -contains $WorkerName) {
    $mounts = @(Get-MountDifference $WorkerName $workerFolder @(
            , @($requests, '/link/requests', $true)
            , @($results, '/link/results', $false)
            , @($project, '/project', $false)
            if ($p.ArtifactRepository) { , @($p.PackageFolder, '/packages', $true) }))
    if ($mounts.Count -gt 0) {
        throw "$WorkerName's mounts don't match ${ConfigPath}:`n  $($mounts -join "`n  ")`nIt holds no conversations. Remove it with 'sbx rm $WorkerName' and run this again."
    }
}

# --- Is control up to date? -----------------------------------------------------------------------
$rebuild = $false
$controlMounts = @(
    , @($requests, '/link/requests', $false)
    , @($results, '/link/results', $true)
    , @($p.Record, '/link/record', $false)
    , @($project, '/project', $true)
    if ($hostEnvironment) { $hostEnvironment.Mounts | ForEach-Object { , @($_.Source, $_.Target, $true) } })
if ($existing -contains $ControlName) {
    $mounts = @(Get-MountDifference $ControlName $controlFolder $controlMounts)
    if ($mounts.Count -gt 0) {
        # sbx exec would fail on a missing folder, and a sandbox with the wrong mounts is rebuilt whatever its files say.
        $outdated = @("its mounts ($($mounts -join '; '))")
    }
    else {
        $installed = (Invoke-Sbx (@('exec', $ControlName, 'sh', '-c', (Get-HashScript), 'sh') + @($p.ControlFiles.Installed))) -join "`n"
        $outdated = @(Get-OutdatedFile $p.ControlFiles $installed)
    }
    if ($outdated.Count -eq 0) { Write-Host "$ControlName is up to date." }
    elseif (-not $RebuildControl) {
        throw "$ControlName is out of date: $($outdated -join ', '). Exit its session, then run this again with -RebuildControl. Its conversations are lost; the project is not."
    }
    else {
        Write-Host "$ControlName will be made again. Out of date: $($outdated -join ', ')"
        $rebuild = $true
    }
}

# --- Artifact repository ----------------------------------------------------------------------------
if ($p.ArtifactRepository) {
    Initialize-PlatformFolder $p.Folder
    foreach ($name in 'npm', 'pypi', 'powershell', 'docker') { New-Item -ItemType Directory -Force -Path (Join-Path $p.PackageFolder $name) | Out-Null }
    New-Item -ItemType Directory -Force -Path $p.Project | Out-Null
    if ($p.ArtifactRepository.Managed) {
        Initialize-Nexus $p.ArtifactRepository
        $credential = Get-NexusCredential $p.ArtifactRepository
        if (Confirm-NexusLicense $p.ArtifactRepository $credential) { Write-SecurityRecord $p 'nexus-license-accepted' }
        $changed = @(Publish-NexusRule $p.ArtifactRepository $credential)
        if ($changed.Count -gt 0) { Write-SecurityRecord $p 'nexus-rules-set' ([ordered]@{ changed = $changed; allow = $p.ArtifactRepository.Allow }) }
        Write-Host "Nexus is ready at $($p.ArtifactRepository.Host). It serves $(@('npm', 'pypi', 'powershell', 'docker' | ForEach-Object { "$(@($p.ArtifactRepository.Allow[$_]).Count) $_" }) -join ', ') names from the settings."
    }
    Register-PackageServer $p $repository -LoadInto ($existing -contains $ControlName ? $ControlName : '')
    Write-SecurityRecord $p 'package-server-registered' ([ordered]@{ server = $p.ArtifactRepository.Server; addresses = $p.ArtifactRepository.Addresses })
}

# --- Images ---------------------------------------------------------------------------------------
if ($rebuild -or $existing -notcontains $ControlName) {
    # Build from the digests the tags have now, so the record says exactly what is in the image.
    $harnessImage = Resolve-ImageDigest $p.Images.harness
    $controlBase = Resolve-ImageDigest $p.Images.control
    $build = Join-Path $p.Temp "crystal-sandbox-$([guid]::NewGuid())"
    try {
        Export-PlanFile $p.ControlFiles $build
        Copy-Item -LiteralPath (Join-Path $p.Harness.Folder 'Dockerfile') -Destination $build
        Publish-Image $p.ControlTag $build $p.Temp @{ HARNESS_IMAGE = $harnessImage; CONTROL_IMAGE = $controlBase }
    }
    finally {
        if (Test-Path -LiteralPath $build) { Remove-Item -LiteralPath $build -Recurse -Force }
    }
    $files = [ordered]@{}
    foreach ($file in $p.ControlFiles) { $files[$file.Installed] = $file.Hash }
    Write-SecurityRecord $p 'control-image-built' ([ordered]@{ harness = $p.Harness.Name; files = $files; image = $harnessImage; control = $controlBase })
}
# Only now, so a build that fails leaves the old control as it was.
if ($rebuild) {
    Invoke-Sbx 'rm', $ControlName, '--force' | Out-Host
    $existing = @($existing | Where-Object { $_ -ne $ControlName })
}

# --- Worker ---------------------------------------------------------------------------------------
Initialize-PlatformFolder $p.Folder
$folder = @{}
foreach ($name in 'project', 'requests', 'results', 'record', 'control', 'worker') {
    $folder[$name] = (New-Item -ItemType Directory -Force -Path (Join-Path $p.Folder $name)).FullName
}
$project = $folder.project
# The worker is a kit (worker.yaml and worker.dockerfile): sbx builds it, and its startup hook starts worker-runner on
# every boot, so nothing on the host has to keep it running.
if ($existing -notcontains $WorkerName) {
    $workerImage = Resolve-ImageDigest $p.Images.worker
    Export-PlanFile @(Get-WorkerKitFile -Plan $p -Repository $repository -Image $workerImage) $p.KitFolder
    Write-SecurityRecord $p 'worker-kit-made' ([ordered]@{ worker = $workerImage; github = $p.GitHub; packages = @($p.Packages) })
    Write-Host "Creating $WorkerName from the kit in $($p.KitFolder). sbx builds the kit first, which can take several minutes."
    $create = @('create', '--name', $WorkerName, '--skills', 'off', '--static-mcp', 'none')
    foreach ($pattern in $p.Worker.Deny) { $create += '--deny-network', $pattern }
    $create += $p.KitFolder, $folder.worker, "$($folder.requests):/link/requests:ro", "$($folder.results):/link/results", "${project}:/project"
    if ($p.ArtifactRepository) { $create += "$($p.PackageFolder):/packages:ro" }
    # Run directly rather than through Invoke-Sbx, so sbx's build progress shows as it happens.
    & sbx --no-input @create
    if ($LASTEXITCODE -ne 0) { throw "Creating $WorkerName failed with exit code $LASTEXITCODE; sbx's messages are above." }
}
else {
    # sbx ls names the kit in the AGENT column. A worker made from the old image says 'shell' and has no startup hook.
    $kit = foreach ($line in Invoke-Sbx 'ls') { if ($line -match "^\s*$([regex]::Escape($WorkerName))\s+(\S+)") { $Matches[1] } }
    if ($kit -ne 'worker') { throw "$WorkerName wasn't created from the worker kit (sbx calls it '$kit'). Remove it with 'sbx rm $WorkerName' and run this again." }
    if (((Invoke-Sbx 'inspect', $WorkerName) -join "`n") -notmatch '(?im)MCP mode\W+static\b') { throw "$WorkerName is not in static MCP mode. Don't use it. Remove it with: sbx rm $WorkerName" }
    $record = (Invoke-Sbx 'exec', $WorkerName, 'sh', '-c', (Get-HashScript), 'sh', '/etc/crystal-sandbox/made-from.json') -join "`n"
    $difference = Get-WorkerDifference -Plan $p -Repository $repository -Output $record
    if ($difference) {
        throw "$WorkerName is out of date: $difference. It holds no conversations, and the project stays, but anything else in it is lost. Remove it with 'sbx rm $WorkerName' and run this again."
    }
}

function Add-SetupRule([string]$Sandbox, [string]$Decision, [string[]]$Hosts) {
    $added = @(Add-NetworkRule -Sandbox $Sandbox -Decision $Decision -Hosts $Hosts)
    if ($added.Count -gt 0) { Write-SecurityRecord $p 'network-rules-added' ([ordered]@{ sandbox = $Sandbox; decision = $Decision; hosts = $added }) }
}
# A policy reset removes the denies given at creation, so put back any that are missing.
Add-SetupRule $WorkerName 'deny' $p.Worker.Deny
Add-SetupRule $WorkerName 'allow' $p.Worker.Allow
# What setup opened for earlier settings and these no longer ask for. A rule that a person added stays, and is named.
$old = @(Get-RecordedAllow $p | Where-Object { $_ -cnotin $p.Worker.Allow })
$removed = @(Close-NetworkHost -Sandbox $WorkerName -Hosts $old)
if ($removed.Count -gt 0) {
    Write-SecurityRecord $p 'network-rules-removed' ([ordered]@{ sandbox = $WorkerName; decision = 'allow'; hosts = $removed })
    Write-Host "Closed for $WorkerName, because the settings no longer name them: $($removed -join ', ')"
}
$own = @(Get-SandboxAddedRule $WorkerName | Where-Object { $_.Decision -ceq 'allow' -and $_.Host -cnotin $p.Worker.Allow } | ForEach-Object Host | Select-Object -Unique)
if ($own.Count -gt 0) { Write-Warning "$WorkerName can also reach $($own -join ', '), from rules that aren't in the settings and that setup didn't add. They stay. 'sbx policy rm network --sandbox $WorkerName --resource HOST' removes one." }

$open = @($p.Worker.MustBeBlocked | Where-Object { (Get-NetworkDecision $_ -Sandbox $WorkerName) -eq 'Allowed' })
if ($open.Count -gt 0) { throw "$WorkerName can reach $($open -join ', '). Don't use it. Remove it with: sbx rm $WorkerName" }
if ($p.GitHub) {
    # A deny left from before the setting was there beats the allow above.
    $gitHub = (Get-CoreSetting)['github']
    $shut = @(@($gitHub['hosts']) + @(if ($p.GitHub.Cli) { $gitHub['cliHosts'] }) | ForEach-Object { ($_ -split ':')[0] } | Where-Object { (Get-NetworkDecision $_ -Sandbox $WorkerName) -ne 'Allowed' })
    if ($shut.Count -gt 0) { throw "$WorkerName can't reach $($shut -join ', '), which the setting github needs: an older rule denies it. Remove the worker with 'sbx rm $WorkerName' and run this again; the project stays." }
}

foreach ($change in Sync-GitHubCredential $p) {
    Write-Host $change.Message
    Write-SecurityRecord $p "github-credential-$($change.Action)" ([ordered]@{ sandbox = $WorkerName; result = $change.Message })
}

# --- Control --------------------------------------------------------------------------------------
if ($existing -notcontains $ControlName) {
    Write-Host "Creating $ControlName"
    $servers = $McpServers.Count -gt 0 ? ($McpServers -join ',') : 'none'
    $hostMounts = @(if ($hostEnvironment) { $hostEnvironment.Mounts | ForEach-Object { "$($_.Source):$($_.Target):ro" } })
    Invoke-Sbx (@('create', $p.Harness.SandboxAgent, $folder.control, "$($folder.requests):/link/requests", "$($folder.results):/link/results:ro", "$($folder.record):/link/record", "${project}:/project:ro") + $hostMounts + @(
        '-t', $p.ControlTag, '--pull', 'never', '--name', $ControlName, '--skills', 'readonly', '--static-mcp', $servers)) | Write-Host
}
$mode = (Invoke-Sbx 'inspect', $ControlName) -join "`n"
if ($mode -notmatch '(?im)MCP mode\W+static\b') { throw "$ControlName is not in static MCP mode, so a session could attach servers. Don't use it. Remove it with: sbx rm $ControlName`n$mode" }
Add-SetupRule $ControlName 'allow' $p.Control.Allow
# The agent sbx creates control with opens hosts of its own, such as github.com and other model providers for opencode. A deny
# beats its allow. An sbx update can change that list, so this looks again on every run.
$unplanned = @(Get-SandboxUnplannedHost -Sandbox $ControlName -Planned $p.Control.Allow)
Add-SetupRule $ControlName 'deny' @($unplanned | Where-Object { -not $_.Covers } | ForEach-Object Host)
$open = @(Get-OpenUnplannedHost -Sandbox $ControlName -Planned $p.Control.Allow)
if ($open.Count -gt 0) { throw "$ControlName can reach $($open -join ', '), which it doesn't need, and setup couldn't close that. Don't use it. 'sbx policy ls $ControlName --wide' shows the rules." }
$shut = @($p.Control.Allow | Where-Object { (Get-NetworkDecision $_ -Sandbox $ControlName) -ne 'Allowed' })
if ($shut.Count -gt 0) { throw "$ControlName can't reach $($shut -join ', '), which it needs: a rule denies it. 'sbx policy ls $ControlName --wide' shows the rules." }
$bridgeCheck, $bridgeAdd = $p.Harness.BridgeCheck, $p.Harness.BridgeAdd
if ($bridgeCheck.Count -gt 0) {
    & sbx --no-input exec $ControlName @bridgeCheck 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Invoke-Sbx (@('exec', $ControlName) + $bridgeAdd) | Write-Host
    }
}

Write-Host @"

Both sandboxes of agent $($p.Name) exist. Next:
  1. Here:                $(Join-Path $PSScriptRoot 'Test-CrystalSandbox.ps1') -ConfigPath "$ConfigPath" -Agent $($p.Name)
  2. When those pass:     sbx run --name $ControlName
"@
if ($p.Harness.SignIn) { Write-Host "`n$($p.Harness.SignIn -f $ControlName)" }
