const std = @import("std");
const daemon = @import("daemon");
const DaemonCodec = @import("DaemonCodec.zig");
const protocol = @import("protocol.zig");
const ipc = daemon.ipc;
const Endpoint = @This();

interface: daemon.Endpoint = .{ .vtable = &.{
    .prepare = prepare,
    .connect = connect,
    .interruptConnect = interruptConnect,
    .close = close,
} },
connection: ipc.StreamConnection = undefined,
codec: DaemonCodec,
uid: std.posix.uid_t,
gid: std.posix.gid_t,
listener: daemon.UnixListener = .{},
environment: [1]daemon.Endpoint.EnvironmentVariable = undefined,
read_buf: [protocol.frame_buffer_size]u8 = undefined,
write_buf: [protocol.frame_buffer_size]u8 = undefined,

pub const Options = struct {
    user: [:0]const u8,
};

pub fn init(allocator: std.mem.Allocator, io: std.Io, options: Options) !Endpoint {
    const account = std.c.getpwnam(options.user) orelse return error.GreeterUserNotFound;
    return .{
        .codec = .init(allocator, io),
        .uid = account.uid,
        .gid = account.gid,
    };
}

pub fn deinit(self: *Endpoint, io: std.Io) void {
    self.interface.close(io);
    self.codec.deinit();
}

fn prepare(interface: *daemon.Endpoint, io: std.Io) !daemon.Endpoint.Launch {
    const self: *Endpoint = @fieldParentPtr("interface", interface);
    const sock_path = try self.listener.listen(io, .{
        .path_prefix = "/tmp/zgsld-greetd",
        .uid = self.uid,
        .gid = self.gid,
    });
    self.environment[0] = .{ .name = "GREETD_SOCK", .value = sock_path };
    return .{ .environment = &self.environment };
}

fn connect(interface: *daemon.Endpoint, io: std.Io) !?*ipc.Connection {
    const self: *Endpoint = @fieldParentPtr("interface", interface);
    // The previous client is closed before this callback.
    self.codec.reset();
    const stream = try self.listener.accept(io);
    self.connection.initSocket(io, .{
        .handle = stream.socket.handle,
        .flags = .{ .nonblocking = false },
    }, &self.read_buf, &self.write_buf, .{
        .capabilities = .{},
        .codec = &self.codec.interface,
    });
    return &self.connection.interface;
}

fn interruptConnect(interface: *daemon.Endpoint, _: std.Io) void {
    const self: *Endpoint = @fieldParentPtr("interface", interface);
    self.listener.interrupt();
}

fn close(interface: *daemon.Endpoint, io: std.Io) void {
    const self: *Endpoint = @fieldParentPtr("interface", interface);
    // The caller joins forwarding before the endpoint closes the client.
    self.codec.reset();
    self.listener.close(io);
}
