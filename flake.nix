{
  description = "Zig utilities including zsh-nix-env";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = nixpkgs.legacyPackages.${system};

        # Zig dev build from https://ziglang.org/download/, pinned with
        # checksums for reproducible builds. Bundled as a virtual package
        # below so we don't depend on whatever nixpkgs happens to pin.
        zigVersion = "0.18.0-dev.1311+3a0e028c5";
        zigBuilds = {
          aarch64-darwin = {
            arch = "aarch64-macos";
            sha256 = "sha256-lhPWQ6Fun0Lp4erZIaCoVOYIbtQVje99YGyDNQ6MWH8=";
          };
          x86_64-darwin = {
            arch = "x86_64-macos";
            sha256 = "sha256-PsSbO/xXVMaImJKKuBhq+MlQ//n4kl+VG+bNBS7+3NI=";
          };
          x86_64-linux = {
            arch = "x86_64-linux";
            sha256 = "sha256-hoAqzRwq5dHGq0voT7IHve7bGcjUSTgT4NAKcKRhOxI=";
          };
          aarch64-linux = {
            arch = "aarch64-linux";
            sha256 = "sha256-I0U6jh1al6qzHr8fVaB962TgswPLxB/vOK4lZehi5wY=";
          };
        };
        zigCfg = zigBuilds.${system} or
          (throw "zig-${zigVersion}: unsupported system '${system}'");

        # A virtual package installing the zig tarball from ziglang.org.
        zig-dev = pkgs.stdenv.mkDerivation {
          pname = "zig";
          version = zigVersion;

          src = pkgs.fetchurl {
            url = "https://ziglang.org/builds/zig-${zigCfg.arch}-${zigVersion}.tar.xz";
            sha256 = zigCfg.sha256;
          };

          dontConfigure = true;
          dontBuild = true;

          installPhase = ''
            mkdir -p $out
            cp -r ./* $out/
            chmod +x $out/zig
            mkdir -p $out/bin
            ln -s $out/zig $out/bin/zig
          '';

          meta = {
            description = "Zig ${zigVersion} developer build from ziglang.org";
            license = pkgs.lib.licenses.mit;
            platforms = pkgs.lib.platforms.all;
          };
        };

        # Filter the copied source to only what zig needs. Including stray
        # directories (e.g. .git, .zig-cache, zig-out, result, tmp) trips a
        # Zig cache bug (`file_hash FileNotFound`) when building in the Nix
        # sandbox on macOS.
        filteredSrc = pkgs.lib.cleanSourceWith {
          src = ./.;
          filter = path: type:
            let base = baseNameOf path; in
            base != ".git" &&
            base != ".zig-cache" &&
            base != "zig-out" &&
            base != "result" &&
            base != ".claude" &&
            base != "tmp";
        };
      in
      {
        packages = {
          inherit zig-dev;

          gitclone = pkgs.stdenv.mkDerivation {
            pname = "gitclone";
            version = "0.1.0";
            src = filteredSrc;

            nativeBuildInputs = [ zig-dev ];

            buildPhase = ''
              export HOME=$TMPDIR
              zig build -Doptimize=ReleaseSafe
            '';

            installPhase = ''
              mkdir -p $out/bin
              cp zig-out/bin/gitclone $out/bin/
            '';

            meta = {
              description = "Clone git repositories";
              license = pkgs.lib.licenses.mit;
              platforms = pkgs.lib.platforms.all;
            };
          };

          zsh-nix-env = pkgs.stdenv.mkDerivation {
            pname = "zsh-nix-env";
            version = "0.1.0";
            src = filteredSrc;

            nativeBuildInputs = [ zig-dev ];

            buildPhase = ''
              export HOME=$TMPDIR
              zig build -Doptimize=ReleaseSafe
            '';

            installPhase = ''
              mkdir -p $out/bin
              cp zig-out/bin/zsh-nix-env $out/bin/
            '';

            meta = {
              description = "Show active Nix shells (nix-shell, nix develop) in the zsh prompt";
              license = pkgs.lib.licenses.mit;
              platforms = pkgs.lib.platforms.all;
            };
          };

          tmphttp = pkgs.stdenv.mkDerivation {
            pname = "tmphttp";
            version = "0.1.0";
            src = filteredSrc;

            nativeBuildInputs = [ zig-dev ];

            buildPhase = ''
              export HOME=$TMPDIR
              zig build -Doptimize=ReleaseSafe
            '';

            installPhase = ''
              mkdir -p $out/bin
              cp zig-out/bin/tmphttp $out/bin/
            '';

            meta = {
              description = "Serve a temporary directory over HTTP with a live TUI";
              license = pkgs.lib.licenses.mit;
              platforms = pkgs.lib.platforms.all;
            };
          };

          zsh-hist = pkgs.stdenv.mkDerivation {
            pname = "zsh-hist";
            version = "0.1.0";
            src = filteredSrc;

            nativeBuildInputs = [ zig-dev ];

            buildPhase = ''
              export HOME=$TMPDIR
              zig build -Doptimize=ReleaseSafe
            '';

            installPhase = ''
              mkdir -p $out/bin
              cp zig-out/bin/zsh-hist $out/bin/
            '';

            meta = {
              description = "Delete entries matching a pattern from zsh history";
              license = pkgs.lib.licenses.mit;
              platforms = pkgs.lib.platforms.all;
            };
          };

          default = pkgs.symlinkJoin {
            name = "zigutils";
            paths = [
              self.packages.${system}.gitclone
              self.packages.${system}.zsh-nix-env
              self.packages.${system}.tmphttp
              self.packages.${system}.zsh-hist
            ];
          };
        };

        devShells.default = pkgs.mkShell {
          name = "zigutils";
          packages = [ zig-dev ];
        };

        apps = {
          gitclone = {
            type = "app";
            program = "${self.packages.${system}.gitclone}/bin/gitclone";
          };
          zsh-nix-env = {
            type = "app";
            program = "${self.packages.${system}.zsh-nix-env}/bin/zsh-nix-env";
          };
          tmphttp = {
            type = "app";
            program = "${self.packages.${system}.tmphttp}/bin/tmphttp";
          };
          zsh-hist = {
            type = "app";
            program = "${self.packages.${system}.zsh-hist}/bin/zsh-hist";
          };
          default = self.apps.${system}.gitclone;
        };
      }
    );
}
