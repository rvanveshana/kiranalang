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
        error.UnterminatedString => "SyntaxError: unterminated string literal",
        error.InvalidNumber => "SyntaxError: invalid numeric literal",
        error.InvalidIndentation => "IndentationError: unindent does not match any outer indentation level",
        error.TabIndentation => "IndentationError: inconsistent use of tabs and spaces in indentation",
        error.UnexpectedCharacter => "SyntaxError: invalid character in source code",
        error.InvalidEscape => "SyntaxError: invalid escape sequence in string literal",
        error.InvalidUtf8 => "SyntaxError: source file contains invalid UTF-8 bytes",
        error.MixedLanguageKeyword => "SyntaxError: keyword belongs to a different language profile",
        else => @errorName(err),
    };
}

pub fn lexErrorHint(err: anyerror) ?[]const u8 {
    return switch (err) {
        error.UnterminatedString => "close the string with a matching quote (\" or ') or triple-quote (\"\"\")",
        error.InvalidIndentation, error.TabIndentation => "use consistent 4-space indentation for blocks",
        error.InvalidNumber => "check digits, decimal points, or underscores in the number",
        error.MixedLanguageKeyword => "add `# kirana: language=en|kn|knu` on line 1 or pass `--lang en|kn|knu`",
        else => null,
    };
}

pub fn parseErrorMessage(err: anyerror) []const u8 {
    return switch (err) {
        error.UnexpectedToken => "SyntaxError: invalid syntax (unexpected token)",
        error.ExpectedColon => "SyntaxError: expected ':' at the end of block header",
        error.ExpectedIndent, error.MissingSuite => "IndentationError: expected an indented block after ':'",
        error.ExpectedExpression => "SyntaxError: expected an expression here",
        error.ExpectedIdentifier, error.MissingName => "SyntaxError: expected an identifier (variable, function, or class name)",
        error.UnterminatedCall => "SyntaxError: '(' was never closed in function call",
        else => @errorName(err),
    };
}

pub fn parseDiagnosticMessage(raw: []const u8) []const u8 {
    if (std.mem.eql(u8, raw, "MissingSuite") or std.mem.eql(u8, raw, "ExpectedIndent")) {
        return "IndentationError: expected an indented block after ':'";
    }
    if (std.mem.eql(u8, raw, "ExpectedColon") or std.mem.eql(u8, raw, "MissingColon")) {
        return "SyntaxError: expected ':' at the end of block header";
    }
    if (std.mem.eql(u8, raw, "MissingName") or std.mem.eql(u8, raw, "ExpectedIdentifier")) {
        return "SyntaxError: expected an identifier (variable, function, or class name)";
    }
    if (std.mem.eql(u8, raw, "UnexpectedToken")) {
        return "SyntaxError: invalid syntax (unexpected token)";
    }
    if (std.mem.eql(u8, raw, "UnterminatedCall")) {
        return "SyntaxError: '(' was never closed in function call";
    }
    if (std.mem.eql(u8, raw, "ExpectedExpression")) {
        return "SyntaxError: expected an expression here";
    }
    return raw;
}

pub fn parseErrorHint(err: anyerror) ?[]const u8 {
    return switch (err) {
        error.ExpectedColon => "add ':' after if/elif/else/for/while/def/class/try/with headers",
        error.ExpectedIndent, error.MissingSuite => "indent the body of the block by 4 spaces (or add 'pass')",
        error.UnexpectedToken => "check for missing operators, commas, parentheses, or a mismatched language profile (--lang en|kn|knu)",
        error.UnterminatedCall => "add the matching ')' to close the argument list",
        else => null,
    };
}

pub fn moduleErrorMessage(err: anyerror) []const u8 {
    return switch (err) {
        error.FileNotFound => "ModuleNotFoundError: could not find imported module",
        error.CircularImport => "ImportError: circular import detected between modules",
        error.MissingExport => "ImportError: cannot import requested name from target module",
        error.InvalidImportPath => "ImportError: malformed module import path",
        else => @errorName(err),
    };
}

pub fn moduleErrorHint(err: anyerror) ?[]const u8 {
    return switch (err) {
        error.FileNotFound => "check the module name, kirana.json paths, or KIRANA_LIB_DIRS / KIRANA_STDLIB_DIR",
        error.CircularImport => "extract shared definitions into a separate module to break the import cycle",
        error.MissingExport => "verify the symbol spelling and that it is defined at top level in the imported module",
        else => null,
    };
}

