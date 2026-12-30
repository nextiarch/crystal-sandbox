## Packages

The worker reaches no package registry. npm and PyPI packages, PowerShell modules and container images come from the user's artifact repository, through the MCP server of this sandbox.

- Get them with `fetch_packages`, `fetch_project` (a `package-lock.json` or a requirements file) or `fetch_image`. Then install in the worker as usual, with `npm ci`, `npm install`, `pip install`, `Install-PSResource` or the `docker load` command in the answer. `list_packages` shows what is there.
- When the repository refuses names, tell the user all of them and stop. The user decides what the repository serves. Don't look for another source.
- PowerShell finds modules in `/packages/powershell` with `Install-PSResource` only. `Install-Module` looks for the PowerShell Gallery, which the worker can't reach. `Install-Module` prints an error in the worker but can still exit with code 0. Use `Install-PSResource`, and set `$ErrorActionPreference = 'Stop'` in scripts.
- PyPI packages come as wheels only. A container in the worker doesn't see the npm registry of the worker, which listens on 127.0.0.1; use `--network host` for a build that needs it.
