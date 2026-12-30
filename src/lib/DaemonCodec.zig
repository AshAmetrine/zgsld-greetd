//! Daemon-side greetd codec. Use one instance per connection; one reader and
//! one writer may operate concurrently. Streams are borrowed per operation.
const std = @import("std");
const ipc = @import("daemon").ipc;
const protocol = @import("protocol.zig");
const Request = @import("request.zig").Request;
const Response = @import("response.zig").Response;
const Self = @This();
const Frame = struct { bytes: []u8, needs_ack: bool };

interface: ipc.Codec = .{ .vtable = &.{
    .readEvent = readEvent,
    .writeEvent = writeEvent,
} },
allocator: std.mem.Allocator,
io: std.Io,
pending_arena: std.heap.ArenaAllocator,
pending_session: ?struct {
    env: []const []const u8,
    script: []const u8,
} = null,
mutex: std.Io.Mutex = .init,
phase: enum { ready, waiting, draining } = .ready,
queued: std.Deque(Frame) = .empty,
cancelling: bool = false,
closed: bool = false,

pub fn init(allocator: std.mem.Allocator, io: std.Io) Self {
    return .{
        .allocator = allocator,
        .io = io,
        .pending_arena = .init(allocator),
    };
}

pub fn deinit(self: *Self) void {
    self.clearQueue();
    self.queued.deinit(self.allocator);
    self.pending_arena.deinit();
}

/// Discards connection state after all operations on it have stopped.
pub fn reset(self: *Self) void {
    const allocator = self.allocator;
    const io = self.io;
    self.deinit();
    self.* = .init(allocator, io);
}

fn clearQueue(self: *Self) void {
    while (self.queued.popFront()) |frame| self.allocator.free(frame.bytes);
}

fn readEvent(
    interface: *ipc.Codec,
    reader: *std.Io.Reader,
    writer: *std.Io.Writer,
    allocator: std.mem.Allocator,
) !ipc.Event {
    const self: *Self = @fieldParentPtr("interface", interface);
    defer if (self.pending_session == null) {
        _ = self.pending_arena.reset(.free_all);
    };
    errdefer {
        self.pending_session = null;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.closed = true;
        self.clearQueue();
    }
    {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.closed) return error.EndOfStream;
    }
    var frame: [protocol.max_frame_size]u8 = undefined;
    defer std.crypto.secureZero(u8, &frame);
    while (self.pending_session == null) {
        const payload = try protocol.readFrame(reader, &frame);
        const req = try Request.parse(allocator, payload);
        const acknowledged = ack: {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            if (req == .cancel_session) {
                self.clearQueue();
                self.phase = .ready;
                self.cancelling = true;
            } else if (self.phase == .waiting) {
                if (req != .post_auth_message_response) return error.UnexpectedEvent;
                self.phase = .draining;
                break :ack true;
            }
            break :ack false;
        };
        if (acknowledged) {
            try self.drain(writer);
            continue;
        }
        switch (req) {
            .create_session => |r| {
                if (std.mem.findScalar(u8, r.username, 0) != null) return error.InvalidPayload;
                return .{ .start_auth = .{ .user = .{
                    .user = try allocator.dupeSentinel(u8, r.username, 0),
                } } };
            },
            .post_auth_message_response => |r| return .{
                .auth_response = r.response orelse return error.InvalidPayload,
            },
            .cancel_session => return .login_cancel,
            .start_session => |r| {
                for (r.cmd) |arg| {
                    if (std.mem.findScalar(u8, arg, 0) != null) return error.InvalidPayload;
                }
                const command = try std.mem.join(allocator, " ", r.cmd);
                defer allocator.free(command);
                // A start_session request can produce events across several reads.
                const pending_allocator = self.pending_arena.allocator();
                self.pending_session = .{
                    .env = try dupeStrings(pending_allocator, r.env),
                    .script = try pending_allocator.print("exec {s}", .{command}),
                };
            },
        }
    }
    const pending = &self.pending_session.?;
    while (pending.env.len != 0) {
        const kv = pending.env[0];
        pending.env = pending.env[1..];
        const key, const value = std.mem.cutScalar(u8, kv, '=') orelse continue;
        if (key.len == 0) continue;
        return .{ .set_session_env = .{
            .key = try allocator.dupe(u8, key),
            .value = try allocator.dupe(u8, value),
        } };
    }
    const argv = try allocator.alloc([]const u8, 3);
    argv[0..3].* = .{ "/bin/sh", "-c", try allocator.dupe(u8, pending.script) };
    self.pending_session = null;
    return .{ .start_session = .{ .custom = .{
        .session_type = .command,
        .argv = argv,
    } } };
}

fn dupeStrings(arena: std.mem.Allocator, strings: []const []const u8) ![]const []const u8 {
    const copies = try arena.alloc([]const u8, strings.len);
    for (strings, copies) |string, *copy| copy.* = try arena.dupe(u8, string);
    return copies;
}

// Keep the draining state while output is in flight, so concurrent writes queue
// behind it. Never hold our state lock while acquiring ZGSLD's reply-writer lock.
fn drain(self: *Self, writer: *std.Io.Writer) !void {
    while (true) {
        const frame = dequeue: {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            break :dequeue self.queued.popFront() orelse {
                self.phase = .ready;
                return;
            };
        };
        defer self.allocator.free(frame.bytes);
        try writer.writeAll(frame.bytes);
        try writer.flush();
        if (frame.needs_ack) {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            self.phase = .waiting;
            return;
        }
    }
}

fn writeEvent(interface: *ipc.Codec, writer: *std.Io.Writer, event: *const ipc.Event) !void {
    const self: *Self = @fieldParentPtr("interface", interface);
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    if (self.closed) return error.EndOfStream;
    const response = try responseForEvent(event.*);
    if (self.cancelling and event.* != .login_cancelled) return;
    const needs_ack = event.* == .auth_message;
    if (self.phase != .ready) {
        var output: std.Io.Writer.Allocating = .init(self.allocator);
        defer output.deinit();
        try response.write(&output.writer);
        errdefer self.closed = true;
        try self.queued.ensureUnusedCapacity(self.allocator, 1);
        const bytes = try output.toOwnedSlice();
        self.queued.pushBackAssumeCapacity(.{ .bytes = bytes, .needs_ack = needs_ack });
        return;
    }
    response.write(writer) catch |err| {
        if (err != error.EventTooLarge) self.closed = true;
        return err;
    };
    if (event.* == .login_cancelled) self.cancelling = false;
    if (needs_ack) self.phase = .waiting;
}

fn responseForEvent(event: ipc.Event) !Response {
    return switch (event) {
        .auth_prompt => |prompt| .{ .auth_message = .{
            .auth_message = prompt.message,
            .auth_message_type = if (prompt.echo) .visible else .secret,
        } },
        .auth_message => |message| .{ .auth_message = .{
            .auth_message = message.message,
            .auth_message_type = if (message.is_error) .@"error" else .info,
        } },
        .auth_result => |result| switch (result) {
            .success => .success,
            .rejected => .{ .@"error" = .{
                .error_type = .auth_error,
                .description = "authentication failed",
            } },
        },
        .login_cancelled, .session_accepted => .success,
        .err => |err| .{ .@"error" = .{
            .error_type = .@"error",
            .description = err.message,
        } },
        else => error.UnexpectedEvent,
    };
}
