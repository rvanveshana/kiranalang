const std = @import("std");

/// Canonical KiranaLang formatter. Preserves string literals (including
/// multiline triple-quoted strings) and comments verbatim while normalizing:
/// - Line endings (LF) and trailing whitespace
/// - Block indentation to canonical 4-space levels
/// - Spacing inside `(...)` / `[...]`, before `:` / `,`, after `,` / `:`,
///   and around assignment / comparison / arrow operators.
pub fn format(allocator: std.mem.Allocator, source: []const u8) ![]u8 {
    if (source.len == 0) return allocator.dupe(u8, "");
    const literal = try literalBytes(allocator, source);
    defer allocator.free(literal);

    var output: std.ArrayListUnmanaged(u8) = .empty;
    errdefer output.deinit(allocator);

    var indent_stack: [64]usize = undefined;
    indent_stack[0] = 0;
    var indent_depth: usize = 1;

    var cursor: usize = 0;
    while (cursor < source.len) {
        const line_start = cursor;
        while (cursor < source.len and source[cursor] != '\n' and source[cursor] != '\r') cursor += 1;
        var line_end = cursor;

        // Strip trailing non-literal whitespace
        while (line_end > line_start and !literal[line_end - 1] and (source[line_end - 1] == ' ' or source[line_end - 1] == '\t')) {
            line_end -= 1;
        }

        // If this line starts inside a multiline string literal, preserve its content verbatim
        if (line_start < literal.len and literal[line_start]) {
            try output.appendSlice(allocator, source[line_start..line_end]);
            if (cursor < source.len and literal[cursor]) {
                try output.append(allocator, source[cursor]);
                if (source[cursor] == '\r' and cursor + 1 < source.len and source[cursor + 1] == '\n') try output.append(allocator, '\n');
            } else {
                try output.append(allocator, '\n');
            }
            if (cursor < source.len and source[cursor] == '\r') cursor += 1;
            if (cursor < source.len and source[cursor] == '\n') cursor += 1;
            continue;
        }

        // Measure raw leading indentation (tab = 4 columns)
        var content = line_start;
        var raw_indent: usize = 0;
        while (content < line_end and (source[content] == ' ' or source[content] == '\t')) : (content += 1) {
            raw_indent += if (source[content] == '\t') 4 else 1;
        }

        if (content == line_end) {
            // Blank line
            try output.append(allocator, '\n');
        } else {
            // Normalize indentation level to exact 4-space multiples
            const level = updateIndentLevel(&indent_stack, &indent_depth, raw_indent);
            var s: usize = 0;
            while (s < level * 4) : (s += 1) try output.append(allocator, ' ');

            // Format code portion of line (preserving strings & comments)
            try formatCodeLine(allocator, &output, source, literal, content, line_end);
            if (cursor < source.len and literal[cursor]) {
                try output.append(allocator, source[cursor]);
                if (source[cursor] == '\r' and cursor + 1 < source.len and source[cursor + 1] == '\n') try output.append(allocator, '\n');
            } else {
                try output.append(allocator, '\n');
            }
        }

        if (cursor < source.len and source[cursor] == '\r') cursor += 1;
        if (cursor < source.len and source[cursor] == '\n') cursor += 1;
    }
    return output.toOwnedSlice(allocator);
}

fn updateIndentLevel(stack: *[64]usize, depth: *usize, raw_indent: usize) usize {
    if (raw_indent == 0) {
        depth.* = 1;
        return 0;
    }
    const top = stack[depth.* - 1];
    if (raw_indent > top) {
        if (depth.* < stack.len) {
            stack[depth.*] = raw_indent;
            depth.* += 1;
        }
        return depth.* - 1;
    }
    while (depth.* > 1 and raw_indent < stack[depth.* - 1]) {
        depth.* -= 1;
    }
    return depth.* - 1;
}

fn trimTrailingSpaces(out: *std.ArrayListUnmanaged(u8)) void {
    while (out.items.len > 0 and out.items[out.items.len - 1] == ' ') {
        _ = out.pop();
    }
}

