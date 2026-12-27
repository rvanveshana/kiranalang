//! Lean `kirana.json` project manifest loader and environment path resolver.
//! Keeps the compiler decoupled from package management while honoring
//! customizable project directories (`src`, `deps`, `devDeps`, `tests`, `out`).

const std = @import("std");
const config = @import("kirana_config");

pub const ProjectConfig = struct {
    allocator: std.mem.Allocator,
    root_dir: []u8,
    entry: ?[]u8 = null,
    language: ?config.SourceLanguage = null,
    src_dir: []u8,
    deps_dir: []u8,
    dev_deps_dir: []u8,
    tests_dir: []u8,
    out_dir: []u8,

    pub fn deinit(self: *ProjectConfig) void {
        self.allocator.free(self.root_dir);
        if (self.entry) |e| self.allocator.free(e);
        self.allocator.free(self.src_dir);
        self.allocator.free(self.deps_dir);
        self.allocator.free(self.dev_deps_dir);
        self.allocator.free(self.tests_dir);
        self.allocator.free(self.out_dir);
    }

    pub fn resolvePath(self: *const ProjectConfig, allocator: std.mem.Allocator, rel: []const u8) ![]u8 {
        if (std.fs.path.isAbsolute(rel) or self.root_dir.len == 0 or std.mem.eql(u8, self.root_dir, ".")) {
            return allocator.dupe(u8, rel);
        }
        return std.fs.path.join(allocator, &.{ self.root_dir, rel });
    }
};

fn getStringField(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const val = obj.get(key) orelse return null;
    return switch (val) {
        .string => |s| if (s.len > 0) s else null,
        else => null,
    };
}

