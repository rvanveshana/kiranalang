const std = @import("std");
const diagnostics = @import("kirana_diagnostics");
const bytecode = @import("kirana_bytecode");

pub const DiagnosticFormat = enum { human, compact, json };

pub const LogLevel = enum(u8) {
    err = 0,
    warn = 1,
    info = 2,
    debug = 3,
    trace = 4,

    pub fn parse(text: []const u8) ?LogLevel {
        if (std.ascii.eqlIgnoreCase(text, "error") or std.ascii.eqlIgnoreCase(text, "err")) return .err;
        if (std.ascii.eqlIgnoreCase(text, "warn") or std.ascii.eqlIgnoreCase(text, "warning")) return .warn;
        if (std.ascii.eqlIgnoreCase(text, "info")) return .info;
        if (std.ascii.eqlIgnoreCase(text, "debug")) return .debug;
        if (std.ascii.eqlIgnoreCase(text, "trace")) return .trace;
        return null;
    }

    pub fn label(self: LogLevel) []const u8 {
        return switch (self) {
            .err => "ERROR",
            .warn => "WARN",
            .info => "INFO",
            .debug => "DEBUG",
            .trace => "TRACE",
        };
    }
};

pub const Logger = struct {
    level: LogLevel = .err,

    pub fn log(self: Logger, level: LogLevel, scope: []const u8, comptime fmt: []const u8, args: anytype) void {
        if (@backingInt(level) > @backingInt(self.level)) return;
        std.debug.print("[kirana:{s}:{s}] " ++ fmt ++ "\n", .{ level.label(), scope } ++ args);
    }
};

pub fn lexErrorMessage(err: anyerror) []const u8 {
    return switch (err) {
        error.UnterminatedString => "UnterminatedString: string literal was not closed before end of line or file",
        error.InvalidNumber => "InvalidNumber: malformed numeric literal",
        error.InvalidIndentation => "InvalidIndentation: inconsistent indentation level",
        error.UnexpectedCharacter => "UnexpectedCharacter: unsupported character in source code",
        error.InvalidEscape => "InvalidEscape: unknown escape sequence inside string literal",
        error.InvalidUtf8 => "InvalidUtf8: source file contains invalid UTF-8 bytes",
        else => @errorName(err),
    };
}

pub fn lexErrorHint(err: anyerror) ?[]const u8 {
    return switch (err) {
        error.UnterminatedString => "close the string with a matching quote (\" or ') or triple-quote (\"\"\")",
        error.InvalidIndentation => "use consistent 4-space indentation for blocks",
        error.InvalidNumber => "check digits, decimal points, or underscores in the number",
        else => null,
    };
}

pub fn parseErrorMessage(err: anyerror) []const u8 {
    return switch (err) {
        error.UnexpectedToken => "UnexpectedToken: unexpected syntax token in this position",
        error.ExpectedColon => "ExpectedColon: missing ':' at the end of block header",
        error.ExpectedIndent => "ExpectedIndent: expected an indented block after ':'",
        error.ExpectedExpression => "ExpectedExpression: expected a value or expression here",
        error.ExpectedIdentifier => "ExpectedIdentifier: expected a variable, function, or class name",
        else => @errorName(err),
    };
}

pub fn parseErrorHint(err: anyerror) ?[]const u8 {
    return switch (err) {
        error.ExpectedColon => "add ':' after if/for/while/def/class headers",
        error.ExpectedIndent => "indent the body of the block by 4 spaces",
        error.UnexpectedToken => "check for missing parentheses, commas, or mismatched language profile (--lang en|kn)",
        else => null,
    };
}

pub fn moduleErrorMessage(err: anyerror) []const u8 {
    return switch (err) {
        error.FileNotFound => "FileNotFound: imported module file was not found",
        error.CircularImport => "CircularImport: cyclic import chain detected between modules",
        error.MissingExport => "MissingExport: requested symbol is not exported by the target module",
        error.InvalidImportPath => "InvalidImportPath: module path is malformed",
        else => @errorName(err),
    };
}

pub fn moduleErrorHint(err: anyerror) ?[]const u8 {
    return switch (err) {
        error.FileNotFound => "verify the module name and run from the project root so lib/kirana/ is on the search path",
        error.CircularImport => "extract shared definitions into a separate module to break the cycle",
        else => null,
    };
}

