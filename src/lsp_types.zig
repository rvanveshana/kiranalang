//! Type-aware receiver inference and class/enum/module member extraction for `kirana-lsp`.

const std = @import("std");
const config = @import("kirana_config");
const builtin_methods = @import("kirana_compiler").builtin_methods;
const Owner = builtin_methods.Owner;

pub const Member = struct {
    name: []u8,
    signature: []u8,
    class_name: []u8,
    is_field: bool = false,
    is_private: bool = false,
    is_dunder: bool = false,
};

pub const ClassInfo = struct {
    name: []u8,
    base: ?[]u8 = null,
};

pub const Receiver = union(enum) {
    class_instance: struct { class_name: []u8, allow_private: bool },
    builtin_type: u8,
    module_ns: []u8,
    enum_type: []u8,
    unknown,

    pub fn deinit(self: Receiver, allocator: std.mem.Allocator) void {
        switch (self) {
            .class_instance => |ci| allocator.free(ci.class_name),
            .module_ns => |m| allocator.free(m),
            .enum_type => |e| allocator.free(e),
            else => {},
        }
    }
};

pub fn freeMembers(allocator: std.mem.Allocator, list: *std.ArrayListUnmanaged(Member)) void {
    for (list.items) |m| {
        allocator.free(m.name);
        allocator.free(m.signature);
        allocator.free(m.class_name);
    }
    list.deinit(allocator);
}

pub fn freeClasses(allocator: std.mem.Allocator, list: *std.ArrayListUnmanaged(ClassInfo)) void {
    for (list.items) |c| {
        allocator.free(c.name);
        if (c.base) |b| allocator.free(b);
    }
    list.deinit(allocator);
}

pub fn extractClassesAndMembers(
    allocator: std.mem.Allocator,
    source: []const u8,
    classes: *std.ArrayListUnmanaged(ClassInfo),
    members: *std.ArrayListUnmanaged(Member),
) void {
    const lang = (config.languageFromHeader(source) catch null) orelse config.default_language;
    var current_class: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |raw| {
        const trimmed = std.mem.trim(u8, raw, " \t\r");
        if (trimmed.len == 0 or trimmed[0] == '#' or trimmed[0] == '@') continue;
        const indented = raw[0] == ' ' or raw[0] == '\t';
        if (!indented) {
            current_class = null;
            var words = std.mem.tokenizeAny(u8, trimmed, " \t(:");
            const kw = words.next() orelse continue;
            if (config.keywordCanonicalFor(lang, kw)) |canon| {
                if (std.mem.eql(u8, canon, "class")) {
                    const cname = words.next() orelse continue;
                    current_class = cname;
                    var base_name: ?[]const u8 = null;
                    if (std.mem.indexOfScalar(u8, trimmed, '(')) |lp| {
                        if (std.mem.indexOfScalarPos(u8, trimmed, lp + 1, ')')) |rp| {
                            const inner = std.mem.trim(u8, trimmed[lp + 1 .. rp], " \t");
                            if (inner.len > 0) base_name = inner;
                        }
                    }
                    const owned_cls = allocator.dupe(u8, cname) catch continue;
                    const owned_base = if (base_name) |b| allocator.dupe(u8, b) catch null else null;
                    classes.append(allocator, .{ .name = owned_cls, .base = owned_base }) catch {
                        allocator.free(owned_cls);
                        if (owned_base) |b| allocator.free(b);
                    };
                }
            }
            continue;
        }
        const cls = current_class orelse continue;
        // 1. Method declaration (`def foo(...)` / `kriya foo(...)` / `ಕ್ರಿಯೆ foo(...)`)
        var words = std.mem.tokenizeAny(u8, trimmed, " \t(:");
        const first = words.next() orelse continue;
        if (config.keywordCanonicalFor(lang, first)) |canon| {
            if (std.mem.eql(u8, canon, "function")) {
                const mname = words.next() orelse continue;
                const sig_start = std.mem.indexOf(u8, trimmed, mname) orelse 0;
                const clean_sig = std.mem.trimEnd(u8, trimmed[sig_start..], ":");
                appendUniqueMember(allocator, members, cls, mname, clean_sig, false);
                continue;
            }
        }
        // 2. Instance field assignment (`self.value = ...` / `tanna.value = ...` / `ತನ್ನ.value = ...`)
        if (std.mem.indexOfScalar(u8, trimmed, '.')) |dot| {
            const recv = std.mem.trim(u8, trimmed[0..dot], " \t");
            if (config.isReceiverName(recv)) {
                const rest = trimmed[dot + 1 ..];
                if (std.mem.indexOfScalar(u8, rest, '=')) |eq| {
                    if (eq > 0 and rest[eq - 1] != '!' and rest[eq - 1] != '<' and rest[eq - 1] != '>' and (eq + 1 >= rest.len or rest[eq + 1] != '=')) {
                        const lhs = std.mem.trim(u8, rest[0..eq], " \t+-*/%&|^");
                        const fname = if (std.mem.indexOfScalar(u8, lhs, ':')) |c| std.mem.trim(u8, lhs[0..c], " \t") else lhs;
                        if (fname.len > 0 and std.mem.indexOfAny(u8, fname, " \t.([") == null) {
                            appendUniqueMember(allocator, members, cls, fname, fname, true);
                        }
                    }
                }
            }
        }
    }
}