pub fn compilerErrorMessage(err: anyerror) []const u8 {
    return switch (err) {
        error.InvalidName => "NameError: undefined variable, function, or class name",
        error.TypeMismatch => "TypeError: value type does not match the declared type annotation",
        error.ArgumentCountMismatch => "TypeError: wrong number of arguments passed to function or method",
        error.UnknownMethod => "AttributeError: object has no such method",
        error.UnexpectedKeywordArgument => "TypeError: function does not accept keyword arguments (**kwargs)",
        error.PrivateAccess => "AttributeError: cannot access a private method from outside its class",
        error.BreakOutsideLoop => "SyntaxError: 'break' outside loop",
        error.ContinueOutsideLoop => "SyntaxError: 'continue' outside loop",
        error.UnsupportedExpression => "SyntaxError: unsupported expression construct",
        error.UnsupportedOperator => "TypeError: unsupported operand type(s) for operator",
        error.InvalidExpression => "SyntaxError: malformed expression",
        error.InvalidFunction => "SyntaxError: invalid function declaration, call, or signature",
        error.InvalidParameter => "SyntaxError: invalid function parameter declaration",
        error.DuplicateDefinition => "SyntaxError: duplicate definition in the same scope",
        error.TooManyLocals => "SyntaxError: function exceeds maximum number of local variables",
        else => @errorName(err),
    };
}

pub fn compilerErrorHint(err: anyerror) ?[]const u8 {
    return switch (err) {
        error.InvalidName => "check spelling, define the name before use, or import it from a module",
        error.TypeMismatch => "ensure the assigned or passed value matches the annotated type",
        error.ArgumentCountMismatch => "check the function/method signature and pass the expected number of arguments",
        error.UnknownMethod => "verify the method name and ensure it is declared on the class without a leading '_' if called externally",
        error.PrivateAccess => "members starting with '_' are private to their class — rename without '_' or expose a public method",
        error.BreakOutsideLoop, error.ContinueOutsideLoop => "move this statement inside a 'while' or 'for' loop",
        else => null,
    };
}

