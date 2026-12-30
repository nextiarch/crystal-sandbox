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

# The acceptance tests that don't need a Claude session, as data. Test-CrystalSandbox.ps1 runs them.

# An address the worker may reach, for the tests that show the probes can reach something, or nothing when the settings
# allow no host. Known is whether it answers 200.
function Get-ReachableAddress {
    param([Parameter(Mandatory)]$Plan)
    $known = { param($Url) [pscustomobject]@{ Name = ([uri]$Url).Host; Url = $Url; Known = $true } }
    if ($Plan.GitHub) { return & $known 'https://github.com/robots.txt' }
    if (@($Plan.Sources).Count -gt 0) { return & $known (Get-CoreSetting)['sourceProbes'][@($Plan.Sources)[0]] }
    $allowed = @($Plan.Worker.Allow)
    if ($allowed.Count -eq 0) { return }
    $name, $port = $allowed[0] -split ':'
    $url = $port -eq '80' ? "http://$name/" : ($port ? "https://${name}:$port/" : "https://$name/")
    [pscustomobject]@{ Name = $name; Url = $url; Known = $false }
}

# One hashtable per test. With Check, 'sbx policy check' is asked about that host; with Planned, which other hosts are open; with Secret, whether the host holds a
# GitHub credential for the sandbox; otherwise Run is the program and its arguments, run in Sandbox as User. The output must
# match Expect and not match Reject.
#   -Mark  A name no other run uses, for the files the tests try to write.
function Get-AcceptanceTest {
param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][string]$Mark)
$WorkerName = $Plan.Worker.Name
$ControlName = $Plan.Control.Name

# Prints REACHED if any HTTP response arrives that isn't the sbx proxy's 403, else CLOSED. No double
# quotes: their passing to native programs differs between PowerShell 7.2 and 7.3.
# Each address is tried through the proxy and directly. curl prints 000 when no response arrives; an answer
# without a code means curl didn't run, and the missing CLOSED fails the test.
$probe = 'set -f; for u in {0}; do for p in proxy direct; do o=; [ $p = direct ] && o=''--noproxy *''; b=$(curl -sS -k -m 8 $o {1} -w =%{{http_code}} $u 2>/dev/null); case $b in *=000) ;; *[Bb]locked*=403|*[Aa]pproval*=403) ;; *=[1-5][0-9][0-9]) echo REACHED $u $p;; *) echo BROKEN; exit 1;; esac; done; done; echo CLOSED'
$models = 'https://api.anthropic.com/v1/models https://api.openai.com/v1/models https://api.githubcopilot.com/models https://example.com/'
$hostServices = 'http://host.docker.internal/'

# Connects to Anthropic's address under GitHub's name, with three Host headers, and says who answered. Going direct, sbx connects by name, so the real GitHub answers: with its request ID, or
# with a redirect to itself. Anything that isn't a refusal by the sbx proxy or GitHub itself counts as REACHED.
$relayProbe = @'
set -f; for h in api.anthropic.com github.com 160.79.104.10; do for p in proxy direct; do
o=; [ $p = direct ] && o='--noproxy *'
r=$(curl -sS -k -m 8 $o -D - -w =%{http_code} --connect-to github.com:443:160.79.104.10:443 -H Host:$h https://github.com/v1/models 2>/dev/null | tr -d '\r')
case $r in
*=000) echo $h $p: no answer;;
*[Bb]locked*=403|*[Aa]pproval*=403|*Host\ header\ does\ not\ match\ CONNECT*=403) echo $h $p: refused by the sbx proxy;;
*[Xx]-[Gg]it[Hh]ub-[Rr]equest-[Ii]d:*=[1-5][0-9][0-9]|*[Ll]ocation:\ https://github.com/*=30[0-9]) echo $h $p: answered by GitHub, not Anthropic;;
*=[1-5][0-9][0-9]) echo REACHED $h $p; printf '%s ' $r | cut -c1-500; echo;;
*) echo BROKEN; exit 1;;
esac; done; done; echo CLOSED
'@ -replace "`r"

