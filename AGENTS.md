# Build Instructions

## Prerequisites

- **Zig 0.18.0-dev.1708+99ab0934a** (pinned in `flake.nix`)
- **Nix** (optional, for reproducible builds and development shell)

> **Note:** We use a dev build only until Zig 0.18.0 is released. Once it is,
> we'll switch to tracking the 0.18 minor release and stop using dev builds.

## Building

### With Nix (recommended)

```bash
nix develop
zig build
```

### With bare Zig

```bash
zig build
```

## Running

```bash
zig build run                # runs gitclone
zig build run-gitclone       # runs gitclone
zig build run-zsh-nix-env    # runs zsh-nix-env
zig build run-tmphttp        # runs tmphttp
zig build run-zsh-hist       # runs zsh-hist
```

## Testing

```bash
zig build test
```

The regex test file also contains a `std.testing.fuzz` entry point; during a
normal test run it exercises its seed corpus.

## Installing

```bash
zig build install --prefix /usr/local
```

## Nix Flakes

The project provides Nix flake outputs:

| Output | Description |
|--------|-------------|
| `packages.<system>.gitclone` | Standalone `gitclone` binary |
| `packages.<system>.zsh-nix-env` | Standalone `zsh-nix-env` binary |
| `packages.<system>.tmphttp` | Standalone `tmphttp` binary |
| `packages.<system>.zsh-hist` | Standalone `zsh-hist` binary |
| `packages.<system>.default` | All binaries via `symlinkJoin` |
| `apps.<system>.gitclone` | Runnable `gitclone` app |
| `apps.<system>.zsh-nix-env` | Runnable `zsh-nix-env` app |
| `apps.<system>.tmphttp` | Runnable `tmphttp` app |
| `apps.<system>.zsh-hist` | Runnable `zsh-hist` app |
| `devShells.default` | Development shell with Zig |

Examples:

```bash
nix build                   # builds default (both binaries)
nix build .#gitclone        # builds gitclone only
nix run .                   # runs gitclone
nix run .#zsh-nix-env       # runs zsh-nix-env
```

## Build Options

| Flag | Description | Default |
|------|-------------|---------|
| `-Doptimize=<mode>` | Optimization level | `Debug` |
| `-Dtarget=<triple>` | Build target | native |

Optimization modes: `Debug`, `ReleaseSafe`, `ReleaseFast`, `ReleaseSmall`

## Prebuilt releases

`packages.<system>.*` are **prebuilt static binaries** fetched from the
release artifacts attached to the git tag on git.sr.ht
(`.builds/release.yml` builds them on tag push and uploads them with
`hut git artifact upload`). Nothing compiles Zig on install; low-power
or memory-constrained machines work fine. Systems without a release fall
back to building from source (x86_64-darwin).

### Cutting a release

1. Bump `version` in `flake.nix` and the `version=` in `.builds/release.yml`.
2. Merge the changes to `main`; CI runs build + tests.
3. `git tag v<version> && git push sourcehut v<version>`
4. CI (archlinux) builds static tarballs for `x86_64-linux`,
   `aarch64-linux` (musl) and `aarch64-darwin` (Mach-O arm64), then
   uploads `zigutils-v<version>-<system>.tar.gz` to the tag.
5. Download the artifacts, compute `nix hash file --type sha256 --sri`
   for each, and update `releaseHashes` in `flake.nix`. Commit + push.

Requirements for the upload step: the builds secret `srht-token` (an
sr.ht personal access token with git permissions) on the account. sr.ht
materializes it in jobs as `~/srht-token`.

Note: the aarch64-darwin artifact is cross-compiled from Linux and is
not exercised on real hardware before release.
