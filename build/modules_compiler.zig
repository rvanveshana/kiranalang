const std = @import("std");
const core = @import("modules_core.zig");
const runtime = @import("modules_runtime.zig");

pub const CompilerModules = struct {
    compiler: *std.Build.Module,
    pipeline: *std.Build.Module,
    optimizer: *std.Build.Module,
    semantic: *std.Build.Module,
    semantic_symbols: *std.Build.Module,
    embedded: *std.Build.Module,
};

pub fn add(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, modules: core.CoreModules, runtime_modules: runtime.RuntimeModules) CompilerModules {
    const compiler = b.createModule(.{ .root_source_file = b.path("src/compiler/compiler.zig"), .target = target, .optimize = optimize });
    compiler.addImport("kirana_ast", modules.ast);
    compiler.addImport("kirana_bytecode", modules.bytecode);
    compiler.addImport("kirana_config", modules.config);
    compiler.addImport("kirana_types", modules.types);
    compiler.addImport("kirana_ast_helpers", modules.ast_helpers);
    const optimizer = b.createModule(.{ .root_source_file = b.path("src/optimizer/optimizer.zig"), .target = target, .optimize = optimize });
    optimizer.addImport("kirana_bytecode", modules.bytecode);
    optimizer.addImport("kirana_vm_value", modules.vm_value);
    optimizer.addImport("kirana_types", modules.types);
    const semantic = b.createModule(.{ .root_source_file = b.path("src/semantic/analyzer.zig"), .target = target, .optimize = optimize });
    semantic.addImport("kirana_lexer", modules.lexer);
    semantic.addImport("kirana_ast", modules.ast);
    semantic.addImport("kirana_config", modules.config);
    semantic.addImport("kirana_types", modules.types);
    const semantic_symbols = b.createModule(.{ .root_source_file = b.path("src/semantic/symbols.zig"), .target = target, .optimize = optimize });
    semantic_symbols.addImport("kirana_types", modules.types);
    semantic.addImport("kirana_semantic_symbols", semantic_symbols);
    const pipeline = b.createModule(.{ .root_source_file = b.path("src/compiler/pipeline.zig"), .target = target, .optimize = optimize });
    pipeline.addImport("kirana_compiler", compiler);
    pipeline.addImport("kirana_ast", modules.ast);
    pipeline.addImport("kirana_bytecode", modules.bytecode);
    pipeline.addImport("kirana_config", modules.config);
    pipeline.addImport("kirana_lexer", modules.lexer);
    pipeline.addImport("kirana_semantic", semantic);
    pipeline.addImport("kirana_optimizer", optimizer);
    pipeline.addImport("kirana_vm", runtime_modules.vm);
    const embedded = b.createModule(.{ .root_source_file = b.path("src/embedded/root.zig"), .target = target, .optimize = optimize });
    embedded.addImport("kirana_ast", modules.ast);
    embedded.addImport("kirana_types", modules.types);
    return .{ .compiler = compiler, .pipeline = pipeline, .optimizer = optimizer, .semantic = semantic, .semantic_symbols = semantic_symbols, .embedded = embedded };
}
