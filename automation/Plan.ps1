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

# One description of an agent for every script, and the decisions setup makes from it. Nothing here calls sbx or docker.
. (Join-Path $PSScriptRoot 'Addons.ps1')

# Where things are on this host, for all agents: enough for the scripts that don't build anything.
#   -Repository  As for Get-CrystalSandboxSetting.
function Get-HostLayout {
    param([Parameter(Mandatory)][string]$ConfigPath, [string]$Repository)
    $setting = Get-CrystalSandboxSetting -Path $ConfigPath -Repository $Repository
    $agents = @($setting.Agents)
    [pscustomobject]@{
        Scripts      = $setting.Host.Scripts
        Logs         = $setting.Host.Logs
        AgentFolders = @($agents.Folder)
        Sandboxes    = @($agents | ForEach-Object { $_.Control.Name, $_.Worker.Name })
    }
}

# Everything the scripts need to know about one agent.
#   -Name  The agent. Empty: the only one, or an error when there are several.
function Get-SetupPlan {
    param([Parameter(Mandatory)][string]$ConfigPath, [Parameter(Mandatory)][string]$Repository, [string]$Name)
    $setting = Get-CrystalSandboxSetting -Path $ConfigPath -Repository $Repository
    $plan = Get-AgentPlan -Agent (Select-CrystalSandboxAgent $setting $Name) -Repository $Repository
    $state = Join-Path $setting.Host.Logs 'state' $plan.Name
    $plan | Add-Member -NotePropertyMembers ([ordered]@{
            SshAgentForwardingOff = $setting.SshAgentForwardingOff
            UnusedImages = $setting.UnusedImages
            ControlTag   = "crystal-sandbox-$($plan.Name)-control:1"
            Logs         = $setting.Host.Logs
            State        = $state
            Temp         = Join-Path $setting.Host.Logs 'temp'
            KitFolder    = Join-Path $state 'worker'
        })
    $plan
}

# The files of the worker's kit. sbx builds the kit when it creates the sandbox.
#   -Image  What to build on: the plan's worker image, usually with the digest its tag has now.
function Get-WorkerKitFile {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][string]$Repository, [Parameter(Mandatory)][string]$Image)
    $utf8 = [Text.UTF8Encoding]::new($false)
    $lines = @{ 'FROM .*' = "FROM $Image" }
    # npm, pip, uv and Install-PSResource then look in /packages and nowhere else. worker.dockerfile does it for the last one.
    if ($Plan.ArtifactRepository) {
        $lines['ENV CRYSTAL_SANDBOX_PACKAGES=off'] = 'ENV CRYSTAL_SANDBOX_PACKAGES=on npm_config_registry=http://127.0.0.1:4873/ npm_config_audit=false PIP_NO_INDEX=1 PIP_FIND_LINKS=/packages/pypi UV_NO_INDEX=1 UV_FIND_LINKS=/packages/pypi'
    }
    $packages = @($Plan.Packages)
    if ($Plan.GitHub -and $Plan.GitHub.Cli) { $packages += 'gh' }
    $packages = @(Get-OrdinalSort @($packages | Select-Object -Unique))
    # Names the image by its tag: a newer digest alone doesn't make a worker out of date, as for control.
    $madeFrom = [ordered]@{ image = $Plan.Images['worker']; packages = $packages; artifactRepository = [bool]$Plan.ArtifactRepository }
    foreach ($name in 'worker.yaml', 'worker.dockerfile', 'worker-runner.py', 'package-registry.py') {
        $text = [IO.File]::ReadAllText((Join-Path $Repository 'worker' $name)).Replace("`r`n", "`n")
        $madeFrom[$name] = Get-ContentHash $utf8.GetBytes($text)
        if ($name -eq 'worker.dockerfile') {
            foreach ($pattern in $lines.Keys) {
                $found = [regex]::Matches($text, "(?m)^$pattern$")
                if ($found.Count -ne 1) { throw "worker.dockerfile must have exactly one line '$pattern'; it has $($found.Count)." }
                $text = $text.Remove($found[0].Index, $found[0].Length).Insert($found[0].Index, $lines[$pattern])
            }
        }
        [pscustomobject]@{ Build = $name; Content = $utf8.GetBytes($text) }
    }
    [pscustomobject]@{ Build = 'packages.txt'; Content = $utf8.GetBytes(-join @($packages | ForEach-Object { "$_`n" })) }
    $content = $utf8.GetBytes((ConvertTo-Json $madeFrom).Replace("`r`n", "`n") + "`n")
    [pscustomobject]@{ Build = 'made-from.json'; Installed = '/etc/crystal-sandbox/made-from.json'; Content = $content; Hash = Get-ContentHash $content }
}

