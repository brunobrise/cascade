---
date: 2026-12-19
title: AX Round-Trip and Tail-Latency Hardening Specification
---

# AX Round-Trip and Tail-Latency Hardening Specification

## Problem and Goal

The previous round ([Accessibility Enumeration Latency Spec](./4d720347ab014c64-accessibility-enumeration-latency.md)) made enumeration concurrent per application and set a 1.0 s system-wide accessibility messaging timeout. That bounds what an unresponsive application can charge for one call. It does not bound the serial per-window work below the application-level read, or the collector, which still waits without a limit.

`windowsForProcess:appName:zRanks:` in [WindowEngine.m](../../src/WindowEngine.m) reads `kAXWindowsAttribute` once on the application element, then reads `kAXSubroleAttribute`, `kAXMinimizedAttribute`, `kAXTitleAttribute`, `kAXPositionAttribute` and `kAXSizeAttribute` for every window element returned. An application with W returned window elements therefore costs 1 + 5W synchronous round trips. Each call may consume the full 1.0 s messaging timeout, so after a successful application-level read a wedged application can still add 5W timeouts. `collectStandardWindowsWithOnly:exclude:skipOwnProcess:` ends in `dispatch_group_wait(group, DISPATCH_TIME_FOREVER)`, so the press waits for all of it.

