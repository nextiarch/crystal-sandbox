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
    Copy this repository to host.scripts in the settings. The host scripts run from its automation folder.

.DESCRIPTION
    Run it by hand, after reviewing the changes, before running a script on the host. Copies every file in the
    repository (the folder above this one) whose content differs or that is missing at the destination, then checks each copy
    by SHA-256. Lists every file it copied. Deletes nothing: a file at the destination that is no longer here is
    listed, and left for you to remove.

    Leaves out what tools generate, such as tests/results. Never copies .git. Git runs programs named in .git/config and .git/hooks with your permissions, and code
    in the worker can write those files.

    Leaves the host's own settings.local.json and cloudflare-scopes.psd1 alone, and lists the ones that
    differ from the repository's. -IncludeConfig replaces them.

    Refuses a destination that overlaps an agent's folder, which its sandboxes mount, since Setup-CrystalSandbox.ps1
    would refuse to run from there.

.PARAMETER ConfigPath
    The configuration file. Default: settings.local.json beside this script. Uses host.scripts, host.root and
    agents.

.PARAMETER IncludeConfig
    Also replace the host's configuration files with the repository's. The host's own settings in them are lost,
    unless -SaveReplaced is given.

.PARAMETER SaveReplaced
    A folder outside the destination. Every file about to be replaced is first copied there, under the same relative path.

.EXAMPLE
    ./Copy-CrystalSandbox.ps1
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'settings.local.json'),
    [switch]$IncludeConfig,
    [string]$SaveReplaced
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Common.ps1')
$source = Split-Path -Parent ([IO.Path]::GetFullPath($PSScriptRoot))
# The source may be in an agent's folder: nothing is run from it but this script. The settings are checked for the destination,
# which the other scripts run from.
$layout = Get-HostLayout -ConfigPath $ConfigPath
$destination = $layout.Scripts

foreach ($folder in $layout.AgentFolders) {
    if ((Test-Inside $destination $folder) -or (Test-Inside $folder $destination)) {
        throw "host.scripts ($destination) overlaps $folder, which an agent's sandboxes mount. Choose a folder outside it."
    }
}
if ((Test-Inside $destination $source) -or (Test-Inside $source $destination)) { throw "host.scripts ($destination) and $source must not contain each other. Run this script from the repository with the changes, with -ConfigPath set to the settings file in host.scripts." }
if ($SaveReplaced) {
    $SaveReplaced = Resolve-FullPath $SaveReplaced
    if (Test-Inside $SaveReplaced $destination) { throw "-SaveReplaced ($SaveReplaced) must be outside $destination." }
}

Write-Host "Copying $source`n     to $destination"
New-Item -ItemType Directory -Force -Path $destination | Out-Null
$copied = [Collections.Generic.List[string]]::new()
$kept = [Collections.Generic.List[string]]::new()
$saved = [Collections.Generic.List[string]]::new()
$configPaths = @(Get-HostConfigFile)
# Every file in a folder except its .git, which is a folder in a clone and a file in a worktree.
function Get-RepositoryFile([string]$Folder) {
    Get-ChildItem -LiteralPath $Folder -Force | Where-Object Name -NE '.git' | ForEach-Object {
        if ($_.PSIsContainer) { Get-ChildItem -LiteralPath $_.FullName -Recurse -File -Force } else { $_ }
    }
}
# What tools generate stays behind. The folders are those in .gitignore; git itself isn't asked, because it must not run here.
$generated = '(^|[\\/])(__pycache__|\.venv|venv|node_modules|dist|build)[\\/]|^tests[\\/]results[\\/]'
$sourceFiles = @(Get-RepositoryFile $source | Where-Object { [IO.Path]::GetRelativePath($source, $_.FullName) -notmatch $generated })
foreach ($file in $sourceFiles) {
    $relative = [IO.Path]::GetRelativePath($source, $file.FullName)
    $target = Join-Path $destination $relative
    $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
    if ((Test-Path -LiteralPath $target -PathType Leaf) -and (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -eq $hash) { continue }
    if (-not $IncludeConfig -and $relative -in $configPaths -and (Test-Path -LiteralPath $target -PathType Leaf)) { $kept.Add($relative); continue }
    if ($SaveReplaced -and (Test-Path -LiteralPath $target -PathType Leaf)) {
        $save = Join-Path $SaveReplaced $relative
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $save) | Out-Null
        Copy-Item -LiteralPath $target -Destination $save
        if ((Get-FileHash -LiteralPath $save -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash) { throw "$save doesn't match $target, so $target was not replaced." }
        $saved.Add($relative)
    }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target) | Out-Null
    Copy-Item -LiteralPath $file.FullName -Destination $target -Force
    if ((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -ne $hash) { throw "$target doesn't match $($file.FullName) after copying." }
    $copied.Add($relative)
}

$here = @($sourceFiles | ForEach-Object { [IO.Path]::GetRelativePath($source, $_.FullName) })
$extra = @(Get-RepositoryFile $destination |
    ForEach-Object { [IO.Path]::GetRelativePath($destination, $_.FullName) } | Where-Object { $_ -notin $here })

Write-Host "`nCopied $($copied.Count) of $($sourceFiles.Count) files; the rest were already the same or are listed below."
$copied | ForEach-Object { Write-Host "  $_" }
if ($saved.Count -gt 0) { Write-Host "`nSaved the $($saved.Count) replaced files to $SaveReplaced" }
if ($kept.Count -gt 0) {
    Write-Host "`nThe host's own settings, different from the repository's (kept; -IncludeConfig replaces them):"
    $kept | ForEach-Object { Write-Host "  $_" }
}
if (Test-Path -LiteralPath (Join-Path $destination '.git')) {
    Write-Warning "$destination has a .git. Earlier versions of this script copied it from the project, where the worker can write. Don't run git there unless you cloned it yourself."
}
if ($extra.Count -gt 0) {
    Write-Host "`nAt the destination but not here (left alone):"
    $extra | ForEach-Object { Write-Host "  $_" }
}
