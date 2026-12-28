//! Dynamic module, stdlib, dependency, and class-member IntelliSense for `kirana-lsp`.
//! Discovers real `.krn` modules across the active file's directory, `kirana.json`
//! (`src`, `.kirana/deps`, `.kirana/dev_deps`), `KIRANA_LIB_DIRS`, `KIRANA_STDLIB_DIR`,
//! and `<exe_dir>/lib` — zero hardcoded stale symbol lists.

const std = @import("std");
const builtin = @import("builtin");
const config = @import("kirana_config");
const project = @import("modules/project.zig");

pub const Context = struct {
    io: std.Io,
    environ: std.process.Environ,
};

pub const ImportContext = union(enum) {
    none,
    /// Completing a module/package path segment (e.g. `from kirana.<cursor>` or `import <cursor>`)
    module_path: struct { parent_pkg: []const u8, partial: []const u8 },
    /// Completing exported symbol names from a resolved module (e.g. `from kirana.time import <cursor>`)
    import_symbol: struct { module_path: []const u8, partial: []const u8 },
};

pub const ExportedSymbol = struct {
    name: []u8,
    signature: []u8,
    kind: u8, // LSP CompletionItemKind: 3=Function, 7=Class, 21=Constant, 2=Method
    line: usize,
    is_class: bool = false,
};

pub const ClassMember = struct {
    name: []u8,
    signature: []u8,
    class_name: []u8,
};

fn hexVal(c: u8) ?u8 {
    if (c >= '0' and c <= '9') return c - '0';
    if (c >= 'a' and c <= 'f') return c - 'a' + 10;
    if (c >= 'A' and c <= 'F') return c - 'A' + 10;
    return null;
}

/// Convert `file:///D:/path/foo.krn` or `file:///home/user/foo.krn` to a native OS path.
pub fn uriToPath(allocator: std.mem.Allocator, uri: []const u8) ?[]u8 {
    const prefix = "file://";
    if (!std.mem.startsWith(u8, uri, prefix)) return null;
    const rest = uri[prefix.len..];
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        if (rest[i] == '%' and i + 2 < rest.len) {
            if (hexVal(rest[i + 1])) |hi| {
                if (hexVal(rest[i + 2])) |lo| {
                    out.append(allocator, (hi << 4) | lo) catch return null;
                    i += 2;
                    continue;
                }
            }
        }
        out.append(allocator, rest[i]) catch return null;
    }
    const decoded = out.toOwnedSlice(allocator) catch return null;
    // On Windows `file:///C:/...` decodes to `/C:/...`; strip leading `/` before drive letter.
    if (decoded.len >= 3 and decoded[0] == '/' and std.ascii.isAlphabetic(decoded[1]) and decoded[2] == ':') {
        const trimmed = allocator.dupe(u8, decoded[1..]) catch {
            allocator.free(decoded);
            return null;
        };
        allocator.free(decoded);
        return trimmed;
    }
    return decoded;
}

/// Convert a native OS file path back into a `file://` URI for Go-to-Definition.
pub fn pathToUri(allocator: std.mem.Allocator, fs_path: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, "file://");
    if (fs_path.len >= 2 and std.ascii.isAlphabetic(fs_path[0]) and fs_path[1] == ':') {
        try out.append(allocator, '/');
    }
    for (fs_path) |ch| {
        if (ch == '\\') {
            try out.append(allocator, '/');
        } else if (ch == ' ') {
            try out.appendSlice(allocator, "%20");
        } else {
            try out.append(allocator, ch);
        }
    }
    return out.toOwnedSlice(allocator);
}

fn appendUniqueDir(allocator: std.mem.Allocator, dirs: *std.ArrayListUnmanaged([]u8), candidate: []const u8) void {
    if (candidate.len == 0) return;
    for (dirs.items) |existing| if (std.mem.eql(u8, existing, candidate)) return;
    const owned = allocator.dupe(u8, candidate) catch return;
    dirs.append(allocator, owned) catch allocator.free(owned);
}

