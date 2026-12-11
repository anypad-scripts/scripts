# AnyScript analysis for the script CI. Mirrors app/lib/scripts/script_model.dart (param
# substitution) and app/lib/scripts/script_analysis.dart (requirements, pattern tags) exactly,
# then adds a PowerShell AST pass that can only add tags. protocol/test-vectors/script-tags.json
# pins both sides; see store/scripts-repo/tests/Analysis.Tests.ps1.
Set-StrictMode -Version 3.0

$script:Roles = @('pc', 'tv', 'console')
$script:Actions = @('wake', 'openApp', 'volume', 'input', 'power', 'key', 'keySequence', 'typeText', 'wait',
    'mediaControl', 'powershell', 'adb', 'controllerSequence')
$script:Severe = @('deletesFiles', 'downloadsAndRuns', 'admin', 'systemSettings', 'obfuscated')

# ---------- JSON ----------

# Ordered hashtables and object[] on both Windows PowerShell 5.1 and PowerShell 7.
function ConvertTo-AnyScriptPlain($Value) {
    if ($null -eq $Value) { return $null }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $h = [ordered]@{}
        foreach ($p in $Value.PSObject.Properties) { $h[$p.Name] = ConvertTo-AnyScriptPlain $p.Value }
        return $h
    }
    if ($Value -is [System.Collections.IDictionary]) {
        # GetEnumerator, never .Keys: a step field named "keys" would shadow the property.
        $h = [ordered]@{}
        foreach ($e in $Value.GetEnumerator()) { $h[$e.Key] = ConvertTo-AnyScriptPlain $e.Value }
        return $h
    }
    if ($Value -is [System.Collections.IList]) {
        return , @(foreach ($v in $Value) { ConvertTo-AnyScriptPlain $v })
    }
    return $Value
}

function Read-AnyScriptJson([Parameter(Mandatory)][string]$Json) {
    # A UTF-8 byte order mark would break ConvertFrom-Json on Windows PowerShell.
    return ConvertTo-AnyScriptPlain ($Json.TrimStart([char]0xFEFF) | ConvertFrom-Json)
}

# ---------- Dart-compatible regexes ----------

# Dart's RegExp (no unicode flag) has ASCII \w and \b and Unicode \s. .NET's ECMAScript option
# gives ASCII \w and \b; \s is widened back to JavaScript's whitespace set by hand.
$script:JsSpace = '[\s' + (-join (@(0x00a0, 0x1680) + (0x2000..0x200a) + @(0x2028, 0x2029, 0x202f, 0x205f, 0x3000, 0xfeff) |
            ForEach-Object { [char]$_ })) + ']'
function New-DartRegex([string]$Pattern) {
    $p = $Pattern.Replace('\s', $script:JsSpace)
    return [regex]::new($p, [System.Text.RegularExpressions.RegexOptions]'IgnoreCase, ECMAScript')
}

# Copied verbatim from script_analysis.dart (raw strings). Keep in sync through the vectors.
$script:ReDeletes = New-DartRegex '\b(Remove-Item|rm|del|erase|rmdir|rd|Clear-RecycleBin|Format-Volume|Clear-Disk|Remove-Partition)\b'
$script:ReDownloads = New-DartRegex '\b(Invoke-WebRequest|iwr|Invoke-RestMethod|irm|curl|wget|Start-BitsTransfer|DownloadString|DownloadFile)\b'
$script:ReExecutes = New-DartRegex ('(\b(Invoke-Expression|iex|Start-Process|Invoke-Item|msiexec)\b|\|\s*iex\b|' +
    '(?<!&)&(?!&)\s*[$"''.\w\\/]|(^|[;\r\n{(|])\s*\.{1,2}[\\/]|\bcmd(\.exe)?\s+/[ck]\b)')
