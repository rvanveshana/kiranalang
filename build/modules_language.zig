const std = @import("std");
const core = @import("modules_core.zig");
const compiler = @import("modules_compiler.zig");

pub const LanguageModules = struct {
    syntax: *std.Build.Module,
    parser: *std.Build.Module,
    formatter: *std.Build.Module,
    resolver: *std.Build.Module,
    artifact: *std.Build.Module,
    cache: *std.Build.Module,
    loader: *std.Build.Module,
    linker: *std.Build.Module,
};

pub fn addRootImports(root: *std.Build.Module, modules: core.CoreModules, runtime_modules: @import("modules_runtime.zig").RuntimeModules, compiler_modules: compiler.CompilerModules, language_modules: LanguageModules) void {
    root.addImport("kirana_pipeline", compiler_modules.pipeline);
    root.addImport("kirana_compiler", compiler_modules.compiler);
    root.addImport("kirana_embedded", compiler_modules.embedded);
    root.addImport("kirana_semantic", compiler_modules.semantic);
    root.addImport("kirana_config", modules.config);
    root.addImport("kirana_ast", modules.ast);
    root.addImport("kirana_types", modules.types);
    root.addImport("kirana_bytecode", modules.bytecode);
    root.addImport("kirana_vm", runtime_modules.vm);
    root.addImport("kirana_gc", modules.gc);
    root.addImport("kirana_lexer", modules.lexer);
    root.addImport("kirana_optimizer", compiler_modules.optimizer);
    root.addImport("kirana_debug", modules.debug);
    root.addImport("kirana_scheduler", modules.scheduler);
    root.addImport("kirana_async_state", modules.async_state);
    root.addImport("kirana_syntax", language_modules.syntax);
    root.addImport("kirana_source", modules.source);
    root.addImport("kirana_diagnostics", modules.diagnostics);
    root.addImport("kirana_formatter", language_modules.formatter);
    root.addImport("kirana_loader", language_modules.loader);
    root.addImport("kirana_linker", language_modules.linker);
    root.addImport("kirana_parser", language_modules.parser);
    root.addImport("kirana_semantic_symbols", compiler_modules.semantic_symbols);
    root.addImport("kirana_ast_helpers", modules.ast_helpers);
}

pub fn add(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, modules: core.CoreModules) LanguageModules {
    const syntax = b.createModule(.{ .root_source_file = b.path("src/syntax/syntax.zig"), .target = target, .optimize = optimize });
    syntax.addImport("kirana_lexer", modules.lexer);
    const parser = b.createModule(.{ .root_source_file = b.path("src/parser/parser.zig"), .target = target, .optimize = optimize });
    parser.addImport("kirana_lexer", modules.lexer);
    parser.addImport("kirana_ast", modules.ast);
    parser.addImport("kirana_config", modules.config);
    const formatter = b.createModule(.{ .root_source_file = b.path("src/formatter/formatter.zig"), .target = target, .optimize = optimize });
    const resolver = b.createModule(.{ .root_source_file = b.path("src/modules/resolver.zig"), .target = target, .optimize = optimize });
    const artifact = b.createModule(.{ .root_source_file = b.path("src/modules/artifact.zig"), .target = target, .optimize = optimize });
    const cache = b.createModule(.{ .root_source_file = b.path("src/modules/cache.zig"), .target = target, .optimize = optimize });
    const loader = b.createModule(.{ .root_source_file = b.path("src/modules/loader.zig"), .target = target, .optimize = optimize });
    loader.addImport("kirana_lexer", modules.lexer);
    loader.addImport("kirana_parser", parser);
    loader.addImport("kirana_ast", modules.ast);
    loader.addImport("kirana_config", modules.config);
    loader.addImport("kirana_artifact", artifact);
    const linker = b.createModule(.{ .root_source_file = b.path("src/modules/linker.zig"), .target = target, .optimize = optimize });
    linker.addImport("kirana_ast", modules.ast);
    linker.addImport("kirana_loader", loader);
    return .{ .syntax = syntax, .parser = parser, .formatter = formatter, .resolver = resolver, .artifact = artifact, .cache = cache, .loader = loader, .linker = linker };
}
