---
date: 2026-12-11
type: success
status: validated
related_specs:
  - ../specs/4d720347ab014c64-accessibility-enumeration-latency.md
evidence_links:
  - ../specs/4d720347ab014c64-accessibility-enumeration-latency.md
  - ../../src/WindowEngine.m
  - ../../src/main_bar.m
  - ../../tests/test_engine.m
---

# Cold-Start Prewarming Success Story

## Context

The previous round cut cascade latency from 0.59 s to 0.20 s by fanning enumeration out across
applications. With that shipped, the obvious next question was where the remaining time went, and whether
anything outside a paper or a repository could help.

## Bet or intended outcome

That the remaining cost was still per-call overhead worth shaving, and that upstream projects held a
faster way to set window frames.

Both parts of that bet were wrong.

## What worked and why

**The remaining cost was cold start, not per-call work.** Measuring the same enumeration in a warm process
gave 9-12 ms. The 174-262 ms figure that looked like "enumeration is expensive" was almost entirely the
one-time per-application accessibility handshake, paid on the first press after launch and never again. In
steady state the menu bar app was already near the floor. That reframing turned an optimisation problem
into a prefetch problem.

**Prewarming removed it.** One background enumeration two seconds after launch, repeated when an
application launches, takes the first press from ~161 ms to 3-7 ms. The cost is ~160 ms of background work
once per launch.

**Two details decided whether prewarm worked at all, and both contradicted my first implementation:**

1. *Prewarm must run the real enumeration.* A hand-rolled per-application warm-up cost 95-1050 ms and
   still left the first press at ~53 ms, because it warmed application elements but left window elements
   cold. Reusing the exact code path the shortcut takes cost ~160 ms and reached 3-7 ms. Reusing the real
   path was both cheaper and roughly ten times more effective than the "obvious" targeted version.
2. *Prewarm must respect the ignore list.* Warming every regular application cost ~1015 ms instead of
   ~160 ms, because one wedged application — which the user had already told Cascade to ignore — billed its
   full messaging timeout. Prewarming work the user has excluded is not just wasted, it is the single
   most expensive thing in the pass.

**Upstream held no faster frame path.** SkyLight and the other private window-geometry entry points fail
silently with SIP enabled on current macOS, and no shipping window manager moves windows that way. The
accessible path is the path.

## Evidence

| Measurement | Before | After |
| --- | --- | --- |
| First press after launch, from cold | ~161 ms | 3-7 ms with prewarm |
| Warm steady-state press | 9-12 ms | 9-12 ms (unchanged) |
| Prewarm cost, respecting ignore list | — | ~95-180 ms, once per launch |
| Prewarm cost, ignoring the ignore list | — | ~1015 ms |

**A second, smaller win came out of the same round.** `applyLayoutToWindows:restackZ:` re-wrote a window's
position after resizing it, but compared against the pre-write frame, so it fired for every window that
merely moved. Comparing against the origin actually in effect cut move-only writes from 12 to 7 across six
windows, with resize (18) and no-op (0) counts unchanged.

## Reusable pattern

When a measured cost looks like "this operation is expensive", split it by **warmth** before optimising it.
A per-process handshake that only happens once is invisible to a warm benchmark and dominant in a cold one,
and the two require completely different fixes: fan-out for the handshake, prewarming for the first press.

Two corollaries worth carrying forward:

- **Reuse the real code path for speculative work.** A hand-written "quick" warm-up diverged from the
  actual work and became simultaneously slower and less effective. Prefetch code that duplicates the hot
  path will drift from it.
- **Prefer a deterministic counter over a wall clock when the effect is small.** The timing A/B for the
  write elimination had overlapping interquartile ranges across five rounds and could not settle a
  ~2-3 ms claim. Counting accessibility calls with an instrumented build settled it exactly, in one run,
  and also proved the resize and no-op paths were untouched.

## Limits

- The prewarm benefit applies to the long-lived menu bar app. The CLI starts a fresh process every
  invocation, so it always pays the cold cost and cannot benefit.
- A press within the first two seconds of launch, or before the prewarm completes, still pays the cold cost
  once. The delay is deliberate so prewarm cannot slow startup.
- Prewarm now contacts every non-ignored application's accessibility server at launch. Applications that
  dislike accessibility traffic see it at launch rather than at the shortcut.
- The write elimination is ~8% of apply time on a six-window desktop: real, but an order of magnitude
  smaller than the enumeration work, because the write it removes is a no-op value write.

## Follow-up check

First-press latency is the signal: warm it is single-digit milliseconds, cold it is >150 ms per six
windows. If it regresses, check that the prewarm still runs the real enumeration and still honours the
ignore list — both failure modes were observed and both are cheap to reintroduce.
