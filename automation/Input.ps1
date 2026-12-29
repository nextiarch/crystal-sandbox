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

# What every JSON file written by a person goes through before a value in it is used: settings and add-ons.
# Test-Json checks the schema; before 7.4 it used another library, which reads schemas differently.

# Every refusal reads the same. Problems are sentences that start with the key.
function Get-RefusalText {
    param([Parameter(Mandatory)][string]$File, [Parameter(Mandatory)][string[]]$Problem)
    "${File}: $($Problem -join ' ') Nothing was changed."
}

# Every piece of text in a value, with its key written as in 'agents[0].name'.
function Get-SettingText {
    param($Value, [string]$Key)
    if ($Value -is [string]) { [pscustomobject]@{ Key = $Key; Text = $Value } }
    elseif ($Value -is [Collections.IDictionary]) {
        foreach ($name in $Value.Keys) { Get-SettingText $Value[$name] ($Key ? "$Key.$name" : "$name") }
    }
    elseif ($Value -is [array]) {
        for ($i = 0; $i -lt $Value.Count; $i++) { Get-SettingText $Value[$i] "$Key[$i]" }
    }
}

# True when the text contains something shaped like a well-known token, a private key, or a password in a URL.
function Test-CredentialText {
    param([string]$Text)
    $shapes = @(
        'gh[pousr]_[A-Za-z0-9]{20,}', 'github_pat_[A-Za-z0-9_]{20,}', 'glpat-[A-Za-z0-9_-]{16,}'
        'sk-[A-Za-z0-9_-]{20,}', '(AKIA|ASIA)[A-Z0-9]{16}', 'AIza[A-Za-z0-9_-]{30,}', 'xox[a-z]-[A-Za-z0-9-]{10,}'
        'npm_[A-Za-z0-9]{30,}', 'pypi-[A-Za-z0-9_-]{40,}', 'dckr_pat_[A-Za-z0-9_-]{20,}'
        'eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}', '-----BEGIN ', '://[^/\s:@]*:[^/\s@]+@'
    )
    $Text -cmatch ($shapes -join '|')
}

# What is wrong at one place the schema refused, given as a JSON pointer such as '/agents/0/name'. The words come from
# the schema's own descriptions, because the validator's messages don't say what would be accepted.
function Get-SchemaProblem {
    param([Collections.IDictionary]$Schema, $Data, [string]$Pointer)
    $node = $Schema
    $value = $Data
    $key = ''
    $inside = ''
    foreach ($raw in @($Pointer -split '/' | Select-Object -Skip 1)) {
        $part = $raw.Replace('~1', '/').Replace('~0', '~')
        if ($value -is [array]) {
            $key += "[$part]"
            $node = $node['items']
            $value = $value[[int]$part]
        }
        else {
            $key = $key ? "$key.$part" : $part
            $known = $node['properties']
            $byPattern = $node['patternProperties']
            if ($null -ne $known -and $known.Contains($part)) { $node = $known[$part] }
            elseif ($null -eq $byPattern) { return "$($key ? $key : 'A key without a name') isn't a setting.$inside" }
            else {
                $pattern = @($byPattern.Keys | Where-Object { $part -cmatch $_ })
                if ($pattern.Count -eq 0) { return "$key isn't accepted. $($node['description'])" }
                $node = $byPattern[$pattern[0]]
            }
            $value = $value[$part]
        }
        if ($node.Contains('$ref')) { $node = $Schema['$defs'][($node['$ref'] -split '/')[-1]] }
        $inside = " $($node['description'])"
    }
    $name = $key ? $key : 'The file'
    if ($value -is [Collections.IDictionary] -and $node.Contains('required')) {
        $missing = @($node['required'] | Where-Object { -not $value.Contains($_) })
        if ($missing.Count -gt 0) { return "$name must have $($missing -join ', ')." }
    }
    "$name isn't accepted. $($node['description'])"
}

# Every place where the text doesn't match the schema, as sentences.
function Get-SchemaProblemList {
    param([string]$Json, $Data, [string]$SchemaFile)
    $schemaText = Get-Content -LiteralPath (Join-Path $PSScriptRoot $SchemaFile) -Raw
    # Any JSON object counts as a schema for Test-Json, and one without rules accepts everything.
    $rules = try { ConvertFrom-Json $schemaText -AsHashtable } catch { $null }
    if ($rules -isnot [Collections.IDictionary] -or $rules['type'] -cne 'object' -or $rules['additionalProperties'] -ne $false -or $rules['properties'] -isnot [Collections.IDictionary]) {
        throw "$SchemaFile in $PSScriptRoot isn't the schema that comes with crystal-sandbox, so nothing can be checked with it. Restore that file; your own settings belong in settings.local.json. Nothing was changed."
    }
    $found = $null
    $valid = Test-Json -Json $Json -Schema $schemaText -ErrorVariable found -ErrorAction SilentlyContinue
    if ($valid) { return }
    $pointers = @(foreach ($message in $found) {
            $match = [regex]::Match("$message", "(?s) at '(?<pointer>(/.*)?)'$")
            if ($match.Success) { $match.Groups['pointer'].Value }
        })
    # Test-Json also refuses what ConvertFrom-Json lets through, and then names no place.
    if ($pointers.Count -eq 0) { return "The file isn't accepted as JSON. Usual causes are a key that appears twice, a comment and an extra comma." }
    $pointers | Select-Object -Unique | ForEach-Object { Get-SchemaProblem $rules $Data $_ }
}

# Parses and checks a file's text and returns it as nested hashtables. Throws one message that names every problem found
# at that stage, and never prints a value that looks like a credential.
#   -File     Shown in messages.
#   -Schema   The schema's file name in this folder.
#   -Version  The schemaVersion accepted.
function ConvertFrom-CheckedJson {
    param(
        [Parameter(Mandatory)][string]$File, [Parameter(Mandatory)][AllowEmptyString()][string]$Json,
        [Parameter(Mandatory)][string]$Schema, [Parameter(Mandatory)][int]$Version
    )
    $data = $null
    # The parser's own message can repeat part of the file, so it isn't shown.
    try { $data = $Json | ConvertFrom-Json -AsHashtable -NoEnumerate }
    catch { throw (Get-RefusalText $File "The file isn't valid JSON.") }
    if ($data -isnot [Collections.IDictionary]) { throw (Get-RefusalText $File "The file isn't a JSON object.") }
    $found = $data['schemaVersion']
    if ($found -isnot [long] -or $found -ne $Version) {
        if ($Schema -eq 'settings.schema.json' -and -not $data.Contains('schemaVersion') -and $data.Contains('name')) {
            throw (Get-RefusalText $File "schemaVersion must be $Version. The file holds only one agent's settings: copy settings.example.json, and put what is here inside its agents.")
        }
        throw (Get-RefusalText $File "schemaVersion must be $Version, the only version accepted. docs/configuration.md describes it.")
    }
    $credentials = @(Get-SettingText $data '' | Where-Object { Test-CredentialText $_.Text })
    if ($credentials.Count -gt 0) {
        throw (Get-RefusalText $File @($credentials | ForEach-Object { "$($_.Key) looks like a credential, which must never be in this file." }))
    }
    $problems = @(Get-SchemaProblemList $Json $data $Schema)
    if ($problems.Count -gt 0) { throw (Get-RefusalText $File $problems) }
    $data
}