# Why the worker has to be made again, or nothing. Compares the record in it with the plan, from the output of
# Get-HashScript. Code in the worker can change that record, so this finds outdated workers, not harmful ones: the
# network rules and the acceptance tests are what limit a worker.
function Get-WorkerDifference {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][string]$Repository, [Parameter(Mandatory)][AllowEmptyString()][string]$Output)
    $record = @(Get-WorkerKitFile -Plan $Plan -Repository $Repository -Image $Plan.Images['worker'] | Where-Object Build -EQ 'made-from.json')
    if (-not (Get-OutdatedFile $record $Output)) { return }
    'its image, packages or kit files differ from the settings and files here'
}

# Writes files to a folder, each at its Build path.
function Export-PlanFile {
    param([Parameter(Mandatory)][object[]]$File, [Parameter(Mandatory)][string]$Folder)
    $Folder = [IO.Path]::GetFullPath($Folder)
    foreach ($item in $File) {
        $path = [IO.Path]::GetFullPath($item.Build, $Folder)
        if (-not (Test-Inside $path $Folder)) { throw "$($item.Build) would be written outside $Folder." }
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path)) | Out-Null
        [IO.File]::WriteAllBytes($path, $item.Content)
    }
}

# Prints the SHA-256 of each path it is given, or 'missing', and then 'end'. No double quotes: their passing to native
# programs differs between PowerShell versions. The paths come from the plan and hold no spaces.
function Get-HashScript { 'for f in $*; do if test -r $f; then sha256sum $f; else echo missing $f; fi; done; echo end' }

# The files in control that differ from the plan, from the output of Get-HashScript. Output that is cut short is an
# error, so a sandbox that can't be read is never taken for an outdated one.
function Get-OutdatedFile {
    param([Parameter(Mandatory)][object[]]$File, [Parameter(Mandatory)][AllowEmptyString()][string]$Output)
    $lines = @($Output -split '\r?\n' | ForEach-Object Trim | Where-Object { $_ })
    if ($lines.Count -eq 0 -or $lines[-1] -cne 'end') { throw "The files in control couldn't be read:`n$Output" }
    foreach ($item in $File) {
        $line = @($lines | Where-Object { $_ -cmatch "\s\*?$([regex]::Escape($item.Installed))$" })
        if ($line.Count -ne 1) { throw "sha256sum gave $($line.Count) answers for $($item.Installed):`n$Output" }
        if (($line[0] -split '\s+')[0] -cne $item.Hash) { $item.Installed }
    }
}

# Stops where a company manages Docker Sandboxes, or Docker can't tell which one does: local allow rules have no effect
# there, and a reset would remove rules without replacing them. 'sbx policy ls' prints a Governance line only then
# (docs.docker.com/ai-governance/local/inspect/).
function Assert-NotGoverned {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$PolicyList)
    $line = [regex]::Match($PolicyList, '(?im)^.*\bGovernance:.*$')
    if ($line.Success) { throw "Managed machines aren't supported yet. sbx says '$($line.Value.Trim())'. Nothing was changed." }
}

# What is wrong with Docker on this machine, or nothing.
#   -Output    What 'docker version' gave for the server's operating system.
#   -Answered  Whether it ended without an error.
function Get-DockerProblem {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Output, [Parameter(Mandatory)][bool]$Answered)
    if (-not $Answered) { "Docker doesn't answer. Start it and wait until it is ready. docker said: $($Output.Trim())" }
    elseif ($Output -notmatch '(?m)^linux\s*$') { "Docker has to run Linux containers. docker said its server runs on: $($Output.Trim())" }
}

# What to tell the user when all sandboxes share a GitHub secret, or nothing. It is their choice, so it stops nothing.
function Get-SharedSecretNote {
    param([Parameter(Mandatory)][bool]$Shared)
    if ($Shared) { "All sandboxes share a GitHub secret, so code in every worker can use it. A sandbox with a secret of its own uses that one instead." }
}

# What to tell the user about remote MCP servers whose host control's network doesn't open, or nothing. The setting names them for
# the policy only: connectors of claude.ai go through Anthropic's proxy and need no host of their own.
#   -Server  The addresses in remoteMcpServers.
#   -Allow   The hosts control may reach, with or without a port.
function Get-RemoteMcpNote {
    param([AllowEmptyCollection()][string[]]$Server = @(), [AllowEmptyCollection()][string[]]$Allow = @())
    $closed = @($Server | ForEach-Object { $address = [uri]$_; "$($address.Host):$($address.Port)" } | Select-Object -Unique |
            Where-Object { $_ -cnotin $Allow -and ($_ -split ':')[0] -cnotin $Allow })
    if ($closed.Count -gt 0) {
        "Control's network doesn't open $($closed -join ', '). Connectors of claude.ai work without that. A server that control contacts itself, such as one of a synced plugin, needs its host in controlAllow of an add-on."
    }
}

