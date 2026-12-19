---
date: 2026-12-19
type: failure
status: validated
related_specs:
  - ../specs/01a28c91ccb071f0-authoritative-window-owner-pid.md
evidence_links:
  - ../specs/01a28c91ccb071f0-authoritative-window-owner-pid.md
  - ../../src/WindowEngine.m
  - ../../src/WindowWatcher.m
  - ../../tests/test_engine.m
---

# Stale LaunchServices PID Dropped Updated Discord Windows

## Summary and impact

A user reported that the Discord window was not supported. Cascade did not crash or log an error: it
silently omitted Discord from every cascade. The window was a normal, resizable, on-screen
`AXStandardWindow`, and Discord had regular activation policy.

The cause was not Discord window compatibility. After Discord's self-update to `app-0.0.429`, the running
`NSRunningApplication` record reported `processIdentifier = -1` while its name, bundle identifier, bundle
path and `finishedLaunching` flag remained valid. Cascade passed that `-1` to
`AXUIElementCreateApplication` and `AXObserverCreate`, so accessibility rejected every lookup and the
watcher never observed Discord. This affected any application whose LaunchServices process identity goes
stale after a self-update, not only Discord.

## Evidence

Live probe on 2026-12-19 with Accessibility granted to the signed probe:

| Observation | Value |
| --- | --- |
| `CGWindowListCopyWindowInfo` layer-0 owner | Discord, PID `46111`, 1512 x 949 at (465, 234) |
| `NSRunningApplication` matching `com.hnc.Discord` | name Discord, bundle `com.hnc.Discord`, path `.../app-0.0.429/Discord.app`, regular policy, `finishedLaunching = YES`, `processIdentifier = -1` |
| Accessibility at the real owner PID `46111` | `AXStandardWindow`, title `Friends - Discord`, frame `{465, 234, 1512, 949}` |
| `collectStandardWindowsWithOnly:nil exclude:nil` before fix | 18 windows; no Discord |
| `collectStandardWindowsWithOnly:@[@"Discord"] exclude:nil` before fix | empty |
| Same calls after fix | 19 windows; `Discord (46111) :: Friends - Discord` |
| Watcher after fix | observer dictionary contains PID `46111` |

The signed probe using the pre-fix `WindowEngine.o` produced the failing count and empty Discord result.
The same probe linked against the fixed object produced the Discord window. `make test` passed, including
the new resolver tests; the existing Accessibility-gated determinism test skipped because the terminal
test process is not Accessibility-trusted.

## Root cause

`NSRunningApplication.processIdentifier` was treated as the authoritative process identity at every
accessibility boundary. LaunchServices can retain the running application's metadata while reporting an
invalid PID after an Electron/Squirrel update. `CGWindowListCopyWindowInfo`, in contrast, still had the
actual owner PID for the layer-0 window. The code never consulted it.

The blank result was indistinguishable from "application unsupported", which is why the symptom surfaced
as a compatibility report rather than an error.

## What helped

Checking the raw layers separately made the mismatch visible in minutes: CG windows, accessibility at
the owner PID, and the `NSRunningApplication` record disagreed only on PID. This ruled out an
`AXStandardWindow` filter, ignore-list entry, permission failure and unsupported application before any
edit.

## Corrective actions

| Action | Owner | Status |
| --- | --- | --- |
| Build `CascadeWindowOwner` records from layer-0 CGWindow owners and resolve invalid announced PIDs by bundle identifier, bundle path and exact-name fallback | Cascade maintainers | Implemented |
| Use the resolved PID in window enumeration, frontmost-window lookup and watcher observer attachment | Cascade maintainers | Implemented |
| Add regression tests for the valid fast path, Discord-shaped match, bundle-path mismatch, name fallback, non-regular rejection and z-order precedence | Cascade maintainers | Implemented, passing |
| Document the resolution contract and live before/after evidence | Cascade maintainers | Implemented |
| Re-run the signed live probe after the next Discord update and confirm `collectStandardWindowsWithOnly:@[@"Discord"]` still returns the window | Cascade maintainers | Follow-up due after Discord's next self-update |

## Prevention guidance

- Never pass `NSRunningApplication.processIdentifier` to an accessibility API without first checking
  that it is positive. When it is not, resolve from `CGWindowListCopyWindowInfo` layer-0 owner PIDs.
- Keep `NSRunningApplication` for metadata and ignore/preferred filters, not as the sole process identity.
- Re-run the live probe after Electron/Squirrel self-updates. If a normal window is missing from
  `--list`, compare CG owner PID, AX at that PID and `NSRunningApplication.processIdentifier` before
  changing subrole filters.

## Follow-up validation

`testStaleProcessIdentifierResolution` in `tests/test_engine.m` asserts the resolver rules without
Accessibility permission. The live probe confirmed the real Discord window appears with PID `46111` and
its original title after the fix. The next Discord auto-update is the remaining field check.

## Timeline

- 2026-12-19 05:28: Issue received ("Discord window is no supported").
- 2026-12-19 05:29: Live probes identified `processIdentifier = -1` with CG owner PID `46111`.
- 2026-12-19 05:32: Fixed signed probe returned `Friends - Discord`; watcher attached to `46111`.
- 2026-12-19 05:33: Full test suite passed.
