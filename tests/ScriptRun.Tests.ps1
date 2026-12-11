# Runs real Windows PowerShell 5.1 processes, so it only runs on Windows.
Describe 'Invoke-ScriptRun' -Skip:($PSVersionTable.PSVersion.Major -ge 6 -and -not $IsWindows) {
    BeforeAll {
        $tools = Join-Path $PSScriptRoot '../tools'
        $id = '11111111-1111-4111-8111-111111111111'
        $repo = Join-Path $TestDrive 'repo'
        New-Item -ItemType Directory -Force "$repo/scripts/$id" | Out-Null
        $json = @'
{"name":"Run test","params":[{"key":"w","label":"W","default":"it's"}],"steps":[
 {"on":"pc","do":"powershell","code":"Write-Output \"hi {{w}}\""},
 {"on":"tv","do":"openApp","app":"youtube"},
 {"on":"pc","do":"powershell","code":"exit 3","optional":true},
 {"on":"pc","do":"powershell","code":"Start-Sleep 20","timeoutSec":2},
 {"on":"pc","do":"powershell","code":"Write-Output never"}]}
'@
        [IO.File]::WriteAllText("$repo/scripts/$id/script.anyscript.json", $json, [Text.UTF8Encoding]::new($false))
        & (Join-Path $tools 'Invoke-StaticCheck.ps1') -RepoRoot $repo -NameStatus @("A`tscripts/$id/script.anyscript.json") -OutFile "$TestDrive/static.json" -SkipAnalyzer 6>$null
        & (Join-Path $tools 'Invoke-ScriptRun.ps1') -RepoRoot $repo -StaticResult "$TestDrive/static.json" -OutFile "$TestDrive/run.json"
        $Run = (Get-Content "$TestDrive/run.json" -Raw | ConvertFrom-Json).scripts[0]
    }
    It 'runs code with the param as a quoted literal' {
        $Run.steps[0].status | Should -BeExactly 'passed'
        $Run.steps[0].stdout.Trim() | Should -BeExactly "hi it's"
    }
    It 'marks TV steps as not testable' { $Run.steps[1].status | Should -BeExactly 'notTestable' }
    It 'continues after an optional failure and records the exit code' {
        $Run.steps[2].status | Should -BeExactly 'failed'
        $Run.steps[2].exitCode | Should -Be 3
    }
    It 'kills a step at its timeout' { $Run.steps[3].status | Should -BeExactly 'timedOut' }
    It 'skips the rest after a required failure' { $Run.steps[4].status | Should -BeExactly 'skipped' }
    It 'fails the run' { $Run.ok | Should -BeFalse }
}
