const std = @import("std");
const config_mod = @import("config.zig");

pub const LogConfig = config_mod.LogConfig;

pub const ConfigValidationError = error{
    DuplicateOutputModeConflict,
};

/// Validate a LogConfig for semantic conflicts before sink allocation.
///
/// Currently all sink combinations are valid. This validator exists as a
/// guard for future matrix growth — when new sink types or modes are added,
/// impossible combinations should be rejected here rather than discovered
/// at runtime through partial construction failures.
///
/// Called at the start of `create()` before any allocation occurs.
pub fn validate(_: LogConfig) ConfigValidationError!void {
    // All current combinations are valid:
    // - console + trace_console coexist (composed via MultiSink)
    // - Any file sinks coexist (file, trace_file, rotating)
    // - Any console + any file is valid
    // - Zero sinks configured defaults to console pretty (handled in create())
    //
    // Future validators may reject:
    // - Duplicate output mode conflicts if new sink types overlap semantically
}

test "validate accepts console only" {
    try validate(.{ .console = .{} });
}

test "validate accepts trace_console only" {
    try validate(.{ .trace_console = .{} });
}

test "validate accepts console and trace_console coexistence" {
    try validate(.{ .console = .{}, .trace_console = .{} });
}

test "validate accepts console with file" {
    try validate(.{ .console = .{}, .file = .{ .path = "test.jsonl" } });
}

test "validate accepts trace_console with trace_file" {
    try validate(.{ .trace_console = .{}, .trace_file = .{ .path = "trace.log" } });
}

test "validate accepts zero config" {
    try validate(.{});
}

test "validate accepts rotating with file" {
    try validate(.{ .rotating = .{}, .file = .{ .path = "app.jsonl" } });
}

test "validate accepts all sinks together" {
    try validate(.{
        .console = .{},
        .trace_console = .{},
        .file = .{ .path = "app.jsonl" },
        .trace_file = .{ .path = "trace.log" },
        .rotating = .{},
    });
}
