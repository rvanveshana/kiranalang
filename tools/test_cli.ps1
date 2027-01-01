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

function Invoke-Kirana([string[]]$Arguments, [int]$TimeoutMs = 30000) {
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
        if (!$process.WaitForExit($TimeoutMs)) {
            $process.Kill()
            $process.WaitForExit()
            throw "CLI regression timed out after ${TimeoutMs}ms: $quotedArgs"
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
        $result = Invoke-Kirana @($mode, $english)
        Assert-Result $result 0 $(if ($mode -eq 'check') { 'valid KiranaLang module' } elseif ($mode -eq 'bytecode') { 'call_value' } else { '36' }) "Default English / $mode"
    }
    $kanglish = Write-Fixture 'kanglish.krn' "kriya square(x: int):`n    kodu x * x`nmudrisu(square(6))`n"
    Assert-Result (Invoke-Kirana @('run', '--lang', 'kn', $kanglish)) 0 '36' 'Kanglish --lang kn override'
    $unknown = Write-Fixture 'unknown.krn' "print(missing)`n"
    $missing = Write-Fixture 'missing.krn' "# kirana: language=kn`ninda absent tago x`nmudrisu(36)`n"
    foreach ($mode in @('check', 'run', 'trace', 'bytecode')) {
        Assert-Result (Invoke-Kirana @($mode, $unknown)) 1 'NameError' "Unresolved name / $mode"
        Assert-Result (Invoke-Kirana @($mode, $missing)) 1 'ModuleNotFoundError' "Missing dependency / $mode"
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
    $importer = Write-Fixture 'importer.krn' "# kirana: language=kn`ninda math tago fail`nfail()`n"
    foreach ($mode in @('run', 'trace')) {
        Assert-Result (Invoke-Kirana @($mode, $importer)) 1 'math.krn", line 3' "Imported fault source / $mode"
    }

    $libraryErrors = @(
        @{ Name = 'abs-boundary'; Import = 'kirana.math'; Call = 'abs(0 - 140737488355327 - 1)'; Error = 'OverflowError' },
        @{ Name = 'gcd-boundary'; Import = 'kirana.math'; Call = 'gcd(0 - 140737488355327 - 1, 1)'; Error = 'OverflowError' },
        @{ Name = 'gcd-type'; Import = 'kirana.math'; Call = 'gcd(1.5, 2)'; Error = 'TypeError' },
        @{ Name = 'clamp-bounds'; Import = 'kirana.math'; Call = 'clamp(5, 10, 0)'; Error = 'lower bound exceeds upper bound' },
        @{ Name = 'sum-overflow'; Import = 'kirana.collections'; Call = 'sum([140737488355327, 1])'; Error = 'OverflowError' },
        @{ Name = 'sum-type'; Import = 'kirana.collections'; Call = 'sum([1, [2]])'; Error = 'TypeError' }
    )
    foreach ($case in $libraryErrors) {
        $functionName = $case.Call.Split('(')[0]
        $fixture = Write-Fixture ($case.Name + '.krn') "# kirana: language=en`nfrom $($case.Import) import $functionName`n$($case.Call)`n"
        Assert-Result (Invoke-Kirana @('run', $fixture)) 1 $case.Error $case.Name
    }

    # Verify generic container element type enforcement, multi-arg print, list printing, and no spurious output
    $badList = Write-Fixture 'bad_list_type.krn' "tags: list[str] = [1, 3, `"strange`"]`n"
    Assert-Result (Invoke-Kirana @('check', $badList)) 1 'TypeError' 'Generic list[str] rejects int element'
    $badDict = Write-Fixture 'bad_dict_type.krn' "scores: dict[str, int] = {`"a`": `"oops`"}`n"
    Assert-Result (Invoke-Kirana @('check', $badDict)) 1 'TypeError' 'Generic dict[str, int] rejects str value'
    $multiPrint = Write-Fixture 'multi_print.krn' "xs = [1, 2, 3]`nprint(xs)`nprint(42, type(42))`n"
    $mpRes = Invoke-Kirana @('run', $multiPrint)
    if ($mpRes.Code -ne 0 -or !$mpRes.Output.Contains('[1, 2, 3]') -or !$mpRes.Output.Contains('42 int')) {
        throw "Multi-arg print & list formatting failed (exit $($mpRes.Code)): $($mpRes.Output)"
    }
    $passed++
    $silent = Write-Fixture 'silent_assign.krn' "token: str | int = 404`n"
    $silentRes = Invoke-Kirana @('run', $silent)
    if ($silentRes.Code -ne 0 -or $silentRes.Output.Trim().Length -ne 0) {
        throw "Script without print() must produce empty output, got: [$($silentRes.Output)]"
    }
    $passed++

    # Verify KIRANA-W001 built-in shadowing warning, strict _ privacy, implicit self, and __str__ protocol
    $shadowWarn = Write-Fixture 'shadow_warn.krn' "int = 3`nprint(int)`n"
    Assert-Result (Invoke-Kirana @('check', $shadowWarn)) 0 'KIRANA-W001' 'Built-in shadowing warning'
    $explicitSelf = Write-Fixture 'explicit_self.krn' "class A:`n    def m(self):`n        pass`n"
    Assert-Result (Invoke-Kirana @('check', $explicitSelf)) 1 'implicit' 'Explicit self parameter rejected with hint'
    $privAccess = Write-Fixture 'priv_access.krn' "class A:`n    def _secret():`n        return 1`na = A()`nprint(a._secret())`n"
    Assert-Result (Invoke-Kirana @('check', $privAccess)) 1 'private' 'Private _method access rejected'
    $dunderStr = Write-Fixture 'dunder_str.krn' "class Box:`n    def __init__(v: int):`n        self.v = v`n    def __str__() -> str:`n        return f`"Box({self.v})`"`nprint(Box(42))`n"
    Assert-Result (Invoke-Kirana @('run', $dunderStr)) 0 'Box(42)' 'Dunder __str__ protocol hook'

    # Run all KiranaLang-native test suites (`tests/language/*.krn`)
    $langTests = @(Get-ChildItem -LiteralPath (Join-Path $workspace 'tests/language') -Filter '*.krn' | Sort-Object FullName)
    foreach ($suite in $langTests) {
        Assert-Result (Invoke-Kirana @('test', $suite.FullName)) 0 '0 failed' ("Language suite / " + $suite.Name)
    }

    # Verify serverless CGI output goes to stdout (not stderr)
    $cgiProc = [Diagnostics.Process]::new()
    $cgiProc.StartInfo.FileName = $binary
    $cgiProc.StartInfo.WorkingDirectory = $workspace
    $cgiProc.StartInfo.UseShellExecute = $false
    $cgiProc.StartInfo.CreateNoWindow = $true
    $cgiProc.StartInfo.RedirectStandardOutput = $true
    $cgiProc.StartInfo.RedirectStandardError = $true
    $cgiProc.StartInfo.Arguments = "cgi `"$(Join-Path $workspace 'examples/12_web_serverless_http.krn')`""
    try {
        [void]$cgiProc.Start()
        $cgiOut = $cgiProc.StandardOutput.ReadToEnd()
        $cgiErr = $cgiProc.StandardError.ReadToEnd()
        [void]$cgiProc.WaitForExit(10000)
        if ($cgiProc.ExitCode -ne 0 -or !$cgiOut.Contains('Status: 200 OK') -or $cgiErr.Length -ne 0) {
            throw "Serverless CGI stdout check failed (exit $($cgiProc.ExitCode)): stdout=[$cgiOut] stderr=[$cgiErr]"
        }
        $passed++
    } finally { $cgiProc.Dispose() }

    # Verify kirana-lsp protocol if built
    $lspExe = Join-Path $workspace 'zig-out/bin/kirana-lsp'
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { $lspExe += '.exe' }
    if (Test-Path -LiteralPath $lspExe) {
        $lspProc = [Diagnostics.Process]::new()
        $lspProc.StartInfo.FileName = $lspExe
        $lspProc.StartInfo.WorkingDirectory = $workspace
        $lspProc.StartInfo.UseShellExecute = $false
        $lspProc.StartInfo.CreateNoWindow = $true
        $lspProc.StartInfo.RedirectStandardInput = $true
        $lspProc.StartInfo.RedirectStandardOutput = $true
        $lspProc.StartInfo.RedirectStandardError = $true
        try {
            [void]$lspProc.Start()
            $msgs = @(
                '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}',
                '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///a.krn","languageId":"kirana","version":1,"text":"def add(a: int):\n    return a\n"}}}',
                '{"jsonrpc":"2.0","id":2,"method":"textDocument/hover","params":{"textDocument":{"uri":"file:///a.krn"},"position":{"line":0,"character":1}}}',
                '{"jsonrpc":"2.0","id":3,"method":"textDocument/completion","params":{"textDocument":{"uri":"file:///a.krn"},"position":{"line":1,"character":4}}}',
                '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///type_err.krn","languageId":"kirana","version":1,"text":"from kirana.time import now_ms\ntags : tuple[str] = [1, 2, 4]\nprint(tags)\n"}}}',
                '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///warn.krn","languageId":"kirana","version":1,"text":"int = 3\nprint(int)\n"}}}',
                '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///oop.krn","languageId":"kirana","version":1,"text":"class A:\n    def __init__():\n        self.value = 0\n        self._hidden = 1\n    def increment():\n        self.value += 1\n    def _secret():\n        pass\na = A()\na.\n"}}}',
                '{"jsonrpc":"2.0","id":6,"method":"textDocument/completion","params":{"textDocument":{"uri":"file:///oop.krn"},"position":{"line":9,"character":2}}}',
                '{"jsonrpc":"2.0","id":4,"method":"unknown/method","params":{}}',
                '{"jsonrpc":"2.0","method":"textDocument/didClose","params":{"textDocument":{"uri":"file:///a.krn"}}}',
                '{"jsonrpc":"2.0","method":"textDocument/didClose","params":{"textDocument":{"uri":"file:///type_err.krn"}}}',
                '{"jsonrpc":"2.0","method":"textDocument/didClose","params":{"textDocument":{"uri":"file:///warn.krn"}}}',
                '{"jsonrpc":"2.0","method":"textDocument/didClose","params":{"textDocument":{"uri":"file:///oop.krn"}}}',
                '{"jsonrpc":"2.0","id":5,"method":"shutdown","params":null}',
                '{"jsonrpc":"2.0","method":"exit","params":null}'
            )
            foreach ($m in $msgs) {
                $b = [Text.Encoding]::UTF8.GetBytes($m)
                $lspProc.StandardInput.Write("Content-Length: $($b.Length)`r`n`r`n$m")
            }
            $lspProc.StandardInput.Flush()
            $lspProc.StandardInput.Close()
            $lspOut = $lspProc.StandardOutput.ReadToEnd()
            [void]$lspProc.WaitForExit(10000)
            if ($lspProc.ExitCode -ne 0 -or !$lspOut.Contains('"kirana-lsp"') -or !$lspOut.Contains('Keyword') -or !$lspOut.Contains('-32601') -or !$lspOut.Contains('TypeError') -or !$lspOut.Contains('"severity":2') -or !$lspOut.Contains('KIRANA-W001')) {
                throw "LSP protocol regression failed (exit $($lspProc.ExitCode)): $lspOut"
            }
            $oopMatch = [regex]::Match($lspOut, '\{"jsonrpc":"2\.0","id":6,"result":\[[^\]]*\]\}')
            if (!$oopMatch.Success -or !$oopMatch.Value.Contains('"increment"') -or !$oopMatch.Value.Contains('"value"') -or $oopMatch.Value.Contains('"_secret"') -or $oopMatch.Value.Contains('"_hidden"') -or $oopMatch.Value.Contains('"lower"') -or $oopMatch.Value.Contains('"keys"') -or $oopMatch.Value.Contains('"insert"') -or $oopMatch.Value.Contains('"intersection"')) {
                throw "LSP type-aware dot completion failed: $($oopMatch.Value)"
            }
            $passed++
        } finally { $lspProc.Dispose() }
    }

    # Verify kirana dap protocol (isolated Locals/Globals/Imported scopes, expandable objects, eval & setVariable)
    $dapFixture = Write-Fixture 'dap_check.krn' "from kirana.time import now_ms`nclass Acc:`n    def __init__(n: str, b: int):`n        self.name = n`n        self.balance = b`nx = 10`nnums = [10, 20, 30]`nacc = Acc(`"K`", 500)`nt0 = now_ms()`nprint(x)`n"
    $dapEsc = $dapFixture.Replace('\', '\\')
    $dapProc = [Diagnostics.Process]::new()
    $dapProc.StartInfo.FileName = $binary
    $dapProc.StartInfo.WorkingDirectory = $workspace
    $dapProc.StartInfo.UseShellExecute = $false
    $dapProc.StartInfo.CreateNoWindow = $true
    $dapProc.StartInfo.RedirectStandardInput = $true
    $dapProc.StartInfo.RedirectStandardOutput = $true
    $dapProc.StartInfo.RedirectStandardError = $true
    $dapProc.StartInfo.Arguments = 'dap'
    try {
        [void]$dapProc.Start()
        $dapMsgs = @(
            '{"seq":1,"type":"request","command":"initialize","arguments":{"adapterID":"kirana"}}',
            "{`"seq`":2,`"type`":`"request`",`"command`":`"launch`",`"arguments`":{`"program`":`"$dapEsc`",`"stopOnEntry`":false}}",
            "{`"seq`":3,`"type`":`"request`",`"command`":`"setBreakpoints`",`"arguments`":{`"source`":{`"path`":`"$dapEsc`"},`"breakpoints`":[{`"line`":10}]}}",
            '{"seq":4,"type":"request","command":"configurationDone"}',
            '{"seq":5,"type":"request","command":"scopes","arguments":{"frameId":0}}',
            '{"seq":6,"type":"request","command":"variables","arguments":{"variablesReference":1}}',
            '{"seq":7,"type":"request","command":"evaluate","arguments":{"expression":"acc.balance","frameId":0}}',
            '{"seq":8,"type":"request","command":"setVariable","arguments":{"variablesReference":1,"name":"x","value":"999"}}',
            '{"seq":9,"type":"request","command":"continue","arguments":{"threadId":1}}',
            '{"seq":10,"type":"request","command":"disconnect"}'
        )
        foreach ($m in $dapMsgs) {
            $b = [Text.Encoding]::UTF8.GetBytes($m)
            $dapProc.StandardInput.Write("Content-Length: $($b.Length)`r`n`r`n$m")
        }
        $dapProc.StandardInput.Flush()
        $dapProc.StandardInput.Close()
        $dapOut = $dapProc.StandardOutput.ReadToEnd()
        [void]$dapProc.WaitForExit(10000)
        if ($dapProc.ExitCode -ne 0 -or !$dapOut.Contains('"Imported / Modules"') -or !$dapOut.Contains('Acc {') -or !$dapOut.Contains('"result":"500"') -or !$dapOut.Contains('999')) {
            throw "DAP protocol regression failed (exit $($dapProc.ExitCode)): $dapOut"
        }
        $passed++
    } finally { $dapProc.Dispose() }

    # Verify stdlib regex PikeVM & AOT OOP/closures regression suites
    Assert-Result (Invoke-Kirana @('test', (Join-Path $workspace 'tests\regex_test.krn'))) 0 '5 passed, 0 failed' 'stdlib regex suite'
    Assert-Result (Invoke-Kirana @('run', (Join-Path $workspace 'tests\aot_oop_closures_test.krn'))) 0 'AOT_OOP_OK|v1=12|v2=found:ok|v3=no|lbl=aot!|type=SmartCounter' 'AOT OOP & closures suite'

    # Verify --embedded bare-metal cross-compilation (ARM Cortex-M4 + RISC-V 32 + standalone .elf/.bin/.hex)
    $embSrc = Join-Path $workspace 'examples/embedded/blink_sensor.krn'
    $m4Map = Join-Path $workspace 'examples/embedded/cortex_m4.map.json'
    $rvMap = Join-Path $workspace 'examples/embedded/riscv32.map.json'
    $m4Lib = Join-Path $fixtureRoot 'libblink_m4.a'
    $rvObj = Join-Path $fixtureRoot 'blink_rv32.o'
    Assert-Result (Invoke-Kirana @('build', '--embedded', '--static-lib', '--map', $m4Map, $embSrc, '-o', $m4Lib) 120000) 0 'Built embedded static library' 'Embedded Cortex-M4 static-lib'
    Assert-Result (Invoke-Kirana @('build', '--embedded', '--map', $rvMap, $embSrc, '-o', $rvObj) 120000) 0 'Built embedded bare-metal artifact' 'Embedded RISC-V 32 object'
    if (!(Test-Path -LiteralPath $m4Lib) -or !(Test-Path -LiteralPath (Join-Path $fixtureRoot 'libblink_m4.h')) -or !(Test-Path -LiteralPath $rvObj)) {
        throw 'Embedded build artifacts missing on disk'
    }
    $fullSrc = Join-Path $workspace 'examples/embedded/full_firmware/firmware.krn'
    $fullMap = Join-Path $workspace 'examples/embedded/full_firmware/board.map.json'
    $fwBin = Join-Path $fixtureRoot 'firmware.bin'
    $fwHex = Join-Path $fixtureRoot 'firmware.hex'
    $fwElf = Join-Path $fixtureRoot 'firmware.elf'
    Assert-Result (Invoke-Kirana @('build', '--embedded', '--map', $fullMap, $fullSrc, '-o', $fwBin) 120000) 0 'Built embedded firmware (bin)' 'Embedded Cortex-M4 firmware .bin'
    Assert-Result (Invoke-Kirana @('build', '--embedded', '--map', $fullMap, $fullSrc, '-o', $fwHex) 120000) 0 'Built embedded firmware (hex)' 'Embedded Cortex-M4 firmware .hex'
    Assert-Result (Invoke-Kirana @('build', '--embedded', '--map', $fullMap, $fullSrc, '-o', $fwElf) 120000) 0 'Built embedded firmware (elf)' 'Embedded Cortex-M4 firmware .elf'
    $binLen = (Get-Item -LiteralPath $fwBin).Length
    $hexText = Get-Content -Raw -LiteralPath $fwHex
    if ($binLen -le 64 -or $binLen -gt 2048 -or !$hexText.StartsWith(':020000040800F2') -or !(Test-Path -LiteralPath $fwElf)) {
        throw "Unexpected embedded firmware output (binLen=$binLen)"
    }
    $passed++

    Write-Output "CLI & language test regressions: $passed passed"
} finally {
    $resolvedFixture = [IO.Path]::GetFullPath($fixtureRoot)
    if (!$resolvedFixture.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -or !(Split-Path -Leaf $resolvedFixture).StartsWith('kirana-cli-')) {
        throw 'Invalid fixture cleanup path'
    }
    Remove-Item -LiteralPath $resolvedFixture -Recurse -Force
}
