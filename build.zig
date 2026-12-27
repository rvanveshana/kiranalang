const std = @import("std");
const core = @import("build/modules_core.zig");
const runtime = @import("build/modules_runtime.zig");
const compiler = @import("build/modules_compiler.zig");
const language = @import("build/modules_language.zig");
const artifacts_tests = @import("build/artifacts_tests.zig");
const test_step = @import("build/test_step.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const core_modules = core.add(b, target, optimize);
    const runtime_modules = runtime.add(b, target, optimize, core_modules);
    const compiler_modules = compiler.add(b, target, optimize, core_modules, runtime_modules);
    const language_modules = language.add(b, target, optimize, core_modules);
    compiler_modules.pipeline.addImport("kirana_parser", language_modules.parser);

    const root_module = b.createModule(.{ .root_source_file = b.path("src/main.zig"), .target = target, .optimize = optimize });
    language.addRootImports(root_module, core_modules, runtime_modules, compiler_modules, language_modules);

    const exe = b.addExecutable(.{ .name = "kirana", .root_module = root_module });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    b.step("run", "Run KiranaLang CLI").dependOn(&run.step);

    // Standalone Language Server binary (`zig build lsp` -> zig-out/bin/kirana-lsp)
    const lsp_module = b.createModule(.{ .root_source_file = b.path("src/lsp_main.zig"), .target = target, .optimize = optimize });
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
