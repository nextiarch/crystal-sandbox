# crystal-sandbox

crystal-sandbox runs a coding agent across two [Docker Sandboxes](https://docs.docker.com/sandboxes/). The agent runs in one sandbox, and the code it writes runs in the other.

## The problem it solves

Docker Sandboxes [isolates an agent from your computer](https://docs.docker.com/sandboxes/security/). Inside one sandbox, every process shares the same network access. A coding agent needs its model provider, so each script, dependency and container that it starts in that sandbox can call the provider too. The same processes can also call the agent's MCP servers.

That is enough for generated code to run its own model loop, outside the agent's permission rules and approval prompts. For example, a test script that the agent writes can call the model provider in a loop. The calls use your account, and no approval prompt appears. Inspecting source code cannot reliably detect such a program. Controlling where code runs, and what that place can reach, is enforceable.

crystal-sandbox applies that control by giving each half of the work its own sandbox:

| | Control sandbox | Worker sandbox |
|---|---|---|
| Name | `<agent>-control` | `<agent>-worker` |
| Runs | The coding agent | Commands, builds, tests and containers |
| Model provider | Reachable | Denied |
| MCP servers | The servers you select | None |
| Command execution by the agent | None | Bash, with `sudo` and Docker |
| Project files | Read-only | Read-write |

## How it works

```mermaid
flowchart LR
    subgraph control["Control sandbox (microVM)"]
        agent["Coding agent"]
        bridge["worker-bridge"]
        agent <-->|"worker_run, worker_read, worker_write"| bridge
    end
    subgraph host["Host"]
        requests["📁 requests"]
        results["📁 results"]
        project["📁 project"]
    end
    subgraph worker["Worker sandbox (microVM)"]
        runner["worker-runner"]
        tools["Bash, Git, Docker,<br/>your packages"]
        runner --> tools
    end
    bridge -->|write| requests
    requests -->|read| runner
    runner -->|write| results
    results -->|read| bridge
    project -->|read| agent
    tools <-->|read and write| project
    control --> model(["Model provider and<br/>MCP servers you select"])
    repository(["Artifact repository"]) -->|"packages, through<br/>an MCP server"| packages["📁 packages"]
    packages -->|read| tools
    worker --> hosts(["Hosts you allow"])
    worker -.->|"denied"| model
```

The agent has three tools that act on the worker. `worker-bridge` writes each call to a shared folder, and `worker-runner` executes it in the worker and writes back the result. The two sandboxes have no network path to each other.

crystal-sandbox supplies the split, the bridge between the halves, the policy that removes local execution from control, the worker's deny list, and tests that verify the result. [Architecture](docs/architecture.md) describes each part.

## Requirements

| Requirement | Detail |
|---|---|
| Operating system | Windows 11 on x64, with [Windows Hypervisor Platform](https://docs.docker.com/sandboxes-cli/install/) |
| Docker Sandboxes | The `sbx` CLI, signed in with `sbx login` |
| Docker Desktop | Running with Linux containers. Setup builds the control image with it, and runs the included artifact repository |
| Disk space | About 1.7 GB for the images of the included artifact repository, plus the sandboxes. The disks of one sandbox [can grow to 30 GB by default](https://docs.docker.com/sandboxes-cli/troubleshooting/) |
| Memory | The included Nexus uses a [2.7 GB Java heap](https://hub.docker.com/r/sonatype/nexus3) by default, plus direct memory. Both sandboxes need memory of their own |
| PowerShell | Version 7.4 or later |
| Git | Any current version |
| Model provider | An account or API key that works with [Claude Code in Docker Sandboxes](https://docs.docker.com/sandboxes-cli/agents/claude-code/) |

The scripts stop without making changes on macOS, on Linux, and on computers where an organization manages Docker Sandboxes.

## Quick start

> [!WARNING]
> The installer changes settings that apply to **every** sandbox on the computer. It resets the network policy to Locked Down, which **deletes every local `sbx` network rule and approval**, and the example settings turn SSH agent forwarding off. Both changes stop running sandboxes. The installer lists the changes and waits for you to type `yes`. To keep hosts open for your other sandboxes, [create a restore file](docs/operations.md#keep-hosts-open-for-other-sandboxes) first.

1. Clone the repository into a folder that no sandbox mounts:

    ```powershell
    git clone https://github.com/nextiarch/crystal-sandbox.git $HOME/Sandboxes/crystal-sandbox
    cd $HOME/Sandboxes/crystal-sandbox/automation
    ```

2. Prepare the host. This step creates `settings.local.json` for an agent named `example`:

    ```powershell
    ./Install-CrystalSandbox.ps1 -Agent example
    ```

3. Review `settings.local.json`. The generated file works unchanged, and its artifact repository serves nothing until you list packages. [Configuration](docs/configuration.md) describes every setting.

4. Create both sandboxes and run the acceptance tests. The first run downloads and builds several images, which takes several minutes. Type `accept` when setup shows the licence of Nexus:

    ```powershell
    ./Install-CrystalSandbox.ps1 -Agent example -Full
    ```

5. Check that the last lines say that all tests passed, followed by `Done.` Then start the agent. Enter `/login` if Claude Code asks you to sign in:

    ```powershell
    sbx run --name example-control
    ```

To confirm that the agent uses the worker, ask it to run `hostname` in the worker. The answer contains `exit code 0`.

Ask the agent to clone a repository. The worker puts it in `/project/<repo>`, which is `~/Sandboxes/example/project/<repo>` on the host.

## Limits

crystal-sandbox controls where code runs on your computer. Code that leaves the worker, for example through a Git push that triggers a deployment, runs under the controls of the place it reaches. [Security model](docs/security.md) lists the guarantees, the assumptions and the remaining risks.

## Documentation

| Document | Content |
|---|---|
| [Architecture](docs/architecture.md) | Components, shared folders, request flow, credentials and network |
| [Security model](docs/security.md) | Trust boundaries, guarantees, enforcement and remaining risks |
| [Configuration](docs/configuration.md) | Every setting, with examples |
| [Operations](docs/operations.md) | Daily use, changes, updates, uninstallation, scripts and troubleshooting |
| [Add-ons](docs/addons.md) | Included add-ons, and how to write one |
| [Testing](docs/testing.md) | Acceptance tests and what each one verifies |
| [Specification](docs/specification.md) | Numbered requirements, each with its check |
| [Development](docs/development.md) | Repository layout, design rules and checks |

## Status

| Component | State |
|---|---|
| Windows 11 with Claude Code | Supported |
| OpenCode as the agent in control | Experimental |
| macOS and Ubuntu | Planned |

## Contributing and security

[CONTRIBUTING.md](CONTRIBUTING.md) describes how to propose a change. Report vulnerabilities privately, as [SECURITY.md](SECURITY.md) describes.

## Trademarks and third-party software

crystal-sandbox is an independent project of Next Innovation Architecture, LLC. Docker, Anthropic and Sonatype do not sponsor or endorse it. Docker and the Docker logo are trademarks of Docker, Inc. Other names are trademarks of their owners. Third-party software is not included in this repository, and its own license terms apply.

## License

```text
Copyright 2026 Next Innovation Architecture, LLC

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
```

[LICENSE](LICENSE) contains the full text, and [NOTICE](NOTICE) accompanies every copy.
