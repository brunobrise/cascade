---
date: 2026-12-19
type: success
status: validated
related_specs:
  - ../specs/abee88234bfb45be-ax-roundtrip-tail-latency.md
evidence_links:
  - ../specs/abee88234bfb45be-ax-roundtrip-tail-latency.md
  - ../../src/WindowEngine.m
  - ../../src/WindowAccessibility.m
  - ../../tests/test_engine.m
---

# AX Round-Trip and Tail-Latency Hardening Success Story

## Context

The previous accessibility rounds made enumeration concurrent per application, capped the messaging timeout
at 1.0 s, and prewarmed the connections. Two tails remained.

For every window an application returned, `windowsForProcess:appName:zRanks:` still issued five synchronous
attribute reads after the application-level `kAXWindowsAttribute` read: 1 + 5W round trips for W returned
windows. Each call could consume the full 1.0 s accessibility messaging timeout, so after a successful
application-level read a wedged application could still add one timeout per window.
`collectStandardWindowsWithOnly:exclude:skipOwnProcess:` joined its per-application tasks with
`dispatch_group_wait(..., DISPATCH_TIME_FOREVER)`, so the press waited for all of it.

The write path had its own waste. `applyLayoutToWindows:restackZ:` read `kAXSizeAttribute` back even when no
size write had been sent, and wrote every frame in one serial loop even though different applications are
separate accessibility servers. Chromium/Electron frame writes are the slow case; window managers disable
`AXEnhancedUserInterface` around their writes because leaving it on makes macOS animate, clamp or reposition
AX writes.

## Bet or intended outcome

That the next win was in synchronous round trips and tail bounds, not in the layout: batch a window's five
accessibility snapshot attributes into one public call, bound each application's reads and the collector
join, and remove a read-back that only exists to observe a write that was never sent. On the write side,
overlap frame writes only across separate application processes and clear `AXEnhancedUserInterface` only
while it is already on, then restore it. None of this should change which windows are selected, how they
are ordered, or where they land.

## What worked and why

The round has five design changes, all implemented. Designs 1-3 remove extra accessibility round trips and
bound enumeration; designs 4-5 overlap frame work across applications and guard Chromium/Electron writes.

### 1. One batched AX call per window snapshot

After the unchanged application-level `kAXWindowsAttribute` read, each returned window is read with one
`AXUIElementCopyMultipleAttributeValues(window, attributes, 0, &values)` call for subrole, minimized,
title, position and size. `frontmostStandardWindow` uses the same batch for its three focused-window
fields. The API is public since macOS 10.4, and with `options = 0` its reply is positional: a value,
`CFNull`, or an `AXValue` of type `kAXValueTypeAXError`.

Parsing validates each entry's CF type (and, for geometry, its AXValue subtype) before casting. `CFNull`,
an encoded per-attribute error, a wrong type or a short array leaves that field at the same default a
failed individual read gives today, so the qualification test and the z-rank arithmetic are untouched. A
whole-batch failure other than `kAXErrorInvalidUIElement` repeats the old five individual reads, but only
while the read budget still permits; a destroyed element is skipped. The snapshot type and its pure parser
live in `src/WindowAccessibility.m`, leaving `WindowEngine.m` to hold the selection and ordering rules.

The saving is structural: five synchronous messages to the application's main thread become one request
and one positional reply, with the old error behaviour carried in the reply rather than paid as extra
round trips.

### 2. A 0.5 s read budget per application task and a 2.0 s bound on the join

Each dispatched application task takes a read deadline at entry and asks the shared collector before every
new accessibility call. It may start the call only before the deadline and while the collector has not
been abandoned. The check gates starting a call; it does not cancel one already in flight, which remains
bounded by the existing 1.0 s messaging timeout.

The collector replaces the forever wait with a dispatch-group wait ending 2.0 s after dispatch. Slots and
an `abandoned` flag live behind one lock: a task publishes under the lock only while not abandoned. On
timeout the collector takes the lock, sets `abandoned`, copies the completed slots in application order
into a fresh array, and returns that array. Late finishers see the flag and drop their result; no further
accessibility call starts after abandonment. Because the returned array is never the mutable slot storage,
a late write cannot change it.

A timeout therefore returns the ordered completed subset; the windows that were not reached are left
untouched and are reread on the next press. The worst case for one application is its 0.5 s read budget
plus the one in-flight call, and the 2.0 s join is the bound on the press. A wedged application can no
longer multiply its timeout by its window count.

### 3. No size read-back when no size write was attempted

The read-back exists to learn the size an application granted or re-clamped after a size write; only a
size write can produce such a size. `CascadeShouldReadBackSizeAfterSizeWrite(szDiff)` now gates the
read-back. `szDiff == NO` skips it; every `szDiff == YES` path keeps it, including paths where the write
cannot be created or fails. The position re-assert still receives `szDiff` as `sizeChanged`, so the
resize sequence is unchanged.

