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

# The artifact repository that packages for the workers come from: Nexus Repository Community Edition, which setup runs on the
# host, or one of the user's own. Needs Common.ps1.

# The regular expressions of a Nexus routing rule in ALLOW mode. Except for images, the lists of versions and dependencies are open for
# every name, so that a refused request can name each missing package. They hold no package. The files are open for the names only.
#   -Name  What the settings allow. * stands for any characters but a slash.
function Get-NexusMatcher {
    param([Parameter(Mandatory)][ValidateSet('npm', 'pypi', 'powershell', 'docker')][string]$Kind, [AllowEmptyCollection()][string[]]$Name = @())
    $pattern = { param($Text) [regex]::Escape($Text).Replace('\*', '[^/]*') }
    switch ($Kind) {
        'npm' {
            '^/(@[^/]+(/|%2[fF]))?[^/@][^/]*$'
            foreach ($item in $Name) { "^/$(& $pattern $item)/-/[^/]+`$" }
        }
        'pypi' {
            '^/simple/[^/]+/?$'
            '^/packages/[^/]+/[^/]+/[^/]+\.metadata$'
            # Nexus names the folder as PyPI does: lower case, with one hyphen for each run of hyphens, dots and underscores.
            foreach ($item in $Name) { "^/packages/$(& $pattern ($item.ToLowerInvariant() -replace '[-_.]+', '-'))/[^/]+/[^/]+`$" }
        }
        'powershell' {
            # The two questions of the NuGet v2 protocol that the package MCP server asks. A module has the path /name/version.
            # Nexus compares the first one with the rule in another spelling than it is asked in. It doesn't refuse a question that the
            # rule closes: it answers from the versions it knows already, so a wrong expression here makes modules look missing.
            '^/FindPackagesById[^/]*$'
            "^/Packages\(Id='[^'/]+',Version='[^'/]+'\)(\?[^/]*)?`$"
            # As in PowerShell, the case of a name doesn't matter.
            foreach ($item in $Name) { "^/(?i:$(& $pattern $item))/[^/]+`$" }
        }
        'docker' {
            '^/v2/?$'
            foreach ($item in $Name) { "^/v2/$(& $pattern ($item.Contains('/') ? $item : "library/$item"))/(manifests|blobs|tags)/[^/]+`$" }
        }
    }
}

# What 'sbx mcp add' gets as --args, to start the package MCP server for one agent. It reaches the repository only: the network of
# setup's own Nexus has no way out. Docker never pulls the image, since mcp/ is also a name on Docker Hub: setup builds it. sbx reads the text as a list with commas, so no part can have a comma or a quote.
function Get-PackageServerArgument {
    param([Parameter(Mandatory)]$Plan)
    $from = $Plan.ArtifactRepository
    $parts = @('run', '-i', '--rm', '--init', '--pull', 'never', '--read-only', '--tmpfs', '/tmp', '--cap-drop', 'ALL', '--security-opt', 'no-new-privileges')
    if ($from.Managed) { $parts += '--network', $from.Network }
    $parts += '-v', "$($Plan.PackageFolder):/packages", '-v', "$($Plan.Project):/project:ro"
    foreach ($kind in @($from.Addresses.Keys | Sort-Object)) { $parts += '-e', "REPOSITORY_$($kind.ToUpperInvariant())=$($from.Addresses[$kind])" }
    $parts += $from.ServerImage
    $bad = @($parts | Where-Object { $_ -match '[,"\r\n]' })
    if ($bad.Count -gt 0) { throw "The package MCP server can't be registered with a comma or a quote in: $($bad -join ' ')" }
    $parts -join ','
}

