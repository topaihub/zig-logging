const std = @import("std");
const level_model = @import("../core/level.zig");
const record_model = @import("../core/record.zig");
const sink_model = @import("../core/sink.zig");
const console_render = @import("console_render.zig");
const console_emit = @import("console_emit.zig");

pub const LogLevel = level_model.LogLevel;
pub const LogField = record_model.LogField;
pub const LogFieldValue = record_model.LogFieldValue;
pub const LogRecord = record_model.LogRecord;
pub const LogSink = sink_model.LogSink;

pub const ConsoleStyle = console_render.ConsoleStyle;
pub const ConsoleColorMode = console_render.ConsoleColorMode;
pub const EmitFn = console_emit.EmitFn;

pub const ConsoleStreamRouting = enum {
    split,
    stdout,
    stderr,
};

pub const ConsoleSink = struct {
    min_level: LogLevel = .info,
    style: ConsoleStyle = .pretty,
    color_mode: ConsoleColorMode = .auto,
    stream_routing: ConsoleStreamRouting = .split,
    degraded: bool = false,
    dropped_records: usize = 0,
    emitter_ctx: ?*anyopaque = null,
    emitter_fn: ?EmitFn = null,
    mutex: std.atomic.Mutex = .unlocked,

    const Self = @This();

    const vtable = LogSink.VTable{
        .write = writeErased,
        .flush = flushErased,
        .deinit = deinitErased,
        .name = nameErased,
    };

    pub fn init(min_level: LogLevel, style: ConsoleStyle) Self {
        return .{
            .min_level = min_level,
            .style = style,
            .color_mode = .auto,
        };
    }

    pub fn initWithColorMode(min_level: LogLevel, style: ConsoleStyle, color_mode: ConsoleColorMode) Self {
        return .{
            .min_level = min_level,
            .style = style,
            .color_mode = color_mode,
        };
    }

    pub fn setEmitter(self: *Self, ctx: *anyopaque, emit_fn: EmitFn) void {
        while (!self.mutex.tryLock()) {}
        defer self.mutex.unlock();
        self.emitter_ctx = ctx;
        self.emitter_fn = emit_fn;
    }

    pub fn asLogSink(self: *Self) LogSink {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn deinit(_: *Self) void {}

    pub fn flush(_: *Self) void {}

    pub fn write(self: *Self, record: *const LogRecord) void {
        while (!self.mutex.tryLock()) {}
        defer self.mutex.unlock();

        if (@intFromEnum(record.level) < @intFromEnum(self.min_level)) {
            return;
        }

        const to_stderr = switch (self.stream_routing) {
            .split => @intFromEnum(record.level) >= @intFromEnum(LogLevel.warn),
            .stdout => false,
            .stderr => true,
        };

        var threaded = std.Io.Threaded.init(std.heap.page_allocator, .{});
        defer threaded.deinit();
        const io = threaded.io();

        const use_ansi = self.shouldUseAnsi(io, to_stderr);

        // Render into buffer
        var rendered: std.ArrayListUnmanaged(u8) = .empty;
        defer rendered.deinit(std.heap.page_allocator);
        rendered.ensureTotalCapacity(std.heap.page_allocator, 4096) catch {
            self.degraded = true;
            self.dropped_records += 1;
            return;
        };

        var writer = std.Io.Writer.fromArrayList(&rendered);

        console_render.render(&writer, self.style, use_ansi, record) catch {
            self.degraded = true;
            self.dropped_records += 1;
            return;
        };

        // Get the written content back from the writer
        const list = writer.toArrayList();

        // Emit rendered bytes
        console_emit.emit(io, self.emitter_ctx, self.emitter_fn, to_stderr, list.items) catch {
            self.degraded = true;
            self.dropped_records += 1;
        };
    }

    fn shouldUseAnsi(self: *Self, io: std.Io, to_stderr: bool) bool {
        const is_terminal = if (to_stderr)
            std.Io.File.stderr().isTty(io) catch false
        else
            std.Io.File.stdout().isTty(io) catch false;
        return console_render.ansiEnabledForMode(self.color_mode, is_terminal);
    }

    fn writeErased(ptr: *anyopaque, record: *const LogRecord) void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        self.write(record);
    }

    fn flushErased(ptr: *anyopaque) void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        self.flush();
    }

    fn deinitErased(ptr: *anyopaque) void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        self.deinit();
    }

    fn nameErased(_: *anyopaque) []const u8 {
        return "console";
    }
};