pub fn collectSearchRoots(allocator: std.mem.Allocator, ctx: Context, doc_uri: []const u8) std.ArrayListUnmanaged([]u8) {
    var roots: std.ArrayListUnmanaged([]u8) = .empty;
    const doc_path = uriToPath(allocator, doc_uri);
    defer if (doc_path) |p| allocator.free(p);

    if (doc_path) |p| {
        if (std.fs.path.dirname(p)) |dir| appendUniqueDir(allocator, &roots, dir);
    }
    if (project.discover(allocator, ctx.io, doc_path)) |proj_val| {
        var proj = proj_val;
        defer proj.deinit();
        appendUniqueDir(allocator, &roots, proj.root_dir);
        if (proj.resolvePath(allocator, proj.src_dir)) |d| {
            defer allocator.free(d);
            appendUniqueDir(allocator, &roots, d);
        } else |_| {}
        if (proj.resolvePath(allocator, proj.deps_dir)) |d| {
            defer allocator.free(d);
            appendUniqueDir(allocator, &roots, d);
        } else |_| {}
        if (proj.resolvePath(allocator, proj.dev_deps_dir)) |d| {
            defer allocator.free(d);
            appendUniqueDir(allocator, &roots, d);
        } else |_| {}
    }
    if (ctx.environ.getAlloc(allocator, "KIRANA_LIB_DIRS")) |env_dirs| {
        defer allocator.free(env_dirs);
        const sep: u8 = if (builtin.os.tag == .windows) ';' else ':';
        var it = std.mem.splitScalar(u8, env_dirs, sep);
        while (it.next()) |seg| {
            const trimmed = std.mem.trim(u8, seg, " \t\r\n");
            if (trimmed.len > 0) appendUniqueDir(allocator, &roots, trimmed);
        }
    } else |_| {}
    if (ctx.environ.getAlloc(allocator, "KIRANA_STDLIB_DIR")) |stdlib_env| {
        defer allocator.free(stdlib_env);
        appendUniqueDir(allocator, &roots, std.mem.trim(u8, stdlib_env, " \t\r\n"));
    } else |_| {}
    if (project.discoverStdlibDir(allocator, ctx.io)) |stdlib_dir| {
        defer allocator.free(stdlib_dir);
        appendUniqueDir(allocator, &roots, stdlib_dir);
    }
    appendUniqueDir(allocator, &roots, "lib");
    return roots;
}

pub fn freeRoots(allocator: std.mem.Allocator, roots: *std.ArrayListUnmanaged([]u8)) void {
    for (roots.items) |r| allocator.free(r);
    roots.deinit(allocator);
}

/// Detect whether the cursor is inside a `from ... import ...` or `import ...` line
/// (supporting English `from`/`import`, Kanglish `inda`/`tago`, Kannada `ಇಂದ`/`ತಗೋ`).
pub fn detectImportContext(line_prefix: []const u8) ImportContext {
    const trimmed = std.mem.trimStart(u8, line_prefix, " \t");
    // English: `from <mod> import <sym>, <sym2>`
    if (std.mem.startsWith(u8, trimmed, "from ") or std.mem.startsWith(u8, trimmed, "from\t")) {
        const after_from = std.mem.trimStart(u8, trimmed[5..], " \t");
        if (std.mem.indexOf(u8, after_from, " import ")) |imp_idx| {
            const mod = std.mem.trim(u8, after_from[0..imp_idx], " \t");
            const syms_part = after_from[imp_idx + 8 ..];
            const last_sep = std.mem.lastIndexOfAny(u8, syms_part, ", \t");
            const partial = if (last_sep) |idx| syms_part[idx + 1 ..] else syms_part;
            return .{ .import_symbol = .{ .module_path = mod, .partial = partial } };
        }
        if (std.mem.endsWith(u8, after_from, " import")) {
            const mod = std.mem.trim(u8, after_from[0 .. after_from.len - 7], " \t");
            return .{ .import_symbol = .{ .module_path = mod, .partial = "" } };
        }
        return splitModulePartial(after_from);
    }
    // English: `import <mod>`
    if (std.mem.startsWith(u8, trimmed, "import ") or std.mem.startsWith(u8, trimmed, "import\t")) {
        const after_imp = std.mem.trimStart(u8, trimmed[7..], " \t");
        return splitModulePartial(after_imp);
    }
    // Kanglish: `<mod> inda <sym>` or `tago <mod>`
    if (std.mem.indexOf(u8, trimmed, " inda ")) |inda_idx| {
        const mod = std.mem.trim(u8, trimmed[0..inda_idx], " \t");
        const rest = trimmed[inda_idx + 6 ..];
        const last_sep = std.mem.lastIndexOfAny(u8, rest, ", \t");
        const partial = if (last_sep) |idx| rest[idx + 1 ..] else rest;
        return .{ .import_symbol = .{ .module_path = mod, .partial = partial } };
    }
    // Kannada Unicode: `<mod> ಇಂದ <sym>`
    if (std.mem.indexOf(u8, trimmed, " ಇಂದ ")) |inda_idx| {
        const mod = std.mem.trim(u8, trimmed[0..inda_idx], " \t");
        const rest = trimmed[inda_idx + " ಇಂದ ".len ..];
        const last_sep = std.mem.lastIndexOfAny(u8, rest, ", \t");
        const partial = if (last_sep) |idx| rest[idx + 1 ..] else rest;
        return .{ .import_symbol = .{ .module_path = mod, .partial = partial } };
    }
    return .none;
}

