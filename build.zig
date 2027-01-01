const std = @import("std");
const core = @import("build/modules_core.zig");
const runtime = @import("build/modules_runtime.zig");
const compiler = @import("build/modules_compiler.zig");
const language = @import("build/modules_language.zig");
const artifacts_tests = @import("build/artifacts_tests.zig");
const test_step = @import("build/test_step.zig");

fn normalizeSemver(allocator: std.mem.Allocator, raw: []const u8) []const u8 {
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    const no_v = if (std.mem.startsWith(u8, trimmed, "v") or std.mem.startsWith(u8, trimmed, "V")) trimmed[1..] else trimmed;
    if (no_v.len == 0) return "0.0.0-dev";
    const dash = std.mem.indexOfScalar(u8, no_v, '-');
    const core_ver = if (dash) |idx| no_v[0..idx] else no_v;
    const suffix = if (dash) |idx| no_v[idx..] else "";
    var dots: usize = 0;
    var all_digits_or_dots = core_ver.len > 0;
    for (core_ver) |ch| {
        if (ch == '.') dots += 1 else if (!std.ascii.isDigit(ch)) all_digits_or_dots = false;
    }
    if (all_digits_or_dots and dots == 1) {
        return std.fmt.allocPrint(allocator, "{s}.0{s}", .{ core_ver, suffix }) catch no_v;
    }
    if (all_digits_or_dots and dots == 0) {
        return std.fmt.allocPrint(allocator, "{s}.0.0{s}", .{ core_ver, suffix }) catch no_v;
    }
    return allocator.dupe(u8, no_v) catch no_v;
}

const fallback_version = "0.7.0-dev";

fn resolveVersion(b: *std.Build) []const u8 {
    if (b.option([]const u8, "version", "KiranaLang release version (e.g. v0.6.0 or 0.6.0)")) |opt| {
        return normalizeSemver(b.allocator, opt);
    }
    var code: u8 = 0;
    const git_out = b.runAllowFail(&.{ "git", "describe", "--tags", "--long", "--match", "v*" }, &code, .ignore) catch return fallback_version;
    const trimmed = std.mem.trim(u8, git_out, " \t\r\n");
    if (trimmed.len == 0) return fallback_version;
    // Format: <tag>-<N>-g<hash>
    if (std.mem.lastIndexOf(u8, trimmed, "-g")) |g_idx| {
        const before_g = trimmed[0..g_idx];
        if (std.mem.lastIndexOfScalar(u8, before_g, '-')) |n_idx| {
            const tag = before_g[0..n_idx];
            const commits_str = before_g[n_idx + 1 ..];
            const base = normalizeSemver(b.allocator, tag);
            if (std.mem.eql(u8, commits_str, "0")) return base;
            return std.fmt.allocPrint(b.allocator, "{s}-dev", .{base}) catch base;
        }
    }
    return normalizeSemver(b.allocator, trimmed);
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const build_options = b.addOptions();
    build_options.addOption([]const u8, "version", resolveVersion(b));
    const core_modules = core.add(b, target, optimize);
    const runtime_modules = runtime.add(b, target, optimize, core_modules);
    const compiler_modules = compiler.add(b, target, optimize, core_modules, runtime_modules);
    const language_modules = language.add(b, target, optimize, core_modules);
    compiler_modules.pipeline.addImport("kirana_parser", language_modules.parser);

    const root_module = b.createModule(.{ .root_source_file = b.path("src/main.zig"), .target = target, .optimize = optimize });
    root_module.addOptions("build_options", build_options);
    language.addRootImports(root_module, core_modules, runtime_modules, compiler_modules, language_modules);

    const exe = b.addExecutable(.{ .name = "kirana", .root_module = root_module });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    b.step("run", "Run KiranaLang CLI").dependOn(&run.step);

    // Standalone Language Server binary (`zig build lsp` -> zig-out/bin/kirana-lsp)
    const lsp_module = b.createModule(.{ .root_source_file = b.path("src/lsp_main.zig"), .target = target, .optimize = optimize });
    lsp_module.addOptions("build_options", build_options);
    language.addRootImports(lsp_module, core_modules, runtime_modules, compiler_modules, language_modules);
    const lsp_exe = b.addExecutable(.{ .name = "kirana-lsp", .root_module = lsp_module });
    const install_lsp = b.addInstallArtifact(lsp_exe, .{});
    b.step("lsp", "Build standalone KiranaLang Language Server (kirana-lsp)").dependOn(&install_lsp.step);

    // WebAssembly browser playground target (`zig build wasm`)
    const wasm_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const wasm_core = core.add(b, wasm_target, .ReleaseSmall);
    const wasm_runtime = runtime.add(b, wasm_target, .ReleaseSmall, wasm_core);
    const wasm_compiler = compiler.add(b, wasm_target, .ReleaseSmall, wasm_core, wasm_runtime);
    const wasm_lang = language.add(b, wasm_target, .ReleaseSmall, wasm_core);
    const wasm_module = b.createModule(.{ .root_source_file = b.path("src/wasm.zig"), .target = wasm_target, .optimize = .ReleaseSmall });
    const wasm_stdlib = b.createModule(.{ .root_source_file = b.path("lib/embedded_stdlib.zig"), .target = wasm_target, .optimize = .ReleaseSmall });
    wasm_module.addImport("kirana_config", wasm_core.config);
    wasm_module.addImport("kirana_ast", wasm_core.ast);
    wasm_module.addImport("kirana_lexer", wasm_core.lexer);
    wasm_module.addImport("kirana_parser", wasm_lang.parser);
    wasm_module.addImport("kirana_loader", wasm_lang.loader);
    wasm_module.addImport("kirana_linker", wasm_lang.linker);
    wasm_module.addImport("kirana_semantic", wasm_compiler.semantic);
    wasm_module.addImport("kirana_compiler", wasm_compiler.compiler);
    wasm_module.addImport("kirana_vm", wasm_runtime.vm);
    wasm_module.addImport("kirana_embedded_stdlib", wasm_stdlib);
    const wasm_exe = b.addExecutable(.{ .name = "kirana-playground", .root_module = wasm_module });
    wasm_exe.entry = .disabled;
    wasm_exe.rdynamic = true;
    const install_wasm = b.addInstallArtifact(wasm_exe, .{});
    b.step("wasm", "Build WebAssembly browser playground module").dependOn(&install_wasm.step);

    const tests: test_step.TestArtifacts = artifacts_tests.add(b, target, optimize, core_modules, runtime_modules, compiler_modules, language_modules);
    test_step.addTestStep(b, tests);
}
