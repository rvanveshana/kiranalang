//! Recursive project test discovery & runner for `kirana test` (with optional `--json` export).
//! Discovers `*_test.krn` and `test_*.krn` inside the project's `tests/` directory (never `.spec`).

const std = @import("std");
const project_mod = @import("project.zig");

pub const CaseRecord = struct {
    path: []u8,
    passed: bool,
    duration_ms: i64,
    stdout: []u8,
    stderr: []u8,

    pub fn deinit(self: *CaseRecord, allocator: std.mem.Allocator) void {
        allocator.free(self.path);
        allocator.free(self.stdout);
        allocator.free(self.stderr);
    }
};

pub fn isTestFilename(name: []const u8) bool {
    if (!std.mem.endsWith(u8, name, ".krn")) return false;
    return std.mem.endsWith(u8, name, "_test.krn") or std.mem.startsWith(u8, name, "test_");
}

pub fn shouldSkipDir(name: []const u8) bool {
    return std.mem.eql(u8, name, ".git") or
        std.mem.eql(u8, name, ".kirana") or
        std.mem.eql(u8, name, "dist") or
        std.mem.eql(u8, name, "vendor") or
        std.mem.eql(u8, name, "zig-out") or
        std.mem.eql(u8, name, ".zig-cache") or
        std.mem.eql(u8, name, "node_modules");
}

fn collectDir(
    allocator: std.mem.Allocator,
    io: std.Io,
    dir_path: []const u8,
    filter: ?[]const u8,
    out: *std.ArrayListUnmanaged([]u8),
) !void {
    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        const joined = if (std.mem.eql(u8, dir_path, "."))
            try allocator.dupe(u8, entry.name)
        else
            try std.fs.path.join(allocator, &.{ dir_path, entry.name });
        errdefer allocator.free(joined);
        if (entry.kind == .directory) {
            if (!shouldSkipDir(entry.name)) {
                try collectDir(allocator, io, joined, filter, out);
            }
            allocator.free(joined);
        } else if (entry.kind == .file and isTestFilename(entry.name)) {
            if (filter) |f| {
                if (std.mem.indexOf(u8, joined, f) == null) {
                    allocator.free(joined);
                    continue;
                }
            }
            try out.append(allocator, joined);
        } else {
            allocator.free(joined);
        }
    }
}

fn lessStr(_: void, a: []u8, b: []u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

fn writeJsonEscaped(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, s: []const u8) !void {
    try out.append(allocator, '"');
    for (s) |c| {
        switch (c) {
            '"' => try out.appendSlice(allocator, "\\\""),
            '\\' => try out.appendSlice(allocator, "\\\\"),
            '\n' => try out.appendSlice(allocator, "\\n"),
            '\r' => try out.appendSlice(allocator, "\\r"),
            '\t' => try out.appendSlice(allocator, "\\t"),
            else => {
                if (c < 0x20) {
                    var buf: [6]u8 = undefined;
                    const esc = std.fmt.bufPrint(&buf, "\\u{x:0>4}", .{c}) catch continue;
                    try out.appendSlice(allocator, esc);
                } else {
                    try out.append(allocator, c);
                }
            },
        }
    }
    try out.append(allocator, '"');
}

fn writeJsonReport(
    allocator: std.mem.Allocator,
    io: std.Io,
    json_path: []const u8,
    root_label: []const u8,
    records: []const CaseRecord,
    passed: usize,
    failed: usize,
    total_ms: i64,
) !void {
    if (std.fs.path.dirname(json_path)) |parent| {
        if (parent.len > 0) try std.Io.Dir.cwd().createDirPath(io, parent);
    }
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    defer buf.deinit(allocator);
    const total = passed + failed;
    const pct: f64 = if (total > 0) (@as(f64, @floatFromInt(passed)) * 100.0) / @as(f64, @floatFromInt(total)) else 100.0;
    var num_buf: [256]u8 = undefined;

    try buf.appendSlice(allocator, "{\"schema_version\":\"1.0\",\"metadata\":{\"title\":");
    try writeJsonEscaped(&buf, allocator, root_label);
    try buf.appendSlice(allocator, ",\"description\":\"Automated KiranaLang Test Discovery Run\",\"tested_by\":\"kirana test\"},\"summary\":");
    const sum_str = try std.fmt.bufPrint(
        &num_buf,
        "{{\"total\":{d},\"passed\":{d},\"failed\":{d},\"errored\":0,\"skipped\":0,\"pass_rate_pct\":{d:.2},\"duration_ms\":{d}}}",
        .{ total, passed, failed, pct, total_ms },
    );
    try buf.appendSlice(allocator, sum_str);
    try buf.appendSlice(allocator, ",\"suites\":[{\"name\":");
    try writeJsonEscaped(&buf, allocator, root_label);
    const suite_meta = try std.fmt.bufPrint(
        &num_buf,
        ",\"description\":\"Discovered test files\",\"total\":{d},\"passed\":{d},\"failed\":{d},\"errored\":0,\"skipped\":0,\"duration_ms\":{d},\"cases\":[",
        .{ total, passed, failed, total_ms },
    );
    try buf.appendSlice(allocator, suite_meta);
    for (records, 0..) |rec, idx| {
        if (idx > 0) try buf.append(allocator, ',');
        try buf.appendSlice(allocator, "{\"name\":");
        try writeJsonEscaped(&buf, allocator, rec.path);
        try buf.appendSlice(allocator, ",\"suite\":");
        try writeJsonEscaped(&buf, allocator, root_label);
        try buf.appendSlice(allocator, if (rec.passed) ",\"status\":\"passed\",\"duration_ms\":" else ",\"status\":\"failed\",\"duration_ms\":");
        const dt_str = try std.fmt.bufPrint(&num_buf, "{d}", .{rec.duration_ms});
        try buf.appendSlice(allocator, dt_str);
        try buf.appendSlice(allocator, ",\"error\":");
        try writeJsonEscaped(&buf, allocator, if (rec.passed) "" else rec.stderr);
        try buf.appendSlice(allocator, ",\"logs\":[");
        if (rec.stdout.len > 0) try writeJsonEscaped(&buf, allocator, rec.stdout);
        try buf.appendSlice(allocator, "]}");
    }
    try buf.appendSlice(allocator, "]}]}\n");
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = json_path, .data = buf.items });
}