fn splitModulePartial(raw: []const u8) ImportContext {
    if (std.mem.lastIndexOfScalar(u8, raw, '.')) |dot| {
        return .{ .module_path = .{ .parent_pkg = raw[0..dot], .partial = raw[dot + 1 ..] } };
    }
    return .{ .module_path = .{ .parent_pkg = "", .partial = raw } };
}

/// Resolve dotted module name (e.g. `kirana.time` or `utils.math`) to an existing `.krn` path.
pub fn resolveModuleFile(allocator: std.mem.Allocator, ctx: Context, roots: []const []u8, module_name: []const u8) ?[]u8 {
    if (module_name.len == 0) return null;
    var rel: std.ArrayListUnmanaged(u8) = .empty;
    defer rel.deinit(allocator);
    for (module_name) |ch| {
        rel.append(allocator, if (ch == '.') std.fs.path.sep else ch) catch return null;
    }
    rel.appendSlice(allocator, ".krn") catch return null;
    for (roots) |root| {
        const full = std.fs.path.join(allocator, &.{ root, rel.items }) catch continue;
        if (std.Io.Dir.cwd().openFile(ctx.io, full, .{})) |f| {
            f.close(ctx.io);
            return full;
        } else |_| {
            allocator.free(full);
        }
    }
    return null;
}

/// List immediate `.krn` modules and subdirectories under `parent_pkg` across all search roots.
pub fn listChildModules(allocator: std.mem.Allocator, ctx: Context, roots: []const []u8, parent_pkg: []const u8) std.ArrayListUnmanaged([]u8) {
    var names: std.ArrayListUnmanaged([]u8) = .empty;
    var sub_rel: std.ArrayListUnmanaged(u8) = .empty;
    defer sub_rel.deinit(allocator);
    for (parent_pkg) |ch| {
        sub_rel.append(allocator, if (ch == '.') std.fs.path.sep else ch) catch return names;
    }

    for (roots) |root| {
        const target_dir = if (sub_rel.items.len == 0)
            allocator.dupe(u8, root) catch continue
        else
            std.fs.path.join(allocator, &.{ root, sub_rel.items }) catch continue;
        defer allocator.free(target_dir);

        var dir = std.Io.Dir.cwd().openDir(ctx.io, target_dir, .{ .iterate = true }) catch continue;
        defer dir.close(ctx.io);
        var it = dir.iterate();
        while (it.next(ctx.io) catch null) |entry| {
            if (entry.name.len == 0 or entry.name[0] == '.') continue;
            var mod_name: ?[]const u8 = null;
            if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".krn")) {
                mod_name = entry.name[0 .. entry.name.len - 4];
            } else if (entry.kind == .directory) {
                // Skip non-module folders like node_modules, zig-out, dist, tests
                if (!std.mem.eql(u8, entry.name, "node_modules") and !std.mem.eql(u8, entry.name, "zig-out") and !std.mem.eql(u8, entry.name, "dist")) {
                    mod_name = entry.name;
                }
            }
            if (mod_name) |m| {
                var dup = false;
                for (names.items) |existing| if (std.mem.eql(u8, existing, m)) {
                    dup = true;
                    break;
                };
                if (!dup) {
                    const owned = allocator.dupe(u8, m) catch continue;
                    names.append(allocator, owned) catch allocator.free(owned);
                }
            }
        }
    }
    return names;
}

