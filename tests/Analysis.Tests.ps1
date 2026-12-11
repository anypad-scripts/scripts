# Runs protocol/test-vectors/script-tags.json against the CI's analysis. The app runs the same
# file in app/test/scripts/script_vectors_test.dart, so the two analyses cannot drift.
BeforeDiscovery {
    Import-Module (Join-Path $PSScriptRoot '../tools/AnyScript.Analysis.psm1') -Force
    # Exported repository: tests/vectors/ (copied by store/Export-ScriptsRepo.ps1). AnyPad repository: protocol/.
    $local = Join-Path $PSScriptRoot 'vectors/script-tags.json'
    $path = if (Test-Path $local) { $local } else { Join-Path $PSScriptRoot '../../../protocol/test-vectors/script-tags.json' }
    $vectors = Read-AnyScriptJson (Get-Content $path -Raw -Encoding utf8)
    $substitution = @(foreach ($c in $vectors['substitution']) { @{ Name = $c['name']; Case = $c } })
    $cases = @(foreach ($c in $vectors['cases']) { @{ Name = $c['name']; Case = $c } })
    $officialDir = Join-Path $PSScriptRoot "../../../$($vectors['official']['dir'])"
    $official = @(if (Test-Path $officialDir) {
            foreach ($e in $vectors['official']['tags'].GetEnumerator()) {
                $extra = $vectors['official']['astOnly']
                @{ Name = $e.Key; File = Join-Path $officialDir $e.Key; Tags = @($e.Value); AstOnly = @(if ($extra.Contains($e.Key)) { $extra[$e.Key] }) }
            }
        })
}

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../tools/AnyScript.Analysis.psm1') -Force
    function Join-Sorted([object[]]$Items) {
        $a = [string[]]@($Items | Where-Object { $null -ne $_ })
        [Array]::Sort($a, [StringComparer]::Ordinal)
        return $a -join ','
    }
    # Key order does not matter: compare with keys sorted.
    function ConvertTo-SortedJson($Value) {
        if ($Value -is [System.Collections.IDictionary]) {
            $o = [ordered]@{}
            foreach ($k in @($Value.GetEnumerator() | ForEach-Object Key | Sort-Object)) { $o[$k] = $Value[$k] }
            return ($o | ConvertTo-Json -Compress -Depth 10)
        }
        return ($Value | ConvertTo-Json -Compress -Depth 10)
    }
}

Describe 'parameter substitution (ScriptStep.resolved in the app)' {
    It '<Name>' -ForEach $substitution {
        $r = Resolve-AnyScriptStep -Step $Case['step'] -Values $Case['values']
        ConvertTo-SortedJson $r | Should -BeExactly (ConvertTo-SortedJson $Case['expected'])
    }
}

Describe 'requirements and danger tags' {
    It '<Name>: pattern rules equal the app' -ForEach $cases {
        $a = Get-AnyScriptAnalysis -Script $Case['script'] -Values $Case['values'] -PatternOnly
        (Join-Sorted $a.requirements) | Should -BeExactly (Join-Sorted $Case['requirements'])
        (Join-Sorted $a.tags) | Should -BeExactly (Join-Sorted $Case['tags'])
    }
    It '<Name>: the AST pass only adds astOnly' -ForEach $cases {
        $a = Get-AnyScriptAnalysis -Script $Case['script'] -Values $Case['values']
        $extra = if ($Case.Contains('astOnly')) { @($Case['astOnly']) } else { @() }
        (Join-Sorted $a.tags) | Should -BeExactly (Join-Sorted (@($Case['tags']) + $extra))
        $a.parseErrors.Count | Should -Be 0
    }
}

Describe 'official scripts' -Skip:($official.Count -eq 0) {
    It '<Name>' -ForEach $official {
        $s = Read-AnyScriptJson (Get-Content $File -Raw -Encoding utf8)
        (Join-Sorted (Get-AnyScriptAnalysis -Script $s -PatternOnly).tags) | Should -BeExactly (Join-Sorted $Tags)
        $full = Get-AnyScriptAnalysis -Script $s
        (Join-Sorted $full.tags) | Should -BeExactly (Join-Sorted (@($Tags) + @($AstOnly)))
        $full.parseErrors.Count | Should -Be 0
    }
}