pub fn runtimeErrorHint(err: anyerror) ?[]const u8 {
    return switch (err) {
        error.DivisionByZero => "guard the divisor against 0 before dividing",
        error.InvalidIndex => "check list/string length with .length() / .gatra() before indexing",
        error.MissingKey => "check if the key exists with .contains(key) before dictionary lookup",
        error.TypeGuardFailed => "verify argument types match the function parameter annotations or conversion input",
        error.IntegerOutOfRange => "KiranaLang integers are 48-bit signed values (-140737488355328..140737488355327)",
        error.CallStackOverflow => "check recursive functions for a missing or unreachable base case",
        error.IoError => "verify the file path exists and is readable/writable",
        error.JsonError => "verify the input is valid JSON syntax",
        error.TimedOut => "increase the timeout or check network/process responsiveness",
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
    printWithSeverity(allocator, format, .err, source_name, source, code, message, note, location);
}

pub fn printWarningWithNote(allocator: std.mem.Allocator, format: DiagnosticFormat, source_name: []const u8, source: []const u8, code: []const u8, message: []const u8, note: ?[]const u8, location: bytecode.SourceLocation) void {
    printWithSeverity(allocator, format, .warning, source_name, source, code, message, note, location);
}

fn printWithSeverity(allocator: std.mem.Allocator, format: DiagnosticFormat, severity: diagnostics.Severity, source_name: []const u8, source: []const u8, code: []const u8, message: []const u8, note: ?[]const u8, location: bytecode.SourceLocation) void {
    const line = if (location.line == 0) 1 else location.line;
    const offset = sourceOffsetForLine(source, line, location.start_offset);
    const line_start = if (std.mem.lastIndexOfScalar(u8, source[0..offset], '\n')) |index| index + 1 else 0;
    const diagnostic = diagnostics.Diagnostic{
        .code = code,
        .severity = severity,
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
        std.debug.print("{s}[{s}]: {s}\n", .{ diagnostics.severityName(severity), code, message });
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

fn rawLineForLine(source: []const u8, target_line: usize) []const u8 {
    if (target_line == 0) return "";
    var current: usize = 1;
    var start: usize = 0;
    while (start <= source.len) {
        const end = std.mem.indexOfScalarPos(u8, source, start, '\n') orelse source.len;
        if (current == target_line) return std.mem.trimEnd(u8, source[start..end], "\r");
        if (end >= source.len) break;
        start = end + 1;
        current += 1;
    }
    return "";
}

fn printFrameCaret(raw_line: []const u8, col: usize, span_width: usize) void {
    const trimmed_lead = std.mem.indexOfNone(u8, raw_line, " \t") orelse 0;
    const trimmed = std.mem.trim(u8, raw_line, " \t\r");
    if (trimmed.len == 0) return;
    std.debug.print("    {s}\n", .{trimmed});
    if (col > 0) {
        const rel_col = if (col - 1 >= trimmed_lead) col - 1 - trimmed_lead else 0;
        const pad = @min(rel_col, trimmed.len);
        const width = @max(@min(span_width, @max(trimmed.len -| pad, 1)), 1);
        std.debug.print("    ", .{});
        var i: usize = 0;
        while (i < pad) : (i += 1) std.debug.print(" ", .{});
        std.debug.print("^", .{});
        var w: usize = 1;
        while (w < width) : (w += 1) std.debug.print("~", .{});
        std.debug.print("\n", .{});
    }
}

fn cleanFunctionName(name: []const u8) []const u8 {
    if (std.mem.startsWith(u8, name, "@m")) {
        if (std.mem.indexOfScalar(u8, name, ':')) |colon| return name[colon + 1 ..];
    }
    return name;
}

/// Renders a Python 3.11+-style traceback (most recent call last) with
/// `File "...", line N, in <fn>`, source excerpt, `^~~~` caret underline on
/// the faulting frame, plus the final `ErrorType: message` and `hint:` line.
pub fn printPythonRuntimeError(vm: anytype, chunk: *const bytecode.Chunk, sources: anytype, fallback_source: anytype, primary_msg: []const u8, hint: ?[]const u8, show_locals: bool) void {
    std.debug.print("Traceback (most recent call last):\n", .{});
    const fault_loc = if (vm.fault_ip < chunk.source_map.items.len)
        chunk.source_map.items[vm.fault_ip]
    else
        bytecode.SourceLocation{ .start_offset = 0, .end_offset = 1, .line = 1, .column = 1 };

    if (vm.trace_count == 0) {
        const origin = sources.get(@fromBackingInt(@intCast(fault_loc.source_id))) orelse fallback_source;
        const line_no = @max(fault_loc.line, 1);
        std.debug.print("  File \"{s}\", line {d}, in <module>\n", .{ origin.name, line_no });
        const raw = rawLineForLine(origin.text, line_no);
        const span_w = @max(fault_loc.end_offset -| fault_loc.start_offset, 1);
        printFrameCaret(raw, fault_loc.column, span_w);
    } else {
        var idx: usize = 0;
        while (idx < vm.trace_count) {
            const frame = vm.trace[idx];
            const loc = if (frame.instruction < chunk.source_map.items.len)
                chunk.source_map.items[frame.instruction]
            else
                fault_loc;
            const origin = sources.get(@fromBackingInt(@intCast(loc.source_id))) orelse fallback_source;
            const line_no = @max(loc.line, 1);
            const fname = cleanFunctionName(frame.function);
            // Collapse consecutive identical recursive frames (Python 3.11+ style)
            var repeat_count: usize = 1;
            while (idx + repeat_count < vm.trace_count) : (repeat_count += 1) {
                const next_f = vm.trace[idx + repeat_count];
                const next_loc = if (next_f.instruction < chunk.source_map.items.len) chunk.source_map.items[next_f.instruction] else fault_loc;
                if (@max(next_loc.line, 1) != line_no or !std.mem.eql(u8, cleanFunctionName(next_f.function), fname)) break;
            }
            std.debug.print("  File \"{s}\", line {d}, in {s}\n", .{ origin.name, line_no, fname });
            const raw = rawLineForLine(origin.text, line_no);
            const is_last = (idx + repeat_count == vm.trace_count);
            if (is_last and repeat_count == 1) {
                const span_w = @max(loc.end_offset -| loc.start_offset, 1);
                printFrameCaret(raw, loc.column, span_w);
            } else {
                const trimmed = std.mem.trim(u8, raw, " \t\r");
                if (trimmed.len > 0) std.debug.print("    {s}\n", .{trimmed});
                if (repeat_count > 1) {
                    std.debug.print("  [Previous line repeated {d} more time{s}]\n", .{ repeat_count - 1, if (repeat_count - 1 == 1) "" else "s" });
                }
            }
            idx += repeat_count;
        }
    }
    std.debug.print("{s}\n", .{primary_msg});
    if (hint) |h| std.debug.print("  hint: {s}\n", .{h});
    if (show_locals) {
        printLocalsSnapshot(vm, chunk);
    }
}

/// Renders a Python-style traceback with file, line, function name, and
/// trimmed source excerpt for each call frame, plus locals in debug mode.
pub fn printTraceback(vm: anytype, chunk: *const bytecode.Chunk, sources: anytype, fallback_source: anytype, show_locals: bool) void {
    if (vm.trace_count == 0 and !show_locals) return;
    std.debug.print("Traceback (most recent call last):\n", .{});
    if (vm.trace_count == 0) {
        const loc = if (vm.fault_ip < chunk.source_map.items.len) chunk.source_map.items[vm.fault_ip] else bytecode.SourceLocation{ .start_offset = 0, .end_offset = 0, .line = 1, .column = 1 };
        const origin = sources.get(@fromBackingInt(@intCast(loc.source_id))) orelse fallback_source;
        std.debug.print("  File \"{s}\", line {d}, in <module>\n", .{ origin.name, @max(loc.line, 1) });
        const line_text = excerptForLine(origin.text, loc.line);
        if (line_text.len > 0) std.debug.print("    {s}\n", .{line_text});
    } else {
        var idx: usize = 0;
        while (idx < vm.trace_count) : (idx += 1) {
            const frame = vm.trace[idx];
            const loc = if (frame.instruction < chunk.source_map.items.len) chunk.source_map.items[frame.instruction] else bytecode.SourceLocation{ .start_offset = 0, .end_offset = 0, .line = 0, .column = 0 };
            const origin = sources.get(@fromBackingInt(@intCast(loc.source_id))) orelse fallback_source;
            std.debug.print("  File \"{s}\", line {d}, in {s}\n", .{ origin.name, @max(loc.line, 1), cleanFunctionName(frame.function) });
            const line_text = excerptForLine(origin.text, loc.line);
            if (line_text.len > 0) std.debug.print("    {s}\n", .{line_text});
        }
    }
    if (show_locals) {
        printLocalsSnapshot(vm, chunk);
    }
}

fn printLocalsSnapshot(vm: anytype, chunk: *const bytecode.Chunk) void {
    std.debug.print("Debug snapshot (ip={d}, frame={d}, stack_depth={d}):\n", .{ vm.fault_ip, vm.frame_top, vm.stack_top });
    const frame = &vm.frames[vm.frame_top];
    const locals = frame.localsConstSlice();
    if (locals.len > 0) {
        const fn_info: ?bytecode.FunctionInfo = if (frame.function_index) |fi| (if (fi < chunk.functions.items.len) chunk.functions.items[fi] else null) else null;
        const has_receiver = frame.owner_class != null;
        std.debug.print("  locals:", .{});
        for (locals, 0..) |val, slot| {
            var slot_name: ?[]const u8 = null;
            if (fn_info) |fi| {
                if (slot < fi.local_names.len and fi.local_names[slot].len > 0) {
                    slot_name = cleanFunctionName(fi.local_names[slot]);
                } else if (has_receiver and slot == 0) {
                    slot_name = "self";
                } else {
                    const param_idx = if (has_receiver) slot - 1 else slot;
                    if (param_idx < fi.arity and param_idx < fi.param_names.len and fi.param_names[param_idx].len > 0) {
                        slot_name = cleanFunctionName(fi.param_names[param_idx]);
                    }
                }
            } else if (slot < chunk.top_level_locals.items.len and chunk.top_level_locals.items[slot].len > 0) {
                slot_name = cleanFunctionName(chunk.top_level_locals.items[slot]);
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
