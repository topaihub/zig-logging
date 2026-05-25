const std = @import("std");
const record_model = @import("../core/record.zig");
const level_model = @import("../core/level.zig");

pub const LogLevel = level_model.LogLevel;
pub const LogField = record_model.LogField;
pub const LogFieldValue = record_model.LogFieldValue;
pub const LogRecord = record_model.LogRecord;

pub const ConsoleStyle = enum {
    pretty,
    compact,
    json,
};

pub const ConsoleColorMode = enum {
    auto,
    always,
    never,
};

/// Render a log record into the given writer according to the specified style.
///
/// This is a pure formatting function — it does not perform any I/O or
/// TTY detection. The caller is responsible for determining `use_ansi`
/// before calling.
pub fn render(writer: *std.Io.Writer, style: ConsoleStyle, use_ansi: bool, record: *const LogRecord) !void {
    switch (style) {
        .json => {
            try record.writeJson(writer);
        },
        .compact => {
            try writer.writeByte('[');
            try writeCompactLevel(writer, record.level, use_ansi);
            try writer.writeAll("] ");
            try writer.print("{s}: {s}", .{ record.subsystem, record.message });
            try appendContext(writer, record);
            try appendFieldPairs(writer, record.fields);
        },
        .pretty => {
            const ts = try formatPrettyTimestamp(std.heap.page_allocator, record.ts_unix_ms);
            defer std.heap.page_allocator.free(ts);
            try writer.print("{s} ", .{ts});
            try writePrettyLevel(writer, record.level, use_ansi);
            try writer.writeByte(' ');
            if (!try renderPrettyTyped(writer, record) and
                !try renderPrettyRequestSpan(writer, record) and
                !try renderPrettyMethodTrace(writer, record) and
                !try renderPrettyStepSpan(writer, record))
            {
                try writer.print("{s}: {s}", .{ record.subsystem, record.message });
                try appendContext(writer, record);
                try appendFieldPairs(writer, record.fields);
            }
        },
    }
    try writer.writeByte('\n');
}

// ── Pretty style helpers ──

fn renderPrettyTyped(writer: *std.Io.Writer, record: *const LogRecord) !bool {
    return switch (record.kind) {
        .request => try renderPrettyRequestSpan(writer, record),
        .method => try renderPrettyMethodTrace(writer, record),
        .step => try renderPrettyStepSpan(writer, record),
        .summary => false,
        .generic => false,
    };
}

fn renderPrettyRequestSpan(writer: *std.Io.Writer, record: *const LogRecord) !bool {
    if (!std.mem.eql(u8, record.subsystem, "request")) return false;

    const trace_id = record.trace_id orelse return false;
    const method = fieldString(record.fields, "method") orelse return false;
    const path = fieldString(record.fields, "path") orelse return false;
    const query = fieldString(record.fields, "query");

    try writer.print("request{{trace_id={s}", .{trace_id});
    if (record.request_id) |request_id| {
        try writer.print(" request_id={s}", .{request_id});
    }
    try writer.print(" method={s} path={s}", .{ method, path });
    if (query) |value| {
        try writer.print(" query={s}", .{value});
    }
    try writer.print("}}: {s}", .{record.message});
    if (record.error_code) |error_code| {
        try writer.print(" error_code={s}", .{error_code});
    }
    if (record.duration_ms) |duration_ms| {
        try writer.print(" duration_ms={d}", .{duration_ms});
    }
    try appendFieldPairsSkipping(writer, record.fields, &.{ "method", "path", "query" });
    return true;
}

fn renderPrettyStepSpan(writer: *std.Io.Writer, record: *const LogRecord) !bool {
    const step = fieldString(record.fields, "step") orelse return false;
    if (!std.mem.eql(u8, record.message, "Step started") and !std.mem.eql(u8, record.message, "Step completed")) return false;

    try writer.print("{s}{{step={s}}}: {s}", .{ record.subsystem, step, record.message });
    try appendContext(writer, record);
    try appendFieldPairsSkipping(writer, record.fields, &.{"step"});
    return true;
}

fn renderPrettyMethodTrace(writer: *std.Io.Writer, record: *const LogRecord) !bool {
    if (!std.mem.eql(u8, record.subsystem, "method")) return false;
    const method = fieldString(record.fields, "method") orelse return false;
    if (!(std.mem.eql(u8, record.message, "ENTRY") or std.mem.eql(u8, record.message, "EXIT") or std.mem.eql(u8, record.message, "ERROR"))) return false;

    if (record.trace_id) |trace_id| {
        try writer.print("TraceId:{s}|{s}|{s}", .{ trace_id, record.message, method });
    } else {
        try writer.print("{s}|{s}", .{ record.message, method });
    }
    try appendFieldPairsSkipping(writer, record.fields, &.{"method"});
    return true;
}

fn writePrettyLevel(writer: *std.Io.Writer, level: LogLevel, use_ansi: bool) !void {
    if (use_ansi) try writer.writeAll(ansiLevelStart(level));
    try writer.print("{s: >5}", .{prettyLevelText(level)});
    if (use_ansi) try writer.writeAll("\x1b[0m");
}

// ── Compact style helpers ──

fn writeCompactLevel(writer: *std.Io.Writer, level: LogLevel, use_ansi: bool) !void {
    if (use_ansi) try writer.writeAll(ansiLevelStart(level));
    try writer.writeAll(level.asText());
    if (use_ansi) try writer.writeAll("\x1b[0m");
}

// ── Shared helpers ──

