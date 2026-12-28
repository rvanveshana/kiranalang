//! Debug Adapter Protocol (DAP) server for KiranaLang (`kirana dap`).
//! Provides native VS Code line-by-line debugging: gutter breakpoints,
//! Continue / Step Over / Step Into / Step Out, Call Stack, Locals Variables,
//! hover evaluation, and live streaming Debug Console output.

const std = @import("std");
const ast = @import("kirana_ast");
const bytecode = @import("kirana_bytecode");
const config = @import("kirana_config");
const debug_mod = @import("kirana_debug");
const Lexer = @import("kirana_lexer").Lexer;
const Parser = @import("kirana_parser").Parser;
const ModuleLoader = @import("kirana_loader").Loader;
const Linker = @import("kirana_linker").Linker;
const Pipeline = @import("kirana_pipeline").Pipeline;
const SourceManager = @import("kirana_source").Manager;
const Vm = @import("kirana_vm").Vm;
const Value = @import("kirana_vm").RuntimeValue;
const project_mod = @import("../modules/project.zig");
const exception_diagnostics = @import("../vm/exception_diagnostics.zig");

var g_dap_writer: ?*std.Io.File.Writer = null;
var g_dap_allocator: ?std.mem.Allocator = null;
var g_dap_seq: i64 = 1;

