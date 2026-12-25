const std = @import("std");

pub const ipc = @import("ipc");
pub const greeter = @import("greeter");
pub const Connector = @import("lib/Connector.zig");
pub const Endpoint = @import("lib/Endpoint.zig");

test {
    std.testing.refAllDecls(Connector);
    std.testing.refAllDecls(Endpoint);
}
