# AnyPad scripts

Every script in the AnyPad script store, official and community. Each lives at
`scripts/<item id>/script.anyscript.json` (format: AnyPad's script format, version 1).

**You do not need a GitHub account to publish.** Scripts are submitted from the AnyPad app; the
AnyPad bot opens a pull request from `anypad-scripts/scripts-submissions` and the store follows
the CI result. Pull requests opened by hand are not merged.

## What CI does

- **Static check** (Linux): validates the file, computes requirements and danger tags (the same
  rules as the app, plus a PowerShell AST pass), and runs PSScriptAnalyzer.
- **Run on a clean Windows** (only without severe tags): runs the PC steps with their timeouts.
  TV, console and Wake-on-LAN steps cannot be tested here.
- **Report**: a separate workflow on `main` recomputes the tags from the file and reports to the
  store. It never runs submitted code.
- Merged scripts are published to the store by the **Publish** workflow.

Severe tags (`deletesFiles`, `downloadsAndRuns`, `admin`, `systemSettings`, `obfuscated`) wait
for a maintainer's review.

## License

Every script here is licensed under MIT-0 (see `LICENSE`); publishers confirm this when they publish.

## Working on the tools

`pwsh -Command "Invoke-Pester ./tests -Output Detailed"` (Pester 5.7.1, PSScriptAnalyzer 1.25.0).
The tools are maintained in the AnyPad repository under `store/scripts-repo` and exported with
`store/Export-ScriptsRepo.ps1`; change them there.