const Session = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    environ: std.process.Environ,
    sources: SourceManager,
    chunk: ?bytecode.Chunk = null,
    vm: ?Vm = null,
    debugger: debug_mod.Debugger,
    started: bool = false,
    paused_ip: usize = 0,
    stop_on_entry: bool = true,
    program_path: ?[]u8 = null,

    fn init(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ) Session {
        return .{
            .allocator = allocator,
            .io = io,
            .environ = environ,
            .sources = SourceManager.init(allocator),
            .debugger = debug_mod.Debugger.init(allocator),
        };
    }

    fn deinit(self: *Session) void {
        if (self.vm) |*v| v.deinit();
        if (self.chunk) |*c| c.deinit();
        self.debugger.deinit();
        self.sources.deinit();
        if (self.program_path) |p| self.allocator.free(p);
    }

    fn loadProgram(self: *Session, program: []const u8, stop_on_entry: bool, lang_opt: ?[]const u8) !void {
        if (self.vm) |*v| {
            v.deinit();
            self.vm = null;
        }
        if (self.chunk) |*c| {
            c.deinit();
            self.chunk = null;
        }
        self.debugger.clearBreakpoints();
        self.started = false;
        self.stop_on_entry = stop_on_entry;
        if (self.program_path) |p| self.allocator.free(p);
        self.program_path = try self.allocator.dupe(u8, program);

        const source = try std.Io.Dir.cwd().readFileAlloc(self.io, program, self.allocator, .limited(16 * 1024 * 1024));
        defer self.allocator.free(source);
        _ = try self.sources.add(program, source);

        var project_cfg = project_mod.discover(self.allocator, self.io, program);
        defer if (project_cfg) |*pc| pc.deinit();

        const lang_override: ?config.SourceLanguage = if (lang_opt) |l|
            (if (std.mem.eql(u8, l, "kn")) .kn else if (std.mem.eql(u8, l, "knu")) .knu else .en)
        else
            null;
        const language = lang_override orelse (config.languageFromHeader(source) catch null) orelse (if (project_cfg) |pc| pc.language else null) orelse config.default_language;

        var lexer = try Lexer.initWithLanguage(self.allocator, source, language);
        defer lexer.deinit();
        const tokens = try lexer.tokenize();
        var parser = Parser.initWithLanguage(self.allocator, tokens, language);
        var module = try parser.parseRecovering();
        defer module.deinit();
        if (module.diagnostics.items.len != 0) return error.SyntaxError;

        const Ctx = struct { io: std.Io };
        var ctx = Ctx{ .io = self.io };
        const Provider = struct {
            fn read(raw: *anyopaque, a: std.mem.Allocator, target: []const u8) anyerror![]u8 {
                const c: *Ctx = @ptrCast(@alignCast(raw));
                return std.Io.Dir.cwd().readFileAlloc(c.io, target, a, .limited(16 * 1024 * 1024));
            }
        };
        var loader = ModuleLoader.init(self.allocator, Provider.read, @ptrCast(&ctx));
        defer loader.deinit();
        loader.root_language = language;
        var owned_paths: std.ArrayListUnmanaged([]u8) = .empty;
        defer {
            for (owned_paths.items) |sp| self.allocator.free(sp);
            owned_paths.deinit(self.allocator);
        }
        if (project_cfg) |*pc| {
            const p_src = try pc.resolvePath(self.allocator, pc.src_dir);
            try owned_paths.append(self.allocator, p_src);
            try loader.addSearchPath(p_src);
            const p_deps = try pc.resolvePath(self.allocator, pc.deps_dir);
            try owned_paths.append(self.allocator, p_deps);
            try loader.addSearchPath(p_deps);
        } else {
            try loader.addSearchPath(".kirana/deps");
        }
        if (self.environ.getAlloc(self.allocator, "KIRANA_STDLIB_DIR")) |stdlib_dir| {
            try owned_paths.append(self.allocator, stdlib_dir);
            const trimmed = std.mem.trim(u8, stdlib_dir, " \t");
            if (trimmed.len != 0) try loader.addSearchPath(trimmed);
        } else |_| {
            if (project_mod.discoverStdlibDir(self.allocator, self.io)) |auto_stdlib| {
                try owned_paths.append(self.allocator, auto_stdlib);
                try loader.addSearchPath(auto_stdlib);
            }
            try loader.addSearchPath("lib");
        }
        const order = try loader.load(program);
        defer self.allocator.free(order);
        for (loader.modules.items, 0..) |loaded, index| {
            if (index == 0) continue;
            _ = try self.sources.add(loaded.path, loaded.source);
        }
        var linker = Linker{ .allocator = self.allocator };
        defer linker.deinit();
        var linked = try linker.link(&loader, order);
        defer linked.deinit();

        var pipeline = Pipeline{ .allocator = self.allocator };
        self.chunk = try pipeline.compile(&linked);
        var vm = try Vm.init(self.allocator);
        vm.host_io = self.io;
        vm.environ = self.environ;
        vm.output_hook = dapOutputHook;
        vm.attachDebugger(&self.debugger);
        self.vm = vm;
    }

    fn findSourceId(self: *const Session, target_path: []const u8) u32 {
        var idx: usize = 0;
        while (idx < 64) : (idx += 1) {
            const src = self.sources.get(@fromBackingInt(@intCast(idx))) orelse break;
            if (pathsMatch(src.name, target_path)) return @intCast(idx);
        }
        return 0;
    }

    fn runUntilPause(self: *Session, writer: *std.Io.File.Writer, stop_reason: []const u8) !void {
        const chunk = &(self.chunk orelse return);
        const vm = &(self.vm orelse return);
        while (true) {
            const res = if (!self.started) blk: {
                self.started = true;
                break :blk vm.runResumable(chunk);
            } else vm.resumeResumable();
            if (res) |outcome| {
                switch (outcome) {
                    .completed => {
                        try sendEvent(self.allocator, writer, "terminated", "{}");
                        return;
                    },
                    .suspended => continue,
                }
            } else |err| {
                if (err == error.DebuggerPaused) {
                    self.paused_ip = self.debugger.paused_instruction orelse vm.fault_ip;
                    var body: std.ArrayListUnmanaged(u8) = .empty;
                    defer body.deinit(self.allocator);
                    try body.appendSlice(self.allocator, "{\"reason\":\"");
                    try appendEscaped(&body, self.allocator, stop_reason);
                    try body.appendSlice(self.allocator, "\",\"threadId\":1,\"allThreadsStopped\":true}");
                    try sendEvent(self.allocator, writer, "stopped", body.items);
                    return;
                }
                var msg_buf: [512]u8 = undefined;
                const primary_msg = if (err == error.RaisedException and !vm.last_exception.isNil())
                    exception_diagnostics.formatRaised(&msg_buf, vm.*, vm.last_exception)
                else
                    exception_diagnostics.formatMessage(&msg_buf, err);
                try sendOutput(self.allocator, writer, "stderr", primary_msg);
                try sendOutput(self.allocator, writer, "stderr", "\n");
                try sendEvent(self.allocator, writer, "terminated", "{}");
                return;
            }
        }
    }
};

fn dapOutputHook(bytes: []const u8) void {
    const writer = g_dap_writer orelse return;
    const alloc = g_dap_allocator orelse return;
    sendOutput(alloc, writer, "stdout", bytes) catch {};
}