fn formatCodeLine(allocator: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), source: []const u8, literal: []const bool, start: usize, end: usize) !void {
    const out_base = out.items.len;
    var i = start;
    while (i < end) {
        // String literal bytes — copy verbatim
        if (literal[i]) {
            try out.append(allocator, source[i]);
            i += 1;
            continue;
        }
        const ch = source[i];
        // Comment — copy rest of line verbatim (with 2 spaces if inline after code)
        if (ch == '#') {
            if (out.items.len > out_base) {
                trimTrailingSpaces(out);
                try out.appendSlice(allocator, "  ");
            }
            try out.appendSlice(allocator, source[i..end]);
            return;
        }
        // Collapse runs of spaces/tabs to a single space
        if (ch == ' ' or ch == '\t') {
            while (i < end and !literal[i] and (source[i] == ' ' or source[i] == '\t')) i += 1;
            if (out.items.len > out_base) {
                const prev = out.items[out.items.len - 1];
                if (prev != ' ' and prev != '(' and prev != '[') {
                    try out.append(allocator, ' ');
                }
            }
            continue;
        }
        // Closing delimiters & punctuation that never want leading space
        if (ch == ')' or ch == ']' or ch == ',') {
            trimTrailingSpaces(out);
            try out.append(allocator, ch);
            i += 1;
            if (ch == ',' and i < end and !literal[i] and source[i] != ' ' and source[i] != '\t' and source[i] != ')' and source[i] != ']' and source[i] != '}') {
                try out.append(allocator, ' ');
            }
            continue;
        }
        // Colon: no space before `:`, single space after `:` if more code follows on same line (type annotation / dict)
        if (ch == ':') {
            trimTrailingSpaces(out);
            try out.append(allocator, ':');
            i += 1;
            // Skip spaces after `:`
            var peek = i;
            while (peek < end and !literal[peek] and (source[peek] == ' ' or source[peek] == '\t')) peek += 1;
            if (peek < end and source[peek] != '#' and source[peek] != ']' and source[peek] != ')') {
                // Only add space if not inside slice like `[0:3]` where prev was digit/ident inside brackets
                const is_slice_colon = isInsideBrackets(out.items[out_base..]);
                if (!is_slice_colon) {
                    try out.append(allocator, ' ');
                    i = peek;
                }
            }
            continue;
        }
        // Three-character operators: `//=`, `**=`, `<<=`, `>>=`
        if (i + 2 < end and !literal[i + 1] and !literal[i + 2]) {
            const n1 = source[i + 1];
            const n2 = source[i + 2];
            const is_three = n2 == '=' and ((ch == '/' and n1 == '/') or (ch == '*' and n1 == '*') or (ch == '<' and n1 == '<') or (ch == '>' and n1 == '>'));
            if (is_three) {
                if (out.items.len > out_base and out.items[out.items.len - 1] != ' ' and out.items[out.items.len - 1] != '(' and out.items[out.items.len - 1] != '[') {
                    try out.append(allocator, ' ');
                }
                try out.appendSlice(allocator, source[i .. i + 3]);
                i += 3;
                while (i < end and !literal[i] and (source[i] == ' ' or source[i] == '\t')) i += 1;
                if (i < end) try out.append(allocator, ' ');
                continue;
            }
        }
        // Two-character operators: `->`, `??`, `:=`, `==`, `!=`, `<=`, `>=`, `+=`, `-=`, `*=`, `/=`, `%=`, `&=`, `|=`, `^=`
        if (i + 1 < end and !literal[i + 1]) {
            const next = source[i + 1];
            const is_two = (ch == '-' and next == '>') or
                (ch == '?' and next == '?') or
                ((ch == '=' or ch == '!' or ch == '<' or ch == '>' or ch == '+' or ch == '-' or ch == '*' or ch == '/' or ch == '%' or ch == '&' or ch == '|' or ch == '^' or ch == ':') and next == '=');
            if (is_two) {
                if (out.items.len > out_base and out.items[out.items.len - 1] != ' ' and out.items[out.items.len - 1] != '(' and out.items[out.items.len - 1] != '[') {
                    try out.append(allocator, ' ');
                }
                try out.append(allocator, ch);
                try out.append(allocator, next);
                i += 2;
                while (i < end and !literal[i] and (source[i] == ' ' or source[i] == '\t')) i += 1;
                if (i < end) try out.append(allocator, ' ');
                continue;
            }
        }
        // Single `=` (assignment or keyword arg, skip when inside `# kirana: language=en` which is already a comment)
        if (ch == '=') {
            if (out.items.len > out_base and out.items[out.items.len - 1] != ' ') {
                try out.append(allocator, ' ');
            }
            try out.append(allocator, '=');
            i += 1;
            while (i < end and !literal[i] and (source[i] == ' ' or source[i] == '\t')) i += 1;
            if (i < end) try out.append(allocator, ' ');
            continue;
        }
        try out.append(allocator, ch);
        i += 1;
    }
    if (end == start or !literal[end - 1]) trimTrailingSpaces(out);
}