$script:ReAdmin = New-DartRegex '(-Verb\s+RunAs\b|\bRunAs\b)'
$script:ReSystem = New-DartRegex '(HKLM:|HKEY_LOCAL_MACHINE|\breg(\.exe)?\s+(add|delete)\b|\bbcdedit\b|\bnetsh\b|\bSet-ExecutionPolicy\b|\bSet-Service\b|\bStop-Service\b|\bsc(\.exe)?\s+config\b|\b(Set|Add)-MpPreference\b|CurrentVersion\\Run|\bRegister-ScheduledTask\b|\bschtasks\b|\bNew-Service\b|Programs\\Startup|shell:startup|\bEnable-WindowsOptionalFeature\b|\bDisable-WindowsOptionalFeature\b)'
$script:ReObfuscated = New-DartRegex '(\s-(e|ec|en|enc|enco|encod|encode|encoded\w*)\b|\bFromBase64String\b|\b(Invoke-Expression|iex)\b|\[char\]\s*\d+\s*\+\s*\[char\])'
$script:ReAdbDeletes = New-DartRegex '\b(rm|pm\s+uninstall|pm\s+clear)\b'
$script:ReAdbSettings = New-DartRegex '\bsettings\s+put\b'
$script:RePlaceholder = [regex]::new('\{\{(\w+)\}\}', [System.Text.RegularExpressions.RegexOptions]::ECMAScript)
# ' and the typographic single quotes PowerShell also accepts (U+2018, U+2019, U+201A, U+201B).
$script:ReQuote = [regex]::new("['" + (-join (@(0x2018, 0x2019, 0x201a, 0x201b) | ForEach-Object { [char]$_ })) + "]")

# ---------- parameter substitution (ScriptStep.resolved) ----------

function Get-PsPrefixEnd([string]$Code) {
    $i = 0; $end = 0; $n = $Code.Length
    while ($i -lt $n) {
        $c = $Code[$i]
        if ([string]::IsNullOrWhiteSpace([string]$c)) { $i++ }
        elseif ($Code.Substring($i).StartsWith('<#')) {
            $e = $Code.IndexOf('#>', $i + 2); if ($e -lt 0) { break }; $i = $e + 2
        }
        elseif ($c -eq '#') {
            $e = $Code.IndexOf("`n", $i)
            $line = $Code.Substring($i, $(if ($e -lt 0) { $n } else { $e }) - $i)
            $i = if ($e -lt 0) { $n } else { $e }
            if ($line -match '^(?i)#requires\b') { $end = $i }
        }
        elseif ([regex]::new('\Gusing\s', 'IgnoreCase').IsMatch($Code, $i)) {
            $e = $Code.IndexOf("`n", $i); $i = if ($e -lt 0) { $n } else { $e }; $end = $i
        }
        elseif ($c -eq '[') {
            $e = Get-BalancedEnd $Code $i '[' ']'; if ($e -lt 0) { break }; $i = $e
        }
        elseif ([regex]::new('\Gparam\s*\(', 'IgnoreCase').IsMatch($Code, $i)) {
            $e = Get-BalancedEnd $Code $Code.IndexOf('(', $i) '(' ')'; if ($e -lt 0) { break }; $i = $e; $end = $i
        }
        else { break }
    }
    return $end
}

function Get-BalancedEnd([string]$S, [int]$Start, [char]$Open, [char]$Close) {
    $depth = 0; $quote = $null
    for ($i = $Start; $i -lt $S.Length; $i++) {
        $c = $S[$i]
        if ($null -ne $quote) { if ($c -eq $quote) { $quote = $null } }
        elseif ($c -eq "'" -or $c -eq '"') { $quote = $c }
        elseif ($c -eq $Open) { $depth++ }
        elseif ($c -eq $Close) { $depth--; if ($depth -eq 0) { return $i + 1 } }
    }
    return -1
}