fn pathsMatch(a: []const u8, b: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(a, b)) return true;
    const base_a = std.fs.path.basename(a);
    const base_b = std.fs.path.basename(b);
    return std.ascii.eqlIgnoreCase(base_a, base_b);
}

fn cleanFnName(name: []const u8) []const u8 {
    if (std.mem.startsWith(u8, name, "@m")) {
        if (std.mem.indexOfScalar(u8, name, ':')) |c| return name[c + 1 ..];
    }
    return name;
}

fn appendEscaped(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, text: []const u8) !void {
    for (text) |ch| switch (ch) {
        '"' => try out.appendSlice(allocator, "\\\""),
        '\\' => try out.appendSlice(allocator, "\\\\"),
        '\n' => try out.appendSlice(allocator, "\\n"),
        '\r' => try out.appendSlice(allocator, "\\r"),
        '\t' => try out.appendSlice(allocator, "\\t"),
        else => if (ch >= 0x20) try out.append(allocator, ch),
    };
}

fn writeFrame(writer: *std.Io.File.Writer, payload: []const u8) !void {
    var hdr: [64]u8 = undefined;
    const head = try std.fmt.bufPrint(&hdr, "Content-Length: {d}\r\n\r\n", .{payload.len});
    try writer.interface.writeAll(head);
    try writer.interface.writeAll(payload);
    try writer.interface.flush();
}

fn sendResponse(allocator: std.mem.Allocator, writer: *std.Io.File.Writer, req_seq: i64, command: []const u8, ok: bool, body_json: ?[]const u8, err_msg: ?[]const u8) !void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    const seq = g_dap_seq;
    g_dap_seq += 1;
    var num_buf: [64]u8 = undefined;
    try out.appendSlice(allocator, "{\"seq\":");
    try out.appendSlice(allocator, try std.fmt.bufPrint(&num_buf, "{d}", .{seq}));
    try out.appendSlice(allocator, ",\"type\":\"response\",\"request_seq\":");
    try out.appendSlice(allocator, try std.fmt.bufPrint(&num_buf, "{d}", .{req_seq}));
    try out.appendSlice(allocator, ",\"success\":");
    try out.appendSlice(allocator, if (ok) "true" else "false");
    try out.appendSlice(allocator, ",\"command\":\"");
    try appendEscaped(&out, allocator, command);
    try out.append(allocator, '"');
    if (err_msg) |em| {
        try out.appendSlice(allocator, ",\"message\":\"");
        try appendEscaped(&out, allocator, em);
        try out.append(allocator, '"');
    }
    if (body_json) |bj| {
        try out.appendSlice(allocator, ",\"body\":");
        try out.appendSlice(allocator, bj);
    }
    try out.append(allocator, '}');
    try writeFrame(writer, out.items);
}

fn sendEvent(allocator: std.mem.Allocator, writer: *std.Io.File.Writer, event_name: []const u8, body_json: []const u8) !void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    const seq = g_dap_seq;
    g_dap_seq += 1;
    var num_buf: [32]u8 = undefined;
    try out.appendSlice(allocator, "{\"seq\":");
    try out.appendSlice(allocator, try std.fmt.bufPrint(&num_buf, "{d}", .{seq}));
    try out.appendSlice(allocator, ",\"type\":\"event\",\"event\":\"");
    try appendEscaped(&out, allocator, event_name);
    try out.appendSlice(allocator, "\",\"body\":");
    try out.appendSlice(allocator, body_json);
    try out.append(allocator, '}');
    try writeFrame(writer, out.items);
}

fn sendOutput(allocator: std.mem.Allocator, writer: *std.Io.File.Writer, category: []const u8, text: []const u8) !void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    try out.appendSlice(allocator, "{\"category\":\"");
    try appendEscaped(&out, allocator, category);
    try out.appendSlice(allocator, "\",\"output\":\"");
    try appendEscaped(&out, allocator, text);
    try out.appendSlice(allocator, "\"}");
    try sendEvent(allocator, writer, "output", out.items);
}

