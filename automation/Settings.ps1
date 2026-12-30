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

# Reads and checks a settings file, and works out what each agent gets from it. Nothing here calls sbx or
# docker. Initialize-SettingFile is the only function that writes.
. (Join-Path $PSScriptRoot 'Config.ps1')
. (Join-Path $PSScriptRoot 'Input.ps1')
. (Join-Path $PSScriptRoot 'Harness.ps1')

# What the core fixes for every agent.
function Get-CoreSetting { Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot 'core.psd1') }

# Makes automation/settings.local.json from the example when it doesn't exist, and returns whether it did. Only that file: a
# mistyped -ConfigPath must stay an error, because the installer goes on to change settings of the whole machine.
#   -Name  The agent's name. Empty: the example's.
function Initialize-SettingFile {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Repository, [string]$Name)
    $folder = [IO.Path]::GetFullPath((Join-Path $Repository 'automation'))
    if ($Path -ne (Join-Path $folder 'settings.local.json') -or (Test-Path -LiteralPath $Path)) { return $false }
    $text = Get-Content -LiteralPath (Join-Path $folder 'settings.example.json') -Raw
    if ($Name) { $text = $text.Replace('"name": "example"', '"name": ' + (ConvertTo-Json $Name)) }
    [IO.File]::WriteAllText($Path, $text)
    # A name that isn't accepted must not leave a file that stops the next run.
    try { Get-CrystalSandboxSetting -Path $Path -Repository $Repository | Out-Null }
    catch { Remove-Item -LiteralPath $Path; throw }
    $true
}

