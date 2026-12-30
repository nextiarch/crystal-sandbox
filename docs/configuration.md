# Configuration

One file, `automation/settings.local.json`, describes every agent. The installer creates it from `settings.example.json`, and Git ignores it. [Operations](operations.md#apply-a-change) explains how to apply a change.

## Example

This file is complete and creates one agent named `example`:

```json
{
  "schemaVersion": 1,
  "host": {
    "root": "~/Sandboxes",
    "scripts": "~/Sandboxes/crystal-sandbox",
    "logs": "~/Sandboxes/crystal-sandbox-logs",
    "sshAgentForwarding": "off"
  },
  "addons": [],
  "artifactRepository": { "allow": { "npm": [], "pypi": [], "powershell": [], "docker": [] } },
  "defaults": {
    "github": { "cli": false, "credential": "none" },
    "sources": [],
    "packages": [],
    "mcpServers": [],
    "workerAllow": [],
    "workerDeny": []
  },
  "agents": [{ "name": "example" }]
}
```

The other examples in this document show part of the file. Names such as `site` and `packages.example.com` are placeholders.

## File rules

| Rule | Behavior |
|---|---|
| Validation | Setup checks the whole file before it changes anything. It reports the file, the key and the problem |
| Unknown keys, duplicate keys and comments | Setup refuses them |
| Secrets | Setup refuses a value that looks like a credential, and hides the value in its message |
| Paths | `~` at the start is your home folder. `/` works on every system, and `%NAME%` expands an environment variable |
| Location | The settings, scripts, logs and add-ons must be outside every agent's folder |
| Compatibility | Within one `schemaVersion`, updates add only optional keys. An update can also refuse a host that reaches a model |

## Required settings

| Setting | Value |
|---|---|
| `schemaVersion` | `1` |
| `host.root` | Folder that holds one folder for each agent. On Windows it inherits the permissions of its parent, so keep it and `host.logs` in your user folder |
| `host.scripts` | Folder that contains this repository on the host |
| `host.logs` | Folder for logs, the security record, accepted add-ons and temporary files |
| `agents` | List of agents. Each entry needs a `name` of lower-case letters, digits and hyphens, with 40 characters at most |

## Optional settings

Each setting in this table can appear in `defaults`, in an agent, or in both. A value in an agent **replaces** the value in `defaults`, including lists. `images` is the exception: an agent replaces single jobs and keeps the others.

| Setting | Value | Without it |
|---|---|---|
| `github` | `cli` and `credential`, or `false`; see [GitHub](#github) | The worker has no access to GitHub, and setup removes its secret |
| `sources` | `npm`, `pypi`, `debian`, `docker-hub`; see [Packages](#packages) | The worker reaches no public package source |
| `packages` | Debian package names, such as `nodejs-24` | The worker has the tools of its base image |
| `workerAllow` | Hosts that the worker can reach | No additional host |
| `workerDeny` | Hosts that stay blocked for the worker | The built-in denies apply |
| `mcpServers` | Names of servers registered with `sbx mcp add` | Control has no gateway server |
| `remoteMcpServers` | `https` addresses of MCP servers outside the gateway | Control refuses remote servers |
| `allowTools` | Full names of MCP tools that run without approval | Every MCP tool outside the bridge asks, unless an add-on allows it |
| `harness` | `claude` or `opencode` | `claude` |
| `images` | Image for each job; see [Base images](#base-images) | The project's images |

These settings have a fixed place:

| Setting | Place | Value | Without it |
|---|---|---|---|
| `host.sshAgentForwarding` | `host` | `off` turns [SSH agent forwarding](https://docs.docker.com/sandboxes/security/isolation/) off for every sandbox on the host | Your `sbx` setting stays as it is |
| `artifactRepository` | Top level | Where packages come from; see [Packages](#packages) | No artifact repository, and no package MCP server |
| `addons` | Top level, or an agent | Folders of [add-ons](addons.md). An agent's list selects from the top-level list | No add-on |
| `hostEnvironment` | An agent | Your own harness settings to share; see [Your own harness settings](#your-own-harness-settings) | Nothing is shared |

## Packages

The worker gets npm packages, PyPI packages, PowerShell modules and container images from an [artifact repository](architecture.md#packages). The agent requests them in control, and they arrive in the worker in the read-only folder `/packages`. The setting `artifactRepository` has one of two forms.

### The included repository

Setup runs [Nexus Repository Community Edition](https://help.sonatype.com/en/ce-onboarding.html) in Docker on the host. `allow` lists what it serves:

```json
"artifactRepository": {
  "allow": {
    "npm": ["express", "@types/*"],
    "pypi": ["requests", "certifi"],
    "powershell": ["Pester", "PSScriptAnalyzer"],
    "docker": ["postgres", "grafana/grafana"]
  }
}
```

| Topic | Rule |
|---|---|
| Names | A name covers every version. `*` stands for any characters except `/` |
| npm itself | Add `nodejs-24` to `packages`, or use a worker image that has npm |
| PowerShell modules | They come from the [PowerShell Gallery](https://learn.microsoft.com/en-us/powershell/gallery/overview). `Install-Module` prints an error in the worker but can still exit with code 0. Use `Install-PSResource`, and set `$ErrorActionPreference = 'Stop'` in scripts. |
| Dependencies | Each dependency needs a name in the list. A refused request names every missing package |
| A change of the list | Run the installer with `-Full`. The existing sandboxes stay |
| A removed name | Nexus refuses it from then on. Files that are already in `/packages` stay |
| Licence | Setup shows Sonatype's licence and waits until you type `accept` |
| Password | Setup reads the first password of the user `admin` from Nexus. After you change it, setup asks you for it |
| Web page | `http://127.0.0.1:8081` on the host |
| Limits | Sonatype limits the edition to [40,000 components and 100,000 requests per day](https://help.sonatype.com/en/nexus-repository-tiers-and-feature-availability.html) |

### Your own repository

`addresses` names the npm, PyPI, PowerShell and Docker addresses of your repository. You can leave one out:

```json
"artifactRepository": {
  "addresses": {
    "npm": "https://packages.example.com/repository/npm",
    "pypi": "https://packages.example.com/repository/pypi/simple",
    "powershell": "https://packages.example.com/repository/powershell",
    "docker": "https://packages.example.com/docker"
  }
}
```

The package MCP server reads from these addresses without an account, so the repository must allow that. The address for `powershell` must offer the NuGet v2 protocol. The repository decides what it serves.

### Public sources

`sources` opens public package hosts for the worker directly. Setup refuses it together with `artifactRepository`. `packages` installs Debian packages while the image is built, and it works with both.

## Network access

The worker reaches the hosts that you list, and `sbx` blocks every other host until you approve it.

```json
{
  "name": "site",
  "workerAllow": ["packages.example.com:443"],
  "workerDeny": ["ads.example.com", "**.ads.example.com"]
}
```

| Topic | Rule |
|---|---|
| `sources` | Opens the hosts of a package source. `packages` installs the package manager |
| `workerAllow` | Takes host names with an optional port. A name without a port covers every port. Wildcards, addresses and URLs are refused |
| `workerDeny` | Takes the same names. A leading `**.` covers every name below a domain and leaves the domain itself out |
| Precedence | [A deny rule takes precedence over every allow rule](https://docs.docker.com/ai-governance/reference/network-rules/) and over your approval |
| Refused hosts | Setup refuses a `workerAllow` entry for a host in the agent's `workerDeny`, or in `workerDenyCommon`, `workerNever` or `mustBeBlocked` in `automation/core.psd1` |
| Git hosts | `github` opens GitHub. List any other Git host in `workerAllow` |

Allow a host only after you check whether it can forward requests to a model or run code. Name single hosts of a cloud provider, because many cloud services can do both.

An add-on opens a host for control with [`controlAllow`](addons.md#manifest).

## GitHub

```json
"github": { "cli": true, "credential": "host-gh" }
```

| Key | Value | Effect |
|---|---|---|
| `cli` | `true` | Installs `gh` in the worker and opens the hosts it needs |
| | `false` | Opens `github.com` for Git |
| `credential` | `host-gh` | Saves the token of `gh` on the host as an `sbx` secret for this worker. An existing secret stays unchanged |
| | `own` | Keeps the secret that you stored for this worker, and reports when it is missing |
| | `none` | Removes this worker's secret. A secret that all sandboxes share stays, and setup warns about it |

Every process in the worker can use the access that the token grants, and [the token stays on the host](https://docs.docker.com/sandboxes/credentials/injection/). A token from `gh auth login` often covers all your repositories. To limit the access, set `credential` to `own` and [store a token for selected repositories](https://docs.docker.com/sandboxes-cli/configuration/credentials/) yourself.

Control has no access to GitHub.

## MCP servers

A server reaches control in one of two ways:

| Setting | Connection | Preparation |
|---|---|---|
| `mcpServers` | Through [Docker's MCP gateway](https://docs.docker.com/sandboxes-cli/mcp-gateway/) on the host | Register the server with `sbx mcp add` |
| `remoteMcpServers` | From the harness to the server, such as a connector of your claude.ai account | Use the address that the service publishes |

```json
{
  "name": "site",
  "mcpServers": ["notes"],
  "remoteMcpServers": ["https://mcp.example.com/mcp"],
  "allowTools": ["mcp__mcp-gateway__notes-read"]
}
```

Each tool asks for approval at every call until `allowTools` or an add-on names it. Text that the agent reads can influence its tool calls, so allow only tools whose effect you accept without review.

| Topic | Rule |
|---|---|
| Tool names | The approval prompt shows the full name. Tools behind the gateway start with `mcp__mcp-gateway__` |
| Restrictions | `allowTools` refuses wildcards, whole servers, and tools that the core or an add-on asks about or denies |
| Remote addresses | An address with a path covers that path. An address without a path covers the whole host |
| Remote network access | [Connectors of claude.ai use Anthropic's proxy](https://code.claude.com/docs/en/network-config), which control can reach. Any other remote server also needs its host in an add-on's `controlAllow` |

## Your own harness settings

`hostEnvironment` shares your instructions, subagents, commands and hooks with one agent's control.

```json
{
  "name": "site",
  "hostEnvironment": {
    "folder": "~/.claude",
    "share": ["CLAUDE.md", "settings.json", "rules", "agents", "commands", "hooks"]
  }
}
```

| Key | Value |
|---|---|
| `folder` | Folder on the host that holds the files |
| `share` | Files and folders inside `folder` to mount read-only in control. The list above is the default. Setup creates a missing folder of this list, such as `rules` or `hooks`, in `folder`, because a mount needs it |
| `loader` | Your own Python program that puts the files in place. Few setups need it |

> [!CAUTION]
> The agent can read everything in `share`. Setup refuses `.credentials.json`, which [holds the Claude Code sign-in](https://code.claude.com/docs/en/authentication) on Windows and Linux, and every folder that contains it. Leave out `projects`, which holds conversations. Setup warns about it and still mounts it.

| Shared item | Use in control |
|---|---|
| `CLAUDE.md` | Loaded as an additional rule. Files that it imports with `@` are left out |
| `rules`, `agents`, `commands`, `output-styles`, `workflows` | Loaded |
| `settings.json` | Supplies hooks, and the list of enabled plugins when you share `plugins` |
| `plugins` | Supplies the skills of enabled marketplace plugins. Their hooks, MCP servers, subagents and commands stay out |
| Any other item | Readable at `/link/host-environment` |

Skills from `~/.claude/skills` use [Docker's shared skills store](https://docs.docker.com/reference/cli/sbx/skills/import/). Run `sbx skills import` to copy them there.

### Changes during a session

Control copies changes at each start and at each prompt. During a session it reports what it copied.

| Changed item | Effect in a running session |
|---|---|
| `commands` | Available after `/reload-skills` |
| Skills of `plugins` | Available after `/reload-plugins`. [`--force`](https://code.claude.com/docs/en/plugins/cli-reference) applies a reload that Claude Code holds back |
| `CLAUDE.md`, `rules`, `agents`, `output-styles`, `workflows` | Available in the next session |
| New or changed hooks and their scripts | Used after a restart of control and your confirmation |
| Removal of your last hook | Takes effect at the next prompt |

Mounts are fixed when `sbx` creates a sandbox. Rebuild control after you change `share`, or after you create a shared file that was missing.

### Hooks

Control shows each new or changed hook in the terminal and uses it after you type `yes`. A hook must run a `.py` or `.sh` script with Python or a shell. Hooks for `PreToolUse` and `PermissionRequest` are refused, because [they can approve a tool call](https://code.claude.com/docs/en/hooks).

### Custom loader

```json
"hostEnvironment": {
  "folder": "~/dotfiles",
  "share": ["claude", "shared/rules.md"],
  "loader": "~/tools/load-claude.py"
}
```

A loader is one Python file that uses the standard library. It runs in control with access to the model, so setup asks you to accept it and asks again after each change. The usage text in `harnesses/claude/host_environment.py` describes the commands it must support.

## Base images

`images` gives names to container images. An agent, or `defaults`, selects one by name for each job:

```json
"images": {
  "worker": "registry.example.com/base/worker:latest",
  "worker-java": "registry.example.com/base/worker-java:latest"
},
"agents": [
  { "name": "site" },
  { "name": "service", "images": { "worker": "worker-java" } }
]
```

| Job | Use | Default image |
|---|---|---|
| `harness` | Source of the harness that is copied into control | `sbx/claude:latest` for `claude` |
| `control` | Base of the control image | `debian:trixie-slim` |
| `worker` | Base of the worker image | `sbx/shell:latest` |
| `probe` | Connection tests | `curlimages/curl:latest` |

An image that has the name of a job replaces the default for every agent. For the job `harness`, use the name of the harness, such as `claude`. Setup records the digest of each image it builds from.

## OpenCode

`"harness": "opencode"` runs OpenCode in control. This harness is experimental.

| Topic | Behavior |
|---|---|
| Model access | Needs an API key from the Claude Console. Store it for `<agent>-control` as [Docker describes](https://docs.docker.com/sandboxes-cli/configuration/credentials/) |
| Start | The launcher compares the loaded configuration with the managed file and stops when they differ. `opencode --check` in control shows the reason |
| Refused settings | `hostEnvironment`, `remoteMcpServers` and add-ons with hooks |

## Fixed values

Settings cannot change the sandbox names, the core mounts, control's built-in tools or the core deny list. `hostEnvironment` adds read-only mounts to control, and `artifactRepository` adds one to the worker. These values carry the [security guarantees](security.md). They are in `automation/core.psd1` and `harnesses/<name>/`, and an update replaces both.
