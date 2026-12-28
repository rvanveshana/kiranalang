//! Interactive CLI debugger for KiranaLang (`kirana debug <file.krn>`).
//! Supports line breakpoints, step-into/over/out, stack/locals inspection,
//! call backtrace, and source-line listing.

const std = @import("std");
const bytecode = @import("kirana_bytecode");
const debug_mod = @import("kirana_debug");
const Vm = @import("kirana_vm").Vm;
const SourceManager = @import("kirana_source").Manager;
const cli_diagnostics = @import("../diagnostics/cli.zig");
const exception_diagnostics = @import("../vm/exception_diagnostics.zig");

pub fn run(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ, chunk: *const bytecode.Chunk, sources: *const SourceManager, initial_break_line: ?usize) !void {
    var debugger = debug_mod.Debugger.init(allocator);
    defer debugger.deinit();
    if (initial_break_line) |line| {
        _ = debugger.addSourceBreakpoint(chunk, line) catch {
            std.debug.print("debugger: no executable instruction at line {d}\n", .{line});
        };
    } else {
        debugger.requestPause();
    }

    var vm = try Vm.init(allocator);
    defer vm.deinit();
    vm.host_io = io;
    vm.environ = environ;
    vm.attachDebugger(&debugger);

    std.debug.print("KiranaLang Debugger (commands: b <line>, s, n, o, c, p, bt, l, q)\n", .{});
    var ip: usize = 0;
    var started = false;
    var line_buf: [256]u8 = undefined;
    var stdin_file = std.Io.File.stdin();
    var stdin_reader_buf: [1024]u8 = undefined;
    var stdin_reader = stdin_file.reader(io, &stdin_reader_buf);

    while (true) {
        const res = if (!started) blk: {
            started = true;
            break :blk vm.runResumable(chunk);
        } else vm.resumeResumable();

        if (res) |outcome| {
            switch (outcome) {
                .completed => |val| {
                    std.debug.print("Program finished (result: ", .{});
                    printValue(&vm, val);
                    std.debug.print(")\n", .{});
                    return;
                },
                .suspended => continue,
            }
        } else |err| {
            if (err != error.DebuggerPaused) {
                const loc = if (vm.fault_ip < chunk.source_map.items.len) chunk.source_map.items[vm.fault_ip] else bytecode.SourceLocation{ .start_offset = 0, .end_offset = 0, .line = 1, .column = 1 };
                const origin = sources.get(@fromBackingInt(@intCast(loc.source_id)));
                var msg_buf: [512]u8 = undefined;
                const primary_msg = if (err == error.RaisedException and !vm.last_exception.isNil())
                    exception_diagnostics.formatRaised(&msg_buf, vm, vm.last_exception)
                else
                    exception_diagnostics.formatMessage(&msg_buf, err);
                const hint = cli_diagnostics.runtimeErrorHint(err);
                if (origin) |src| {
                    cli_diagnostics.printWithNote(allocator, .human, src.name, src.text, "KIRANA-RUNTIME-001", primary_msg, hint, loc);
                    cli_diagnostics.printTraceback(&vm, chunk, sources, src, true);
                } else {
                    std.debug.print("error[KIRANA-RUNTIME-001]: {s}\n", .{primary_msg});
                    printBacktrace(&vm, chunk, sources);
                }
                return;
            }
            ip = debugger.paused_instruction orelse vm.fault_ip;
            showPause(&vm, chunk, sources, ip);

            while (true) {
                std.debug.print("(kirana-dbg) ", .{});
                const maybe_line = stdin_reader.interface.takeDelimiterExclusive('\n') catch |read_err| switch (read_err) {
                    error.EndOfStream => return,
                    else => return,
                };
                _ = stdin_reader.interface.takeByte() catch {};
                const cmd = std.mem.trim(u8, maybe_line, " \t\r\n");
                const cur_loc = if (ip < chunk.source_map.items.len) chunk.source_map.items[ip] else bytecode.SourceLocation{ .start_offset = 0, .end_offset = 0, .line = 0, .column = 0 };
                if (cmd.len == 0 or std.mem.eql(u8, cmd, "n") or std.mem.eql(u8, cmd, "next")) {
                    debugger.beginLineStep(.over, vm.frame_top, ip, cur_loc.line, cur_loc.source_id);
                    vm.resumable_ip = ip;
                    break;
                } else if (std.mem.eql(u8, cmd, "s") or std.mem.eql(u8, cmd, "step")) {
                    debugger.beginLineStep(.into, vm.frame_top, ip, cur_loc.line, cur_loc.source_id);
                    vm.resumable_ip = ip;
                    break;
                } else if (std.mem.eql(u8, cmd, "si")) {
                    debugger.beginStep(.into, vm.frame_top, ip);
                    vm.resumable_ip = ip;
                    break;
                } else if (std.mem.eql(u8, cmd, "o") or std.mem.eql(u8, cmd, "out")) {
                    debugger.beginLineStep(.out, vm.frame_top, ip, cur_loc.line, cur_loc.source_id);
                    vm.resumable_ip = ip;
                    break;
                } else if (std.mem.eql(u8, cmd, "c") or std.mem.eql(u8, cmd, "continue")) {
                    debugger.continueExecution();
                    vm.resumable_ip = ip;
                    break;
                } else if (std.mem.eql(u8, cmd, "p") or std.mem.eql(u8, cmd, "stack")) {
                    printState(&vm);
                } else if (std.mem.eql(u8, cmd, "bt")) {
                    printBacktrace(&vm, chunk, sources);
                } else if (std.mem.eql(u8, cmd, "l") or std.mem.eql(u8, cmd, "list")) {
                    showPause(&vm, chunk, sources, ip);
                } else if (std.mem.startsWith(u8, cmd, "b ")) {
                    const num = std.mem.trim(u8, cmd[2..], " \t");
                    const line_no = std.fmt.parseInt(usize, num, 10) catch {
                        std.debug.print("invalid line number: {s}\n", .{num});
                        continue;
                    };
                    if (debugger.addSourceBreakpoint(chunk, line_no)) |id| {
                        std.debug.print("Breakpoint #{d} set at line {d}\n", .{ id, line_no });
                    } else |_| {
                        std.debug.print("No executable code at line {d}\n", .{line_no});
                    }
                } else if (std.mem.eql(u8, cmd, "q") or std.mem.eql(u8, cmd, "quit")) {
                    return;
                } else {
                    const fmt = std.fmt.bufPrint(&line_buf, "Unknown command '{s}'. Try: b <line>, s, n, o, c, p, bt, l, q\n", .{cmd}) catch "";
                    std.debug.print("{s}", .{fmt});
                }
            }
        }
    }
}