fn formatVal(vm: *const Vm, val: Value, buf: []u8) []const u8 {
    if (val.isInt()) return std.fmt.bufPrint(buf, "{d}", .{val.asInt()}) catch "<int>";
    if (val.isFloat()) return std.fmt.bufPrint(buf, "{d}", .{val.asFloat()}) catch "<float>";
    if (val.isBool()) return if (val.asBool()) "true" else "false";
    if (val.isNil()) return "none";
    if (vm.stringSlice(val)) |s| return std.fmt.bufPrint(buf, "\"{s}\"", .{s[0..@min(s.len, 120)]}) catch "\"...\"";
    if (val.handleKind()) |k| {
        const slot = val.handleIndex() orelse return @tagName(k);
        return switch (k) {
            .array => if (slot < vm.array_count) std.fmt.bufPrint(buf, "list(len={d})", .{vm.arrays[slot].len}) catch "<list>" else "<list>",
            .tuple => if (slot < vm.array_count) std.fmt.bufPrint(buf, "tuple(len={d})", .{vm.arrays[slot].len}) catch "<tuple>" else "<tuple>",
            .set => if (slot < vm.array_count) std.fmt.bufPrint(buf, "set(len={d})", .{vm.arrays[slot].len}) catch "<set>" else "<set>",
            .dictionary => if (slot < vm.dict_count) std.fmt.bufPrint(buf, "dict(len={d})", .{vm.dicts[slot].len}) catch "<dict>" else "<dict>",
            else => @tagName(k),
        };
    }
    return "<value>";
}

fn valTypeName(val: Value) []const u8 {
    if (val.isInt()) return "int";
    if (val.isFloat()) return "float";
    if (val.isBool()) return "bool";
    if (val.isNil()) return "none";
    if (val.handleKind()) |k| return switch (k) {
        .string => "str",
        .array => "list",
        .tuple => "tuple",
        .set => "set",
        .dictionary => "dict",
        else => @tagName(k),
    };
    return "any";
}

fn readDapMessage(allocator: std.mem.Allocator, reader: *std.Io.File.Reader) !?[]u8 {
    var content_length: ?usize = null;
    while (true) {
        const line_raw = reader.interface.takeDelimiterExclusive('\n') catch |err| switch (err) {
            error.EndOfStream => return null,
            else => return err,
        };
        _ = reader.interface.takeByte() catch {};
        const line = std.mem.trimEnd(u8, line_raw, "\r");
        if (line.len == 0) break;
        if (std.ascii.startsWithIgnoreCase(line, "Content-Length:")) {
            const val = std.mem.trim(u8, line["Content-Length:".len..], " \t");
            content_length = std.fmt.parseInt(usize, val, 10) catch null;
        }
    }
    const len = content_length orelse return null;
    if (len > 8 * 1024 * 1024) return error.MessageTooLarge;
    const body = try allocator.alloc(u8, len);
    errdefer allocator.free(body);
    try reader.interface.readSliceAll(body);
    return body;
}