fn appendUniqueMember(
    allocator: std.mem.Allocator,
    members: *std.ArrayListUnmanaged(Member),
    cls: []const u8,
    name: []const u8,
    sig: []const u8,
    is_field: bool,
) void {
    for (members.items) |m| {
        if (std.mem.eql(u8, m.class_name, cls) and std.mem.eql(u8, m.name, name)) return;
    }
    const owned_name = allocator.dupe(u8, name) catch return;
    const owned_sig = allocator.dupe(u8, sig) catch {
        allocator.free(owned_name);
        return;
    };
    const owned_cls = allocator.dupe(u8, cls) catch {
        allocator.free(owned_name);
        allocator.free(owned_sig);
        return;
    };
    members.append(allocator, .{
        .name = owned_name,
        .signature = owned_sig,
        .class_name = owned_cls,
        .is_field = is_field,
        .is_private = config.isPrivateName(name),
        .is_dunder = config.isDunderName(name),
    }) catch {
        allocator.free(owned_name);
        allocator.free(owned_sig);
        allocator.free(owned_cls);
    };
}

pub fn extractEnumVariants(allocator: std.mem.Allocator, source: []const u8, enum_name: []const u8, out: *std.ArrayListUnmanaged([]u8)) void {
    var in_enum = false;
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |raw| {
        const trimmed = std.mem.trim(u8, raw, " \t\r");
        if (trimmed.len == 0 or trimmed[0] == '#') continue;
        const indented = raw[0] == ' ' or raw[0] == '\t';
        if (!indented) {
            in_enum = false;
            if (std.mem.startsWith(u8, trimmed, "enum ")) {
                const rest = std.mem.trim(u8, trimmed[5..], " \t:");
                if (std.mem.eql(u8, rest, enum_name)) in_enum = true;
            }
            continue;
        }
        if (in_enum) {
            var words = std.mem.tokenizeAny(u8, trimmed, " \t=");
            if (words.next()) |vname| {
                const owned = allocator.dupe(u8, vname) catch continue;
                out.append(allocator, owned) catch allocator.free(owned);
            }
        }
    }
}

pub fn hasEnum(source: []const u8, name: []const u8) bool {
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |raw| {
        if (raw.len > 0 and (raw[0] == ' ' or raw[0] == '\t')) continue;
        const trimmed = std.mem.trim(u8, raw, " \t\r");
        if (std.mem.startsWith(u8, trimmed, "enum ")) {
            const rest = std.mem.trim(u8, trimmed[5..], " \t:");
            if (std.mem.eql(u8, rest, name)) return true;
        }
    }
    return false;
}

pub fn findModuleAlias(allocator: std.mem.Allocator, source: []const u8, lang: config.SourceLanguage, alias: []const u8) ?[]u8 {
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const first = words.next() orelse continue;
        const c1 = config.keywordCanonicalFor(lang, first) orelse continue;
        if (!std.mem.eql(u8, c1, "import")) continue;
        const mod = words.next() orelse continue;
        if (words.next()) |kw_as| {
            if (config.keywordCanonicalFor(lang, kw_as)) |ca| {
                if (std.mem.eql(u8, ca, "as")) {
                    if (words.next()) |a| {
                        if (std.mem.eql(u8, a, alias)) return allocator.dupe(u8, mod) catch null;
                    }
                }
            }
        } else {
            const tail = if (std.mem.lastIndexOfScalar(u8, mod, '.')) |d| mod[d + 1 ..] else mod;
            if (std.mem.eql(u8, tail, alias)) return allocator.dupe(u8, mod) catch null;
        }
    }
    return null;
}