fn showPause(vm: *const Vm, chunk: *const bytecode.Chunk, sources: *const SourceManager, ip: usize) void {
    _ = vm;
    var buf: [192]u8 = undefined;
    const dis = debug_mod.formatInstruction(&buf, chunk, ip) catch "<invalid>";
    std.debug.print("Paused at {s}\n", .{dis});
    if (ip < chunk.source_map.items.len) {
        const loc = chunk.source_map.items[ip];
        if (sources.get(@fromBackingInt(@intCast(loc.source_id)))) |src| {
            var it = std.mem.splitScalar(u8, src.text, '\n');
            var cur: usize = 1;
            while (it.next()) |line| : (cur += 1) {
                if (cur + 1 >= loc.line and cur <= loc.line + 1) {
                    const marker = if (cur == loc.line) "->" else "  ";
                    std.debug.print("{s} {d:>4} | {s}\n", .{ marker, cur, std.mem.trimEnd(u8, line, "\r") });
                }
            }
        }
    }
}

fn printState(vm: *const Vm) void {
    std.debug.print("Stack ({d}): [", .{vm.stack_top});
    for (vm.stack[0..vm.stack_top], 0..) |val, idx| {
        if (idx > 0) std.debug.print(", ", .{});
        printValue(vm, val);
    }
    std.debug.print("]\n", .{});
    const frame = &vm.frames[vm.frame_top];
    std.debug.print("Locals (frame {d}): ", .{vm.frame_top});
    for (frame.localsConstSlice(), 0..) |val, idx| {
        std.debug.print("${d}=", .{idx});
        printValue(vm, val);
        std.debug.print(" ", .{});
    }
    std.debug.print("\n", .{});
}

fn printBacktrace(vm: *const Vm, chunk: *const bytecode.Chunk, sources: *const SourceManager) void {
    if (vm.trace_count == 0) {
        std.debug.print("  #0 <module>\n", .{});
        return;
    }
    var i = vm.trace_count;
    while (i > 0) {
        i -= 1;
        const frame = vm.trace[i];
        const loc = if (frame.instruction < chunk.source_map.items.len) chunk.source_map.items[frame.instruction] else bytecode.SourceLocation{ .start_offset = 0, .end_offset = 0, .line = 0, .column = 0 };
        const name = if (sources.get(@fromBackingInt(@intCast(loc.source_id)))) |s| s.name else "<module>";
        std.debug.print("  #{d} {s} ({s}:{d}:{d})\n", .{ vm.trace_count - 1 - i, frame.function, name, loc.line, loc.column });
    }
}

fn printValue(vm: *const Vm, value: @import("kirana_vm").RuntimeValue) void {
    if (vm.stringSlice(value)) |s| {
        std.debug.print("\"{s}\"", .{s});
    } else if (value.isInt()) {
        std.debug.print("{d}", .{value.asInt()});
    } else if (value.isBool()) {
        std.debug.print("{s}", .{if (value.asBool()) "true" else "false"});
    } else if (value.isFloat()) {
        std.debug.print("{d}", .{value.asFloat()});
    } else if (value.isNil()) {
        std.debug.print("none", .{});
    } else {
        std.debug.print("<{s}>", .{if (value.handleKind()) |k| @tagName(k) else "value"});
    }
}