pub fn run(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ) !void {
    var stdin_file = std.Io.File.stdin();
    var stdout_file = std.Io.File.stdout();
    var in_buf: [8192]u8 = undefined;
    var out_buf: [8192]u8 = undefined;
    var reader = stdin_file.reader(io, &in_buf);
    var writer = stdout_file.writer(io, &out_buf);

    g_dap_writer = &writer;
    g_dap_allocator = allocator;
    defer {
        g_dap_writer = null;
        g_dap_allocator = null;
    }

    var session = Session.init(allocator, io, environ);
    defer session.deinit();

    while (true) {
        const raw = (try readDapMessage(allocator, &reader)) orelse return;
        defer allocator.free(raw);
        var parsed = std.json.parseFromSlice(std.json.Value, allocator, raw, .{}) catch continue;
        defer parsed.deinit();
        const root = parsed.value;
        if (root != .object) continue;
        const seq_v = root.object.get("seq") orelse continue;
        const req_seq: i64 = if (seq_v == .integer) seq_v.integer else 0;
        const cmd_v = root.object.get("command") orelse continue;
        if (cmd_v != .string) continue;
        const command = cmd_v.string;
        const args = if (root.object.get("arguments")) |a| (if (a == .object) a.object else null) else null;

        if (std.mem.eql(u8, command, "initialize")) {
            try sendResponse(allocator, &writer, req_seq, command, true, "{\"supportsConfigurationDoneRequest\":true,\"supportsEvaluateForHovers\":true,\"supportsTerminateRequest\":true}", null);
            try sendEvent(allocator, &writer, "initialized", "{}");
        } else if (std.mem.eql(u8, command, "launch")) {
            const prog = if (args) |a| (if (a.get("program")) |p| (if (p == .string) p.string else null) else null) else null;
            const stop_on_entry = if (args) |a| (if (a.get("stopOnEntry")) |s| (if (s == .bool) s.bool else true) else true) else true;
            const lang_opt = if (args) |a| (if (a.get("lang")) |l| (if (l == .string) l.string else null) else null) else null;
            if (prog == null) {
                try sendResponse(allocator, &writer, req_seq, command, false, null, "missing 'program' path in launch config");
                continue;
            }
            session.loadProgram(prog.?, stop_on_entry, lang_opt) catch |err| {
                var ebuf: [256]u8 = undefined;
                const emsg = std.fmt.bufPrint(&ebuf, "failed to launch '{s}': {s}", .{ prog.?, @errorName(err) }) catch "launch failed";
                try sendResponse(allocator, &writer, req_seq, command, false, null, emsg);
                continue;
            };
            try sendResponse(allocator, &writer, req_seq, command, true, "{}", null);
        } else if (std.mem.eql(u8, command, "setBreakpoints")) {
            var body: std.ArrayListUnmanaged(u8) = .empty;
            defer body.deinit(allocator);
            try body.appendSlice(allocator, "{\"breakpoints\":[");
            if (session.chunk) |*chunk| {
                const src_path = if (args) |a| (if (a.get("source")) |s| (if (s == .object) (if (s.object.get("path")) |p| (if (p == .string) p.string else "") else "") else "") else "") else "";
                const src_id = session.findSourceId(src_path);
                session.debugger.clearBreakpoints();
                if (args) |a| {
                    if (a.get("breakpoints")) |bps| {
                        if (bps == .array) {
                            for (bps.array.items, 0..) |bp, idx| {
                                if (idx > 0) try body.append(allocator, ',');
                                const line_no: usize = if (bp == .object) (if (bp.object.get("line")) |l| (if (l == .integer and l.integer > 0) @intCast(l.integer) else 1) else 1) else 1;
                                const verified = if (session.debugger.addSourceBreakpointInFile(chunk, src_id, line_no)) |_| true else |_| false;
                                var nb: [64]u8 = undefined;
                                try body.appendSlice(allocator, try std.fmt.bufPrint(&nb, "{{\"verified\":{s},\"line\":{d}}}", .{ if (verified) "true" else "false", line_no }));
                            }
                        }
                    }
                }
            }
            try body.appendSlice(allocator, "]}");
            try sendResponse(allocator, &writer, req_seq, command, true, body.items, null);
        } else if (std.mem.eql(u8, command, "setExceptionBreakpoints")) {
            try sendResponse(allocator, &writer, req_seq, command, true, "{}", null);
        } else if (std.mem.eql(u8, command, "configurationDone")) {
            try sendResponse(allocator, &writer, req_seq, command, true, "{}", null);
            if (session.stop_on_entry) {
                session.debugger.requestPause();
                try session.runUntilPause(&writer, "entry");
            } else {
                try session.runUntilPause(&writer, "breakpoint");
            }
        } else if (std.mem.eql(u8, command, "threads")) {
            try sendResponse(allocator, &writer, req_seq, command, true, "{\"threads\":[{\"id\":1,\"name\":\"main\"}]}", null);
        } else if (std.mem.eql(u8, command, "stackTrace")) {
            var body: std.ArrayListUnmanaged(u8) = .empty;
            defer body.deinit(allocator);
            try body.appendSlice(allocator, "{\"stackFrames\":[");
            if (session.vm) |*vm| {
                if (session.chunk) |*chunk| {
                    var count: usize = 0;
                    if (vm.trace_count == 0) {
                        const loc = if (session.paused_ip < chunk.source_map.items.len) chunk.source_map.items[session.paused_ip] else bytecode.SourceLocation{ .start_offset = 0, .end_offset = 0, .line = 1, .column = 1 };
                        const src_name = if (session.sources.get(@fromBackingInt(@intCast(loc.source_id)))) |s| s.name else (session.program_path orelse "main.krn");
                        try appendStackFrame(&body, allocator, 0, "<module>", src_name, @max(loc.line, 1), @max(loc.column, 1));
                        count = 1;
                    } else {
                        var i = vm.trace_count;
                        while (i > 0) {
                            i -= 1;
                            if (count > 0) try body.append(allocator, ',');
                            const f = vm.trace[i];
                            const f_ip = if (i + 1 == vm.trace_count) session.paused_ip else f.instruction;
                            const loc = if (f_ip < chunk.source_map.items.len) chunk.source_map.items[f_ip] else bytecode.SourceLocation{ .start_offset = 0, .end_offset = 0, .line = 1, .column = 1 };
                            const src_name = if (session.sources.get(@fromBackingInt(@intCast(loc.source_id)))) |s| s.name else (session.program_path orelse "main.krn");
                            try appendStackFrame(&body, allocator, i, cleanFnName(f.function), src_name, @max(loc.line, 1), @max(loc.column, 1));
                            count += 1;
                        }
                    }
                    var nb: [48]u8 = undefined;
                    try body.appendSlice(allocator, try std.fmt.bufPrint(&nb, "],\"totalFrames\":{d}}}", .{count}));
                } else try body.appendSlice(allocator, "],\"totalFrames\":0}");
            } else try body.appendSlice(allocator, "],\"totalFrames\":0}");
            try sendResponse(allocator, &writer, req_seq, command, true, body.items, null);
        } else if (std.mem.eql(u8, command, "scopes")) {
            const fid: i64 = if (args) |a| (if (a.get("frameId")) |f| (if (f == .integer) f.integer else 0) else 0) else 0;
            var nb: [128]u8 = undefined;
            const body = try std.fmt.bufPrint(&nb, "{{\"scopes\":[{{\"name\":\"Locals\",\"variablesReference\":{d},\"expensive\":false}}]}}", .{fid + 1});
            try sendResponse(allocator, &writer, req_seq, command, true, body, null);
        } else if (std.mem.eql(u8, command, "variables")) {
            const vref: usize = if (args) |a| (if (a.get("variablesReference")) |v| (if (v == .integer and v.integer > 0) @intCast(v.integer - 1) else 0) else 0) else 0;
            var body: std.ArrayListUnmanaged(u8) = .empty;
            defer body.deinit(allocator);
            try body.appendSlice(allocator, "{\"variables\":[");
            if (session.vm) |*vm| {
                if (session.chunk) |*chunk| {
                    const frame_idx = @min(vref, vm.frame_top);
                    const frame = &vm.frames[frame_idx];
                    const locals = frame.localsConstSlice();
                    var emitted: usize = 0;
                    for (locals, 0..) |val, slot| {
                        const raw_name = resolveLocalName(chunk, frame, slot) orelse continue;
                        if (isInternalTempName(raw_name)) continue;
                        if (emitted > 0) try body.append(allocator, ',');
                        var val_buf: [160]u8 = undefined;
                        const vstr = formatVal(vm, val, &val_buf);
                        try body.appendSlice(allocator, "{\"name\":\"");
                        try appendEscaped(&body, allocator, raw_name);
                        try body.appendSlice(allocator, "\",\"value\":\"");
                        try appendEscaped(&body, allocator, vstr);
                        try body.appendSlice(allocator, "\",\"type\":\"");
                        try appendEscaped(&body, allocator, valTypeName(val));
                        try body.appendSlice(allocator, "\",\"variablesReference\":0}");
                        emitted += 1;
                    }
                }
            }
            try body.appendSlice(allocator, "]}");
            try sendResponse(allocator, &writer, req_seq, command, true, body.items, null);
        } else if (std.mem.eql(u8, command, "evaluate")) {
            const expr = if (args) |a| (if (a.get("expression")) |e| (if (e == .string) std.mem.trim(u8, e.string, " \t") else "") else "") else "";
            var found_val: ?Value = null;
            if (session.vm) |*vm| {
                if (session.chunk) |*chunk| {
                    const frame = &vm.frames[vm.frame_top];
                    const locals = frame.localsConstSlice();
                    for (locals, 0..) |val, slot| {
                        const vname = resolveLocalName(chunk, frame, slot) orelse continue;
                        if (isInternalTempName(vname)) continue;
                        if (std.mem.eql(u8, vname, expr)) {
                            found_val = val;
                            break;
                        }
                    }
                }
            }
            if (found_val) |val| {
                var val_buf: [160]u8 = undefined;
                const vstr = formatVal(&session.vm.?, val, &val_buf);
                var body: std.ArrayListUnmanaged(u8) = .empty;
                defer body.deinit(allocator);
                try body.appendSlice(allocator, "{\"result\":\"");
                try appendEscaped(&body, allocator, vstr);
                try body.appendSlice(allocator, "\",\"type\":\"");
                try appendEscaped(&body, allocator, valTypeName(val));
                try body.appendSlice(allocator, "\",\"variablesReference\":0}");
                try sendResponse(allocator, &writer, req_seq, command, true, body.items, null);
            } else {
                try sendResponse(allocator, &writer, req_seq, command, false, null, "variable not found in current frame");
            }
        } else if (std.mem.eql(u8, command, "next") or std.mem.eql(u8, command, "stepIn") or std.mem.eql(u8, command, "stepOut") or std.mem.eql(u8, command, "continue")) {
            try sendResponse(allocator, &writer, req_seq, command, true, "{}", null);
            if (session.vm) |*vm| {
                if (session.chunk) |*chunk| {
                    const cur_loc = if (session.paused_ip < chunk.source_map.items.len) chunk.source_map.items[session.paused_ip] else bytecode.SourceLocation{ .start_offset = 0, .end_offset = 0, .line = 0, .column = 0 };
                    vm.resumable_ip = session.paused_ip;
                    if (std.mem.eql(u8, command, "next")) {
                        session.debugger.beginLineStep(.over, vm.frame_top, session.paused_ip, cur_loc.line, cur_loc.source_id);
                        try session.runUntilPause(&writer, "step");
                    } else if (std.mem.eql(u8, command, "stepIn")) {
                        session.debugger.beginLineStep(.into, vm.frame_top, session.paused_ip, cur_loc.line, cur_loc.source_id);
                        try session.runUntilPause(&writer, "step");
                    } else if (std.mem.eql(u8, command, "stepOut")) {
                        session.debugger.beginLineStep(.out, vm.frame_top, session.paused_ip, cur_loc.line, cur_loc.source_id);
                        try session.runUntilPause(&writer, "step");
                    } else {
                        session.debugger.continueExecution();
                        try session.runUntilPause(&writer, "breakpoint");
                    }
                }
            }
        } else if (std.mem.eql(u8, command, "disconnect") or std.mem.eql(u8, command, "terminate")) {
            try sendResponse(allocator, &writer, req_seq, command, true, "{}", null);
            return;
        } else {
            try sendResponse(allocator, &writer, req_seq, command, true, "{}", null);
        }
    }
}

