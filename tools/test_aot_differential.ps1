param(
    [string]$Executable = ""
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($Executable)) {
    $Executable = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { "zig-out/bin/kirana.exe" } else { "zig-out/bin/kirana" }
}
$kirana = (Resolve-Path -LiteralPath (Join-Path $root $Executable)).Path
$tmpDir = Join-Path $root ".zig-cache/aot_diff"
New-Item -ItemType Directory -Force $tmpDir | Out-Null
$ext = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { ".exe" } else { "" }

# Full-output examples that must produce identical stdout under `kirana run` and `kirana build`
$exampleCases = @(
    "examples/01_hello_world.krn",
    "examples/02_variables_and_types.krn",
    "examples/03_conditions.krn",
    "examples/04_loops.krn",
    "examples/06_strings.krn",
    "examples/07_collections.krn",
    "examples/08_classes_and_oop.krn"
)

# Timed / compute benchmark programs (compare first result token)
$benchCases = @(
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
foreach ($rel in $exampleCases) {
    $full = Join-Path $root $rel
    $vmOut = (& $kirana run $full | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { throw "VM failed on $rel" }

    $bin = Join-Path $tmpDir (([System.IO.Path]::GetFileNameWithoutExtension($rel)) + $ext)
    & $kirana build $full -o $bin | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "AOT build failed on $rel" }

    $aotOut = (& $bin | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { throw "AOT exec failed on $rel" }

    if ($vmOut -ne $aotOut) {
        throw "VM vs AOT mismatch on ${rel}: VM='$vmOut' AOT='$aotOut'"
    }
    Write-Host "PASS [VM == AOT] $rel -> $aotOut"
    $passed++
}

# Verify list(range(...)), conversions, multi-arg print, type(), and now_ms() in AOT
$customPath = Join-Path $tmpDir "aot_loops_and_conversions.krn"
$customSrc = @"
from kirana.time import now_ms
b: int = 0
b1: int = 1
b2: int = 2
t1 = now_ms()
for i in list(range(100)):
    for j in list(range(50)):
        b = b1 + b2
t2 = now_ms()
xs = [1, 2, 3]
print(b, type(b), xs, int("42"), t2 >= t1)
"@
[IO.File]::WriteAllText($customPath, $customSrc, [Text.UTF8Encoding]::new($false))
$vmCustom = (& $kirana run $customPath | Out-String).Trim()
if ($LASTEXITCODE -ne 0) { throw "VM failed on aot_loops_and_conversions.krn" }
$customBin = Join-Path $tmpDir ("aot_loops_and_conversions" + $ext)
& $kirana build $customPath -o $customBin | Out-Null
if ($LASTEXITCODE -ne 0) { throw "AOT build failed on aot_loops_and_conversions.krn" }
$aotCustom = (& $customBin | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or $vmCustom -ne $aotCustom) {
    throw "VM vs AOT mismatch on aot_loops_and_conversions: VM='$vmCustom' AOT='$aotCustom'"
}
Write-Host "PASS [VM == AOT] aot_loops_and_conversions -> $aotCustom"
$passed++

foreach ($rel in $benchCases) {
    $full = Join-Path $root $rel
    $vmOut = (& $kirana run $full | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { throw "VM failed on $rel" }

    $bin = Join-Path $tmpDir (([System.IO.Path]::GetFileNameWithoutExtension($rel)) + $ext)
    & $kirana build $full -o $bin | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "AOT build failed on $rel" }

    $aotOut = (& $bin | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { throw "AOT exec failed on $rel" }

    $vmToken = ($vmOut -split '\s+')[0]
    $aotToken = ($aotOut -split '\s+')[0]
    if ($vmToken -ne $aotToken) {
        throw "VM vs AOT mismatch on ${rel}: VM='$vmToken' AOT='$aotToken'"
    }
    Write-Host "PASS [VM == AOT] $rel -> $vmToken"
    $passed++
}

$total = $exampleCases.Count + 1 + $benchCases.Count
Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $tmpDir
Write-Host "AOT differential tests: $passed/$total passed"
