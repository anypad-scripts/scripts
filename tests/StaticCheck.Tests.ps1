BeforeAll {
    $tools = Join-Path $PSScriptRoot '../tools'
    Import-Module (Join-Path $tools 'AnyScript.Analysis.psm1') -Force
    $script:Check = Join-Path $tools 'Invoke-StaticCheck.ps1'
    $script:Id = '11111111-1111-4111-8111-111111111111'
    $script:Path = "scripts/$script:Id/script.anyscript.json"

    function Set-Script([string]$Json) {
        $dir = Join-Path $TestDrive "repo/scripts/$script:Id"
        New-Item -ItemType Directory -Force $dir | Out-Null
        [IO.File]::WriteAllText((Join-Path $dir 'script.anyscript.json'), $Json, [Text.UTF8Encoding]::new($false))
    }
    function Invoke-Check([string[]]$NameStatus, [switch]$Single) {
        $out = Join-Path $TestDrive "static-$([guid]::NewGuid()).json"
        $global:LASTEXITCODE = 0
        & $script:Check -RepoRoot (Join-Path $TestDrive 'repo') -NameStatus $NameStatus -OutFile $out -SingleScriptOnly:$Single -SkipAnalyzer 6>$null
        [pscustomobject]@{ Exit = $global:LASTEXITCODE; Result = Get-Content $out -Raw | ConvertFrom-Json }
    }
}

Describe 'Invoke-StaticCheck' {
    It 'passes a clean script with its tags and hash' {
        Set-Script '{"name":"Clock","steps":[{"on":"pc","do":"powershell","code":"Get-Date"}]}'
        $r = Invoke-Check @("A`t$script:Path") -Single
        $r.Exit | Should -Be 0
        $r.Result.ok | Should -BeTrue
        $r.Result.severe | Should -BeFalse
        $r.Result.hasPcSteps | Should -BeTrue
        ($r.Result.scripts[0].tags -join ',') | Should -BeExactly 'runsCode'
        $r.Result.scripts[0].sha256 | Should -BeExactly (Get-AnyScriptSha256 ([IO.File]::ReadAllBytes((Join-Path $TestDrive "repo/$script:Path"))))
    }
    It 'flags a severe tag but still passes' {
        Set-Script '{"name":"Clean","steps":[{"on":"pc","do":"powershell","code":"Remove-Item $env:TEMP\\x"}]}'
        $r = Invoke-Check @("M`t$script:Path")
        $r.Result.ok | Should -BeTrue
        $r.Result.severe | Should -BeTrue
    }
    It 'fails invalid JSON' {
        Set-Script '{"name":'
        $r = Invoke-Check @("A`t$script:Path")
        $r.Exit | Should -Be 1
        $r.Result.scripts[0].validationErrors[0] | Should -BeLike 'The file is not valid UTF-8 JSON*'
    }
    It 'fails a PowerShell syntax error' {
        Set-Script '{"name":"Broken","steps":[{"on":"pc","do":"powershell","code":"if ("}]}'
        $r = Invoke-Check @("A`t$script:Path")
        $r.Exit | Should -Be 1
        $r.Result.scripts[0].parseErrors.Count | Should -BeGreaterThan 0
    }
    It 'fails a submission that changes anything else' {
        Set-Script '{"name":"Clock","steps":[{"on":"pc","do":"powershell","code":"Get-Date"}]}'
        $r = Invoke-Check @("A`t$script:Path", "M`ttools/AnyScript.Analysis.psm1") -Single
        $r.Exit | Should -Be 1
        $r.Result.errors[0] | Should -BeLike 'A submission may only change*'
    }
    It 'passes a deletion' {
        $r = Invoke-Check @("D`t$script:Path") -Single
        $r.Result.ok | Should -BeTrue
        $r.Result.scripts[0].deleted | Should -BeTrue
    }
    It 'writes the job outputs' {
        Set-Script '{"name":"TV","steps":[{"on":"tv","do":"openApp","app":"youtube"}]}'
        $env:GITHUB_OUTPUT = Join-Path $TestDrive 'out.txt'
        try { Invoke-Check @("A`t$script:Path") | Out-Null } finally { $file = $env:GITHUB_OUTPUT; Remove-Item Env:GITHUB_OUTPUT }
        (Get-Content $file) -join ' ' | Should -BeExactly 'ok=true severe=false hasPcSteps=false'
    }
}
