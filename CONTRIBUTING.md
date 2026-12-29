# Contributing

Report a vulnerability privately, as [SECURITY.md](SECURITY.md) describes. For every other change that is larger than a small fix, open an issue first.

## Scope

The core contains only what the protection needs. A company, a service or a personal preference belongs in a setting or an [add-on](docs/addons.md). A change must keep generated code away from models and out of control.

## Make a change

1. Fork the repository and create a branch.
2. Change the code, its tests, the documents and the affected requirements in the [specification](docs/specification.md#change-a-requirement) together.
3. Run the [checks](docs/development.md#checks). They need PowerShell 7.4 or later, Python 3, Bandit, and Gitleaks or Docker.
4. If the change affects a sandbox, run `Test-CrystalSandbox.ps1` on a supported computer and state the result in the pull request. GitHub Actions cannot run these tests.
5. Add a line to `CHANGELOG.md` and open a pull request.

## Rules for files

| File | Rule |
|---|---|
| Any file | Leave out tokens, model keys, account IDs and names from your own setup |
| Scripts, programs, Dockerfiles and YAML files | Start with the license notice that the existing files have |
| Documents | Cover the control and worker model, link to Docker's and Anthropic's documentation for their products, and leave out test results |

Contributions are under the [Apache License 2.0](LICENSE).
