const std = @import("std");

pub const EmitFn = *const fn (ctx: *anyopaque, to_stderr: bool, bytes: []const u8) anyerror!void;

/// Emit rendered bytes to the appropriate output.
///
/// If an emitter callback is set, delegates to it. Otherwise writes directly
/// to stdout or stderr via the provided IO instance and flushes.
pub fn emit(io: std.Io, emitter_ctx: ?*anyopaque, emitter_fn: ?EmitFn, to_stderr: bool, bytes: []const u8) !void {
    if (emitter_fn) |efn| {
        return efn(emitter_ctx.?, to_stderr, bytes);
    }

    var local_buffer: [4096]u8 = undefined;
    if (to_stderr) {
        var stderr_file = std.Io.File.stderr();
        var stderr_writer = stderr_file.writer(io, &local_buffer);
        try stderr_writer.interface.writeAll(bytes);
        try stderr_writer.interface.flush();
    } else {
        var stdout_file = std.Io.File.stdout();
        var stdout_writer = stdout_file.writer(io, &local_buffer);
        try stdout_writer.interface.writeAll(bytes);
        try stdout_writer.interface.flush();
    }
}