# What the installer is about to change for every sandbox on the machine, one line each, for the person who must confirm it.
#   -ForwardingOff  Whether the settings want SSH agent forwarding off.
#   -Forwarding     What sbx says about it now.
#   -Policy         'Locked', 'Open' or 'Unknown'.
function Get-HostChange {
    param([Parameter(Mandatory)][bool]$ForwardingOff, [Parameter(Mandatory)][AllowEmptyString()][string]$Forwarding, [Parameter(Mandatory)][ValidateSet('Locked', 'Open', 'Unknown')][string]$Policy)
    if ($ForwardingOff -and $Forwarding -ne 'false') { 'Turn SSH agent forwarding off and restart the sbx daemon, which stops every running sandbox.' }
    if ($Policy -eq 'Open') { 'Delete all network rules, after saving a list of them, and choose Locked Down. This stops every running sandbox.' }
    if ($Policy -eq 'Unknown') { 'Choose the Locked Down network preset.' }
}

# What the agent brings that runs in control or changes what it may do: its add-ons, and a loader of the user's own.
# An add-on's name has no space, so none can be taken for the loader.
function Get-AddedCode {
    param([Parameter(Mandatory)]$Plan)
    foreach ($addon in $Plan.Addons) {
        [pscustomobject]@{ Name = $addon.Name; Title = "Add-on $($addon.Name)"; Source = $addon.Source; Hash = $addon.Hash; Summary = @(Get-AddonSummary $addon) }
    }
    if ($Plan.Loader) {
        [pscustomobject]@{
            Name = 'hostEnvironment loader'; Title = 'The loader of hostEnvironment'; Source = $Plan.Loader.Source; Hash = $Plan.Loader.Hash
            Summary = @("runs in control before $($Plan.Harness.Title) starts, and on each of its events that can carry a hook")
        }
    }
}

# What someone has to confirm: what isn't the same as when it was confirmed last time.
function Get-AddonToConfirm {
    param([Parameter(Mandatory)]$Plan)
    $accepted = Get-AcceptedAddon $Plan
    foreach ($item in Get-AddedCode $Plan) {
        if (-not $accepted.Contains($item.Name)) { $item | Add-Member -NotePropertyName State -NotePropertyValue 'new' -PassThru }
        elseif ($accepted[$item.Name] -cne $item.Hash) { $item | Add-Member -NotePropertyName State -NotePropertyValue 'changed' -PassThru }
    }
}

# Name and hash of everything confirmed for the agent. A file that can't be read confirms nothing.
function Get-AcceptedAddon {
    param([Parameter(Mandatory)]$Plan)
    $file = Join-Path $Plan.State 'accepted-addons.json'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return @{} }
    try { $data = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json -AsHashtable } catch { return @{} }
    ($data -is [Collections.IDictionary]) ? $data : @{}
}

function Save-AcceptedAddon {
    param([Parameter(Mandatory)]$Plan)
    $accepted = [ordered]@{}
    foreach ($item in Get-AddedCode $Plan) { $accepted[$item.Name] = $item.Hash }
    [IO.Directory]::CreateDirectory($Plan.State) | Out-Null
    ConvertTo-Json $accepted | Set-Content -LiteralPath (Join-Path $Plan.State 'accepted-addons.json')
}

# The hosts that setup itself has opened for the worker since it last made one, from the security record. A rule that a person
# added isn't in there. A line that can't be read is an error, because a host it named would stay open without a word.
function Get-RecordedAllow {
    param([Parameter(Mandatory)]$Plan)
    $file = Join-Path $Plan.Logs 'crystal-sandbox-security.jsonl'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return }
    $hosts = [Collections.Generic.List[string]]::new()
    $number = 0
    foreach ($line in Get-Content -LiteralPath $file) {
        $number++
        if (-not $line.Trim()) { continue }
        try { $record = ConvertFrom-Json $line -AsHashtable } catch { throw "Line $number of $file isn't JSON, so setup can't tell which network rules it added. Correct or remove that line." }
        if ($record['agent'] -cne $Plan.Name) { continue }
        if ($record['action'] -ceq 'worker-kit-made') { $hosts.Clear(); continue }
        if ($record['sandbox'] -cne $Plan.Worker.Name -or $record['decision'] -cne 'allow') { continue }
        switch -CaseSensitive ($record['action']) {
            'network-rules-added' { foreach ($name in $record['hosts']) { if (-not $hosts.Contains($name)) { $hosts.Add($name) } } }
            'network-rules-removed' { foreach ($name in $record['hosts']) { $hosts.Remove($name) | Out-Null } }
        }
    }
    $hosts
}

# Adds one line of JSON to the security record in the log folder. Never pass a credential or a command's output.
function Write-SecurityRecord {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][string]$Action, [Collections.IDictionary]$Data = @{})
    $record = [ordered]@{ time = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); agent = $Plan.Name; action = $Action }
    foreach ($key in $Data.Keys) { $record[$key] = $Data[$key] }
    [IO.Directory]::CreateDirectory($Plan.Logs) | Out-Null
    Add-Content -LiteralPath (Join-Path $Plan.Logs 'crystal-sandbox-security.jsonl') -Value (ConvertTo-Json $record -Compress -Depth 5)
}
