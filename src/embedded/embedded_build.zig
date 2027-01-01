//! CLI build driver for `kirana build --embedded --map <board.map.json>`.
//! Emits bare-metal `.o` objects, static libraries (`.a` + `.h`), linked `.elf`
//! images, or ready-to-flash raw `.bin` / Intel `.hex` images via Zig's built-in
//! freestanding cross-compiler and `zig objcopy` with `--gc-sections` dead-stripping.

const std = @import("std");
const ast = @import("kirana_ast");
const board_map = @import("board_map.zig");
const checker = @import("embedded_checker.zig");
const zig_emit = @import("embedded_zig.zig");

pub const OutputFormat = enum {
    auto,
    obj,
    elf,
    bin,
    hex,
    static_lib,

    pub fn parse(s: []const u8) ?OutputFormat {
        if (std.mem.eql(u8, s, "obj") or std.mem.eql(u8, s, "o")) return .obj;
        if (std.mem.eql(u8, s, "elf")) return .elf;
        if (std.mem.eql(u8, s, "bin")) return .bin;
        if (std.mem.eql(u8, s, "hex") or std.mem.eql(u8, s, "ihex")) return .hex;
        if (std.mem.eql(u8, s, "static-lib") or std.mem.eql(u8, s, "lib") or std.mem.eql(u8, s, "a")) return .static_lib;
        return null;
    }
};

pub const EmbeddedBuildOptions = struct {
    map_path: []const u8,
    source_stem: []const u8,
    out_path: ?[]const u8,
    static_lib: bool = false,
    format: OutputFormat = .auto,
    target_override: ?[]const u8 = null,
    emit_zig_only: bool = false,
};

fn writeStdout(io: std.Io, comptime fmt: []const u8, args: anytype) void {
    var stdout_file = std.Io.File.stdout();
    var buf: [2048]u8 = undefined;
    var w = stdout_file.writer(io, &buf);
    w.interface.print(fmt, args) catch {};
    w.interface.flush() catch {};
}

fn resolveMapRel(allocator: std.mem.Allocator, map_dir: []const u8, raw: []const u8) ![]const u8 {
    if (raw.len == 0 or map_dir.len == 0 or std.fs.path.isAbsolute(raw)) return raw;
    return std.fs.path.join(allocator, &.{ map_dir, raw });
}

fn detectFormat(opts: EmbeddedBuildOptions, map: *const board_map.BoardMap) OutputFormat {
    if (opts.static_lib) return .static_lib;
    if (opts.format != .auto) return opts.format;
    if (opts.out_path) |p| {
        if (std.mem.endsWith(u8, p, ".bin")) return .bin;
        if (std.mem.endsWith(u8, p, ".hex") or std.mem.endsWith(u8, p, ".ihex")) return .hex;
        if (std.mem.endsWith(u8, p, ".elf")) return .elf;
        if (std.mem.endsWith(u8, p, ".a")) return .static_lib;
        if (std.mem.endsWith(u8, p, ".o")) return .obj;
    }
    return if (map.linker_script != null) .elf else .obj;
}

fn defaultExt(fmt: OutputFormat) []const u8 {
    return switch (fmt) {
        .static_lib => ".a",
        .elf => ".elf",
        .bin => ".bin",
        .hex => ".hex",
        .obj, .auto => ".o",
    };
}

fn appendCSources(
    allocator: std.mem.Allocator,
    argv: *std.ArrayListUnmanaged([]const u8),
    map_dir: []const u8,
    map: *const board_map.BoardMap,
    include_startup: bool,
) !void {
    const total = map.c_sources.len + (if (include_startup) map.startup_sources.len else 0);
    if (total == 0) return;
    try argv.appendSlice(allocator, &.{ "-cflags", "-ffunction-sections", "-fdata-sections", "-Os" });
    for (map.c_flags) |fl| try argv.append(allocator, fl);
    try argv.append(allocator, "--");
    if (include_startup) {
        for (map.startup_sources) |src| try argv.append(allocator, try resolveMapRel(allocator, map_dir, src));
    }
    for (map.c_sources) |src| try argv.append(allocator, try resolveMapRel(allocator, map_dir, src));
}