This removes one AX round trip per move-only or already-at-target window. The decision is a one-argument
pure helper, so it is tested without Accessibility permission.

### 4. Frame writes: concurrent across applications, serial per PID

`CascadeGroupWindowsByPID(windows)` builds one lane per distinct PID in first-appearance order and keeps
each lane's windows in their original relative order, so a PID whose windows were not adjacent still gets
one lane without any reordering. One lane block per distinct non-own PID is dispatched on the global
concurrent queue: blocks for different applications overlap, while writes within one application never
do. The fallback usable frame is resolved on the calling thread before the fan-out. Windows of our own
process stay inline on the calling thread because their accessibility calls go through AppKit and are
main-thread only. All lanes join before the existing reverse-order restack loop, which is unchanged.

Different applications are different accessibility servers, so overlapping their writes has no shared
ordering to preserve; the order that matters is within one application and in the final raise loop.

### 5. Clear AXEnhancedUserInterface only when it is already true

For each non-own PID lane that has a frame write to perform, the guard reads `AXEnhancedUserInterface` on
the application element. Only a `CFBoolean` true earns a set to false; it is set back to true after the
lane's last write. False, nil, a failed read and a wrong type are never written. The guard never blocks the
frame writes, and the restore is attempted even after a failed frame write.

AeroSpace's `disableAnimations` and HyprMac's `withEnhancedUIDisabled` do the same, and their comments give
the reason: leaving EnhancedUI on makes macOS animate, clamp or reposition AX writes. The attribute is not
a public `kAX...` constant, and this benefit is unmeasured in Cascade; the conditional read and restore is
what keeps a non-public workaround contained.

## Evidence

### Permission-free unit tests

`tests/test_engine.m` gained seven permission-free tests. They use CF values and mock windows only; they
make no accessibility call and need no TCC permission.

| Test | Coverage |
| --- | --- |
| `testWindowSnapshotBatchParsing` | Five-field and three-field request orders; all valid fields; each field as `CFNull`; each field as an `AXValue` carrying `kAXValueTypeAXError`; `NSNull` holes left by the individual fallback; a wrong CF type per field; wrong geometry AXValue subtypes; short arrays; failed-read defaults. |
| `testSizeReadBackDecision` | No read-back for `szDiff == NO`; read-back for `szDiff == YES`. |
| `testAccessibilityReadBudgetPredicate` | The 0.5 s and 2.0 s constants; the strict deadline boundary (allowed before, refused at and after); refusal once abandoned; the collector's start-read check agreeing. |
| `testAccessibilityCollectorSlotSemantics` | Out-of-order publication ending in application-slot order; empty slots skipped; immutable finish snapshot; late publication rejected; abandon snapshot frozen; a repeated snapshot is still a fresh array; `isAbandoned` blocks reads. |
| `testWindowLaneGrouping` | One PID lane per distinct PID in first-appearance order; windows within a lane keep their original index order; every original index appears exactly once. |
| `testWindowLaneWriteDecision` | Position-only, size-only, no-op, final-clamp out-of-bounds, custom usableFrame override, nil axRef and mixed-lane cases. |
| `testEnhancedUserInterfaceGuardDecision` | Only a true CFBoolean is accepted; false, CFNull, string, number and NULL are rejected. |

All seven pass, as does the existing `testPositionWriteDecision` and the rest of `test_engine`.
`testConcurrentEnumerationDeterminism`, the live enumeration test, reports `[SKIP] Accessibility permission
not granted (CI or fresh install)` on this machine, as before.

`make clean && make test` passed on the baseline and after the completed change, with every suite passing
and the semantic-version tests 6/6 `OK`. A full engine AddressSanitizer run after the change passed with no
build warnings (`ASAN_OPTIONS=detect_leaks=0`): all tests pass, and only the existing TCC-dependent
enumeration test skips.

### Call counts implied by the code paths

These are structural expectations from the code and the spec, not live AX measurements.

| Path | Before | After |
| --- | --- | --- |
| Enumeration, one app with W returned window elements | 1 application-level read + 5W window reads | 1 application-level read + W batch reads |
| Whole-batch failure on a live window | n/a | up to 5 individual reads, only while the budget permits |
| `frontmostStandardWindow` focused-window snapshot | 1 focused-window read + 3 field reads | 1 focused-window read + 1 batch |
| `applyLayoutToWindows:restackZ:`, `szDiff == NO` | 1 size read-back | 0 |
| `applyLayoutToWindows:restackZ:`, `szDiff == YES` | 1 size read-back | 1 (unchanged) |
| Frame writes across applications | one serial loop | one serial lane per PID, concurrent across PIDs |
| EnhancedUI guard | none | 1 attribute read per writing non-own lane; 2 attribute writes only when it was true |

