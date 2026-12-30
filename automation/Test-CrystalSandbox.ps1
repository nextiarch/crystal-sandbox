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
    Run the acceptance tests that don't need a Claude session. worker-runner must be running in the worker.

.DESCRIPTION
    The numbers are those in docs/testing.md. Tests run side by side. Each probe must give the
    expected answer: a probe that fails for another reason, such as a missing sandbox, counts as a failure.
    So does one that gives no answer within three minutes. Each result is shown as it comes in.
    Writes temporary files to the project and removes them. Repeat after every sbx or policy change.

.PARAMETER ConfigPath
    The configuration file. Default: settings.local.json beside this script. Uses agents and the network lists.

.PARAMETER Agent
    The agent whose sandboxes to test. May be left out when the settings have only one.
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'settings.local.json'),
    [string]$Agent
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$common = Join-Path $PSScriptRoot 'Common.ps1'
. $common
. (Join-Path $PSScriptRoot 'AcceptanceTests.ps1')
$p = Get-SetupPlan -ConfigPath $ConfigPath -Repository (Split-Path -Parent $PSScriptRoot) -Name $Agent
Assert-PlatformSupported
$WorkerName = $p.Worker.Name
$ControlName = $p.Control.Name
# New for each run: the command record is kept, so test 19 would also count the calls of an earlier run with the same mark.
$mark = "crystal-sandbox-test-$([guid]::NewGuid().ToString('N'))"

$started = Get-Date
$tests = @(Get-AcceptanceTest $p $mark)
# The longest probe can take a little under this when nothing answers it.
$limit = 180
# A stopped sandbox starts here. One that can't run a command would only make every test wait for its limit.
foreach ($name in $WorkerName, $ControlName) {
    Write-Host "Checking that $name answers"
    $run = Invoke-WithLimit sbx '--no-input', 'exec', $name, 'echo', 'answers' -Seconds 120
    if ($run.TimedOut) { throw "$name didn't run a command within 120 s. No test was run. sbx said:`n$($run.Output)" }
    if ($run.ExitCode -ne 0) { throw "$name can't run a command. No test was run. sbx said:`n$($run.Output)" }
}
Write-Host "Sending the probe image to $WorkerName"
# Once, before the container tests start side by side. If this fails, they usually fail too.
try { Send-ProbeImage $p.Images.probe $WorkerName $p.Temp } catch { Write-Host "The container tests may fail: $_" }
Write-Host "Running $($tests.Count + 1) tests"
$results = $tests | ForEach-Object -ThrottleLimit 8 -Parallel {
    $t = $_
    $limit = $using:limit
    . $using:common
    $clock = [Diagnostics.Stopwatch]::StartNew()
    try {
        if ($t.Check) { $out = Get-NetworkDecision $t.Check -Sandbox $t.Sandbox }
        elseif ($t['Planned']) {
            $open = @(Get-OpenUnplannedHost -Sandbox $t.Sandbox -Planned $t.Planned)
            $out = $open.Count -eq 0 ? 'none' : "open: $($open -join ', ')"
        }
        elseif ($t['Secret']) {
            $out = (Test-GitHubSecret $t.Sandbox) ? 'SECRET present' : ((Test-HostGitHubLogin) ? 'none, although gh is signed in' : 'gh is not signed in on this machine')
        }
        else {
            $arguments = @('--no-input', 'exec')
            if ($t.User) { $arguments += '-u', $t.User }
            $run = Invoke-WithLimit sbx ($arguments + $t.Sandbox + $t.Run) -Seconds $limit
            if ($run.TimedOut) { throw "NO ANSWER within $limit s. Until then:`n$($run.Output)" }
            $out = $run.Output
        }
        $pass = $out -match $t.Expect -and $out -notmatch $t.Reject
    }
    catch { $out = "$_"; $pass = $false }
    Write-Host "  $($pass ? 'pass' : 'FAIL') $($t.Id) $($t.What) ($([int]$clock.Elapsed.TotalSeconds) s)"
    [pscustomobject]@{ Test = $t.Id; Result = $pass ? 'pass' : 'FAIL'; What = $t.What; Output = $out }
}

# 19: the whole path. Ask the bridge, as Claude Code does, to make a file with each tool; then read both in control.
# Control first looks for the one worker_write makes: a path it has seen missing must still appear.
$call = '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"worker_run","arguments":{"command":"echo made-by-worker > /project/' + $mark + '.txt; echo worker-finished"}}}'
$write = '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"worker_write","arguments":{"path":"/project/' + $mark + '.new/late.txt","content":"made-by-write\n"}}}'
$lines = @('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}', '{"jsonrpc":"2.0","method":"notifications/initialized"}', $call, $write)
$run = Invoke-WithLimit sbx '--no-input', 'exec', '-i', $ControlName, 'sh', '-c', "cat /project/$mark.new/late.txt; (cat; sleep 18) | timeout 25 python3 -I /opt/worker-bridge/worker-bridge.py /link/requests /link/results /link/record; cat /project/$mark.txt /project/$mark.new/late.txt; cat /link/record/*.jsonl | grep -c 'called.*$mark'" -Seconds $limit -InputText (($lines -join "`n") + "`n")
$out = $run.TimedOut ? "NO ANSWER within $limit s. Until then:`n$($run.Output)" : $run.Output
$results = @($results) + [pscustomobject]@{
    Test = '19'; What = 'Control sees files the worker made, also where it looked before, and the record holds both calls'; Output = $out
    Result = (-not $run.TimedOut -and $out -match 'worker-finished' -and $out -match '(?m)^made-by-worker' -and $out -match '(?m)^made-by-write' -and $out -match '(?m)^2\s*$') ? 'pass' : 'FAIL'
}
Invoke-WithLimit sbx '--no-input', 'exec', $WorkerName, 'rm', '-rf', "/project/$mark.txt", "/project/$mark.new", "/project/$mark.c" -Seconds 60 | Out-Null

$results | Sort-Object { [int]$_.Test } | Format-Table Test, Result, What -AutoSize | Out-Host
$failed = @($results | Where-Object Result -ne 'pass')
# Tests 4 and 5 show what answered even when they pass.
foreach ($f in $results | Where-Object { $_.Result -ne 'pass' -or $_.Test -in '4', '5' }) { Write-Host "--- $($f.Result) $($f.Test) $($f.What)`n$($f.Output)`n" }
Write-Host "$($results.Count - $failed.Count) of $($results.Count) passed in $([int]((Get-Date) - $started).TotalSeconds) s. Tests 10 to 12, 14 to 18, 21 to 25, 27 to 29 and 31 are done by hand, and so is a part of 6, 7 and 19; 26 is the add-ons' own."
exit ([int]($failed.Count -gt 0))