/// Detect whether the cursor is typing a dunder method header inside a class (`    def __`).
pub fn isDunderDefContext(line_prefix: []const u8, lang: config.SourceLanguage) bool {
    if (line_prefix.len == 0 or (line_prefix[0] != ' ' and line_prefix[0] != '\t')) return false;
    const trimmed = std.mem.trimStart(u8, line_prefix, " \t");
    var words = std.mem.tokenizeAny(u8, trimmed, " \t");
    const kw = words.next() orelse return false;
    const canon = config.keywordCanonicalFor(lang, kw) orelse return false;
    if (!std.mem.eql(u8, canon, "function")) return false;
    const partial = words.next() orelse return false;
    return std.mem.startsWith(u8, partial, "__");
}

pub const dunder_hooks = [_][2][]const u8{
    .{ "__init__", "def __init__(...): — class constructor" },
    .{ "__str__", "def __str__() -> str: — string representation for print(), str(), f-strings" },
    .{ "__enter__", "def __enter__(): — context manager entry (`with obj as x:`)" },
    .{ "__exit__", "def __exit__(): — context manager cleanup on exiting `with`" },
};

fn isIdentByte(b: u8) bool {
    return std.ascii.isAlphanumeric(b) or b == '_' or b >= 0x80;
}

/// Extract the token immediately before `.` on `line_prefix` (e.g. `a` in `a.inc`, `"hi"` in `"hi".`).
pub fn receiverBeforeDot(line_prefix: []const u8) ?[]const u8 {
    var pos = line_prefix.len;
    while (pos > 0 and isIdentByte(line_prefix[pos - 1])) : (pos -= 1) {}
    if (pos == 0 or line_prefix[pos - 1] != '.') return null;
    const dot_end = pos - 1;
    if (dot_end == 0) return null;
    const last = line_prefix[dot_end - 1];
    if (last == '"' or last == '\'') return "\"\"";
    if (last == ']') return "[]";
    if (last == '}') return "{}";
    if (last == ')') return "()";
    var start = dot_end;
    while (start > 0 and isIdentByte(line_prefix[start - 1])) : (start -= 1) {}
    if (start == dot_end) return null;
    return line_prefix[start..dot_end];
}

pub fn builtinOwnerFromTypeName(raw: []const u8) ?u8 {
    const trimmed = std.mem.trim(u8, raw, " \t?");
    const base = if (std.mem.indexOfScalar(u8, trimmed, '[')) |lb| trimmed[0..lb] else trimmed;
    if (std.mem.eql(u8, base, "dict") or std.mem.eql(u8, base, "map")) return Owner.dict;
    const tag = config.resolveTypeTag(base) orelse return null;
    return switch (tag) {
        .string => Owner.str,
        .list => Owner.list,
        .tuple => Owner.tuple,
        .set => Owner.set,
        else => null,
    };
}

fn findEnclosingClass(source: []const u8, lang: config.SourceLanguage, cursor_line: usize) ?ClassInfo {
    var current: ?[]const u8 = null;
    var current_base: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, source, '\n');
    var ln: usize = 0;
    while (lines.next()) |raw| : (ln += 1) {
        if (ln > cursor_line) break;
        const trimmed = std.mem.trim(u8, raw, " \t\r");
        if (trimmed.len == 0 or trimmed[0] == '#' or trimmed[0] == '@') continue;
        if (raw[0] != ' ' and raw[0] != '\t') {
            current = null;
            current_base = null;
            var words = std.mem.tokenizeAny(u8, trimmed, " \t(:");
            const kw = words.next() orelse continue;
            if (config.keywordCanonicalFor(lang, kw)) |canon| {
                if (std.mem.eql(u8, canon, "class")) {
                    current = words.next();
                    if (std.mem.indexOfScalar(u8, trimmed, '(')) |lp| {
                        if (std.mem.indexOfScalarPos(u8, trimmed, lp + 1, ')')) |rp| {
                            const inner = std.mem.trim(u8, trimmed[lp + 1 .. rp], " \t");
                            if (inner.len > 0) current_base = inner;
                        }
                    }
                }
            }
        }
    }
    const name = current orelse return null;
    return .{ .name = @constCast(name), .base = if (current_base) |b| @constCast(b) else null };
}

fn hasClassNamed(classes: []const ClassInfo, name: []const u8) bool {
    for (classes) |c| if (std.mem.eql(u8, c.name, name)) return true;
    return false;
}