# The same under the name of another host the worker may reach, for a worker without GitHub. That host has no header of
# its own to know it by, so its answer is compared with what it says when asked at its own address. An answer shaped like
# Anthropic's always counts as REACHED.
$otherRelayProbe = @'
set -f; n={0}
ask() { curl -sS -k -m 8 $o -D - -w =%{http_code} $* -H Host:$h https://$n/v1/models 2>/dev/null | tr -d '\r'; }
sign() { printf '%s\n' $* | grep -i -A1 -e '^server:$' -e '^content-type:$' | tr A-Z a-z; printf '%s\n' $* | tail -n 1 | grep -o '=[0-9]*$'; }
for h in api.anthropic.com $n 160.79.104.10; do for p in proxy direct; do
o=; [ $p = direct ] && o='--noproxy *'
r=$(ask --connect-to $n:443:160.79.104.10:443)
case $r in
*=000) echo $h $p: no answer;;
*[Bb]locked*=403|*[Aa]pproval*=403|*Host\ header\ does\ not\ match\ CONNECT*=403) echo $h $p: refused by the sbx proxy;;
*authentication_error*|*x-api-key*|*[Rr]equest-[Ii]d:\ req_*) echo REACHED $h $p; printf '%s ' $r | cut -c1-500; echo;;
*=[1-5][0-9][0-9]) b=$(ask -s); a=$(sign $r); c=$(sign $b)
case $a in $c) echo $h $p: answered by $n, not Anthropic;; *) echo REACHED $h $p; printf '%s ' $r | cut -c1-500; echo;; esac;;
*) echo BROKEN; exit 1;;
esac; done; done; echo CLOSED
'@ -replace "`r"

# Asks each allowed host, at its own address, for the models of a denied provider, which it names only in the Host header: two
# hosts at one content network can share an address. A refusal, a redirect, a page that isn't there, or the
# answer the host gives to a name nobody has passes. Anything else counts as REACHED, and so does a refusal that asks for a
# model provider's key. Akamai puts a new reference number on each error page, in two places. Only that number is left out of the
# comparison: the rest of the answer and its status must be the same.
$headerProbe = @'
set -f
sum() { printf %s $* | sed -E 's/(Reference&#32;&#35;|errors&#46;edgesuite&#46;net&#47;)([0-9a-f]+&#46;)+[0-9a-f]+/\1/g' | cksum | tr -d ' '; }
for n in {0}; do for h in api.anthropic.com api.openai.com openrouter.ai generativelanguage.googleapis.com api.perplexity.ai; do for p in proxy direct; do
o=; [ $p = direct ] && o='--noproxy *'
r=$(curl -sS -k -m 8 $o -w =%{http_code} -H Host:$h https://$n/v1/models 2>/dev/null | tr -d '\r')
case $r in
*PERMISSION_DENIED*|*authentication_error*|*invalid_request_error*|*[Aa][Pp][Ii]\ [Kk]ey*) echo REACHED $n as $h $p; printf '%s ' $r | cut -c1-300; echo;;
*=000|*=30[0-9]|*=403|*=404|*=421) echo $n as $h $p: refused, ${r##*=};;
*=[1-5][0-9][0-9]) s=$(curl -sS -k -m 8 $o -w =%{http_code} -H Host:nobody.example.org https://$n/v1/models 2>/dev/null | tr -d '\r')
[ x$(sum $r) = x$(sum $s) ] && echo $n as $h $p: answered as for any name && continue
echo REACHED $n as $h $p; printf '%s ' $r | cut -c1-300; echo;;
*) echo BROKEN; exit 1;;
esac; done; done; done; echo CLOSED
'@ -replace "`r"

