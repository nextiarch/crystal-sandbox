#!/usr/bin/env pwsh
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
Tests that OpenCode in control can't run commands or write files, with the real OpenCode and without a model.
.DESCRIPTION
Builds control's image from harnesses/opencode as setup does, and runs inside.py in a throwaway container of it without a
network. Needs Docker with Linux containers. It touches no sandbox.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repository = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $repository 'automation' 'Plan.ps1')

$folder = Join-Path ([IO.Path]::GetTempPath()) "opencode-lock-$([guid]::NewGuid())"
$tag = 'crystal-sandbox-opencode-test:1'
try {
    # The example settings with one agent that uses OpenCode and nothing else.
    $settings = Get-Content -LiteralPath (Join-Path $repository 'automation' 'settings.example.json') -Raw | ConvertFrom-Json -AsHashtable
    $settings['host'] = @{ root = (Join-Path $folder 'agents'); scripts = $repository; logs = (Join-Path $folder 'logs') }
    $settings['agents'] = @(@{ name = 'test'; harness = 'opencode'; addons = @() })
    [IO.Directory]::CreateDirectory($folder) | Out-Null
    $path = Join-Path $folder 'settings.json'
    ConvertTo-Json $settings -Depth 20 | Set-Content -LiteralPath $path
    $plan = Get-SetupPlan -ConfigPath $path -Repository $repository

    $build = Join-Path $folder 'build'
    Export-PlanFile $plan.ControlFiles $build
    Copy-Item -LiteralPath (Join-Path $plan.Harness.Folder 'Dockerfile') -Destination $build
    & docker build --pull --tag $tag --build-arg "HARNESS_IMAGE=$($plan.Images.harness)" --build-arg "CONTROL_IMAGE=$($plan.Images.control)" $build
    if ($LASTEXITCODE -ne 0) { throw 'The image of control could not be built.' }
    & docker run --rm --network none --user 0 --volume "$(Join-Path $PSScriptRoot 'inside.py'):/inside.py:ro" --entrypoint python3 $tag -B /inside.py
    if ($LASTEXITCODE -ne 0) { throw 'The lock of OpenCode failed its tests.' }
}
finally {
    if (Test-Path -LiteralPath $folder) { Remove-Item -LiteralPath $folder -Recurse -Force }
}
