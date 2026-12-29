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
    "examples/05_functions_and_closures.krn",
    "examples/06_strings.krn",
    "examples/07_collections.krn",
    "examples/08_classes_and_oop.krn",
    "examples/09_exceptions.krn",
    "examples/11_async_and_channels.krn",
    "examples/16_edge_cases_and_context.krn",
    "examples/18_modern_operators_and_match.krn",
    "tests/language/test_aot_feature_parity.krn",
    "tests/language/test_ffi_pointers_and_callbacks.krn"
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

# Verify kirana.ffi end-to-end in both VM and AOT using a Kirana-built shared library
$libSrcPath = Join-Path $tmpDir "ffi_lib.krn"
$libSrc = @"
def add_nums(a: int, b: int) -> int:
    return a * 10 + b
"@
[IO.File]::WriteAllText($libSrcPath, $libSrc, [Text.UTF8Encoding]::new($false))
$shExt = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { ".dll" } elseif ($IsMacOS) { ".dylib" } else { ".so" }
$libBin = Join-Path $tmpDir ("ffi_lib" + $shExt)
& $kirana build --shared $libSrcPath -o $libBin | Out-Null
if ($LASTEXITCODE -ne 0) { throw "Shared library build failed for AOT FFI test" }
$libEsc = $libBin.Replace('\', '/')
$ffiCallerPath = Join-Path $tmpDir "aot_ffi_caller.krn"
$ffiCallerSrc = @"
from kirana.ffi import open, close, has_symbol, call_i64_2
h = open("$libEsc")
ok = has_symbol(h, "add_nums")
res = call_i64_2(h, "add_nums", 4, 2)
close(h)
print(ok, res)
"@
[IO.File]::WriteAllText($ffiCallerPath, $ffiCallerSrc, [Text.UTF8Encoding]::new($false))
$vmFfi = (& $kirana run $ffiCallerPath | Out-String).Trim()
if ($LASTEXITCODE -ne 0) { throw "VM failed on aot_ffi_caller.krn" }
$ffiBin = Join-Path $tmpDir ("aot_ffi_caller" + $ext)
& $kirana build $ffiCallerPath -o $ffiBin | Out-Null
if ($LASTEXITCODE -ne 0) { throw "AOT build failed on aot_ffi_caller.krn" }
$aotFfi = (& $ffiBin | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or $vmFfi -ne $aotFfi -or $aotFfi -ne "true 42") {
    throw "VM vs AOT mismatch on aot_ffi_caller: VM='$vmFfi' AOT='$aotFfi'"
}
Write-Host "PASS [VM == AOT] aot_ffi_caller -> $aotFfi"
$passed++

# Verify FFI v2 (opaque 64-bit pointers, C strings, buffers, and C->Kirana callbacks) in VM and AOT
$nativeSrcPath = Join-Path $tmpDir "ffi_native_probe.zig"
$nativeSrc = @"
const std = @import("std");
const Box = struct { value: i64, cb: ?*const fn (i64, i64, i64) callconv(.c) void = null, cb_id: i64 = 0 };
var boxes: [8]Box = undefined;
var next_box: usize = 0;

export fn probe_version() callconv(.c) [*:0]const u8 { return "probe-1.0"; }
export fn probe_create(title: [*:0]const u8, w: i64, h: i64) callconv(.c) ?*anyopaque {
    const idx = next_box;
    next_box = (next_box + 1) % boxes.len;
    boxes[idx] = .{ .value = @as(i64, @intCast(std.mem.span(title).len)) + w + h };
    return @ptrCast(&boxes[idx]);
}
export fn probe_get_val(p: ?*anyopaque) callconv(.c) i64 {
    const b: *Box = @ptrCast(@alignCast(p.?));
    return b.value;
}
export fn probe_set_cb(p: ?*anyopaque, cb: ?*const anyopaque, cb_id: i64) callconv(.c) i64 {
    const b: *Box = @ptrCast(@alignCast(p.?));
    b.cb = @ptrCast(@alignCast(cb.?));
    b.cb_id = cb_id;
    return 1;
}
export fn probe_fire(p: ?*anyopaque, a: i64, b_arg: i64) callconv(.c) i64 {
    const b: *Box = @ptrCast(@alignCast(p.?));
    if (b.cb) |f| f(b.cb_id, a, b_arg);
    return a + b_arg;
}
export fn probe_fill_buf(p: ?*anyopaque, buf: ?[*]u8, len: usize) callconv(.c) i64 {
    _ = p;
    if (buf) |ptr| {
        for (0..len) |i| ptr[i] = @intCast((i * 3) % 251);
        return @intCast(len);
    }
    return 0;
}
export fn probe_destroy(p: ?*anyopaque) callconv(.c) void { _ = p; }
"@
[IO.File]::WriteAllText($nativeSrcPath, $nativeSrc, [Text.UTF8Encoding]::new($false))
$probeBin = Join-Path $tmpDir ("ffi_native_probe" + $shExt)
& zig build-lib -dynamic -OReleaseFast "-femit-bin=$probeBin" $nativeSrcPath | Out-Null
if ($LASTEXITCODE -ne 0) { throw "Native C-ABI probe library build failed" }
$probeEsc = $probeBin.Replace('\', '/')
$probeCallerPath = Join-Path $tmpDir "aot_ffi_v2_probe.krn"
$probeCallerSrc = @"
from kirana.ffi import open, close, ptr_is_null, ptr_release, callback_trampoline, CallbackRegistry
from kirana.ffi import call_cstr_0, call_ptr_cstr_i64_i64, call_ptr_i64, call_ptr_cb, call_ptr_i64_i64, call_ptr_buf_i64, call_void_ptr
from kirana.buffers import bytes_alloc, get

lib = open("$probeEsc")
ver = call_cstr_0(lib, "probe_version")
box = call_ptr_cstr_i64_i64(lib, "probe_create", "Kirana", 100, 200)
val = call_ptr_i64(lib, "probe_get_val", box)

reg = CallbackRegistry()
cb_total = 0
def on_cb(a: int, b: int):
    cb_total = cb_total + a * 10 + b
cid = reg.register(on_cb)
tramp = callback_trampoline()
_ = call_ptr_cb(lib, "probe_set_cb", box, tramp, cid)
_ = call_ptr_i64_i64(lib, "probe_fire", box, 4, 2)
dispatched = reg.dispatch_all()

buf = bytes_alloc(8)
filled = call_ptr_buf_i64(lib, "probe_fill_buf", box, buf)
b3 = get(buf, 3)

call_void_ptr(lib, "probe_destroy", box)
ptr_release(box)
ptr_release(tramp)
close(lib)
print(ver, val, dispatched, cb_total, filled, b3)
"@
[IO.File]::WriteAllText($probeCallerPath, $probeCallerSrc, [Text.UTF8Encoding]::new($false))
$vmProbe = (& $kirana run $probeCallerPath | Out-String).Trim()
if ($LASTEXITCODE -ne 0) { throw "VM failed on aot_ffi_v2_probe.krn" }
$probeExe = Join-Path $tmpDir ("aot_ffi_v2_probe" + $ext)
& $kirana build $probeCallerPath -o $probeExe | Out-Null
if ($LASTEXITCODE -ne 0) { throw "AOT build failed on aot_ffi_v2_probe.krn" }
$aotProbe = (& $probeExe | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or $vmProbe -ne $aotProbe -or $aotProbe -ne "probe-1.0 306 1 42 8 9") {
    throw "VM vs AOT mismatch on aot_ffi_v2_probe: VM='$vmProbe' AOT='$aotProbe'"
}
Write-Host "PASS [VM == AOT] aot_ffi_v2_probe -> $aotProbe"
$passed++

$total = $exampleCases.Count + 3 + $benchCases.Count
Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $tmpDir
Write-Host "AOT differential tests: $passed/$total passed"
