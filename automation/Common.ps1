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

# Shared by the scripts in this folder: the functions that read settings and decide, and those that call sbx and docker.
. (Join-Path $PSScriptRoot 'Plan.ps1')
. (Join-Path $PSScriptRoot 'Platform.ps1')

# Stops when this machine lacks something setup needs, and names all of it. Changes nothing.
function Assert-HostReady {
    foreach ($tool in 'sbx', 'docker') {
        if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw "$tool is not on the PATH." }
    }
    $run = Invoke-WithLimit docker 'version', '--format', '{{.Server.Os}}' -Seconds 60
    $problems = @(Get-PlatformProblem) + @(Get-DockerProblem -Output $run.Output -Answered (-not $run.TimedOut -and $run.ExitCode -eq 0))
    if ($problems.Count -gt 0) { throw "This $((Get-PlatformInfo).Name) machine isn't ready. No sandbox was changed.`n  - $($problems -join "`n  - ")" }
}

# Runs sbx and returns its standard output. Warnings on standard error are shown, never returned as data.
# A non-zero exit code is an error.
function Invoke-Sbx {
    param([Parameter(Mandatory)][string[]]$Arguments)
    $output = [Collections.Generic.List[string]]::new()
    $messages = [Collections.Generic.List[string]]::new()
    & sbx --no-input @Arguments 2>&1 | ForEach-Object {
        if ($_ -is [Management.Automation.ErrorRecord]) { $messages.Add("$_") } else { $output.Add("$_") }
    }
    if ($LASTEXITCODE -ne 0) {
        throw "sbx $($Arguments -join ' ')`nfailed with exit code ${LASTEXITCODE}:`n$(@($messages) + @($output) -join "`n")"
    }
    $messages | ForEach-Object { Write-Host $_ }
    $output
}

# Runs a program and stops it when it takes too long, with everything it started. Standard input gets the text or the
# file given, and then ends, so a program that waits for more input doesn't wait for ever. Returns the output, the exit
# code, and whether the time ran out. The output is standard output, then standard error.
function Invoke-WithLimit {
    param(
        [Parameter(Mandatory)][string]$Program, [Parameter(Mandatory)][string[]]$Arguments, [Parameter(Mandatory)][int]$Seconds,
        [string]$InputText = '', [string]$InputPath
    )
    $start = [Diagnostics.ProcessStartInfo]::new(@(Get-Command $Program -CommandType Application -ErrorAction Stop)[0].Source)
    foreach ($argument in $Arguments) { $start.ArgumentList.Add($argument) }
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $start.RedirectStandardOutput = $start.RedirectStandardError = $true
    $streams = [IO.MemoryStream]::new(), [IO.MemoryStream]::new()
    $source = $InputPath ? [IO.File]::OpenRead($InputPath) : [IO.MemoryStream]::new([Text.UTF8Encoding]::new($false).GetBytes($InputText))
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $process = [Diagnostics.Process]::Start($start)
    try {
        $reads = $process.StandardOutput.BaseStream.CopyToAsync($streams[0]), $process.StandardError.BaseStream.CopyToAsync($streams[1])
        $write = $source.CopyToAsync($process.StandardInput.BaseStream)
        $open = $true
        while (-not $process.WaitForExit(100) -and $clock.Elapsed.TotalSeconds -lt $Seconds) {
            # A program that ends without reading its input breaks the pipe. That is no error here; its exit code tells.
            if ($open -and $write.IsCompleted) { $open = $false; try { $process.StandardInput.Close() } catch [IO.IOException] { Write-Debug "$_" } }
        }
        $late = -not $process.HasExited
        if ($late) { $process.Kill($true); $process.WaitForExit(5000) | Out-Null }
        # Something the program left running can hold its output open, so this doesn't wait for the end of it for long.
        [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]$reads, 3000) | Out-Null
        $text = @($streams | ForEach-Object { [Text.Encoding]::UTF8.GetString($_.ToArray()).Replace("`r`n", "`n").TrimEnd("`n") } | Where-Object { $_ }) -join "`n"
        [pscustomobject]@{ Output = $text; ExitCode = $late ? $null : $process.ExitCode; TimedOut = $late }
    }
    finally { $source.Dispose(); $process.Dispose() }
}

