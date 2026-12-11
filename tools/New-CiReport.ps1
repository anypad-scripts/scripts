<#
.SYNOPSIS
Reporting job (workflow_run, trusted): turns a finished CI run into the payload for the
script-ci-report function. The PR, its file list and the script file are fetched from the
GitHub API as data; requirements, tags and validation are recomputed here with main's tools,
so a run cannot fake them. Analyzer warnings and run results come from the run's artifacts and
are informational only.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('checked', 'closed')][string]$Event,
    [Parameter(Mandatory)][string]$PrFile,
    [string]$FilesFile,
    [string]$ContentDir,
    [string]$ArtifactsDir,
    [Parameter(Mandatory)][string]$ForkRepo,
    [Parameter(Mandatory)][string]$HeadSha,
    [string]$RunUrl = '',
    [Parameter(Mandatory)][string]$OutFile
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AnyScript.Analysis.psm1') -Force

function Save($Object) {
    New-Item -ItemType Directory -Force -Path (Split-Path $OutFile) | Out-Null
    [System.IO.File]::WriteAllText($OutFile, ($Object | ConvertTo-Json -Depth 12), [System.Text.UTF8Encoding]::new($false))
}
function Read-JsonFile([string]$Path) {
    if ($Path -and (Test-Path -LiteralPath $Path)) { return Read-AnyScriptJson (Get-Content -LiteralPath $Path -Raw -Encoding utf8) }
    return $null
}

$pr = Read-JsonFile $PrFile
if ($pr['head']['repo']['full_name'] -ne $ForkRepo) { Save @{ skip = "PR $($pr['number']) is not from $ForkRepo" }; return }
if ($pr['head']['sha'] -ne $HeadSha) { Save @{ skip = "PR $($pr['number']) moved past $HeadSha; a newer run reports it" }; return }

if ($Event -eq 'closed') {
    Save ([ordered]@{ event = 'closed'; prNumber = $pr['number']; headSha = $HeadSha; merged = [bool]$pr['merged'] }); return
}

$pathRe = [regex]::new('^scripts/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})/script\.anyscript\.json$')
$files = @((Read-JsonFile $FilesFile)['files'])  # {"files": [...]}, as the workflow wraps the API list
$scriptFiles = @($files | Where-Object { $pathRe.IsMatch($_['filename']) })
$errors = @()
if ($files.Count -ne 1 -or $scriptFiles.Count -ne 1) { $errors += "A submission must change exactly one script file and nothing else." }

$entry = $null
if ($scriptFiles.Count -eq 1) {
    $f = $scriptFiles[0]
    $itemId = $pathRe.Match($f['filename']).Groups[1].Value
    if ($f['status'] -eq 'removed') { $entry = [ordered]@{ itemId = $itemId; deleted = $true } }
    else {
        $bytes = [System.IO.File]::ReadAllBytes((Join-Path $ContentDir $f['filename']))
        $entry = [ordered]@{
            itemId = $itemId; deleted = $false; sha256 = Get-AnyScriptSha256 $bytes
            validationErrors = @(); parseErrors = @(); requirements = @(); tags = @(); analyzer = @(); run = $null
        }
        try { $doc = Read-AnyScriptJson ([System.Text.UTF8Encoding]::new($false, $true).GetString($bytes)) }
        catch { $doc = $null; $entry.validationErrors = @('The file is not valid UTF-8 JSON.') }
        if ($null -ne $doc) {
            $entry.validationErrors = @(Test-AnyScriptShape $doc)
            if ($entry.validationErrors.Count -eq 0) {
                $a = Get-AnyScriptAnalysis -Script $doc
                $entry.requirements = $a.requirements; $entry.tags = $a.tags; $entry.parseErrors = $a.parseErrors
            }
        }
        $static = Read-JsonFile (Join-Path $ArtifactsDir 'static-results/static.json')
        if ($static) {
            $s = @($static['scripts'] | Where-Object { $_['itemId'] -eq $itemId }) | Select-Object -First 1
            if ($s -and $s.Contains('analyzer')) { $entry.analyzer = @($s['analyzer']) }
        }
        $run = Read-JsonFile (Join-Path $ArtifactsDir 'run-results/run.json')
        if ($run) {
            $r = @($run['scripts'] | Where-Object { $_['itemId'] -eq $itemId }) | Select-Object -First 1
            if ($r) { $entry.run = [ordered]@{ ok = [bool]$r['ok']; steps = @($r['steps']) } }
        }
    }
}
Save ([ordered]@{
        event = 'checked'; prNumber = $pr['number']; headSha = $HeadSha; runUrl = $RunUrl
        result = [ordered]@{ errors = $errors; script = $entry }
    })
