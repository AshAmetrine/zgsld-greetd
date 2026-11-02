const std = @import("std");
const protocol = @import("protocol.zig");

pub const Request = union(enum) {
    create_session: struct { username: []const u8 },
    post_auth_message_response: struct { response: ?[]const u8 },
    start_session: struct { cmd: []const []const u8, env: []const []const u8 },
    cancel_session: void,

    pub const Type = std.meta.Tag(Request);

    /// Parses into the supplied arena, which must outlive the result.
    /// Failed parses may leave allocations in the arena.
    pub fn parse(arena: std.mem.Allocator, payload: []const u8) !Request {
        const req = std.json.parseFromSliceLeaky(Json, arena, payload, .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        }) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return error.InvalidPayload,
        };

        switch (req.type) {
            .create_session => {
                const username = req.username orelse return error.InvalidPayload;
                return .{ .create_session = .{ .username = username } };
            },
            .post_auth_message_response => {
                return .{ .post_auth_message_response = .{ .response = req.response } };
            },
            .start_session => {
                const cmd_items = req.cmd orelse return error.InvalidPayload;
                if (cmd_items.len == 0 or cmd_items[0].len == 0) return error.InvalidPayload;
                const env_items = req.env orelse &[_][]const u8{};
                return .{ .start_session = .{ .cmd = cmd_items, .env = env_items } };
            },
            .cancel_session => return .{ .cancel_session = {} },
        }
    }

    pub fn write(self: Request, writer: *std.Io.Writer) !void {
        const kind = std.meta.activeTag(self);
        switch (self) {
            .create_session => |r| try protocol.writeJson(writer, .{
                .type = kind,
                .username = r.username,
            }),
            .post_auth_message_response => |r| try protocol.writeJson(writer, .{
                .type = kind,
                .response = r.response,
            }),
            .cancel_session => try protocol.writeJson(writer, .{ .type = kind }),
            .start_session => |r| try protocol.writeJson(writer, .{
                .type = kind,
                .cmd = r.cmd,
                .env = r.env,
            }),
        }
    }

    const Json = struct {
        type: Type,
        username: ?[]const u8 = null,
        response: ?[]const u8 = null,
        cmd: ?[]const []const u8 = null,
        env: ?[]const []const u8 = null,
    };
};