function ConvertTo-PsWithParams([string]$Code, [System.Collections.IDictionary]$Values) {
    $assigned = [ordered]@{}
    $sub = {
        param([string]$Text)
        $script:RePlaceholder.Replace($Text, [System.Text.RegularExpressions.MatchEvaluator] {
                param($m)
                $k = $m.Groups[1].Value
                if (-not $Values.Contains($k)) { return $m.Value }
                $name = "__p_$k"
                if (-not $assigned.Contains($name)) {
                    $lit = $script:ReQuote.Replace([string]$Values[$k], [System.Text.RegularExpressions.MatchEvaluator] { param($q) $q.Value + $q.Value })
                    $assigned[$name] = "'$lit'"
                }
                return '${' + $name + '}'
            })
    }
    $cut = Get-PsPrefixEnd $Code
    $head = & $sub $Code.Substring(0, $cut)
    $rest = & $sub $Code.Substring($cut)
    if ($assigned.Count -eq 0) { return $Code }
    $lines = (@(foreach ($e in $assigned.GetEnumerator()) { '$' + $e.Key + ' = ' + $e.Value })) -join "`n"
    if ($head.Length -eq 0) { return "$lines`n$rest" }
    return "$head`n$lines`n$rest"
}

function Resolve-AnyScriptStep {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Step, [System.Collections.IDictionary]$Values = @{})
    $out = [ordered]@{}
    foreach ($e in $Step.GetEnumerator()) {
        $k = $e.Key; $v = $e.Value
        if ($k -in @('on', 'do', 'optional', 'timeoutSec', 'hint') -or $v -isnot [string]) { $out[$k] = $v; continue }
        if ($Step['do'] -eq 'powershell' -and $k -eq 'code') { $out[$k] = ConvertTo-PsWithParams $v $Values; continue }
        $out[$k] = $script:RePlaceholder.Replace($v, [System.Text.RegularExpressions.MatchEvaluator] {
                param($m) if ($Values.Contains($m.Groups[1].Value)) { [string]$Values[$m.Groups[1].Value] } else { $m.Value } })
    }
    return $out
}

function Get-AnyScriptDefaultValues([System.Collections.IDictionary]$Script) {
    $vals = [ordered]@{}
    if ($Script.Contains('params') -and $Script['params']) {
        foreach ($p in $Script['params']) { if ($p.Contains('default') -and $null -ne $p['default']) { $vals[$p['key']] = [string]$p['default'] } }
    }
    return $vals
}

# ---------- requirements and pattern tags (script_analysis.dart) ----------

function Get-AnyScriptRequirements([Parameter(Mandatory)][System.Collections.IDictionary]$Script) {
    $out = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($s in $Script['steps']) {
        [void]$out.Add($s['on'])
        if ($s['do'] -eq 'wake') { [void]$out.Add("$($s['on']).wake") }
        if ($s['do'] -eq 'adb') { [void]$out.Add("$($s['on']).adb") }
    }
    return , @($out)
}

# Per step: which categories the Dart pattern rules see.
function Get-PatternFindings([string]$Code) {
    return @{
        deletes    = $script:ReDeletes.IsMatch($Code)
        downloads  = $script:ReDownloads.IsMatch($Code)
        executes   = $script:ReExecutes.IsMatch($Code)
        admin      = $script:ReAdmin.IsMatch($Code)
        system     = $script:ReSystem.IsMatch($Code)
        obfuscated = $script:ReObfuscated.IsMatch($Code)
    }
}

# ---------- AST pass (CI only; can only add) ----------

$script:AliasMap = @{
    ri = 'remove-item'; rm = 'remove-item'; rmdir = 'remove-item'; rd = 'remove-item'; del = 'remove-item'; erase = 'remove-item'
    iwr = 'invoke-webrequest'; curl = 'invoke-webrequest'; wget = 'invoke-webrequest'; irm = 'invoke-restmethod'
    iex = 'invoke-expression'; saps = 'start-process'; start = 'start-process'; ii = 'invoke-item'; spsv = 'stop-service'
}
$script:AstDeletes = @('remove-item', 'clear-recyclebin', 'format-volume', 'clear-disk', 'remove-partition')
$script:AstDownloads = @('invoke-webrequest', 'invoke-restmethod', 'start-bitstransfer')
$script:AstExecutes = @('invoke-expression', 'start-process', 'invoke-item', 'msiexec', 'cmd')
$script:AstSystem = @('set-executionpolicy', 'set-service', 'stop-service', 'set-mppreference', 'add-mppreference',
    'register-scheduledtask', 'schtasks', 'new-service', 'enable-windowsoptionalfeature', 'disable-windowsoptionalfeature',
    'bcdedit', 'netsh')

