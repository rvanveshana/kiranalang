const std = @import("std");
const ast = @import("kirana_ast");
const bytecode = @import("kirana_bytecode");
const compiler = @import("kirana_compiler");
const dispatch = @import("kirana_dispatch");
const vm_mod = @import("kirana_vm");
const lexer = @import("kirana_lexer");
const parser = @import("kirana_parser");
const helpers = @import("compiler_vm_test_helpers");
const compileSource = helpers.compileSource;
const run = helpers.run;
const runAst = helpers.runAst;

test "public host failures enter catch handlers across function calls" {
    const source =
        "function receive(ch):\n    return __kirana_receive_for(ch, 0)\n" ++
        "ch = __kirana_channel(1)\nresult = 0\ntry:\n    receive(ch)\nexcept:\n    result = 7\nresult\n";
    try std.testing.expectEqual(@as(i64, 7), try helpers.run(source, .en));
}

test "spawn copies closure cells and transfers a rich raised collection" {
    const closure = "factor = 3\nscale = function(value: int) => value * factor\ntask = spawn scale(3)\nwait task\n";
    try std.testing.expectEqual(@as(i64, 9), try helpers.run(closure, .en));
    const exception =
        "function fail():\n    raise [7, \"ಕನ್ನಡ\"]\n" ++
        "task = spawn fail()\nresult = 0\ntry:\n    wait task\nexcept value:\n    result = value[0]\nresult\n";
    try std.testing.expectEqual(@as(i64, 7), try helpers.run(exception, .en));
}

test "single worker cancellation runs cleanup and channel waits release workers" {
    const source =
        "function work(ch):\n    try:\n        __kirana_send(ch, 1)\n        sleep(60000)\n    except:\n        value = 0\n    finally:\n        __kirana_send(ch, 7)\n    return 9\n" ++
        "ch = __kirana_channel(1)\ntask = spawn work(ch)\n__kirana_receive(ch)\n__kirana_task_cancel(task)\n__kirana_receive_for(ch, 5000) + wait task\n";
    var chunk = try helpers.compileSource(source, .en);
    defer chunk.deinit();
    var vm = try vm_mod.Vm.init(std.testing.allocator);
    defer vm.deinit();
    vm.worker_count = 1;
    try std.testing.expectEqual(@as(i64, 16), try vm.run(&chunk));
}

test "failed task cancels parked descendants before propagating its error" {
    const source =
        "function sleep_long():\n    sleep(60000)\n" ++
        "function fail():\n    child = spawn sleep_long()\n    raise [7]\n" ++
        "task = spawn fail()\nresult = 0\ntry:\n    __kirana_wait_for(task, 5000)\nexcept value:\n    result = value[0]\nresult\n";
    var chunk = try helpers.compileSource(source, .en);
    defer chunk.deinit();
    var vm = try vm_mod.Vm.init(std.testing.allocator);
    defer vm.deinit();
    vm.worker_count = 1;
    try std.testing.expectEqual(@as(i64, 7), try vm.run(&chunk));
}

test "English print uses the shared print operation" {
    // Output is an effect; print returns none in both source profiles.
    var english = try helpers.compileSource("print(3)\n", .en);
    defer english.deinit();
    var kannada = try helpers.compileSource("mudrisu(3)\n", .kn);
    defer kannada.deinit();
    try std.testing.expectEqualDeep(english.code.items, kannada.code.items);
}

test "vidha/type reports human-readable runtime type names" {
    try std.testing.expectEqual(@as(i64, 1), try helpers.run("adre vidha(42) == \"int\":\n    k = 1\nilla:\n    k = 0\nk\n", .kn));
    try std.testing.expectEqual(@as(i64, 1), try helpers.run("adre vidha(\"kiran\") == \"str\":\n    k = 1\nilla:\n    k = 0\nk\n", .kn));
    try std.testing.expectEqual(@as(i64, 1), try helpers.run("adre vidha([1, 2]) == \"list\":\n    k = 1\nilla:\n    k = 0\nk\n", .kn));
}

test "string indexing returns UTF-8 code points" {
    try std.testing.expectEqual(@as(i64, 0xC0), try helpers.run("\"AÀ\"[1]\n", .kn));
}

test "capture-free anonymous functions are executable values" {
    try std.testing.expectEqual(@as(i64, 8), try helpers.run("double = kriya(value: int) => value * 2\ndouble(4)\n", .kn));
}

test "anonymous functions capture heap-backed environments" {
    try std.testing.expectEqual(@as(i64, 9), try helpers.run("factor = 3\nscale = kriya(value: int) => value * factor\nscale(3)\n", .kn));
}

test "nested named functions capture enclosing parameters" {
    try std.testing.expectEqual(@as(i64, 9), try helpers.run("kriya outer(value: int):\n    kriya inner(extra: int):\n        kodu value + extra\n    kodu inner(4)\n\nouter(5)\n", .kn));
}

