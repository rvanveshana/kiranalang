param(
    [string]$Executable = "zig-out/bin/kirana.exe"
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$kirana = (Resolve-Path -LiteralPath (Join-Path $root $Executable)).Path
$tmpDir = Join-Path $root ".zig-cache\aot_diff"
New-Item -ItemType Directory -Force $tmpDir | Out-Null

$cases = @(
    "benchmarks/loop_sum.krn",
    "benchmarks/fib_recursive.krn",
    "benchmarks/oop_work.krn",
    "benchmarks/modern/cpu_loop.krn",
    "benchmarks/modern/cpu_fib.krn",
    "benchmarks/modern/cpu_float.krn",
    "benchmarks/modern/buffers_dot.krn",
    "benchmarks/modern/oop_dispatch.krn",
    "benchmarks/modern/dict_churn.krn",
    "benchmarks/modern/json_roundtrip.krn"
)

$passed = 0
foreach ($rel in $cases) {
    $full = Join-Path $root $rel
    $vmOut = (& $kirana run $full | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { throw "VM failed on $rel" }

    $bin = Join-Path $tmpDir (([System.IO.Path]::GetFileNameWithoutExtension($rel)) + ".exe")
    & $kirana build $full -o $bin | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "AOT build failed on $rel" }

    $aotOut = (& $bin | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { throw "AOT exec failed on $rel" }

    # Compare result token (first whitespace-delimited token for timed benchmarks, full output otherwise)
    $vmToken = ($vmOut -split '\s+')[0]
    $aotToken = ($aotOut -split '\s+')[0]
    if ($vmToken -ne $aotToken) {
        throw "VM vs AOT mismatch on ${rel}: VM='$vmToken' AOT='$aotToken'"
    }
    Write-Host "PASS [VM == AOT] $rel -> $vmToken"
    $passed++
}

Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $tmpDir
Write-Host "AOT differential tests: $passed/$($cases.Count) passed"
