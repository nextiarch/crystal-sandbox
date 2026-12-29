# Security model

crystal-sandbox enforces two rules for each sandbox pair:

1. The sandbox that can reach a model never executes code that the model wrote.
2. The sandbox that executes such code reaches no model provider and no MCP server, and it gets packages and models only from sources that you allow.

The default [artifact repository](architecture.md#packages) serves nothing until you list a name. [Remaining risks](#remaining-risks) lists the limits of both rules.

The rules hold for any decision the model makes. They also hold for root and for privileged containers in the worker, because the worker's network policy is enforced on the host.

## Scope

| In scope | Out of scope |
|---|---|
| Execution of generated code with access to a model or an MCP server | The quality or safety of the code itself |
| Changes to control's policy, tools and hooks by the agent or the worker | Code that runs after it leaves the worker, such as a deployment |
| Requests forged by code in the worker | Actions of an MCP server after you approve the call |
| Access from one agent's sandboxes to another agent's folders | Vulnerabilities in Docker Sandboxes, the hypervisor or the harness |

[Docker's security model](https://docs.docker.com/sandboxes/security/) covers the isolation between a sandbox and the host.

## Trust boundaries

| Element | Trust | Reason |
|---|---|---|
| Host, `sbx` and its proxy | Trusted | They enforce the isolation and the network policy |
| Automation scripts, settings and accepted add-ons | Trusted | They define both sandboxes. They must be outside every folder that a sandbox mounts |
| The model and the agent's decisions | Untrusted | Text in files, web pages and tool results can influence them |
| Everything in the worker | Untrusted | Generated code and third-party packages run there |
| `project` and `results` folders | Untrusted | The worker writes them |
| Artifact repository | Trusted | Its owner decides what it serves |

## Enforcement

### Rule 1: control executes no generated code

| Layer | Effect |
|---|---|
| Launcher | Starts the harness with a fixed list of built-in tools, none of which runs commands or writes files |
| Managed policy | Denies execution and file-writing tools. [Allow rules from user, project and local settings have no effect](https://code.claude.com/docs/en/settings-reference#allowmanagedpermissionrulesonly) |
| MCP restrictions | The gateway runs in static mode. Its [server allowlist](https://code.claude.com/docs/en/managed-mcp) names the gateway, the bridge and the remote servers you add |
| Hooks | [User, project and local hooks are blocked](https://code.claude.com/docs/en/settings-reference#what-runs-under-allowmanagedhooksonly). Hooks from accepted add-ons and accepted host settings run through the policy |
| Mounts | `/project` and `/link/results` are read-only, and the harness starts in a folder the worker cannot write |
| Image | The absence of `sudo`, Docker and setuid files prevents a process from changing the policy |

The missing execution tool is the primary control. The other layers keep that restriction in place. [Some built-in MCP servers skip the allowlist check](https://code.claude.com/docs/en/managed-mcp#servers-that-skip-the-allowlist-check), so review `/mcp` after each Claude Code update.

### Rule 2: the worker reaches no model

| Layer | Effect |
|---|---|
| Locked Down preset | Blocks every host without an allow rule |
| Deny rules | Block known model providers and host services, and take precedence over every allow rule |
| Address ranges | Block the three ranges `160.79.104.0/23`, `153.61.224.0/22` and `2607:6bc0::/48`, which are [Anthropic's published inbound ranges](https://platform.claude.com/docs/en/api/ip-addresses#inbound-ip-addresses), because [hostname rules can miss a shared address](https://docs.docker.com/ai-governance/local/network-rules/#hostname-blocking-limitations) |
| Settings validation | Refuses a `workerAllow` entry for a host in the core's deny lists or in `workerDeny`, and for an AWS model endpoint |
| Static MCP mode | Attaches no server to the worker |
| Artifact repository | Decides which packages, images and models reach the worker. [Files arrive through control](architecture.md#packages), and the worker has no connection to the repository |

The gateway answers in every sandbox and always offers `mcp-exec` and `code-mode`. Both tools act only on attached servers, so they refuse every call in a worker without servers. Never run `sbx mcp load` for a worker.

Keep at least one server attached to a control that was created with servers. When you unload all of them, the gateway [leaves static mode after a restart of the `sbx` daemon](https://docs.docker.com/sandboxes-cli/mcp-gateway/#remove-a-server-from-a-running-sandbox), and the agent can then attach registered servers. To remove a server, change the settings and rebuild control.

AWS places the region inside the host names of its model endpoints, and [deny patterns](https://docs.docker.com/ai-governance/reference/network-rules/) cannot match that form. Locked Down blocks these endpoints, and settings validation refuses them. A person can still approve one in `sbx`.

### Approval prompts

| Tool | Approval |
|---|---|
| `worker_run`, `worker_read`, `worker_write` | None. The worker's isolation limits the effect of a call |
| `mcp-exec`, and every gateway tool without an allow rule | At each call. Read the tool name in the prompt, because `mcp-exec` runs another tool by its name. With your approval, it also runs a tool that a deny rule names |
| Tools in `allowTools` or in the allow list of an add-on | None |

Output of the worker is untrusted text that the agent reads, and it can influence the agent's next action. Your review of each approval prompt is the control for tools outside the worker. Claude Code's documentation describes [the order of the rules](https://code.claude.com/docs/en/permissions#manage-permissions).

## Credentials

[Docker's documentation](https://docs.docker.com/sandboxes/security/isolation/) covers how Docker Sandboxes protects credentials. These choices in a crystal-sandbox setup affect what the agent and the worker can use:

| Choice | Recommendation |
|---|---|
| GitHub access for the worker | Every process in the worker can use it. Store a token limited to the required repositories, set `credential` to `own`, or choose `none` for no access |
| SSH agent forwarding | Set `host.sshAgentForwarding` to `off` |
| Items in `hostEnvironment` | Setup refuses `.credentials.json`. Leave out every other file that contains a secret |

## Remaining risks

This table lists limits of the platform. Access that you grant in the settings, in `sbx` or in an approval is your decision, and you accept its risk.

| Route | Your control |
|---|---|
| An allowed host [shares an address with a denied host](https://docs.docker.com/ai-governance/local/network-rules/#hostname-blocking-limitations) and passes a request on | Keep the list of allowed hosts short, and run test 4 after each addition |
| Output of a command in the worker influences the agent, which then calls a tool that runs without approval | Allow only tools whose effect you accept without review |
| A new model provider is missing from the deny list | The provider stays blocked until someone allows its host |
| Host tools run files that the worker planted | Run Git, scripts and build tasks for these repositories only in the worker |
| An organization's server-managed Claude settings [take priority over control's managed policy](https://code.claude.com/docs/en/managed-settings#how-claude-code-combines-managed-sources) | Setup does not detect this. Run `/status` in control, which names the source in use |

### Investigate the worker

The [command record](architecture.md#command-record) lists every request of the agent, and code in the worker cannot change it. Use it with `sbx policy log <agent>-worker`, which lists the worker's connections. [Operations](operations.md#read-the-command-record) shows how to search it.

### Repositories on the host

Code in the worker can write `.git/config`, `.git/hooks`, build files and editor tasks. Host tools execute such files with your permissions, and even `git status` can start a configured program. To use the agent's work on the host, push it from the worker and pull it into a separate clone. [Docker's guidance](https://docs.docker.com/sandboxes/security/isolation/#direct-mount) lists the file types to review.

### Links in the project

A link in the project can point to a path outside `/project`, and the agent's `Read` tool follows it inside control. Keep secrets out of the folders that you share with control.

## Verification

`Test-CrystalSandbox.ps1` attempts the forbidden actions in the real sandboxes and confirms that each one fails. Run it after each update of `sbx` and each change to the network policy. [Testing](testing.md) lists every test.
