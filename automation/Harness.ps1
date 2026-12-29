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

# The agent harness that runs in control, such as Claude Code. Everything that only one harness needs is in its folder,
# harnesses/<name>, and part of the core: it holds the policy that locks control down. Nothing here calls sbx or docker.
#
#   harness.psd1  title, image, sandboxAgent  what it is called, the image its program comes from, its name for 'sbx create'
#                 controlAllow                hosts it needs
#                 bridgeCheck, bridgeAdd      commands in control that find and add worker-bridge; neither when its policy names it
#                 share, folders, private     for hostEnvironment: the default list, folders setup may make, and what to warn about
#                 signInFiles                 names of files with the sign-in, which hostEnvironment can't share
#                 remoteMcpServers            true when its policy can limit remote MCP servers to those the settings name
#                 signIn                      how to sign in, shown when setup is done; {0} is the control sandbox. Optional
#   harness.ps1   Get-HarnessStrictTool       tools it asks about or denies, which no setting or add-on can allow
#                 Get-HarnessFile             its files in control: instructions, policy and launcher
#                 Get-HarnessTest             acceptance tests of its own
#   Dockerfile    builds control's image from HARNESS_IMAGE and CONTROL_IMAGE
#   CLAUDE.md     what it is told about the sandbox, or another file that 'guide' in harness.psd1 names
#   host_environment.py  loads the user's own settings in control, unless hostEnvironment names another loader. A harness
#                 without it doesn't support hostEnvironment
#
# A harness whose own policy can't deny running commands and writing files in control must not be added: that is the
# rule the whole design rests on.

function Get-HarnessRoot { Join-Path (Split-Path -Parent $PSScriptRoot) 'harnesses' }

function Get-HarnessName {
    Get-ChildItem -LiteralPath (Get-HarnessRoot) -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'harness.psd1') -PathType Leaf } | ForEach-Object Name | Sort-Object
}

# What harness.psd1 says, with the harness's name and folder.
function Get-Harness {
    param([string]$Name = 'claude')
    if ($Name -cnotin @(Get-HarnessName)) { throw "There is no harness '$Name'. Known: $(@(Get-HarnessName) -join ', ')." }
    $folder = Join-Path (Get-HarnessRoot) $Name
    $data = Import-PowerShellDataFile -LiteralPath (Join-Path $folder 'harness.psd1')
    [pscustomobject]@{
        Name         = $Name
        Folder       = $folder
        Title        = $data['title']
        Image        = $data['image']
        SandboxAgent = $data['sandboxAgent']
        ControlAllow = @($data['controlAllow'])
        BridgeCheck  = @($data['bridgeCheck'] | Where-Object { $_ })
        BridgeAdd    = @($data['bridgeAdd'] | Where-Object { $_ })
        Guide        = $data['guide'] ?? 'CLAUDE.md'
        Share        = @($data['share'] | Where-Object { $_ })
        Folders      = @($data['folders'] | Where-Object { $_ })
        Private      = @($data['private'] | Where-Object { $_ })
        SignInFiles  = @($data['signInFiles'] | Where-Object { $_ })
        SignIn       = $data['signIn']
        RemoteMcp    = [bool]$data['remoteMcpServers']
        HasLoader    = Test-Path -LiteralPath (Join-Path $folder 'host_environment.py') -PathType Leaf
    }
}

# Runs one function of a harness's harness.ps1. The file is loaded only for that call, so two harnesses can't mix.
function Invoke-Harness {
    param([Parameter(Mandatory)]$Harness, [Parameter(Mandatory)][string]$Function, [hashtable]$Argument = @{})
    . (Join-Path $Harness.Folder 'harness.ps1')
    & $Function @Argument
}