fn appendContext(writer: *std.Io.Writer, record: *const LogRecord) !void {
    if (record.trace_id) |trace_id| {
        try writer.print(" trace={s}", .{trace_id});
    }
    if (record.request_id) |request_id| {
        try writer.print(" request={s}", .{request_id});
    }
    if (record.error_code) |error_code| {
        try writer.print(" error_code={s}", .{error_code});
    }
    if (record.duration_ms) |duration_ms| {
        try writer.print(" duration_ms={d}", .{duration_ms});
    }
}

fn appendFieldPairs(writer: *std.Io.Writer, fields: []const LogField) !void {
    for (fields) |field| {
        try writer.print(" {s}=", .{field.key});
        try appendFieldValue(writer, field.value);
    }
}

fn appendFieldPairsSkipping(writer: *std.Io.Writer, fields: []const LogField, skipped: []const []const u8) !void {
    field_loop: for (fields) |field| {
        for (skipped) |key| {
            if (std.mem.eql(u8, field.key, key)) continue :field_loop;
        }
        try writer.print(" {s}=", .{field.key});
        try appendFieldValue(writer, field.value);
    }
}

fn appendFieldValue(writer: *std.Io.Writer, value: LogFieldValue) !void {
    switch (value) {
        .string => |text| try writer.print("\"{s}\"", .{text}),
        .int => |number| try writer.print("{}", .{number}),
        .uint => |number| try writer.print("{}", .{number}),
        .float => |number| try writer.print("{}", .{number}),
        .bool => |flag| try writer.writeAll(if (flag) "true" else "false"),
        .null => try writer.writeAll("null"),
    }
}

fn fieldString(fields: []const LogField, key: []const u8) ?[]const u8 {
    for (fields) |field| {
        if (!std.mem.eql(u8, field.key, key)) continue;
        return switch (field.value) {
            .string => |text| text,
            else => null,
        };
    }
    return null;
}

// ── ANSI color helpers ──

pub fn ansiEnabledForMode(mode: ConsoleColorMode, is_terminal: bool) bool {
    return switch (mode) {
        .auto => is_terminal,
        .always => true,
        .never => false,
    };
}

fn ansiLevelStart(level: LogLevel) []const u8 {
    return switch (level) {
        .trace, .silent => "\x1b[90m",
        .debug => "\x1b[34m",
        .info => "\x1b[32m",
        .warn => "\x1b[33m",
        .@"error", .fatal => "\x1b[31m",
    };
}

fn prettyLevelText(level: LogLevel) []const u8 {
    return switch (level) {
        .trace => "TRACE",
        .debug => "DEBUG",
        .info => "INFO",
        .warn => "WARN",
        .@"error" => "ERROR",
        .fatal => "FATAL",
        .silent => "SILENT",
    };
}

// ── Timestamp formatting ──

fn formatPrettyTimestamp(allocator: std.mem.Allocator, ts_unix_ms: i64) ![]u8 {
    const seconds = @divFloor(ts_unix_ms, 1000);
    const millis = @mod(ts_unix_ms, 1000);
    const epoch_seconds: u64 = @intCast(seconds);
    const day_seconds = 86_400;
    const days_since_epoch = @divFloor(epoch_seconds, day_seconds);
    const secs_of_day = epoch_seconds % day_seconds;

    const date = civilFromDays(@as(i64, @intCast(days_since_epoch)));
    const hour = secs_of_day / 3600;
    const minute = (secs_of_day % 3600) / 60;
    const second = secs_of_day % 60;

    var managed = std.array_list.Managed(u8).init(allocator);
    try managed.ensureTotalCapacity(64);
    var buf = managed.moveToUnmanaged();
    defer buf.deinit(allocator);
    var writer = std.Io.Writer.fromArrayList(&buf);

    const year: u64 = @intCast(date.year);
    const month: u8 = date.month;
    const day: u8 = date.day;
    try appendPaddedUnsigned(&writer, year, 4);
    try writer.writeByte('-');
    try appendPaddedUnsigned(&writer, month, 2);
    try writer.writeByte('-');
    try appendPaddedUnsigned(&writer, day, 2);
    try writer.writeByte('T');
    try appendPaddedUnsigned(&writer, hour, 2);
    try writer.writeAll(":");
    try appendPaddedUnsigned(&writer, minute, 2);
    try writer.writeAll(":");
    try appendPaddedUnsigned(&writer, second, 2);
    try writer.writeAll(".");
    try appendPaddedUnsigned(&writer, millis, 3);
    try writer.writeByte('Z');

    const list = writer.toArrayList();
    return allocator.dupe(u8, list.items);
}

const CivilDate = struct {
    year: i64,
    month: u8,
    day: u8,
};

fn civilFromDays(z: i64) CivilDate {
    const z_adj = z + 719468;
    const era = @divFloor(if (z_adj >= 0) z_adj else z_adj - 146096, 146097);
    const doe = z_adj - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const y = yoe + era * 400;
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const d: i64 = doy - @divFloor(153 * mp + 2, 5) + 1;
    const m: i64 = mp + (if (mp < 10) @as(i64, 3) else @as(i64, -9));
    return .{
        .year = y + (if (m <= 2) @as(i64, 1) else @as(i64, 0)),
        .month = @intCast(m),
        .day = @intCast(d),
    };
}

fn appendPaddedUnsigned(writer: *std.Io.Writer, value: anytype, width: usize) !void {
    var buffer: [20]u8 = undefined;
    var current = @as(u64, @intCast(value));
    var index: usize = buffer.len;

    if (current == 0) {
        index -= 1;
        buffer[index] = '0';
    } else {
        while (current > 0) {
            index -= 1;
            buffer[index] = @as(u8, @intCast('0' + (current % 10)));
            current /= 10;
        }
    }

    const digits = buffer.len - index;
    var pad: usize = width;
    while (pad > digits) : (pad -= 1) {
        try writer.writeByte('0');
    }
    try writer.writeAll(buffer[index..]);
}
