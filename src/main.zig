const std = @import("std");
const Lexer = @import("kirana_lexer").Lexer;
const Parser = @import("kirana_parser").Parser;
const gc = @import("kirana_gc");
const Pipeline = @import("kirana_pipeline").Pipeline;
const Linker = @import("kirana_linker").Linker;
const ast = @import("kirana_ast");
const bytecode = @import("kirana_bytecode");
const Vm = @import("kirana_vm").Vm;
const exception_diagnostics = @import("vm/exception_diagnostics.zig");
const debug_mod = @import("kirana_debug");
const SourceManager = @import("kirana_source").Manager;
const cli_diagnostics = @import("diagnostics/cli.zig");
const formatter = @import("kirana_formatter");
const ModuleLoader = @import("kirana_loader").Loader;
const config = @import("kirana_config");
const cli_debugger = @import("debug/cli_debugger.zig");
const aot_zig = @import("kirana_compiler").aot_zig;
const embedded = @import("kirana_embedded");
const project_mod = @import("modules/project.zig");
const test_runner = @import("modules/test_runner.zig");
const version = @import("build_options").version;
const sample =
    "def calculate(a: int, b: int):\n" ++
    "    try:\n" ++
    "        if a > 10:\n" ++
    "            return a + b\n" ++
    "        else:\n" ++
    "            return a\n" ++
    "    except:\n" ++
    "        return none\n";

fn writeStdout(io: std.Io, comptime fmt: []const u8, args: anytype) void {
    var stdout_file = std.Io.File.stdout();
    var buf: [4096]u8 = undefined;
    var w = stdout_file.writer(io, &buf);
    w.interface.print(fmt, args) catch {};
    w.interface.flush() catch {};
}

fn isCommand(arg: []const u8) bool {
    return std.mem.eql(u8, arg, "check") or std.mem.eql(u8, arg, "run") or std.mem.eql(u8, arg, "build") or std.mem.eql(u8, arg, "test") or std.mem.eql(u8, arg, "debug") or std.mem.eql(u8, arg, "dap") or std.mem.eql(u8, arg, "serve") or std.mem.eql(u8, arg, "cgi") or std.mem.eql(u8, arg, "trace") or std.mem.eql(u8, arg, "tokens") or std.mem.eql(u8, arg, "bytecode") or std.mem.eql(u8, arg, "fmt") or std.mem.eql(u8, arg, "fmt-check");
}

