<#
.SYNOPSIS
Run job of the script CI (Windows runner only): runs the PC steps of each script that passed
the static job, the way the AnyPad host runs them (Windows PowerShell 5.1, code on stdin, the
step's timeout), and writes the per-step result. TV, console and Wake-on-LAN steps are marked
notTestable; keyboard and media steps are skipped.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$RepoRoot,
    [Parameter(Mandatory)][string]$StaticResult,
    [Parameter(Mandatory)][string]$OutFile,
    [int]$TotalCapSec = 600,
    [string]$PowerShellExe = (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AnyScript.Analysis.psm1') -Force

# Same bootstrap as host/src/AnyPadHost/Services/Scripts/PowerShellRunner.cs.
$bootstrap = @'
[Console]::OutputEncoding=[Text.Encoding]::UTF8;$ProgressPreference='SilentlyContinue';$ErrorActionPreference='Continue';$c=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([Console]::In.ReadToEnd()));& ([ScriptBlock]::Create($c+"`n"+'if(-not $?){exit 1}'))
'@.Trim()
$arguments = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ' +
    [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($bootstrap))
$maxOutput = 4000

function Limit-Text([string]$Text) { if ($Text.Length -le $maxOutput) { $Text } else { $Text.Substring(0, $maxOutput) + "`n[cut]" } }

function Invoke-CodeStep([string]$Code, [int]$TimeoutSec) {
    $psi = [System.Diagnostics.ProcessStartInfo]::new($PowerShellExe, $arguments)
    # No CreateNoWindow: on Windows PowerShell 5.1 a window-less child then reads a byte order
    # mark in front of stdin. StandardInputEncoding (PowerShell 7 / .NET) rules that out too.
    $psi.UseShellExecute = $false
    if ($psi.PSObject.Properties['StandardInputEncoding']) { $psi.StandardInputEncoding = [System.Text.UTF8Encoding]::new($false) }
    $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8; $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $p = [System.Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEndAsync(); $err = $p.StandardError.ReadToEndAsync()
    # Raw ASCII bytes, like the host: a StreamWriter could add a byte order mark.
    $payload = [System.Text.Encoding]::ASCII.GetBytes([Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($Code)))
    $p.StandardInput.BaseStream.Write($payload, 0, $payload.Length)
    $p.StandardInput.Close()
    $timedOut = -not $p.WaitForExit($TimeoutSec * 1000)
    if ($timedOut) {
        if ($PSVersionTable.PSVersion.Major -ge 6) { $p.Kill($true) } else { & taskkill.exe /T /F /PID $p.Id | Out-Null }
        [void]$p.WaitForExit(5000)
    }
    # A background child that inherited the pipes can keep them open; read for 2 s more at most.
    [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($out, $err), 2000)
    return [ordered]@{
        status     = if ($timedOut) { 'timedOut' } elseif ($p.ExitCode -eq 0) { 'passed' } else { 'failed' }
        exitCode   = if ($timedOut) { $null } else { $p.ExitCode }
        durationMs = [int]$sw.ElapsedMilliseconds
        stdout     = Limit-Text $(if ($out.IsCompleted) { $out.Result } else { '' })
        stderr     = Limit-Text $(if ($err.IsCompleted) { $err.Result } else { '' })
    }
}

$static = Get-Content $StaticResult -Raw -Encoding utf8 | ConvertFrom-Json
$deadline = [DateTime]::UtcNow.AddSeconds($TotalCapSec)
$scripts = @(foreach ($sr in @($static.scripts)) {
        if ($sr.deleted -or -not $sr.ok) { continue }
        $doc = Read-AnyScriptJson (Get-Content (Join-Path $RepoRoot $sr.path) -Raw -Encoding utf8)
        $values = Get-AnyScriptDefaultValues $doc
        $stopped = $false
        $steps = @(for ($i = 0; $i -lt $doc['steps'].Count; $i++) {
                $s = Resolve-AnyScriptStep -Step $doc['steps'][$i] -Values $values
                $optional = $s.Contains('optional') -and $s['optional'] -eq $true
                $r = [ordered]@{ index = $i; on = $s['on']; do = $s['do']; optional = $optional }
                $left = [int]($deadline - [DateTime]::UtcNow).TotalSeconds
                if ($stopped) { $r.status = 'skipped' }
                elseif ($s['on'] -ne 'pc' -or $s['do'] -eq 'wake') { $r.status = 'notTestable' }
                elseif ($s['do'] -eq 'powershell') {
                    if ($left -le 0) { $r.status = 'timedOut'; $r.detail = 'total time cap reached' }
                    else {
                        $timeout = if ($s.Contains('timeoutSec') -and $s['timeoutSec']) { [int]$s['timeoutSec'] } else { 30 }
                        foreach ($kv in (Invoke-CodeStep -Code $s['code'] -TimeoutSec ([Math]::Min($timeout, $left))).GetEnumerator()) { $r[$kv.Key] = $kv.Value }
                    }
                    if ($r.status -ne 'passed' -and -not $optional) { $stopped = $true }
                }
                elseif ($s['do'] -eq 'openApp') {
                    # Informational: a clean Windows lacks most apps, so this never fails the run.
                    try { Start-Process -FilePath $s['app'] -ErrorAction Stop; $r.status = 'passed' } catch { $r.status = 'failed'; $r.detail = $_.Exception.Message }
                    $r.informational = $true
                }
                else { $r.status = 'skipped' }
                $r
            })
        $failed = @($steps | Where-Object { $_.do -eq 'powershell' -and -not $_.optional -and $_.status -in @('failed', 'timedOut') })
        [ordered]@{ itemId = $sr.itemId; path = $sr.path; ok = $failed.Count -eq 0; steps = $steps }
    })
New-Item -ItemType Directory -Force -Path (Split-Path $OutFile) | Out-Null
[System.IO.File]::WriteAllText($OutFile, ([ordered]@{ version = 1; scripts = $scripts } | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