test "console sink split routing keeps stdout and stderr separated" {
    const Capture = struct {
        allocator: std.mem.Allocator,
        stdout: std.ArrayListUnmanaged(u8) = .empty,
        stderr: std.ArrayListUnmanaged(u8) = .empty,

        fn deinit(self: *@This()) void {
            self.stdout.deinit(self.allocator);
            self.stderr.deinit(self.allocator);
        }

        fn emit(ptr: *anyopaque, to_stderr: bool, bytes: []const u8) !void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            if (to_stderr) {
                try self.stderr.appendSlice(self.allocator, bytes);
            } else {
                try self.stdout.appendSlice(self.allocator, bytes);
            }
        }
    };

    var capture = Capture{ .allocator = std.testing.allocator };
    defer capture.deinit();

    var sink = ConsoleSink.initWithColorMode(.trace, .json, .always);
    sink.setEmitter(&capture, Capture.emit);

    const info_record = LogRecord{
        .ts_unix_ms = 10,
        .level = .info,
        .subsystem = "runtime/dispatch",
        .message = "command started",
    };
    const error_record = LogRecord{
        .ts_unix_ms = 11,
        .level = .@"error",
        .subsystem = "runtime/dispatch",
        .message = "command failed",
        .trace_id = "trc_01",
    };
    sink.write(&info_record);
    sink.write(&error_record);

    try std.testing.expect(std.mem.indexOf(u8, capture.stdout.items, "\"level\":\"info\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, capture.stderr.items, "\"level\":\"error\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, capture.stdout.items, "\x1b[") == null);
    try std.testing.expect(std.mem.indexOf(u8, capture.stderr.items, "\x1b[") == null);
}

test "console sink routes json output to stdout when requested" {
    const Capture = struct {
        allocator: std.mem.Allocator,
        stdout: std.ArrayListUnmanaged(u8) = .empty,
        stderr: std.ArrayListUnmanaged(u8) = .empty,

        fn deinit(self: *@This()) void {
            self.stdout.deinit(self.allocator);
            self.stderr.deinit(self.allocator);
        }

        fn emit(ptr: *anyopaque, to_stderr: bool, bytes: []const u8) !void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            if (to_stderr) {
                try self.stderr.appendSlice(self.allocator, bytes);
            } else {
                try self.stdout.appendSlice(self.allocator, bytes);
            }
        }
    };

    var capture = Capture{ .allocator = std.testing.allocator };
    defer capture.deinit();

    var sink = ConsoleSink.initWithColorMode(.trace, .json, .always);
    sink.stream_routing = .stdout;
    sink.setEmitter(&capture, Capture.emit);

    const record = LogRecord{
        .ts_unix_ms = 12,
        .level = .warn,
        .subsystem = "runtime/dispatch",
        .message = "command started",
    };
    sink.write(&record);

    try std.testing.expect(std.mem.indexOf(u8, capture.stdout.items, "\"level\":\"warn\"") != null);
    try std.testing.expectEqual(@as(usize, 0), capture.stderr.items.len);
    try std.testing.expect(std.mem.indexOf(u8, capture.stdout.items, "\x1b[") == null);
}

test "console sink routes pretty output to stderr when requested" {
    const Capture = struct {
        allocator: std.mem.Allocator,
        stdout: std.ArrayListUnmanaged(u8) = .empty,
        stderr: std.ArrayListUnmanaged(u8) = .empty,

        fn deinit(self: *@This()) void {
            self.stdout.deinit(self.allocator);
            self.stderr.deinit(self.allocator);
        }

        fn emit(ptr: *anyopaque, to_stderr: bool, bytes: []const u8) !void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            if (to_stderr) {
                try self.stderr.appendSlice(self.allocator, bytes);
            } else {
                try self.stdout.appendSlice(self.allocator, bytes);
            }
        }
    };

    var capture = Capture{ .allocator = std.testing.allocator };
    defer capture.deinit();

    var sink = ConsoleSink.initWithColorMode(.trace, .pretty, .never);
    sink.stream_routing = .stderr;
    sink.setEmitter(&capture, Capture.emit);

    const record = LogRecord{
        .ts_unix_ms = 13,
        .level = .info,
        .subsystem = "runtime/dispatch",
        .message = "stderr only",
    };
    sink.write(&record);

    try std.testing.expectEqual(@as(usize, 0), capture.stdout.items.len);
    try std.testing.expect(std.mem.indexOf(u8, capture.stderr.items, "INFO runtime/dispatch: stderr only") != null);
}