pub fn inferReceiver(
    allocator: std.mem.Allocator,
    source: []const u8,
    lang: config.SourceLanguage,
    cursor_line: usize,
    line_prefix: []const u8,
    classes: []const ClassInfo,
) Receiver {
    const recv = receiverBeforeDot(line_prefix) orelse return .unknown;
    if (std.mem.eql(u8, recv, "\"\"")) return .{ .builtin_type = Owner.str };
    if (std.mem.eql(u8, recv, "[]")) return .{ .builtin_type = Owner.list };
    if (std.mem.eql(u8, recv, "{}")) return .{ .builtin_type = Owner.dict };
    if (std.mem.eql(u8, recv, "()")) return .unknown;

    if (config.isReceiverName(recv)) {
        if (findEnclosingClass(source, lang, cursor_line)) |enc| {
            const owned = allocator.dupe(u8, enc.name) catch return .unknown;
            return .{ .class_instance = .{ .class_name = owned, .allow_private = true } };
        }
        return .unknown;
    }
    if (config.isSuperName(recv)) {
        if (findEnclosingClass(source, lang, cursor_line)) |enc| {
            if (enc.base) |b| {
                const owned = allocator.dupe(u8, b) catch return .unknown;
                return .{ .class_instance = .{ .class_name = owned, .allow_private = true } };
            }
        }
        return .unknown;
    }
    if (hasEnum(source, recv)) {
        const owned = allocator.dupe(u8, recv) catch return .unknown;
        return .{ .enum_type = owned };
    }
    if (findModuleAlias(allocator, source, lang, recv)) |mod| {
        return .{ .module_ns = mod };
    }

    // Scan lines up to cursor_line for type annotations (`recv: Type`), parameter annotations, or assignments (`recv = ...`).
    var inferred: Receiver = .unknown;
    var lines = std.mem.splitScalar(u8, source, '\n');
    var ln: usize = 0;
    while (lines.next()) |raw| : (ln += 1) {
        if (ln > cursor_line) break;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;

        // Check `with open(...) as recv:`
        if (std.mem.indexOf(u8, line, " as ")) |as_idx| {
            const target = std.mem.trim(u8, line[as_idx + 4 ..], " \t:");
            if (std.mem.eql(u8, target, recv)) {
                if (std.mem.indexOf(u8, line, "open(") != null) {
                    inferred.deinit(allocator);
                    if (allocator.dupe(u8, "File")) |fnm| inferred = .{ .class_instance = .{ .class_name = fnm, .allow_private = false } } else |_| {}
                } else if (std.mem.indexOfScalar(u8, line, '(')) |lp| {
                    const before = std.mem.trim(u8, line[0..lp], " \t");
                    const sp = if (std.mem.lastIndexOfAny(u8, before, " \t")) |i| before[i + 1 ..] else before;
                    if (hasClassNamed(classes, sp)) {
                        inferred.deinit(allocator);
                        if (allocator.dupe(u8, sp)) |cn| inferred = .{ .class_instance = .{ .class_name = cn, .allow_private = false } } else |_| {}
                    }
                }
            }
        }

        // Check parameter annotation `(..., recv: Type, ...)`
        if (std.mem.indexOfScalar(u8, line, '(')) |lp| {
            if (std.mem.indexOfScalarPos(u8, line, lp + 1, ')')) |rp| {
                var params = std.mem.splitScalar(u8, line[lp + 1 .. rp], ',');
                while (params.next()) |p| {
                    if (std.mem.indexOfScalar(u8, p, ':')) |col| {
                        const pname = std.mem.trim(u8, p[0..col], " \t*");
                        if (std.mem.eql(u8, pname, recv)) {
                            const ptype = std.mem.trim(u8, p[col + 1 ..], " \t");
                            const clean_t = if (std.mem.indexOfScalar(u8, ptype, '=')) |eq| std.mem.trim(u8, ptype[0..eq], " \t") else ptype;
                            if (resolveTypeExpr(allocator, clean_t, classes)) |r| {
                                inferred.deinit(allocator);
                                inferred = r;
                            }
                        }
                    }
                }
            }
        }

        // Check assignment `recv = rhs` or `recv: Type = rhs`
        if (std.mem.indexOfScalar(u8, line, '=')) |eq| {
            if (eq > 0 and line[eq - 1] != '!' and line[eq - 1] != '<' and line[eq - 1] != '>' and (eq + 1 >= line.len or line[eq + 1] != '=')) {
                const lhs = std.mem.trim(u8, line[0..eq], " \t");
                const rhs = std.mem.trim(u8, line[eq + 1 ..], " \t");
                var var_name = lhs;
                var ann: ?[]const u8 = null;
                if (std.mem.indexOfScalar(u8, lhs, ':')) |col| {
                    var_name = std.mem.trim(u8, lhs[0..col], " \t");
                    ann = std.mem.trim(u8, lhs[col + 1 ..], " \t");
                }
                if (std.mem.eql(u8, var_name, recv)) {
                    if (ann) |a| {
                        if (resolveTypeExpr(allocator, a, classes)) |r| {
                            inferred.deinit(allocator);
                            inferred = r;
                            continue;
                        }
                    }
                    if (inferFromRhs(allocator, rhs, classes)) |r| {
                        inferred.deinit(allocator);
                        inferred = r;
                    }
                }
            }
        }
    }
    return inferred;
}

