const std = @import("std");
const build_options = @import("build_options");
const clap = @import("clap");
const daemon = @import("daemon");
const greetd = @import("zgsld_greetd");
const Config = @import("daemon/Config.zig");

const params_text =
    \\-h, --help          Print usage information and exit.
    \\-v, --version       Print the version and exit.
    \\-c, --config <str>  Path to the TOML configuration (default: /etc/greetd/config.toml).
    \\--vt <str>          Override the VT with current, next, none, or a number.
;

pub fn main(init: std.process.Init) !void {
    try daemon.dispatch(init, .{ .daemon = daemonMain });
}

fn daemonMain(init: std.process.Init) !void {
    const allocator = init.gpa;
    const params = comptime clap.parseParamsComptime(params_text);
    var diag: clap.Diagnostic = .{};
    const res = clap.parse(clap.Help, &params, clap.parsers.default, init.minimal.args, .{
        .allocator = allocator,
        .diagnostic = &diag,
    }) catch |err| {
        diag.reportToFile(init.io, .stderr(), err) catch {};
        return err;
    };
    defer res.deinit();

    if (res.args.help != 0) {
        return clap.helpToFile(init.io, .stdout(), clap.Help, &params, .{});
    }
    if (res.args.version != 0) {
        return std.Io.File.stdout().writeStreamingAll(
            init.io,
            "zgsld-greetd " ++ build_options.version ++ "\n",
        );
    }

    const config_path = res.args.config orelse "/etc/greetd/config.toml";
    const vt_override: ?Config.Vt = if (res.args.vt) |vt| try Config.Vt.parse(vt) else null;
    var parsed_config = try Config.parseFromFile(allocator, init.io, config_path);
    defer parsed_config.deinit();
    const config_allocator = parsed_config.arena.allocator();
    const settings = parsed_config.value;

    const greetd_vt = vt_override orelse settings.terminal.vt;
    const vt = try greetd_vt.toZgsldVt(allocator, init.io);
    var config: daemon.Config = .{};
    config.vt = vt;
    config.switch_vt = settings.terminal.@"switch";

    config.greeter.user = settings.default_session.user;
    config.greeter.service_name = try settings.greeterPamService(allocator, init.io);
    const greeter_command = try config_allocator.print("exec {s}", .{
        settings.default_session.command,
    });
    config.greeter.command = &.{ "/bin/sh", "-c", greeter_command };

    config.session.service_name = settings.general.service;
    config.session.wrapper = if (settings.general.source_profile) .source_profile else .none;

    var autologin_argv: [3][]const u8 = undefined;
    if (settings.initial_session) |autologin| {
        config.autologin.user = autologin.user;
        config.autologin.service_name = autologin.service orelse settings.general.service;
        // An initial session starts without interactive authentication.
        config.autologin.authenticate = false;
        if (autologin.command.len != 0) {
            const command = try config_allocator.print("exec {s}", .{autologin.command});
            autologin_argv = .{ "/bin/sh", "-c", command };
            config.autologin.session = .{ .custom = .{
                .session_type = .command,
                .argv = &autologin_argv,
            } };
        }
    }

    var endpoint = try greetd.Endpoint.init(allocator, init.io, .{
        .user = config.greeter.user,
    });
    defer endpoint.deinit(init.io);

    try daemon.run(.fromInit(&init), .{
        .config = config,
        .endpoint = &endpoint.interface,
    });
}