pub fn main(init: std.process.Init) !void {
    var collector = gc.Collector.init(std.heap.smp_allocator);
    defer collector.deinit();
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, collector.allocator());
    defer args.deinit();
    _ = args.next();
    var mode: ?[]const u8 = null;
    var path: ?[]const u8 = null;
    var out_path: ?[]const u8 = null;
    var json_report_path: ?[]const u8 = null;
    var build_target: ?[]const u8 = null;
    var build_shared = false;
    var build_embedded = false;
    var build_static_lib = false;
    var embedded_format: embedded.build_driver.OutputFormat = .auto;
    var board_map_path: ?[]const u8 = null;
    var build_icon_path: ?[]const u8 = null;
    var build_gui = false;
    var build_debug_info = false;
    var link_libs: std.ArrayListUnmanaged([]const u8) = .empty;
    var lib_dirs: std.ArrayListUnmanaged([]const u8) = .empty;
    var host: []const u8 = "127.0.0.1";
    var port: u16 = 8080;
    var break_line: ?usize = null;
    var language_override: ?config.SourceLanguage = null;
    var diagnostic_format: cli_diagnostics.DiagnosticFormat = .human;
    var logger = cli_diagnostics.Logger{};
    if (init.minimal.environ.getAlloc(collector.allocator(), "KIRANA_LOG_LEVEL")) |env_level| {
        defer collector.allocator().free(env_level);
        if (cli_diagnostics.LogLevel.parse(env_level)) |parsed| logger.level = parsed;
    } else |_| {}
    var profile = @import("profiling.zig").Profile{ .io = init.io };
    var script_args: std.ArrayListUnmanaged([]const u8) = .empty;
    var passthrough_args = false;
    while (args.next()) |argument| {
        if (passthrough_args) {
            try script_args.append(collector.allocator(), argument);
            continue;
        }
        if (std.mem.eql(u8, argument, "--")) {
            passthrough_args = true;
            continue;
        }
        if (path != null and !std.mem.startsWith(u8, argument, "-")) {
            try script_args.append(collector.allocator(), argument);
            continue;
        }
        if (std.mem.eql(u8, argument, "--help") or std.mem.eql(u8, argument, "-h")) {
            printHelp(init.io);
            return;
        } else if (std.mem.eql(u8, argument, "--version") or std.mem.eql(u8, argument, "-V")) {
            writeStdout(init.io, "kirana {s}\n", .{version});
            return;
        } else if (std.mem.eql(u8, argument, "--lang")) {
            const name = args.next() orelse {
                std.debug.print("missing language after --lang\n", .{});
                std.process.exit(2);
            };
            if (std.mem.eql(u8, name, "kn")) language_override = .kn else if (std.mem.eql(u8, name, "knu")) language_override = .knu else if (std.mem.eql(u8, name, "en")) language_override = .en else {
                std.debug.print("unknown language: {s}\n", .{name});
                std.process.exit(2);
            }
        } else if (std.mem.eql(u8, argument, "--diagnostic-format")) {
            const name = args.next() orelse {
                std.debug.print("missing value after --diagnostic-format\n", .{});
                std.process.exit(2);
            };
            diagnostic_format = std.meta.stringToEnum(cli_diagnostics.DiagnosticFormat, name) orelse {
                std.debug.print("unknown diagnostic format: {s}\n", .{name});
                std.process.exit(2);
            };
        } else if (std.mem.eql(u8, argument, "--host")) {
            host = args.next() orelse {
                std.debug.print("missing host after --host\n", .{});
                std.process.exit(2);
            };
        } else if (std.mem.eql(u8, argument, "--port")) {
            const raw_port = args.next() orelse {
                std.debug.print("missing port after --port\n", .{});
                std.process.exit(2);
            };
            port = std.fmt.parseInt(u16, raw_port, 10) catch {
                std.debug.print("invalid port: {s}\n", .{raw_port});
                std.process.exit(2);
            };
        } else if (std.mem.eql(u8, argument, "-o") or std.mem.eql(u8, argument, "--out")) {
            out_path = args.next() orelse {
                std.debug.print("missing output path after -o\n", .{});
                std.process.exit(2);
            };
        } else if (std.mem.eql(u8, argument, "--json")) {
            json_report_path = args.next() orelse {
                std.debug.print("missing output path after --json\n", .{});
                std.process.exit(2);
            };
        } else if (std.mem.eql(u8, argument, "--target")) {
            build_target = args.next() orelse {
                std.debug.print("missing target after --target (e.g. wasm or x86_64-linux-musl)\n", .{});
                std.process.exit(2);
            };
        } else if (std.mem.eql(u8, argument, "--shared")) {
            build_shared = true;
        } else if (std.mem.eql(u8, argument, "--embedded")) {
            build_embedded = true;
        } else if (std.mem.eql(u8, argument, "--static-lib")) {
            build_static_lib = true;
        } else if (std.mem.eql(u8, argument, "--format")) {
            const raw_fmt = args.next() orelse {
                std.debug.print("missing format after --format (use: obj|elf|bin|hex|static-lib)\n", .{});
                std.process.exit(2);
            };
            embedded_format = embedded.build_driver.OutputFormat.parse(raw_fmt) orelse {
                std.debug.print("unknown embedded format: {s} (use: obj|elf|bin|hex|static-lib)\n", .{raw_fmt});
                std.process.exit(2);
            };
        } else if (std.mem.eql(u8, argument, "--map")) {
            board_map_path = args.next() orelse {
                std.debug.print("missing board map path after --map (e.g. --map board.map.json)\n", .{});
                std.process.exit(2);
            };
        } else if (std.mem.eql(u8, argument, "--gui") or std.mem.eql(u8, argument, "--windows")) {
            build_gui = true;
        } else if (std.mem.eql(u8, argument, "--icon")) {
            build_icon_path = args.next() orelse {
                std.debug.print("missing .ico path after --icon\n", .{});
                std.process.exit(2);
            };
        } else if (std.mem.eql(u8, argument, "--debug-info")) {
            build_debug_info = true;
        } else if (std.mem.eql(u8, argument, "--link") or std.mem.eql(u8, argument, "-l")) {
            const lib_name = args.next() orelse {
                std.debug.print("missing library name after {s}\n", .{argument});
                std.process.exit(2);
            };
            try link_libs.append(collector.allocator(), lib_name);
        } else if (std.mem.eql(u8, argument, "-L") or std.mem.eql(u8, argument, "--lib-dir")) {
            const dir_name = args.next() orelse {
                std.debug.print("missing directory after {s}\n", .{argument});
                std.process.exit(2);
            };
            try lib_dirs.append(collector.allocator(), dir_name);
        } else if (std.mem.eql(u8, argument, "--break")) {
            const raw_line = args.next() orelse {
                std.debug.print("missing line number after --break\n", .{});
                std.process.exit(2);
            };
            break_line = std.fmt.parseInt(usize, raw_line, 10) catch {
                std.debug.print("invalid line number: {s}\n", .{raw_line});
                std.process.exit(2);
            };
        } else if (std.mem.eql(u8, argument, "--profile")) {
            profile.enabled = true;
        } else if (std.mem.eql(u8, argument, "--verbose") or std.mem.eql(u8, argument, "-v")) {
            logger.level = .debug;
        } else if (std.mem.eql(u8, argument, "--log-level")) {
            const raw_level = args.next() orelse {
                std.debug.print("missing level after --log-level (use: error|warn|info|debug|trace)\n", .{});
                std.process.exit(2);
            };
            logger.level = cli_diagnostics.LogLevel.parse(raw_level) orelse {
                std.debug.print("unknown log level: {s} (use: error|warn|info|debug|trace)\n", .{raw_level});
                std.process.exit(2);
            };
        } else if (std.mem.startsWith(u8, argument, "-")) {
            std.debug.print("unknown option: {s} (try 'kirana --help')\n", .{argument});
            std.process.exit(2);
        } else if (mode == null and path == null and isCommand(argument)) {
            mode = argument;
        } else if (path == null) {
            path = argument;
        }
    }
    if (mode != null and std.mem.eql(u8, mode.?, "dap")) {
        try @import("debug/dap_server.zig").run(std.heap.smp_allocator, init.io, init.minimal.environ);
        return;
    }
    var project_cfg = project_mod.discover(collector.allocator(), init.io, path);
    defer if (project_cfg) |*pc| pc.deinit();
    if (mode != null and std.mem.eql(u8, mode.?, "test")) {
        const is_single_krn = if (path) |p| std.mem.endsWith(u8, p, ".krn") else false;
        if (!is_single_krn) {
            const pc_ptr: ?*const project_mod.ProjectConfig = if (project_cfg) |*pc| pc else null;
            const code = try test_runner.runDiscovery(collector.allocator(), init.io, pc_ptr, path, json_report_path);
            if (code != 0) std.process.exit(code);
            return;
        }
    }
    var resolved_entry_path: ?[]u8 = null;
    defer if (resolved_entry_path) |ep| collector.allocator().free(ep);
    if (path == null) {
        if (project_cfg) |*pc| {
            if (pc.entry) |entry_rel| {
                resolved_entry_path = try pc.resolvePath(collector.allocator(), entry_rel);
                path = resolved_entry_path;
            }
        }
    }
    const active_mode = mode orelse (if (path != null) "run" else "check");
    profile.begin();
    const loaded_source = if (path) |file_path| try std.Io.Dir.cwd().readFileAlloc(init.io, file_path, collector.allocator(), .limited(16 * 1024 * 1024)) else sample;
    profile.end(.load);
    var source_manager = SourceManager.init(collector.allocator());
    defer source_manager.deinit();
    const source_id = try source_manager.add(path orelse "<sample>", loaded_source);
    const managed_source = source_manager.get(source_id).?;
    const source = managed_source.text;
    if (std.mem.eql(u8, active_mode, "fmt") or std.mem.eql(u8, active_mode, "fmt-check")) {
        const formatted = try formatter.format(collector.allocator(), source);
        defer collector.allocator().free(formatted);
        if (std.mem.eql(u8, active_mode, "fmt-check")) {
            if (!std.mem.eql(u8, source, formatted)) std.process.exit(1);
        } else if (path) |file_path| {
            try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = file_path, .data = formatted });
        } else {
            writeStdout(init.io, "{s}", .{formatted});
        }
        return;
    }
    const language = if (language_override) |selected| selected else (config.languageFromHeader(source) catch |err| {
        std.debug.print("language header error: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    }) orelse (if (project_cfg) |pc| pc.language else null) orelse config.default_language;
    logger.log(.debug, "load", "loaded '{s}' ({d} bytes, mode={s})", .{ managed_source.name, source.len, active_mode });
    profile.begin();
    var lexer = try Lexer.initWithLanguage(collector.allocator(), source, language);
    defer lexer.deinit();
    const tokens = lexer.tokenize() catch |err| {
        cli_diagnostics.printWithNote(collector.allocator(), diagnostic_format, managed_source.name, source, "KIRANA-LEX-001", cli_diagnostics.lexErrorMessage(err), cli_diagnostics.lexErrorHint(err), .{ .start_offset = lexer.error_offset, .end_offset = @min(lexer.error_offset + 1, source.len), .line = lexer.error_line, .column = lexer.error_column });
        std.process.exit(1);
    };
    profile.end(.lex);
    logger.log(.debug, "lex", "tokenized {d} tokens (lang={s})", .{ tokens.len, @tagName(language) });
    if (std.mem.eql(u8, active_mode, "tokens")) {
        for (tokens) |token| writeStdout(init.io, "{d}:{d} {s} {s}\n", .{ token.line, token.column, @tagName(token.kind), token.lexeme });
        return;
    }
    profile.begin();
    var parser = Parser.initWithLanguage(collector.allocator(), tokens, language);
    var module = parser.parseRecovering() catch |err| {
        const error_token = tokens[@min(parser.index, tokens.len - 1)];
        cli_diagnostics.printWithNote(collector.allocator(), diagnostic_format, managed_source.name, source, "KIRANA-PARSE-001", cli_diagnostics.parseErrorMessage(err), cli_diagnostics.parseErrorHint(err), cli_diagnostics.tokenLocation(error_token));
        std.process.exit(1);
    };
    defer module.deinit();
    profile.end(.parse);
    logger.log(.debug, "parse", "parsed {d} top-level statements ({d} diagnostics)", .{ module.statements.items.len, module.diagnostics.items.len });
    if (module.diagnostics.items.len != 0) {
        for (module.diagnostics.items) |diagnostic| {
            const token = if (diagnostic.span.first < tokens.len) tokens[diagnostic.span.first] else tokens[tokens.len - 1];
            cli_diagnostics.printWithNote(collector.allocator(), diagnostic_format, managed_source.name, source, "KIRANA-PARSE-002", cli_diagnostics.parseDiagnosticMessage(diagnostic.message), diagnostic.note orelse "check syntax near the highlighted token", cli_diagnostics.tokenLocation(token));
        }
        std.process.exit(1);
    }
    if (build_embedded and std.mem.eql(u8, active_mode, "build")) {
        const mp = board_map_path orelse {
            std.debug.print("Embedded build error: --embedded requires --map <board.map.json>\n", .{});
            std.process.exit(2);
        };
        const stem = if (path) |p| std.fs.path.stem(p) else "kirana_embedded";
        try embedded.build_driver.run(collector.allocator(), init.io, init.minimal.environ, &module, .{
            .map_path = mp,
            .source_stem = stem,
            .out_path = out_path,
            .static_lib = build_static_lib,
            .format = embedded_format,
            .target_override = build_target,
        });
        return;
    }
    const Context = struct { io: std.Io };
    var context = Context{ .io = init.io };
    const Provider = struct {
        fn read(ctx: *anyopaque, allocator: std.mem.Allocator, target: []const u8) anyerror![]u8 {
            const file_context: *Context = @ptrCast(@alignCast(ctx));
            return std.Io.Dir.cwd().readFileAlloc(file_context.io, target, allocator, .limited(16 * 1024 * 1024));
        }
    };
    var loader = ModuleLoader.init(collector.allocator(), Provider.read, @ptrCast(&context));
    defer loader.deinit();
    loader.root_language = language;
    var linker = Linker{ .allocator = collector.allocator() };
    defer linker.deinit();
    var linked: ?ast.Module = null;
    defer if (linked) |*value| value.deinit();
    if (path) |file_path| {
        profile.begin();
        const include_dev_deps = std.mem.eql(u8, active_mode, "test") or std.mem.eql(u8, active_mode, "check") or std.mem.eql(u8, active_mode, "debug");
        var owned_search_paths: std.ArrayListUnmanaged([]u8) = .empty;
        defer {
            for (owned_search_paths.items) |sp| collector.allocator().free(sp);
            owned_search_paths.deinit(collector.allocator());
        }
        // 1. Project paths from kirana.json (src, deps, and devDeps for test/check/debug)
        if (project_cfg) |*pc| {
            const p_src = try pc.resolvePath(collector.allocator(), pc.src_dir);
            try owned_search_paths.append(collector.allocator(), p_src);
            try loader.addSearchPath(p_src);
            const p_deps = try pc.resolvePath(collector.allocator(), pc.deps_dir);
            try owned_search_paths.append(collector.allocator(), p_deps);
            try loader.addSearchPath(p_deps);
            for (pc.lib_dirs.items) |rel_ld| {
                const p_ld = try pc.resolvePath(collector.allocator(), rel_ld);
                try owned_search_paths.append(collector.allocator(), p_ld);
                try loader.addSearchPath(p_ld);
            }
            if (include_dev_deps) {
                const p_dev = try pc.resolvePath(collector.allocator(), pc.dev_deps_dir);
                try owned_search_paths.append(collector.allocator(), p_dev);
                try loader.addSearchPath(p_dev);
            }
        } else {
            try loader.addSearchPath(".kirana/deps");
            if (include_dev_deps) try loader.addSearchPath(".kirana/dev_deps");
        }
        // 2. Official standard library: KIRANA_STDLIB_DIR -> <exe_dir>/lib -> ./lib
        if (init.minimal.environ.getAlloc(collector.allocator(), "KIRANA_STDLIB_DIR")) |stdlib_dir| {
            try owned_search_paths.append(collector.allocator(), stdlib_dir);
            const trimmed = std.mem.trim(u8, stdlib_dir, " \t");
            if (trimmed.len != 0) try loader.addSearchPath(trimmed);
        } else |_| {
            if (project_mod.discoverStdlibDir(collector.allocator(), init.io)) |auto_stdlib| {
                try owned_search_paths.append(collector.allocator(), auto_stdlib);
                try loader.addSearchPath(auto_stdlib);
            }
            try loader.addSearchPath("lib");
        }
        // 3. Global / shared library directories: KIRANA_LIB_DIRS
        if (init.minimal.environ.getAlloc(collector.allocator(), "KIRANA_LIB_DIRS")) |extra_paths| {
            defer collector.allocator().free(extra_paths);
            var it = std.mem.splitScalar(u8, extra_paths, if (@import("builtin").os.tag == .windows) ';' else ':');
            while (it.next()) |entry| {
                const trimmed = std.mem.trim(u8, entry, " \t");
                if (trimmed.len != 0) try loader.addSearchPath(trimmed);
            }
        } else |_| {}
        const order = loader.load(file_path) catch |err| {
            const span = loader.error_span;
            cli_diagnostics.printWithNote(collector.allocator(), diagnostic_format, loader.error_path orelse file_path, loader.error_context, "KIRANA-MODULE-001", cli_diagnostics.moduleErrorMessage(err), cli_diagnostics.moduleErrorHint(err), .{ .start_offset = span.start_offset, .end_offset = span.end_offset, .line = span.line, .column = loader.error_column });
            std.process.exit(1);
        };
        defer collector.allocator().free(order);
        logger.log(.debug, "module", "resolved {d} modules for '{s}'", .{ order.len, file_path });
        for (loader.modules.items, 0..) |loaded, index| {
            if (index == 0) continue;
            _ = try source_manager.add(loaded.path, loaded.source);
        }
        linked = linker.link(&loader, order) catch |err| {
            cli_diagnostics.printWithNote(collector.allocator(), diagnostic_format, file_path, source, "KIRANA-MODULE-002", cli_diagnostics.moduleErrorMessage(err), cli_diagnostics.moduleErrorHint(err), .{ .start_offset = 0, .end_offset = 0, .line = 1, .column = 1 });
            std.process.exit(1);
        };
        profile.end(.link);
    }
    profile.begin();
    var pipeline = Pipeline{ .allocator = collector.allocator(), .profile_io = if (profile.enabled) init.io else null, .capture_warnings = true };
    defer pipeline.deinit();
    var chunk = pipeline.compile(if (linked) |*value| value else &module) catch |err| {
        const location = pipeline.last_location;
        const origin = source_manager.get(@fromBackingInt(@intCast(location.source_id))) orelse managed_source;
        cli_diagnostics.printWithNote(collector.allocator(), diagnostic_format, origin.name, origin.text, "KIRANA-COMPILE-001", pipeline.lastMessage() orelse cli_diagnostics.compilerErrorMessage(err), pipeline.lastNote() orelse cli_diagnostics.compilerErrorHint(err), location);
        std.process.exit(1);
    };
    defer chunk.deinit();
    for (pipeline.warnings.items) |w| {
        const w_loc = @import("kirana_bytecode").SourceLocation{ .source_id = w.span.source_id, .start_offset = w.span.start_offset, .end_offset = w.span.end_offset, .line = w.span.line, .column = w.span.column };
        const w_origin = source_manager.get(@fromBackingInt(@intCast(w.span.source_id))) orelse managed_source;
        cli_diagnostics.printWarningWithNote(collector.allocator(), diagnostic_format, w_origin.name, w_origin.text, w.code, w.message, w.note, w_loc);
    }
    profile.end(.compile);
    logger.log(.debug, "compile", "emitted {d} bytecode instructions ({d} functions)", .{ chunk.code.items.len, chunk.functions.items.len });
    if (std.mem.eql(u8, active_mode, "check")) {
        writeStdout(init.io, "valid KiranaLang module: {d} syntax nodes\n", .{module.statements.items.len});
        return;
    }
    if (std.mem.eql(u8, active_mode, "serve")) {
        try @import("kirana_vm").http.serveTcpHost(std.heap.smp_allocator, init.io, init.minimal.environ, &chunk, host, port);
        return;
    }
    if (std.mem.eql(u8, active_mode, "cgi")) {
        const method = init.minimal.environ.getAlloc(collector.allocator(), "REQUEST_METHOD") catch "GET";
        const base_path = init.minimal.environ.getAlloc(collector.allocator(), "PATH_INFO") catch "/";
        const query = init.minimal.environ.getAlloc(collector.allocator(), "QUERY_STRING") catch "";
        const req_path = if (query.len > 0) try std.fmt.allocPrint(collector.allocator(), "{s}?{s}", .{ base_path, query }) else base_path;
        var body: []const u8 = "";
        if (init.minimal.environ.getAlloc(collector.allocator(), "CONTENT_LENGTH")) |cl_str| {
            const cl = std.fmt.parseInt(usize, std.mem.trim(u8, cl_str, " \t\r\n"), 10) catch 0;
            if (cl > 0 and cl <= 4 * 1024 * 1024) {
                const body_buf = try collector.allocator().alloc(u8, cl);
                var stdin_file = std.Io.File.stdin();
                var rbuf: [4096]u8 = undefined;
                var r = stdin_file.reader(init.io, &rbuf);
                const got = r.interface.readSliceShort(body_buf) catch 0;
                body = body_buf[0..got];
            }
        } else |_| {}
        var cgi_hdrs: std.ArrayList(u8) = .empty;
        const cgi_env_map = [_]struct { env: []const u8, hdr: []const u8 }{
            .{ .env = "CONTENT_TYPE", .hdr = "Content-Type" },
            .{ .env = "HTTP_HOST", .hdr = "Host" },
            .{ .env = "HTTP_AUTHORIZATION", .hdr = "Authorization" },
            .{ .env = "HTTP_ACCEPT", .hdr = "Accept" },
            .{ .env = "HTTP_USER_AGENT", .hdr = "User-Agent" },
            .{ .env = "HTTP_COOKIE", .hdr = "Cookie" },
            .{ .env = "HTTP_X_REQUESTED_WITH", .hdr = "X-Requested-With" },
            .{ .env = "HTTP_X_FORWARDED_FOR", .hdr = "X-Forwarded-For" },
        };
        for (cgi_env_map) |entry| {
            if (init.minimal.environ.getAlloc(collector.allocator(), entry.env)) |val| {
                try cgi_hdrs.appendSlice(collector.allocator(), entry.hdr);
                try cgi_hdrs.appendSlice(collector.allocator(), ": ");
                try cgi_hdrs.appendSlice(collector.allocator(), val);
                try cgi_hdrs.appendSlice(collector.allocator(), "\r\n");
            } else |_| {}
        }
        const res = try @import("kirana_vm").http.serveOnce(std.heap.smp_allocator, init.io, init.minimal.environ, &chunk, .{ .method = method, .path = req_path, .headers_raw = cgi_hdrs.items, .body = body });
        defer res.deinit(std.heap.smp_allocator);
        writeStdout(init.io, "Status: {d} {s}\r\nContent-Type: {s}\r\n", .{ res.status, @import("kirana_vm").http.statusText(res.status), res.content_type });
        for (res.headers) |h| {
            writeStdout(init.io, "{s}: {s}\r\n", .{ h.name, h.value });
        }
        writeStdout(init.io, "\r\n{s}", .{res.body});
        return;
    }
    if (std.mem.eql(u8, active_mode, "build")) {
        const target_mod = if (linked) |*value| value else &module;
        const is_wasm_target = if (build_target) |t| std.mem.eql(u8, t, "wasm") or std.mem.startsWith(u8, t, "wasm32") else false;
        const build_kind: aot_zig.BuildKind = if (build_shared) .shared else if (is_wasm_target) .wasm else .executable;
        var aot_diag = aot_zig.AotDiag{};
        const emit_res = aot_zig.emitZigWithRuntimes(collector.allocator(), target_mod, build_kind, &aot_diag) catch |err| {
            if (err == error.UnsupportedAotConstruct and aot_diag.reason.len > 0) {
                if (aot_diag.line > 0) {
                    std.debug.print("AOT build error (line {d}): {s}\n  hint: run with `kirana run` for full runtime features, or rewrite using the AOT subset\n", .{ aot_diag.line, aot_diag.reason });
                } else {
                    std.debug.print("AOT build error: {s}\n  hint: run with `kirana run` for full runtime features, or rewrite using the AOT subset\n", .{aot_diag.reason});
                }
            } else {
                std.debug.print("AOT build error: {s}\n", .{@errorName(err)});
            }
            std.process.exit(1);
        };
        const stem = if (project_cfg) |*pc|
            (pc.bin_name orelse (if (path) |p| std.fs.path.stem(p) else "kirana_app"))
        else
            (if (path) |p| std.fs.path.stem(p) else "kirana_app");
        const build_nonce: u64 = @bitCast(@as(i64, @truncate(std.Io.Clock.now(.awake, init.io).nanoseconds)));
        const tmp_root_base = init.minimal.environ.getAlloc(collector.allocator(), "TEMP") catch
            (init.minimal.environ.getAlloc(collector.allocator(), "TMPDIR") catch
                (init.minimal.environ.getAlloc(collector.allocator(), "TMP") catch "."));
        const tmp_dir_path = try std.fs.path.join(collector.allocator(), &.{ tmp_root_base, try std.fmt.allocPrint(collector.allocator(), "kirana_aot_{x}", .{build_nonce}) });
        try std.Io.Dir.cwd().createDirPath(init.io, tmp_dir_path);
        defer std.Io.Dir.cwd().deleteTree(init.io, tmp_dir_path) catch {};
        const rt_path = try std.fs.path.join(collector.allocator(), &.{ tmp_dir_path, "kirana_aot_rt.zig" });
        const gc_rt_path = try std.fs.path.join(collector.allocator(), &.{ tmp_dir_path, "kirana_aot_gc_rt.zig" });
        const ops_rt_path = try std.fs.path.join(collector.allocator(), &.{ tmp_dir_path, "kirana_aot_ops_rt.zig" });
        const buf_rt_path = try std.fs.path.join(collector.allocator(), &.{ tmp_dir_path, "kirana_aot_buf_rt.zig" });
        const json_rt_path = try std.fs.path.join(collector.allocator(), &.{ tmp_dir_path, "kirana_aot_json_rt.zig" });
        const tmp_zig = try std.fs.path.join(collector.allocator(), &.{ tmp_dir_path, try std.fmt.allocPrint(collector.allocator(), "{s}.aot.zig", .{stem}) });
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = rt_path, .data = aot_zig.runtime_source });
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = gc_rt_path, .data = aot_zig.gc_runtime_source });
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = ops_rt_path, .data = aot_zig.ops_runtime_source });
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = buf_rt_path, .data = aot_zig.buf_runtime_source });
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = json_rt_path, .data = aot_zig.json_runtime_source });
        if (emit_res.used.uses_proc) {
            const p = try std.fs.path.join(collector.allocator(), &.{ tmp_dir_path, "kirana_aot_proc_rt.zig" });
            try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = p, .data = aot_zig.proc_runtime_source });
        }
        if (emit_res.used.uses_net_http or emit_res.used.uses_args) {
            const p = try std.fs.path.join(collector.allocator(), &.{ tmp_dir_path, "kirana_aot_net_http_rt.zig" });
            try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = p, .data = aot_zig.net_http_runtime_source });
        }
        if (emit_res.used.uses_task) {
            const p = try std.fs.path.join(collector.allocator(), &.{ tmp_dir_path, "kirana_aot_task_rt.zig" });
            try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = p, .data = aot_zig.task_runtime_source });
        }
        if (emit_res.used.uses_ffi) {
            const p = try std.fs.path.join(collector.allocator(), &.{ tmp_dir_path, "kirana_aot_ffi_rt.zig" });
            try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = p, .data = aot_zig.ffi_runtime_source });
        }
        if (emit_res.used.uses_file) {
            const p = try std.fs.path.join(collector.allocator(), &.{ tmp_dir_path, "kirana_aot_file_rt.zig" });
            try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = p, .data = aot_zig.file_runtime_source });
        }
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = tmp_zig, .data = emit_res.source });
        const target_is_win = if (build_target) |t| std.mem.indexOf(u8, t, "windows") != null else (@import("builtin").os.tag == .windows);
        const target_is_mac = if (build_target) |t| std.mem.indexOf(u8, t, "macos") != null else (@import("builtin").os.tag == .macos);
        const default_bin = if (build_shared)
            (if (target_is_win)
                try std.fmt.allocPrint(collector.allocator(), "{s}.dll", .{stem})
            else if (target_is_mac)
                try std.fmt.allocPrint(collector.allocator(), "lib{s}.dylib", .{stem})
            else
                try std.fmt.allocPrint(collector.allocator(), "lib{s}.so", .{stem}))
        else if (is_wasm_target)
            try std.fmt.allocPrint(collector.allocator(), "{s}.wasm", .{stem})
        else if (target_is_win)
            try std.fmt.allocPrint(collector.allocator(), "{s}.exe", .{stem})
        else
            stem;
        const default_bin_path = if (project_cfg) |*pc| blk: {
            const out_dir_resolved = try pc.resolvePath(collector.allocator(), pc.out_dir);
            break :blk try std.fs.path.join(collector.allocator(), &.{ out_dir_resolved, default_bin });
        } else default_bin;
        const final_out = out_path orelse default_bin_path;
        if (std.fs.path.dirname(final_out)) |parent_dir| {
            if (parent_dir.len > 0) try std.Io.Dir.cwd().createDirPath(init.io, parent_dir);
        }
        const emit_arg = try std.fmt.allocPrint(collector.allocator(), "-femit-bin={s}", .{final_out});
        var zig_argv: std.ArrayListUnmanaged([]const u8) = .empty;
        try zig_argv.append(collector.allocator(), "zig");
        if (build_shared) {
            try zig_argv.appendSlice(collector.allocator(), &.{ "build-lib", "-dynamic", "-OReleaseFast", "-mcpu=baseline" });
            if (build_target) |t| try zig_argv.appendSlice(collector.allocator(), &.{ "-target", t });
        } else if (is_wasm_target) {
            try zig_argv.appendSlice(collector.allocator(), &.{ "build-exe", "-OReleaseSmall", "-target", "wasm32-freestanding", "-fno-entry", "-rdynamic" });
        } else {
            try zig_argv.appendSlice(collector.allocator(), &.{ "build-exe", "-OReleaseFast", "-mcpu=baseline" });
            if (!build_debug_info) try zig_argv.append(collector.allocator(), "-fstrip");
            const use_gui = build_gui or (if (project_cfg) |pc| pc.gui_subsystem else false);
            if (use_gui and target_is_win) {
                try zig_argv.appendSlice(collector.allocator(), &.{ "--subsystem", "windows" });
            }
            if (build_target) |t| try zig_argv.appendSlice(collector.allocator(), &.{ "-target", t });
        }
        try zig_argv.appendSlice(collector.allocator(), &.{ emit_arg, tmp_zig });
        if (target_is_win and !build_shared and !is_wasm_target) {
            const raw_icon: ?[]u8 = if (build_icon_path) |ip|
                try collector.allocator().dupe(u8, ip)
            else if (project_cfg) |*pc|
                (if (pc.icon_path) |ic| try pc.resolvePath(collector.allocator(), ic) else null)
            else
                null;
            if (raw_icon) |icon_fs_path| {
                const icon_bytes = std.Io.Dir.cwd().readFileAlloc(init.io, icon_fs_path, collector.allocator(), .limited(8 * 1024 * 1024)) catch |err| {
                    std.debug.print("AOT icon error: cannot read '{s}' ({s})\n", .{ icon_fs_path, @errorName(err) });
                    std.process.exit(1);
                };
                const is_ico = icon_bytes.len >= 22 and icon_bytes[0] == 0 and icon_bytes[1] == 0 and icon_bytes[2] == 1 and icon_bytes[3] == 0;
                const is_png = icon_bytes.len >= 24 and std.mem.eql(u8, icon_bytes[0..8], "\x89PNG\r\n\x1a\n");
                const gen_ico = try std.fs.path.join(collector.allocator(), &.{ tmp_dir_path, "app_icon.ico" });
                if (is_ico) {
                    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = gen_ico, .data = icon_bytes });
                } else if (is_png) {
                    // Wrap PNG directly into a valid 32-bit PNG-in-ICO container (Vista+/Win10/Win11 native)
                    const png_w = std.mem.readInt(u32, icon_bytes[16..20], .big);
                    const png_h = std.mem.readInt(u32, icon_bytes[20..24], .big);
                    var ico_buf = try collector.allocator().alloc(u8, 22 + icon_bytes.len);
                    @memset(ico_buf[0..22], 0);
                    ico_buf[2] = 1; // type = ICO
                    ico_buf[4] = 1; // count = 1
                    ico_buf[6] = if (png_w >= 256) 0 else @intCast(png_w);
                    ico_buf[7] = if (png_h >= 256) 0 else @intCast(png_h);
                    std.mem.writeInt(u16, ico_buf[10..12], 1, .little); // color planes
                    std.mem.writeInt(u16, ico_buf[12..14], 32, .little); // bpp
                    std.mem.writeInt(u32, ico_buf[14..18], @intCast(icon_bytes.len), .little);
                    std.mem.writeInt(u32, ico_buf[18..22], 22, .little); // image offset
                    @memcpy(ico_buf[22..], icon_bytes);
                    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = gen_ico, .data = ico_buf });
                } else {
                    std.debug.print("AOT icon error: '{s}' must be a .ico or .png file\n", .{icon_fs_path});
                    std.process.exit(1);
                }
                const rc_path = try std.fs.path.join(collector.allocator(), &.{ tmp_dir_path, "app_icon.rc" });
                try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = rc_path, .data = "1 ICON \"app_icon.ico\"\n" });
                try zig_argv.append(collector.allocator(), rc_path);
            }
        }
        if (link_libs.items.len > 0 or build_shared) try zig_argv.append(collector.allocator(), "-lc");
        for (lib_dirs.items) |d| try zig_argv.appendSlice(collector.allocator(), &.{ "-L", d });
        for (link_libs.items) |l| try zig_argv.append(collector.allocator(), try std.fmt.allocPrint(collector.allocator(), "-l{s}", .{l}));
        var child = try std.process.spawn(init.io, .{ .argv = zig_argv.items });
        const term = try child.wait(init.io);
        if (term != .exited or term.exited != 0) {
            std.Io.Dir.cwd().deleteTree(init.io, tmp_dir_path) catch {};
            std.debug.print("AOT native compilation failed\n", .{});
            std.process.exit(1);
        }
        writeStdout(init.io, "Built native AOT binary: {s}\n", .{final_out});
        return;
    }
    if (std.mem.eql(u8, active_mode, "debug")) {
        try cli_debugger.run(std.heap.smp_allocator, init.io, init.minimal.environ, &chunk, &source_manager, break_line);
        return;
    }
    if (std.mem.eql(u8, active_mode, "run") or std.mem.eql(u8, active_mode, "test") or std.mem.eql(u8, active_mode, "trace") or std.mem.eql(u8, active_mode, "bytecode")) {
        if (std.mem.eql(u8, active_mode, "bytecode") or std.mem.eql(u8, active_mode, "trace")) {
            var buffer: [192]u8 = undefined;
            for (chunk.code.items, 0..) |_, instruction| {
                const text = debug_mod.formatInstruction(&buffer, &chunk, instruction) catch "<invalid instruction>";
                writeStdout(init.io, "{s}\n", .{text});
            }
            if (std.mem.eql(u8, active_mode, "bytecode")) return;
            writeStdout(init.io, "--- execution ---\n", .{});
        }
        var vm = try Vm.init(std.heap.smp_allocator);
        vm.host_io = init.io;
        vm.environ = init.minimal.environ;
        vm.script_args = script_args.items;
        vm.metrics.enabled = profile.enabled;
        vm.collector.profile_io = if (profile.enabled) init.io else null;
        defer vm.deinit();
        profile.begin();
        logger.log(.debug, "vm", "executing chunk ({d} instructions)", .{chunk.code.items.len});
        const result = vm.run(&chunk) catch |err| {
            const location: @import("kirana_bytecode").SourceLocation = if (vm.fault_ip < chunk.source_map.items.len) chunk.source_map.items[vm.fault_ip] else .{ .start_offset = 0, .end_offset = 0, .line = 1, .column = 1 };
            var exception_message_buffer: [512]u8 = undefined;
            const origin = source_manager.get(@fromBackingInt(@intCast(location.source_id))) orelse managed_source;
            const primary_msg = if (err == error.RaisedException and !vm.last_exception.isNil())
                exception_diagnostics.formatRaised(&exception_message_buffer, vm, vm.last_exception)
            else if (vm.errorDetail()) |detail|
                detail
            else
                exception_diagnostics.formatMessage(&exception_message_buffer, err);
            const hint = if (err == error.RaisedException) "handle this exception with try/except (nodu/tappu) or inspect the traceback above" else cli_diagnostics.runtimeErrorHint(err);
            if (diagnostic_format == .human) {
                cli_diagnostics.printPythonRuntimeError(&vm, &chunk, &source_manager, managed_source, primary_msg, hint, @backingInt(logger.level) >= @backingInt(cli_diagnostics.LogLevel.debug));
            } else {
                cli_diagnostics.printWithNote(collector.allocator(), diagnostic_format, origin.name, origin.text, "KIRANA-RUNTIME-001", primary_msg, hint, location);
            }
            std.process.exit(1);
        };
        profile.end(.execute);
        profile.report(&vm, pipeline.timings);
        _ = result;
        return;
    }
    unreachable;
}
fn printHelp(io: std.Io) void {
    writeStdout(io,
        \\KiranaLang - lightweight trilingual (English, Kannada Unicode & Kanglish) programming language
        \\
        \\Usage: kirana <command> [--lang en|kn|knu] [--port N] <file.krn>
        \\
        \\Commands:
        \\  check       Resolve, type-check, compile and verify a module
        \\  run         Compile and execute a module on the bytecode VM
        \\  build       Compile a module AOT to a native binary via Zig/LLVM (-o out)
        \\  test        Run a KiranaLang test suite (.krn)
        \\  debug       Launch interactive source-level debugger
        \\  dap         Launch Debug Adapter Protocol server over stdio (VS Code)
        \\  serve       Serve a module over HTTP/1.1 (compile once, run per request)
        \\  cgi         Execute a module as a serverless CGI HTTP handler
        \\  trace       Disassemble, then execute a module
        \\  bytecode    Print verified bytecode with source locations
        \\  tokens      Print the token stream
        \\  fmt         Format a file in place
        \\  fmt-check   Exit nonzero when formatting differs
        \\
        \\Options:
        \\  --lang en|kn|knu  Override source profile (default: en; kn=Kanglish, knu=Kannada Unicode)
        \\  -o, --out     Output path for 'build'
        \\  --target T    Cross-compile target for 'build' (e.g. wasm, x86_64-linux-musl)
        \\  --shared      Build a C-ABI shared library (.dll/.so/.dylib) instead of an executable
        \\  --embedded    Compile in strict zero-GC bare-metal embedded mode (requires --map)
        \\  --map FILE    External board.map.json hardware/target mapping for --embedded
        \\  --static-lib  Emit a static archive (.a) + C header (.h) in --embedded mode
        \\  --format FMT  Embedded output format: obj|elf|bin|hex|static-lib (auto from -o ext)
        \\  --host ADDR   Bind IPv4 address for 'serve' (default: 127.0.0.1)
        \\  --port N      Port for 'serve' (default: 8080)
        \\  --break LINE  Initial breakpoint line for 'debug'
        \\  --diagnostic-format human|compact|json
        \\  --log-level LEVEL  Set debug log level (error|warn|info|debug|trace) or KIRANA_LOG_LEVEL
        \\  -v, --verbose      Enable debug logging and crash local-variable snapshots
        \\  --profile          Report phase timings and root VM/scheduler counters
        \\  -h, --help    Show this help
        \\  -V, --version Show the compiler version
        \\
    , .{});
}
