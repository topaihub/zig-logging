const std = @import("std");
const logging = @import("zig-logging");

test "create with no config defaults to console pretty" {
    var managed = try logging.create(std.testing.allocator, .{});
    defer managed.deinit();

    try std.testing.expect(managed.console_sink != null);
    try std.testing.expect(managed.trace_console_sink == null);
    try std.testing.expect(managed.file_sink == null);
    try std.testing.expect(managed.trace_file_sink == null);
    try std.testing.expect(managed.rotating_sink == null);
    try std.testing.expect(managed.multi_sink == null);
    try std.testing.expectEqual(logging.ConsoleStyle.pretty, managed.console_sink.?.style);
}

test "create with console only produces one console sink" {
    var managed = try logging.create(std.testing.allocator, .{
        .console = .{ .style = .compact },
    });
    defer managed.deinit();

    try std.testing.expect(managed.console_sink != null);
    try std.testing.expect(managed.trace_console_sink == null);
    try std.testing.expect(managed.multi_sink == null);
    try std.testing.expectEqual(logging.ConsoleStyle.compact, managed.console_sink.?.style);
}

test "create with trace_console only produces trace console sink" {
    var managed = try logging.create(std.testing.allocator, .{
        .trace_console = .{ .color_mode = .always },
    });
    defer managed.deinit();

    try std.testing.expect(managed.trace_console_sink != null);
    try std.testing.expect(managed.console_sink == null);
    try std.testing.expect(managed.multi_sink == null);
}

test "create with file only produces jsonl sink without multi" {
    var tmp_dir = std.testing.tmpDir(.{});
    defer tmp_dir.cleanup();

    const root_path = try tmp_dir.dir.realPathFileAlloc(std.testing.io, ".", std.testing.allocator);
    defer std.testing.allocator.free(root_path);

    const file_path = try std.fs.path.join(std.testing.allocator, &.{ root_path, "test.jsonl" });
    defer std.testing.allocator.free(file_path);

    var managed = try logging.create(std.testing.allocator, .{
        .file = .{ .path = file_path },
    });
    defer managed.deinit();

    try std.testing.expect(managed.file_sink != null);
    try std.testing.expect(managed.console_sink == null);
    try std.testing.expect(managed.multi_sink == null);
}

test "create with console and file produces multi_sink" {
    var tmp_dir = std.testing.tmpDir(.{});
    defer tmp_dir.cleanup();

    const root_path = try tmp_dir.dir.realPathFileAlloc(std.testing.io, ".", std.testing.allocator);
    defer std.testing.allocator.free(root_path);

    const file_path = try std.fs.path.join(std.testing.allocator, &.{ root_path, "test.jsonl" });
    defer std.testing.allocator.free(file_path);

    var managed = try logging.create(std.testing.allocator, .{
        .console = .{ .style = .pretty },
        .file = .{ .path = file_path },
    });
    defer managed.deinit();

    try std.testing.expect(managed.console_sink != null);
    try std.testing.expect(managed.file_sink != null);
    try std.testing.expect(managed.multi_sink != null);
}

test "create with console and rotating produces multi_sink" {
    var managed = try logging.create(std.testing.allocator, .{
        .console = .{ .style = .compact },
        .rotating = .{ .log_dir = "test_logs", .prefix = "matrix" },
    });
    defer managed.deinit();

    try std.testing.expect(managed.console_sink != null);
    try std.testing.expect(managed.rotating_sink != null);
    try std.testing.expect(managed.multi_sink != null);
}

test "create with trace_console and trace_file produces multi_sink" {
    var tmp_dir = std.testing.tmpDir(.{});
    defer tmp_dir.cleanup();

    const root_path = try tmp_dir.dir.realPathFileAlloc(std.testing.io, ".", std.testing.allocator);
    defer std.testing.allocator.free(root_path);

    const file_path = try std.fs.path.join(std.testing.allocator, &.{ root_path, "trace.log" });
    defer std.testing.allocator.free(file_path);

    var managed = try logging.create(std.testing.allocator, .{
        .trace_console = .{},
        .trace_file = .{ .path = file_path },
    });
    defer managed.deinit();

    try std.testing.expect(managed.trace_console_sink != null);
    try std.testing.expect(managed.trace_file_sink != null);
    try std.testing.expect(managed.multi_sink != null);
}

test "create with console and trace_console produces multi_sink (coexistence)" {
    var managed = try logging.create(std.testing.allocator, .{
        .console = .{ .style = .pretty },
        .trace_console = .{ .color_mode = .never },
    });
    defer managed.deinit();

    try std.testing.expect(managed.console_sink != null);
    try std.testing.expect(managed.trace_console_sink != null);
    try std.testing.expect(managed.multi_sink != null);
}
