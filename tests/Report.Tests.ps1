BeforeAll {
    $tools = Join-Path $PSScriptRoot '../tools'
    Import-Module (Join-Path $tools 'AnyScript.Analysis.psm1') -Force
    $script:Id = '11111111-1111-4111-8111-111111111111'
    $script:Fork = 'anypad-scripts/scripts-submissions'
    $script:Text = '{"name":"Clean","steps":[{"on":"pc","do":"powershell","code":"ri $env:TEMP\\x"}]}'

    function Set-Json([string]$Path, $Object) {
        New-Item -ItemType Directory -Force (Split-Path $Path) | Out-Null
        [IO.File]::WriteAllText($Path, ($Object | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
    }
    function New-Report([string]$Event = 'checked', [string]$HeadRepo = $script:Fork, [string]$HeadSha = 'abc') {
        Set-Json "$TestDrive/pr.json" @{ number = 7; merged = $false; head = @{ sha = 'abc'; repo = @{ full_name = $HeadRepo } } }
        Set-Json "$TestDrive/files.json" @{ files = @(@{ filename = "scripts/$script:Id/script.anyscript.json"; status = 'added' }) }
        New-Item -ItemType Directory -Force "$TestDrive/content/scripts/$script:Id" | Out-Null
        [IO.File]::WriteAllText("$TestDrive/content/scripts/$script:Id/script.anyscript.json", $script:Text, [Text.UTF8Encoding]::new($false))
        Set-Json "$TestDrive/art/static-results/static.json" @{ scripts = @(@{ itemId = $script:Id; tags = @(); analyzer = @(@{ rule = 'PSAvoidUsingCmdletAliases' }) }) }
        Set-Json "$TestDrive/art/run-results/run.json" @{ scripts = @(@{ itemId = $script:Id; ok = $true; steps = @(@{ index = 0; status = 'passed' }) }) }
        $out = "$TestDrive/report-$([guid]::NewGuid()).json"
        & (Join-Path $tools 'New-CiReport.ps1') -Event $Event -PrFile "$TestDrive/pr.json" -FilesFile "$TestDrive/files.json" `
            -ContentDir "$TestDrive/content" -ArtifactsDir "$TestDrive/art" -ForkRepo $script:Fork -HeadSha $HeadSha -RunUrl 'https://run' -OutFile $out
        Get-Content $out -Raw | ConvertFrom-Json
    }
}

Describe 'New-CiReport' {
    It 'recomputes tags itself (the static artifact said none)' {
        $r = New-Report
        $r.event | Should -BeExactly 'checked'
        ($r.result.script.tags -join ',') | Should -BeExactly 'deletesFiles,runsCode'
        $r.result.script.sha256 | Should -BeExactly (Get-AnyScriptSha256 ([Text.Encoding]::UTF8.GetBytes($script:Text)))
    }
    It 'carries analyzer warnings and run results along' {
        $r = New-Report
        $r.result.script.analyzer[0].rule | Should -BeExactly 'PSAvoidUsingCmdletAliases'
        $r.result.script.run.ok | Should -BeTrue
    }
    It 'skips PRs that are not from the submissions fork' {
        (New-Report -HeadRepo 'someone/scripts').skip | Should -BeLike '*not from*'
    }
    It 'skips runs for an older head' {
        (New-Report -HeadSha 'old').skip | Should -BeLike '*moved past*'
    }
    It 'reports a closed PR' {
        $r = New-Report -Event closed
        $r.event | Should -BeExactly 'closed'
        $r.merged | Should -BeFalse
    }
}

Describe 'New-PublishPayload' {
    It 'sends text, hash and analysis for changes and ids for deletions' {
        $repo = "$TestDrive/pubrepo"
        New-Item -ItemType Directory -Force "$repo/scripts/$script:Id" | Out-Null
        [IO.File]::WriteAllText("$repo/scripts/$script:Id/script.anyscript.json", $script:Text, [Text.UTF8Encoding]::new($false))
        $gone = '22222222-2222-4222-8222-222222222222'
        & (Join-Path $tools 'New-PublishPayload.ps1') -RepoRoot $repo -CommitSha ('a' * 40) -OutFile "$TestDrive/pub.json" `
            -NameStatus @("A`tscripts/$script:Id/script.anyscript.json", "D`tscripts/$gone/script.anyscript.json", "M`tREADME.md")
        $p = Get-Content "$TestDrive/pub.json" -Raw | ConvertFrom-Json
        $p.changes.Count | Should -Be 2
        $p.changes[0].content | Should -BeExactly $script:Text
        ($p.changes[0].tags -join ',') | Should -BeExactly 'deletesFiles,runsCode'
        $p.changes[1].deleted | Should -BeTrue
    }
}
