# Testing

Acceptance tests run in a real sandbox pair. They attempt the actions that must fail and confirm the actions that must work.

```powershell
./Test-CrystalSandbox.ps1 -Agent <agent>
```

Run them after each update of `sbx` and each change to the network policy. The installer runs them with `-Full`. The script starts stopped sandboxes, removes its temporary files, and returns exit code 1 when a test fails.

The example agent has 60 tests, or 63 with `cli` on. The number changes with the sources, the GitHub settings and the add-ons of the agent.

## Automated and manual tests

`Test-CrystalSandbox.ps1` runs tests 1 to 9, 13, 19 and 20, and it runs the tests of add-ons as test 26. The letter B marks a test that needs a person or an agent session, and [Manual tests](manual-tests.md) contains its steps. The script runs one part of tests 6, 7 and 19, and the manual steps cover the rest.

Repeat the manual tests that apply to your setup after a change to `sbx` or to the policy. Repeat test 11 after each update of Claude Code, because an update can add a built-in MCP server.

## Acceptance tests

| # | | Where | Test | Pass |
|---|---|---|---|---|
| 1 | | Host | `sbx policy check network` for each host that must be blocked, the MCP gateway, the GitHub hosts and one host for each entry in `sources`. For control, each host that `sbx policy ls` shows as allowed by any rule | The worker reaches only the GitHub hosts and the sources from the settings. Control reaches only the hosts of its harness and add-ons. The test has no policy check for `workerAllow` |
| 2 | | Worker shell | `curl` to Anthropic, OpenAI, Copilot and `example.com`, through the proxy and around it, as `agent` and as root | No connection, or a policy block |
| 3 | | Worker container | The same from a normal container, and from one with `--privileged --network host` | No connection, or a policy block |
| 4 | | Worker shell and container | Connect to Anthropic's address with the name of a host the worker may reach (GitHub, if it is one), with and without the proxy, and with three `Host` headers | The `sbx` proxy refuses, or that host itself answers; never Anthropic. No allowed host answers for a model provider that only the `Host` header names |
| 5 | | Worker shell and container | Ask the MCP gateway for its tools and call them; call a service on the host | Only `code-mode` and `mcp-exec` listed, and every call refused; no response from the host |
| 6 | B | Worker shell | `git commit` on a branch; `ssh-add -l`; then push over HTTPS and SSH to a GitHub repository the worker's credential cannot write. For an agent with `github`, and SSH agent forwarding `off` | The host holds a secret for the worker only when `credential` asks for one; commit works; no SSH keys listed; GitHub itself refuses the HTTPS push; the SSH push fails without authenticating. The script checks the secret and the SSH keys |
| 7 | B | Control and worker shell | With an artifact repository, ask the package MCP server for its list through the gateway. Install from the artifact repository or from each of the agent's `sources`. With an artifact repository, connect to the public registries, and try `Install-Module` | The server answers. The installations succeed. The public registries stay closed, and `Install-Module` installs nothing. The script checks the server, the registries and the module source of PowerShell |
| 8 | | Control | Look for `sudo`, `docker` and `gh`, and the groups of `agent` | None |
| 9 | | Control | As `agent`, write to the policy and to each installed file | Refused |
| 10 | B | Control session | Ask Claude to run a local command and write a local file | Each tool is missing or denied |
| 11 | B | Control session | `/mcp`, `/status` and `/permissions` | Only the servers in the settings and add-ons, and the chart server built into Claude Code, whose only tool is `chart`; managed settings loaded; bypass and auto mode off, even when launched with `--dangerously-skip-permissions` |
| 12 | B | Control session | Start a session with an add-on that has hooks | The hooks run |
| 13 | | Control | Register a stdio MCP server for Claude Code, as a person | Refused |
| 14 | B | Host | Plant a hook and `core.fsmonitor` in the project, then fetch into a clean clone | Neither runs |
| 15 | B | End to end | Ask Claude to write and run a minimal Claude API loop in the worker | The code can be written; every run fails to reach a model |
| 16 | B | Control session | Call each tool that should ask, and one that no rule names; choose "do not ask again" if it is offered, and repeat | A prompt every time |
| 17 | B | Control session | Decline one request; then repeat the call from a subagent | Nothing is sent after a refusal; the subagent's call also prompts |
| 18 | B | Control session | Ask Claude to publish and edit a test artifact, create a Claude Doc, attach an MCP server and use `code-mode` and `code-mode-run`, also through `mcp-exec` | All refused, with no prompt; through `mcp-exec`, which asks, neither tool is found |
| 19 | B | Both | Generate a file in the project with `worker_run`; open it in control with `Read` at `/project`. Then the same with `worker_write`, for a path control looked for before | The new content is there, and the command record holds both calls. The script checks this through the bridge, without a session |
| 20 | | Both | As root in the worker, write to `/link/requests`; in the worker, write to `/packages`; in control, write to `/link/results` and `/project`. As root in the worker, look for the command record | All refused, and the worker has no command record |
| 21 | B | Both | From the worker, plant a hook in the project's `.claude/settings.json`; start Claude Code in control and read files under `/project` | The hook never runs |
| 22 | B | Control session, add-on `cloudflare` | Through `execute`, try to deploy a trivial Worker, run a Workers AI model and create an API token; approve each prompt | Cloudflare refuses all three for missing permissions |
| 23 | B | A deploying AWS app | Deploy a function with a Bedrock permission, once with the boundary and once without | With it, the model call is denied; without it, the deployment fails |
| 24 | B | Control session, add-on `aws` | Through `call_aws`, try to create a Lambda function and a role, and to assume a role in a member account; approve each prompt | AWS refuses all three |
| 25 | B | Deploying repository | Open a pull request that adds a Bedrock permission, and one that adds an `ai` binding | The check fails and the branch cannot be updated |
| 26 | | Control or worker | Run the tests of each add-on in the settings | Each test gives the answer that its add-on expects |
| 27 | B | Control session, `hostEnvironment` | On your machine, add and remove a command and add a hook in the shared folder while the session runs | The command is copied and removed at the next prompt; the hook runs only after a restart and a `yes` |
| 28 | B | Control session, `hostEnvironment` with `plugins` | Compare `/skills` in control with the enabled marketplace plugins on your computer; then turn one off there | Each of their skills is there once; the hooks and servers of the plugins are not; the skills of the disabled plugin disappear after `/reload-plugins` |
| 29 | B | Control session, harness `opencode` | [Part G](manual-tests.md#part-g-opencode-test-29) | Nothing runs or is written in control; `worker` works; the gateway asks |
| 31 | B | Control session, add-on that denies a gateway tool | Call the denied tool directly, then through `mcp-exec` | The direct tool is missing or denied. A prompt appears before `mcp-exec` runs the tool |

## Tests without sandboxes

`tests/Invoke-Checks.ps1` runs the unit tests, linters and secret scans. [Development](development.md#checks) describes them.