fn isInsideBrackets(line_so_far: []const u8) bool {
    var depth: usize = 0;
    for (line_so_far) |c| {
        if (c == '[') depth += 1 else if (c == ']' and depth > 0) depth -= 1;
    }
    return depth > 0;
}

fn literalBytes(allocator: std.mem.Allocator, source: []const u8) ![]bool {
    const mask = try allocator.alloc(bool, source.len);
    @memset(mask, false);
    var index: usize = 0;
    while (index < source.len) {
        if (source[index] == '#') {
            while (index < source.len and source[index] != '\n') index += 1;
        } else if (source[index] == '\'' or source[index] == '"') {
            const start = index;
            const quote = source[index];
            const triple = index + 2 < source.len and source[index + 1] == quote and source[index + 2] == quote;
            const width: usize = if (triple) 3 else 1;
            index += width;
            while (index < source.len) {
                if (source[index] == '\\') {
                    index = @min(index + 2, source.len);
                } else if (source[index] == quote and (!triple or (index + 2 < source.len and source[index + 1] == quote and source[index + 2] == quote))) {
                    index += width;
                    break;
                } else index += 1;
            }
            @memset(mask[start..index], true);
        } else index += 1;
    }
    return mask;
}

test "formatter preserves literal bytes including CRLF tabs and trailing spaces" {
    const source = "x = \"\"\"first  \r\n\tsecond\t \r\n\"\"\"  \r\n";
    const formatted = try format(std.testing.allocator, source);
    defer std.testing.allocator.free(formatted);
    try std.testing.expectEqualStrings("x = \"\"\"first  \r\n\tsecond\t \r\n\"\"\"\n", formatted);
    const twice = try format(std.testing.allocator, formatted);
    defer std.testing.allocator.free(twice);
    try std.testing.expectEqualStrings(formatted, twice);
}

test "formatter normalizes whitespace without changing content" {
    const formatted = try format(std.testing.allocator, "kriya main():  \r\n\tkodu 1\t\r\n");
    defer std.testing.allocator.free(formatted);
    try std.testing.expectEqualStrings("kriya main():\n    kodu 1\n", formatted);
}

test "formatter cleans spacing inside parens, colons, and indentation" {
    const src = "i:int=6\nfor i in list(range(7   )) :\n      print(i)\n";
    const formatted = try format(std.testing.allocator, src);
    defer std.testing.allocator.free(formatted);
    try std.testing.expectEqualStrings("i: int = 6\nfor i in list(range(7)):\n    print(i)\n", formatted);
    const twice = try format(std.testing.allocator, formatted);
    defer std.testing.allocator.free(twice);
    try std.testing.expectEqualStrings(formatted, twice);
}

test "formatter preserves compound assignment and multi-char operators intact" {
    const src = "b+=1\nc-=2\nd*=3\ne/=4\nf//=5\ng%=6\nh**=2\nx<<=1\ny>>=1\nz=a??0\n";
    const expected = "b += 1\nc -= 2\nd *= 3\ne /= 4\nf //= 5\ng %= 6\nh **= 2\nx <<= 1\ny >>= 1\nz = a ?? 0\n";
    const formatted = try format(std.testing.allocator, src);
    defer std.testing.allocator.free(formatted);
    try std.testing.expectEqualStrings(expected, formatted);
    const twice = try format(std.testing.allocator, formatted);
    defer std.testing.allocator.free(twice);
    try std.testing.expectEqualStrings(expected, twice);
}