# Parser.ParseInput: https://learn.microsoft.com/dotnet/api/system.management.automation.language.parser.parseinput
function Get-AstFindings([string]$Code) {
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Code, [ref]$tokens, [ref]$errors)
    $f = @{ deletes = $false; downloads = $false; executes = $false; system = $false; obfuscated = $false; parseErrors = @() }
    $f.parseErrors = @(foreach ($e in $errors) { [ordered]@{ line = $e.Extent.StartLineNumber; message = $e.Message } })
    $commands = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)
    foreach ($cmd in $commands) {
        $name = $cmd.GetCommandName()
        if ($null -eq $name) {
            $first = $cmd.CommandElements[0]
            $f.executes = $true
            # & $x and & "path" run something; a computed name (& ('a'+'b'), & (gcm x)) hides it.
            if ($first -isnot [System.Management.Automation.Language.VariableExpressionAst] -and
                $first -isnot [System.Management.Automation.Language.ExpandableStringExpressionAst]) { $f.obfuscated = $true }
            continue
        }
        $n = $name.ToLowerInvariant()
        if ($n.EndsWith('.exe')) { $n = $n.Substring(0, $n.Length - 4) }
        if ($script:AliasMap.ContainsKey($n)) { $n = $script:AliasMap[$n] }
        if ($n -in $script:AstDeletes) { $f.deletes = $true }
        if ($n -in $script:AstDownloads) { $f.downloads = $true }
        if ($n -in $script:AstExecutes) { $f.executes = $true }
        if ($n -in $script:AstSystem) { $f.system = $true }
        if ($n -eq 'invoke-expression') { $f.obfuscated = $true }
        if ($cmd.InvocationOperator -ne [System.Management.Automation.Language.TokenKind]::Unknown) { $f.executes = $true }
    }
    $members = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true)
    foreach ($m in $members) {
        if ($m.Member -isnot [System.Management.Automation.Language.StringConstantExpressionAst]) { $f.obfuscated = $true; continue }
        $member = $m.Member.Value.ToLowerInvariant()
        $target = $m.Expression.Extent.Text.ToLowerInvariant()
        if ($member -in @('downloadstring', 'downloadfile', 'downloaddata')) { $f.downloads = $true }
        if ($member -eq 'frombase64string') { $f.obfuscated = $true }
        if ($member -eq 'create' -and $target -match 'scriptblock') { $f.obfuscated = $true; $f.executes = $true }
        if ($member -in @('invoke', 'invokereturnasis')) { $f.executes = $true }
    }
    return $f
}

# ---------- tags ----------

function Get-StepTags([System.Collections.IDictionary]$Step, [switch]$WithAst, [System.Collections.Generic.List[object]]$ParseErrors, [int]$Index) {
    $t = [System.Collections.Generic.HashSet[string]]::new()
    switch ($Step['do']) {
        { $_ -in @('typeText', 'key', 'keySequence') } { [void]$t.Add('keyboardControl') }
        'controllerSequence' { [void]$t.Add('inGameAutomation') }
        'adb' {
            [void]$t.Add('runsCode'); [void]$t.Add('advancedMode')
            $cmd = if ($Step.Contains('cmd') -and $null -ne $Step['cmd']) { [string]$Step['cmd'] } else { '' }
            if ($script:ReAdbDeletes.IsMatch($cmd)) { [void]$t.Add('deletesFiles') }
            if ($script:ReAdbSettings.IsMatch($cmd)) { [void]$t.Add('systemSettings') }
        }
        'powershell' {
            [void]$t.Add('runsCode')
            $code = if ($Step.Contains('code') -and $null -ne $Step['code']) { [string]$Step['code'] } else { '' }
            $p = Get-PatternFindings $code
            if ($WithAst) {
                $a = Get-AstFindings $code
                foreach ($k in @('deletes', 'downloads', 'executes', 'system', 'obfuscated')) { $p[$k] = $p[$k] -or $a[$k] }
                foreach ($e in $a.parseErrors) { $ParseErrors.Add([ordered]@{ step = $Index; line = $e.line; message = $e.message }) }
            }
            if ($p.deletes) { [void]$t.Add('deletesFiles') }
            if ($p.downloads -and $p.executes) { [void]$t.Add('downloadsAndRuns') }
            if ($p.admin) { [void]$t.Add('admin') }
            if ($p.system) { [void]$t.Add('systemSettings') }
            if ($p.obfuscated) { [void]$t.Add('obfuscated') }
        }
    }
    return $t
}

