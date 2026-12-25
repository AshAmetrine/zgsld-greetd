const std = @import("std");
const build_zon = @import("build.zig.zon");

pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const zgsld = b.dependency("zgsld", .{
        .target = target,
        .optimize = optimize,
        .x11 = false,
    });
    const module = b.addModule("zgsld_greetd", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "ipc", .module = zgsld.module("ipc") },
            .{ .name = "daemon", .module = zgsld.module("daemon") },
            .{ .name = "greeter", .module = zgsld.module("greeter") },
        },
    });
    const fmt_step = b.step("fmt", "Format source files");
    const fmt_cmd = b.addFmt(.{ .paths = b.pathList(&.{ "build.zig", "build.zig.zon", "src" }) });
    fmt_step.dependOn(&fmt_cmd.step);

    if (!b.isRoot()) return;

    const docs = b.addObject(.{
        .name = "zgsld_greetd",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "ipc", .module = zgsld.module("ipc") },
                .{ .name = "greeter", .module = zgsld.module("greeter") },
            },
        }),
    });
    const docs_install = b.addInstallDirectory(.{
        .source_dir = docs.getEmittedDocs(),
        .install_dir = .prefix,
        .install_subdir = "docs",
    });
    b.step("docs", "Generate Zig API documentation").dependOn(&docs_install.step);

    const test_step = b.step("test", "Run unit tests");
    const tests = b.addTest(.{ .root_module = module });
    test_step.dependOn(&b.addRunArtifact(tests).step);

    const clap = try b.dependencyLazy("clap", .{ .target = target, .optimize = optimize });
    const toml = try b.dependencyLazy("toml", .{
        .target = target,
        .optimize = optimize,
    });
    const exe = b.addExecutable(.{ .name = "zgsld-greetd", .root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "daemon", .module = zgsld.module("daemon") },
            .{ .name = "zgsld_greetd", .module = module },
            .{ .name = "clap", .module = clap.module("clap") },
            .{ .name = "toml", .module = toml.module("toml") },
        },
    }) });
    const sem_ver = try std.SemanticVersion.parse(build_zon.version);
    const version_str = try getVersionStr(b, "zgsld-greetd", sem_ver);
    const build_options = b.addOptions();
    build_options.addOption([]const u8, "version", version_str);
    exe.root_module.addOptions("build_options", build_options);

    const man_pages = b.option(
        enum { auto, enabled, disabled },
        "man-pages",
        "Generate and install the man page (default: auto)",
    ) orelse .auto;
    if (man_pages != .disabled) {
        if (b.findProgram(.{ .names = &.{"scdoc"} })) |program| {
            const scdoc = b.addSystemCommand(&.{program});
            scdoc.setStdIn(.{ .lazy_path = b.path("man/zgsld-greetd.8.scd") });
            const man = b.addInstallFile(
                scdoc.captureStdOut(.{ .basename = "zgsld-greetd.8" }),
                "share/man/man8/zgsld-greetd.8",
            );
            b.getInstallStep().dependOn(&man.step);
        } else if (man_pages == .enabled) {
            const fail = b.addFail("scdoc is required when -Dman-pages=enabled");
            b.getInstallStep().dependOn(&fail.step);
        }
    }

    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run the daemon").dependOn(&run.step);
}

fn getVersionStr(b: *std.Build, name: []const u8, version: std.SemanticVersion) ![]const u8 {
    const version_str = b.fmt("{d}.{d}.{d}", .{ version.major, version.minor, version.patch });
    const git_describe_raw = switch (b.runFallible(&[_][]const u8{
        "git",
        "-C",
        b.root.root_dir.path orelse ".",
        "describe",
        "--match",
        "*.*.*",
        "--tags",
    }, .{ .stderr_behavior = .ignore })) {
        .success => |stdout| stdout,
        else => return version_str,
    };
    var git_describe = std.mem.trim(u8, git_describe_raw, " \n\r");
    git_describe = std.mem.trimStart(u8, git_describe, "v");

    switch (std.mem.count(u8, git_describe, "-")) {
        0 => {
            if (!std.mem.eql(u8, version_str, git_describe)) {
                std.debug.print("{s} version '{s}' does not match git tag: '{s}'\n", .{ name, version_str, git_describe });
                std.process.exit(1);
            }
            return version_str;
        },
        2 => {
            // Untagged development build (e.g. 0.10.0-dev.2025+ecf0050a9).
            var it = std.mem.splitScalar(u8, git_describe, '-');
            const tagged_ancestor = it.first();
            const commit_height = it.next().?;
            const commit_id = it.next().?;

            const ancestor_ver = try std.SemanticVersion.parse(tagged_ancestor);
            if (version.order(ancestor_ver) != .gt) {
                std.debug.print("{s} version '{f}' must be greater than tagged ancestor '{f}'\n", .{ name, version, ancestor_ver });
                std.process.exit(1);
            }

            // Check that the commit hash is prefixed with a 'g' (a Git convention).
            const commit_hash = std.mem.cutPrefix(u8, commit_id, "g") orelse {
                std.debug.print("Unexpected `git describe` output: {s}\n", .{git_describe});
                return version_str;
            };

            // The version is reformatted in accordance with the https://semver.org specification.
            return b.fmt("{s}-dev.{s}+{s}", .{ version_str, commit_height, commit_hash });
        },
        else => {
            std.debug.print("Unexpected `git describe` output: {s}\n", .{git_describe});
            return version_str;
        },
    }
}
