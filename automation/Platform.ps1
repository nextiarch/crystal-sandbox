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

# Loads the file with everything that differs on this operating system, if there is one. Reading settings and planning need
# none of it, so those run anywhere. A script that calls sbx starts with Assert-PlatformSupported.

# The file for the system this runs on, whether or not it exists.
function Get-PlatformFile {
    $name = $IsWindows ? 'windows' : ($IsMacOS ? 'macos' : 'linux')
    Join-Path $PSScriptRoot 'platform' "$name.ps1"
}

# Stops on a system without a file: nobody has tested there that the sandboxes protect anything.
function Assert-PlatformSupported {
    param([string]$File = (Get-PlatformFile))
    if (Test-Path -LiteralPath $File -PathType Leaf) { return }
    throw "crystal-sandbox doesn't support this system yet: $([Runtime.InteropServices.RuntimeInformation]::OSDescription). README.md lists the supported ones. No sandbox was changed."
}

if (Test-Path -LiteralPath (Get-PlatformFile) -PathType Leaf) { . (Get-PlatformFile) }