fn writeLine(io: std.Io, comptime fmt: []const u8, args: anytype) void {
    var stdout_file = std.Io.File.stdout();
    var buf: [4096]u8 = undefined;
    var w = stdout_file.writer(io, &buf);
    w.interface.print(fmt, args) catch {};
    w.interface.flush() catch {};
}

pub fn runDiscovery(
    allocator: std.mem.Allocator,
    io: std.Io,
    project_cfg: ?*const project_mod.ProjectConfig,
    target_or_filter: ?[]const u8,
    json_out_path: ?[]const u8,
) !u8 {
    var search_dir: []u8 = undefined;
    var filter: ?[]const u8 = null;

    if (target_or_filter) |arg| {
        if (std.Io.Dir.cwd().openDir(io, arg, .{})) |d| {
            d.close(io);
            search_dir = try allocator.dupe(u8, arg);
        } else |_| {
            filter = arg;
            search_dir = if (project_cfg) |pc| try pc.resolvePath(allocator, pc.tests_dir) else try allocator.dupe(u8, "tests");
        }
    } else {
        search_dir = if (project_cfg) |pc| try pc.resolvePath(allocator, pc.tests_dir) else try allocator.dupe(u8, "tests");
    }
    defer allocator.free(search_dir);

    var files: std.ArrayListUnmanaged([]u8) = .empty;
    defer {
        for (files.items) |f| allocator.free(f);
        files.deinit(allocator);
    }
    try collectDir(allocator, io, search_dir, filter, &files);
    std.mem.sort([]u8, files.items, {}, lessStr);

    if (files.items.len == 0) {
        writeLine(io, "kirana test: no matching *_test.krn / test_*.krn files found in '{s}'\n", .{search_dir});
        return 1;
    }

    var exe_buf: [std.fs.max_path_bytes]u8 = undefined;
    const exe_len = try std.process.executablePath(io, &exe_buf);
    const exe_path = exe_buf[0..exe_len];

    var records: std.ArrayListUnmanaged(CaseRecord) = .empty;
    defer {
        for (records.items) |*r| r.deinit(allocator);
        records.deinit(allocator);
    }

    var passed: usize = 0;
    var failed: usize = 0;
    var total_ms: i64 = 0;

    for (files.items) |file_path| {
        const t0 = std.Io.Clock.now(.awake, io).nanoseconds;
        const res = try std.process.run(allocator, io, .{ .argv = &.{ exe_path, "test", file_path } });
        const t1 = std.Io.Clock.now(.awake, io).nanoseconds;
        const dt_ms: i64 = @intCast(@divTrunc(@max(0, t1 - t0), 1_000_000));
        total_ms += dt_ms;

        const ok = (res.term == .exited and res.term.exited == 0);
        if (ok) {
            passed += 1;
            writeLine(io, "PASS  {s} ({d}ms)\n", .{ file_path, dt_ms });
        } else {
            failed += 1;
            writeLine(io, "FAIL  {s} ({d}ms)\n", .{ file_path, dt_ms });
            if (res.stdout.len > 0) writeLine(io, "{s}\n", .{res.stdout});
            if (res.stderr.len > 0) writeLine(io, "{s}\n", .{res.stderr});
        }
        try records.append(allocator, .{
            .path = try allocator.dupe(u8, file_path),
            .passed = ok,
            .duration_ms = dt_ms,
            .stdout = res.stdout,
            .stderr = res.stderr,
        });
    }

    writeLine(io, "\nKirana Test Summary: {d} passed, {d} failed ({d} total, {d}ms)\n", .{ passed, failed, passed + failed, total_ms });
    if (json_out_path) |jp| {
        const label = if (project_cfg) |pc| (pc.bin_name orelse "Kirana Test Suite") else "Kirana Test Suite";
        try writeJsonReport(allocator, io, jp, label, records.items, passed, failed, total_ms);
        writeLine(io, "Wrote JSON test report: {s}\n", .{jp});
    }
    return if (failed == 0) 0 else 1;
}

test "isTestFilename matches *_test.krn and test_*.krn only" {
    try std.testing.expect(isTestFilename("ranking_service_test.krn"));
    try std.testing.expect(isTestFilename("test_auth.krn"));
    try std.testing.expect(!isTestFilename("ranking.spec.krn"));
    try std.testing.expect(!isTestFilename("ranking_service.krn"));
    try std.testing.expect(!isTestFilename("README.md"));
}
