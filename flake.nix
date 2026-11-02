{
  description = "zgsld-greetd flake";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    zig2nix = {
      url = "github:Cloudef/zig2nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    zls-flake = {
      url = "github:zigtools/zls/0.17.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      treefmt-nix,
      zig2nix,
      zls-flake,
      ...
    }:
    let
      inherit (nixpkgs) lib;
      forAllSystems = lib.genAttrs (builtins.attrNames zig2nix.packages);
      zigEnv =
        system:
        zig2nix.outputs.zig-env.${system} {
          inherit nixpkgs;
          zig = zig2nix.packages.${system}.zig-0_17_1;
          zls = zls-flake.packages.${system}.zls;
        };
      overlay =
        final: prev:
        let
          env = zigEnv prev.stdenv.hostPlatform.system;
        in
        {
          inherit (env) zig zls;
        };
      overlays = [ overlay ];
      packageOverlay = final: _prev: {
        zgsld-greetd = final.callPackage ./nix/package.nix {
          zigPackage = (zigEnv final.stdenv.hostPlatform.system).package;
        };
      };
      treefmtFor =
        system:
        let
          pkgs = import nixpkgs { inherit overlays system; };
        in
        treefmt-nix.lib.evalModule pkgs {
          projectRootFile = "flake.nix";
          programs.zig.enable = true;
          programs.zig.package = pkgs.zig;
          programs.nixfmt.enable = true;
        };
    in
    {
      overlays.default = packageOverlay;

      packages = forAllSystems (
        system:
        let
          pkgs = import nixpkgs {
            inherit system;
            overlays = [ packageOverlay ];
          };
        in
        {
          inherit (pkgs) zgsld-greetd;
          default = pkgs.zgsld-greetd;
        }
      );

      formatter = forAllSystems (system: (treefmtFor system).config.build.wrapper);

      checks = forAllSystems (system: {
        formatting = (treefmtFor system).config.build.check self;
      });

      devShells = forAllSystems (
        system:
        let
          pkgs = import nixpkgs { inherit overlays system; };
        in
        {
          default = (zigEnv system).mkShell {
            name = "zgsld-greetd-devshell";
            nativeBuildInputs = with pkgs; [
              linux-pam
              scdoc
              (treefmtFor system).config.build.wrapper
            ];
          };
        }
      );
    };
}
