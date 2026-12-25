param(
    [string]$Executable = "zig-out/bin/kirana.exe",
    [int]$Runs = 3
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$kirana = (Resolve-Path -LiteralPath (Join-Path $root $Executable)).Path
$benchDir = Join-Path $root "benchmarks"
$goBinDir = Join-Path $benchDir ".bin"
New-Item -ItemType Directory -Force $goBinDir | Out-Null

function Measure-Cmd([string]$Exe, [string]$ArgStr) {
    $times = @()
    $lastOut = ""
    for ($r = 0; $r -lt $Runs; $r++) {
        $p = [Diagnostics.Process]::new()
        $p.StartInfo.FileName = $Exe
        $p.StartInfo.Arguments = $ArgStr
        $p.StartInfo.WorkingDirectory = $root
        $p.StartInfo.UseShellExecute = $false
        $p.StartInfo.CreateNoWindow = $true
        $p.StartInfo.RedirectStandardOutput = $true
        $p.StartInfo.RedirectStandardError = $true
        $sw = [Diagnostics.Stopwatch]::StartNew()
        [void]$p.Start()
        $out = $p.StandardOutput.ReadToEndAsync()
        $err = $p.StandardError.ReadToEndAsync()
        $p.WaitForExit()
        $sw.Stop()
        if ($p.ExitCode -ne 0) { throw "$Exe $ArgStr failed: $($err.GetAwaiter().GetResult())" }
        $lastOut = ($out.GetAwaiter().GetResult() + $err.GetAwaiter().GetResult()).Trim()
        $times += $sw.Elapsed.TotalMilliseconds
        $p.Dispose()
    }
    $sorted = $times | Sort-Object
    $median = [Math]::Round($sorted[[int]($Runs / 2)], 2)
    return @{ MedianMs = $median; Output = $lastOut }
}

$workloads = @("startup", "loop_sum", "fib_recursive", "collections_work", "strings_work", "dict_work", "json_work", "oop_work", "async_work")
$hasPy = [bool](Get-Command python -ErrorAction SilentlyContinue)
$hasNode = [bool](Get-Command node -ErrorAction SilentlyContinue)
$hasGo = [bool](Get-Command go -ErrorAction SilentlyContinue)

if ($hasGo) {
    foreach ($w in $workloads) {
        $src = Join-Path $benchDir "$w.go"
        $outExe = Join-Path $goBinDir "$w.exe"
        & go build -o $outExe $src
        if ($LASTEXITCODE -ne 0) { $hasGo = $false; break }
    }
}

$rows = @()
foreach ($w in $workloads) {
    $k = Measure-Cmd $kirana "run `"$(Join-Path $benchDir "$w.krn")`""
    $pyMs = if ($hasPy) {
        $r = Measure-Cmd "python" "`"$(Join-Path $benchDir "$w.py")`""
        if ($r.Output -ne $k.Output) { throw "Output mismatch ($w) Kirana=$($k.Output) vs Python=$($r.Output)" }
        $r.MedianMs
    } else { "n/a" }
    $jsMs = if ($hasNode) {
        $r = Measure-Cmd "node" "`"$(Join-Path $benchDir "$w.js")`""
        if ($r.Output -ne $k.Output) { throw "Output mismatch ($w) Kirana=$($k.Output) vs Node=$($r.Output)" }
        $r.MedianMs
    } else { "n/a" }
    $goMs = if ($hasGo) {
        $r = Measure-Cmd (Join-Path $goBinDir "$w.exe") ""
        if ($r.Output -ne $k.Output) { throw "Output mismatch ($w) Kirana=$($k.Output) vs Go=$($r.Output)" }
        $r.MedianMs
    } else { "n/a" }
    $vsPy = if ($pyMs -is [double] -and $k.MedianMs -gt 0) { "$([Math]::Round($pyMs / $k.MedianMs, 2))x" } else { "-" }
    $rows += [pscustomobject]@{
        Workload = $w
        Result = $k.Output
        "Kirana (ms)" = $k.MedianMs
        "Python 3.13 (ms)" = $pyMs
        "Node V8 (ms)" = $jsMs
        "Go AOT (ms)" = $goMs
        "Kirana vs Py" = $vsPy
    }
}
$rows | Format-Table -AutoSize
Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $goBinDir
