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

# The design's table says which tests are done by hand (marked B). Each needs steps in docs/manual-tests.md, or nobody can run it.
BeforeAll {
    $docs = Join-Path (Split-Path -Parent $PSScriptRoot) 'docs'
    # The numbers in the first column of the design's table, and whether each is marked B.
    $script:byHand = @{}
    foreach ($line in Get-Content -LiteralPath (Join-Path $docs 'testing.md')) {
        if ($line -match '^\| (\d+) \| (B?) ?\| ') { $byHand[[int]$Matches[1]] = $Matches[2] -eq 'B' }
    }
    # The numbers in the headings of the parts, and the text of the part each is in.
    $script:part = @{}
    $script:shared = @()
    $text = Get-Content -Raw -LiteralPath (Join-Path $docs 'manual-tests.md')
    foreach ($section in $text -split '(?m)^(?=## Part )' | Select-Object -Skip 1) {
        $null = $section -match '\A## Part \w+: .*\(tests? ([\d, ]+)\)'
        $numbers = @($Matches[1] -split ',' | ForEach-Object { [int]$_.Trim() })
        foreach ($number in $numbers) { $part[$number] = $section }
        if ($numbers.Count -gt 1) { $script:shared += $numbers }
    }
}

Describe 'The by-hand tests' {
    It 'are found in both documents' {
        $byHand.Count | Should -BeGreaterThan 20
        $part.Count | Should -BeGreaterThan 10
    }
    It 'have steps for every test the design marks B, and for no other' {
        $marked = @($byHand.Keys | Where-Object { $byHand[$_] } | Sort-Object)
        @($part.Keys | Sort-Object) | Should -Be $marked
    }
    It 'have steps of their own in a part with several tests' {
        foreach ($number in $shared) { $part[$number] | Should -Match "(?m)^- \*\*$number\*\* " -Because "test $number needs steps" }
    }
    It 'have steps in a part with one test' {
        foreach ($number in $part.Keys | Where-Object { $_ -notin $shared }) { $part[$number] | Should -Match '(?m)^- \S' -Because "test $number needs steps" }
    }
    It 'cover every test that the script does not run' {
        # Test-CrystalSandbox.ps1 runs these; the design's text above the table lists the same numbers.
        $script = 1, 2, 3, 4, 5, 6, 8, 9, 13, 19, 20, 26
        @($byHand.Keys | Where-Object { -not $byHand[$_] -and $_ -notin $script }) | Should -BeNullOrEmpty
    }
}