test "console sink pretty and compact output differ" {
    const Capture = struct {
        allocator: std.mem.Allocator,
        stdout: std.ArrayListUnmanaged(u8) = .empty,

        fn deinit(self: *@This()) void {
            self.stdout.deinit(self.allocator);
        }

        fn emit(ptr: *anyopaque, _: bool, bytes: []const u8) !void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            try self.stdout.appendSlice(self.allocator, bytes);
        }
    };

    const record = LogRecord{
        .ts_unix_ms = 22,
        .level = .info,
        .subsystem = "config",
        .message = "field updated",
        .fields = &.{LogField.string("path", "gateway.port")},
    };

    var pretty_capture = Capture{ .allocator = std.testing.allocator };
    defer pretty_capture.deinit();
    var pretty_sink = ConsoleSink.initWithColorMode(.trace, .pretty, .never);
    pretty_sink.setEmitter(&pretty_capture, Capture.emit);
    pretty_sink.write(&record);

    var compact_capture = Capture{ .allocator = std.testing.allocator };
    defer compact_capture.deinit();
    var compact_sink = ConsoleSink.initWithColorMode(.trace, .compact, .never);
    compact_sink.setEmitter(&compact_capture, Capture.emit);
    compact_sink.write(&record);

    try std.testing.expect(std.mem.indexOf(u8, pretty_capture.stdout.items, "INFO config: field updated") != null);
    try std.testing.expect(std.mem.indexOf(u8, pretty_capture.stdout.items, "1970-01-01T00:00:00.022Z") != null);
    try std.testing.expect(std.mem.indexOf(u8, compact_capture.stdout.items, "[info] config: field updated") != null);
    try std.testing.expect(std.mem.indexOf(u8, pretty_capture.stdout.items, "\x1b[") == null);
    try std.testing.expect(std.mem.indexOf(u8, compact_capture.stdout.items, "\x1b[") == null);
}

test "console sink colors level tokens in always mode" {
    const Capture = struct {
        allocator: std.mem.Allocator,
        stdout: std.ArrayListUnmanaged(u8) = .empty,

        fn deinit(self: *@This()) void {
            self.stdout.deinit(self.allocator);
        }

        fn emit(ptr: *anyopaque, _: bool, bytes: []const u8) !void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            try self.stdout.appendSlice(self.allocator, bytes);
        }
    };

    const pretty_record = LogRecord{
        .ts_unix_ms = 22,
        .level = .warn,
        .subsystem = "config",
        .message = "field updated",
    };

    var pretty_capture = Capture{ .allocator = std.testing.allocator };
    defer pretty_capture.deinit();
    var pretty_sink = ConsoleSink.initWithColorMode(.trace, .pretty, .always);
    pretty_sink.setEmitter(&pretty_capture, Capture.emit);
    pretty_sink.write(&pretty_record);

    try std.testing.expect(std.mem.indexOf(u8, pretty_capture.stdout.items, "\x1b[33m WARN\x1b[0m") != null);

    const compact_record = LogRecord{
        .ts_unix_ms = 22,
        .level = .info,
        .subsystem = "config",
        .message = "field updated",
    };

    var compact_capture = Capture{ .allocator = std.testing.allocator };
    defer compact_capture.deinit();
    var compact_sink = ConsoleSink.initWithColorMode(.trace, .compact, .always);
    compact_sink.setEmitter(&compact_capture, Capture.emit);
    compact_sink.write(&compact_record);

    try std.testing.expect(std.mem.indexOf(u8, compact_capture.stdout.items, "[\x1b[32minfo\x1b[0m] config: field updated") != null);
}

test "console color mode auto follows terminal state" {
    try std.testing.expect(console_render.ansiEnabledForMode(.always, false));
    try std.testing.expect(!console_render.ansiEnabledForMode(.never, true));
    try std.testing.expect(console_render.ansiEnabledForMode(.auto, true));
    try std.testing.expect(!console_render.ansiEnabledForMode(.auto, false));
}

test "console sink pretty renders request span style" {
    const Capture = struct {
        allocator: std.mem.Allocator,
        stdout: std.ArrayListUnmanaged(u8) = .empty,

        fn deinit(self: *@This()) void {
            self.stdout.deinit(self.allocator);
        }

        fn emit(ptr: *anyopaque, _: bool, bytes: []const u8) !void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            try self.stdout.appendSlice(self.allocator, bytes);
        }
    };

    const record = LogRecord{
        .ts_unix_ms = 22,
        .level = .info,
        .kind = .request,
        .subsystem = "request",
        .message = "Request completed",
        .trace_id = "trc_01",
        .request_id = "req_01",
        .fields = &.{
            LogField.string("method", "GET"),
            LogField.string("path", "/health"),
            LogField.string("query", "None"),
            LogField.uint("status", 200),
            LogField.uint("duration_ms", 4),
        },
    };

    var capture = Capture{ .allocator = std.testing.allocator };
    defer capture.deinit();
    var sink = ConsoleSink.initWithColorMode(.trace, .pretty, .never);
    sink.setEmitter(&capture, Capture.emit);
    sink.write(&record);

    try std.testing.expect(std.mem.indexOf(u8, capture.stdout.items, "request{trace_id=trc_01 request_id=req_01 method=GET path=/health query=None}: Request completed") != null);
    try std.testing.expect(std.mem.indexOf(u8, capture.stdout.items, "status=200") != null);
    try std.testing.expect(std.mem.indexOf(u8, capture.stdout.items, "duration_ms=4") != null);
}

