---
date: 2026-12-19
title: Authoritative Window-Owner PID Resolution Specification
---

# Authoritative Window-Owner PID Resolution Specification

## Problem and Goal

Cascade created every accessibility application element and watcher observer from
`NSRunningApplication.processIdentifier`. After Discord updated itself to `app-0.0.429`, its
`NSRunningApplication` record still reported the correct name, bundle identifier, bundle path,
regular activation policy and `finishedLaunching = YES`, but `processIdentifier` returned `-1`.
`CGWindowListCopyWindowInfo` simultaneously reported the real on-screen Discord window under
PID `46111`, and accessibility at that PID returned a normal `AXStandardWindow` titled
`Friends - Discord`.

The negative PID made every lookup fail with an invalid accessibility element. Discord was therefore
absent from `--list` and left untouched by every cascade, dock and zoom operation. The watcher could not
create an observer for the same reason. A valid window from a supported, standard application looked
unsupported because Cascade trusted a stale process identity.

The goal is to resolve PID `-1` and other invalid announced PIDs to the real on-screen window-owner PID,
without changing the window set or order for applications whose announced PID is valid.
See the [stale LaunchServices PID failure story](../stories/01a28c91ccb07d3f-stale-pid-discord-window-omission.md)
for the live evidence and corrective-action record.

## Scope

In scope:

- Standard-window enumeration in `CascadeEngine`.
- Frontmost-window lookup used by dock and focus zoom.
- Accessibility observer attachment and refresh in `WindowWatcher`.

Out of scope:

- Replacing accessibility attributes with `CGWindowListCopyWindowInfo` window data. CG data is used only
  to identify the owner PID; `AXStandardWindow`, title, position and size still come from accessibility.
- Ignore-list and preferred-order UI, which match applications by name and do not address them by PID.
- LaunchServices internals that cause `processIdentifier` to be stale.

## Design

### Diagram: Authoritative PID resolution

![Authoritative PID resolution](./diagrams/01a28c91ccb071f0/pid-resolution.svg)

This diagram shows how a stale `NSRunningApplication` PID is replaced with the on-screen window owner's
PID before any accessibility call. Read it when changing application enumeration, frontmost-window lookup
or observer attachment.

- Main entities: `NSWorkspace` supplies application metadata and filters; `CGWindowListCopyWindowInfo`
  supplies on-screen layer-0 owner PIDs in z-order; `CascadeEngine` resolves and deduplicates those
  identities; accessibility receives only the resolved PID.
- Flow: 1. Read regular running applications. 2. Keep a positive announced PID as-is. 3. For an invalid
  PID, read the layer-0 window owners and their `NSRunningApplication` metadata. 4. Match by bundle
  identifier and bundle path, with exact-name matching only as a fallback. 5. Reject non-regular owners.
  6. Call accessibility with the owner PID and include the returned standard windows.
- Failure/edge paths: no on-screen owner record leaves the application unresolved for that pass; a bundle
  path mismatch is not accepted; duplicate resolved PIDs are scheduled once. The watcher retries
  resolution when its debounce fires so an app whose window appears after launch is still attached.
- References: [WindowEngine.m](../../src/WindowEngine.m), [WindowWatcher.m](../../src/WindowWatcher.m),
  [test_engine.m](../../tests/test_engine.m).

### Resolution rules

1. Build owner records in the existing CGWindow front-to-back order. Include only layer-0 on-screen
   windows. Enrich each owner PID with `runningApplicationWithProcessIdentifier:`, preserving its
   localized name, bundle identifier, bundle path and activation policy.
2. A positive `processIdentifier` on an `NSRunningApplication` remains the fast path and is unchanged.
   Only non-positive announced PIDs use owner matching.
3. A candidate must have regular activation policy. If both sides have a bundle identifier, they must be
   equal; if both have a bundle path, they must also be equal. A path mismatch is rejected even when the
   bundle identifier matches. When bundle metadata is absent, an exact case-insensitive name match is the
   fallback.
4. Take the first matching record in CGWindow z-order. Deduplicate resolved PIDs so two LaunchServices
   records for one process cannot schedule the same accessibility lookup twice.
5. Apply the resolved PID everywhere Cascade targets a process: `collectStandardWindowsWithOnly:exclude:`,
   `frontmostStandardWindow`, and `WindowWatcher` observer creation. Never pass a non-positive PID to
   `AXUIElementCreateApplication`, `AXObserverCreate` or lookup keys.

## Acceptance Criteria

1. A regular running application whose `NSRunningApplication.processIdentifier` is `-1`, but whose
   on-screen layer-0 CGWindow owner PID is valid, has its accessibility windows enumerated and included in
   cascade layouts.
2. The Discord live case (standard `Friends - Discord` window, real owner PID) is returned by
   `collectStandardWindowsWithOnly:@[@"Discord"] exclude:nil`.
3. Applications with a valid announced PID follow the existing path and produce the same order and
   z-ranks as before.
4. Bundle-path mismatches and non-regular owner processes are rejected by the resolver.
5. The watcher attaches with the resolved PID, and `frontmostStandardWindow` uses it for dock and zoom.
6. Focused unit tests and the full existing test suite pass.

## Test Plan

- Add no-accessibility unit tests for stale-PID resolution: valid PID fast path, Discord-shaped bundle
  match, bundle-path mismatch rejection, exact-name fallback, and non-regular owner rejection.
- Rerun the signed local accessibility probe against the live Discord window before and after the change:
  pre-fix `collectStandardWindowsWithOnly:@[@"Discord"]` is empty while a CG layer-0 Discord window exists;
  post-fix it returns the same title and owner PID that `CGWindowListCopyWindowInfo` reports.
- Run `make test` and verify the existing enumeration determinism, ordering and layout suites are green.

## Risks

- Two instances of the same application bundle and path cannot be distinguished by metadata alone; the
  topmost window owner wins for an invalid announced PID. Valid-PID instances remain independently
  addressable.
- An invalid-PID application with no visible layer-0 window cannot be resolved until a window appears.
  Cascade retries on the next enumeration; the watcher also reconciles observers when launch events
  debounce.
- CGWindow owner PIDs are the authority for targeting. If macOS reported an owner PID that cannot accept
  accessibility requests, the existing AX timeout/error handling skips that application for the pass.