# 'Allowed' or 'Blocked'. The output format isn't documented beyond those words, so anything that isn't
# clearly one of them is an error, never a pass.
function Get-NetworkDecision {
    param([Parameter(Mandatory)][string]$Target, [string]$Sandbox)
    $arguments = @('--no-input', 'policy', 'check', 'network')
    if ($Sandbox) { $arguments += '--sandbox', $Sandbox }
    $run = Invoke-WithLimit sbx ($arguments + $Target) -Seconds 60
    if ($run.TimedOut) { throw "sbx didn't say within 60 s whether $Target is allowed." }
    $text = $run.Output
    $blocked = $text -match '(?i)\b(denied|blocked|not allowed|approval required)\b'
    $allowed = ($text -replace '(?i)not allowed', '') -match '(?i)\ballowed\b'
    if ($blocked -eq $allowed) { throw "Can't tell whether $Target is allowed. sbx said:`n$text" }
    if ($blocked) { 'Blocked' } else { 'Allowed' }
}

# Adds the network rules a sandbox doesn't have yet and returns those. An empty list adds nothing.
function Add-NetworkRule {
    param([Parameter(Mandatory)][string]$Sandbox, [Parameter(Mandatory)][ValidateSet('allow', 'deny')][string]$Decision, [AllowEmptyCollection()][string[]]$Hosts = @())
    if ($Hosts.Count -eq 0) { return }
    $present = (Invoke-Sbx 'policy', 'ls', $Sandbox, '--wide', '--decision', $Decision) -join ' ' -split '[\s,]+'
    $missing = @($Hosts | Where-Object { $_ -notin $present })
    if ($missing.Count -gt 0) { Invoke-Sbx 'policy', $Decision, 'network', '--sandbox', $Sandbox, ($missing -join ',') | Out-Host }
    $missing
}

# The network rules a person or setup added for one sandbox, one object for each host: Id, Decision and Host. Rules that sbx, a kit
# or an approval made aren't among them. The format is what sbx 0.57 prints; a rule this can't read is an error, because it could
# be one that stays open.
function Get-SandboxAddedRule {
    param([Parameter(Mandatory)][string]$Sandbox)
    $text = (Invoke-Sbx 'policy', 'ls', $Sandbox, '--type', 'network', '--json') -join "`n"
    try { $data = ConvertFrom-Json $text -AsHashtable } catch { throw "Can't read the network rules of ${Sandbox}: 'sbx policy ls --json' printed no JSON." }
    if ($data -isnot [Collections.IDictionary] -or -not $data.Contains('rules')) { throw "Can't read the network rules of ${Sandbox}: 'sbx policy ls --json' printed no list of rules." }
    foreach ($rule in $data['rules']) {
        if (-not $rule.Contains('scope')) { throw "Can't read the network rules of ${Sandbox}: a rule has no 'scope'." }
        # The global rules are listed too. The default one, which denies everything, has no provenance.
        if ($rule['scope'] -cne "sandbox:$Sandbox") { continue }
        foreach ($key in 'id', 'decision', 'resources', 'provenance') {
            if (-not $rule.Contains($key)) { throw "Can't read the network rules of ${Sandbox}: a rule has no '$key'." }
        }
        if ($rule['provenance']['created_via'] -cne 'added') { continue }
        foreach ($name in $rule['resources']) { [pscustomobject]@{ Id = $rule['id']; Decision = $rule['decision']; Host = $name } }
    }
}