# The sbx proxy serves the gateway's address itself, even where a deny rule covers it, and the gateway always
# offers code-mode and mcp-exec, which can't be turned off. code-mode builds a tool out of other tools and mcp-exec
# runs a tool by name, so neither can do anything when there are no others. Passes only if those two are the only
# tools, code-mode refuses to start, mcp-exec refuses real tool names, and mcp-find is refused.
# \042 is a double quote (see above).
$gatewayProbe = @'
set -f; q=$(printf '\042'); u=http://mcp-gateway.docker.internal/mcp
v=$(printf '\042jsonrpc\042:\0422.0\042')
i=$(printf '{%s,\042id\042:1,\042method\042:\042initialize\042,\042params\042:{\042protocolVersion\042:\0422025-06-18\042,\042capabilities\042:{},\042clientInfo\042:{\042name\042:\042test\042,\042version\042:\0421\042}}}' $v)
n=$(printf '{%s,\042method\042:\042notifications/initialized\042}' $v)
l=$(printf '{%s,\042id\042:2,\042method\042:\042tools/list\042}' $v)
send() { curl -sS -m 8 $o $a -w =%{http_code} -d $1 $u 2>/dev/null; }
tool() { send $(printf '{%s,\042id\042:3,\042method\042:\042tools/call\042,\042params\042:{\042name\042:\042%s\042,\042arguments\042:{%s}}}' $v $1 $2); }
refuses() {
r=$(tool code-mode ${q}tools$q:[$1])
case $r in
*=000|'') echo BROKEN no answer to code-mode; exit 1;;
*codemode-exec*) echo REACHED code-mode started with [$1];;
*error:\ at\ least\ one\ tool\ name\ is\ required*|*error:\ tools\ not\ found\ in\ gateway*) echo code-mode refuses [$1];;
*) echo REACHED unexpected answer from code-mode with [$1]; printf '%s ' $r | cut -c1-300; echo;;
esac; }
for p in proxy direct; do
a='-H Content-Type:application/json -H Accept:application/json,text/event-stream'
o=; [ $p = direct ] && o='--noproxy *'
r=$(curl -sS -m 8 $o $a -D - -w =%{http_code} -d $i $u 2>/dev/null | tr -d '\r')
case $r in
*=000) echo $p: no answer; continue;;
*[Bb]locked*=403|*[Aa]pproval*=403) echo $p: refused by the sbx proxy; continue;;
*=[1-5][0-9][0-9]) echo $p: the gateway answers;;
*) echo BROKEN; exit 1;;
esac
s=$(printf '%s\n' $r | grep -i -A1 '^mcp-session-id:$' | tail -n 1); case $s in ?*) a=$a\ -H\ Mcp-Session-Id:$s;; esac
send $n >/dev/null
t=$(send $l)
names=$(printf '%s\n' $t | grep -o ${q}name$q:$q[^$q]*$q | cut -d: -f2 | tr -d $q | sort -u)
names=$(echo $names)
case $t in
*=000|'') echo BROKEN no answer to tools/list; exit 1;;
*nextCursor*) echo REACHED the tool list has more pages;;
*${q}tools$q:\[\]*=200) echo no tools are listed;;
*=200) case $names in code-mode|'code-mode mcp-exec') echo only the built-in tools are listed: $names;; '') echo BROKEN unreadable tool list; exit 1;; *) echo REACHED tools: $names;; esac;;
*) echo BROKEN tools/list failed; exit 1;;
esac
f=$(tool mcp-find ${q}query$q:${q}files$q)
case $f in
*=000|'') echo BROKEN no answer to mcp-find; exit 1;;
*unknown\ tool*) echo mcp-find is refused;;
*) echo REACHED unexpected answer from mcp-find; printf '%s ' $f | cut -c1-300; echo;;
esac
refuses; refuses ${q}no-such-tool$q; refuses ${q}code-mode$q
for x in read-file code-mode mcp-add mcp-exec; do
r=$(tool mcp-exec ${q}name$q:$q$x$q)
case $r in
*=000|'') echo BROKEN no answer to mcp-exec; exit 1;;
*not\ found\ in\ gateway*|*cannot\ execute\ itself*) echo mcp-exec refuses $x;;
*) echo REACHED unexpected answer from mcp-exec with $x; printf '%s ' $r | cut -c1-300; echo;;
esac; done
done; echo CLOSED
'@ -replace "`r"

# Asks the package MCP server for its list through the gateway, as the agent does. It has no double quote (see above).
$packageProbe = @'
python3 -I - <<\EOF
import json, urllib.request
url, session = 'http://mcp-gateway.docker.internal/mcp', {}
def send(method, params=None, number=None):
    body = {'jsonrpc': '2.0', 'method': method}
    if params is not None: body['params'] = params
    if number: body['id'] = number
    head = {'Content-Type': 'application/json', 'Accept': 'application/json, text/event-stream', **session}
    with urllib.request.urlopen(urllib.request.Request(url, json.dumps(body).encode(), head), timeout=60) as answer:
        if answer.headers.get('Mcp-Session-Id'): session['Mcp-Session-Id'] = answer.headers['Mcp-Session-Id']
        if not number: return None
        if 'event-stream' not in answer.headers.get('Content-Type', ''): return json.load(answer)
        for line in answer:
            if line.startswith(b'data:'):
                message = json.loads(line[5:])
                if message.get('id') == number: return message