/// Parse top-level exported `def`, `class`, and constants from a `.krn` source text.
pub fn extractModuleExports(allocator: std.mem.Allocator, source: []const u8) std.ArrayListUnmanaged(ExportedSymbol) {
    var list: std.ArrayListUnmanaged(ExportedSymbol) = .empty;
    const lang = (config.languageFromHeader(source) catch null) orelse config.default_language;
    var lines = std.mem.splitScalar(u8, source, '\n');
    var line_idx: usize = 0;
    while (lines.next()) |raw| : (line_idx += 1) {
        if (raw.len == 0 or raw[0] == ' ' or raw[0] == '\t' or raw[0] == '#' or raw[0] == '@') continue;
        const trimmed = std.mem.trimEnd(u8, raw, " \t\r");
        if (trimmed.len == 0) continue;

        var words = std.mem.tokenizeAny(u8, trimmed, " \t(:=");
        const first = words.next() orelse continue;
        if (config.keywordCanonicalFor(lang, first)) |canon| {
            if (std.mem.eql(u8, canon, "function") or std.mem.eql(u8, canon, "class")) {
                const name = words.next() orelse continue;
                if (name.len == 0 or name[0] == '_') continue; // skip internal `_helper`
                const is_cls = std.mem.eql(u8, canon, "class");
                const owned_name = allocator.dupe(u8, name) catch continue;
                const owned_sig = allocator.dupe(u8, trimmed) catch {
                    allocator.free(owned_name);
                    continue;
                };
                list.append(allocator, .{
                    .name = owned_name,
                    .signature = owned_sig,
                    .kind = if (is_cls) 7 else 3,
                    .line = line_idx,
                    .is_class = is_cls,
                }) catch {
                    allocator.free(owned_name);
                    allocator.free(owned_sig);
                };
            }
            continue;
        }
        // Top-level constant or variable (e.g. `MS_PER_DAY = 86400000`)
        if (std.mem.indexOfScalar(u8, trimmed, '=')) |eq| {
            if (eq > 0 and trimmed[eq - 1] != '!' and trimmed[eq - 1] != '<' and trimmed[eq - 1] != '>' and (eq + 1 >= trimmed.len or trimmed[eq + 1] != '=')) {
                const lhs = std.mem.trim(u8, trimmed[0..eq], " \t");
                const name_part = if (std.mem.indexOfScalar(u8, lhs, ':')) |c| std.mem.trim(u8, lhs[0..c], " \t") else lhs;
                if (name_part.len > 0 and name_part[0] != '_' and std.mem.indexOfAny(u8, name_part, " .([") == null) {
                    const owned_name = allocator.dupe(u8, name_part) catch continue;
                    const owned_sig = allocator.dupe(u8, trimmed) catch {
                        allocator.free(owned_name);
                        continue;
                    };
                    list.append(allocator, .{
                        .name = owned_name,
                        .signature = owned_sig,
                        .kind = 21,
                        .line = line_idx,
                    }) catch {
                        allocator.free(owned_name);
                        allocator.free(owned_sig);
                    };
                }
            }
        }
    }
    return list;
}

pub fn freeExports(allocator: std.mem.Allocator, list: *std.ArrayListUnmanaged(ExportedSymbol)) void {
    for (list.items) |it| {
        allocator.free(it.name);
        allocator.free(it.signature);
    }
    list.deinit(allocator);
}

/// Extract `public` class methods from source text so dot-completions (`f.`, `suite.`, `res.`)
/// suggest real class methods alongside built-in type methods.
pub fn extractPublicClassMethods(allocator: std.mem.Allocator, source: []const u8, out: *std.ArrayListUnmanaged(ClassMember)) void {
    const lang = (config.languageFromHeader(source) catch null) orelse config.default_language;
    var current_class: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |raw| {
        const trimmed = std.mem.trim(u8, raw, " \t\r");
        if (trimmed.len == 0 or trimmed[0] == '#') continue;
        const indented = raw[0] == ' ' or raw[0] == '\t';
        if (!indented) {
            current_class = null;
            var words = std.mem.tokenizeAny(u8, trimmed, " \t(:");
            const kw = words.next() orelse continue;
            if (config.keywordCanonicalFor(lang, kw)) |canon| {
                if (std.mem.eql(u8, canon, "class")) {
                    current_class = words.next();
                }
            }
            continue;
        }
        if (current_class) |cls| {
            var words = std.mem.tokenizeAny(u8, trimmed, " \t(:");
            var first = words.next() orelse continue;
            const c1 = config.keywordCanonicalFor(lang, first) orelse continue;
            if (std.mem.eql(u8, c1, "private")) continue;
            if (std.mem.eql(u8, c1, "public") or std.mem.eql(u8, c1, "protected") or std.mem.eql(u8, c1, "internal")) {
                first = words.next() orelse continue;
            }
            const c2 = config.keywordCanonicalFor(lang, first) orelse continue;
            if (!std.mem.eql(u8, c2, "function")) continue;
            const mname = words.next() orelse continue;
            if (mname.len == 0 or std.mem.eql(u8, mname, "init") or std.mem.eql(u8, mname, "enter") or std.mem.eql(u8, mname, "exit")) continue;
            const owned_name = allocator.dupe(u8, mname) catch continue;
            const owned_sig = allocator.dupe(u8, trimmed) catch {
                allocator.free(owned_name);
                continue;
            };
            const owned_cls = allocator.dupe(u8, cls) catch {
                allocator.free(owned_name);
                allocator.free(owned_sig);
                continue;
            };
            out.append(allocator, .{ .name = owned_name, .signature = owned_sig, .class_name = owned_cls }) catch {
                allocator.free(owned_name);
                allocator.free(owned_sig);
                allocator.free(owned_cls);
            };
        }
    }
}