function Invoke-Docker {
    param([Parameter(Mandatory)][string[]]$Argument)
    $output = & docker @Argument 2>&1
    if ($LASTEXITCODE -ne 0) { throw "docker $($Argument[0..1] -join ' ') failed: $($output -join "`n")" }
    $output
}

# One call of the Nexus REST API, on this machine. The credential goes in a header and is never shown.
function Invoke-Nexus {
    param([Parameter(Mandatory)]$Repository, [Parameter(Mandatory)][string]$Method, [Parameter(Mandatory)][string]$Path, [pscredential]$Credential, $Body, [switch]$StatusOnly)
    $call = @{
        Method = $Method; Uri = "$($Repository.Host)$Path"; TimeoutSec = 60; NoProxy = $true; SkipHttpErrorCheck = $true
        StatusCodeVariable = 'status'; MaximumRedirection = 0
    }
    if ($Credential) { $call.Credential = $Credential; $call.Authentication = 'Basic'; $call.AllowUnencryptedAuthentication = $true }
    if ($null -ne $Body) { $call.Body = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json $Body -Depth 10)); $call.ContentType = 'application/json' }
    $answer = Invoke-RestMethod @call
    if ($StatusOnly) { return $status }
    if ($status -eq 401) { throw 'Nexus refused the password of its user admin.' }
    if ($status -ge 300) { throw "Nexus answered $status to $Method $Path." }
    $answer
}

# Starts Nexus on this machine if it isn't running, and waits until it answers.
function Initialize-Nexus {
    param([Parameter(Mandatory)]$Repository)
    $name = $Repository.Container
    if (@(Invoke-Docker 'network', 'ls', '--format', '{{.Name}}') -cnotcontains $Repository.Network) {
        Invoke-Docker 'network', 'create', '--internal', $Repository.Network | Out-Null
    }
    if (@(Invoke-Docker 'ps', '-a', '--format', '{{.Names}}') -cnotcontains $name) {
        Write-Host "Starting $($Repository.Image) as $name. The first start takes a few minutes."
        & docker pull $Repository.Image | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "$($Repository.Image) could not be pulled." }
        # Published on this machine's own address only, for its web page and for setup.
        Invoke-Docker 'run', '-d', '--name', $name, '--restart', 'unless-stopped', '--security-opt', 'no-new-privileges', '-p', "127.0.0.1:$($Repository.Port):8081", '-v', "$($Repository.Volume):/nexus-data", $Repository.Image | Out-Null
    }
    elseif ("$(Invoke-Docker 'inspect', '-f', '{{.State.Running}}', $name)".Trim() -cne 'true') { Invoke-Docker 'start', $name | Out-Null }
    $networks = "$(Invoke-Docker 'inspect', '-f', '{{json .NetworkSettings.Networks}}', $name)" | ConvertFrom-Json -AsHashtable
    if (-not $networks.Contains($Repository.Network)) { Invoke-Docker 'network', 'connect', $Repository.Network, $name | Out-Null }
    $until = [DateTime]::UtcNow.AddMinutes(10)
    while ($true) {
        try { if ((Invoke-Nexus $Repository GET '/service/rest/v1/status/writable' -StatusOnly) -eq 200) { return } } catch { Write-Verbose "$_" }
        if ([DateTime]::UtcNow -gt $until) { throw "Nexus didn't start within 10 minutes. See: docker logs $name" }
        Start-Sleep -Seconds 5
    }
}

# The credential of the Nexus user admin. Until someone changes it, Nexus keeps the first password in a file inside its own volume.
# Afterwards the user types it. Setup never writes it anywhere.
function Get-NexusCredential {
    param([Parameter(Mandatory)]$Repository)
    $first = & docker exec $Repository.Container sh -c 'cat /nexus-data/admin.password 2>/dev/null'
    if ($first) {
        $secret = [securestring]::new()
        foreach ($character in "$first".Trim().ToCharArray()) { $secret.AppendChar($character) }
        return [pscredential]::new('admin', $secret)
    }
    [pscredential]::new('admin', (Read-Host "Password of the user admin in Nexus ($($Repository.Host))" -AsSecureString))
}

# Asks the user to accept Sonatype's licence if nobody has. Only the user can: Nexus serves nothing before that.
function Confirm-NexusLicense {
    param([Parameter(Mandatory)]$Repository, [Parameter(Mandatory)][pscredential]$Credential)
    $license = Invoke-Nexus $Repository GET '/service/rest/v1/system/eula' $Credential
    if ($license.accepted) { return $false }
    Write-Host "`nNexus Repository Community Edition has a licence that you must accept before it serves packages:`n$($license.disclaimer)"
    if ((Read-Host 'Type accept if you have read it and agree') -cne 'accept') { throw 'The licence of Nexus was not accepted, so it serves no packages. No sandbox was changed.' }
    Invoke-Nexus $Repository POST '/service/rest/v1/system/eula' $Credential @{ accepted = $true; disclaimer = $license.disclaimer } | Out-Null
    $true
}

# Gives Nexus the four proxies and their rules, as the settings say, and returns the kinds whose rule changed. Everything else in
# Nexus stays. Ends by asking for a file that no list names, which Nexus must refuse.
function Publish-NexusRule {
    param([Parameter(Mandatory)]$Repository, [Parameter(Mandatory)][pscredential]$Credential)
    $api = '/service/rest/v1'
    # The package MCP server has no account: it reads as anonymous, which Docker images need a realm for.
    $anonymous = Invoke-Nexus $Repository GET "$api/security/anonymous" $Credential
    if (-not $anonymous.enabled) {
        Invoke-Nexus $Repository PUT "$api/security/anonymous" $Credential @{ enabled = $true; userId = 'anonymous'; realmName = 'NexusAuthorizingRealm' } | Out-Null
    }
    $realms = @(Invoke-Nexus $Repository GET "$api/security/realms/active" $Credential)
    if ($realms -cnotcontains 'DockerToken') { Invoke-Nexus $Repository PUT "$api/security/realms/active" $Credential @($realms + 'DockerToken') | Out-Null }

    $rules = @(Invoke-Nexus $Repository GET "$api/routing-rules" $Credential)
    $have = @(Invoke-Nexus $Repository GET "$api/repositories" $Credential)
    foreach ($kind in @($Repository.Upstream.Keys | Sort-Object)) {
        $name = "crystal-sandbox-$kind"
        $matchers = @(Get-NexusMatcher $kind $Repository.Allow[$kind])
        $rule = @{ name = $name; description = 'Set by crystal-sandbox from its settings'; mode = 'ALLOW'; matchers = $matchers }
        $old = $rules | Where-Object name -CEQ $name
        if (-not $old) { Invoke-Nexus $Repository POST "$api/routing-rules" $Credential $rule | Out-Null; $kind }
        elseif ($old.mode -cne 'ALLOW' -or (Compare-Object @($old.matchers) $matchers -CaseSensitive)) {
            Invoke-Nexus $Repository PUT "$api/routing-rules/$name" $Credential $rule | Out-Null
            $kind
        }
        $proxy = @{
            name = $name; online = $true; routingRule = $name
            storage = @{ blobStoreName = 'default'; strictContentTypeValidation = $true }
            proxy = @{ remoteUrl = $Repository.Upstream[$kind]; contentMaxAge = 1440; metadataMaxAge = 1440 }
            negativeCache = @{ enabled = $true; timeToLive = 60 }
            httpClient = @{ blocked = $false; autoBlock = $true }
        }
        $format = $kind
        if ($kind -eq 'powershell') {
            $format = 'nuget'
            $proxy.nugetProxy = @{ queryCacheItemMaxAge = 3600; nugetVersion = 'V2' }
        }
        if ($kind -eq 'docker') {
            $proxy.docker = @{ v1Enabled = $false; forceBasicAuth = $false; pathEnabled = $true }
            $proxy.dockerProxy = @{ indexType = 'HUB' }
        }
        $exists = @($have | Where-Object name -CEQ $name).Count -gt 0
        Invoke-Nexus $Repository ($exists ? 'PUT' : 'POST') "$api/repositories/$format/proxy$($exists ? "/$name" : '')" $Credential $proxy | Out-Null
    }
    $probes = @{
        npm = '/repository/crystal-sandbox-npm/crystal-sandbox-unlisted/-/x-1.0.0.tgz'
        pypi = '/repository/crystal-sandbox-pypi/packages/crystal-sandbox-unlisted/1/x-1-py3-none-any.whl'
        powershell = '/repository/crystal-sandbox-powershell/crystal-sandbox-unlisted/1.0.0'
        docker = '/repository/crystal-sandbox-docker/v2/crystal-sandbox/unlisted/manifests/latest'
    }
    foreach ($kind in $probes.Keys) {
        if (@($Repository.Allow[$kind]) -match '^\*|^@?\*/') { continue }
        $status = Invoke-Nexus $Repository GET $probes[$kind] -StatusOnly
        if ($status -ne 403) { throw "Nexus answered $status, and not 403, for an unlisted $kind package. Its rules don't hold, so don't use it. No sandbox was changed." }
    }
}

# Builds the package MCP server and registers it with sbx for one agent. Registering again replaces the old registration,
# and the gateway then denies every call from a control that has the old one, until the server is loaded into it again:
# https://docs.docker.com/reference/cli/sbx/mcp/load/
#   -LoadInto  The control sandbox, if it exists already.
function Register-PackageServer {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][string]$Repository, [string]$LoadInto)
    $arguments = Get-PackageServerArgument $Plan
    & docker build --pull -t $Plan.ArtifactRepository.ServerImage (Join-Path $Repository 'packages') | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'The image of the package MCP server could not be built.' }
    Invoke-Sbx 'mcp', 'add', $Plan.ArtifactRepository.Server, '--command', 'docker', '--args', $arguments | Out-Host
    if ($LoadInto) { Invoke-Sbx 'mcp', 'load', $Plan.ArtifactRepository.Server, '--sandbox', $LoadInto | Out-Host }
}