<#
.SYNOPSIS
Requirements and danger tags of a parsed script (ordered hashtable from Read-AnyScriptJson).
-Values replaces the params' defaults, like dangerTagsOf(values:) in the app.
-PatternOnly skips the AST pass: the result must then equal the app's analysis exactly.
#>
function Get-AnyScriptAnalysis {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Script,
        [System.Collections.IDictionary]$Values,
        [switch]$PatternOnly
    )
    if ($null -eq $Values) { $Values = Get-AnyScriptDefaultValues $Script }
    $tags = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::Ordinal)
    $parseErrors = [System.Collections.Generic.List[object]]::new()
    $i = 0
    foreach ($s in $Script['steps']) {
        $r = Resolve-AnyScriptStep -Step $s -Values $Values
        foreach ($t in (Get-StepTags -Step $r -WithAst:(-not $PatternOnly) -ParseErrors $parseErrors -Index $i)) { [void]$tags.Add($t) }
        $i++
    }
    $tagList = @($tags)
    return [pscustomobject]@{
        requirements = Get-AnyScriptRequirements $Script
        tags         = $tagList
        severe       = @($tagList | Where-Object { $_ -in $script:Severe }).Count -gt 0
        parseErrors  = @($parseErrors)
    }
}

# ---------- shape validation (CI only) ----------

$script:ParamTypes = @('choice', 'number', 'text', 'app')
$script:ParamKey = [regex]::new('^[A-Za-z_][A-Za-z0-9_]*$')

function Test-IsInteger($Value) { return ($Value -is [int] -or $Value -is [long]) }

