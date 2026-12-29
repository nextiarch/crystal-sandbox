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

# Reads and checks add-ons, and works out everything an agent's sandboxes are made from: the policy, the instructions, the
# files in control, the hosts and the MCP servers. Nothing here calls sbx or docker, changes anything, or runs an
# add-on's code.
. (Join-Path $PSScriptRoot 'Settings.ps1')
. (Join-Path $PSScriptRoot 'HostEnvironment.ps1')

# The first part of a path that is a link (a symbolic link or a junction), or nothing.
function Get-LinkInPath {
    param([Parameter(Mandatory)][string]$Path)
    for ($part = $Path; $part; $part = [IO.Path]::GetDirectoryName($part)) {
        $item = [IO.Directory]::Exists($part) ? [IO.DirectoryInfo]::new($part) : [IO.FileInfo]::new($part)
        if ($item.LinkTarget) { return $part }
    }
}

function Get-ContentHash {
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Content)
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Content)).ToLowerInvariant()
}

# Text sorted the same way on every computer, whatever its language.
function Get-OrdinalSort {
    param([AllowEmptyCollection()][string[]]$Text = @())
    $sorted = @($Text)
    [array]::Sort($sorted, [StringComparer]::Ordinal)
    $sorted
}

# Reads the add-on in a folder, checks it, and returns what it adds. Every file is read once, here: what is checked,
# shown and installed is this copy, so a file changed in the meantime can't slip past the checks.
#   -Harness  From Get-Harness. It decides which tools an add-on can't allow.
function Get-Addon {
    param([Parameter(Mandatory)][string]$Folder, $Harness = (Get-Harness))
    $Folder = [IO.Path]::GetFullPath($Folder)
    $file = Join-Path $Folder 'addon.json'
    $read = {
        param([string]$Name)
        $path = [IO.Path]::GetFullPath($Name, $Folder)
        $link = Get-LinkInPath $path
        if ($link) { throw (Get-RefusalText $file "$link is a link. An add-on must be reached without links, because its real place is what has to be safe.") }
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw (Get-RefusalText $file "$Name doesn't exist, or isn't a file.") }
        if ([IO.FileInfo]::new($path).Length -gt 1MB) { throw (Get-RefusalText $file "$Name is over 1 MB.") }
        , [IO.File]::ReadAllBytes($path)
    }
    $decode = {
        param([string]$Name, [byte[]]$Content)
        try { [Text.UTF8Encoding]::new($false, $true).GetString($Content).TrimStart([char]0xFEFF) }
        catch { throw (Get-RefusalText $file "$Name isn't UTF-8 text.") }
    }

    $json = & $read 'addon.json'
    $data = ConvertFrom-CheckedJson -File $file -Json (& $decode 'addon.json' $json) -Schema 'addon.schema.json' -Version 1
    $name = $data['name']
    $names = @($data['files'] | Where-Object { $_ })

    $hooks = @(foreach ($eventName in Get-OrdinalSort @(($data['hooks'] ?? @{}).Keys)) {
            $entries = @($data['hooks'][$eventName])
            for ($i = 0; $i -lt $entries.Count; $i++) {
                $key = "hooks.$eventName[$i].run"
                $run = @($entries[$i]['run'])
                if ($run[0] -cnotin 'python3', 'bash', 'sh') { throw (Get-RefusalText $file "$key must start with python3, bash or sh.") }
                # Options that stand alone, then the script. An option that takes a value leaves something that isn't a file.
                $script = 1
                while ($script -lt $run.Count -and $run[$script] -cmatch '^-[A-Za-z]$') { $script++ }
                if ($script -ge $run.Count -or $run[$script] -cnotin $names) {
                    throw (Get-RefusalText $file "$key must name one of files right after the program and its one-letter options.")
                }
                $run[$script] = "/opt/addons/$name/$($run[$script])"
                [pscustomobject]@{ Event = $eventName; Command = $run -join ' '; Timeout = $entries[$i]['timeout'] }
            }
        })

    $rules = @{}
    foreach ($list in 'allow', 'ask', 'deny') { $rules[$list] = @((Get-ConfigNode $data "permissions.$list") | Where-Object { $_ }) }

    $never = (Get-CoreSetting)['controlNever']
    $controlAllow = @($data['controlAllow'] | Where-Object { $_ })
    for ($i = 0; $i -lt $controlAllow.Count; $i++) {
        foreach ($blocked in $never) {
            if (Test-HostDenied $controlAllow[$i] $blocked) {
                throw (Get-RefusalText $file "controlAllow[$i] can't open $($controlAllow[$i]) for control: code can be sent to it or run from it.")
            }
        }
    }

    $tests = @($data['tests'] | Where-Object { $_ })
    for ($i = 0; $i -lt $tests.Count; $i++) {
        # 'sbx exec' would read it as an option of its own.
        if (@($tests[$i]['run'])[0].StartsWith('-')) { throw (Get-RefusalText $file "tests[$i].run can't start with a hyphen.") }
    }

    $files = [ordered]@{}
    foreach ($relative in Get-OrdinalSort $names) { $files[$relative] = & $read $relative }
    $guide = $data['instructions']
    $guideContent = $guide ? (& $read $guide) : [byte[]]@()

    $parts = @("addon.json $(Get-ContentHash $json)") + @($files.Keys | ForEach-Object { "$_ $(Get-ContentHash $files[$_])" })
    if ($guide) { $parts += "instructions $(Get-ContentHash $guideContent)" }

    $addon = [pscustomobject]@{
        Name             = $name
        Description      = $data['description']
        Source           = $file
        McpServers       = @($data['mcpServers'] | Where-Object { $_ })
        Files            = $files
        Hooks            = $hooks
        Allow            = $rules['allow']
        Ask              = $rules['ask']
        Deny             = $rules['deny']
        InstructionsFile = $guide
        Instructions     = $guide ? (& $decode $guide $guideContent).Replace("`r`n", "`n").Trim() : ''
        ControlAllow     = $controlAllow
        WorkerDeny       = @($data['workerDeny'] | Where-Object { $_ })
        Tests            = @($tests | ForEach-Object { [pscustomobject]@{ Name = $_['name']; In = $_['in']; Run = @($_['run']); Expect = $_['expect'] } })
        Hash             = Get-ContentHash ([Text.Encoding]::UTF8.GetBytes($parts -join "`n"))
    }
    Assert-AddonRule $addon @($addon) $Harness
    $addon
}

