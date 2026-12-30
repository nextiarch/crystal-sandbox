# Changelog

## Unreleased

- The diagram in the README shows the shared folders as folders.
- The README states that the project is independent of the vendors it names, and that third-party software has its own license terms.
- `artifactRepository` serves PowerShell modules from the PowerShell Gallery. `allow` has the new list `powershell`, and `addresses` the new address `powershell`. The worker installs them with `Install-PSResource`.
- Existing sandboxes must be rebuilt once for this: run `sbx rm <agent>-worker`, then the installer with `-Full -RebuildControl`.
- Test 19 passes when the acceptance tests run more than once in the same PowerShell window. Each run now has its own mark in the command record.
- Test 4 no longer takes the error pages of a host at Akamai for the answer of a model provider. It leaves out only the reference number, which is new on each page.

## 0.01

This is the first public version.

- Each agent has a pair of sandboxes. The agent runs in control, which reaches the model provider, and uses the worker to write and execute code.
- Claude Code is the harness in control. OpenCode is experimental.
- Packages and images come from an artifact repository, through an MCP server in control. Setup runs Nexus Repository Community Edition, which serves only the names in the settings, or uses your own repository.
- The command record keeps every request of the agent to the worker, in a folder that the worker has no access to.
- Settings define package sources, hosts, GitHub access, images, MCP servers and your own Claude Code settings.
- The worker can reach AWS and Azure hosts that the settings name. Setup refuses their model endpoints.
- Control reaches a remote MCP server, such as a connector of claude.ai, only when the settings name its address.
- Two add-ons are included and off by default: Cloudflare and AWS.
- The documentation covers architecture, security, configuration, operations, add-ons, testing and development. The specification numbers each requirement and names its check.
- Each script, program and build file carries the notice of the Apache License 2.0.
- Windows 11 is the supported system.

Changes to settings from before this version:

- `artifactRepository` replaces the public `sources` in the example settings. Setup refuses both together.
- `github.credential` has the new value `own`. Setup now removes the worker's GitHub secret under `none` and without `github`. Before you run setup, choose `own` if you stored a secret for the worker yourself.
- `hostEnvironment.share` refuses the file with the Claude Code sign-in, and a folder that contains it.
- `workerAllow` refuses more model providers and model download sites.
- Control must be rebuilt once, because it mounts the folder of the command record.
- Setup closes a worker host that it opened earlier when the settings no longer name it.
