//! Greetd JSON frames start with a native-endian u32 payload length.
const std = @import("std");
const native_endian = @import("builtin").cpu.arch.endian();

pub const max_frame_size = 4096;
pub const frame_buffer_size = @sizeOf(u32) + max_frame_size;

/// Returns a slice of `buffer` containing the payload.
pub fn readFrame(reader: *std.Io.Reader, buffer: []u8) ![]const u8 {
    const len = try reader.takeInt(u32, native_endian);
    if (len == 0) return error.InvalidPayload;
    if (len > max_frame_size or len > buffer.len) return error.FrameTooLarge;
    try reader.readSliceAll(buffer[0..len]);
    return buffer[0..len];
}

pub fn writeJson(writer: *std.Io.Writer, value: anytype) !void {
    var buffer: [max_frame_size]u8 = undefined;
    defer std.crypto.secureZero(u8, &buffer);
    var json_writer: std.Io.Writer = .fixed(&buffer);
    std.json.Stringify.value(value, .{}, &json_writer) catch return error.EventTooLarge;
    const payload = json_writer.buffered();
    if (payload.len == 0) return error.InvalidPayload;
    try writer.writeInt(u32, @intCast(payload.len), native_endian);
    try writer.writeAll(payload);
    try writer.flush();
}
