BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../tools/AnyScript.Analysis.psm1') -Force
    function Get-Problems([string]$Json) { (@(Test-AnyScriptShape (Read-AnyScriptJson $Json))) -join "`n" }
}

Describe 'Test-AnyScriptShape' {
    It 'accepts a minimal script' {
        Get-Problems '{"name":"x","steps":[{"on":"pc","do":"wake"}]}' | Should -BeExactly ''
    }
    It 'accepts extra top-level fields such as translations' {
        Get-Problems '{"name":"x","translations":{"he":{"name":"y"}},"steps":[{"on":"pc","do":"wake"}]}' | Should -BeExactly ''
    }
    It 'accepts a step field called keys' {
        Get-Problems '{"name":"k","steps":[{"on":"tv","do":"keySequence","keys":["Home"]}]}' | Should -BeExactly ''
    }
    It 'names every problem in order' {
        Get-Problems '{"name":"","steps":[{"on":"fridge","do":"x"},{"on":"pc","do":"powershell","code":"{{nope}}","timeoutSec":0}]}' |
            Should -BeExactly ((
                'name must be 1 to 60 characters.',
                "Step 1: 'on' must be pc, tv or console.",
                "Step 1: unknown action 'x'.",
                'Step 2: timeoutSec must be a whole number from 1 to 3600.',
                'Step 2 uses {{nope}} but there is no param with that key.') -join "`n")
    }
    It 'needs code, cmd and app on those steps' {
        Get-Problems '{"name":"x","steps":[{"on":"pc","do":"powershell"},{"on":"tv","do":"adb","cmd":" "},{"on":"tv","do":"openApp"}]}' |
            Should -BeExactly ("Step 1: 'code' is missing.", "Step 2: 'cmd' is missing.", "Step 3: 'app' is missing." -join "`n")
    }
    It 'rejects bad and duplicate param keys' {
        Get-Problems '{"name":"x","params":[{"key":"1a"},{"key":"a"},{"key":"a"}],"steps":[{"on":"pc","do":"wake"}]}' |
            Should -BeExactly ('Param 1 needs a key made of letters, digits and _ (not starting with a digit).', "Param key 'a' is used twice." -join "`n")
    }
    It 'rejects a newer format and more than 50 steps' {
        $steps = (1..51 | ForEach-Object { '{"on":"pc","do":"wake"}' }) -join ','
        Get-Problems "{`"formatVersion`":2,`"name`":`"x`",`"steps`":[$steps]}" |
            Should -BeExactly ('formatVersion must be 1.', 'steps must be a list of 1 to 50 steps.' -join "`n")
    }
    It 'rejects wrong types' {
        Get-Problems '{"name":"x","params":[{"key":"a","type":"color","options":[1]}],"steps":[{"on":"pc","do":"wake","optional":"yes"}]}' |
            Should -BeExactly ("Param 'a' has an unknown type.", "Param 'a' options must be a list of text.", 'Step 1: optional must be true or false.' -join "`n")
    }
    It 'rejects a file that is not an object' {
        Get-Problems '[1]' | Should -BeExactly 'The file is not a JSON object.'
    }
}

Describe 'helpers' {
    It 'hashes exact bytes' {
        Get-AnyScriptSha256 ([byte[]]@()) | Should -BeExactly 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
    }
    It 'gives official scripts stable ids' {
        New-AnyScriptOfficialId 'lock-pc' | Should -BeExactly 'cc755302-caee-577c-8a02-2b892a91794a'
        New-AnyScriptOfficialId 'free-up-space' | Should -BeExactly '49c3a493-df23-5e31-9f01-53cea629a242'
    }
}
