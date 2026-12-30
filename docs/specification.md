# Specification

This document lists the requirements of crystal-sandbox and the check for each one. [Security model](security.md) and [Architecture](architecture.md) explain the design behind them.

## Format

"Must" marks a requirement. Each requirement has a permanent ID, and a new one takes the next free number. A dropped requirement keeps its row with the text "Withdrawn" and the reason. [Architecture](architecture.md#terms) defines the terms.

| Value in "Checked by" | Meaning |
|---|---|
| `T4` | Acceptance test 4 in [Testing](testing.md#acceptance-tests). The script runs it, or a person follows the [manual steps](manual-tests.md) |
| `Settings.Tests.ps1`, `test_host_environment.py` | Unit tests in `tests/` or `tests/python/` |
| Setup | Setup checks the requirement on every run and stops when it fails |
| Build | The image build enforces the requirement, or fails |
| Review | A person checks the requirement when the code changes |

## Change a requirement

1. Name the affected requirements by ID in the issue or the pull request.
2. Write the new or changed requirements first, each with its check.
3. Change the code, the tests, the affected documents and this file in one pull request, and explain the reason there.

**A change to SEC-01 to SEC-05 changes the purpose of the project.** It needs agreement in an issue before any code.

## Purpose and separation

| ID | Requirement | Checked by |
|---|---|---|
| SEC-01 | The sandbox that can reach a model must never execute code the model wrote | T10, T15, T21 |
| SEC-02 | The sandbox that executes code the model wrote must never reach a model provider or an MCP server. SEC-09 covers models in downloads | T1, T2, T3, T4, T5, T15 |
| SEC-03 | SEC-01 and SEC-02 must hold whatever the model decides to do, also for root and for privileged containers in the worker | T2, T3, T4, T5 |
| SEC-04 | The worker must let projects use Docker | T3, T7 |
| SEC-05 | No setting and no add-on may loosen a rule of the core | `Settings.Tests.ps1`, `Addons.Tests.ps1` |
| SEC-06 | No two sandbox pairs may have a sandbox in common, or a folder that either can write | `Settings.Tests.ps1` |
| SEC-07 | An agent must run only in control, and must use the worker for every code write and execution | T6, T10, T15 |
| SEC-08 | A control must be able to hold many agent instances, as top-level peers or as one agent with subagents. The same policy must apply to each | T17, Review |
| SEC-09 | With `artifactRepository` in the settings, the worker must get packages and images only as files from the artifact repository, through control. The repository is the layer that keeps models out, and its owner decides what it serves | Review |

For SEC-08, T17 covers subagents. Peers are checked by review. The communication protocol between top-level instances is up to the user to define. All instances in one control share its worker and `/project`, and nothing keeps two of them from changing the same file.

## Control

| ID | Requirement | Checked by |
|---|---|---|
| CTL-01 | Control must offer the model no tool that runs a command or writes a file in control | T10 |
| CTL-02 | The launcher must start the harness with a fixed list of built-in tools | T10, Review |
| CTL-03 | Control must have no sudo, Docker, `gh` or setuid files | T8, Build |
| CTL-04 | The user `agent` must be able to read the policy and unable to change it, the launcher, the bridge or the files of add-ons | T9, Build |
| CTL-05 | Bypass mode and auto mode must be off, also when asked for at the start | T11, `Addons.Tests.ps1` |
| CTL-06 | Only the managed policy may decide which tools run, ask or are refused | T11, `Addons.Tests.ps1` |
| CTL-07 | A gateway tool that no rule names must ask before each call, and so must `mcp-exec` | T16, T17 |
| CTL-08 | `code-mode`, `code-mode-run`, attaching MCP servers, and publishing or changing artifacts and Claude Docs must be refused | T18, `Addons.Tests.ps1` |
| CTL-09 | The bridge must be the only local command that can be an MCP server | T13 |
| CTL-10 | The gateway must run in static mode, with only the servers that the settings and add-ons name | T11, Setup |
| CTL-11 | The harness must start in a folder that the worker cannot write | T21 |
| CTL-12 | Control must run only hooks that a person accepted, in an add-on, one by one, or with a loader of their own | T12, T21, T27 |
| CTL-13 | Control must refuse every remote MCP server that is neither the gateway nor named by address in `remoteMcpServers` | T11, `Addons.Tests.ps1` |
| CTL-14 | `/cd` must be refused in Claude Code, so that a session cannot move into a folder that the worker writes | `Addons.Tests.ps1` |
| CTL-15 | `mcp-exec` must not run a tool that the policy denies unless the user approves the call | T31 |

## Worker

| ID | Requirement | Checked by |
|---|---|---|
| WRK-01 | The worker must have no Claude Code and no MCP servers | T5, T6, Build |
| WRK-02 | The worker must give the tools every project gets: bash, git, Python, curl, Docker and PowerShell 7 | T6, Build |
| WRK-03 | `packages` in the settings must add Debian packages, and nothing else, to the worker's image | `Plan.Tests.ps1`, `Settings.Tests.ps1` |
| WRK-04 | The runner must start on each start of the worker, and only one may run | `automation/Install-CrystalSandbox.ps1`, `automation/Test-WorkerKit.ps1` |
| WRK-05 | The worker must keep running when no session is open | `automation/Test-WorkerKit.ps1` |

## Between control and the worker

| ID | Requirement | Checked by |
|---|---|---|
| LNK-01 | Requests must be read-only in the worker. Results and the project must be read-only in control | T20, Setup |
| LNK-02 | The bridge must offer exactly `worker_run`, `worker_read` and `worker_write` | `test_bridge_and_runner.py` |
| LNK-03 | The bridge must run nothing itself, and the runner must open no network connection | Review |
| LNK-04 | The bridge must treat results as untrusted, and refuse links, special files and results above 2,000,000 bytes | `test_bridge_and_runner.py` |
| LNK-05 | A request nobody picks up within 15 seconds must end with a message that the worker is not running | `test_bridge_and_runner.py` |
| LNK-06 | A command must stop at its timeout, which is 120 seconds by default and 3,600 at most | `test_bridge_and_runner.py` |
| LNK-07 | Cancelling a call must stop its command | `test_bridge_and_runner.py` |
| LNK-08 | A request from before a restart of the runner must be reported and never run again | `test_bridge_and_runner.py` |
| LNK-09 | Output above 30,000 bytes must be cut in the middle, with its start and end kept | `test_bridge_and_runner.py` |
| LNK-10 | Replacing text must change the file only when the old text occurs exactly once | `test_bridge_and_runner.py` |
| LNK-11 | A file that `worker_write` makes must be visible in control, also at a path control looked for before | T19, `test_bridge_and_runner.py` |
| LNK-12 | The bridge must record each call for the worker before it sends the request, with its time, tool and complete arguments, and record how the call ended | T19, `test_bridge_and_runner.py` |
| LNK-13 | A call that the bridge cannot record must not reach the worker | `test_bridge_and_runner.py` |
| LNK-14 | The worker must have no access to the record | T20, Setup |

## Network

The lists are in `automation/core.psd1` and in each harness's `harness.psd1`.

| ID | Requirement | Checked by |
|---|---|---|
| NET-01 | The worker must reach only what `github`, `sources` and `workerAllow` open, or a person approves in `sbx` | T1, T2 |
| NET-02 | The hosts in `workerDenyCommon` must be denied to every worker from its first start | T1, `Settings.Tests.ps1` |
| NET-03 | Setup must refuse a `workerAllow` that names a host in `workerDenyCommon`, `workerNever`, `mustBeBlocked` or the agent's `workerDeny` | `Settings.Tests.ps1` |
| NET-04 | Setup must stop while any host in `mustBeBlocked` is open for every sandbox | Setup |
| NET-05 | Control must reach only the hosts its harness and add-ons name. Setup must deny every other host that `sbx` opens for it | T1, `ControlNetwork.Tests.ps1` |
| NET-06 | No add-on may open a host in `controlNever` for control | `Addons.Tests.ps1` |
| NET-07 | An answer from `sbx` that is not clearly "allowed" or "blocked" must be an error | `Common.Tests.ps1` |
| NET-08 | The core must deny every worker each address range and endpoint that Anthropic publishes for the Claude API, and the other hosted model endpoints it knows. Setup must refuse them in `workerAllow` | `Settings.Tests.ps1` |
| NET-09 | An allowed host must not relay a request to a denied model provider that is named in the `Host` header | T4 |
| NET-10 | The worker must have no network connection to the artifact repository, and the deny rule for host services must stay | T1, T5 |
| NET-11 | A host that setup opened must close when the settings no longer name it, and each deny rule must stay | `Common.Tests.ps1`, `Plan.Tests.ps1` |
| NET-12 | Setup must keep an allow rule that a person added for the worker, and must name it | `Plan.Tests.ps1`, Review |
| NET-13 | The included repository must serve only files of the names in `artifactRepository.allow`. Setup must stop when it serves an unlisted name | `ArtifactRepository.Tests.ps1`, Setup |
| NET-14 | The package MCP server must run no code of a package, must check each file against its published hash, and must write only to the agent's `packages` folder | `test_packages.py`, `ArtifactRepository.Tests.ps1`, Review |
| NET-15 | The worker must see `packages` read-only, and must reach no public registry while an artifact repository is set | T7, T20 |
| NET-16 | Only the user can accept the licence of the included repository. Setup must never store the password of its administrator | `ArtifactRepository.Tests.ps1`, Review |
| NET-17 | After setup registers the package MCP server, it must load the server into a control that exists, because [a new registration replaces the one that control uses](https://docs.docker.com/ai/sandboxes/mcp-gateway/) | T7, `ArtifactRepository.Tests.ps1` |
| NET-18 | The worker's PowerShell must look for modules only in `packages` while an artifact repository is set | T7, `ArtifactRepository.Tests.ps1` |
| NET-19 | The included repository must refuse an unlisted PowerShell module in both forms of its address, and setup must stop when it does not | `ArtifactRepository.Tests.ps1`, Setup |

### Downloads of the worker

Control reaches the artifact repository through an MCP server, as it reaches every other service. Files reach the worker through a shared folder.

| Step | Component | Action |
|---|---|---|
| 1 | Agent in control | Calls the package MCP server through the Docker MCP gateway, and the user approves the call |
| 2 | Package MCP server on the host | Gets the files and their dependencies from the artifact repository, and checks each file against its published hash |
| 3 | Package MCP server on the host | Writes the files to the agent's `packages` folder |
| 4 | Worker | Installs from `/packages`, which is read-only there |

| Decision | Reason |
|---|---|
| Nexus Repository Community Edition is the default repository | It is free, and it serves npm, PyPI, PowerShell modules and Docker with rules for names |
| The default rules serve only the names that the user lists | A new setup delivers no model and no model runner |
| The package MCP server uses the npm, PyPI, NuGet v2 and Docker protocols | Any repository with these protocols works after a change of its addresses |
| The package MCP server offers no tool that changes the repository or its rules | The agent can request a package and cannot approve one |
| Debian packages come from `packages` in the settings, at the image build | The running worker needs no Debian source |

Access that the user grants is the user's decision and risk.

## Settings

The keys and their forms are in [Configuration](configuration.md) and `automation/settings.schema.json`.

| ID | Requirement | Checked by |
|---|---|---|
| CFG-01 | One settings file must describe every agent, and only `schemaVersion`, `host` and the names of the agents are required | `Settings.Tests.ps1` |
| CFG-02 | The example file must give a working agent without a change | `Settings.Tests.ps1` |
| CFG-03 | A key in an agent must replace the same key in `defaults`. `images` is the exception, where an agent replaces single jobs | `Settings.Tests.ps1` |
| CFG-04 | Unknown keys, double keys and values of another form must be refused and never corrected | `Settings.Tests.ps1` |
| CFG-05 | A refusal must name the file, the key and the problem, report every problem at once, and say that nothing was changed. Problems in the values are reported once the form of the file is right, and conflicts with add-ons after those | `Settings.Tests.ps1`, `Addons.Tests.ps1` |
| CFG-06 | A value that looks like a credential must be refused without being shown | `Settings.Tests.ps1`, `Addons.Tests.ps1` |
| CFG-07 | From release 0.01 on, a change within one `schemaVersion` may only add optional keys or values, or refuse a value that lets the worker reach or download a model, or that exposes a sign-in | Review |
| CFG-08 | A choice that belongs to the user must be a setting that setup carries out, with a value that leaves things alone | Review |
| CFG-09 | The settings, the scripts, the logs and the add-ons must be outside every agent's folder | `Settings.Tests.ps1`, `Addons.Tests.ps1`, Setup |
| CFG-10 | `allowTools` must accept only tools named in full, and none that the core or an add-on asks about or denies | `Settings.Tests.ps1`, `Addons.Tests.ps1` |
| CFG-11 | `remoteMcpServers` must accept only `https` addresses with a host name, and no wildcard, sign-in, query or IP address | `Settings.Tests.ps1` |
| CFG-12 | Setup must stop when the file that checks the settings is not the schema of the project | `Settings.Tests.ps1` |

## GitHub

| ID | Requirement | Checked by |
|---|---|---|
| GIT-01 | Without `github`, or with `false`, setup must open no GitHub host and must treat the credential as `none` | `Settings.Tests.ps1`, `Common.Tests.ps1` |
| GIT-02 | `cli` must decide whether the worker gets `gh` and the hosts it needs | T6, `Settings.Tests.ps1` |
| GIT-03 | `credential` must decide which GitHub secret the worker has. `host-gh`: setup stores the token of the host's `gh` as an `sbx` secret on the host, scoped to the worker, unless the worker has one. `own`: setup keeps the user's secret, and says so when there is none. `none`: setup removes the worker's secret | T6, `Common.Tests.ps1` |
| GIT-04 | Setup must never show a token or put it in a sandbox, a file or a log | T6, `Common.Tests.ps1` |
| GIT-05 | Setup must never set or remove a secret that all sandboxes share | `Plan.Tests.ps1` |
| GIT-06 | Control must have no access to GitHub | T1, T8 |
| GIT-07 | Setup must report each removal of a secret and add it to the security record. It must stop when the secret is still there afterwards | `Common.Tests.ps1` |
| GIT-08 | With `none`, setup must warn when all sandboxes share a GitHub secret, because the worker can still use that one | `Common.Tests.ps1` |

## Harnesses

| ID | Requirement | Checked by |
|---|---|---|
| HRN-01 | Everything only one harness needs must be in `harnesses/<name>` | `Harness.Tests.ps1`, Review |
| HRN-02 | `claude` must be the harness when the settings name none | `Harness.Tests.ps1` |
| HRN-03 | A harness must have a policy that refuses commands and file changes in control, and tests of its own that show it | T29, `Harness.Tests.ps1` |
| HRN-04 | A harness must refuse to start, or its image must fail to build, when its policy cannot be read | Build, `test_opencode_launcher.py` |
| HRN-05 | A setting or add-on that a harness cannot lock must be refused for it | `OpenCode.Tests.ps1` |

## The user's own harness settings

| ID | Requirement | Checked by |
|---|---|---|
| ENV-01 | `hostEnvironment` must share only what its list names, read-only | `HostEnvironment.Tests.ps1` |
| ENV-02 | Setup must warn when a shared item is known to hold conversations or data of plugins | `HostEnvironment.Tests.ps1` |
| ENV-03 | With the harness's own loader, a new or changed hook must run only after a person at the terminal types `yes` | T27, `test_host_environment.py` |
| ENV-04 | No event that can approve a tool call may carry a hook, and the harness's own loader must drop output that could approve or change one | `test_host_environment.py`, `Addons.Tests.ps1` |
| ENV-05 | A change in a shared folder must reach control without a rebuild, and the user must be told | T27, `test_host_environment.py` |
| ENV-06 | When a shared file cannot be read, control must keep its last copy and say so once | `test_host_environment.py` |
| ENV-07 | Of the user's plugins from a marketplace, only skills may be copied | T28, `test_host_environment.py` |
| ENV-08 | A loader of the user's own must be accepted by the user, and again after each change | `HostEnvironment.Tests.ps1` |
| ENV-09 | Setup must refuse to share a file that holds the harness's sign-in, or a folder that contains it | `HostEnvironment.Tests.ps1` |

## Add-ons

| ID | Requirement | Checked by |
|---|---|---|
| ADD-01 | Whatever belongs to one person, company or service must be an add-on or a setting | `PersonalText.Tests.ps1`, Review |
| ADD-02 | An agent without add-ons must work, and pass every test that applies to it | `Addons.Tests.ps1`, Review |
| ADD-03 | An add-on may only add what `addon.schema.json` lists. Everything under [Restrictions](addons.md#restrictions) must be refused | `Addons.Tests.ps1` |
| ADD-04 | Setup must show an add-on that is new or has changed, and use it only after a `yes` or with `-AcceptAddons` | `Plan.Tests.ps1` |
| ADD-05 | Setup must build from the same bytes it checked and showed | Review |
| ADD-06 | Setup must never run an add-on's code on the host | Review |
| ADD-07 | The same settings and add-ons must always give the same files | `Addons.Tests.ps1` |
| ADD-08 | An add-on can bring tests, which must run with the acceptance tests | T26, `Plan.Tests.ps1` |
| ADD-09 | The add-ons `cloudflare` and `aws` must be off by default and ask before a call that can change the account | T22, T24, `ShippedAddons.Tests.ps1` |

## Setup and the host

| ID | Requirement | Checked by |
|---|---|---|
| SET-01 | Every script must be safe to run again, and do only what is missing | Review |
| SET-02 | The installer must show each change to the whole machine and make it only after a `yes` or with `-AcceptHostChanges` | `Plan.Tests.ps1`, Review |
| SET-03 | The scripts must stop on an unsupported system before they write a file, or change a sandbox or a setting of the computer | `Platform.Tests.ps1`, `ConfigPath.Tests.ps1` |
| SET-04 | The installer and setup must stop where a company manages Docker Sandboxes, before they change a sandbox or a setting of the machine | `Plan.Tests.ps1` |
| SET-05 | Setup must find a control or worker that is out of date, name what differs, and stop | `Plan.Tests.ps1` |
| SET-06 | Setup must remove control only when asked with `-RebuildControl`, and only after the new image was built. It must never remove a worker | Review |
| SET-07 | Each add-on accepted or refused, image built, secret stored or removed, and network rule added or removed must be a line in the security record, without credentials | `Plan.Tests.ps1`, Review |
| SET-08 | What differs between operating systems must be in one file for each, in `automation/platform/` | `Platform.Tests.ps1` |
| SET-09 | The core must name its images by their current tag, and the record must hold the digest that was used | `Settings.Tests.ps1`, Review |
| SET-10 | Work must be able to go from an agent's folder to a clean clone without running programs planted there | T14 |
| SET-11 | Setup must name each host in `remoteMcpServers` that control's network does not open | `Plan.Tests.ps1` |

## Quality

| ID | Requirement | Checked by |
|---|---|---|
| QUA-01 | Every requirement must name its check, and each check it names must exist | `Specification.Tests.ps1` |
| QUA-02 | An acceptance test that the script does not run must have steps for a person | `ByHandTests.Tests.ps1` |
| QUA-03 | `tests/Invoke-Checks.ps1` must run every check that needs no sandbox, except the lock test of OpenCode, which has its own job in GitHub Actions. A missing tool must be a failure | Review |
| QUA-04 | Unit tests must cover at least 80% of the code that reads, decides and assembles | `tests/Invoke-Checks.ps1` |
| QUA-05 | The repository must hold no secret, no personal text and no model key | `PersonalText.Tests.ps1`, `tests/Invoke-Checks.ps1` |
| QUA-06 | Withdrawn. It was a rule for authors, and `CONTRIBUTING.md` holds it now | Review |
| QUA-07 | Every script, program, Dockerfile and YAML file must start with the Apache 2.0 notice and the copyright line of `NOTICE` | `License.Tests.ps1` |

## Limits

| Topic | Limit |
|---|---|
| Commits, pushes and deployments | Code that runs somewhere else is outside this specification. T23 and T25 test the controls of that place, and setup does not create them |
| Approvals | The person who approves an MCP call, a host or an add-on decides about its effect |
| Known routes | [Remaining risks](security.md#remaining-risks) lists them |
