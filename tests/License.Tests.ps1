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

# The notice that the appendix of the Apache License asks for. The files checked are those that can hold a comment; NOTICE and
# README.md cover the rest.
BeforeDiscovery {
    $repository = Split-Path -Parent $PSScriptRoot
    $script:files = @(& git -C $repository -c core.quotePath=false ls-files --cached --others --exclude-standard | Sort-Object -Unique |
            Where-Object { $_ -cmatch '\.(ps1|psd1|py|ya?ml|dockerfile)$|(^|/)(Dockerfile|launcher)$' -and (Test-Path -LiteralPath (Join-Path $repository $_) -PathType Leaf) })
}
BeforeAll {
    $script:repository = Split-Path -Parent $PSScriptRoot
    $script:owner = (Get-Content -LiteralPath (Join-Path $repository 'NOTICE'))[1]
    $license = [IO.File]::ReadAllText((Join-Path $repository 'LICENSE')).Replace("`r`n", "`n")
    $terms = $license.Substring($license.IndexOf('   Licensed under the Apache License', [StringComparison]::Ordinal)).TrimEnd() -split "`n" -replace '^ {3}', ''
    $script:notice = @($owner, '') + $terms
}

Describe 'The license notice' {
    It 'names the year and the owner in NOTICE' { $owner | Should -MatchExactly '^Copyright \d{4} \S.*$' }
    It 'is looked for in the files' -ForEach @{ Count = $files.Count } { $count | Should -BeGreaterThan 50 }
    It 'is in README.md' {
        [IO.File]::ReadAllText((Join-Path $repository 'README.md')).Replace("`r`n", "`n").Contains($notice -join "`n") | Should -BeTrue
    }
    It 'starts <_>, after the lines that must come first' -ForEach $files {
        $text = [IO.File]::ReadAllText((Join-Path $repository $_)).Replace("`r`n", "`n") -creplace '\A((#!|#Requires |# syntax=)[^\n]*\n)*\n?', ''
        $text.StartsWith((@($notice | ForEach-Object { "# $_".TrimEnd() }) -join "`n") + "`n`n", [StringComparison]::Ordinal) | Should -BeTrue
    }
}
