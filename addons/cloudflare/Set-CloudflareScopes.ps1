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
    Sign the sbx Cloudflare MCP server in with exactly the scopes in cloudflare-scopes.psd1.

.DESCRIPTION
    Safe to run again: it does nothing when the sign-in already has exactly those scopes. Otherwise it opens
    Cloudflare's approval page. Because the request includes write access, Cloudflare selects nothing in advance:
    choose the access this client asked for, then Continue.

.PARAMETER Server
    The server's name in 'sbx mcp ls'.

.EXAMPLE
    .\Set-CloudflareScopes.ps1
#>
[CmdletBinding()]
param([ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._-]*\z')][string]$Server = 'cloudflare')

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..' '..' 'automation' 'Common.ps1')
$scopes = (Import-PowerShellDataFile (Join-Path $PSScriptRoot 'cloudflare-scopes.psd1')).Scopes

# The granted scopes from 'sbx mcp auth status', or nothing when it doesn't list them.
function Get-GrantedScope {
    try { $node = (Invoke-Sbx 'mcp', 'auth', 'status', $Server, '--json') -join "`n" | ConvertFrom-Json -AsHashtable }
    catch { return }
    $queue = [Collections.Generic.Queue[object]]::new()
    $queue.Enqueue($node)
    while ($queue.Count -gt 0) {
        $item = $queue.Dequeue()
        if ($item -is [Collections.IDictionary]) {
            foreach ($key in $item.Keys) {
                if ($key -match 'grant' -and ($item[$key] -is [string] -or $item[$key] -is [array])) { return @($item[$key]) -join ' ' -split '[\s,]+' | Where-Object { $_ } }
                if ($null -ne $item[$key]) { $queue.Enqueue($item[$key]) }
            }
        }
        elseif ($item -is [array]) { foreach ($child in $item) { if ($null -ne $child) { $queue.Enqueue($child) } } }
    }
}

# offline_access only asks for a refresh token, and a server needn't list it.
function Compare-Scope {
    param([string[]]$Granted)
    $want = @($scopes | Where-Object { $_ -ne 'offline_access' })
    $have = @($Granted | Where-Object { $_ -ne 'offline_access' })
    @{ Missing = @($want | Where-Object { $_ -notin $have }); Extra = @($have | Where-Object { $_ -notin $want }) }
}

$granted = @(Get-GrantedScope)
$difference = Compare-Scope $granted
if ($granted.Count -gt 0 -and $difference.Missing.Count + $difference.Extra.Count -eq 0) {
    Write-Host "$Server already has exactly the wanted scopes."
    exit 0
}

Write-Host "Requesting $($scopes.Count) scopes. In the browser, choose the access this client asked for, then Continue."
& sbx mcp auth $Server @($scopes | ForEach-Object { '--scope', $_ })
if ($LASTEXITCODE -ne 0) { Write-Host 'The sign-in did not complete. Run this script again.'; exit 1 }

$granted = @(Get-GrantedScope)
if ($granted.Count -eq 0) { Write-Host "Signed in. sbx doesn't list the granted scopes, so they still need checking."; exit 0 }
$difference = Compare-Scope $granted
if ($difference.Missing.Count -gt 0) { Write-Host "Not granted: $($difference.Missing -join ', ')" }
if ($difference.Extra.Count -gt 0) { Write-Host "Granted but not wanted: $($difference.Extra -join ', ')" }
if ($difference.Missing.Count + $difference.Extra.Count -gt 0) { exit 1 }
Write-Host "$Server has exactly the wanted scopes."
