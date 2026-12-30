# Architecture

This document describes the components of crystal-sandbox, defines its terms, and shows how it uses Docker Sandboxes. [Security model](security.md) covers the guarantees that follow from this structure.

## Terms

| Term | Meaning |
|---|---|
| Agent | A class of agent that you define in the settings. It runs in control and uses the worker to write and execute code |
| Agent instance | One running agent in control: a top-level session or a subagent |
| Control | The sandbox `<agent>-control`, where the agent runs |
| Worker | The sandbox `<agent>-worker`, where commands run and files change |
| Sandbox pair | One control and its worker |
| Harness | The program that drives the model in control. Claude Code is the default |
| Managed policy | The rules in control that decide which tools run, ask for approval or are denied. Root owns the file, and the harness reads it at each start |
| Bridge | `worker-bridge`, the local MCP server in control that offers the worker tools |
| Runner | `worker-runner`, the program in the worker that executes requests |
| Core | The parts that no setting and no add-on can change |
| Add-on | A folder with an `addon.json` that extends control |
| Host | Your computer |

## Relation to Docker Sandboxes

Docker Sandboxes supplies the isolation, network policy, credential handling, MCP gateway and kit format. Its documentation describes them: [architecture](https://docs.docker.com/sandboxes/architecture/), [security](https://docs.docker.com/sandboxes/security/), [network policy](https://docs.docker.com/ai-governance/local/), [credentials](https://docs.docker.com/sandboxes/credentials/injection/), [MCP gateway](https://docs.docker.com/sandboxes-cli/mcp-gateway/) and [kits](https://docs.docker.com/sandboxes/kits/).

A sandbox has one network policy for all its processes. In a single sandbox, generated code therefore has the same access to the model as the agent. crystal-sandbox uses two sandboxes to separate them.

## Components

| Component | Location | Function |
|---|---|---|
| Harness | Control | Runs the agent and its model session |
| Launcher | Control | Starts the harness with a fixed list of built-in tools |
| Managed policy | Control | Decides which tools run, ask for approval or are denied |
| `worker-bridge` | Control | Local MCP server that offers the three worker tools |
| `worker-runner` | Worker | Executes requests and writes results |
| `package-server` | Host, in a container | MCP server that gets packages from the artifact repository. The MCP gateway runs it for control |
| `package-registry` | Worker | Offers the npm packages in `/packages` to npm on `127.0.0.1` |
| Automation scripts | Host | Build, create, configure and test the sandbox pair |

### Control

Control runs an image built from Debian with the harness copied in. The image has no `sudo`, no Docker client and no setuid files. Root owns the launcher, the managed policy and the bridge, and the agent's user can only read them.

For Claude Code, the launcher enables six built-in tools: `Read`, `Skill`, `Agent`, `WebSearch`, `ToolSearch` and `AskUserQuestion`. The [`--tools` option](https://code.claude.com/docs/en/cli-reference#cli-flags) covers built-in tools, and the managed policy covers MCP tools. The policy uses Claude Code's [managed settings](https://code.claude.com/docs/en/managed-settings) to deny shell and file-writing tools, and to disable bypass mode and auto mode. The same policy applies to every agent instance in control, including subagents.

Bash, Git, curl and Python are present in the image. Docker Sandboxes and the bridge need them, and the agent has no tool that runs them.

### Worker

The worker is a [kit](https://docs.docker.com/sandboxes/kits/) based on Docker's shell image. It has Bash, Git, Python, Docker, PowerShell and the Debian packages that you configure. Its build fails if Claude Code is present.

The kit starts `worker-runner` on each boot and keeps the sandbox running between sessions. A lock ensures that a single runner is active.

## Shared folders

Setup creates one folder per agent, `<host.root>/<agent>`, and mounts its subfolders:

| Folder | In control | In the worker | Purpose |
|---|---|---|---|
| `requests` | `/link/requests`, read-write | `/link/requests`, read-only | Tool calls from the agent |
| `results` | `/link/results`, read-only | `/link/results`, read-write | Exit codes, output and file contents |
| `record` | `/link/record`, read-write | Absent | Command record |
| `project` | `/project`, read-only | `/project`, read-write | Repositories |
| `packages` | Absent | `/packages`, read-only | Packages and images from the artifact repository |
| `control` | Working directory | Absent | Empty start folder for the harness |
| `worker` | Absent | Working directory | Empty start folder for the worker |

Two more mounts are read-only in control. `/link/host-environment` holds the items that [`hostEnvironment`](configuration.md#your-own-harness-settings) shares, and `~/.claude/skills` is Docker's shared skills store.

One side writes each of the folders `requests`, `results` and `project`. Code in the worker cannot forge a request, and the agent changes project files only by sending a request.

The harness starts in a folder that the worker cannot write. Claude Code starts in the empty `control` folder, and OpenCode starts in `/opt/opencode/start`. Claude Code [reads project settings from its primary working directory](https://code.claude.com/docs/en/settings), and code in the worker can write such files inside a repository. The start folder keeps them out of control's configuration.

## Request flow

1. The agent calls `worker_run`, `worker_read` or `worker_write`.
2. `worker-bridge` adds the call to the command record.
3. `worker-bridge` writes a request file to `/link/requests`.
4. `worker-runner` detects the file, marks the request as started and executes it.
5. `worker-runner` writes the result to `/link/results`.
6. `worker-bridge` validates the result file, deletes the request, records how the call ended and returns the content to the agent.

| Tool | Action | Limits |
|---|---|---|
| `worker_run` | Runs a Bash command | 120 seconds by default and 3,600 at most. Output above 30,000 bytes loses its middle part |
| `worker_read` | Reads a text file, also outside the project | 2,000 lines by default. It refuses a range above 100,000 characters |
| `worker_write` | Writes a whole file, or replaces text that occurs exactly once | None |

The bridge reports an error when no runner accepts a request within 15 seconds. Cancelling a call deletes the request, and the runner then stops the command. After a restart, the runner reports unfinished requests and does not repeat them.

### Command record

The record shows what the agent asked the worker to do. The worker has no access to the folder, so code in the worker cannot change or remove an entry. A call that `worker-bridge` cannot record does not reach the worker.

Each session writes one file of JSON lines, and each call adds two lines with the same `id`:

| `event` | Other keys |
|---|---|
| `called` | `time` in UTC, `tool`, and the complete `arguments`, including the content of a written file |
| `ended` | `time`, `failed`, `seconds`, and `answer`. `answer` is the first line of the answer, for `worker_run` and for failed calls |

A call without an `ended` line was still running when the session stopped. The record holds the requests of the agent. The actions of a script that a request starts are outside it.

## Credentials

Docker Sandboxes [keeps secrets that you store with `sbx` on the host](https://docs.docker.com/sandboxes/credentials/injection/), and crystal-sandbox adds no mechanism of its own. Its images, kit and settings contain no credential. Three points are specific to this project:

- **Model access:** A model credential stored for all sandboxes also applies to requests from the worker. The worker's deny rules block those requests.
- **GitHub:** With `"credential": "host-gh"`, setup stores the token of the host's GitHub CLI with `sbx secret set github --sandbox <agent>-worker`. The secret stays on the host and applies to that worker only.
- **Shared files:** Files that you share with [`hostEnvironment`](configuration.md#your-own-harness-settings) are mounts. The agent can read any secret that such a file contains.

## Packages

The artifact repository is the layer that decides which packages, images and models the worker can get. The worker has no connection to it.

1. The agent calls a tool of `package-server`, and you approve the call.
2. npm or pip works out the dependencies inside the container of `package-server`. Neither runs code of a package. For PowerShell modules, `package-server` reads the dependencies from the repository itself.
3. `package-server` downloads each file from the repository and compares it with its published hash.
4. It writes the files to the agent's `packages` folder.
5. The worker installs from `/packages`.

| Tool | Gets |
|---|---|
| `fetch_packages` | npm or PyPI packages, or PowerShell modules, with their dependencies |
| `fetch_project` | Everything that a `package-lock.json` or a requirements file in the project names |
| `fetch_image` | A container image, as a file for `docker load` |
| `list_packages` | The list of what `/packages` holds |

No tool changes the repository or its rules. With the [included Nexus](configuration.md#the-included-repository), `package-server` runs in a Docker network whose only other member is Nexus.

PyPI packages arrive as wheels. A package that PyPI has only as source code fails, because its build runs code of the package.

## Network

Setup requires the [Locked Down preset](https://docs.docker.com/ai-governance/local/#start-from-a-preset) and adds rules to each sandbox:

| Sandbox | Allowed | Denied |
|---|---|---|
| Control | Hosts that the harness and your add-ons name | Every other host that the built-in `sbx` agent kit allows |
| Worker | Hosts from `github`, `workerAllow` and `sources` | Model providers, host services and `workerDeny` |

Setup passes the worker's deny rules to `sbx create`, so they apply from the first start. The MCP gateway [answers in every sandbox](security.md#rule-2-the-worker-reaches-no-model), and the worker has no server attached to it.

## Extension points

| Extension | Mechanism |
|---|---|
| Another agent | An entry in `agents`. Each agent has its own sandbox pair and folder |
| MCP servers, hooks and instructions for control | An [add-on](addons.md) |
| Tools in the worker | `packages`, or your own base image in `images` |
| Another harness | A folder in `harnesses/`; see [Development](development.md#harnesses) |
| Another operating system | A file in `automation/platform/`; see [Development](development.md#operating-systems) |
