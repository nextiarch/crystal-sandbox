# Add-ons

An add-on extends control with MCP servers, tool rules, hooks, instructions and files. Each one is off until the settings name its folder:

```json
"addons": ["addons/cloudflare", "~/my-addons/session-notes"]
```

A relative path starts at the root of this repository. An agent uses every add-on in the top-level list unless it has its own `addons` list.

## Included add-ons

| Add-on | Requires on the host | Runs without approval | Asks for approval |
|---|---|---|---|
| `addons/cloudflare` | A server registered as `cloudflare` in `sbx mcp ls` | API and documentation search, account details, Worker connections and DNS records | `execute`, reading D1 rows, sending feedback and signing out |
| `addons/aws` | A server registered as `aws-mcp` | Command suggestions | `call_aws`, which runs any AWS command |

An approved call has every permission of the identity behind the server. That identity can deploy code that calls a model if its permissions allow it:

- **Cloudflare:** Run `addons/cloudflare/Set-CloudflareScopes.ps1` on the host. It signs the server in with the scopes in `cloudflare-scopes.psd1`, which exclude deployment. Run it again after you change that list.
- **AWS:** Give the server an identity that cannot create compute resources or roles, assume other roles, or call Bedrock.

If your server has another name, copy the add-on to your own folder and change `mcpServers` in the copy.

### Tool name conflicts

Tools of all gateway servers share the prefix `mcp__mcp-gateway__`. Two servers that offer a tool with the same name conflict, and `sbx` refuses to load the second one. [Docker's issue 636](https://github.com/docker/sbx-releases/issues/636) shows this error in versions 0.49 and 0.50, and announces the setting `mcp.useServerNamePrefixes` for version 0.51. The setting adds the server name to each tool name. The rules of an add-on must then use the longer names.

## Write an add-on

An add-on is a folder with an `addon.json`. Keep the folder outside every agent's folder, so that code in the worker cannot change it.

```json
{
  "schemaVersion": 1,
  "name": "session-notes",
  "description": "Loads and saves notes between sessions",
  "mcpServers": ["notes"],
  "files": ["scripts/session_start.py", "scripts/prompt_clock.py", "scripts/session_save.py"],
  "hooks": {
    "SessionStart":     [ { "run": ["python3", "-I", "scripts/session_start.py"], "timeout": 15 } ],
    "UserPromptSubmit": [ { "run": ["python3", "-I", "scripts/prompt_clock.py"], "timeout": 5 } ],
    "Stop":             [ { "run": ["python3", "-I", "scripts/session_save.py"], "timeout": 15 } ],
    "SessionEnd":       [ { "run": ["python3", "-I", "scripts/session_save.py"], "timeout": 15 } ]
  },
  "permissions": {
    "allow": ["mcp__mcp-gateway__notes-read", "mcp__mcp-gateway__notes-write"]
  }
}
```

### Manifest

`automation/addon.schema.json` defines the format.

| Key | Required | Effect |
|---|---|---|
| `schemaVersion` | Yes | `1` |
| `name` | Yes | Lower-case letters, digits and hyphens, with 40 characters at most |
| `description` | Yes | One line of up to 200 characters |
| `mcpServers` | No | Attaches servers that are registered with `sbx mcp add` |
| `files` | No | Copies files to `/opt/addons/<name>/` in control. Root owns them. The limits are 100 files and 1 MB for each file |
| `hooks` | No | Adds hooks to the managed policy. `run` starts a listed file with `python3`, `bash` or `sh`, and `timeout` is 1 to 60 seconds |
| `permissions` | No | Adds `allow`, `ask` and `deny` rules to the managed policy. A `deny` rule blocks the direct tool, and `mcp-exec` can run it [after your approval](security.md#approval-prompts) |
| `instructions` | No | Adds a Markdown file to the instructions of the agent |
| `controlAllow` | No | Opens hosts for control |
| `workerDeny` | No | Blocks hosts for the worker |
| `tests` | No | Adds acceptance tests. Each has `name`, `in` (`control` or `worker`), `run` and `expect` |

### Restrictions

Setup refuses an add-on that does any of the following:

- It sets a key that the schema does not define.
- It allows a built-in tool, a whole server or a pattern. Each allowed tool needs its full name.
- It allows a tool that the core or another add-on asks about or denies.
- It uses a hook event that [can approve a tool call](https://code.claude.com/docs/en/hooks), such as `PreToolUse` or `PermissionRequest`.
- It opens a host for the worker, or opens a host in `controlNever` for control.
- It blocks a host that the settings open for the worker.
- It names a file outside its folder or through a link.
- It has the name of another add-on.

### Trust

A hook is code that runs in control, where a model is reachable. Review an add-on as carefully as you review the core.

Setup shows the hooks, allowed tools and hosts of each new or changed add-on, and uses it after you type `yes`. The parameter `-AcceptAddons` skips the question and still shows the list. Setup builds from the same bytes that it checked and displayed. Setup never executes the code of an add-on on the host.
