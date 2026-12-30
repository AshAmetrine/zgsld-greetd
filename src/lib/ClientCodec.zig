//! Greeter-side greetd codec. Use one instance per connection and call its
//! operations sequentially. Streams are borrowed only for each operation.
const std = @import("std");
const ipc = @import("greeter").ipc;
const protocol = @import("protocol.zig");
const Request = @import("request.zig").Request;
const Response = @import("response.zig").Response;
const Self = @This();

interface: ipc.Codec = .{ .vtable = &.{
    .readEvent = readEvent,
    .writeEvent = writeEvent,
} },
env_arena: std.heap.ArenaAllocator,
env: std.ArrayList([]const u8) = .empty,
state: State = .idle,
closed: bool = false,

const State = enum {
    idle,
    authenticating,
    awaiting_response,
    cancelling,
    starting,
};

pub fn init(allocator: std.mem.Allocator) Self {
    return .{
        .env_arena = .init(allocator),
    };
}

pub fn deinit(self: *Self) void {
    self.env_arena.deinit();
}

fn readEvent(
    interface: *ipc.Codec,
    reader: *std.Io.Reader,
    writer: *std.Io.Writer,
    allocator: std.mem.Allocator,
) !ipc.Event {
    const self: *Self = @fieldParentPtr("interface", interface);
    if (self.closed) return error.EndOfStream;
    errdefer self.closed = true;
    var frame: [protocol.max_frame_size]u8 = undefined;
    defer std.crypto.secureZero(u8, &frame);
    const payload = try protocol.readFrame(reader, &frame);
    const response = try Response.parse(allocator, payload);
    return self.readResponse(reader, writer, &frame, response, allocator);
}

fn writeEvent(interface: *ipc.Codec, writer: *std.Io.Writer, event: *const ipc.Event) !void {
    const self: *Self = @fieldParentPtr("interface", interface);
    if (self.closed) return error.EndOfStream;
    const a = self.env_arena.allocator();
    switch (event.*) {
        .start_auth => |auth| {
            if (self.state != .idle) return error.UnexpectedEvent;
            const user = switch (auth) {
                .user => |request| request.user,
                .autologin => return error.UnexpectedEvent,
            };
            self.clearEnv();
            try self.writeRequest(.{ .create_session = .{ .username = user } }, writer);
            self.state = .authenticating;
        },
        .auth_response => |response| {
            if (self.state != .awaiting_response) return error.UnexpectedEvent;
            try self.writeRequest(.{ .post_auth_message_response = .{
                .response = response,
            } }, writer);
            self.state = .authenticating;
        },
        .login_cancel => {
            // greetd permits only one unanswered request at a time.
            if (self.state != .idle and
                self.state != .awaiting_response)
            {
                return error.UnexpectedEvent;
            }
            try self.writeRequest(.cancel_session, writer);
            self.state = .cancelling;
            self.clearEnv();
        },
        .set_session_env => |env| {
            if (self.state != .idle) return error.UnexpectedEvent;
            try self.env.ensureUnusedCapacity(a, 1);
            const entry = try a.print("{s}={s}", .{ env.key, env.value });
            self.env.appendAssumeCapacity(entry);
        },
        .start_session => |request| {
            if (self.state != .idle) return error.UnexpectedEvent;
            const session = switch (request orelse return error.UnsupportedSessionRequest) {
                .custom => |session| session,
                .desktop => return error.UnsupportedSessionRequest,
            };
            try session.validate(false);
            var arena: std.heap.ArenaAllocator = .init(self.env_arena.child_allocator);
            defer arena.deinit();
            const allocator = arena.allocator();
            const cmd = try allocator.alloc([]const u8, session.argv.len);
            // greetd joins cmd with spaces and evaluates the result as shell text.
            for (session.argv, cmd) |arg, *quoted| quoted.* = try quoteArg(allocator, arg);
            try self.writeRequest(.{ .start_session = .{
                .cmd = cmd,
                .env = self.env.items,
            } }, writer);
            self.state = .starting;
            self.clearEnv();
        },
        else => return error.UnexpectedEvent,
    }
}

fn quoteArg(arena: std.mem.Allocator, arg: []const u8) ![]const u8 {
    const escaped_quote = "'\\''";
    const escaped_len = std.mem.replacementSize(u8, arg, "'", escaped_quote);
    const quoted = try arena.alloc(u8, escaped_len + 2);
    quoted[0] = '\'';
    _ = std.mem.replace(u8, arg, "'", escaped_quote, quoted[1..][0..escaped_len]);
    quoted[quoted.len - 1] = '\'';
    return quoted;
}

fn writeRequest(self: *Self, request: Request, writer: *std.Io.Writer) !void {
    request.write(writer) catch |err| {
        // Frame-size errors occur before writing to the transport.
        if (err == error.WriteFailed) self.closed = true;
        return err;
    };
}

fn clearEnv(self: *Self) void {
    _ = self.env_arena.reset(.retain_capacity);
    self.env = .empty;
}

fn readResponse(
    self: *Self,
    reader: *std.Io.Reader,
    writer: *std.Io.Writer,
    event_buf: []u8,
    response: Response,
    allocator: std.mem.Allocator,
) !ipc.Event {
    if (self.state == .idle) return error.UnexpectedEvent;
    switch (response) {
        .auth_message => |msg| {
            if (self.state != .authenticating and
                self.state != .awaiting_response)
            {
                return error.UnexpectedEvent;
            }
            switch (msg.auth_message_type) {
                .visible, .secret => {
                    self.state = .awaiting_response;
                    return .{ .auth_prompt = .{
                        .message = msg.auth_message,
                        .echo = msg.auth_message_type == .visible,
                    } };
                },
                .info, .@"error" => {
                    try Request.write(.{
                        .post_auth_message_response = .{ .response = null },
                    }, writer);
                    return .{ .auth_message = .{
                        .message = msg.auth_message,
                        .is_error = msg.auth_message_type == .@"error",
                    } };
                },
            }
        },
        .success => {
            const pending = self.state;
            self.state = .idle;
            return switch (pending) {
                .authenticating, .awaiting_response => .{ .auth_result = .success },
                .cancelling => .login_cancelled,
                .starting => .session_accepted,
                .idle => unreachable,
            };
        },
        .@"error" => |err| {
            const authenticating = self.state == .authenticating or
                self.state == .awaiting_response;
            const auth_failure = authenticating and err.error_type == .auth_error;
            self.state = .idle;
            self.clearEnv();
            if (auth_failure) {
                try Request.write(.cancel_session, writer);
                const cancelled_payload = try protocol.readFrame(reader, event_buf);
                const cancelled = try Response.parse(allocator, cancelled_payload);
                switch (cancelled) {
                    // Finish cancellation before retrying.
                    // greetd can report an error notifying an already-exited worker.
                    .success, .@"error" => {},
                    .auth_message => return error.UnexpectedEvent,
                }
                return .{ .auth_result = .rejected };
            }
            return .{ .err = .{ .code = .internal_error, .message = err.description } };
        },
    }
}
