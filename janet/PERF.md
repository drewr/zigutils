# Plan: making the Janet port competitive with Zig

Written after porting the tools and measuring them (`bench.sh`, `profile.janet`).
Short version: byte-matching in the interpreter is ~170x slower than the C
primitive it wraps; ~90% of a zsh-hist run is the regex NFA simulation. That is
the whole problem. `tmphttp` is already at parity because it is syscall-bound.
Everything below is ordered by effort/payoff.

## Measured baseline (this machine, 30k-entry synthetic history)

| Stage | Time | Note |
|---|---|---|
| `split-entries` + `command-text` over 30k entries | ~85 ms | byte-at-a-time loop |
| + NFA match `-F git` (literal, via NFA) | ~865 ms | ~90 % of runtime is the matcher |
| + NFA match `-i 'kube.*pods'` | ~957 ms | |
| same texts, regex only (prebuilt) | ~880 ms | isolates matcher from unescaping |
| `string/find` on raw entries (C memchr speed) | ~3 ms | the ceiling for a literal scan |
| Zig binary (ReleaseSafe), full scan | ~12–24 ms | what we're chasing |
| `tmphttp` keep-alive throughput | parity (~3.4k vs ~3.8k req/s) | don't touch |
| Process startup (`zsh-nix-env` equivalent work) | zig ~0.6 ms vs janet ~4.0 ms | mostly VM + parse |

## Where the instructions actually go

The matcher is the hot loop (`nfa-match` / `add-thread` in `regex.janet`):

1. Per byte of input: swap/`list` bookkeeping, a function call per live
   thread, and a `case` dispatch on the instruction tag — all interpreted.
2. `add-thread` passes a table `{:items array :n int}` and does hash lookups
   on every push (`(list :n)`, `(put list :n ...)`).
3. `marks` array and `stack` are fine (preallocated), but `clist`/`nlist`
   tables, `(state :gen)` reads, and `(prog pc)` tuple indexing per
   instruction add overhead per step.
4. `command-text` pushes one byte at a time through `buffer/push-byte`
   instead of copying slices.

None of this can beat native code by micro-optimizing the same algorithm —
the constants are wrong by 1–2 orders of magnitude. The wins, in order:

## Phase 1 — kill the common case, not the general case (est. 1–2 days)

Most real-world invocations are `-F` (fixed string) or a simple pattern.

1. **Literal fast path in the matcher.** When the compiled program is a plain
   literal (possibly case-insensitive or whole-line), skip the NFA entirely
   and use `string/find` on the text (and, for `--line-regexp`, an anchored
   equality/prefix check). `string/find` is C memchr-backed: expect
   `-F git` on 30k entries to drop from ~865 ms to low single-digit ms.
2. **Anchored-literal prefix search.** For non-literal patterns whose first
   atom is a literal (e.g. `kube.*pods` → literal prefix `kube`), scan with
   `string/find` for the prefix and only boot the NFA at those offsets
   (RE2-style). This helps the general case enormously and is only a small
   addition to the matcher.
3. **command-text via slice copying.** Replace per-byte `push-byte` with
   `buffer/push-string` of the plain-literal runs between escapes/meta bytes
   (unchanged behavior, fewer calls).

Exit criteria: `zsh-hist -F` scan of 30k lines ≤ 50 ms; `-i 'kube.*pods'` ≤ 100 ms.

## Phase 2 — make the interpreter loop cheaper (est. 2–4 days)

1. **Kill table lookups in the hot path.** Change `add-thread` to take plain
   arrays plus a mutable `n` cell, or return the count, instead of a
   `{:items :n}` table. Move `marks`, `stack`, lists into the closure as
   plain locals captured once.
2. **Split the program into parallel arrays** (`inst-kind`, `inst-a`,
   `inst-b`) instead of a tuple of tuples — integer indexing into vectors
   beats tuple field access per step.
3. **Avoid allocating on match bookkeeping**: reuse buffers, avoid `(def ...)`
   inside loops where it closes over (it's fine for non-capturing locals, but
   hoist what you can), avoid `(map ...)`.