test "console sink pretty renders step trace style" {
    const Capture = struct {
        allocator: std.mem.Allocator,
        stdout: std.ArrayListUnmanaged(u8) = .empty,

        fn deinit(self: *@This()) void {
            self.stdout.deinit(self.allocator);
        }

        fn emit(ptr: *anyopaque, _: bool, bytes: []const u8) !void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            try self.stdout.appendSlice(self.allocator, bytes);
        }
    };

    const record = LogRecord{
        .ts_unix_ms = 22,
        .level = .warn,
        .kind = .step,
        .subsystem = "runtime/provider",
        .message = "Step completed",
        .fields = &.{
            LogField.string("step", "request"),
            LogField.uint("duration_ms", 31),
            LogField.boolean("beyond_threshold", true),
            LogField.uint("threshold_ms", 10),
            LogField.string("error_code", "PROVIDER_TIMEOUT"),
        },
    };

    var capture = Capture{ .allocator = std.testing.allocator };
    defer capture.deinit();
    var sink = ConsoleSink.initWithColorMode(.trace, .pretty, .never);
    sink.setEmitter(&capture, Capture.emit);
    sink.write(&record);

    try std.testing.expect(std.mem.indexOf(u8, capture.stdout.items, "runtime/provider{step=request}: Step completed") != null);
    try std.testing.expect(std.mem.indexOf(u8, capture.stdout.items, "duration_ms=31") != null);
    try std.testing.expect(std.mem.indexOf(u8, capture.stdout.items, "beyond_threshold=true") != null);
    try std.testing.expect(std.mem.indexOf(u8, capture.stdout.items, "error_code=\"PROVIDER_TIMEOUT\"") != null);
}

test "console sink pretty renders method trace style" {
    const Capture = struct {
        allocator: std.mem.Allocator,
        stdout: std.ArrayListUnmanaged(u8) = .empty,

        fn deinit(self: *@This()) void {
            self.stdout.deinit(self.allocator);
        }

        fn emit(ptr: *anyopaque, _: bool, bytes: []const u8) !void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            try self.stdout.appendSlice(self.allocator, bytes);
        }
    };

    const record = LogRecord{
        .ts_unix_ms = 22,
        .level = .info,
        .kind = .method,
        .subsystem = "method",
        .message = "EXIT",
        .trace_id = "trc_01",
        .fields = &.{
            LogField.string("method", "Controller.Auth.Login"),
            LogField.string("result", "Ok(200)"),
            LogField.string("status", "SUCCESS"),
            LogField.uint("duration_ms", 542),
            LogField.string("type", "SYNC"),
        },
    };

    var capture = Capture{ .allocator = std.testing.allocator };
    defer capture.deinit();
    var sink = ConsoleSink.initWithColorMode(.trace, .pretty, .never);
    sink.setEmitter(&capture, Capture.emit);
    sink.write(&record);

    try std.testing.expect(std.mem.indexOf(u8, capture.stdout.items, "TraceId:trc_01|EXIT|Controller.Auth.Login") != null);
    try std.testing.expect(std.mem.indexOf(u8, capture.stdout.items, "result=\"Ok(200)\"") != null);
}

test "console sink supports concurrent writes without degrading" {
    const Capture = struct {
        allocator: std.mem.Allocator,
        mutex: std.atomic.Mutex = .unlocked,
        stdout: std.ArrayListUnmanaged(u8) = .empty,

        fn deinit(self: *@This()) void {
            self.stdout.deinit(self.allocator);
        }

        fn emit(ptr: *anyopaque, _: bool, bytes: []const u8) !void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            while (!self.mutex.tryLock()) {}
            defer self.mutex.unlock();
            try self.stdout.appendSlice(self.allocator, bytes);
        }
    };

    const Writer = struct {
        fn run(sink: *ConsoleSink, index: usize) void {
            const record = LogRecord{
                .ts_unix_ms = @intCast(index),
                .level = .info,
                .subsystem = "console-concurrency",
                .message = "write",
            };
            var i: usize = 0;
            while (i < 50) : (i += 1) sink.write(&record);
        }
    };

    var capture = Capture{ .allocator = std.testing.allocator };
    defer capture.deinit();
    var sink = ConsoleSink.initWithColorMode(.trace, .compact, .never);
    sink.setEmitter(&capture, Capture.emit);

    const threads = [_]std.Thread{
        try std.Thread.spawn(.{}, Writer.run, .{ &sink, 0 }),
        try std.Thread.spawn(.{}, Writer.run, .{ &sink, 1 }),
        try std.Thread.spawn(.{}, Writer.run, .{ &sink, 2 }),
    };
    for (threads) |thread| thread.join();

    try std.testing.expect(!sink.degraded);
    try std.testing.expect(std.mem.count(u8, capture.stdout.items, "\n") == 150);
}