On the write path, `applyLayoutToWindows:restackZ:` reads `kAXSizeAttribute` back after every window, including the move-only path where no size write was sent, and performs all frame writes serially even though different applications are separate accessibility servers. Chromium/Electron windows are slow to write; [HyprMac's source](https://github.com/zacharytgray/HyprMac/blob/main/HyprMac/Models/HyprWindow.swift) records why their window managers disable `AXEnhancedUserInterface` around writes: leaving it on makes macOS animate, clamp or reposition AX writes.

The goal is narrow: one batched snapshot read per window instead of five, a bounded per-application read budget and collector join, no size read-back without a size write, and frame writes overlapped only across different application processes. Window selection, ordering, z-rank values and target frames stay as they are.

## Scope

In scope:

- The five per-window snapshot reads in `windowsForProcess:appName:zRanks:` and the three in `frontmostStandardWindow`.
- The per-application enumeration read budget, the bounded collector join, and the slot write/read protocol.
- The `kAXSizeAttribute` read-back decision in `applyLayoutToWindows:restackZ:`.
- Per-PID frame-write lanes and the `AXEnhancedUserInterface` guard around a non-own application's writes.
- A pure parsing/decision unit in the new `src/WindowAccessibility.{h,m}` so `WindowEngine.m` does not grow.

Out of scope:

- Any change to window selection, filtering, ordering, z-rank assignment, target-frame arithmetic, or raise order.
- Private frame APIs, and any mechanism for changing window geometry other than the existing accessibility writes.
- A new timeout or abandon path for frame writes.
- Changing the 1.0 s messaging timeout or the existing prewarm strategy.
- Reordering writes to a different size/position pattern.

This round replaces no window-selection or ordering rule and adopts no private frame API.

## Evidence and validation boundary

This environment has no Accessibility trust for the CLI. `./build/cascade --check-permissions` reports `TCC Process Trusted: NO`, `Effective Status: DENIED (Action Required)`. Live enumeration therefore yields no windows here, and neither a live cascade timing nor a live call count against real applications is available.

Validation for this round is call-count-level and unit-level only. The expected call counts below follow from the code paths, and the parsing, read-back, grouping and budget decisions are unit-tested without an `AXUIElementRef` or Accessibility permission. No Cascade wall-clock measurement is claimed. In particular, the size of any latency win on Chromium/Electron is not measured here, so no number may be attributed to Cascade.

### Call-count consequences (from the code paths, not measured)

| Path | Today | This round |
| --- | --- | --- |
| Enumeration, one app with W returned window elements | 1 application-level read + 5W window reads | 1 application-level read + W batch reads |
| Whole-batch failure on a live window | n/a | up to 5 individual reads, only while the read budget permits |
| `frontmostStandardWindow` focused-window snapshot | 1 focused-window read + 3 field reads | 1 focused-window read + 1 batch |
| `applyLayoutToWindows:restackZ:`, `szDiff == YES` | 1 size read-back per window | 1 size read-back per window |
| `applyLayoutToWindows:restackZ:`, `szDiff == NO` | 1 size read-back per window | 0 |
| Frame writes across applications | one serial loop | concurrent lanes, serial within each PID |
| `AXEnhancedUserInterface` guard, per non-own app with writes | none | 1 attribute read; 2 attribute writes only when it was true |

### Prior art and external evidence

- [`AXUIElementCopyMultipleAttributeValues`](https://developer.apple.com/documentation/applicationservices/1462051-axuielementcopymultipleattribute) is public macOS 10.4+ API. With `options = 0`, the values array is positional and a position can contain a value, `CFNull`, or an `AXValueRef` of type `kAXValueAXErrorType` for an attribute that failed. Its header documents `kAXCopyMultipleAttributeOptionStopOnError` as the alternative.
- oh-my-pi's merged PR [#15275](https://github.com/can1357/oh-my-pi/pull/15275) reads each element's 5-9 attributes in one round trip. On a 1,000-file Finder list it measured 6,403 -> 1,603 messages and 2.6 s -> 0.8 s for `ax()`. It reports missing values as `CFNull` and per-attribute failures as AXError values, and falls back to individual reads when the whole batch fails for a live element. This is an agent tool's read path, not a window manager.
- AeroSpace's [issue #131](https://github.com/nikitabobko/AeroSpace/issues/131) discusses dedicating one thread per application because an accessibility call blocks on the target application. Its [MacWindow.swift at 0684d53](https://github.com/nikitabobko/AeroSpace/blob/0684d538073fb4cb8951cb4685d7fce325f2862e/Sources/AppBundle/tree/MacWindow.swift) wraps size and position writes in `disableAnimations`, which reads `AXEnhancedUserInterface`, sets it false only when the value is already true, then restores true; the helper's comment cites yabai and Rectangle's [PR #285](https://github.com/rxhanson/Rectangle/pull/285). HyprMac's [HyprWindow.swift](https://github.com/zacharytgray/HyprMac/blob/main/HyprMac/Models/HyprWindow.swift) `withEnhancedUIDisabled` does the same and names yabai's `AX_ENHANCED_UI_WORKAROUND` and AeroSpace's `disableAnimations`.
- General GUI-agent systems work gives the same high-level direction without being macOS window-manager evidence: the 2026 survey [arXiv:2609.02309](https://arxiv.org/abs/2609.02309) names selective reading instead of full-context ingestion, and action efficiency, as recurring levers, and the production browser-agent account [arXiv:2511.19477](https://arxiv.org/abs/2511.19477) uses accessibility-tree snapshots with selective vision. Neither paper benchmarks a macOS window manager, so neither supports a Cascade number; they motivate the direction only.

## Design

Five changes. Each leaves a pure decision that can be tested without messaging another process.

### 1. Batch the five window snapshot attributes into one round trip

A new helper unit, `src/WindowAccessibility.{h,m}`, holds the batch call and its parser; `WindowEngine.m` keeps selection, filtering and ordering.

The caller passes the window element and the fixed, ordered attribute list `[kAXSubroleAttribute, kAXMinimizedAttribute, kAXTitleAttribute, kAXPositionAttribute, kAXSizeAttribute]` to `AXUIElementCopyMultipleAttributeValues(element, attributes, 0, &values)`. The attribute-name `CFArray` is built once per enumeration and reused for every window. `options` is `0`: the other choice, `kAXCopyMultipleAttributeOptionStopOnError`, would abort the whole request on the first attribute error instead of returning per-attribute results.

The returned `CFArray` is positional: the entry at index i belongs to the attribute at index i. Parsing is pure (an array and the requested fields in, a snapshot out; no accessibility call inside), so the tests below need no `AXUIElementRef` and no TCC permission. Each entry is handled as follows:

| Entry | Treatment |
| --- | --- |
| A value of the expected CF type: `CFString` for subrole/title, `CFBoolean` for minimized, `AXValue` of `kAXValueTypeCGPoint` for position, `AXValue` of `kAXValueTypeCGSize` for size | Accepted after the CF type check, and after checking `AXValueGetValue`'s return. |
| `CFNull` | Attribute has no value, same as a `NULL` out-parameter from today's individual read. |
| `AXValue` of type `kAXValueTypeAXError` | Attribute failed with that AXError; treated as a failed read, i.e. the field is missing. |
| Any other CF type or AXValue subtype | Rejected as malformed; the field is missing. Nothing is cast before its CF type is checked. |
| Returned array shorter than the request | Remaining fields are missing. |

For a missing field the parser produces the defaults today's code uses when an individual read fails: empty subrole, not minimized, empty title, zero point, zero size. The qualification test is untouched (`subrole` is `AXStandardWindow`, not minimized, width and height > 100), so a window whose subrole cannot be validated is not selected, a malformed size fails the size test, and a malformed position gives the zero origin a failed position read gives today. `winIdx` still increments only for qualifying windows and the z-rank arithmetic is unchanged.

If the whole `AXUIElementCopyMultipleAttributeValues` call returns an error, `kAXErrorInvalidUIElement` means the element is gone and it is skipped without more reads. Any other error is taken as a live element: the existing five individual reads are repeated in the same order, only while the design 2 read budget permits and the collector has not been abandoned. If the budget forbids the fallback, or a fallback read fails, the same missing-field defaults apply. A failed batch for one window does not affect other windows or applications.

`frontmostStandardWindow` keeps its `kAXFocusedWindowAttribute` read and replaces the three reads of `kAXTitleAttribute`, `kAXPositionAttribute` and `kAXSizeAttribute` with one multiple-attribute call using the same validators. Its fallbacks into `collectStandardWindowsWithOnly:exclude:` are unchanged and inherit the enumeration behavior. The 0.5 s enumeration budget does not apply to this foreground-window path.

### Diagram: window snapshot round trips

The diagram below is the read path for one application with window elements. It contrasts the five sequential field reads per window with the single batched request that replaces them. Read it before adding an attribute to the request or changing the fallback.

![Window snapshot round trips](./diagrams/abee88234bfb45be/ax-read-roundtrip.svg)

`CascadeEngine` (`windowsForProcess:`) is the caller; the target application's accessibility server answers on its main thread. In the "Before" half the application-level `kAXWindowsAttribute` read is followed, for each returned window, by five synchronous calls in the order subrole, minimized, title, position, size. In the "After" half the same five names go in one `AXUIElementCopyMultipleAttributeValues` request and the reply is positional: a value, `CFNull`, or an `AXValue` wrapping the failed attribute's `AXError`. A whole-call failure for a live window is the only path back to the five individual reads, and only while the read budget can start another call. `kAXWindowsAttribute` remains a separate application-level read. References: [WindowEngine.m](../../src/WindowEngine.m), [test_engine.m](../../tests/test_engine.m).

### 2. Put a 0.5 s read budget on each application task, and a 2.0 s bound on the join

Each dispatched per-application task takes a deadline at task entry, before its first accessibility call: 0.5 s from entry. Before starting any new accessibility message into the target application (the application-level `kAXWindowsAttribute` read, the batched snapshot, or any individual fallback read), the task asks the shared collector whether it may proceed. The answer is true only when its read deadline has not passed and the collector has not been abandoned. The check gates starting a call; it does not cancel one in flight. An issued call is bounded only by the existing 1.0 s system-wide messaging timeout. A task whose budget expires stops starting calls and returns the windows it has fully snapshotted so far; if it reaches the slot write before abandonment, those windows are used for this press. The own-process slot stays inline and is not subject to this budget: its accessibility reads do not perform IPC.

The collector replaces `dispatch_group_wait(group, DISPATCH_TIME_FOREVER)` with a wait ending 2.0 s after dispatch. Slots, the abandoned flag and the completed-slot snapshot are protected by one lock, held in a small helper so the protocol is testable with simulated finishers:

- A task publishes its result by writing `slots[i]` under the lock, only if `abandoned` is false.
- When `dispatch_group_wait` returns (finished or timed out), the collector takes the lock, sets `abandoned = YES` on timeout, and copies the slots in application order (skipping `NSNull`) into a fresh array. It releases the lock and returns that array.
- A task that finishes later takes the lock, sees `abandoned == YES`, and drops its result without writing the slot. Workers check `abandoned` through the same predicate before each new accessibility call, so an abandoned task stops issuing reads. The returned array is never the mutable slot storage, so no late finisher can change it. A task that starts after the collector returned sees `abandoned` on entry and makes no accessibility call.

With this, the calls one application can start are bounded by its 0.5 s budget, and its one in-flight call by the 1.0 s messaging timeout; a wedged application can no longer multiply its timeout by its window count on the press path. Wait and budget are independent: healthy applications finish far sooner; the budget stops a slow application from starting more calls; the 2.0 s wait is the last-resort bound on the press.

Failure semantics for the press:

- An application that never answers its application-level read contributes no windows.
- An application that stalls after that read contributes only the windows whose five values arrived before its 0.5 s budget expired; the other windows are absent.
- An application still running when the 2.0 s join expires is omitted unless it had already published a slot; after abandonment it cannot publish.
- In every case the missing windows are not moved, resized or raised by this press, and are read again from scratch on the next press. There is no cache and no backoff.
- The returned sequence is assembled in pre-sized slot order, application order and then each application's own window order. A partial snapshot does not reorder what it does contain.

### Diagram: bounded fan-out join and abandon path

The diagram below follows one collector, one representative application task and their shared lock-protected state. It shows the two stopping rules (the task's 0.5 s read budget and the collector's 2.0 s join) and what happens to a slot that arrives late. Read it before changing the timeout values, the lock protocol, or the slot-write rule.

![Bounded fan-out join and abandon path](./diagrams/abee88234bfb45be/bounded-fanout-join.svg)

The collector pre-sizes one slot per application in application order, then dispatches one task per application. Before every AX call a task takes the lock and asks whether it may start: the answer is no once its `readDeadline` has passed or `abandoned` is set. The caller then waits on the dispatch group only until dispatch time + 2.0 s. On the completed branch it snapshots every slot; on the timeout branch it sets `abandoned`, takes the ordered completed subset and returns a fresh array. The late finisher shown on the timeout branch locks, sees `abandoned`, and drops its result without touching slot i. The note records the partial-snapshot rule: a task that spends its read budget publishes only fully snapshotted windows, and the windows it never reached stay untouched until the next press. References: [WindowEngine.m](../../src/WindowEngine.m), [test_engine.m](../../tests/test_engine.m).

### 3. Skip the size read-back when no size write was attempted

`applyLayoutToWindows:restackZ:` writes `kAXSizeAttribute` only when `szDiff` is YES, but reads it back unconditionally today. The read-back exists to learn the size an application granted or re-clamped after a write; only a size write can produce such a size. With `szDiff == NO` there is nothing to observe, and the current snapshot is already within 1 pt of the target.

The read-back call, and the `actSize` substitution that depends on it, are now gated by `szDiff`. When `szDiff == NO`, `actSize` stays the initialized `t.size` and `clampedFrameForTargetFrame:actualSize:usableFrame:` receives exactly the target size, as today when the read-back is absent or rejected. Every `szDiff == YES` path keeps the read-back, including paths where `AXValueCreate` or `AXUIElementSetAttributeValue` fails: the gate is the decision to resize, not the success of the write. `shouldWritePositionFromEffectiveOrigin:clampedOrigin:sizeChanged:` still receives `szDiff` as `sizeChanged`, so the post-resize re-assert is unchanged.

The decision is isolated as a one-argument pure helper, for example `shouldReadBackSizeAfterSizeWrite:`, taking `szDiff`. It needs no Accessibility permission. This removes one AX round trip per move-only or already-at-target window and leaves the resize write sequence unchanged.

### 4. Apply frame writes across application processes, one serial lane per PID

`applyLayoutToWindows:restackZ:` writes every frame in one loop. Different applications are different processes with different accessibility servers, so their writes are independent; windows of one application are not, because that application serialises its accessibility requests. The loop is split as follows.

- Partition `windows` into maximal contiguous runs with the same `pid`, preserving original order. Do not sort by PID and do not alter the order of any application's windows. (The application-window grouping invariant normally makes each application one run; should one PID have several runs, its lane below visits them in original index order.)
- Dispatch one lane block per distinct non-own PID on the global concurrent queue under one `dispatch_group`; the block walks that PID's runs in original index order. All writes for one PID therefore execute one at a time in original relative order, while different PIDs' blocks run concurrently. The per-window sequence is unchanged: position write when `posDiff`, size write when `szDiff`, size read-back per design 3, then the clamped position write when the existing decision says so, then the `targetFrame`/`currentFrame` updates.
- Do not dispatch windows of our own process (`pid == getpid()`). Run their runs inline on the calling thread, as today: accessibility calls on our own elements go through AppKit and are main-thread only.
- Resolve the fallback usable frame (`usableScreenFrameWithTopInset:`) once on the calling thread before the fan-out and pass it to the lanes, so a worker does not query AppKit screens off the main thread. A window with a non-empty `usableFrame` still uses that value.
- After the inline own-PID work, wait for the dispatch group. Only after that join does the existing restack loop run, still walking the original `windows` array from its last index down and calling `kAXRaiseAction` in that order. The raise loop is not parallelised. `restackZ == NO` skips it as before.

No window is visited by two lanes, and `windows` is read-only during the fan-out. This changes only when independent applications' writes overlap in wall time: not which writes happen, not their order within an application, and not the restack order.

No new timeout is added to the write path. A stalled application's write can still hold the join, as it held the serial loop before; the difference is that other applications' writes are issued during that time rather than after it.

### 5. Temporarily clear AXEnhancedUserInterface only when it is already true

The established window-manager workaround for slow Chromium/Electron frame writes is to clear `AXEnhancedUserInterface` on the application element around the writes, only when it is on, then restore it. The comment in the code should name this as the yabai/AeroSpace/Rectangle-style workaround; [AeroSpace's `disableAnimations`](https://github.com/nikitabobko/AeroSpace/blob/0684d538073fb4cb8951cb4685d7fce325f2862e/Sources/AppBundle/tree/MacWindow.swift) and [HyprMac's `withEnhancedUIDisabled`](https://github.com/zacharytgray/HyprMac/blob/main/HyprMac/Models/HyprWindow.swift) do the same.

Each non-own PID lane enters the guard once, before its first frame write, and leaves it after its last write. It creates an application element with `AXUIElementCreateApplication(pid)`, reads `AXEnhancedUserInterface`, and only if the read succeeds and returns a `CFBoolean` whose value is true does it set the attribute to `kCFBooleanFalse`. That boolean check is the whole guard: a false value, a failed read, a nil value, or any other CF type is left untouched and the writes proceed. A lane with no frame write to perform (by the same `posDiff`/`szDiff`/final-clamp arithmetic the write loop uses) does not take the guard and does not read the attribute.

The guard never gates the frame writes. If reading fails nothing is changed; if setting false fails the writes still run; after the lane's writes the guard attempts to set the attribute back to `kCFBooleanTrue` whenever it accepted a true value and attempted the false write, including after a failed frame write. The restore is in the lane's cleanup path, after all of its windows' writes. `AXEnhancedUserInterface` is not one of the public `kAX...` constants; it is addressed by its literal attribute name.

The per-window write sequence is otherwise unchanged. Only this attribute's value is temporarily changed, and only when it was already true.

## Rejected alternatives and non-goals

- **Changing window selection or ordering.** Every predicate, comparator, z-rank formula and target-frame calculation is kept. This round changes where reads and writes run, not what is chosen.
- **Private frame-setting APIs** such as SkyLight, or any geometry mechanism other than accessibility. Rejected as in the previous round; this spec adopts no private frame API.
- **One batch for all of an application's windows.** `AXUIElementCopyMultipleAttributeValues` is per element; there is no documented multi-element form.
- **Fanning out per window.** One application serialises accessibility requests on its main thread; per-window parallelism adds contention without overlap. The per-application threading in the [AeroSpace discussion](https://github.com/nikitabobko/AeroSpace/issues/131) is about isolating a blocked application, not about per-window parallelism.
- **A per-call timeout or a shorter messaging timeout.** The timeout is process-wide, and the previous round measured that sub-300 ms values drop real windows. The 0.5 s budget is a gate on starting calls and keeps the 1.0 s timeout as the per-call ceiling.
- **Cancelling an in-flight accessibility call.** The public API offers no cancellation. The budget stops new calls; the 2.0 s join bounds the press.
- **Retrying the whole batch beyond the single fallback.** More retries are more round trips, and the budget already bounds that press; the next press rereads.
- **Caching partial results or backing off an application across presses.** That would change which windows the next press sees.
- **Parallelising restacking.** Raise order is semantic; it stays the exact reverse loop after the join.
- **A new write-side timeout or abandon path.** Out of scope. The existing per-call messaging timeout still applies.
- **Size-then-position-then-size writes or other reordering.** Still a correctness question and still separate.
- **`CGWindowListCopyWindowInfo` as the snapshot source.** It has no subrole, and its name is permission-dependent; the previous round rejected it.
- **Toggling AXEnhancedUserInterface on our own process or on a lane with no writes.** Own-process calls stay inline, and a guard with no write only adds round trips.

## Acceptance criteria

1. On the happy path enumeration makes exactly one `kAXWindowsAttribute` read per application and one batched window snapshot call per returned window element, with no individual snapshot reads. `frontmostStandardWindow` makes one batch for the focused window's three fields in place of three reads.
2. A `CFNull` entry, an `AXValue` of `kAXValueTypeAXError`, a wrong CF type, a wrong AXValue subtype, or a short array produces a missing field without a crash or an unchecked cast. Missing fields take today's failed-read defaults and the qualification outcome matches today's failed individual read.
3. A whole-batch failure for a live element falls back to individual reads only before the 0.5 s read deadline and only while not abandoned. A destroyed element (`kAXErrorInvalidUIElement`) receives no further reads. No new accessibility call starts at or after the deadline or after abandonment.
4. Each dispatched application task stops starting accessibility calls when its 0.5 s read deadline has passed, and `collectStandardWindowsWithOnly:exclude:skipOwnProcess:` waits on the dispatch group only until 2.0 s after dispatch. The collector returns only slots completed before its locked snapshot, in application order. A late finisher cannot change the returned result. For the same completed slot set, the window sequence and each window's zRank equal today's.
5. `kAXSizeAttribute` is read back exactly when `szDiff == YES`, including failed-write paths, and never when `szDiff == NO`. With `szDiff == NO`, `finalFrame` is computed with `actualSize = t.size`; no other write or re-assert decision changes.
6. For each PID, the relative order of window writes equals the original array order and two writes for the same PID never overlap. Different non-own PIDs may overlap. Our own PID's writes run inline on the calling thread. All writes finish before the raise loop starts, and the raise loop is the reverse traversal of the original array.
7. `AXEnhancedUserInterface` is written only after a read returned `CFBoolean` true; it is set false before the lane's first frame write and set back to true after its last, with the restore attempted even if a frame write fails. False, nil, wrong-type and read-error values are never written. Frame writes proceed regardless of any guard call's failure.
8. No window-selection predicate, ordering rule, z-rank formula, target-frame computation, restack order, messaging timeout, or prewarm behaviour changes. No new private API or write-side timeout is introduced.
9. `make test` passes, including the new permission-free unit tests, with Accessibility trust absent.

## Test plan

New pure tests belong in [test_engine.m](../../tests/test_engine.m) so the existing `make test` target runs them without a new binary. They construct CF values (`CFString`, `CFBoolean`, `kCFNull`, `AXValueCreate` for CGPoint, CGSize and `kAXValueTypeAXError`) and never create an `AXUIElementRef` or message another application; they need no Accessibility trust and must not skip.

- **Snapshot parsing.** A valid five-field batch; each field as `CFNull`; each field as an `AXValue` carrying `kAXValueTypeAXError` (for example `kAXErrorNoValue`); a wrong type for each field (`CFNumber` for minimized, `CFString` for position, `CFBoolean` for title, the other geometry AXValue for size); a short array; and both request orders (enumeration's five fields, `frontmostStandardWindow`'s three). Assert defaults and that malformed entries never crash.
- **Read-back decision.** `szDiff == NO` returns skip and `szDiff == YES` returns read, including when `AXValueCreate` or the write would fail. Assert the previous `shouldWritePositionFromEffectiveOrigin:clampedOrigin:sizeChanged:` cases still pass.
- **PID grouping and ordering.** For PIDs `[A, A, B, A, C, C]`, assert maximal contiguous runs `[0-1], [2], [3], [4-5]`, that A's runs stay on one lane in index order, every index occurs exactly once, and the raise sequence is the original indices in reverse.
- **Read budget and abandonment.** Predicate: allowed before the deadline when not abandoned; refused at or after the deadline; refused when abandoned. With the lock-protected collector and simulated finishers (no AX calls): a slot completed before the join is included; a timeout sets abandoned and returns the completed prefix in application order; a finisher arriving after it cannot add a slot or change the returned array; a late finisher cannot change even the contents of an already-returned array.
- **Call-count check.** Follow the previous round's counting approach: an instrumented build counting `AXUIElementCopyAttributeValue`, `AXUIElementCopyMultipleAttributeValues`, `AXUIElementSetAttributeValue` and `AXUIElementPerformAction` calls, plus written frames and overlapping PIDs. On a permissioned desktop, assert 1 + W batch calls where the old build made 1 + 5W; 0 size read-backs for a move-only set and one per resized window; one `AXEnhancedUserInterface` read per active non-own lane and two extra attribute writes only when it was true; and the unchanged raise sequence. This machine cannot execute that check: `--check-permissions` reports `TCC Process Trusted: NO`.
- **Manual smoke on a permissioned desktop.** Cascade a desktop including a Chromium/Electron application; compare applied frames with the plan and the previous build, confirm `AXEnhancedUserInterface` is true again afterwards, and record call counts rather than timings.
- **Existing checks.** `make test`; the existing live enumeration determinism test (which skips without Accessibility); and the binary-equivalence checks from the earlier spec.

## Risks

- Accessibility thread-safety is not documented. Reads were already fanned out per application; this round adds writes from worker threads. The safeguards are one lane per PID and own-process inline execution. If concurrent writes show crashes or hangs, roll back design 4 alone.
- The 0.5 s budget can drop a slow-but-alive application's remaining windows for one press. Those windows stay where they are and are picked up on the next press. This is the accepted partial-snapshot trade.
- An abandoned task can outlive the press by the remainder of its in-flight AX call (up to the 1.0 s messaging timeout); repeated presses against a permanently wedged application can stack such tasks on the global pool. No persistent state is involved.
- Applications that do not implement the multiple-attribute call pay one failed batch before the fallback, and their fallback can be cut short by the budget. This is the price of the batching path on those applications.
- `AXEnhancedUserInterface` is not a public constant and may be unavailable or ignored. The guard adds one read per non-own lane with writes, and two writes only when it was true; if the attribute is false everywhere this is new overhead. The attribute is also temporarily visible as false to other accessibility clients. A failed restore can leave it false. The latency benefit itself is unmeasured in Cascade.
- No write-side tail bound is added: the slowest application lane still gates the join and the restack.
- The parser treats malformed fields as missing rather than guessing. A malformed `minimized` value therefore means "not minimized", as a failed individual read does today; a malformed subrole or size excludes the window.

## Rollout and rollback

No preference, persisted format, migration or default changes. The change is local to `WindowEngine.m` and the new helper unit.

Roll out in the design's order, each with its tests: batched reads, budget and bounded join, read-back skip, per-PID write lanes, then the EnhancedUI guard. On a permissioned desktop, run the counting build and the Chromium/Electron smoke before release. This round's automated evidence is the permission-free unit suite and `make test`.

Rollback is a revert of the change, or of the implicated design block; nothing has to be cleaned up afterwards because no window attribute other than EnhancedUI is modified, and that one is restored when the guard exits. The blocks are separable: the batch helper can be bypassed by restoring the five reads; the budget and join are two constants and one wait; the read-back is one condition; the PID lanes are the loop wrapper; the EnhancedUI guard is one wrapper around a lane's writes. Reverting design 4 alone restores the serial write loop while keeping the other four changes.
