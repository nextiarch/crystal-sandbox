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

BeforeAll {
    . (Join-Path $PSScriptRoot 'PersonalText.ps1')
    function Find-In([string]$Text, [string]$Path = 'docs/a.md', [string[]]$Name = @(), [hashtable]$Exceptions = @{}) {
        $file = Join-Path $TestDrive $Path
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $file) | Out-Null
        Set-Content -LiteralPath $file $Text
        @(Find-PersonalText -Repository $TestDrive -File $Path -List @{ Terms = @('\bgraphthing\b'); Exceptions = $Exceptions } -Name $Name)
    }
    # Put together here, so that the check doesn't find them in this file.
    $script:at = '@'
    $script:users = 'Users'
    $script:homes = 'home'
}

Describe 'Find-PersonalText' {
    It 'finds <What>' -ForEach @(
        @{ What = 'a term, whatever its case'; Text = { 'uses GraphThing here' }; Rule = 'a term in personal.psd1' }
        @{ What = 'an e-mail address'; Text = { "write to someone${at}company.co.uk" }; Rule = 'an e-mail address' }
        @{ What = 'a Windows user folder'; Text = { "C:\$users\someone\x" }; Rule = "a user's folder" }
        @{ What = 'a Windows user folder in JSON'; Text = { "C:\\$users\\someone\\x" }; Rule = "a user's folder" }
        @{ What = 'a user folder in a Unix path'; Text = { "/c/$users/someone" }; Rule = "a user's folder" }
        @{ What = 'a Linux home folder'; Text = { "/$homes/someone/x" }; Rule = "a user's home folder" }
    ) {
        Find-In "first line`n$(& $Text)" | Should -Be "docs/a.md:2 $Rule"
    }
    It 'accepts <What>' -ForEach @(
        @{ What = 'part of a longer word'; Text = { 'graphthings' } }
        @{ What = 'an example address'; Text = { "someone${at}example.com and a${at}mail.example.org" } }
        @{ What = 'git over SSH'; Text = { "git${at}github.com:owner/repo.git" } }
        @{ What = 'an action fixed to a commit'; Text = { "actions/checkout${at}3d3c42e5" } }
        @{ What = "the sandbox's own user"; Text = { "/$homes/agent/x" } }
        @{ What = 'a variable for the user folder'; Text = { '%USERPROFILE%\Sandboxes' } }
    ) {
        Find-In (& $Text) | Should -BeNullOrEmpty
    }
    It 'finds each name it is given, literally and whatever the case' {
        Find-In "red`nBLUE.sky`nbluexsky" -Name 'red', 'blue.sky' | Should -Be @('docs/a.md:1 a name in names.local.txt', 'docs/a.md:2 a name in names.local.txt')
    }
    It "doesn't repeat what it found" {
        Find-In "someone${at}company.com" | Should -Not -BeLike '*company*'
    }
    It 'lets an add-on use a term, but not an address or a name' {
        Find-In "graphthing`nsomeone${at}company.com`nred" -Path 'addons/x/README.md' -Name 'red' | Should -HaveCount 2
    }
    It 'lets an excepted file use a term, but not an address' {
        Find-In "graphthing`nsomeone${at}company.com" -Exceptions @{ 'docs/a.md' = 'why' } | Should -Be 'docs/a.md:2 an e-mail address'
    }
    It 'reports an exception nothing needs' {
        Find-In 'nothing' -Exceptions @{ 'docs/a.md' = 'why' } | Should -BeLike '*excepts docs/a.md*remove the exception'
    }
}
