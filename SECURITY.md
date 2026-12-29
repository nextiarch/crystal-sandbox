# Security

## Report a vulnerability

Report it privately. Open the **Security** tab of the repository and choose **Report a vulnerability**, or use [the form](https://github.com/nextiarch/crystal-sandbox/security/advisories/new). Keep it out of public issues.

Include the commit, your versions of `sbx` and Claude Code, the steps and the result. Leave out tokens and account IDs.

## Supported versions

The latest commit on `main` receives fixes.

## Scope

| Report | Documented limit |
|---|---|
| Code in the worker reaches a model provider, an MCP server or a service on the host with the default settings | Code that is pushed and then runs somewhere else |
| Code in the worker changes a request, or runs something in control or on the host | Access that a user grants in the settings, in `sbx` or in an approval |
| The agent runs a command or writes a file in control | The effect of an MCP call that a user approved |
| The included artifact repository serves a package that the settings do not list | Git or scripts that a user runs on the host inside an agent's folder |
| A setting or an add-on loosens a rule of the core | |
| A credential enters a sandbox, a log or the security record | |

[Security model](docs/security.md#remaining-risks) lists the remaining risks. Report a fault in Docker Sandboxes or Claude Code to Docker or Anthropic.
