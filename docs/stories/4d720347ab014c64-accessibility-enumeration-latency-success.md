---
date: 2026-12-11
type: success
status: validated
related_specs:
  - ../specs/4d720347ab014c64-accessibility-enumeration-latency.md
evidence_links:
  - ../specs/4d720347ab014c64-accessibility-enumeration-latency.md
  - ../../src/WindowEngine.m
  - ../../tests/test_engine.m
---

# Accessibility Enumeration Latency Success Story

## Context

The cascade action felt slow. The obvious explanation, and the one the code suggested, was that moving and
resizing windows was the expensive part: `applyLayoutToWindows:restackZ:` issues up to five synchronous
accessibility calls per window, including a duplicated position write.

That explanation turned out to be wrong by more than an order of magnitude, and finding out cost less than
an hour of measurement.

## Bet or intended outcome

That the latency lived somewhere other than the frame writes, and that measuring phase by phase would
locate it before any code changed.

## What worked and why

Instrumenting the cascade as four phases, in cold processes, gave an unambiguous answer:

| Phase | Cost | Share |
| --- | --- | --- |
| Accessibility enumeration | ~457 ms | 84% |
| `CGWindowListCopyWindowInfo` (cold) | ~49 ms | 9% |
| Display and split resolution | ~30 ms | 6% |
| Layout arithmetic | 0.06 ms | ~0% |
| Applying the layout (7 windows) | ~19 ms | ~3% |

The perceived slowness was about 97% "finding the windows" and 3% "moving the windows".

Enumeration was expensive for two reasons that only show up in a per-call cost model. The first
accessibility call to a process costs ~25 ms for the handshake, while every later call costs 0.04-0.4 ms,
so a serial loop pays the handshake once per running application. And an unresponsive application costs
its entire messaging timeout, ~1500 ms, on **every** call, which is why a single wedged app could turn a
500 ms action into a 2.5 s one.

Fanning out one task per application, with results written into a pre-sized slot array so ordering stayed
identical, took enumeration from ~590 ms to ~135 ms. Bounding the timeout at 1.0 s on the system-wide
element removed the pathological tail.

## Evidence

| Measurement | Before | After |
| --- | --- | --- |
| `collectStandardWindowsWithOnly:exclude:` | ~590 ms | ~135 ms |
| `cascade --plan`, median of 10 interleaved | 0.59 s | 0.20 s |
| `cascade --apply`, median of 4 interleaved | 0.66 s | 0.31 s |
| `cascade --no-ignore --plan`, one AX-wedged app | 2.44 s | 1.21 s |

Correctness evidence, because concurrency could plausibly have destabilised window ordering:

- Original and optimized binaries produced byte-identical `--plan` output when run on the same instant.
- 12 consecutive `--plan` runs hashed identically.
- After `--apply`, all seven windows matched their planned target frames; one window differed by 1 px,
  inside the code's own 1.0 pt tolerance.
- 25 cold runs of the concurrent strategy returned the baseline window count every time.
- `make test` passes, including the new `testConcurrentEnumerationDeterminism`.

## Reusable pattern

Measure the phases of the user-visible action before touching the code that looks expensive. Here the edit
that looked obvious, removing the duplicated position write, was worth about 3 ms of a 543 ms wait, while
the code nobody suspected was worth 457 ms.

Two sub-patterns worth reusing:

- **Warmth is per process, not per object.** Accessibility cost is dominated by the first call to a pid.
  Anything that makes calls into many applications should fan out across applications and stay serial
  within one.
- **A timeout is a critical-path cost, not a safety net.** With a serial loop, a 1.5 s timeout multiplies by
  the number of calls. Capping it was worth more than any micro-optimisation in the write path.

## Limits

- The numbers come from one machine with seven cascadeable windows. Enumeration cost scales with the number
  of running applications, so machines with more applications benefit proportionally more.
- The user's ignore list already excluded the most badly wedged application, so the headline 3x reflects the
  healthy path; the wedged-app case improves by 2x, to the configured timeout.
- The timeout value was chosen to keep real windows from being dropped. Values below 300 ms were measured to
  lose windows on this machine, so tightening it further trades correctness for speed.

## Follow-up check

If enumeration regresses, `cascade --plan` wall time on a seven-window desktop is the fastest signal: it
measured 0.20 s after this change against 0.59 s before. `testConcurrentEnumerationDeterminism` catches a
regression in the ordering contract. Reordering writes to size-then-position-then-size remains an open
correctness question for windows moved across displays, tracked in the spec as a rejected-for-now option.