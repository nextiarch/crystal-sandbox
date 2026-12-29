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

# Finds text that belongs to one person's setup, so that it doesn't get into the repository again.
# tests/personal.psd1 holds the terms and the exceptions, and explains both.

# Returns one line per finding: the file, the line number and the rule. Never the text itself, because the output of a
# workflow run can be read by others.
function Find-PersonalText {
    param(
        [Parameter(Mandatory)][string]$Repository,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$File,
        [Parameter(Mandatory)][Collections.IDictionary]$List,
        [AllowEmptyCollection()][string[]]$Name = @()
    )
    # These have the same shape whoever they belong to, so they are looked for in every file.
    $shapes = [ordered]@{
        'an e-mail address'     = '[\w.%+-]+@(?!(?:[\w-]+\.)*example\.(?:com|org|net)\b)(?!github\.com:)(?:[\w-]+\.)+[A-Za-z]{2,}'
        "a user's folder"       = '(?i)[\\/]Users[\\/]+[\w.-]+'
        "a user's home folder"  = '/home/(?!agent\b)[\w.-]+'
    }
    foreach ($word in $Name) { $shapes["a name in names.local.txt"] = @($shapes["a name in names.local.txt"]; "(?i)$([regex]::Escape($word))") | Where-Object { $_ } }
    $used = [Collections.Generic.HashSet[string]]::new()
    foreach ($path in $File) {
        $isExcepted = $List.Exceptions.Contains($path)
        $number = 0
        foreach ($line in [IO.File]::ReadAllLines((Join-Path $Repository $path))) {
            $number++
            foreach ($rule in $shapes.Keys) {
                foreach ($pattern in $shapes[$rule]) { if ($line -cmatch $pattern) { "${path}:$number $rule" } }
            }
            # An add-on may name what it is for.
            if ($path -like 'addons/*') { continue }
            foreach ($term in $List.Terms) {
                if ($line -notmatch $term) { continue }
                if ($isExcepted) { $null = $used.Add($path) } else { "${path}:$number a term in personal.psd1" }
            }
        }
    }
    foreach ($path in $List.Exceptions.Keys) {
        if (-not $used.Contains($path)) { "personal.psd1 excepts $path, which has none of the terms: remove the exception" }
    }
}
