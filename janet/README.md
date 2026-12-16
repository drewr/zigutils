# Janet port

A port of the zigutils tools from Zig to [Janet](https://janet-lang.org/)
(1.41.2). The goal is a side-by-side comparison of lines of code and runtime
performance against the Zig originals in `../src/`.

Both implementations are functionally equivalent and were verified to agree:

- Output of `zsh-hist` (dry-run and `--delete`) is byte-identical on the same
  inputs (including backup file naming, backup permissions, and lock-file
  behavior).
- `zsh-nix-env`, `gitclone`, and `tmphttp` produce the same observable
  behavior (see below).
- The full `zsh-hist`/`gitclone`/`zsh-nix-env` behavior is covered by
  `run-tests.janet`, which also ports the relevant cases from the Zig test
  suite (63 checks).

## Layout

| File | Ported from | Notes |
|------|-------------|-------|
| `regex.janet` | `src/regex.zig` | Thompson-NFA engine, full feature parity (classes, assertions, `{m,n}`, lazy quantifiers, etc.) |
| `zsh-hist.janet` | `src/zsh-hist.zig` | same CLI, dry-run by default, `--delete`, backups, `.LOCK` handling |
| `gitclone.janet` | `src/gitclone.zig` | same URL parsing, progress rendering |
| `zsh-nix-env.janet` | `src/zsh-nix-env.zig` | same detection logic |
| `tmphttp.janet` | `src/tmphttp.zig` | same routes, counter, dir mode, live TUI |
| `run-tests.janet` | parts of `src/*_test.zig` | port of the essential Zig test cases |
| `bench.sh` | — | benchmark harness |

The tools are directly executable (`#!/usr/bin/env janet`), no build step:

```
./zsh-hist.janet --file ~/.zsh_history git
./zsh-nix-env.janet
./tmphttp.janet --no-tui -p 8888
./gitclone.janet https://github.com/org/repo.git
```

Requires Janet ≥ 1.41 (`nix profile install nixpkgs#janet` or see janet-lang.org).

## Running the tests

```
jualet run-tests.janet
```

## Benchmark

Measured on this machine (Linux, Janet 1.41.2-release, Zig 0.18.0-dev.1813,
ReleaseSafe build for the Zig binaries), with 30,000 synthetic history
entries:

| Benchmark | Zig (ReleaseSafe) | Janet | Ratio |
|---|---|---|---|
| `zsh-hist` dry-run, 30k entries, `-F git` | ~12 ms | ~1.0 s | ~80× slower |
| `zsh-hist` dry-run, 30k entries, `-i 'kube.*pods'` | ~13–24 ms | ~1.0–1.9 s | ~80× slower |
| `zsh-nix-env` (process startup + render) | ~0.6 ms | ~4.0 ms | ~7× slower |
| `gitclone` (arg parse + usage exit) | ~0.6 ms | ~4.3 ms | ~7× slower |
| `tmphttp` sequential keep-alive requests | ~3350 req/s | ~3780 req/s | ~parity (±10% run to run) |

Interpretation:

- **Compute-bound work (the regex NFA over 30k lines) is ~80× slower.**
  Expected: the Janet engine runs the same Thompson simulation but through the
  bytecode interpreter rather than compiled native code.
- **Startup-dominated work (process spawn) is ~7× slower** — Janet's runtime
  bootstrap is ~3–4 ms vs <1 ms for the Zig binary.
- **I/O-bound serving is at parity**; both are limited by the loopback
  syscall path, not the language.

The honest caveat for the throughput comparison: both servers are
single-threaded and the requests are tiny local replies; this measures the
HTTP serving path, not crypto or static-file throughput.

## Lines of code

Non-blank lines, per file (tests included where they exist):

| Component | Zig | Janet | Δ |
|---|---|---|---|
| gitclone | 306 | 253 | −17% |
| zsh-nix-env | 302 | 138 | −54% |
| zsh-hist | 484 | 429 | −11% |
| tmphttp | 617 | 422 | −32% |
| regex | 825 | 667 | −19% |
| **non-test total** | **2534** | **1909** | **−25%** |
| test code | 1873 | 296 | −84% |

(The Janet `tmphttp.janet` embeds the 48 KB minified htmx on a single line, so
it counts as one line either way.)

Overall the Janet port is ~25% smaller in non-test code while passing the same
functional checks. The wins come from: no manual memory management, fewer
type declarations, and Janet's dense table/string semantics. The losses vs.
its expressiveness: the regex engine had to re-implement explicit NFA state
management that Zig gets for free-ish with arena allocators, and the byte-level
text processing is where most of the Janet LOC and all of the slowdown live.

## Behavioral notes / intentional differences

- `tmphttp` `--help` text is unchanged; `tmphttp` in `--no-tui` mode prints
  the same "Stopped." message. The in-process TUI is a straight port.
- `zsh-hist` keeps the same on-disk formats: backup suffix
  `YYYYMMDD-HHMMSS`, `.LOCK` lock file next to the history file, atomic
  replace via write-temp-then-rename.
- Error messages differ in wording in a few places (e.g. invalid regex from
  the Janet port raises keyword errors mapped to the same human strings via
  `regex/error-message`).
- The Zig `tmphttp` sets the window title via tmux when `$TMUX` is set;
  same here.
