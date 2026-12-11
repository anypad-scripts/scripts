<#
.SYNOPSIS
Publish job (push to main, trusted): the payload for the script-publish function: every added,
changed or deleted script with its exact text, SHA-256, requirements and danger tags.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$RepoRoot,
    [AllowEmptyCollection()][string[]]$NameStatus = @(),
    [Parameter(Mandatory)][string]$CommitSha,
    [Parameter(Mandatory)][string]$OutFile
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AnyScript.Analysis.psm1') -Force

$pathRe = [regex]::new('^scripts/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})/script\.anyscript\.json$')
$changes = @(foreach ($line in $NameStatus) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $parts = $line -split "`t"
        $path = $parts[-1]
        if (-not $pathRe.IsMatch($path)) { continue }
        $itemId = $pathRe.Match($path).Groups[1].Value
        if ($parts[0].StartsWith('D')) { [ordered]@{ itemId = $itemId; deleted = $true }; continue }
        $bytes = [System.IO.File]::ReadAllBytes((Join-Path $RepoRoot $path))
        $text = [System.Text.UTF8Encoding]::new($false, $true).GetString($bytes)
        $doc = Read-AnyScriptJson $text
        $problems = @(Test-AnyScriptShape $doc)
        if ($problems.Count) { throw "$path is not a valid script: $($problems -join ' ')" }
        $a = Get-AnyScriptAnalysis -Script $doc
        [ordered]@{
            itemId = $itemId; deleted = $false; content = $text; sha256 = Get-AnyScriptSha256 $bytes
            requirements = $a.requirements; tags = $a.tags
        }
    })
New-Item -ItemType Directory -Force -Path (Split-Path $OutFile) | Out-Null
[System.IO.File]::WriteAllText($OutFile, ([ordered]@{ commitSha = $CommitSha; changes = $changes } | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