# Who asks for approval of a tool or denies it: the core, one of these add-ons, or nobody.
function Get-StricterRule {
    param([Parameter(Mandatory)][string]$Tool, [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Among, [Parameter(Mandatory)]$Harness)
    if ($Tool -cin @(Invoke-Harness $Harness 'Get-HarnessStrictTool' @{ Harness = $Harness })) { return 'the core' }
    foreach ($addon in $Among) {
        if ($Tool -cin (@($addon.Ask) + @($addon.Deny))) { return "add-on $($addon.Name)" }
    }
}

# Refuses an add-on that allows a tool which the core or one of the add-ons asks for or denies. The stricter rule would
# win anyway, but whoever wrote the add-on expects something else.
function Assert-AddonRule {
    param([Parameter(Mandatory)]$Addon, [Parameter(Mandatory)][object[]]$Among, [Parameter(Mandatory)]$Harness)
    for ($i = 0; $i -lt $Addon.Allow.Count; $i++) {
        $tool = $Addon.Allow[$i]
        $holder = Get-StricterRule $tool $Among $Harness
        if ($holder) { throw (Get-RefusalText $Addon.Source "permissions.allow[$i] can't allow $tool, because $holder asks for approval or denies it.") }
    }
}

# What an add-on adds, one line each, for the person who must confirm it. The schema refuses control characters, so
# nothing in it can change what the terminal shows.
function Get-AddonSummary {
    param([Parameter(Mandatory)]$Addon)
    "$($Addon.Name): $($Addon.Description)"
    foreach ($hook in $Addon.Hooks) { "  runs in control on $($hook.Event): $($hook.Command)" }
    if ($Addon.InstructionsFile) { "  adds instructions for the harness: $($Addon.InstructionsFile)" }
    foreach ($line in @(
            , @('attaches MCP servers to control', $Addon.McpServers)
            , @('tools that run without asking', $Addon.Allow)
            , @('tools that ask first', $Addon.Ask)
            , @('tools that are blocked', $Addon.Deny)
            , @('hosts opened for control', $Addon.ControlAllow)
            , @('hosts blocked for the worker', $Addon.WorkerDeny))) {
        if (@($line[1]).Count -gt 0) { "  $($line[0]): $($line[1] -join ', ')" }
    }
    foreach ($test in $Addon.Tests) { "  test '$($test.Name)' runs in $($test.In): $($test.Run -join ' ')" }
}

# Everything an agent's sandboxes are made from: the agent from Get-CrystalSandboxSetting with its add-ons read and applied.
# ControlFiles are the files of the control image: their place in the build folder and in control, content and SHA-256.
function Get-AgentPlan {
    param([Parameter(Mandatory)]$Agent, [Parameter(Mandatory)][string]$Repository)
    $link = Get-LinkInPath $Agent.Folder
    if ($link) { throw (Get-RefusalText "Agent $($Agent.Name)" "$link is a link. The agent's folder must be reached without links, because its real place is what has to be safe.") }

    $harness = $Agent.Harness
    $byName = @{}
    foreach ($folder in $Agent.Addons) {
        $addon = Get-Addon $folder $harness
        if ($byName.Contains($addon.Name)) { throw (Get-RefusalText $addon.Source "The name '$($addon.Name)' is already used by $($byName[$addon.Name].Source).") }
        $byName[$addon.Name] = $addon
    }
    $addons = @(Get-OrdinalSort @($byName.Keys) | ForEach-Object { $byName[$_] })
    foreach ($addon in $addons) {
        Assert-AddonRule $addon $addons $harness
        foreach ($denied in $addon.WorkerDeny) {
            foreach ($allowed in $Agent.Worker.Allow) {
                if (Test-HostDenied $allowed $denied) {
                    throw (Get-RefusalText $addon.Source "workerDeny blocks $denied, but the settings give agent $($Agent.Name)'s worker $allowed.")
                }
            }
        }
    }

    $problems = @(for ($i = 0; $i -lt $Agent.AllowTools.Count; $i++) {
            $tool = $Agent.AllowTools[$i]
            $holder = Get-StricterRule $tool $addons $harness
            if ($holder) { "$($Agent.AllowToolsKey)[$i] can't allow $tool, because $holder asks for approval or denies it." }
        })
    if ($problems.Count -gt 0) { throw (Get-RefusalText $Agent.SettingsFile $problems) }

    $guide = [IO.File]::ReadAllText((Join-Path $harness.Folder $harness.Guide)).Replace("`r`n", "`n")
    # What the worker can do with git follows from the setting github.
    $text = @{
        '{{repository}}' = $Agent.GitHub ? 'https://github.com/<owner>/<repo>.git' : '<address of the repository>'
        '{{git}}'        = 'It can use git with the hosts the user has allowed.'
    }
    if ($Agent.GitHub) {
        $text['{{git}}'] = 'It clones, pulls and pushes with git over `github.com`' + ($Agent.GitHub.Cli ?
            '. It also has the GitHub CLI, for pull requests, workflow runs and their logs: use `gh`, and never call the GitHub API directly.' :
            '; the GitHub API (`api.github.com`) is blocked.')
    }
    foreach ($mark in $text.Keys) {
        if ($guide.Split($mark).Count -ne 2) { throw "harnesses/$($harness.Name)/$($harness.Guide) must have $mark once." }
        $guide = $guide.Replace($mark, $text[$mark])
    }
    if ($Agent.ArtifactRepository) { $guide = "$($guide.TrimEnd())`n`n$([IO.File]::ReadAllText((Join-Path $Repository 'packages' 'instructions.md')).Replace("`r`n", "`n"))" }
    foreach ($addon in $addons) {
        if ($addon.Instructions) { $guide = "$($guide.TrimEnd())`n`n## Add-on: $($addon.Name)`n`n$($addon.Instructions)`n" }
    }
    $utf8 = [Text.UTF8Encoding]::new($false)
    $servers = @(@($Agent.Control.McpServers) + @($addons | ForEach-Object { $_.McpServers }) | Select-Object -Unique)
    # Fixed when control is created, and visible in no other file. It is compared like the others, so a change here
    # makes control out of date.
    $madeFrom = (ConvertTo-Json ([ordered]@{
                harness      = $harness.Name
                harnessImage = $Agent.Images['harness']
                control      = $Agent.Images['control']
                mcpServers   = $servers
                dockerfile   = Get-ContentHash ($utf8.GetBytes([IO.File]::ReadAllText((Join-Path $harness.Folder 'Dockerfile')).Replace("`r`n", "`n")))
            })).Replace("`r`n", "`n") + "`n"
    $files = @{
        '/etc/crystal-sandbox/made-from.json'  = $utf8.GetBytes($madeFrom)
        '/opt/worker-bridge/worker-bridge.py' = [IO.File]::ReadAllBytes((Join-Path $Repository 'control' 'worker-bridge.py'))
    }
    foreach ($addon in $addons) {
        foreach ($name in $addon.Files.Keys) { $files["/opt/addons/$($addon.Name)/$name"] = $addon.Files[$name] }
    }
    $hostEnvironment = $null
    if ($Agent.HostEnvironment) {
        $hostEnvironment = Get-HostEnvironmentPlan -HostEnvironment $Agent.HostEnvironment -Harness $harness -SettingsFile $Agent.SettingsFile
        foreach ($name in $hostEnvironment.Files.Keys) { $files[$name] = $hostEnvironment.Files[$name] }
    }
    $own = Invoke-Harness $harness 'Get-HarnessFile' @{ Harness = $harness; Guide = $guide; Addon = $addons; AllowTool = $Agent.AllowTools; RemoteMcpServer = $Agent.RemoteMcpServers; HostEnvironment = $hostEnvironment }
    foreach ($name in $own.Keys) {
        if ($files.Contains($name)) { throw "harnesses/$($harness.Name) can't replace $name, which every control has." }
        $files[$name] = $utf8.GetBytes($own[$name])
    }

    $plan = $Agent.PSObject.Copy()
    $plan.Addons = $addons
    $plan.Control = [pscustomobject]@{
        Name       = $Agent.Control.Name
        McpServers = $servers
        Allow      = @(@($Agent.Control.Allow) + @($addons | ForEach-Object { $_.ControlAllow }) | Select-Object -Unique)
    }
    $plan.Worker = [pscustomobject]@{
        Name          = $Agent.Worker.Name
        MustBeBlocked = $Agent.Worker.MustBeBlocked
        Allow         = $Agent.Worker.Allow
        Deny          = @(@($Agent.Worker.Deny) + @($addons | ForEach-Object { $_.WorkerDeny }) | Select-Object -Unique)
    }
    $plan | Add-Member -NotePropertyMembers ([ordered]@{
            Loader       = $hostEnvironment ? $hostEnvironment.Loader : $null
            LoadCommand  = $hostEnvironment ? $hostEnvironment.LoadCommand : ''
            ControlFiles = @(Get-OrdinalSort @($files.Keys) | ForEach-Object {
                    [pscustomobject]@{ Build = "files$_"; Installed = $_; Content = $files[$_]; Hash = Get-ContentHash $files[$_] }
                })
        })
    $plan
}