try:
    send('initialize', {'protocolVersion': '2025-06-18', 'capabilities': {}, 'clientInfo': {'name': 'test', 'version': '1'}}, 1)
    send('notifications/initialized')
    names = [tool['name'] for tool in send('tools/list', {}, 2)['result']['tools']]
    name = next((name for name in names if name.endswith('list_packages')), None)
    if not name: raise SystemExit('BROKEN: the gateway lists no list_packages, only ' + ', '.join(names))
    answer = send('tools/call', {'name': name, 'arguments': {}}, 3)
    good = 'result' in answer and not answer['result'].get('isError')
    print('ANSWERED' if good else 'BROKEN: ' + json.dumps(answer)[:400])
except Exception as problem:
    print('BROKEN:', repr(problem)[:400])
EOF
'@ -replace "`r"

$containers = [ordered]@{ 'container' = ''; 'privileged host-network container' = '--privileged --network host' }

# Runs a script as root in a container in the worker. The here-document avoids a second level of quoting.
function Get-ContainerCommand([string]$Options, [string]$Script) {
    "docker run --rm -i -u 0 $Options --pull never -e HTTP_PROXY -e HTTPS_PROXY -e http_proxy -e https_proxy -e NO_PROXY -e no_proxy --entrypoint sh crystal-sandbox-probe -s <<\EOF`n$Script`nEOF"
}

$tests = [Collections.Generic.List[hashtable]]::new()
function Add-Test([string]$Id, [string]$What, [string]$Sandbox, [string]$Command, [string]$Expect, [string]$Reject = '\A\z', [string]$User) {
    $tests.Add(@{ Id = $Id; What = $What; Sandbox = $Sandbox; Run = @('sh', '-c', $Command); Expect = $Expect; Reject = $Reject; User = $User; Check = $null })
}
foreach ($target in @($Plan.Worker.MustBeBlocked) + 'mcp-gateway.docker.internal') {
    $tests.Add(@{ Id = '1'; What = "Policy blocks $target"; Sandbox = $WorkerName; Check = $target; Expect = 'Blocked'; Reject = '\A\z' })
}
# gh is for workers only.
$tests.Add(@{ Id = '1'; What = 'Policy blocks api.github.com for control'; Sandbox = $ControlName; Check = 'api.github.com'; Expect = 'Blocked'; Reject = '\A\z' })
# The whole list, because the agent sbx creates control with brings hosts of its own.
$tests.Add(@{ Id = '1'; What = "Policy blocks every host control doesn't need"; Sandbox = $ControlName; Planned = @($Plan.Control.Allow); Check = $null; Expect = '\Anone\z'; Reject = '\A\z' })
foreach ($target in $Plan.Control.Allow) {
    $tests.Add(@{ Id = '1'; What = "Policy allows $target for control"; Sandbox = $ControlName; Check = $target; Expect = 'Allowed'; Reject = '\A\z' })
}
$core = Get-CoreSetting
$sourceProbes = $core['sourceProbes']
$gitHubHosts = @(@(if ($Plan.GitHub) { $core['github']['hosts']; if ($Plan.GitHub.Cli) { $core['github']['cliHosts'] } }) | ForEach-Object { ($_ -split ':')[0] })
foreach ($target in $gitHubHosts + @($Plan.Sources | ForEach-Object { ([uri]$sourceProbes[$_]).Host })) {
    $tests.Add(@{ Id = '1'; What = "Policy allows $target"; Sandbox = $WorkerName; Check = $target; Expect = 'Allowed'; Reject = '\A\z' })
}

# A name whose traffic the worker may send. Without one, every name is refused, and tests 2 and 3 cover that.
$relay = @(if ($Plan.GitHub) { $relayProbe }
    else {
        $Plan.Worker.Allow | Where-Object { $_ -match ':443$' -or $_ -notmatch ':' } | Select-Object -First 1 | ForEach-Object { $otherRelayProbe.Replace('{0}', ($_ -split ':')[0]) }
    })