test "nested closures share captured cells" {
    try std.testing.expectEqual(@as(i64, 13), try helpers.run("kriya outer(value: int):\n    kriya first(extra: int):\n        kodu value + extra\n    kriya second(extra: int):\n        kodu value + extra\n    kodu first(1) + second(2)\n\nouter(5)\n", .kn));
}

test "captured closure assignment updates its shared cell" {
    try std.testing.expectEqual(@as(i64, 13), try helpers.run("kriya outer(value: int):\n    kriya increment(dummy: int):\n        value = value + 1\n        kodu value\n    kodu increment(0) + increment(0)\n\nouter(5)\n", .kn));
}

test "runtime division faults enter tappu handlers" {
    try std.testing.expectEqual(@as(i64, 1), try helpers.run("result = 0\nnodu:\n    5 / 0\ntappu:\n    result = 1\nresult\n", .kn));
    try std.testing.expectEqual(@as(i64, 7), try helpers.run("kriya fail(value: int):\n    kodu value / 0\n\nresult = 0\nnodu:\n    fail(1)\ntappu:\n    result = 7\nresult\n", .kn));
}

test "runtime failures retain active KiranaLang frames and source locations" {
    const source = "kriya fail(value: int):\n    kodu value / 0\n\nfail(2)\n";
    var chunk = try helpers.compileSource(source, .kn);
    defer chunk.deinit();
    var vm = try vm_mod.Vm.init(std.testing.allocator);
    defer vm.deinit();
    try std.testing.expectError(error.DivisionByZero, vm.run(&chunk));
    try std.testing.expectEqual(@as(usize, 2), vm.trace_count);
    try std.testing.expectEqualStrings("<module>", vm.trace[0].function);
    try std.testing.expectEqual(@as(usize, 4), chunk.source_map.items[vm.trace[0].instruction].line);
    try std.testing.expectEqualStrings("fail", vm.trace[1].function);
    try std.testing.expectEqual(@as(usize, 2), chunk.source_map.items[vm.trace[1].instruction].line);
}

test "parser recovery reports exact inner token line and column instead of outer def" {
    const source = "def classify(score: int) -> str:\n    if score < 0 or score u > 100:\n        return \"invalid\"\n";
    var lex = try lexer.Lexer.initWithLanguage(std.testing.allocator, source, .en);
    defer lex.deinit();
    const tokens = try lex.tokenize();
    var p = parser.Parser.initWithLanguage(std.testing.allocator, tokens, .en);
    var module = try p.parseRecovering();
    defer module.deinit();
    try std.testing.expect(module.diagnostics.items.len >= 1);
    const d = module.diagnostics.items[0];
    try std.testing.expectEqual(@as(usize, 2), d.span.line);
    try std.testing.expectEqual(@as(usize, 27), d.span.column);
    try std.testing.expect(std.mem.indexOf(u8, d.message, "'u'") != null);
}

test "comments work at block start, inline after statements, and inside collections" {
    const source =
        \\# top-level comment
        \\def calc(a: int) -> int: # header comment
        \\    # comment before first statement in suite
        \\    x: int = a + 1 # typed assignment inline comment
        \\    nums = [
        \\        1, # first element
        \\        2, # second element
        \\        3
        \\    ]
        \\    if x > 0: # if header comment
        \\        # nested suite comment
        \\        return x + nums[2] # return inline comment
        \\    return 0 # fallback comment
        \\
        \\calc(10) # call inline comment
        \\
    ;
    try std.testing.expectEqual(@as(i64, 14), try helpers.run(source, .en));
}

test "built-in data conversions work across scalars, collections, and range" {
    try std.testing.expectEqual(@as(i64, 42), try helpers.run("int(\" 42 \")\n", .en));
    try std.testing.expectEqual(@as(i64, 3), try helpers.run("int(3.9)\n", .en));
    try std.testing.expectEqual(@as(i64, 1), try helpers.run("int(true)\n", .en));
    try std.testing.expectEqual(@as(i64, 1), try helpers.run("float(\"2.5\") == 2.5\n", .en));
    try std.testing.expectEqual(@as(i64, 1), try helpers.run("str(123) == \"123\"\n", .en));
    try std.testing.expectEqual(@as(i64, 1), try helpers.run("bool(5) == true and bool(0) == false\n", .en));
    try std.testing.expectEqual(@as(i64, 4), try helpers.run("list(range(1, 5)).length()\n", .en));
    try std.testing.expectEqual(@as(i64, 3), try helpers.run("list((10, 20, 30)).length()\n", .en));
    try std.testing.expectEqual(@as(i64, 3), try helpers.run("tuple([1, 2, 3]).length()\n", .en));
    try std.testing.expectEqual(@as(i64, 2), try helpers.run("set([1, 1, 2, 2]).length()\n", .en));
    try std.testing.expectEqual(@as(i64, 3), try helpers.run("list(\"abc\").length()\n", .en));
    try std.testing.expectEqual(@as(i64, 0), try helpers.run("list().length() + tuple().length() + set().length()\n", .en));
}

