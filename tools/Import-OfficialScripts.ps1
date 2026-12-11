<#
.SYNOPSIS
Copies AnyPad's scripts/official/*.anyscript.json into this repo as scripts/<id>/script.anyscript.json.
Each id is derived from the file name (New-AnyScriptOfficialId), so re-running updates the same items.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Source,
    [Parameter(Mandatory)][string]$Destination
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AnyScript.Analysis.psm1') -Force
foreach ($f in Get-ChildItem -LiteralPath $Source -Filter '*.anyscript.json' | Sort-Object Name) {
    $slug = $f.Name -replace '\.anyscript\.json$', ''
    $id = New-AnyScriptOfficialId $slug
    $dir = Join-Path $Destination $id
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $dir 'script.anyscript.json') -Force
    [pscustomobject]@{ Slug = $slug; ItemId = $id }
}