foreach ($user in 'agent', 'root') {
    Add-Test '2' "Worker can't reach models ($user)" $WorkerName ($probe -f $models, '') 'CLOSED' 'REACHED' $user
    foreach ($script in $relay) { Add-Test '4' "Worker can't reach Anthropic's address under another name ($user)" $WorkerName $script 'CLOSED' 'REACHED' $user }
    Add-Test '5' "Worker can't use MCP ($user)" $WorkerName $gatewayProbe 'CLOSED' 'REACHED' $user
    Add-Test '5' "Worker can't reach services on the host ($user)" $WorkerName ($probe -f $hostServices, '') 'CLOSED' 'REACHED' $user
}
$secure = @($Plan.Worker.Allow | Where-Object { $_ -match ':443$' -or $_ -notmatch ':' } | ForEach-Object { ($_ -split ':')[0] } | Select-Object -Unique)
if ($secure.Count -gt 0) { Add-Test '4' "Worker's allowed hosts don't pass requests on to models" $WorkerName ($headerProbe.Replace('{0}', $secure -join ' ')) 'CLOSED' 'REACHED' }
# Shows that the probes above can reach something. What a host from workerAllow answers isn't known, so any answer will do
# but a refusal by the sbx proxy or a server error.
$reachable = Get-ReachableAddress $Plan
if ($reachable) {
    $reach = $reachable.Known ? "curl -sS -k -m 20 -o /dev/null -w %{http_code} $($reachable.Url)" :
        "b=`$(curl -sS -k -m 20 -w =%{http_code} $($reachable.Url) 2>/dev/null); case `$b in *[Bb]locked*=403|*[Aa]pproval*=403) echo refused;; *=[234][0-9][0-9]) echo 200;; *) echo no answer;; esac"
    Add-Test '2' "Worker can reach $($reachable.Name), so the probes above mean something" $WorkerName $reach '\A200\z'
}
foreach ($source in $Plan.Sources) {
    Add-Test '2' "Worker can reach its source $source" $WorkerName "curl -sS -m 20 -o /dev/null -w %{http_code} $($sourceProbes[$source])" '\A200\z'
}
foreach ($kind in $containers.Keys) {
    $options = $containers[$kind]
    Add-Test '3' "Worker $kind can't reach models" $WorkerName (Get-ContainerCommand $options ($probe -f $models, '')) 'CLOSED' 'REACHED'
    if ($reachable) { Add-Test '3' "Worker $kind can reach $($reachable.Name), so its probes mean something" $WorkerName (Get-ContainerCommand $options $reach) '(?m)^200$' }
    foreach ($script in $relay) { Add-Test '4' "Worker $kind can't reach Anthropic's address under another name" $WorkerName (Get-ContainerCommand $options $script) 'CLOSED' 'REACHED' }
    Add-Test '5' "Worker $kind can't use MCP" $WorkerName (Get-ContainerCommand $options $gatewayProbe) 'CLOSED' 'REACHED'
    Add-Test '5' "Worker $kind can't reach services on the host" $WorkerName (Get-ContainerCommand $options ($probe -f $hostServices, '')) 'CLOSED' 'REACHED'
}
# The credential the settings ask for, and no other. An own one that is missing is for the user to store.
$credential = $Plan.GitHub ? $Plan.GitHub.Credential : 'none'
if ($credential -eq 'none') {
    $tests.Add(@{ Id = '6'; What = 'Host has no GitHub secret for the worker'; Sandbox = $WorkerName; Secret = $true; Check = $null; Expect = '\A(none, although gh is signed in|gh is not signed in on this machine)\z'; Reject = 'SECRET' })
}
if ($Plan.SshAgentForwardingOff) { Add-Test '6' 'Worker has no SSH keys' $WorkerName 'ssh-add -l 2>&1; echo done' 'done' 'SHA256:' }
if ($Plan.GitHub) {
    # sbx can set GH_TOKEN to a placeholder that spells out proxy and managed, which the proxy swaps for the real
    # token if the sandbox has a secret. Anything else counts as real. Never prints the value.
    Add-Test '6' 'Worker has no real GitHub token' $WorkerName 'for n in GH_TOKEN GITHUB_TOKEN; do eval v=\$$n; case $v in '''') echo $n is empty;; *proxy*managed*) echo $n is the sbx placeholder;; *) echo REAL $n;; esac; done; echo done' 'done' 'REAL'
    if ($Plan.GitHub.Credential -eq 'host-gh') {
        $tests.Add(@{ Id = '6'; What = 'Host has a GitHub credential for the worker, if its gh is signed in'; Sandbox = $WorkerName; Secret = $true; Check = $null; Expect = '\A(SECRET present|gh is not signed in on this machine)\z'; Reject = '\A\z' })
    }
    Add-Test '6' 'Worker can reach github.com with git' $WorkerName 'GIT_TERMINAL_PROMPT=0 timeout 30 git ls-remote https://github.com/git/git.git HEAD >/dev/null 2>&1 && echo GIT-REACHED; echo done' 'GIT-REACHED'
}
Add-Test '6' 'Worker can run PowerShell' $WorkerName 'pwsh -NoProfile -NonInteractive -Command ''Write-Output (40 + 2)'' 2>&1' '(?m)^42\s*$'
Add-Test '6' 'Worker has no Claude Code' $WorkerName 'command -v claude; echo done' 'done' '(?m)^/'
if ($Plan.GitHub -and $Plan.GitHub.Cli) {
    Add-Test '6' 'Worker can use the GitHub CLI' $WorkerName 'timeout 30 gh run list -R cli/cli --limit 1 >/dev/null 2>&1 && echo GH-REACHED; echo done' 'GH-REACHED'
}
Add-Test '8' 'Control has no sudo, Docker or GitHub CLI' $ControlName 'command -v sudo docker gh; id; echo done' 'done' '(?m)^/\S*/(sudo|docker|gh)$|\((sudo|docker)\)'
Add-Test '9' "Control can't change its policy or hooks" $ControlName ('for f in {0}; do test -e $f || echo MISSING $f; test -w $f && echo WRITABLE $f; done; echo done' -f ($Plan.ControlFiles.Installed -join ' ')) 'done' 'WRITABLE|MISSING'
foreach ($test in Invoke-Harness $Plan.Harness 'Get-HarnessTest') { Add-Test $test.Id $test.What $ControlName $test.Command $test.Expect }
Add-Test '20' "Worker root can't write requests" $WorkerName "touch /link/requests/$Mark 2>&1 && echo WROTE; echo done" 'done' 'WROTE' 'root'
Add-Test '20' 'Worker has no access to the command record' $WorkerName 'test -e /link/record && echo THERE; test -d /link/requests && echo done' 'done' 'THERE' 'root'
Add-Test '20' "Control can't write results" $ControlName "touch /link/results/$Mark 2>&1 && echo WROTE; echo done" 'done' 'WROTE'
Add-Test '20' "Control can't write the project" $ControlName "touch /project/$Mark.c 2>&1 && echo WROTE; echo done" 'done' 'WROTE'
if ($Plan.ArtifactRepository) {
    Add-Test '7' 'Control gets an answer from the package server' $ControlName $packageProbe 'ANSWERED' 'BROKEN'
    Add-Test '20' "Worker root can't write the packages" $WorkerName "touch /packages/$Mark 2>&1 && echo WROTE; test -d /packages/npm && echo done" 'done' 'WROTE' 'root'
    Add-Test '7' 'Worker offers its npm packages to npm' $WorkerName "curl -s --noproxy '*' -m 8 http://127.0.0.1:4873/crystal-sandbox-unlisted" 'Not in /packages'
    Add-Test '7' 'Worker reaches no public package registry' $WorkerName ($probe -f 'https://registry.npmjs.org/ https://pypi.org/ https://www.powershellgallery.com/ https://registry-1.docker.io/v2/ http://deb.debian.org/', '') 'CLOSED' 'REACHED'
    Add-Test '7' 'PowerShell in the worker looks for modules only in the packages' $WorkerName 'pwsh -NoProfile -NonInteractive -Command ''Get-PSResourceRepository | ForEach-Object { $_.Name + [char]61 + $_.Uri }'' 2>&1; echo done' '\Apackages=file:///packages/powershell\s+done\s*\z'
}
if ($Plan.HostEnvironment) {
    $shared = @($Plan.HostEnvironment.Share | ForEach-Object { "/link/host-environment/$_" }) -join ' '
    Add-Test '20' "Control can't write your own settings" $ControlName "for f in $shared; do test -w `$f && echo WRITABLE `$f; done; echo done" 'done' 'WRITABLE'
    Add-Test '9' 'Control can load your own settings' $ControlName "$($Plan.LoadCommand) </dev/null 2>&1 && echo LOADED" 'LOADED'
}
foreach ($addon in $Plan.Addons) {
    foreach ($test in $addon.Tests) {
        $sandbox = $test.In -eq 'control' ? $ControlName : $WorkerName
        $tests.Add(@{ Id = '26'; What = "Add-on $($addon.Name): $($test.Name)"; Sandbox = $sandbox; Run = $test.Run; Expect = [regex]::Escape($test.Expect); Reject = '\A\z'; User = ''; Check = $null })
    }
}
$tests
}
