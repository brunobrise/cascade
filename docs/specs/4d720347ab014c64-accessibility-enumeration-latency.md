---
date: 2026-12-11
title: Accessibility Enumeration Latency Specification
---

# Accessibility Enumeration Latency Specification

## Problem and Goal

Users report that repositioning windows "takes too long" after pressing the cascade shortcut. The
intuitive suspect is the window-move code itself: `CascadeEngine applyLayoutToWindows:restackZ:`.

Measurement disproved that. On a session with seven cascadeable windows, the complete `--plan` cost was
~543 ms, of which the accessibility **enumeration** in `collectStandardWindowsWithOnly:exclude:` was
~457 ms (84%), and the layout arithmetic was 0.06 ms. Applying the layout costs ~2.7 ms per window, so
the reposition itself accounts for roughly 3% of the wall time a user waits for.

The goal is therefore narrow: make enumeration stop dominating, without changing which windows are
selected, how they are ordered, or where they are placed.

## Scope

In scope:

- `collectStandardWindowsWithOnly:exclude:` in `src/WindowEngine.m`.
- The accessibility messaging timeout, which bounds how long an unresponsive application can stall a run.

Out of scope, with reasons recorded under [Rejected optimizations](#rejected-optimizations):

- Frame-writing *order* in `applyLayoutToWindows:restackZ:` (size-then-position-then-size is a separate
  correctness question, still out of scope).
- Replacing accessibility reads with `CGWindowListCopyWindowInfo` attributes.
- Caching `AXUIElementRef` values or enumerating incrementally from notifications.

## Measurements

All figures are cold-process wall time on macOS, Apple Silicon, seven cascadeable windows across two
displays, with the user's configured ignore list applied. Each strategy is measured in its own process
because accessibility warmth is per-pid and would otherwise contaminate later runs.

| Phase | Before | After |
| --- | --- | --- |
| `collectStandardWindowsWithOnly:exclude:` | ~590 ms | ~135 ms |
| `cascade --plan` (median of 10, interleaved A/B) | 0.59 s | 0.20 s |
| `cascade --apply` (median of 4, interleaved A/B) | 0.66 s | 0.31 s |
| `cascade --no-ignore --plan` with one AX-wedged app | 2.44 s | 1.21 s |

Enumeration has two regimes, and only the first is visible through the CLI:

| Regime | Before | After |
| --- | --- | --- |
| Cold process, first press (CLI, and app launch) | ~590 ms | ~135 ms |
| Warm process, steady-state press (app only) | — | 9-12 ms |
| First press after app launch, from cold | ~161 ms | ~5 ms with prewarm |

So the steady-state menu-bar press was already close to the floor once warm; the remaining cost was the
cold handshake on the *first* press after launch, which is a prefetch problem rather than a per-call one.

Per-call cost measured on the same machine, which explains the shape of the problem:

| Operation | Cost |
| --- | --- |
| First accessibility call to a process (handshake) | ~25 ms |
| Subsequent call to the same process | 0.04-0.4 ms |
| Set `kAXPositionAttribute` | ~0.1 ms |
| Set `kAXSizeAttribute` | 0.7-1.5 ms |
| `AXUIElementSetMessagingTimeout` default, when an app is wedged | ~1500 ms per call |
| `kAXSizeAttribute` write into a Chromium/Electron window | 2-25 ms |
| Two position writes into a busy Chromium window | ~25 ms |

Two consequences follow. Enumeration pays a ~25 ms handshake once per application and does so serially,
so cost scales with the number of running applications rather than with the number of windows. And a
single unresponsive application costs its full timeout **per call**, which is why one wedged app
dominated every run before the change.

## Design

Four changes: two inside enumeration, one ahead of it, one in the write path.

### 1. Fan out per application, assemble deterministically

Each application is a separate process, so its accessibility handshake and attribute traffic are
independent of every other application's. Enumeration now dispatches one task per application onto a
global concurrent queue and joins them with a `dispatch_group`.

Fanning out per *window* is explicitly not done: an application serialises its own accessibility
requests on its main thread, so parallel calls into one process only queue up.

Window ordering feeds MRU ordering, spatial ordering, and layout, so concurrency must not perturb it.
Results are written into a pre-sized slot array indexed by application position and concatenated in
application order afterwards. The returned sequence is therefore byte-identical to the serial version,
verified by comparing the original and optimized binaries on the same instant and by 12 consecutive
identical `--plan` runs.

Window-level reads for Cascade's own process are executed inline rather than dispatched. Accessibility
reads on an element owned by the calling process do not do IPC; they dispatch into AppKit, which is
main-thread only.

### Diagram: Enumeration fan-out

![Enumeration fan-out](./diagrams/4d720347ab014c64/enumeration-fanout.svg)

This diagram contrasts the serial per-application lane with the per-application fan-out. Read it when
changing enumeration, ordering, or the accessibility timeout.

- Main entities: `collectStandardWindowsWithOnly:exclude:` builds the application list; a `dispatch_group`
  fans one task per application onto a concurrent queue; `windowsForApp:zRanks:` performs the
  accessibility calls for exactly one process.
- Flow: 1. `CGWindowListCopyWindowInfo` supplies per-pid z-ranks. 2. Regular applications are filtered by
  the only/exclude lists. 3. One task per application runs concurrently. 4. Each result lands in its
  pre-sized slot. 5. Slots are concatenated in application order.
- Failure paths: an application that times out contributes no windows instead of an error, because a
  timed-out `kAXWindowsAttribute` yields no elements. Its windows are simply left where they are for that
  press.
- References: [WindowEngine.m](../../src/WindowEngine.m), [test_engine.m](../../tests/test_engine.m).

### 2. Cap the timeout on the system-wide element

The default accessibility messaging timeout measured ~1500 ms per call. An application that is wedged
therefore adds a full timeout to every enumeration, and it does so on the main thread.

The timeout is now set once, to 1.0 s, on `AXUIElementCreateSystemWide()`. This is not interchangeable
with setting it on the application element: Apple's `AXUIElement.h` states that a timeout set on one
accessibility object covers that object only, and measurement confirmed an application-level timeout left
window-element calls blocking for the full default.

### Diagram: Timeout scoping

![Timeout scoping](./diagrams/4d720347ab014c64/timeout-scoping.svg)

This diagram shows why the timeout must be installed on the system-wide element. Read it before moving the
timeout call, or before adding per-element timeouts.

- Main entities: an application element covers calls made *on it*, such as `kAXWindowsAttribute`; the
  system-wide element is process-wide and covers application and window elements alike.
- Why 1.0 s: with fan-out the timeout is no longer a common-path cost, because a healthy application
  answers in 12-50 ms and the run is bounded by the slowest task. It is only a ceiling on the pathological
  case, so it should be generous rather than tight. Values below 300 ms were measured to drop real windows.
- Failure paths: a timed-out call may still apply later on the target's side, and `kAXErrorCannotComplete`
  does not mean the frame was refused. Enumeration treats a timeout as "skip this application this round".
- References: [WindowEngine.m](../../src/WindowEngine.m).

### 3. Prewarm the connections ahead of the shortcut

Steady-state enumeration in a long-lived app measures 9-12 ms, but the *first* press after launch measured
~161 ms: it pays a ~25 ms handshake per application. That is a prefetch problem, so the app now runs one
background enumeration two seconds after launch and again whenever an application launches.

Two rules make prewarm actually work, and both were found by measurement rather than reasoning:

1. **Prewarm must run the real enumeration**, not a hand-rolled subset. A per-application warm-up that
   touched only the application element measured 95-1050 ms of cost and still left the first press at
   ~53 ms, because it left window elements cold. Calling `collectStandardWindowsWithOnly:exclude:`
   itself costs ~160 ms and brings the first press to 3-7 ms.
2. **Prewarm must respect the ignore list.** Warming every regular application cost ~1015 ms instead of
   ~160 ms, because a single wedged *ignored* application billed its full messaging timeout.

Overlapping prewarms are coalesced, so an application-launch storm cannot stack warm-ups.

### Diagram: Prewarm timeline

![Prewarm timeline](./diagrams/4d720347ab014c64/prewarm-timeline.svg)

This diagram shows where cascade latency actually lives and what prewarming removes. Read it before
changing app launch behaviour or the shortcut path.

- Main entities: the menu bar app owns the shortcut; each target application hosts an accessibility server
  reachable only across a per-process connection.
- Flow: 1. Steady state is already warm (9-12 ms). 2. A cold process pays a handshake per application
  (~160 ms). 3. The app prewarms once at launch and on application launch. 4. The first press then costs a
  warm enumeration.
- Failure paths: if Accessibility is not granted the prewarm is skipped; if the user presses within the
  first two seconds of launch, they still pay the cold cost once.
- References: [WindowEngine.m](../../src/WindowEngine.m), [main_bar.m](../../src/main_bar.m).

### 4. Skip the position re-write a move-only window does not need

`applyLayoutToWindows:restackZ:` writes the target origin, writes the target size, reads the granted size
back, then writes the origin again to re-clamp. The second origin write compared against the *pre-write*
snapshot, so it fired for every window that moved even when the clamp asked for exactly the origin already
written.

It now compares against the origin actually in effect and re-asserts only when the size changed, because
only a resize can move the window out from under the write. Counted exactly, with an instrumented build:

| Scenario (6 windows) | Writes before | Writes after | Reads |
| --- | --- | --- | --- |
| Move only | 12 | 7 | 6 |
| Resize | 18 | 18 | 6 |
| Already at target | 0 | 0 | 6 |

Resize and no-op paths are byte-identical in call count, so the re-assert after a resize is preserved. The
timing effect is modest — ~8% of apply time in five interleaved rounds, ~2-3 ms — because the removed write
was a no-op value write rather than a real move. It still matters on Chromium windows, which charge 2-25 ms
per write. The decision is isolated in `shouldWritePositionFromEffectiveOrigin:clampedOrigin:sizeChanged:`
so it can be unit tested without Accessibility.

## Rejected optimizations

Each of these was considered, and rejected on measurement rather than on taste.

- **Removing the duplicated position write outright.** The re-clamp exists because an application can
  silently refuse a size and return `kAXErrorSuccess`, and the read-back is what keeps the window on
  screen afterwards (see the "Actual Window Size" behaviour). Deleting it wholesale would break that.
  The narrower change shipped instead removes it only where it is provably redundant: see design 4.
- **Deriving window attributes from `CGWindowListCopyWindowInfo`.** Bounds map exactly to accessibility
  frames, but the CG dictionary has no subrole, so `AXStandardWindow` filtering would be lost, and
  `kCGWindowName` depends on Screen Recording permission. The accessible attributes cost ~0.2 ms per
  window when warm, so this is a bad trade on speed and a real trade on correctness.
- **Caching `AXUIElementRef` values.** Recreating an application element and reading from it measured
  0.34 ms versus 0.4 ms for reuse. Warmth is per-pid, not per-object, so caching buys nothing.
- **Suppressing `kAXRaiseAction`.** Restacking costs ~0.7 ms per window and is a deliberate feature.
- **Reordering writes to size-then-position-then-size**, which is what several shipping window managers do
  to avoid cross-display clamping. This is a correctness change with a net cost of one extra write, so it
  does not belong in a latency change. Recorded as a separate follow-up.
- **SkyLight / private frame-setting APIs.** Searched and rejected: the private window-geometry entry
  points fail silently with SIP enabled on current macOS, and no shipping window manager moves windows
  that way. Accessibility remains the only supported path.
- **Warming only application elements.** Measured 6x more expensive and 10x less effective than warming
  via a real enumeration, because window elements stayed cold.
- **Threading the whole cascade off the main thread.** After this change enumeration is ~135 ms, of which
  the cold `CGWindowListCopyWindowInfo` pass and display/split resolution are now the largest remaining
  components.

## Acceptance criteria

1. The window set, the window ordering, the assigned `zRank` values, and the computed target frames are
   unchanged for a given desktop state.
2. Enumeration is deterministic across repeated calls.
3. An application that does not answer cannot cost more than the configured timeout on the critical path.
4. Enumeration never blocks for longer than one timeout plus one handshake in the healthy case.
5. `make test` passes, and the existing suites are untouched.

## Test plan

- `tests/test_engine.m` gains `testConcurrentEnumerationDeterminism`, which asserts sequence stability
  across repeated collection, application contiguity, ascending z-rank within each application run, and
  correct only/exclude filtering. It skips when Accessibility is not granted, so CI stays green.
- Binary-level equivalence: original and optimized `--plan` output compared on the same instant, and
  12 consecutive runs compared by hash.
- Apply-level equivalence: after `--apply`, actual window frames compared against the planned targets.
- Strategy benchmark: serial versus concurrent, per-element versus system-wide timeout, at several timeout
  values, each in its own process, checking that the window count matches the baseline.
- `testPositionWriteDecision` asserts the position re-write decision for the four cases that matter:
  on-target move (skip), sub-point difference (skip), clamp-shifted move (write), resize (write). It needs
  no Accessibility permission, so it runs everywhere.
- Write-path equivalence by instrumentation, not timing: both builds are compiled with a counting macro
  around `AXUIElementSetAttributeValue` and `AXUIElementCopyAttributeValue`, and the move-only, resize and
  no-op call counts are compared directly. Timing was attempted first and abandoned: on a live desktop the
  interquartile ranges of the two builds overlap, so a ~2-3 ms effect is not resolvable by wall clock.
- Prewarm effectiveness: first press measured in a fresh process with and without a preceding prewarm,
  interleaved over six trials.

## Risks

- Applications that are slow but alive, rather than wedged, may occasionally exceed the timeout and be
  skipped for one press. Their windows stay put and are picked up on the next press.
- The slot array preserves application order, not intra-application order; the latter remains the order
  `kAXWindowsAttribute` returns, as before.
- Prewarm touches every non-ignored application's accessibility server once per launch. It is background
  work with a ~160 ms cost, but applications that dislike accessibility traffic will see it at launch
  rather than at the shortcut.
- A press within the first two seconds of launch, or before the prewarm completes, still pays the cold cost
  once. The prewarm is deferred on purpose so it cannot delay app startup.
- `QOS_CLASS_USER_INITIATED` is used for the fan-out. Raising it further is not desirable: a higher QoS is
  donated to the target process, which only makes an unresponsive application beach-ball harder.
