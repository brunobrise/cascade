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

- The frame-writing order in `applyLayoutToWindows:restackZ:`.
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

Per-call cost measured on the same machine, which explains the shape of the problem:

| Operation | Cost |
| --- | --- |
| First accessibility call to a process (handshake) | ~25 ms |
| Subsequent call to the same process | 0.04-0.4 ms |
| Set `kAXPositionAttribute` | ~0.1 ms |
| Set `kAXSizeAttribute` | 0.7-1.5 ms |
| `AXUIElementSetMessagingTimeout` default, when an app is wedged | ~1500 ms per call |

Two consequences follow. Enumeration pays a ~25 ms handshake once per application and does so serially,
so cost scales with the number of running applications rather than with the number of windows. And a
single unresponsive application costs its full timeout **per call**, which is why one wedged app
dominated every run before the change.

## Design

Two changes, both inside enumeration.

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
- References: [WindowEngine.m](../../../src/WindowEngine.m), [test_engine.m](../../../tests/test_engine.m).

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
- References: [WindowEngine.m](../../../src/WindowEngine.m).

## Rejected optimizations

Each of these was considered, and rejected on measurement rather than on taste.

- **Removing the duplicated position write in `applyLayoutToWindows:restackZ:`.** The function writes
  position, size, reads size back, then writes position again to re-clamp. The second write costs ~0.1 ms
  per window, roughly 3 ms across a full cascade. It also carries the only defence against an application
  silently refusing a size, so it stays.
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

## Risks

- Applications that are slow but alive, rather than wedged, may occasionally exceed the timeout and be
  skipped for one press. Their windows stay put and are picked up on the next press.
- The slot array preserves application order, not intra-application order; the latter remains the order
  `kAXWindowsAttribute` returns, as before.
- `QOS_CLASS_USER_INITIATED` is used for the fan-out. Raising it further is not desirable: a higher QoS is
  donated to the target process, which only makes an unresponsive application beach-ball harder.