<#
.SYNOPSIS
Plain-English problems with a parsed script, empty when it is valid. Mirrors what
AnyScript.fromJson rejects in the app, plus the store's size limits.
#>
function Test-AnyScriptShape {
    param([Parameter(Mandatory)][AllowNull()]$Script)
    $e = [System.Collections.Generic.List[string]]::new()
    if ($Script -isnot [System.Collections.IDictionary]) { return 'The file is not a JSON object.' }
    if ($Script.Contains('formatVersion') -and -not ((Test-IsInteger $Script['formatVersion']) -and $Script['formatVersion'] -eq 1)) {
        $e.Add('formatVersion must be 1.')
    }
    $name = $Script['name']
    if ($name -isnot [string] -or $name.Trim().Length -eq 0 -or $name.Length -gt 60) { $e.Add('name must be 1 to 60 characters.') }
    if ($Script.Contains('description') -and ($Script['description'] -isnot [string] -or $Script['description'].Length -gt 1000)) {
        $e.Add('description must be text of at most 1000 characters.')
    }
    $keys = [System.Collections.Generic.HashSet[string]]::new()
    if ($Script.Contains('params')) {
        $params = $Script['params']
        if ($params -isnot [System.Array] -or $params.Count -gt 10) { $e.Add('params must be a list of at most 10.') }
        else {
            for ($i = 0; $i -lt $params.Count; $i++) {
                $p = $params[$i]
                if ($p -isnot [System.Collections.IDictionary] -or $p['key'] -isnot [string] -or -not $script:ParamKey.IsMatch($p['key'])) {
                    $e.Add("Param $($i + 1) needs a key made of letters, digits and _ (not starting with a digit)."); continue
                }
                if (-not $keys.Add($p['key'])) { $e.Add("Param key '$($p['key'])' is used twice.") }
                if ($p.Contains('type') -and $p['type'] -notin $script:ParamTypes) { $e.Add("Param '$($p['key'])' has an unknown type.") }
                if ($p.Contains('options') -and ($p['options'] -isnot [System.Array] -or @($p['options'] | Where-Object { $_ -isnot [string] }).Count)) {
                    $e.Add("Param '$($p['key'])' options must be a list of text.")
                }
            }
        }
    }
    $steps = $Script['steps']
    if ($steps -isnot [System.Array] -or $steps.Count -lt 1 -or $steps.Count -gt 50) { $e.Add('steps must be a list of 1 to 50 steps.'); return $e.ToArray() }
    for ($i = 0; $i -lt $steps.Count; $i++) {
        $s = $steps[$i]; $n = $i + 1
        if ($s -isnot [System.Collections.IDictionary]) { $e.Add("Step $n is not an object."); continue }
        if ($s['on'] -notin $script:Roles) { $e.Add("Step ${n}: 'on' must be pc, tv or console.") }
        if ($s['do'] -cnotin $script:Actions) { $e.Add("Step ${n}: unknown action '$($s['do'])'.") }
        if ($s.Contains('optional') -and $s['optional'] -isnot [bool]) { $e.Add("Step ${n}: optional must be true or false.") }
        if ($s.Contains('timeoutSec') -and -not ((Test-IsInteger $s['timeoutSec']) -and $s['timeoutSec'] -ge 1 -and $s['timeoutSec'] -le 3600)) {
            $e.Add("Step ${n}: timeoutSec must be a whole number from 1 to 3600.")
        }
        if ($s.Contains('hint') -and ($s['hint'] -isnot [string] -or $s['hint'].Length -gt 200)) { $e.Add("Step ${n}: hint must be text of at most 200 characters.") }
        $need = @{ powershell = 'code'; adb = 'cmd'; openApp = 'app' }[[string]$s['do']]
        if ($need -and ($s[$need] -isnot [string] -or $s[$need].Trim().Length -eq 0)) { $e.Add("Step ${n}: '$need' is missing.") }
        if ($s['do'] -eq 'powershell' -and $s['code'] -is [string] -and $s['code'].Length -gt 65536) { $e.Add("Step ${n}: code is longer than 64 KB.") }
        foreach ($entry in $s.GetEnumerator()) {
            if ($entry.Value -isnot [string]) { continue }
            foreach ($m in $script:RePlaceholder.Matches($entry.Value)) {
                if (-not $keys.Contains($m.Groups[1].Value)) { $e.Add("Step ${n} uses {{$($m.Groups[1].Value)}} but there is no param with that key.") }
            }
        }
    }
    return $e.ToArray()
}

# Lowercase hex SHA-256 of a file's exact bytes (what script-submit hashed before committing).
function Get-AnyScriptSha256([Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return (-join ($sha.ComputeHash($Bytes) | ForEach-Object { $_.ToString('x2') })) } finally { $sha.Dispose() }
}

# Stable item id for an official script: a name-based (version 5 style) UUID of
# "anypad-official:<slug>", so the same file always maps to the same store item.
function New-AnyScriptOfficialId([Parameter(Mandatory)][string]$Slug) {
    $sha = [System.Security.Cryptography.SHA1]::Create()
    try { $b = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes("anypad-official:$Slug")) } finally { $sha.Dispose() }
    $b[6] = ($b[6] -band 0x0f) -bor 0x50
    $b[8] = ($b[8] -band 0x3f) -bor 0x80
    $h = -join ($b[0..15] | ForEach-Object { $_.ToString('x2') })
    return '{0}-{1}-{2}-{3}-{4}' -f $h.Substring(0, 8), $h.Substring(8, 4), $h.Substring(12, 4), $h.Substring(16, 4), $h.Substring(20, 12)
}

Export-ModuleMember -Function New-AnyScriptOfficialId, Read-AnyScriptJson, ConvertTo-AnyScriptPlain, Resolve-AnyScriptStep, Get-AnyScriptRequirements,
    Get-AnyScriptAnalysis, Get-AnyScriptDefaultValues, Test-AnyScriptShape, Get-AnyScriptSha256
