const std = @import("std");
const protocol = @import("protocol.zig");

pub const Response = union(enum) {
    success: void,
    @"error": struct { error_type: ErrorType, description: []const u8 },
    auth_message: struct { auth_message_type: AuthMessageType, auth_message: []const u8 },

    pub const Type = std.meta.Tag(Response);
    pub const ErrorType = enum { auth_error, @"error" };
    pub const AuthMessageType = enum { visible, secret, info, @"error" };

    const Json = struct {
        type: Type,
        error_type: ?ErrorType = null,
        description: ?[]const u8 = null,
        auth_message_type: ?AuthMessageType = null,
        auth_message: ?[]const u8 = null,
    };

    /// Parses into the supplied arena, which must outlive the result.
    /// Failed parses may leave allocations in the arena.
    pub fn parse(allocator: std.mem.Allocator, payload: []const u8) !Response {
        const r = std.json.parseFromSliceLeaky(Json, allocator, payload, .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        }) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return error.InvalidPayload,
        };
        return switch (r.type) {
            .success => .success,
            .@"error" => .{ .@"error" = .{
                .description = r.description orelse return error.InvalidPayload,
                .error_type = r.error_type orelse return error.InvalidPayload,
            } },
            .auth_message => .{ .auth_message = .{
                .auth_message = r.auth_message orelse return error.InvalidPayload,
                .auth_message_type = r.auth_message_type orelse return error.InvalidPayload,
            } },
        };
    }

    pub fn write(self: Response, writer: *std.Io.Writer) !void {
        const kind = std.meta.activeTag(self);
        switch (self) {
            .success => try protocol.writeJson(writer, .{ .type = kind }),
            .@"error" => |e| try protocol.writeJson(writer, .{
                .type = kind,
                .error_type = e.error_type,
                .description = e.description,
            }),
            .auth_message => |m| try protocol.writeJson(writer, .{
                .type = kind,
                .auth_message_type = m.auth_message_type,
                .auth_message = m.auth_message,
            }),
        }
    }
};