pub fn freeClassMembers(allocator: std.mem.Allocator, list: *std.ArrayListUnmanaged(ClassMember)) void {
    for (list.items) |it| {
        allocator.free(it.name);
        allocator.free(it.signature);
        allocator.free(it.class_name);
    }
    list.deinit(allocator);
}

/// Extract dotted module names imported in `doc_text` (`from a.b import ...` or `import a.b`).
pub fn collectImportedModuleNames(allocator: std.mem.Allocator, doc_text: []const u8) std.ArrayListUnmanaged([]u8) {
    var mods: std.ArrayListUnmanaged([]u8) = .empty;
    var lines = std.mem.splitScalar(u8, doc_text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        var mod_slice: ?[]const u8 = null;
        if (std.mem.startsWith(u8, line, "from ")) {
            if (std.mem.indexOf(u8, line[5..], " import ")) |idx| {
                mod_slice = std.mem.trim(u8, line[5 .. 5 + idx], " \t");
            }
        } else if (std.mem.startsWith(u8, line, "import ")) {
            const rest = std.mem.trim(u8, line[7..], " \t");
            const end = std.mem.indexOfAny(u8, rest, " \t#") orelse rest.len;
            mod_slice = rest[0..end];
        } else if (std.mem.indexOf(u8, line, " inda ")) |idx| {
            mod_slice = std.mem.trim(u8, line[0..idx], " \t");
        } else if (std.mem.indexOf(u8, line, " ಇಂದ ")) |idx| {
            mod_slice = std.mem.trim(u8, line[0..idx], " \t");
        }
        if (mod_slice) |m| {
            if (m.len == 0) continue;
            var dup = false;
            for (mods.items) |existing| if (std.mem.eql(u8, existing, m)) {
                dup = true;
                break;
            };
            if (!dup) {
                const owned = allocator.dupe(u8, m) catch continue;
                mods.append(allocator, owned) catch allocator.free(owned);
            }
        }
    }
    return mods;
}

/// Look up an imported symbol's definition (file path, line, signature) across imported modules.
pub const ImportedDef = struct {
    file_path: []u8,
    module_name: []u8,
    signature: []u8,
    line: usize,
};

pub fn findImportedSymbol(allocator: std.mem.Allocator, ctx: Context, doc_uri: []const u8, doc_text: []const u8, symbol: []const u8) ?ImportedDef {
    var roots = collectSearchRoots(allocator, ctx, doc_uri);
    defer freeRoots(allocator, &roots);
    var mods = collectImportedModuleNames(allocator, doc_text);
    defer {
        for (mods.items) |m| allocator.free(m);
        mods.deinit(allocator);
    }
    for (mods.items) |mod_name| {
        const mod_path = resolveModuleFile(allocator, ctx, roots.items, mod_name) orelse continue;
        defer allocator.free(mod_path);
        const mod_src = std.Io.Dir.cwd().readFileAlloc(ctx.io, mod_path, allocator, .limited(2 * 1024 * 1024)) catch continue;
        defer allocator.free(mod_src);
        var exports = extractModuleExports(allocator, mod_src);
        defer freeExports(allocator, &exports);
        for (exports.items) |exp| {
            if (std.mem.eql(u8, exp.name, symbol)) {
                const fp = allocator.dupe(u8, mod_path) catch return null;
                const mn = allocator.dupe(u8, mod_name) catch {
                    allocator.free(fp);
                    return null;
                };
                const sig = allocator.dupe(u8, exp.signature) catch {
                    allocator.free(fp);
                    allocator.free(mn);
                    return null;
                };
                return .{ .file_path = fp, .module_name = mn, .signature = sig, .line = exp.line };
            }
        }
    }
    return null;
}