# Removes the allow rules of a sandbox for these hosts and returns the hosts. Looks again afterwards, and throws unless exactly
# those allow rules are gone.
function Close-NetworkHost {
    param([Parameter(Mandatory)][string]$Sandbox, [AllowEmptyCollection()][string[]]$Hosts = @())
    if ($Hosts.Count -eq 0) { return }
    $describe = { param($Rule) "$($Rule.Decision) $($Rule.Host)" }
    $before = @(Get-SandboxAddedRule $Sandbox)
    $remove = @($before | Where-Object { $_.Decision -ceq 'allow' -and $_.Host -cin $Hosts })
    if ($remove.Count -eq 0) { return }
    foreach ($group in $remove | Group-Object Id) {
        # A rule that only holds hosts to remove goes by its ID. sbx removes such a rule with --resource too, but then ends with
        # 'remove-resource: not found'. A rule that also holds a host to keep loses only the named ones.
        $whole = @($before | Where-Object Id -CEQ $group.Name).Count -eq $group.Count
        $names = @(if (-not $whole) { '--resource', ($group.Group.Host -join ',') })
        Invoke-Sbx (@('policy', 'rm', 'network', '--sandbox', $Sandbox, '--id', $group.Name) + $names + '--force') | Out-Host
    }
    $want = @($before | Where-Object { $_ -notin $remove } | ForEach-Object { & $describe $_ } | Sort-Object -Unique)
    $have = @(Get-SandboxAddedRule $Sandbox | ForEach-Object { & $describe $_ } | Sort-Object -Unique)
    $wrong = @(Compare-Object $want $have -CaseSensitive | ForEach-Object { ($_.SideIndicator -eq '<=') ? "missing: $($_.InputObject)" : "still there: $($_.InputObject)" })
    if ($wrong.Count -gt 0) { throw "Removing old network rules of $Sandbox didn't work as planned ($($wrong -join '; ')). Don't use it until 'sbx policy ls $Sandbox --wide' shows the rules you want." }
    $remove.Host | Select-Object -Unique
}

# The hosts a sandbox may reach without being in Planned, from any rule: the agent sbx creates it with brings its own.
function Get-SandboxUnplannedHost {
    param([Parameter(Mandatory)][string]$Sandbox, [Parameter(Mandatory)][string[]]$Planned)
    $lines = @(Invoke-Sbx 'policy', 'ls', $Sandbox, '--wide', '--type', 'network', '--decision', 'allow')
    Get-UnplannedHost -Allowed @(Read-PolicyHost $lines) -Planned $Planned
}

# Those of them that are open. A denied host stays in the list of allowed ones, so each is asked about. For a wildcard, a name
# below it is. A rule that can't be asked about counts as open.
function Get-OpenUnplannedHost {
    param([Parameter(Mandatory)][string]$Sandbox, [Parameter(Mandatory)][string[]]$Planned)
    foreach ($item in Get-SandboxUnplannedHost -Sandbox $Sandbox -Planned $Planned) {
        $target = $item.Host -creplace '^\*\*?\.', 'crystal-sandbox-test.'
        if ($item.Covers -or $target -match '[*/]' -or (Get-NetworkDecision $target -Sandbox $Sandbox) -ne 'Blocked') { $item.Host }
    }
}

# Whether gh on this machine is signed in to GitHub. Never shows the token.
function Test-HostGitHubLogin {
    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { return $false }
    & gh auth token 2>&1 | Out-Null
    $LASTEXITCODE -eq 0
}

# Whether a sandbox has a GitHub secret of its own. One that all sandboxes share doesn't count.
function Test-GitHubSecret {
    param([Parameter(Mandatory)][string]$Sandbox)
    @(Invoke-Sbx 'secret', 'ls', '--sandbox', $Sandbox, '--service', 'github', '-q' | Where-Object { $_.Trim() }).Count -gt 0
}

