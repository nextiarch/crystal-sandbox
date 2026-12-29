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

# The user's own harness settings in control: which files and folders control mounts, and the loader that puts them where the
# harness looks. The loader is the harness's host_environment.py, or a program of the user's own. Nothing here calls sbx
# or docker, or runs a loader.
#
# In control, the loader is called in two ways:
#   python3 -I /opt/host-environment/loader.py load SHARED CONFIG          before the harness starts, in the user's terminal
#   python3 -I /opt/host-environment/loader.py hook EVENT [SHARED CONFIG]  for each event of the harness that can carry a hook
# SHARED is the folder with what is shared, read-only. CONFIG is a JSON file with harness, folder and share.

# Reads the user's loader once: what is shown, accepted and installed is this copy.
#   -Key  The setting that names it, for a refusal.
function Get-HostEnvironmentLoader {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$SettingsFile, [Parameter(Mandatory)][string]$Key)
    $link = Get-LinkInPath $Path
    if ($link) { throw (Get-RefusalText $SettingsFile "$Key can't be used, because $link is a link. Its real place is what has to be safe, so name the real file.") }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw (Get-RefusalText $SettingsFile "$Key names $Path, which doesn't exist or isn't a file.") }
    if ([IO.FileInfo]::new($Path).Length -gt 1MB) { throw (Get-RefusalText $SettingsFile "$Key names a file over 1 MB.") }
    $content = [IO.File]::ReadAllBytes($Path)
    [pscustomobject]@{ Source = $Path; Content = $content; Hash = Get-ContentHash $content }
}

# What control needs for hostEnvironment.
#   Command, LoadCommand  How the loader is called, without and with the arguments for a start
#   Loader                The user's own loader, or nothing for the harness's
#   Files                 By installed path
function Get-HostEnvironmentPlan {
    param([Parameter(Mandatory)]$HostEnvironment, [Parameter(Mandatory)]$Harness, [Parameter(Mandatory)][string]$SettingsFile)
    $mounted, $config, $installed = '/link/host-environment', '/etc/crystal-sandbox/host-environment.json', '/opt/host-environment/loader.py'
    $loader = $HostEnvironment.Loader ? (Get-HostEnvironmentLoader -Path $HostEnvironment.Loader -SettingsFile $SettingsFile -Key $HostEnvironment.LoaderKey) : $null
    # The list is fixed when control is made, because its mounts are.
    $text = ConvertTo-Json ([ordered]@{ harness = $Harness.Name; folder = $HostEnvironment.Folder; share = @($HostEnvironment.Share) })
    [pscustomobject]@{
        Mounted     = $mounted
        Config      = $config
        Command     = "python3 -I $installed"
        LoadCommand = "python3 -I $installed load $mounted $config"
        Loader      = $loader
        Files       = [ordered]@{
            $config    = [Text.UTF8Encoding]::new($false).GetBytes($text.Replace("`r`n", "`n") + "`n")
            $installed = $loader ? $loader.Content : [IO.File]::ReadAllBytes((Join-Path $Harness.Folder 'host_environment.py'))
        }
    }
}

# Makes the folders. One that can't be made is no reason to stop: it stays missing, and the caller is told why.
function New-HostEnvironmentFolder {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)]$HostEnvironment, [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Name)
    foreach ($item in $Name) {
        $path = [IO.Path]::GetFullPath($item, $HostEnvironment.Folder)
        if (-not $PSCmdlet.ShouldProcess($path, 'Make an empty folder')) { continue }
        try { [IO.Directory]::CreateDirectory($path) | Out-Null } catch { "$path could not be made: $($_.Exception.InnerException.Message)" }
    }
}

# What control mounts of the user's folder, each read-only at /link/host-environment/<name>, and what to tell the user.
#   Mounts   Source and Target
#   Create   folders in the list that the harness knows and that aren't on this machine yet, for New-HostEnvironmentFolder
#   Missing  anything else in the list that isn't on this machine, so not mounted; never an error
#   Private  in the list, and known to hold conversations or what plugins stored
#   Problem  what must be put right first, such as a sign-in that would be shared
function Get-HostEnvironmentMount {
    param([Parameter(Mandatory)]$HostEnvironment, [Parameter(Mandatory)]$Harness)
    $mounts = [Collections.Generic.List[object]]::new()
    $create = [Collections.Generic.List[string]]::new()
    $missing = [Collections.Generic.List[string]]::new()
    $private = [Collections.Generic.List[string]]::new()
    $problems = [Collections.Generic.List[string]]::new()
    # Looks everywhere below a shared folder, but not behind links, which are only names in control.
    $deep = [IO.EnumerationOptions]@{ RecurseSubdirectories = $true; IgnoreInaccessible = $true; AttributesToSkip = 'ReparsePoint'; MatchCasing = 'CaseInsensitive' }
    # Nothing has to exist: on a new machine the folder itself can be missing, and then every item is.
    foreach ($name in $HostEnvironment.Share) {
        $source = [IO.Path]::GetFullPath($name, $HostEnvironment.Folder)
        # By name first, so that it is refused before it exists too.
        $signIn = @($Harness.SignInFiles | Where-Object {
                [IO.Path]::GetFileName($source) -eq $_ -or ((Test-Path -LiteralPath $source -PathType Container) -and @([IO.Directory]::EnumerateFiles($source, $_, $deep) | Select-Object -First 1).Count -gt 0)
            })
        if ($signIn.Count -gt 0) { $problems.Add("hostEnvironment can't share $name, because it is or contains $($signIn -join ', '), which holds your sign-in."); continue }
        $link = Get-LinkInPath $source
        if (-not (Test-Path -LiteralPath $source)) {
            # Nothing is made behind a link.
            if ($name -cin $Harness.Folders -and -not $link) { $create.Add($name) } else { $missing.Add($name) }
            continue
        }
        if ($link) { $problems.Add("hostEnvironment shares $name, but $link is a link. Its real place is what has to be safe, so name the real folder."); continue }
        # Shared itself, something inside it, or a folder around it.
        if (@($Harness.Private | Where-Object { "$name/".StartsWith("$_/", 'OrdinalIgnoreCase') -or "$_/".StartsWith("$name/", 'OrdinalIgnoreCase') }).Count -gt 0) { $private.Add($name) }
        $mounts.Add([pscustomobject]@{ Source = $source; Target = "/link/host-environment/$name" })
    }
    [pscustomobject]@{ Mounts = $mounts.ToArray(); Create = $create.ToArray(); Missing = $missing.ToArray(); Private = $private.ToArray(); Problem = $problems.ToArray() }
}
