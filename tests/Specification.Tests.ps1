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

# Every requirement in docs/specification.md has one ID and names a check that exists, so that the list can be trusted.
BeforeAll {
    $repository = Split-Path -Parent $PSScriptRoot
    $specification = Get-Content -LiteralPath (Join-Path $repository 'docs/specification.md') -Raw
    $script:requirements = @([regex]::Matches($specification, '(?m)^\| ([A-Z]{3}-\d{2}) \| (.+) \| ([^|]+) \|\r?$') | ForEach-Object {
            [pscustomobject]@{ Id = $_.Groups[1].Value; Text = $_.Groups[2].Value; Checks = @($_.Groups[3].Value -split ',' | ForEach-Object Trim) }
        })
    $design = Get-Content -LiteralPath (Join-Path $repository 'docs/testing.md') -Raw
    $script:acceptance = @([regex]::Matches($design, '(?m)^\| (\d+) \| B? ?\|') | ForEach-Object { "T$($_.Groups[1].Value)" }) + 'T26'
}

Describe 'The specification' {
    It 'has requirements, and the design has acceptance tests' {
        $requirements.Count | Should -BeGreaterThan 50
        $acceptance.Count | Should -BeGreaterThan 20
    }
    It 'has no row that looks like a requirement but was not read' {
        [regex]::Matches($specification, '(?m)^\| [A-Z]{3}-\d+').Count | Should -Be $requirements.Count
    }
    It 'uses each ID once' {
        @($requirements | Group-Object Id | Where-Object Count -GT 1 | ForEach-Object Name) | Should -BeNullOrEmpty
    }
    It 'names only checks that exist' {
        $unknown = foreach ($requirement in $requirements) {
            foreach ($check in $requirement.Checks) {
                $name = $check.Trim('`')
                $known = $check -cin 'Setup', 'Build', 'Review' -or $check -cin $acceptance -or ($check -match '^`.+`$' -and
                    @('tests', 'tests/python', '.' | Where-Object { Test-Path -LiteralPath (Join-Path $repository $_ $name) -PathType Leaf }).Count -gt 0)
                if (-not $known) { "$($requirement.Id): $check" }
            }
        }
        $unknown | Should -BeNullOrEmpty
    }
    It 'mentions every acceptance test' {
        @($acceptance | Where-Object { $specification -cnotmatch "\b$_\b" }) | Should -BeNullOrEmpty
    }
}