# Reads a settings file and returns its folders and agents, with the defaults and the core's lists
# applied. Throws one message that names every problem in the form of the file or, when that is right, every problem in its
# values. Never prints a value that looks like a credential.
#   -Repository  The folder above automation that the scripts run from. Relative add-on folders are relative to it. Empty:
#                host.scripts, for a script that only copies the files there.
function Get-CrystalSandboxSetting {
    param([Parameter(Mandatory)][string]$Path, [string]$Repository)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw (Get-RefusalText $Path "The settings file doesn't exist.") }
    $data = ConvertFrom-CheckedJson -File $Path -Json "$(Get-Content -LiteralPath $Path -Raw)" -Schema 'settings.schema.json' -Version 1

    # What is wrong with the values, each problem once. A check that needs a value with a problem is left out.
    $problems = [Collections.Generic.List[string]]::new()
    $refuse = { param([string]$Problem) if (-not $problems.Contains($Problem)) { $problems.Add($Problem) } }

    # Folders. Nothing comes back for one with a problem.
    $expand = {
        param([string]$Key, [string]$Value)
        try { Expand-ConfigValue $Value } catch { & $refuse "${Key}: $_" }
    }
    $fullPath = {
        param([string]$Key, [string]$Value)
        $folder = & $expand $Key $Value
        if (-not $folder) { return }
        if ([IO.Path]::IsPathFullyQualified($folder)) { [IO.Path]::GetFullPath($folder) } else { & $refuse "$Key must be a full path." }
    }
    $hostFolders = @{}
    foreach ($key in 'root', 'scripts', 'logs') {
        $hostFolders[$key] = & $fullPath "host.$key" $data['host'][$key]
    }
    $Repository = $Repository ? [IO.Path]::GetFullPath($Repository) : $hostFolders['scripts']
    $addonFolder = {
        param([string]$Key, [string]$Value)
        $folder = & $expand $Key $Value
        if ($folder -and ($Repository -or [IO.Path]::IsPathFullyQualified($folder))) { $Repository ? [IO.Path]::GetFullPath($folder, $Repository) : [IO.Path]::GetFullPath($folder) }
    }
    $addons = [Collections.Generic.List[string]]::new()
    $named = @($data['addons'] | Where-Object { $_ })
    for ($i = 0; $i -lt $named.Count; $i++) {
        $folder = & $addonFolder "addons[$i]" $named[$i]
        if (-not $folder) { continue }
        if ($folder -in $addons) { & $refuse "addons[$i] is already in the list." } else { $addons.Add($folder) }
    }

    $core = Get-CoreSetting
    # Every image by name: the core's, then the settings', which can replace those.
    $images = @{}
    foreach ($key in $core['images'].Keys) { $images[$key] = $core['images'][$key] }
    $known = @(Get-HarnessName)
    foreach ($key in $known) { $images[$key] = (Get-Harness $key).Image }
    $ownImages = $data['images'] ?? @{}
    foreach ($key in $ownImages.Keys) { $images[$key] = $ownImages[$key] }
    $usedImages = @{}

    $defaults = $data['defaults'] ?? @{}
    $harnesses = @{}
    for ($p = 0; $p -lt @($data['agents']).Count; $p++) {
        $entry = @($data['agents'])[$p]
        $chosen = $entry['harness'] ?? $defaults['harness'] ?? 'claude'
        if ($chosen -cin $known) { $harnesses[$p] = Get-Harness $chosen }
        else { & $refuse "$($entry.Contains('harness') ? "agents[$p]" : 'defaults').harness isn't a known harness. Known: $($known -join ', ')." }
    }

    # An agent's folder is mounted into its sandboxes, so nothing that setup reads or writes may be in it. That covers the
    # add-ons of every agent, and this file: a worker must not be able to change what another agent gets.
    # The same goes for the user's own harness settings, which bring hooks, and for a loader of the user's own.
    $hostEnvironments = @{}
    for ($p = 0; $p -lt @($data['agents']).Count; $p++) {
        $own = @($data['agents'])[$p]['hostEnvironment']
        if (-not $own -or -not $harnesses[$p]) { continue }
        if (-not $harnesses[$p].HasLoader) {
            & $refuse "agents[$p].hostEnvironment can't be used with the harness $($harnesses[$p].Name), which has no way to load your own settings yet."
            continue
        }
        $folder = & $fullPath "agents[$p].hostEnvironment.folder" $own['folder']
        $share = @(($own.Contains('share') ? $own['share'] : $harnesses[$p].Share) | Where-Object { $_ })
        foreach ($name in $share) {
            $around = @($share | Where-Object { $name.StartsWith("$_/", [StringComparison]::OrdinalIgnoreCase) })
            if ($around.Count -gt 0) { & $refuse "agents[$p].hostEnvironment.share has $name, which $($around[0]) already covers." }
        }
        $loader = $own.Contains('loader') ? (& $fullPath "agents[$p].hostEnvironment.loader" $own['loader']) : $null
        $hostEnvironments[$p] = [pscustomobject]@{ Folder = $folder; Share = $share; Loader = $loader; LoaderKey = "agents[$p].hostEnvironment.loader" }
    }
    # Where packages come from: a Nexus that setup runs, which serves what allow names, or a repository of the user's own.
    $artifactRepository = $null
    if ($data.Contains('artifactRepository')) {
        $own = $data['artifactRepository']
        if ($own.Contains('allow') -eq $own.Contains('addresses')) { & $refuse 'artifactRepository needs either allow, for the Nexus that setup runs, or addresses, for a repository of your own.' }
        else {
            $base = $core['artifactRepository']
            $inside = "http://$($base['container']):8081"
            $managed = $own.Contains('allow')
            $artifactRepository = [pscustomobject]@{
                Managed     = $managed
                Allow       = @{ npm = @($own['allow']?['npm'] | Where-Object { $_ }); pypi = @($own['allow']?['pypi'] | Where-Object { $_ }); powershell = @($own['allow']?['powershell'] | Where-Object { $_ }); docker = @($own['allow']?['docker'] | Where-Object { $_ }) }
                Addresses   = $managed ? @{ npm = "$inside/repository/crystal-sandbox-npm"; pypi = "$inside/repository/crystal-sandbox-pypi/simple"; powershell = "$inside/repository/crystal-sandbox-powershell"; docker = "$inside/crystal-sandbox-docker" } : $own['addresses']
                Host        = "http://127.0.0.1:$($base['port'])"
                Image       = $base['image']
                Container   = $base['container']
                Volume      = $base['volume']
                Network     = $base['network']
                Port        = $base['port']
                ServerImage = $base['serverImage']
                Upstream    = $base['upstream']
            }
        }
    }
    $reserved = @(@($hostFolders['scripts'], $hostFolders['logs'], $Repository, [IO.Path]::GetFullPath($Path)) + @($addons) + @($hostEnvironments.Values | ForEach-Object { $_.Folder; $_.Loader }) | Where-Object { $_ })
    $seen = @{}
    $entries = @($data['agents'])
    $agents = @(for ($p = 0; $p -lt $entries.Count; $p++) {
            $entry = $entries[$p]
            $at = "agents[$p]"
            $name = $entry['name']
            if ($seen.Contains($name)) { & $refuse "$at.name '$name' is already used by another agent." }
            $seen[$name] = $true

            $folder = $hostFolders['root'] ? (Join-Path $hostFolders['root'] $name) : $null
            foreach ($other in $folder ? $reserved : @()) {
                if ((Test-Inside $folder $other) -or (Test-Inside $other $folder)) { & $refuse "The folder of $at, $folder, overlaps $other." }
            }

            # Each setting, and where it came from. A key the agent sets replaces the default, even with an empty list.
            $set = @{}
            $from = @{}
            foreach ($key in 'sources', 'packages', 'mcpServers', 'remoteMcpServers', 'allowTools', 'workerAllow', 'workerDeny') {
                $own = $entry.Contains($key)
                $set[$key] = @(($own ? $entry[$key] : $defaults[$key]) | Where-Object { $_ })
                $from[$key] = $own ? "$at.$key" : "defaults.$key"
            }

            if ($set['remoteMcpServers'].Count -gt 0 -and $harnesses[$p] -and -not $harnesses[$p].RemoteMcp) {
                & $refuse "$($from['remoteMcpServers']) can't be used with the harness $($harnesses[$p].Name), whose policy can't limit remote MCP servers."
            }

            $sourceHosts = @(for ($i = 0; $i -lt $set['sources'].Count; $i++) {
                    $source = $set['sources'][$i]
                    if ($core['sources'].Contains($source)) { $core['sources'][$source] }
                    else { & $refuse "$($from['sources'])[$i] isn't a known source. Known: $(($core['sources'].Keys | Sort-Object) -join ', ')." }
                })
            if ($artifactRepository -and $set['sources'].Count -gt 0) {
                & $refuse "$($from['sources']) can't be used with artifactRepository: the worker gets packages from the one or the other."
            }
            $server = "packages-$name"
            $deny = @($core['workerDenyCommon']) + $set['workerDeny']
            # Without the setting, or with false, setup opens nothing for GitHub, and removes a secret the worker still has.
            $gitHub = $null
            $gitHubHosts = @()
            $chosen = $entry.Contains('github') ? $entry['github'] : $defaults['github']
            if ($chosen) {
                $gitHub = [pscustomobject]@{ Cli = $chosen['cli']; Credential = $chosen['credential'] }
                $gitHubHosts = @($core['github']['hosts']) + @(if ($gitHub.Cli) { $core['github']['cliHosts'] })
                foreach ($needed in $gitHubHosts) {
                    $blocked = @($deny | Where-Object { Test-HostDenied $needed $_ })
                    if ($blocked.Count -gt 0) { & $refuse "$($entry.Contains('github') ? "$at.github" : 'defaults.github') needs $needed, and $($blocked[0]) is denied." }
                }
            }
            for ($i = 0; $i -lt $set['workerAllow'].Count; $i++) {
                $allowed = $set['workerAllow'][$i]
                $blocked = @($deny + @($core['mustBeBlocked']) | Where-Object { Test-HostDenied $allowed $_ })
                $never = @($core['workerNever'] | Where-Object { ($allowed -split ':')[0] -like $_ })
                if ($blocked.Count -gt 0) { & $refuse "$($from['workerAllow'])[$i] can't allow $allowed, because $($blocked[0]) is blocked." }
                elseif ($never.Count -gt 0) { & $refuse "$($from['workerAllow'])[$i] can't allow $allowed, because it is a model endpoint." }
            }

            # Each job uses the image the agent chose, else the one chosen in defaults, else the one named after the job.
            $agentImages = @{}
            foreach ($job in @($core['images'].Keys) + 'harness') {
                if ($job -eq 'harness' -and -not $harnesses[$p]) { continue }
                $chosen = $job -eq 'harness' ? $harnesses[$p].Name : $job
                foreach ($place in @{ Key = 'defaults'; Node = $defaults }, @{ Key = $at; Node = $entry }) {
                    $own = Get-ConfigNode $place.Node "images.$job"
                    if (-not $own) { continue }
                    if (-not $images.Contains($own)) {
                        & $refuse "$($place.Key).images.$job names '$own', which isn't under images. Known: $(($images.Keys | Sort-Object) -join ', ')."
                        continue
                    }
                    $chosen = $own
                }
                $usedImages[$chosen] = $true
                $agentImages[$job] = $images[$chosen]
            }

            $agentAddons = @($addons)
            if ($entry.Contains('addons')) {
                $own = @($entry['addons'] | Where-Object { $_ })
                $agentAddons = @(for ($i = 0; $i -lt $own.Count; $i++) {
                        $chosen = & $addonFolder "$at.addons[$i]" $own[$i]
                        if ($chosen -and $chosen -notin $addons) { & $refuse "$at.addons[$i] must also be in the addons list at the top." }
                        $chosen
                    })
            }

            # With a problem anywhere, the settings are refused below, and some of what follows may be missing.
            if ($problems.Count -gt 0) { continue }
            [pscustomobject]@{
                Name          = $name
                Folder        = $folder
                Project       = Join-Path $folder 'project'
                Requests      = Join-Path $folder 'requests'
                Results       = Join-Path $folder 'results'
                Record        = Join-Path $folder 'record'
                PackageFolder = Join-Path $folder 'packages'
                ControlStart  = Join-Path $folder 'control'
                WorkerStart   = Join-Path $folder 'worker'
                Sources       = $set['sources']
                # With the name under which this agent's own package MCP server is registered.
                ArtifactRepository = $artifactRepository ? ($artifactRepository | Select-Object *, @{ Name = 'Server'; Expression = { $server } }) : $null
                Packages      = $set['packages']
                Images        = $agentImages
                Addons        = $agentAddons
                # Checked against the core and the add-ons in Get-AgentPlan, which needs to say where they came from.
                AllowTools    = $set['allowTools']
                AllowToolsKey = $from['allowTools']
                RemoteMcpServers = $set['remoteMcpServers']
                SettingsFile  = $Path
                Harness       = $harnesses[$p]
                HostEnvironment = $hostEnvironments[$p]
                GitHub        = $gitHub
                MustBeBlocked = @($core['mustBeBlocked'])
                Control       = [pscustomobject]@{ Name = "$name-control"; McpServers = @($set['mcpServers']) + @(if ($artifactRepository) { $server }); Allow = $harnesses[$p].ControlAllow }
                Worker        = [pscustomobject]@{
                    Name          = "$name-worker"
                    Allow         = @(@($gitHubHosts) + $sourceHosts + $set['workerAllow'] | Where-Object { $_ } | Select-Object -Unique)
                    Deny          = $deny
                    MustBeBlocked = @($core['mustBeBlocked'])
                }
            }
        })
    if ($problems.Count -gt 0) { throw (Get-RefusalText $Path $problems) }

    [pscustomobject]@{
        Host    = [pscustomobject]@{ Root = $hostFolders['root']; Scripts = $hostFolders['scripts']; Logs = $hostFolders['logs'] }
        # Whether the installer turns SSH agent forwarding off. Otherwise it leaves it as it is.
        SshAgentForwardingOff = $data['host']['sshAgentForwarding'] -eq 'off'
        Agents  = $agents
        # Not an error, but setup shows them: a misspelt name ends up here.
        UnusedImages = @($ownImages.Keys | Where-Object { -not $usedImages.Contains($_) } | Sort-Object)
    }
}

# The agent with this name, or the only agent when no name is given.
function Select-CrystalSandboxAgent {
    param([Parameter(Mandatory)]$Setting, [string]$Name)
    $names = $Setting.Agents.Name -join ', '
    if (-not $Name) {
        if (@($Setting.Agents).Count -ne 1) { throw "The settings have $(@($Setting.Agents).Count) agents. Choose one with -Agent: $names" }
        return $Setting.Agents[0]
    }
    $found = @($Setting.Agents | Where-Object Name -CEQ $Name)
    if ($found.Count -eq 0) { throw "The settings have no agent named '$Name'. Agents: $names" }
    $found[0]
}