fn resolveLocalName(chunk: *const bytecode.Chunk, frame: anytype, slot: usize) ?[]const u8 {
    if (frame.function_index) |fi| {
        if (fi < chunk.functions.items.len) {
            const info = chunk.functions.items[fi];
            if (slot < info.local_names.len and info.local_names[slot].len > 0) {
                const raw = cleanFnName(info.local_names[slot]);
                if (std.mem.eql(u8, raw, config.canonical_receiver_name)) return "self";
                return raw;
            }
            const has_recv = frame.owner_class != null;
            if (has_recv and slot == 0) return "self";
            const p_idx = if (has_recv) slot - 1 else slot;
            if (p_idx < info.arity and p_idx < info.param_names.len and info.param_names[p_idx].len > 0) {
                return cleanFnName(info.param_names[p_idx]);
            }
        }
    } else if (slot < chunk.top_level_locals.items.len and chunk.top_level_locals.items[slot].len > 0) {
        return cleanFnName(chunk.top_level_locals.items[slot]);
    }
    return null;
}

fn isInternalTempName(name: []const u8) bool {
    return std.mem.startsWith(u8, name, "__") or std.mem.startsWith(u8, name, "$");
}

fn appendStackFrame(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, id: usize, name: []const u8, source_path: []const u8, line: usize, col: usize) !void {
    var nb: [32]u8 = undefined;
    try out.appendSlice(allocator, "{\"id\":");
    try out.appendSlice(allocator, try std.fmt.bufPrint(&nb, "{d}", .{id}));
    try out.appendSlice(allocator, ",\"name\":\"");
    try appendEscaped(out, allocator, name);
    try out.appendSlice(allocator, "\",\"source\":{\"name\":\"");
    try appendEscaped(out, allocator, std.fs.path.basename(source_path));
    try out.appendSlice(allocator, "\",\"path\":\"");
    try appendEscaped(out, allocator, source_path);
    try out.appendSlice(allocator, "\"},\"line\":");
    try out.appendSlice(allocator, try std.fmt.bufPrint(&nb, "{d}", .{line}));
    try out.appendSlice(allocator, ",\"column\":");
    try out.appendSlice(allocator, try std.fmt.bufPrint(&nb, "{d}", .{col}));
    try out.append(allocator, '}');
}