pub fn compilerErrorMessage(err: anyerror) []const u8 {
    return switch (err) {
        error.InvalidName => "InvalidName: undefined variable, function, or class name",
        error.TypeMismatch => "TypeMismatch: value type does not match the declared type annotation",
        error.ArgumentCountMismatch => "ArgumentCountMismatch: wrong number of arguments passed to function or method",
        error.UnknownMethod => "UnknownMethod: method does not exist on this class or object",
        error.UnexpectedKeywordArgument => "UnexpectedKeywordArgument: function does not accept keyword arguments (**kwargs)",
        error.PrivateAccess => "PrivateAccess: cannot access a private method from outside its class",
        error.BreakOutsideLoop => "BreakOutsideLoop: 'break' can only be used inside a while or for loop",
        error.ContinueOutsideLoop => "ContinueOutsideLoop: 'continue' can only be used inside a while or for loop",
        error.UnsupportedExpression => "UnsupportedExpression: this expression construct is not supported by the compiler",
        error.UnsupportedOperator => "UnsupportedOperator: this operator is not supported for the given operands",
        error.InvalidExpression => "InvalidExpression: malformed expression shape",
        error.InvalidFunction => "InvalidFunction: invalid function declaration, call, or signature",
        error.InvalidParameter => "InvalidParameter: invalid function parameter declaration",
        error.DuplicateDefinition => "DuplicateDefinition: symbol was already declared in this scope",
        error.TooManyLocals => "TooManyLocals: function exceeds the maximum number of local variables",
        else => @errorName(err),
    };
}

pub fn compilerErrorHint(err: anyerror) ?[]const u8 {
    return switch (err) {
        error.InvalidName => "check spelling, define the name before use, or import it from a module",
        error.TypeMismatch => "ensure the assigned or passed value matches the annotated type",
        error.ArgumentCountMismatch => "check the function/method signature and pass the expected number of arguments",
        error.UnknownMethod => "verify the method name and ensure it is declared with 'public def' / 'saarva kriya' / 'ಸಾರ್ವ ಕ್ರಿಯೆ' inside the class",
        error.PrivateAccess => "mark the method 'public' ('saarva' / 'ಸಾರ್ವ') to call it from outside the class",
        error.BreakOutsideLoop, error.ContinueOutsideLoop => "move this statement inside a 'while' or 'for' loop",
        else => null,
    };
}

pub fn runtimeErrorHint(err: anyerror) ?[]const u8 {
    return switch (err) {
        error.DivisionByZero => "guard the divisor against 0 before dividing",
        error.InvalidIndex => "check list/string length with .length() / .gatra() before indexing",
        error.MissingKey => "check if the key exists or provide a default before dictionary lookup",
        error.TypeGuardFailed => "verify argument types match the function parameter annotations",
        error.IntegerOutOfRange => "KiranaLang integers are 48-bit signed values (-140737488355328..140737488355327)",
        error.CallStackOverflow => "check recursive functions for a missing base case",
        error.IoError => "verify the file path exists and is readable/writable",
        error.JsonError => "verify the input is valid JSON syntax",
        error.TimedOut => "increase the timeout or check network/task responsiveness",
        else => null,
    };
}

pub fn tokenLocation(token: anytype) bytecode.SourceLocation {
    return .{ .start_offset = token.start_offset, .end_offset = token.end_offset, .line = token.line, .column = token.column };
}

pub fn print(allocator: std.mem.Allocator, format: DiagnosticFormat, source_name: []const u8, source: []const u8, code: []const u8, message: []const u8, location: bytecode.SourceLocation) void {
    printWithNote(allocator, format, source_name, source, code, message, null, location);
}

pub fn printWithNote(allocator: std.mem.Allocator, format: DiagnosticFormat, source_name: []const u8, source: []const u8, code: []const u8, message: []const u8, note: ?[]const u8, location: bytecode.SourceLocation) void {
    const line = if (location.line == 0) 1 else location.line;
    const offset = sourceOffsetForLine(source, line, location.start_offset);
    const line_start = if (std.mem.lastIndexOfScalar(u8, source[0..offset], '\n')) |index| index + 1 else 0;
    const diagnostic = diagnostics.Diagnostic{
        .code = code,
        .severity = .err,
        .message = message,
        .note = note,
        .primary = .{
            .start_offset = offset,
            .end_offset = @min(offset + @max(location.end_offset -| location.start_offset, 1), source.len),
            .line = line,
            .column = if (location.column == 0) offset - line_start + 1 else location.column,
        },
    };
    const rendered = switch (format) {
        .human => diagnostics.renderHuman(allocator, source_name, source, diagnostic),
        .compact => diagnostics.renderCompact(allocator, source_name, diagnostic),
        .json => diagnostics.renderJson(allocator, source_name, diagnostic),
    } catch {
        std.debug.print("{s}[{s}]: {s}\n", .{ diagnostics.severityName(.err), code, message });
        return;
    };
    defer allocator.free(rendered);
    std.debug.print("{s}", .{rendered});
}