test "arrays and strings support bounded slices" {
    try std.testing.expectEqual(@as(i64, 5), try helpers.run("values = [2, 4, 6, 8]\nvalues[1:3][0] + 1\n", .kn));
    try std.testing.expectEqual(@as(i64, 1), try helpers.run("\"AÀB\"[1:3] == \"ÀB\"\n", .kn));
}

test "yese raises a runtime exception value" {
    try std.testing.expectError(error.RaisedException, helpers.run("yese 42\n", .kn));
}

test "nodu tappu and kone execute explicit raise recovery" {
    try std.testing.expectEqual(@as(i64, 9), try helpers.run("result = 0\nnodu:\n    yese 7\ntappu:\n    result = 9\nresult\n", .kn));
}

test "strings support split, join, replace, and find" {
    try std.testing.expectEqual(@as(i64, 1), try helpers.run("text = \"a,b\"\nparts = text.ode(\",\")\nparts[1] == \"b\"\n", .kn));
    try std.testing.expectEqual(@as(i64, 1), try helpers.run("text = \"kirana\"\ntext.huduk(\"ra\") >= 0\n", .kn));
    try std.testing.expectEqual(@as(i64, 1), try helpers.run("text = \"kirana\"\ntext.badla(\"ki\", \"ba\") == \"barana\"\n", .kn));
    try std.testing.expectEqual(@as(i64, 1), try helpers.run("parts = [\"ra\", \"vi\"]\nseparator = \", \"\nseparator.jote(parts) == \"ra, vi\"\n", .kn));
}

test "VM frames and closures grow beyond former 64-slot layouts" {
    var locals = bytecode.Chunk.init(std.testing.allocator);
    defer locals.deinit();
    for (0..200) |index| {
        try locals.emit(.{ .op = .constant, .operand = @intCast(index) });
        try locals.emit(.{ .op = .store_local, .operand = @intCast(index) });
    }
    try locals.emit(.{ .op = .load_local, .operand = 199 });
    try locals.emit(.{ .op = .return_value });
    var vm = try vm_mod.Vm.init(std.testing.allocator);
    defer vm.deinit();
    try std.testing.expectEqual(@as(i64, 199), try vm.run(&locals));

    var captures = bytecode.Chunk.init(std.testing.allocator);
    defer captures.deinit();
    try captures.emit(.{ .op = .jump, .operand = 3 });
    try captures.emit(.{ .op = .load_capture, .operand = 99 });
    try captures.emit(.{ .op = .return_value });
    _ = try captures.addFunction(.{ .entry = 1, .arity = 0, .name = "wide", .capture_count = 100 });
    for (0..100) |index| try captures.emit(.{ .op = .constant, .operand = @intCast(index) });
    try captures.emit(.{ .op = .make_closure, .operand = 0 });
    try captures.emit(.{ .op = .call_value, .operand = 0 });
    try captures.emit(.{ .op = .return_value });
    try std.testing.expectEqual(@as(i64, 99), try vm.run(&captures));
}

fn exerciseVmAllocationFailures(allocator: std.mem.Allocator, chunk: *const bytecode.Chunk) !void {
    var vm = try vm_mod.Vm.init(allocator);
    defer vm.deinit();
    _ = try vm.run(chunk);
}

test "VM wide-frame execution propagates every allocation failure without leaks" {
    var chunk = bytecode.Chunk.init(std.testing.allocator);
    defer chunk.deinit();
    try chunk.emit(.{ .op = .jump, .operand = 3 });
    try chunk.emit(.{ .op = .load_capture, .operand = 79 });
    try chunk.emit(.{ .op = .return_value });
    _ = try chunk.addFunction(.{ .entry = 1, .arity = 0, .name = "allocation_test", .capture_count = 80 });
    for (0..80) |index| try chunk.emit(.{ .op = .constant, .operand = @intCast(index) });
    try chunk.emit(.{ .op = .make_closure, .operand = 0 });
    try chunk.emit(.{ .op = .call_value, .operand = 0 });
    try chunk.emit(.{ .op = .return_value });
    try std.testing.checkAllAllocationFailures(std.testing.allocator, exerciseVmAllocationFailures, .{&chunk});
}

test "unresolved imports are rejected before VM execution" {
    try std.testing.expectError(error.InvalidName, helpers.run("inda math tago add\n", .kn));
    try std.testing.expectError(error.InvalidName, helpers.run("# kirana: language=en\nfrom math import add\n", .en));
}
