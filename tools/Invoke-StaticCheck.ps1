<#
.SYNOPSIS
Static job of the script CI: validates every changed script file, computes requirements and
danger tags (patterns + AST), runs PSScriptAnalyzer on the PowerShell steps, writes a JSON
result and sets the job outputs ok / severe / hasPcSteps. Never runs the scripts.
.PARAMETER NameStatus
Lines from `git diff --name-status --no-renames`, e.g. "A<TAB>scripts/<id>/script.anyscript.json".
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$RepoRoot,
    [AllowEmptyCollection()][string[]]$NameStatus = @(),
    [Parameter(Mandatory)][string]$OutFile,
    [switch]$SingleScriptOnly,
    [switch]$SkipAnalyzer
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AnyScript.Analysis.psm1') -Force

$scriptPath = [regex]::new('^scripts/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})/script\.anyscript\.json$')
$maxBytes = 262144
$errors = [System.Collections.Generic.List[string]]::new()
$results = [System.Collections.Generic.List[object]]::new()

$changes = @(foreach ($line in $NameStatus) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $parts = $line -split "`t"
        [pscustomobject]@{ Status = $parts[0].Substring(0, 1); Path = $parts[-1] }
    })
$scriptChanges = @($changes | Where-Object { $scriptPath.IsMatch($_.Path) })
if ($SingleScriptOnly) {
    foreach ($c in $changes | Where-Object { -not $scriptPath.IsMatch($_.Path) }) {
        $errors.Add("A submission may only change scripts/<id>/script.anyscript.json (it also changes $($c.Path)).")
    }
    if ($scriptChanges.Count -ne 1) { $errors.Add("A submission must change exactly one script (it changes $($scriptChanges.Count)).") }
}

foreach ($c in $scriptChanges) {
    $itemId = $scriptPath.Match($c.Path).Groups[1].Value
    if ($c.Status -eq 'D') {
        $results.Add([ordered]@{ path = $c.Path; itemId = $itemId; deleted = $true; ok = $true }); continue
    }
    $r = [ordered]@{
        path = $c.Path; itemId = $itemId; deleted = $false; ok = $false; sha256 = ''
        validationErrors = @(); parseErrors = @(); requirements = @(); tags = @(); severe = $false
        hasPcSteps = $false; analyzer = @()
    }
    $bytes = [System.IO.File]::ReadAllBytes((Join-Path $RepoRoot $c.Path))
    $r.sha256 = Get-AnyScriptSha256 $bytes
    if ($bytes.Length -gt $maxBytes) { $r.validationErrors = @("The file is larger than $maxBytes bytes."); $results.Add($r); continue }
    try { $doc = Read-AnyScriptJson ([System.Text.UTF8Encoding]::new($false, $true).GetString($bytes)) }
    catch { $r.validationErrors = @("The file is not valid UTF-8 JSON: $($_.Exception.Message)"); $results.Add($r); continue }
    $r.validationErrors = @(Test-AnyScriptShape $doc)
    if ($r.validationErrors.Count -eq 0) {
        $a = Get-AnyScriptAnalysis -Script $doc
        $r.requirements = $a.requirements; $r.tags = $a.tags; $r.severe = $a.severe; $r.parseErrors = $a.parseErrors
        $r.hasPcSteps = @($doc['steps'] | Where-Object { $_['on'] -eq 'pc' -and $_['do'] -eq 'powershell' }).Count -gt 0
        if (-not $SkipAnalyzer) {
            # https://learn.microsoft.com/powershell/module/psscriptanalyzer/invoke-scriptanalyzer
            $defaults = Get-AnyScriptDefaultValues $doc
            $i = 0
            $r.analyzer = @(foreach ($s in $doc['steps']) {
                    if ($s['do'] -eq 'powershell') {
                        $code = (Resolve-AnyScriptStep -Step $s -Values $defaults)['code']
                        foreach ($d in Invoke-ScriptAnalyzer -ScriptDefinition $code -Severity Error, Warning -ExcludeRule PSAvoidUsingWriteHost, PSAvoidUsingPositionalParameters) {
                            [ordered]@{ step = $i; rule = $d.RuleName; severity = "$($d.Severity)"; line = $d.Line; message = $d.Message }
                        }
                    }
                    $i++
                })
        }
    }
    $r.ok = $r.validationErrors.Count -eq 0 -and $r.parseErrors.Count -eq 0
    $results.Add($r)
}

$ok = $errors.Count -eq 0 -and @($results | Where-Object { -not $_.ok }).Count -eq 0
$out = [ordered]@{
    version    = 1
    ok         = $ok
    errors     = $errors.ToArray()
    severe     = @($results | Where-Object { $_.Contains('severe') -and $_.severe }).Count -gt 0
    hasPcSteps = @($results | Where-Object { $_.Contains('hasPcSteps') -and $_.hasPcSteps }).Count -gt 0
    scripts    = $results.ToArray()
}
New-Item -ItemType Directory -Force -Path (Split-Path $OutFile) | Out-Null
[System.IO.File]::WriteAllText($OutFile, ($out | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
if ($env:GITHUB_OUTPUT) {
    Add-Content -Path $env:GITHUB_OUTPUT -Value @(
        "ok=$($ok.ToString().ToLowerInvariant())",
        "severe=$($out.severe.ToString().ToLowerInvariant())",
        "hasPcSteps=$($out.hasPcSteps.ToString().ToLowerInvariant())")
}
foreach ($m in $errors) { Write-Host "::error::$m" }
foreach ($s in $results) { foreach ($m in @($s['validationErrors']) + @($s['parseErrors'] | ForEach-Object { "Step $($_.step + 1), line $($_.line): $($_.message)" })) { if ($m) { Write-Host "::error file=$($s.path)::$m" } } }
if (-not $ok) { exit 1 }