pub fn parseManifest(allocator: std.mem.Allocator, root_dir: []const u8, json_text: []const u8) !ProjectConfig {
    var parsed = try std.json.parseFromSlice(std.json.Value, allocator, json_text, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidManifest;
    const root = parsed.value.object;

    var entry: ?[]u8 = null;
    errdefer if (entry) |e| allocator.free(e);
    if (getStringField(root, "entry")) |e| {
        entry = try allocator.dupe(u8, e);
    }

    var language: ?config.SourceLanguage = null;
    if (getStringField(root, "language")) |lang_str| {
        if (std.mem.eql(u8, lang_str, "en")) {
            language = .en;
        } else if (std.mem.eql(u8, lang_str, "kn")) {
            language = .kn;
        } else if (std.mem.eql(u8, lang_str, "knu")) {
            language = .knu;
        }
    }

    var src_rel: []const u8 = "src";
    var deps_rel: []const u8 = ".kirana/deps";
    var dev_deps_rel: []const u8 = ".kirana/dev_deps";
    var tests_rel: []const u8 = "tests";
    var out_rel: []const u8 = "dist";

    if (root.get("paths")) |paths_val| {
        if (paths_val == .object) {
            const p = paths_val.object;
            if (getStringField(p, "src")) |v| src_rel = v;
            if (getStringField(p, "deps")) |v| deps_rel = v;
            if (getStringField(p, "devDeps")) |v| dev_deps_rel = v;
            if (getStringField(p, "tests")) |v| tests_rel = v;
            if (getStringField(p, "out")) |v| out_rel = v;
        }
    }

    const owned_root = try allocator.dupe(u8, root_dir);
    errdefer allocator.free(owned_root);
    const owned_src = try allocator.dupe(u8, src_rel);
    errdefer allocator.free(owned_src);
    const owned_deps = try allocator.dupe(u8, deps_rel);
    errdefer allocator.free(owned_deps);
    const owned_dev_deps = try allocator.dupe(u8, dev_deps_rel);
    errdefer allocator.free(owned_dev_deps);
    const owned_tests = try allocator.dupe(u8, tests_rel);
    errdefer allocator.free(owned_tests);
    const owned_out = try allocator.dupe(u8, out_rel);
    errdefer allocator.free(owned_out);

    return .{
        .allocator = allocator,
        .root_dir = owned_root,
        .entry = entry,
        .language = language,
        .src_dir = owned_src,
        .deps_dir = owned_deps,
        .dev_deps_dir = owned_dev_deps,
        .tests_dir = owned_tests,
        .out_dir = owned_out,
    };
}

/// Walks upward from `start_dir` (up to 16 parent levels) to find `kirana.json`.
pub fn discover(allocator: std.mem.Allocator, io: std.Io, start_path: ?[]const u8) ?ProjectConfig {
    var dir_buf: []const u8 = ".";
    if (start_path) |p| {
        dir_buf = std.fs.path.dirname(p) orelse ".";
    }
    var current = allocator.dupe(u8, dir_buf) catch return null;
    defer allocator.free(current);

    var depth: usize = 0;
    while (depth < 16) : (depth += 1) {
        const candidate = if (std.mem.eql(u8, current, "."))
            allocator.dupe(u8, "kirana.json") catch return null
        else
            std.fs.path.join(allocator, &.{ current, "kirana.json" }) catch return null;
        defer allocator.free(candidate);

        if (std.Io.Dir.cwd().readFileAlloc(io, candidate, allocator, .limited(256 * 1024))) |text| {
            defer allocator.free(text);
            return parseManifest(allocator, current, text) catch null;
        } else |_| {}

        const parent = std.fs.path.dirname(current) orelse break;
        if (std.mem.eql(u8, parent, current)) break;
        const next = allocator.dupe(u8, parent) catch break;
        allocator.free(current);
        current = next;
    }
    return null;
}

/// Resolves `<exe_dir>/lib` (or `<exe_dir>/../../lib` for dev builds) so
/// `kirana` locates its official standard library without requiring env vars.
pub fn discoverStdlibDir(allocator: std.mem.Allocator, io: std.Io) ?[]u8 {
    var exe_buf: [std.fs.max_path_bytes]u8 = undefined;
    const exe_len = std.process.executablePath(io, &exe_buf) catch return null;
    const exe_dir = std.fs.path.dirname(exe_buf[0..exe_len]) orelse return null;

    // 1. Release layout: <exe_dir>/lib/kirana/math.krn
    const rel_lib = std.fs.path.join(allocator, &.{ exe_dir, "lib" }) catch return null;
    const rel_probe = std.fs.path.join(allocator, &.{ rel_lib, "kirana", "math.krn" }) catch {
        allocator.free(rel_lib);
        return null;
    };
    defer allocator.free(rel_probe);
    if (std.Io.Dir.cwd().openFile(io, rel_probe, .{})) |f| {
        f.close(io);
        return rel_lib;
    } else |_| {
        allocator.free(rel_lib);
    }

    // 2. Dev build layout: <repo>/zig-out/bin/kirana -> <repo>/lib
    const parent1 = std.fs.path.dirname(exe_dir) orelse return null;
    const parent2 = std.fs.path.dirname(parent1) orelse return null;
    const dev_lib = std.fs.path.join(allocator, &.{ parent2, "lib" }) catch return null;
    const dev_probe = std.fs.path.join(allocator, &.{ dev_lib, "kirana", "math.krn" }) catch {
        allocator.free(dev_lib);
        return null;
    };
    defer allocator.free(dev_probe);
    if (std.Io.Dir.cwd().openFile(io, dev_probe, .{})) |f| {
        f.close(io);
        return dev_lib;
    } else |_| {
        allocator.free(dev_lib);
    }
    return null;
}

test "parseManifest reads custom paths, entry, language, dependencies and devDependencies" {
    const sample =
        \\{
        \\  "name": "demo-app",
        \\  "version": "1.0.0",
        \\  "language": "kn",
        \\  "entry": "app/main.krn",
        \\  "paths": {
        \\    "src": "app",
        \\    "deps": "vendor/deps",
        \\    "devDeps": "vendor/dev",
        \\    "tests": "spec",
        \\    "out": "build"
        \\  },
        \\  "dependencies": { "csv": "1.0.0" },
        \\  "devDependencies": { "mock": "0.2.0" }
        \\}
    ;
    var cfg = try parseManifest(std.testing.allocator, "/workspace/demo", sample);
    defer cfg.deinit();
    try std.testing.expectEqualStrings("app/main.krn", cfg.entry.?);
    try std.testing.expectEqual(config.SourceLanguage.kn, cfg.language.?);
    try std.testing.expectEqualStrings("app", cfg.src_dir);
    try std.testing.expectEqualStrings("vendor/deps", cfg.deps_dir);
    try std.testing.expectEqualStrings("vendor/dev", cfg.dev_deps_dir);
    try std.testing.expectEqualStrings("spec", cfg.tests_dir);
    try std.testing.expectEqualStrings("build", cfg.out_dir);
}
