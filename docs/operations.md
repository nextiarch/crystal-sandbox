# Operations

This document covers daily use, changes, updates, uninstallation and troubleshooting. Run the commands in the `automation` folder on the host. [The README](../README.md#quick-start) covers the first installation.

## Daily use

| Task | Action |
|---|---|
| Start the agent | `sbx run --name <agent>-control` |
| Add a repository | Ask the agent to clone it. The worker puts it in `/project/<repo>` |
| Build, test or run code | Ask the agent. The worker executes the command |
| Read the files on the host | Open `<host.root>/<agent>/project/<repo>` |
| See the worker's connections | `sbx policy log <agent>-worker` |
| See hosts that wait for approval | `sbx policy approval ls` |
| Start a stopped worker | `sbx exec <agent>-worker true` |

The harness starts outside your repositories, so their skills and hooks stay inactive. The installed instructions tell the agent to read `/project/<repo>/CLAUDE.md` before it works in a repository.

> [!IMPORTANT]
> Run Git, scripts and build tasks for these repositories only in the worker. [Repositories on the host](security.md#repositories-on-the-host) gives the reason and the way to get the work.

### Approve a host

The worker needs [your approval](https://docs.docker.com/ai-governance/local/approvals/) for each unlisted host. [Network access](configuration.md#network-access) states what to check first. Put a host that the agent needs permanently in `workerAllow`.

An approval has no effect on a host that a deny rule covers. The built-in denies include `**.claude.com` and `**.anthropic.com`, so the worker cannot read documentation on those sites. Save such pages in the project folder from the host.

### Allow a package

1. Ask the agent for the full list when the repository refuses a package. Each refusal names every missing package.
2. Add the names that you accept to `artifactRepository.allow`.
3. Run `./Install-CrystalSandbox.ps1 -Agent <agent> -Full`.
4. Ask the agent to repeat the request.

For your own repository, allow the package there.

## Apply a change

1. Edit `settings.local.json`; see [Configuration](configuration.md).
2. Run `./Install-CrystalSandbox.ps1 -Agent <agent> -Full`.
3. Follow the message if setup reports that a sandbox is out of date.

| Change | Result |
|---|---|
| `sources`, `workerAllow`, `workerDeny`, `github.credential`, names in `artifactRepository.allow` | Applied to the existing sandboxes |
| Adding or removing `artifactRepository` | Control must be rebuilt, and the worker must be recreated |
| `mcpServers`, `remoteMcpServers`, `allowTools`, `addons`, `hostEnvironment`, `harness` | Control must be rebuilt |
| Adding or removing `github` | Control must be rebuilt. With `cli` set to `true`, the worker must also be recreated |
| `github.cli` | Control must be rebuilt, and the worker must be recreated |
| `packages` | The worker must be recreated |
| `images.harness`, `images.control` | Control must be rebuilt |
| `images.worker` | The worker must be recreated |
| `images.probe` | Used by the next run of the acceptance tests |
| `host.sshAgentForwarding` | `off` applies to every sandbox and stops the running ones. Removing the setting leaves forwarding as it is |

Setup closes a host that it opened for the worker after you delete the host from the settings. It keeps a rule that you added with `sbx` and names it in a warning. Remove such a rule yourself:

```powershell
sbx policy rm network --sandbox <agent>-worker --resource packages.example.com:443
```

## Rebuild a sandbox

| Sandbox | Command | Lost |
|---|---|---|
| Control | `./Install-CrystalSandbox.ps1 -Agent <agent> -Full -RebuildControl` | Conversations in control, and the hooks that you accepted there |
| Worker | `sbx rm <agent>-worker`, then the installer with `-Full` | Everything in the worker outside `/project` |

`-RebuildControl` replaces a control only when it is out of date. To replace a current one, run `sbx rm <agent>-control` and then the installer with `-Full`.

Exit the agent's session before you rebuild control. Setup builds the new control image first, so a failed build keeps the existing sandbox. The project folder stays on the host in both cases.

## Update

| Component | Action |
|---|---|
| crystal-sandbox | `git pull`, review the changes, then run the installer with `-Full` |
| Claude Code | `sbx rm <agent>-control`, then run the installer with `-Full`. Conversations in control are lost |
| `sbx` | Update it as Docker describes, then run `./Test-CrystalSandbox.ps1 -Agent <agent>` |

## Add or remove an agent

To add an agent, add an entry to `agents` and run the installer with `-Agent <name> -Full`. When the settings contain more than one agent, each script except `Copy-CrystalSandbox.ps1` needs `-Agent`.

To remove an agent:

1. Run `sbx secret ls` and remove a GitHub secret of the worker with `sbx secret rm github --sandbox <agent>-worker`.
2. Run `sbx rm <agent>-control` and `sbx rm <agent>-worker`.
3. With an artifact repository, run `sbx mcp rm packages-<agent>`.
4. Delete its entry from `agents`.
5. Delete `<host.root>/<agent>` if you no longer need the project files and the command record.
6. Delete `<host.logs>/state/<agent>`, which holds the add-ons that you accepted.

## Uninstall

1. Remove each agent as described above.
2. Remove the included artifact repository with its packages and settings:

    ```powershell
    docker rm --force crystal-sandbox-nexus
    docker volume rm crystal-sandbox-nexus-data
    docker network rm crystal-sandbox-packages
    docker image rm sonatype/nexus3:latest mcp/crystal-sandbox/package-server:latest
    ```

3. Remove the control images. `docker image ls "crystal-sandbox-*"` lists them, and `docker image rm <name>` removes one.
4. Turn SSH agent forwarding on again if you want it. The restart stops every running sandbox:

    ```powershell
    sbx settings set ssh.agentForwardingEnabled true
    sbx daemon restart
    ```

5. Choose another network preset if you want one. [`sbx policy reset`](https://docs.docker.com/ai-governance/local/network-rules/#reset-local-policy) deletes all local rules, stops running sandboxes and asks for the preset.
6. Enter your earlier rules again. The installer saved a listing of them in `sbx-rules-<date>.txt` in `host.logs`, and `sbx` cannot import that file:

    ```powershell
    sbx policy allow network api.example.com:443
    sbx policy allow network --sandbox my-sandbox packages.example.com:443
    ```

7. Delete the folders `host.scripts` and `host.logs`.

## What the installer changes

`Install-CrystalSandbox.ps1` checks the current state and performs only the missing steps. You can run it again after an interruption.

| Step | Action | Scope |
|---|---|---|
| 1 | Reports a GitHub secret that all sandboxes share | None; information only |
| 2 | Turns SSH agent forwarding off when `host.sshAgentForwarding` is `off` | Every sandbox on the host |
| 3 | Saves the network rules in `host.logs`, resets them and selects Locked Down | Every sandbox on the host |
| 4 | Allows the hosts in `sbx-restore-<name>.txt` for the sandbox with that name | Your other sandboxes |
| 5 | Checks the settings, folders, MCP servers, network and SSH | None; information only |
| 6 | With `-Full`, builds the images, creates missing sandboxes, adds network rules and stores the GitHub secret you configured | This agent |
| 7 | With `-Full`, runs the acceptance tests | This agent |

Steps 2 and 3 share one confirmation. [A policy reset](https://docs.docker.com/ai-governance/local/network-rules/) deletes all local rules and stops running sandboxes. The parameter `-AcceptHostChanges` skips the question and still shows the list.

### Keep hosts open for other sandboxes

Before you run the installer, create the file `sbx-restore-<name>.txt` in `host.logs` for each of your other sandboxes. `<name>` is the name of the sandbox, and each line of the file holds one host:

```text
api.example.com:443
packages.example.com:443
```

Step 4 allows these hosts for that sandbox after the reset. A sandbox without a file asks for approval at its next connection.

## Scripts

`Get-Help ./<script> -Full` prints the parameters of a script.

| Script | Purpose | When to run it |
|---|---|---|
| `Install-CrystalSandbox.ps1` | Prepares the host. With `-Full`, also creates and tests an agent | Installation, changed settings, updates and rebuilds |
| `Setup-CrystalSandbox.ps1` | Creates or updates the sandbox pair of one agent | With `-CheckOnly`, to validate settings and host without changes |
| `Test-CrystalSandbox.ps1` | Runs the acceptance tests | After an update of `sbx` or a policy change |
| `Test-WorkerKit.ps1` | Tests the worker kit in the separate sandbox `worker-kit-test`, which each run creates again | After a change to `worker/` |
| `Copy-CrystalSandbox.ps1` | Copies reviewed files to `host.scripts` and verifies them by SHA-256 | When an agent edited this repository in its project folder |

| Parameter | Script | Effect |
|---|---|---|
| `-Agent <name>` | All except `Copy-CrystalSandbox.ps1` | Selects the agent |
| `-ConfigPath <file>` | All | Reads another settings file |
| `-Full` | Install | Creates the sandboxes and runs the tests |
| `-RebuildControl` | Install with `-Full`, Setup | Replaces an outdated control |
| `-AcceptAddons` | Install with `-Full`, Setup | Accepts new and changed add-ons and loaders without a question |
| `-AcceptHostChanges` | Install | Makes the changes to the whole host without a question |

Use the `-Accept` parameters only for changes that you have already reviewed.

### Copy reviewed changes

`Copy-CrystalSandbox.ps1` copies the repository that contains it to `host.scripts`. Review the changed repository first, then run its script from the host's `automation` folder:

```powershell
$changed = "$HOME/Sandboxes/<agent>/project/crystal-sandbox/automation"
& "$changed/Copy-CrystalSandbox.ps1" -ConfigPath (Resolve-Path ./settings.local.json).Path
```

The script lists each copied file and keeps your `settings.local.json`.

## Logs

| Source | Content |
|---|---|
| `crystal-sandbox-log.txt` in `host.logs` | Output of the last installer run |
| `crystal-sandbox-security.jsonl` in `host.logs` | Accepted and refused add-ons, built images, network rules that setup added or removed, rules of the included repository, registrations of the package server, and the result of storing or removing the GitHub secret |
| `<host.root>/<agent>/record` | [Command record](#read-the-command-record): every request of the agent to the worker |
| `sbx-rules-<date>.txt` in `host.logs` | Network rules saved before a reset |
| `sbx exec <agent>-worker cat /tmp/worker-runner.log` | Log of the runner in the worker |
| `sbx policy ls <agent>-worker --wide` | Network rules of the worker |
| `sbx policy log <agent>-worker` | Connections that the worker attempted |

### Read the command record

The folder `<host.root>/<agent>/record` holds one file for each session. [Architecture](architecture.md#command-record) describes the format. This command lists the calls of an agent whose arguments contain a word:

```powershell
Get-Content "$HOME/Sandboxes/<agent>/record/*.jsonl" | ConvertFrom-Json |
    Where-Object { $_.event -eq 'called' -and ($_.arguments | ConvertTo-Json) -match 'docker' } |
    Format-List time, tool, arguments
```

The files stay until you delete them. You can delete the files of ended sessions at any time.

## Troubleshooting

| Symptom | Action |
|---|---|
| `Every sandbox can reach: ...` | Run `Install-CrystalSandbox.ps1`, which selects the Locked Down preset |
| `MCP server NAME could not be inspected` | Register the server with `sbx mcp add`, or remove its name from the settings or the add-on |
| `All sandboxes share a GitHub secret` | Decide whether the worker should have this access. Docker describes how to [limit a secret to one sandbox](https://docs.docker.com/sandboxes-cli/configuration/credentials/#limit-a-secret-to-one-sandbox) |
| `No GitHub secret was stored` | Run `gh auth login` on the host and repeat the installer, or store a secret yourself |
| The worker didn't pick up the request | Run `sbx exec <agent>-worker true`, which starts the worker and its runner |
| `The call was not sent, because it could not be recorded` | Check that `<host.root>/<agent>/record` exists and that its disk has free space |
| `worker-runner isn't running` | Read the runner's log |
| `Approval required for <host>` in the worker | Review the host, then approve it or add it to `workerAllow` |
| `Blocked by local rule for <host>` in the worker | A deny rule covers the host, and an approval cannot open it. `sbx policy ls <agent>-worker --wide` shows the rule |
| Setup reports an organization policy | The scripts support hosts with a local policy. Ask your administrator about managed hosts |
| `The artifact repository refuses ...` in the agent's answer | [Allow the packages](#allow-a-package) that you accept |
| `backend registration changed or was revoked` | Run the installer with `-Full`, which loads the package server into control again |
| `settings.schema.json ... isn't the schema` | Restore that file with `git checkout`, and keep your settings in `settings.local.json` |
| An acceptance test fails | Read the output at the end of the run. Use the agent after every test passes |
