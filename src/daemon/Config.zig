const std = @import("std");
const toml = @import("toml");
const daemon = @import("daemon");
const ZgsldVt = daemon.Config.Vt;

default_session: struct {
    command: []const u8,
    user: [:0]const u8 = "greeter",
    service: [:0]const u8 = "greetd-greeter",
},
initial_session: ?struct {
    command: []const u8,
    user: [:0]const u8,
    service: ?[:0]const u8 = null,
} = null,
terminal: Terminal,
general: struct {
    source_profile: bool = true,
    service: [:0]const u8 = "greetd",
} = .{},

pub fn greeterPamService(
    self: *const @This(),
    allocator: std.mem.Allocator,
    io: std.Io,
) ![:0]const u8 {
    const service = self.default_session.service;
    for ([_][]const u8{ "/etc/pam.d", "/usr/lib/pam.d" }) |dir| {
        const path = try allocator.print("{s}/{s}", .{ dir, service });
        defer allocator.free(path);
        std.Io.Dir.accessAbsolute(io, path, .{}) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        return service;
    }
    return self.general.service;
}

pub const Vt = union(enum) {
    num: u8,
    current: void,
    next: void,
    none: void,

    pub fn parse(raw: []const u8) !Vt {
        if (parseVtKeyword(raw)) |vt_value| return vt_value;

        const vt_num = try std.fmt.parseInt(u8, raw, 10);
        if (vt_num == 0) return error.InvalidValueType;
        return .{ .num = vt_num };
    }

    pub fn fromTomlValue(value: *const toml.Value) !Vt {
        switch (value.*) {
            .integer => |x| {
                if (x <= 0 or x > std.math.maxInt(u8)) return error.InvalidValueType;
                return .{ .num = @intCast(x) };
            },
            .string => |s| {
                return parseVtKeyword(s) orelse error.InvalidValueType;
            },
            else => return error.InvalidValueType,
        }
    }

    fn parseVtKeyword(value: []const u8) ?Vt {
        if (std.mem.eql(u8, value, "current")) return .current;
        if (std.mem.eql(u8, value, "next")) return .next;
        if (std.mem.eql(u8, value, "none")) return .none;
        return null;
    }

    pub fn toZgsldVt(self: Vt, allocator: std.mem.Allocator, io: std.Io) !ZgsldVt {
        return switch (self) {
            .num => |vt_num| .{ .number = vt_num },
            .current => .{
                .number = @as(ZgsldVt, .unmanaged).ttyNumber(io) orelse
                    return error.InvalidCurrentVt,
            },
            .next => .{ .number = try ZgsldVt.queryFreeTtyNumber(allocator, io, .{}) },
            .none => .unmanaged,
        };
    }
};

pub const Terminal = struct {
    vt: Vt,
    @"switch": bool = true,

    pub fn tomlIntoStruct(ctx: anytype, table: *toml.Table) !@This() {
        // Leave the failing field on the path for TOML diagnostics.
        try ctx.field_path.append(ctx.alloc, "vt");
        const vt_entry = table.fetchRemove("vt") orelse return error.MissingRequiredField;
        const terminal_vt = try Vt.fromTomlValue(&vt_entry.value);
        _ = ctx.field_path.pop();

        var should_switch = true;
        try ctx.field_path.append(ctx.alloc, "switch");
        if (table.fetchRemove("switch")) |entry| {
            should_switch = switch (entry.value) {
                .boolean => |value| value,
                else => return error.InvalidValueType,
            };
        }
        _ = ctx.field_path.pop();

        return .{ .vt = terminal_vt, .@"switch" = should_switch };
    }
};

pub fn parseFromFile(
    allocator: std.mem.Allocator,
    io: std.Io,
    config_path: []const u8,
) !toml.Parsed(@This()) {
    var parser = toml.Parser(@This()).init(allocator);
    defer parser.deinit();

    const parsed = try parser.parseFile(io, config_path);
    errdefer parsed.deinit();
    const command = parsed.value.default_session.command;
    try validateConfigString(command);
    if (std.mem.trim(u8, command, &std.ascii.whitespace).len == 0) {
        return error.MissingGreeterCommand;
    }
    try validateConfigString(parsed.value.default_session.user);
    try validateConfigString(parsed.value.default_session.service);
    try validateConfigString(parsed.value.general.service);
    if (parsed.value.initial_session) |session| {
        try validateConfigString(session.user);
        if (session.service) |service| try validateConfigString(service);
    }
    return parsed;
}

fn validateConfigString(value: []const u8) !void {
    if (std.mem.findScalar(u8, value, 0) != null) return error.InvalidConfigString;
}