fn resolveTypeExpr(allocator: std.mem.Allocator, type_name: []const u8, classes: []const ClassInfo) ?Receiver {
    if (builtinOwnerFromTypeName(type_name)) |mask| return .{ .builtin_type = mask };
    const clean = std.mem.trim(u8, type_name, " \t?");
    if (hasClassNamed(classes, clean)) {
        const owned = allocator.dupe(u8, clean) catch return null;
        return .{ .class_instance = .{ .class_name = owned, .allow_private = false } };
    }
    return null;
}

fn inferFromRhs(allocator: std.mem.Allocator, rhs: []const u8, classes: []const ClassInfo) ?Receiver {
    if (rhs.len == 0) return null;
    if (rhs[0] == '"' or rhs[0] == '\'' or (rhs.len >= 2 and (rhs[0] == 'f' or rhs[0] == 'r') and (rhs[1] == '"' or rhs[1] == '\''))) {
        return .{ .builtin_type = Owner.str };
    }
    if (rhs[0] == '[') return .{ .builtin_type = Owner.list };
    if (rhs[0] == '{') {
        if (std.mem.indexOfScalar(u8, rhs, ':') != null or std.mem.eql(u8, rhs, "{}")) return .{ .builtin_type = Owner.dict };
        return .{ .builtin_type = Owner.set };
    }
    if (std.mem.indexOfScalar(u8, rhs, '(')) |lp| {
        const callee = std.mem.trim(u8, rhs[0..lp], " \t");
        if (builtinOwnerFromTypeName(callee)) |mask| return .{ .builtin_type = mask };
        if (std.mem.eql(u8, callee, "range")) return .{ .builtin_type = Owner.list };
        if (std.mem.eql(u8, callee, "open")) {
            const owned = allocator.dupe(u8, "File") catch return null;
            return .{ .class_instance = .{ .class_name = owned, .allow_private = false } };
        }
        if (hasClassNamed(classes, callee)) {
            const owned = allocator.dupe(u8, callee) catch return null;
            return .{ .class_instance = .{ .class_name = owned, .allow_private = false } };
        }
    }
    return null;
}