fn excerptForLine(source: []const u8, target_line: usize) []const u8 {
    if (target_line == 0) return "";
    var current: usize = 1;
    var start: usize = 0;
    while (start <= source.len) {
        const end = std.mem.indexOfScalarPos(u8, source, start, '\n') orelse source.len;
        if (current == target_line) return std.mem.trim(u8, source[start..end], " \t\r");
        if (end >= source.len) break;
        start = end + 1;
        current += 1;
    }
    return "";
}

/// Renders a Python-style traceback with file, line, function name, and
/// trimmed source excerpt for each call frame, plus locals in debug mode.
pub fn printTraceback(vm: anytype, chunk: *const bytecode.Chunk, sources: anytype, fallback_source: anytype, show_locals: bool) void {
    if (vm.trace_count == 0 and !show_locals) return;
    std.debug.print("Traceback (most recent call last):\n", .{});
    if (vm.trace_count == 0) {
        const loc = if (vm.fault_ip < chunk.source_map.items.len) chunk.source_map.items[vm.fault_ip] else bytecode.SourceLocation{ .start_offset = 0, .end_offset = 0, .line = 1, .column = 1 };
        const origin = sources.get(@fromBackingInt(@intCast(loc.source_id))) orelse fallback_source;
        std.debug.print("  File \"{s}:{d}:{d}\", in <module>\n", .{ origin.name, loc.line, loc.column });
        const line_text = excerptForLine(origin.text, loc.line);
        if (line_text.len > 0) std.debug.print("    {s}\n", .{line_text});
    } else {
        var idx: usize = 0;
        while (idx < vm.trace_count) : (idx += 1) {
            const frame = vm.trace[idx];
            const loc = if (frame.instruction < chunk.source_map.items.len) chunk.source_map.items[frame.instruction] else bytecode.SourceLocation{ .start_offset = 0, .end_offset = 0, .line = 0, .column = 0 };
            const origin = sources.get(@fromBackingInt(@intCast(loc.source_id))) orelse fallback_source;
            std.debug.print("  File \"{s}:{d}:{d}\", in {s}\n", .{ origin.name, loc.line, loc.column, frame.function });
            const line_text = excerptForLine(origin.text, loc.line);
            if (line_text.len > 0) std.debug.print("    {s}\n", .{line_text});
        }
    }
    if (show_locals) {
        std.debug.print("Debug snapshot (ip={d}, frame={d}, stack_depth={d}):\n", .{ vm.fault_ip, vm.frame_top, vm.stack_top });
        const frame = &vm.frames[vm.frame_top];
        const locals = frame.localsConstSlice();
        if (locals.len > 0) {
            const fn_info: ?bytecode.FunctionInfo = if (frame.function_index) |fi| (if (fi < chunk.functions.items.len) chunk.functions.items[fi] else null) else null;
            const has_receiver = frame.owner_class != null;
            std.debug.print("  locals:", .{});
            for (locals, 0..) |val, slot| {
                var slot_name: ?[]const u8 = null;
                if (has_receiver and slot == 0) {
                    slot_name = "self";
                } else if (fn_info) |fi| {
                    const param_idx = if (has_receiver) slot - 1 else slot;
                    if (param_idx < fi.arity and param_idx < fi.param_names.len and fi.param_names[param_idx].len > 0) {
                        slot_name = fi.param_names[param_idx];
                    }
                }
                if (slot_name) |sname| {
                    std.debug.print(" {s}=", .{sname});
                } else {
                    std.debug.print(" ${d}=", .{slot});
                }
                if (vm.stringSlice(val)) |s| {
                    std.debug.print("\"{s}\"", .{s});
                } else if (val.isInt()) {
                    std.debug.print("{d}", .{val.asInt()});
                } else if (val.isBool()) {
                    std.debug.print("{s}", .{if (val.asBool()) "true" else "false"});
                } else if (val.isFloat()) {
                    std.debug.print("{d}", .{val.asFloat()});
                } else if (val.isNil()) {
                    std.debug.print("none", .{});
                } else {
                    std.debug.print("<{s}>", .{if (val.handleKind()) |k| @tagName(k) else "value"});
                }
            }
            std.debug.print("\n", .{});
        }
    }
}

fn sourceOffsetForLine(source: []const u8, line: usize, suggested: usize) usize {
    var current_line: usize = 1;
    var offset: usize = 0;
    while (offset < source.len and current_line < line) : (offset += 1) {
        if (source[offset] == '\n') current_line += 1;
    }
    if (suggested < source.len) {
        var suggested_line: usize = 1;
        for (source[0..suggested]) |character| {
            if (character == '\n') suggested_line += 1;
        }
        if (suggested_line == line) return suggested;
    }
    while (offset < source.len and (source[offset] == ' ' or source[offset] == '\t')) offset += 1;
    return offset;
}
