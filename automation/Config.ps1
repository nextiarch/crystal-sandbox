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

# Small functions that reading the settings needs. Nothing here calls sbx or docker or changes anything, so it can be
# tested alone.

# The files that hold a host's own settings, from the top of the repository. Copy-CrystalSandbox.ps1 doesn't replace them by itself.
function Get-HostConfigFile {
    Join-Path 'automation' 'settings.local.json'
    Join-Path 'addons' 'cloudflare' 'cloudflare-scopes.psd1'
}

# Replaces a ~ at the start of a path with the user's own folder, and each %NAME% with the environment variable NAME. An
# unset variable is an error, and so is ~name, which other programs read as another user's folder.
function Expand-ConfigValue {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Value)
    $own = ''
    if ($Value.StartsWith('~')) {
        if ($Value -notmatch '^~([\\/]|$)') { throw "The configuration uses $Value. Only ~ alone, or ~/ and a path, is accepted." }
        $own = [Environment]::GetFolderPath('UserProfile')
        if (-not $own) { throw 'The configuration uses ~, but this user has no folder.' }
        $Value = $Value.Substring(1)
    }
    $own + [regex]::Replace($Value, '%(\w+)%', {
            param($match)
            $found = [Environment]::GetEnvironmentVariable($match.Groups[1].Value)
            if (-not $found) { throw "The configuration uses $($match.Value), which is not set." }
            $found
        })
}

# The value at a dotted key ('host.root'), or $null when any part is missing.
function Get-ConfigNode {
    param($Node, [Parameter(Mandatory)][string]$Key)
    foreach ($part in $Key -split '\.') {
        $Node = ($Node -is [Collections.IDictionary] -and $Node.Contains($part)) ? $Node[$part] : $null
    }
    $Node
}

# The full path of a file or folder named on the command line, whether or not it exists. A relative one starts at the folder
# the prompt shows. [IO.Path]::GetFullPath alone starts at the process's folder, which cd doesn't change.
function Resolve-FullPath {
    param([Parameter(Mandatory)][string]$Path)
    [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path))
}

# True when Child is Parent or inside it. Both must be absolute.
function Test-Inside {
    param([Parameter(Mandatory)][string]$Child, [Parameter(Mandatory)][string]$Parent)
    $separator = [IO.Path]::DirectorySeparatorChar
    ($Child.TrimEnd($separator) + $separator).StartsWith($Parent.TrimEnd($separator) + $separator, [StringComparison]::OrdinalIgnoreCase)
}

# True when a deny entry blocks the host. '**.' covers every name below a domain, but not the domain itself.
function Test-HostDenied {
    param([string]$Allowed, [string]$Denied)
    $name, $port = $Allowed -split ':'
    $deniedName, $deniedPort = $Denied -split ':'
    if ($deniedPort -and $deniedPort -ne $port) { return $false }
    if ($deniedName.StartsWith('**.')) { return $name.EndsWith($deniedName.Substring(2), [StringComparison]::Ordinal) }
    $name -ceq $deniedName
}

# The hosts in what 'sbx policy ls --wide' prints: its last column, RESOURCES, one on each line. A rule goes on over several
# lines, with the other columns empty. Anything this can't read is an error, because a host it missed would stay open.
function Read-PolicyHost {
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Line = @())
    $start = -1
    foreach ($text in $Line) {
        if ($start -lt 0) { $start = $text.IndexOf('RESOURCES', [StringComparison]::Ordinal); continue }
        if (-not $text.Trim()) { continue }
        $names = @($text.Length -gt $start ? ($text.Substring($start) -split '[\s,]+' | Where-Object { $_ }) : @())
        if ($names.Count -eq 0 -or ($text[$start - 1] -ne ' ')) { throw "Can't read this line of 'sbx policy ls': $text" }
        foreach ($name in $names) {
            if ($name -cnotmatch '^[A-Za-z0-9*.:/\[\]_-]+$') { throw "Can't read the host '$name' in 'sbx policy ls'." }
            $name
        }
    }
    if ($start -lt 0 -and @($Line | Where-Object { $_.Trim() }).Count -gt 0) { throw "'sbx policy ls' printed no column RESOURCES:`n$($Line -join "`n")" }
}

# The allowed hosts that aren't planned. Covers says that the rule also opens a planned host, as *.example.com does for
# api.example.com: a deny would close that one too.
function Get-UnplannedHost {
    param([AllowEmptyCollection()][string[]]$Allowed = @(), [AllowEmptyCollection()][string[]]$Planned = @())
    foreach ($rule in $Allowed | Select-Object -Unique) {
        if ($rule -cin $Planned) { continue }
        $name, $port = $rule -split ':(?=\d+$)'
        $covers = @($Planned | Where-Object {
            $plannedName, $plannedPort = $_ -split ':(?=\d+$)'
            $plannedName -like $name -and (-not $port -or -not $plannedPort -or $port -eq $plannedPort)
        }).Count -gt 0
        [pscustomobject]@{ Host = $rule; Covers = $covers }
    }
}