# Makes the GitHub secret of the worker what the settings say, and returns what was done, or what the user should know, as Action
# and Message. The secret is on this machine, and the sbx proxy adds it to requests, so it never enters the sandbox. A secret
# that all sandboxes share is never changed.
#   host-gh  stores the token of gh on this machine, unless the worker has a secret. No signed-in gh is no error
#   own      keeps the user's secret
#   none     removes the worker's secret, and so does a worker without the setting github
function Sync-GitHubCredential {
    param([Parameter(Mandatory)]$Plan)
    $name = $Plan.Worker.Name
    $say = { param($Action, $Message) [pscustomobject]@{ Action = $Action; Message = $Message } }
    $credential = $Plan.GitHub ? $Plan.GitHub.Credential : 'none'
    if ($credential -cnotin 'host-gh', 'own', 'none') { throw "Can't tell what the credential '$credential' means." }
    $present = Test-GitHubSecret $name
    if ($credential -ceq 'none') {
        if ($present) {
            Invoke-Sbx 'secret', 'rm', 'github', '--sandbox', $name, '--force' | Out-Host
            if (Test-GitHubSecret $name) { throw "sbx still has a GitHub secret for $name, which the settings don't give it. Remove it with: sbx secret rm github --sandbox $name" }
            & $say 'removed' "Removed the GitHub secret of $name, because the settings give it none. To keep one you store yourself, set github.credential to own."
        }
        if (@(Invoke-Sbx 'secret', 'ls', '--global', '--service', 'github', '-q' | Where-Object { $_.Trim() }).Count -gt 0) {
            & $say 'shared' "All sandboxes share a GitHub secret, so $name can still use that one. Setup doesn't change it. Remove it for every sandbox with: sbx secret rm github"
        }
        return
    }
    if ($present) { return & $say 'kept' "The GitHub secret that sbx holds for $name stays as it is." }
    if ($credential -ceq 'own') { return & $say 'missing' "The settings say that you store the GitHub secret of $name yourself, and it has none. Set one with: sbx secret set github --sandbox $name" }
    if (-not (Test-HostGitHubLogin)) {
        return & $say 'missing' "No GitHub secret was stored for $name, because gh isn't installed or signed in on this machine. Run 'gh auth login' and this again, or set one with: sbx secret set github --sandbox $name"
    }
    & gh auth token | & sbx --no-input secret set github --sandbox $name | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "sbx did not store the GitHub secret for $name." }
    & $say 'stored' "Stored a GitHub secret for $name in sbx on this machine. The proxy adds it to requests to GitHub, and the sandbox never holds it."
}

# The image reference with the digest its tag has in the registry now. One that already has a digest stays as it is.
function Resolve-ImageDigest {
    param([Parameter(Mandatory)][string]$Image)
    if ($Image.Contains('@')) { return $Image }
    $digest = "$(& docker buildx imagetools inspect $Image --format '{{.Manifest.Digest}}')".Trim()
    if ($LASTEXITCODE -ne 0 -or $digest -cnotmatch '^sha256:[a-f0-9]{64}$') { throw "The registry gave no digest for $Image. docker's messages are above." }
    "$Image@$digest"
}

# Puts the image the connection tests use into the worker's Docker, as crystal-sandbox-probe. It is sent from the host, so
# the tests don't depend on the worker being allowed a registry.
function Send-ProbeImage {
    param([Parameter(Mandatory)][string]$Image, [Parameter(Mandatory)][string]$Sandbox, [Parameter(Mandatory)][string]$TempFolder)
    & docker pull -q $Image | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "$Image could not be pulled." }
    & docker tag $Image crystal-sandbox-probe
    if ($LASTEXITCODE -ne 0) { throw "$Image could not be tagged." }
    Initialize-PlatformFolder $TempFolder
    $tar = Join-Path $TempFolder "probe-image-$([guid]::NewGuid()).tar"
    try {
        & docker save crystal-sandbox-probe -o $tar
        if ($LASTEXITCODE -ne 0) { throw "$Image could not be saved." }
        $run = Invoke-WithLimit sbx '--no-input', 'exec', '-i', $Sandbox, 'docker', 'load' -Seconds 180 -InputPath $tar
        $run.Output | Out-Host
        if ($run.TimedOut) { throw "loading $Image in $Sandbox didn't end within 180 s." }
        if ($run.ExitCode -ne 0) { throw "$Image could not be loaded in $Sandbox." }
    }
    finally { Remove-Item -LiteralPath $tar -Force -ErrorAction SilentlyContinue }
}

# Builds an image from a folder and loads it into sbx's own image store, where 'sbx create -t' looks.
function Publish-Image {
    param([Parameter(Mandatory)][string]$Image, [Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)][string]$TempFolder, [hashtable]$BuildArgument = @{})
    $build = @($BuildArgument.Keys | ForEach-Object { '--build-arg', "$_=$($BuildArgument[$_])" })
    & docker build @build -t $Image $Folder | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "$Image did not build." }
    Initialize-PlatformFolder $TempFolder
    $tar = Join-Path $TempFolder "sbx-image-$([guid]::NewGuid()).tar"
    try {
        & docker save $Image -o $tar
        if ($LASTEXITCODE -ne 0) { throw "$Image could not be saved." }
        Invoke-Sbx 'template', 'load', $tar | Out-Host
    }
    finally { Remove-Item -LiteralPath $tar -Force -ErrorAction SilentlyContinue }
}
