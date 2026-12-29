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

# What is different on Windows. The file for another system defines the same functions; docs/development.md describes them.

# The system's name for messages, and whether upper and lower case matter in a path.
function Get-PlatformInfo { [pscustomobject]@{ Name = 'Windows'; CaseSensitive = $false } }

# What must be put right before setup can go on, one line each. The versions are Docker's requirements for sbx
# (docs.docker.com/sandboxes-cli/install/). sbx itself says when Windows Hypervisor Platform is off.
function Get-PlatformProblem {
    param([int]$Build = [Environment]::OSVersion.Version.Build, [string]$Processor = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture)
    if ($Build -lt 22000) { "Windows 11 is needed. This is Windows build $Build, and Windows 11 starts at 22000." }
    if ($Processor -ne 'X64') { "An x64 processor is needed. This machine has $Processor." }
}

# Makes a folder that only its user can open, if it doesn't exist. On Windows a new folder has the permissions of the one it
# is in, and the user's own folder, where the default settings put everything, is private already.
function Initialize-PlatformFolder {
    param([Parameter(Mandatory)][string]$Path)
    New-Item -ItemType Directory -Force -Path $Path | Out-Null
}
