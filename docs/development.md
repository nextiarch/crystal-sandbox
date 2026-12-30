# Development

[CONTRIBUTING.md](../CONTRIBUTING.md) describes how to propose a change. This document describes the structure of the code and its rules.

## Repository layout

| Path | Content |
|---|---|
| `automation/` | Host scripts, the settings example, the JSON schemas and `core.psd1` |
| `automation/platform/` | One file for each supported operating system |
| `control/` | `worker-bridge.py`, which every harness uses |
| `worker/` | The worker's Dockerfile, its kit descriptor, `worker-runner.py` and `package-registry.py` |
| `packages/` | The package MCP server, its Dockerfile and its instructions for the agent |
| `harnesses/` | One folder for each harness: policy, launcher, image, instructions and functions |
| `addons/` | The included add-ons |
| `tests/` | Unit tests, linter settings and `Invoke-Checks.ps1` |
| `docs/` | This documentation |

The host scripts separate decisions from effects. `Plan.ps1`, `Settings.ps1` and `Addons.ps1` read files and decide what to do. `Common.ps1` and `ArtifactRepository.ps1` contain the shared calls to `sbx` and `docker`, and the unit tests replace them. The installer, setup and the test scripts also call `sbx` directly.

## Design rules

| Rule | Reason |
|---|---|
| Settings and add-ons cannot loosen a rule of the core | The security guarantees must hold for every configuration |
| Input is refused when it is invalid, and is never corrected | Settings values become part of commands, Dockerfiles and policies |
| The same input always produces the same files | Setup compares hashes to find outdated sandboxes |
| Base images use their current tag, and setup records the digest | Rebuilds include security updates and stay traceable |
| Scripts can run again and perform only missing steps | An interrupted run can continue |
| Company, service or personal content belongs in a setting or an add-on | The core stays usable for everyone |
| Requirements have an ID and a check in the [specification](specification.md) | Each guarantee can be verified |

## Checks

`tests/Invoke-Checks.ps1` runs every check that works without a sandbox, except the lock test of OpenCode, which is a separate job in GitHub Actions. GitHub Actions runs the same script for each push and pull request.

```powershell
pip install -r tests/requirements.txt
./tests/Invoke-Checks.ps1 -InstallModules
```

In a worker with an artifact repository, first ask the agent to fetch `bandit` and the modules in `tests/requirements.psd1`. The same commands then install them from `/packages`.

| Check | Tool |
|---|---|
| Dependency folders and generated files in Git | `git ls-files` |
| PowerShell unit tests, with at least 80% coverage of the decision code | [Pester](https://pester.dev/docs/usage/code-coverage) |
| PowerShell linting | [PSScriptAnalyzer](https://learn.microsoft.com/en-us/powershell/utility-modules/psscriptanalyzer/using-scriptanalyzer?view=ps-modules) |
| Unit tests of the bridge, the runner, the package programs, the loader and the OpenCode launcher | Python `unittest` |
| Unsafe calls in Python | Bandit |
| Secrets in the Git history | Gitleaks |
| Personal text, such as e-mail addresses and user folders | `tests/PersonalText.ps1` |

Add your own names to `tests/names.local.txt` to include them in the search for personal text. Git ignores this file.

A failing test means that the code is wrong. Change a test when its requirement changes, and state this in the commit.

Keep model keys out of GitHub Actions. A workflow executes code from branches and pull requests, and a key would give that code access to a model.

## Work on this repository with an agent

An agent can edit this repository in its worker. Run the host scripts only from a separate, reviewed copy, because code in the worker can change files in the project folder. Merge the change and update your clone with `git pull`, or [copy it](operations.md#copy-reviewed-changes) with `Copy-CrystalSandbox.ps1`.

## Harnesses

A harness is a folder `harnesses/<name>` with these files:

| File | Content |
|---|---|
| `harness.psd1` | Image, hosts for control, instructions file and supported settings |
| `harness.ps1` | Functions that produce the policy, the installed files and the tests |
| `policy.json` | Core of the managed policy |
| `CLAUDE.md` or `AGENTS.md` | Instructions for the agent, named in `harness.psd1` |
| `launcher` | Program that starts the harness with its restrictions |
| `Dockerfile` | Control image |

`automation/Harness.ps1` documents the keys and functions. A harness must refuse command execution and file changes in control, and its own tests must prove this. It must also refuse to start, or its image build must fail, when its managed policy cannot be read. Run `tests/opencode/Test-OpenCodeLock.ps1` after a change to `harnesses/opencode/`.

## Operating systems

`automation/Platform.ps1` detects the operating system and loads `automation/platform/<name>.ps1`. The scripts stop before the first change when that file is missing. Each platform file defines three functions:

| Function | Result |
|---|---|
| `Get-PlatformInfo` | The name of the system, and whether its paths are case-sensitive |
| `Get-PlatformProblem` | Requirements that the host fails to meet |
| `Initialize-PlatformFolder` | A folder for the sandboxes or the logs. The Windows version inherits the permissions of the parent folder, and the user's own folder is private |

Shared code must not test for an operating system, and it must keep temporary files below `host.logs`. `windows.ps1` is the only platform file at present.

These points need an answer before macOS or Ubuntu is supported:

| Topic | Question |
|---|---|
| File ownership | Both sandboxes run as user 1000. Shared folders must work for a host user with another ID |
| Replaced files | Control must notice when a program replaces a shared file on the host |
| Arm | Every base image and the PowerShell package need an Arm version |
| Secret storage | On Linux without a keyring, `sbx` [stores secrets in a file](https://docs.docker.com/sandboxes-cli/configuration/credentials/local-secret-store/) |

A system is supported when its unit tests pass in CI and every acceptance test passes on that system.