pub fn run(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ, module: *const ast.Module, opts: EmbeddedBuildOptions) !void {
    const map_bytes = std.Io.Dir.cwd().readFileAlloc(io, opts.map_path, allocator, .limited(2 * 1024 * 1024)) catch |err| {
        std.debug.print("Embedded build error: failed to read board map '{s}': {s}\n", .{ opts.map_path, @errorName(err) });
        std.process.exit(1);
    };
    defer allocator.free(map_bytes);

    var map_diag = board_map.BoardMapDiag{};
    var map = board_map.parseJson(allocator, map_bytes, &map_diag) catch |err| {
        std.debug.print("Embedded board map error ({s}): {s} ({s})\n", .{ opts.map_path, map_diag.message, @errorName(err) });
        std.process.exit(1);
    };
    defer map.deinit();

    var chk_diag = checker.CheckDiag{};
    var chk_res = checker.check(allocator, module, &map, &chk_diag) catch {
        if (chk_diag.line > 0) {
            std.debug.print("Embedded subset error (line {d}): {s}\n", .{ chk_diag.line, chk_diag.message });
        } else {
            std.debug.print("Embedded subset error: {s}\n", .{chk_diag.message});
        }
        if (chk_diag.hint.len > 0) std.debug.print("  hint: {s}\n", .{chk_diag.hint});
        std.process.exit(1);
    };
    defer chk_res.deinit(allocator);

    var emit_diag = zig_emit.EmitDiag{};
    const zig_src = zig_emit.emitZig(allocator, module, &map, &chk_res, &emit_diag) catch |err| {
        if (emit_diag.line > 0) {
            std.debug.print("Embedded codegen error (line {d}): {s}\n", .{ emit_diag.line, emit_diag.message });
        } else {
            std.debug.print("Embedded codegen error: {s} ({s})\n", .{ emit_diag.message, @errorName(err) });
        }
        std.process.exit(1);
    };
    defer allocator.free(zig_src);

    const fmt = detectFormat(opts, &map);
    const needs_link = (fmt == .elf or fmt == .bin or fmt == .hex);
    if (needs_link and map.linker_script == null) {
        std.debug.print("Embedded build error: '{s}' firmware output requires 'linker_script' in '{s}' (or build a relocatable .o / --static-lib .a)\n", .{ @tagName(fmt), opts.map_path });
        std.process.exit(1);
    }

    const target_str = opts.target_override orelse map.target;
    const final_out = opts.out_path orelse try std.fmt.allocPrint(allocator, "{s}{s}", .{ opts.source_stem, defaultExt(fmt) });
    if (std.fs.path.dirname(final_out)) |parent| {
        if (parent.len > 0) try std.Io.Dir.cwd().createDirPath(io, parent);
    }

    if (opts.emit_zig_only) {
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = final_out, .data = zig_src });
        writeStdout(io, "Emitted freestanding embedded Zig: {s}\n", .{final_out});
        return;
    }

    const nonce: u64 = @bitCast(@as(i64, @truncate(std.Io.Clock.now(.awake, io).nanoseconds)));
    const tmp_root = environ.getAlloc(allocator, "TEMP") catch
        (environ.getAlloc(allocator, "TMPDIR") catch
            (environ.getAlloc(allocator, "TMP") catch "."));
    const tmp_dir = try std.fs.path.join(allocator, &.{ tmp_root, try std.fmt.allocPrint(allocator, "kirana_emb_{x}", .{nonce}) });
    try std.Io.Dir.cwd().createDirPath(io, tmp_dir);
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};

    const tmp_zig = try std.fs.path.join(allocator, &.{ tmp_dir, try std.fmt.allocPrint(allocator, "{s}.embedded.zig", .{opts.source_stem}) });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_zig, .data = zig_src });

    const map_dir = std.fs.path.dirname(opts.map_path) orelse "";
    const opt_flag: []const u8 = if (map.optimize == .ReleaseFast) "-OReleaseFast" else "-OReleaseSmall";
    const zig_out = if (fmt == .bin or fmt == .hex)
        try std.fs.path.join(allocator, &.{ tmp_dir, try std.fmt.allocPrint(allocator, "{s}.elf", .{opts.source_stem}) })
    else
        final_out;
    const emit_arg = try std.fmt.allocPrint(allocator, "-femit-bin={s}", .{zig_out});

    var argv: std.ArrayListUnmanaged([]const u8) = .empty;
    defer argv.deinit(allocator);
    try argv.append(allocator, "zig");
    if (fmt == .static_lib) {
        try argv.appendSlice(allocator, &.{ "build-lib", "-static" });
    } else if (needs_link) {
        try argv.appendSlice(allocator, &.{ "build-exe", "--gc-sections" });
    } else {
        try argv.append(allocator, "build-obj");
    }
    try argv.appendSlice(allocator, &.{ opt_flag, "-fstrip", "-fsingle-threaded", "-ffunction-sections", "-fdata-sections", "-target", target_str });
    if (map.cpu.len > 0) {
        try argv.append(allocator, try std.fmt.allocPrint(allocator, "-mcpu={s}", .{map.cpu}));
    }
    if (needs_link) {
        if (map.linker_script) |ls| {
            try argv.appendSlice(allocator, &.{ "-T", try resolveMapRel(allocator, map_dir, ls) });
        }
        if (map.entry_symbol) |es| {
            try argv.append(allocator, try std.fmt.allocPrint(allocator, "-fentry={s}", .{es}));
        }
    }
    for (map.c_includes) |inc| try argv.appendSlice(allocator, &.{ "-I", try resolveMapRel(allocator, map_dir, inc) });
    for (map.c_lib_dirs) |ld| try argv.appendSlice(allocator, &.{ "-L", try resolveMapRel(allocator, map_dir, ld) });
    for (map.c_libs) |cl| try argv.append(allocator, try std.fmt.allocPrint(allocator, "-l{s}", .{cl}));
    try argv.appendSlice(allocator, &.{ emit_arg, tmp_zig });
    try appendCSources(allocator, &argv, map_dir, &map, needs_link);

    var child = try std.process.spawn(io, .{ .argv = argv.items });
    const term = try child.wait(io);
    if (term != .exited or term.exited != 0) {
        std.debug.print("Embedded native compilation failed for target '{s}'\n", .{target_str});
        std.process.exit(1);
    }

    if (fmt == .bin or fmt == .hex) {
        const obj_fmt: []const u8 = if (fmt == .bin) "binary" else "hex";
        var oc_argv = [_][]const u8{ "zig", "objcopy", "-O", obj_fmt, zig_out, final_out };
        var oc_child = try std.process.spawn(io, .{ .argv = &oc_argv });
        const oc_term = try oc_child.wait(io);
        if (oc_term != .exited or oc_term.exited != 0) {
            std.debug.print("Embedded objcopy ({s}) failed for '{s}'\n", .{ obj_fmt, final_out });
            std.process.exit(1);
        }
        writeStdout(io, "Built embedded firmware ({s}): {s} (target={s})\n", .{ @tagName(fmt), final_out, target_str });
        return;
    }

    if (fmt == .static_lib) {
        const hdr_stem = std.fs.path.stem(final_out);
        const hdr_name = try std.fmt.allocPrint(allocator, "{s}.h", .{hdr_stem});
        const hdr_path = if (std.fs.path.dirname(final_out)) |dir|
            try std.fs.path.join(allocator, &.{ dir, hdr_name })
        else
            hdr_name;
        const hdr_src = try zig_emit.emitCHeader(allocator, module, &map, hdr_stem);
        defer allocator.free(hdr_src);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = hdr_path, .data = hdr_src });
        writeStdout(io, "Built embedded static library: {s} + {s} (target={s})\n", .{ final_out, hdr_path, target_str });
    } else if (fmt == .elf) {
        writeStdout(io, "Built embedded firmware (elf): {s} (target={s})\n", .{ final_out, target_str });
    } else {
        writeStdout(io, "Built embedded bare-metal artifact: {s} (target={s})\n", .{ final_out, target_str });
    }
}
