# zgsld-greetd

A Zig library for building greetd-compatible greeters and daemons, with a ZGSLD-based daemon designed as a drop-in replacement for greetd.

## Running the daemon

`zgsld-greetd` reads `/etc/greetd/config.toml` by default.
Pass `--config PATH` to use a different path.

See [the example configuration](examples/config.toml) for a starting point.

### Installation

#### Nix Flake

Add `zgsld-greetd` to your flake inputs.

```nix
inputs.zgsld-greetd.url = "github:ashametrine/zgsld-greetd";
```

With `zgsld-greetd` in scope in your NixOS configuration, add the overlay and set the greetd package.

```nix
nixpkgs.overlays = [ zgsld-greetd.overlays.default ];
services.greetd.package = pkgs.zgsld-greetd;
```

#### From Source

##### Dependencies

- Zig 0.17.1
- libc
- PAM

From the repository root, build and install the daemon.

```sh
zig build --release=safe
sudo install -m 755 zig-out/bin/zgsld-greetd /usr/local/bin/zgsld-greetd
```

## Using the library

Add `zgsld-greetd` to your Zig project.

```sh
zig fetch --save git+https://github.com/ashametrine/zgsld-greetd
```

In `build.zig`, add the module to your executable's imports.

```zig
const greetd = b.dependency("zgsld_greetd", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("zgsld_greetd", greetd.module("zgsld_greetd"));
```

### Building a greeter

Use `zgsld_greetd.Connector` to connect your greeter to greetd through
`GREETD_SOCK`.

### Building a daemon

Use `zgsld_greetd.Endpoint` as the endpoint for a ZGSLD daemon that accepts
connections from greetd greeters.