pub fn appendDotCompletions(
    comptime Lsp: type,
    allocator: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(u8),
    count: *usize,
    doc_text: []const u8,
    lang: config.SourceLanguage,
    cursor_line: usize,
    line_prefix: []const u8,
    lsp_ctx: anytype,
    roots: []const []u8,
) !void {
    const lsp_modules = @import("lsp_modules.zig");
    var seen = std.StringHashMap(void).init(allocator);
    defer seen.deinit();
    var classes: std.ArrayListUnmanaged(ClassInfo) = .empty;
    defer freeClasses(allocator, &classes);
    var members: std.ArrayListUnmanaged(Member) = .empty;
    defer freeMembers(allocator, &members);
    extractClassesAndMembers(allocator, doc_text, &classes, &members);
    var imp_mods = lsp_modules.collectImportedModuleNames(allocator, doc_text);
    defer {
        for (imp_mods.items) |m| allocator.free(m);
        imp_mods.deinit(allocator);
    }
    for (imp_mods.items) |mname| {
        if (lsp_modules.resolveModuleFile(allocator, lsp_ctx, roots, mname)) |mpath| {
            defer allocator.free(mpath);
            if (std.Io.Dir.cwd().readFileAlloc(lsp_ctx.io, mpath, allocator, .limited(2 * 1024 * 1024))) |msrc| {
                defer allocator.free(msrc);
                extractClassesAndMembers(allocator, msrc, &classes, &members);
            } else |_| {}
        }
    }

    const receiver = inferReceiver(allocator, doc_text, lang, cursor_line, line_prefix, classes.items);
    defer receiver.deinit(allocator);
    const partial_after_dot = if (std.mem.lastIndexOfScalar(u8, line_prefix, '.')) |d| line_prefix[d + 1 ..] else "";
    const show_dunders = std.mem.startsWith(u8, partial_after_dot, "__");

    switch (receiver) {
        .class_instance => |ci| {
            var cur_cls: ?[]const u8 = ci.class_name;
            var hops: usize = 0;
            while (cur_cls) |cname| : (hops += 1) {
                if (hops > 16) break;
                for (members.items) |cm| {
                    if (!std.mem.eql(u8, cm.class_name, cname)) continue;
                    if (cm.is_private and !ci.allow_private) continue;
                    if (cm.is_dunder and !show_dunders) continue;
                    if (seen.contains(cm.name)) continue;
                    seen.put(cm.name, {}) catch {};
                    const kind_num: u8 = if (cm.is_field) 5 else 2;
                    const detail = if (cm.is_field)
                        try std.fmt.allocPrint(allocator, "(field) {s}.{s}", .{ cm.class_name, cm.name })
                    else
                        try std.fmt.allocPrint(allocator, "(method) {s}.{s}", .{ cm.class_name, cm.signature });
                    defer allocator.free(detail);
                    try Lsp.appendCompletionItem(out, allocator, count, cm.name, kind_num, detail);
                }
                var next_base: ?[]const u8 = null;
                for (classes.items) |c| if (std.mem.eql(u8, c.name, cname)) {
                    next_base = c.base;
                    break;
                };
                cur_cls = next_base;
            }
        },
        .builtin_type => |owner_mask| {
            for (builtin_methods.methods) |m| {
                if ((m.owners & owner_mask) == 0) continue;
                const label = switch (lang) {
                    .kn => m.kannada,
                    .knu => m.kannada_unicode,
                    .en => m.english,
                };
                if (seen.contains(label)) continue;
                seen.put(label, {}) catch {};
                const detail = try std.fmt.allocPrint(allocator, "({s}) {s}({d} arg{s})", .{ Owner.label(owner_mask), label, m.arguments, if (m.arguments == 1) "" else "s" });
                defer allocator.free(detail);
                try Lsp.appendCompletionItem(out, allocator, count, label, 2, detail);
            }
        },
        .module_ns => |mod_name| {
            if (lsp_modules.resolveModuleFile(allocator, lsp_ctx, roots, mod_name)) |mpath| {
                defer allocator.free(mpath);
                if (std.Io.Dir.cwd().readFileAlloc(lsp_ctx.io, mpath, allocator, .limited(2 * 1024 * 1024))) |msrc| {
                    defer allocator.free(msrc);
                    var exports = lsp_modules.extractModuleExports(allocator, msrc);
                    defer lsp_modules.freeExports(allocator, &exports);
                    for (exports.items) |exp| {
                        if (seen.contains(exp.name)) continue;
                        seen.put(exp.name, {}) catch {};
                        try Lsp.appendCompletionItem(out, allocator, count, exp.name, exp.kind, exp.signature);
                    }
                } else |_| {}
            }
        },
        .enum_type => |ename| {
            var variants: std.ArrayListUnmanaged([]u8) = .empty;
            defer {
                for (variants.items) |v| allocator.free(v);
                variants.deinit(allocator);
            }
            extractEnumVariants(allocator, doc_text, ename, &variants);
            for (variants.items) |vname| {
                const detail = try std.fmt.allocPrint(allocator, "(enum) {s}.{s}", .{ ename, vname });
                defer allocator.free(detail);
                try Lsp.appendCompletionItem(out, allocator, count, vname, 20, detail);
            }
        },
        .unknown => {
            for (builtin_methods.methods) |m| {
                const label = switch (lang) {
                    .kn => m.kannada,
                    .knu => m.kannada_unicode,
                    .en => m.english,
                };
                if (seen.contains(label)) continue;
                seen.put(label, {}) catch {};
                const detail = try std.fmt.allocPrint(allocator, "({s}) {s}({d} arg{s})", .{ Owner.label(m.owners), label, m.arguments, if (m.arguments == 1) "" else "s" });
                defer allocator.free(detail);
                try Lsp.appendCompletionItem(out, allocator, count, label, 2, detail);
            }
        },
    }
}
