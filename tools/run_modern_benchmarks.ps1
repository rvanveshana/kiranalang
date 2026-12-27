param(
    [string]$Executable = "zig-out/bin/kirana.exe",
    [int]$Runs = 3
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$kirana = (Resolve-Path -LiteralPath (Join-Path $root $Executable)).Path
$benchDir = Join-Path $root "benchmarks\modern"
$binDir = Join-Path $benchDir ".bin"
New-Item -ItemType Directory -Force $binDir | Out-Null

function Run-InProcess([string]$Exe, [string]$ArgStr) {
    $times = @()
    $resVal = ""
    for ($r = 0; $r -lt $Runs; $r++) {
        $p = [Diagnostics.Process]::new()
        $p.StartInfo.FileName = $Exe
        $p.StartInfo.Arguments = $ArgStr
        $p.StartInfo.WorkingDirectory = $root
        $p.StartInfo.UseShellExecute = $false
        $p.StartInfo.CreateNoWindow = $true
        $p.StartInfo.RedirectStandardOutput = $true
        $p.StartInfo.RedirectStandardError = $true
        [void]$p.Start()
        $out = $p.StandardOutput.ReadToEndAsync()
        $err = $p.StandardError.ReadToEndAsync()
        $p.WaitForExit()
        if ($p.ExitCode -ne 0) { throw "$Exe $ArgStr failed: $($err.GetAwaiter().GetResult())" }
        $line = ($out.GetAwaiter().GetResult()).Trim().Split("`n")[-1].Trim()
        $parts = $line -split '\s+'
        $resVal = $parts[0]
        $times += [double]$parts[1]
        $p.Dispose()
    }
    $sorted = $times | Sort-Object
    return @{ MedianMs = $sorted[[int]($Runs / 2)]; Result = $resVal }
}

$workloads = @("cpu_loop", "cpu_fib", "cpu_float", "buffers_dot", "oop_dispatch", "dict_churn", "json_roundtrip")
$hasPy = [bool](Get-Command python -ErrorAction SilentlyContinue)
$hasNode = [bool](Get-Command node -ErrorAction SilentlyContinue)
$hasGo = [bool](Get-Command go -ErrorAction SilentlyContinue)

$goExe = Join-Path $binDir "bench_go.exe"
if ($hasGo) {
    & go build -o $goExe (Join-Path $benchDir "bench.go")
    if ($LASTEXITCODE -ne 0) { $hasGo = $false }
}

$aotWorkloads = @("cpu_loop", "cpu_fib", "cpu_float", "buffers_dot", "oop_dispatch", "dict_churn", "json_roundtrip")
$rows = @()
foreach ($w in $workloads) {
    $krnPath = Join-Path $benchDir "$w.krn"
    $k = Run-InProcess $kirana "run `"$krnPath`""
    $aotMs = "-"
    if ($aotWorkloads -contains $w) {
        $aotExe = Join-Path $binDir "$w`_aot.exe"
        & $kirana build $krnPath -o $aotExe | Out-Null
        if ($LASTEXITCODE -eq 0 -and (Test-Path $aotExe)) {
            $a = Run-InProcess $aotExe ""
            if ($a.Result -ne $k.Result) { throw "Mismatch ($w) Kirana VM=$($k.Result) vs AOT=$($a.Result)" }
            $aotMs = "$($a.MedianMs) ms"
        }
    }
    $pyMs = if ($hasPy) {
        $r = Run-InProcess "python" "`"$(Join-Path $benchDir "bench.py")`" $w"
        if ($r.Result -ne $k.Result) { throw "Mismatch ($w) Kirana=$($k.Result) vs Py=$($r.Result)" }
        "$($r.MedianMs) ms"
    } else { "n/a" }
    $jsMs = if ($hasNode) {
        $r = Run-InProcess "node" "`"$(Join-Path $benchDir "bench.js")`" $w"
        if ($r.Result -ne $k.Result) { throw "Mismatch ($w) Kirana=$($k.Result) vs Node=$($r.Result)" }
        "$($r.MedianMs) ms"
    } else { "n/a" }
    $goMs = if ($hasGo) {
        $r = Run-InProcess $goExe $w
        if ($r.Result -ne $k.Result) { throw "Mismatch ($w) Kirana=$($k.Result) vs Go=$($r.Result)" }
        "$($r.MedianMs) ms"
    } else { "n/a" }
    $rows += [pscustomobject]@{
        Workload = $w
        Result = $k.Result
        "Kirana VM" = "$($k.MedianMs) ms"
        "Kirana AOT" = $aotMs
        "Python 3.13" = $pyMs
        "Node V8" = $jsMs
        "Go 1.26" = $goMs
    }
}

Write-Host "`n=== Sustained In-Process Benchmarks (excludes OS startup, median of $Runs runs) ==="
$rows | Format-Table -AutoSize
Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $binDir
