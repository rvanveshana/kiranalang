param([string]$Executable = 'zig-out/bin/kirana')

$ErrorActionPreference = 'Stop'
$workspace = Split-Path -Parent $PSScriptRoot
if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT -and !$Executable.EndsWith('.exe')) { $Executable += '.exe' }
$binary = (Resolve-Path -LiteralPath (Join-Path $workspace $Executable)).Path
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$fixtureRoot = Join-Path $tempRoot ('kirana-cli-' + [Guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $fixtureRoot)
$passed = 0

function Write-Fixture([string]$Name, [string]$Source) {
    $target = Join-Path $fixtureRoot $Name
    [IO.File]::WriteAllText($target, $Source, [Text.UTF8Encoding]::new($false))
    return $target
}

function Invoke-Kirana([string[]]$Arguments) {
    $process = [Diagnostics.Process]::new()
    $process.StartInfo.FileName = $binary
    $process.StartInfo.WorkingDirectory = $workspace
    $process.StartInfo.UseShellExecute = $false
    $process.StartInfo.CreateNoWindow = $true
    $process.StartInfo.RedirectStandardOutput = $true
    $process.StartInfo.RedirectStandardError = $true
    $quotedArgs = ($Arguments | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }) -join ' '
    $process.StartInfo.Arguments = $quotedArgs
    try {
        [void]$process.Start()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (!$process.WaitForExit(10000)) {
            $process.Kill()
            $process.WaitForExit()
            throw 'CLI regression timed out'
        }
        return @{ Code = $process.ExitCode; Output = $stdout.GetAwaiter().GetResult() + $stderr.GetAwaiter().GetResult() }
    } finally { $process.Dispose() }
}

function Assert-Result($Result, [int]$Code, [string]$Contains, [string]$Name) {
    if ($Result.Code -ne $Code -or !$Result.Output.Contains($Contains)) {
        throw "$Name failed (exit $($Result.Code)): $($Result.Output)"
    }
    $script:passed++
}

try {
    $english = Write-Fixture 'english.krn' "def square(x: int):`n    return x * x`nprint(square(6))`n"
    foreach ($mode in @('check', 'run', 'trace', 'bytecode')) {
        $result = Invoke-Kirana @($mode, '--lang', 'en', $english)
        Assert-Result $result 0 $(if ($mode -eq 'check') { 'valid KiranaLang module' } elseif ($mode -eq 'bytecode') { 'call_value' } else { '36' }) "English override / $mode"
    }
    $unknown = Write-Fixture 'unknown.krn' "# kirana: language=en`nprint(missing)`n"
    $missing = Write-Fixture 'missing.krn' "inda absent tago x`nmudrisu(36)`n"
    foreach ($mode in @('check', 'run', 'trace', 'bytecode')) {
        Assert-Result (Invoke-Kirana @($mode, $unknown)) 1 'InvalidName' "Unresolved name / $mode"
        Assert-Result (Invoke-Kirana @($mode, $missing)) 1 'FileNotFound' "Missing dependency / $mode"
    }
    $overflow = Write-Fixture 'overflow.krn' "# kirana: language=en`nprint(140737488355328 - 1)`n"
    foreach ($mode in @('run', 'trace')) {
        Assert-Result (Invoke-Kirana @($mode, $overflow)) 1 'OverflowError' "Integer boundary / $mode"
    }
    $literal = Write-Fixture 'literal.krn' "# kirana: language=en`nx = `"`"`"first  `r`n`tsecond`t `r`n`"`"`"`nprint(x)`n"
    $before = Invoke-Kirana @('run', $literal)
    Assert-Result (Invoke-Kirana @('fmt', $literal)) 0 '' 'Literal formatting'
    $after = Invoke-Kirana @('run', $literal)
    if ($before.Code -ne 0 -or $after.Code -ne 0 -or $before.Output -cne $after.Output) { throw 'Formatting changed literal output' }
    $passed++
    Assert-Result (Invoke-Kirana @('fmt-check', $literal)) 0 '' 'Formatter idempotence'

    [void](Write-Fixture 'math.krn' "# kirana: language=en`ndef fail():`n    return 1 / 0`n")
    $importer = Write-Fixture 'importer.krn' "inda math tago fail`nfail()`n"
    foreach ($mode in @('run', 'trace')) {
        Assert-Result (Invoke-Kirana @($mode, $importer)) 1 'math.krn:3:' "Imported fault source / $mode"
    }

    $libraryErrors = @(
        @{ Name = 'abs-boundary'; Import = 'kirana.math'; Call = 'abs(0 - 140737488355327 - 1)'; Error = 'OverflowError' },
        @{ Name = 'gcd-boundary'; Import = 'kirana.math'; Call = 'gcd(0 - 140737488355327 - 1, 1)'; Error = 'OverflowError' },
        @{ Name = 'gcd-type'; Import = 'kirana.math'; Call = 'gcd(1.5, 2)'; Error = 'TypeMismatch' },
        @{ Name = 'clamp-bounds'; Import = 'kirana.math'; Call = 'clamp(5, 10, 0)'; Error = 'lower bound exceeds upper bound' },
        @{ Name = 'sum-overflow'; Import = 'kirana.collections'; Call = 'sum([140737488355327, 1])'; Error = 'OverflowError' },
        @{ Name = 'sum-type'; Import = 'kirana.collections'; Call = 'sum([1, [2]])'; Error = 'TypeError' }
    )
    foreach ($case in $libraryErrors) {
        $functionName = $case.Call.Split('(')[0]
        $fixture = Write-Fixture ($case.Name + '.krn') "# kirana: language=en`nfrom $($case.Import) import $functionName`n$($case.Call)`n"
        Assert-Result (Invoke-Kirana @('run', $fixture)) 1 $case.Error $case.Name
    }

    # Run all KiranaLang-native test suites (`tests/language/*.krn`)
    $langTests = @(Get-ChildItem -LiteralPath (Join-Path $workspace 'tests/language') -Filter '*.krn' | Sort-Object FullName)
    foreach ($suite in $langTests) {
        Assert-Result (Invoke-Kirana @('test', $suite.FullName)) 0 '0 failed' ("Language suite / " + $suite.Name)
    }

    # Verify serverless CGI output
    Assert-Result (Invoke-Kirana @('cgi', (Join-Path $workspace 'examples/12_web_serverless_http.krn'))) 0 'Status: 200 OK' 'Serverless CGI mode'

    Write-Output "CLI & language test regressions: $passed passed"
} finally {
    $resolvedFixture = [IO.Path]::GetFullPath($fixtureRoot)
    if (!$resolvedFixture.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -or !(Split-Path -Leaf $resolvedFixture).StartsWith('kirana-cli-')) {
        throw 'Invalid fixture cleanup path'
    }
    Remove-Item -LiteralPath $resolvedFixture -Recurse -Force
}