4. **Case-insensitive without folding the whole text**: fold the *pattern*
   (already done) and the NFA stays byte-driven — fine. For the literal fast
   path, use an ASCII-insensitive find implemented over two lowercase needle
   variants, or fold per candidate line only when the prefilter hits.
5. Verify with `profile.janet` after each change; keep the numbers in this
   file current.

Exit criteria: general (non-literal) patterns ≤ 2× slower than the Phase 1
literal path; regex-only benchmark ≤ 250 ms on 30k lines.

## Phase 3 — startup cost (est. hours)

1. **Precompile to an image**: `janet -c zsh-hist.janet zsh-hist.jimage` and
   run with `janet -i`; measured ~15–20% off startup. Modest but free.
   (Note: this removes parse/compile time, not interpreter overhead.)
2. Reduce import graph: keep `regex` imported lazily (`require` inside `run`)
   so `--help` and error paths don't pay for it.
3. Real target for startup parity with Zig (~0.6 ms) is **not reachable** by
   janet — the VM boot alone is a few ms. Accept ~2–4 ms and stop here.

Exit criteria: `zsh-nix-env` ≤ 2.5 ms; `--help` doesn't load the regex module.

## Phase 4 — the only way to actually tie Zig: a native extension (est. 1–2 weeks)

1. Write a small C module exposing `regex-nfa-match(program_bytes, text)`
   implementing the same Thompson simulation over a flat instruction array
   (it's ~200 lines of C). Load it with `(import ./nfa :native "nfa")`-style
   dynamic loading (`janet -l` / `jpm` builds it, or a hand-rolled gcc line).
2. Serialize the compiled program (or compile in-process once at startup —
   cheap, it's just packing ints).
3. Keep the pure-janet matcher as the fallback when the `.so` is absent, so
   the tool still runs anywhere janet does.
4. Optional further win: implement the whole `command-text` unescaper in the
   same C module (it's a single pass with no backtracking).

Exit criteria: `zsh-hist` scan within 2× of the Zig binary on the bench file;
differential fuzzer (see below) stays green.

## Cross-cutting: correctness gate for all phases

Any optimization that touches the matcher must pass:

1. `janet run-tests.janet` (63 checks).
2. **Differential fuzzing against the Zig engine** — generate random small
   patterns/texts, compare janet vs `zig-out/bin/zsh-hist`-visible behavior,
   or better, compile a tiny zig harness binary exposing `isMatch` and diff
   verdicts over N random cases. This catches subtle flag/assertion bugs that
   example tests miss. (The zig test suite already has a generative section
   to borrow the generator shape from.)
3. `bench.sh` timings recorded in this file before/after each phase.

## What not to bother with

- Rewriting the regex in `peg`: different semantics, quantified-repeat
  blow-ups, and still interpreted — wrong tool for a grep-style matcher.
- Chasing GC flags: allocation is secondary; the dispatch loop dominates.
  Revisit GC tuning only after Phase 2 measurements.
- Parallelism (threads/fibers for the scan): the workload is fast enough
  single-threaded after Phases 1–2; fan-out adds coordination cost above
  ~30k lines of input.
- tmphttp: leave it; it's already at parity because it's syscall-bound.

## Summary of expected end state

| Workload | Now | After Phase 2 | After Phase 4 (native matcher) |
|---|---|---|---|
| `-F git`, 30k lines | ~865 ms | ≤ 50 ms (via `string/find`) | same |
| `-i 'kube.*pods'`, 30k lines | ~957 ms | ~250–400 ms | ≤ 30 ms |
| `zsh-nix-env` startup | ~4.0 ms | ~2–3.5 ms | ~2–3.5 ms |
| LOC delta vs zig | −25% | −25% | −25% + ~200 lines C |
| Correctness risk | tests pass | differential fuzz | same |

Honest bottom line: with pure janet, expect to get interactive-scripting
fast (Phases 1–3), never native-fast. Matching Zig on the compute hot path
requires the Phase 4 native extension — that is the only lever with enough
headroom, everything else is single-digit-percent tuning.
