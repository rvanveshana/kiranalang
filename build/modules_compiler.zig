const std = @import("std");
const core = @import("modules_core.zig");
const runtime = @import("modules_runtime.zig");

pub const CompilerModules = struct {
    compiler: *std.Build.Module,
    pipeline: *std.Build.Module,
    optimizer: *std.Build.Module,
    semantic: *std.Build.Module,
    semantic_symbols: *std.Build.Module,
};

pub fn add(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, modules: core.CoreModules, runtime_modules: runtime.RuntimeModules) CompilerModules {
    const compiler = b.createModule(.{ .root_source_file = b.path("src/compiler/compiler.zig"), .target = target, .optimize = optimize });
    compiler.addImport("ravi_ast", modules.ast);
    compiler.addImport("ravi_bytecode", modules.bytecode);
    compiler.addImport("ravi_config", modules.config);
    compiler.addImport("ravi_ast_helpers", modules.ast_helpers);
    const optimizer = b.createModule(.{ .root_source_file = b.path("src/optimizer/optimizer.zig"), .target = target, .optimize = optimize });
    optimizer.addImport("ravi_bytecode", modules.bytecode);
    optimizer.addImport("ravi_vm_value", modules.vm_value);
    const semantic = b.createModule(.{ .root_source_file = b.path("src/semantic/analyzer.zig"), .target = target, .optimize = optimize });
    semantic.addImport("ravi_lexer", modules.lexer);
    semantic.addImport("ravi_ast", modules.ast);
    semantic.addImport("ravi_config", modules.config);
    semantic.addImport("ravi_types", modules.types);
    const semantic_symbols = b.createModule(.{ .root_source_file = b.path("src/semantic/symbols.zig"), .target = target, .optimize = optimize });
    semantic_symbols.addImport("ravi_types", modules.types);
    semantic.addImport("ravi_semantic_symbols", semantic_symbols);
    const pipeline = b.createModule(.{ .root_source_file = b.path("src/compiler/pipeline.zig"), .target = target, .optimize = optimize });
    pipeline.addImport("ravi_compiler", compiler);
    pipeline.addImport("ravi_ast", modules.ast);
    pipeline.addImport("ravi_bytecode", modules.bytecode);
    pipeline.addImport("ravi_config", modules.config);
    pipeline.addImport("ravi_lexer", modules.lexer);
    pipeline.addImport("ravi_semantic", semantic);
    pipeline.addImport("ravi_optimizer", optimizer);
    pipeline.addImport("ravi_vm", runtime_modules.vm);
    return .{ .compiler = compiler, .pipeline = pipeline, .optimizer = optimizer, .semantic = semantic, .semantic_symbols = semantic_symbols };
}