### Validation boundary

This machine has no Accessibility trust for the CLI: `./build/cascade --check-permissions` reports
`TCC Process Trusted: NO` and `Effective Status: DENIED (Action Required)`. Live accessibility enumeration
therefore yields no windows here. No live Cascade wall-clock measurement and no live AX call-count
measurement was possible for this round, and no latency number is claimed. The evidence is the
permission-free unit tests, the full test runs and AddressSanitizer above, plus the structural call counts.

### External evidence (not Cascade measurements)

- Apple's [`AXUIElementCopyMultipleAttributeValues`](https://developer.apple.com/documentation/applicationservices/1462051-axuielementcopymultipleattribute) documentation and header describe the public macOS 10.4+ call and the positional value, `CFNull` and AXError results at `options = 0`.
- oh-my-pi's merged PR [#15275](https://github.com/can1357/oh-my-pi/pull/15275) batches 5-9 per-element attribute reads into one round trip. On a 1,000-file Finder list it measured 6,403 -> 1,603 messages and 2.6 s -> 0.8 s for `ax()`. It is an agent tool's read path, not a window manager, and its numbers are not Cascade numbers.
- AeroSpace's [issue #131](https://github.com/nikitabobko/AeroSpace/issues/131) discusses a thread per application because an accessibility call blocks on the target application. Its [MacWindow.swift](https://github.com/nikitabobko/AeroSpace/blob/0684d538073fb4cb8951cb4685d7fce325f2862e/Sources/AppBundle/tree/MacWindow.swift) `disableAnimations` reads `AXEnhancedUserInterface`, sets it false only when it is already true, and restores it. [HyprMac's HyprWindow.swift](https://github.com/zacharytgray/HyprMac/blob/main/HyprMac/Models/HyprWindow.swift) `withEnhancedUIDisabled` does the same and documents the animation/clamp reason.
- [arXiv:2609.02309](https://arxiv.org/abs/2609.02309) and [arXiv:2511.19477](https://arxiv.org/abs/2511.19477) motivate selective and batched reading in GUI systems. Neither is a macOS window-manager benchmark, so neither is evidence for a Cascade latency number.

## Reusable pattern

- **Batch at the accessibility boundary, keep the error contract.** A positional multi-attribute reply replaces several synchronous messages, but each entry still needs its CF type checked and its missing/error cases mapped to the old defaults. Fall back only when the whole call fails for a live element, and only while the budget allows.
- **Bound the task and the whole fan-out, and freeze the result under the same lock.** A per-task read budget stops new calls; a join deadline bounds the press; an `abandoned` flag plus a fresh snapshot stops late finishers from changing the result. Pre-sized slots in application order keep the output deterministic.
- **A read-back must have observed a write.** Gating the read on the same `szDiff` decision as the write removes the round trip without changing the resize path.
- **Let concurrency follow process ownership.** Different applications are independent accessibility servers; one application's windows are not. One serial lane per PID, own process inline, join before the ordered raise loop.
- **Keep a third-party workaround conditional and reversible.** Read the attribute first; change it only from true to false; restore it after the lane, even if a write failed.

## Limits

- A partial snapshot is the accepted trade: an application that spends its 0.5 s read budget contributes only the windows it fully snapshotted, and the rest stay where they are until the next press. There is no cache or backoff.
- Accessibility thread-safety is not documented. Reads were already fanned out per application; this round adds writes from worker threads. One lane per PID and own-process inline execution are the safeguards; roll back design 4 alone if concurrent writes show crashes or hangs.
- `AXEnhancedUserInterface` is not a public attribute. It can be unavailable or ignored, the guard adds one read per writing non-own lane, and temporarily clearing it is visible to other accessibility clients. A failed restore can leave it false. Its latency benefit is unmeasured in Cascade.
- No write-side timeout is added: the slowest application lane still gates the join and the restack.
- An abandoned task can outlive the press by the remainder of one in-flight accessibility call (up to the 1.0 s messaging timeout); repeated presses against a permanently wedged application can stack such tasks.
- Applications that do not implement the multiple-attribute call pay one failed batch before the individual fallback, and the budget can cut that fallback short.

## Follow-up check

- On a permissioned desktop, run the instrumented counting build: 1 application-level read + W batch reads
  where the old build made 1 + 5W; 0 size read-backs for no-size-change windows; one EnhancedUI read per
  writing non-own lane and two attribute writes only when the attribute was true; unchanged window order,
  zRank, frames and raise order.
- Smoke a Chromium/Electron application: apply a cascade, compare the resulting frames with the plan, and
  confirm `AXEnhancedUserInterface` is true again after the press.
- Keep `make test` green, including the seven permission-free tests and the full suite.
