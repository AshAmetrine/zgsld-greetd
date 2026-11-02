const std = @import("std");
const greeter = @import("greeter");
const ipc = greeter.ipc;
const ClientCodec = @import("ClientCodec.zig");
const protocol = @import("protocol.zig");
const Connector = @This();

interface: greeter.Connector = .{ .connectFn = connectInterface },
process: greeter.ProcessContext,
initialized: bool = false,
client: ipc.StreamConnection = undefined,
codec: ClientCodec = undefined,
read_buf: [protocol.frame_buffer_size]u8 = undefined,
write_buf: [protocol.frame_buffer_size]u8 = undefined,

pub fn init(process: greeter.ProcessContext) Connector {
    return .{ .process = process };
}

pub fn deinit(self: *Connector) void {
    if (!self.initialized) return;
    self.client.interface.close(self.process.io);
    self.codec.deinit();
    self.initialized = false;
}

pub fn connect(self: *Connector) !*ipc.Connection {
    if (!self.initialized) {
        const path = self.process.environ_map.get("GREETD_SOCK") orelse
            return error.MissingGreetdSock;
        if (path.len == 0) return error.MissingGreetdSock;
        const address = try std.Io.net.UnixAddress.init(path);
        const stream = try address.connect(self.process.io);

        self.codec = .init(self.process.gpa);
        self.client.initSocket(self.process.io, .{
            .handle = stream.socket.handle,
            .flags = .{ .nonblocking = false },
        }, &self.read_buf, &self.write_buf, .{
            .capabilities = .{ .custom_commands = true },
            .codec = &self.codec.interface,
        });
        self.initialized = true;
    }

    return &self.client.interface;
}

fn connectInterface(interface: *greeter.Connector, _: std.Io) !*ipc.Connection {
    const self: *Connector = @fieldParentPtr("interface", interface);
    return self.connect();
}
