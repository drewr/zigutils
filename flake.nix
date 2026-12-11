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

        version = "0.1.0";

        # Release artifacts attached to the git tag on git.sr.ht;
        # .builds/release.yml builds and uploads them on tag push. The
        # packages below fetch prebuilt static binaries instead of
        # compiling, so low-power machines (or ones without a Zig
        # toolchain) install cleanly. Hashes below track the v0.1.0
        # release artifacts.
        releaseHashes = {
          x86_64-linux = "sha256-KpKA/j9J/fSouoohfkPapIkPnnCDb9EU9WdrG/sgFaU=";
          aarch64-linux = "sha256-0t5TXuH4k3f8Onmf+Setnm6QPSkXNPT30424vp+fJRM=";
          aarch64-darwin = "sha256-w2R6KsUBN5NGvVJptF6gaOBRfhItpKTUg0lV/g+1ekU=";
        };
        hasRelease = builtins.hasAttr system releaseHashes;

        releaseTarball = pkgs.fetchurl {
          url = "https://git.sr.ht/~drewr/zigutils/refs/download/v${version}/zigutils-v${version}-${system}.tar.gz";
          sha256 = releaseHashes.${system};
        };

        # One small package per binary, unpacked from the shared release
        # tarball (fetched — and hashed — only once).
        mkPrebuilt = prog: pkgs.stdenvNoCC.mkDerivation {
          pname = prog;
          inherit version;
          src = releaseTarball;
          # The artifact tarball's only top-level entry is bin/; don't let
          # the default unpackPhase cd into it.
          sourceRoot = ".";
          installPhase = ''
            runHook preInstall
            mkdir -p $out/bin
            install -m755 bin/${prog} $out/bin/${prog}
            runHook postInstall
          '';
          meta = {
            description = "Prebuilt ${prog} from release v${version}";
            license = pkgs.lib.licenses.mit;
            platforms = pkgs.lib.platforms.all;
          };
        };

        # Zig dev build from https://ziglang.org/download/, pinned with
        # checksums for reproducible builds. Used when building from
        # source (systems without a release, or forced).
        zigVersion = "0.18.0-dev.1708+99ab0934a";
        zigBuilds = {
          aarch64-darwin = {
            arch = "aarch64-macos";
            sha256 = "sha256-BdPearUnv4YkrC73itnRZ8DiVSSXpwhEGJ+WyYiRLwE=";
          };
          x86_64-darwin = {
            arch = "x86_64-macos";
            sha256 = "sha256-3KOQavw3lOKNfaBxyISrtUy7mMrPsxlIxPkEtcLA7kk=";
          };
          x86_64-linux = {
            arch = "x86_64-linux";
            sha256 = "sha256-DgxUELv0vcAdtT0+SMIIniVZJ0NLjzrt0i2TZ1Xb+Xk=";
          };
          aarch64-linux = {
            arch = "aarch64-linux";
            sha256 = "sha256-xPccBb5BeGJ+j6xl0zK1pofQ2ketQAUMN+RYKTM7Ips=";
          };
        };
        zigCfg = zigBuilds.${system} or
          (throw "zig-${zigVersion}: unsupported system '${system}'");

        # A virtual package installing the zig tarball from ziglang.org.
        zig-dev = (pkgs.stdenv.mkDerivation {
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
        });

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

        mkSourceBuild = prog: pkgs.stdenv.mkDerivation {
          pname = prog;
          inherit version;
          src = filteredSrc;

          nativeBuildInputs = [ zig-dev ];

          buildPhase = ''
            export HOME=$TMPDIR
            zig build -Doptimize=ReleaseSafe
          '';

          installPhase = ''
            mkdir -p $out/bin
            cp zig-out/bin/${prog} $out/bin/
          '';

          meta = {
            description = "Built from source with Zig ${zigVersion}";
            license = pkgs.lib.licenses.mit;
            platforms = pkgs.lib.platforms.all;
          };
        };

        mkPackage = prog:
          if hasRelease then mkPrebuilt prog else mkSourceBuild prog;

        mkAll = f: {
          gitclone = f "gitclone";
          zsh-nix-env = f "zsh-nix-env";
          tmphttp = f "tmphttp";
          zsh-hist = f "zsh-hist";
        };
      in
      {
        packages = (mkAll mkPackage) // {
          inherit zig-dev;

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
