---
date: 2026-12-19
type: failure
status: validated
related_specs:
  - ../specs/01a2903ba2b97c7d-exclude-menu-host-windows.md
evidence_links:
  - ../specs/01a2903ba2b97c7d-exclude-menu-host-windows.md
  - ../../src/WindowEngine.m
  - ../../src/WindowAccessibility.m
  - ../../tests/test_engine.m
---

# Telegram Context Menu Host Was Treated as a Standard Window

## Summary and impact

A user reported that a contextual menu on Telegram was detected as a window. The menu was not a regular
content window, but it was returned by Telegram's `kAXWindowsAttribute` as a second standard window. With
Cascade's auto-rearrange enabled, the menu creation event also scheduled a watcher pass, and the blank
menu host joined the window plan. A live probe showed the resulting list contained two Telegram windows
instead of one.

## Evidence

Live accessibility snapshot while the Telegram chat context menu was open on 2026-12-19:

| Observation | Value |
| --- | --- |
| Raw Telegram accessibility windows | 2 |
| Menu-host window | `AXWindow`, `AXSubrole = AXStandardWindow`, title `""`, frame `{1392, 1513, 1512, 982}`, one child with role `AXMenu` |
| Real Telegram window | `AXWindow`, `AXStandardWindow`, title `Telegram @ Soona`, frame `{1392, 1513, 1472, 909}`, 22 direct children including `AXList`, `AXTextArea` and controls |
| Pre-fix `collectStandardWindowsWithOnly:@[@"Telegram"]` | 2 windows: blank menu host at zRank 1000 and `Telegram @ Soona` at zRank 1001 |
| Post-fix `collectStandardWindowsWithOnly:@[@"Telegram"]` | 1 window: `Telegram @ Soona` |
| Post-fix raw `kAXWindowsAttribute` at the same moment | still 2 windows; the menu host still has one `AXMenu` child |

A separate watcher probe confirmed the accessibility notification source: `AXWindowCreated` was delivered
with `role = AXWindow`, `subrole = AXStandardWindow`, empty title and an application parent. The blank
host was therefore a real AXWindow from the watcher's perspective, not merely a menu element.

## Root cause

Telegram gives its contextual-menu host window the same `AXStandardWindow` subrole as its content window,
with a blank title but a full-size frame. Cascade's only selection criteria were subrole, minimized, and
size above 100 x 100, so the host passed. The title and children were not part of the decision.

## What helped

Dumping the raw `kAXWindowsAttribute` entries around the open menu made the distinguishing feature
obvious: a standard-looking window whose entire child list was one `AXMenu`. The live repro could be
repeated deterministically by opening a chat context menu and then running a signed Accessibility-trusted
probe.

## Corrective actions

| Action | Owner | Status |
| --- | --- | --- |
| Add a menu-host exclusion after the existing snapshot qualification: for untitled qualifying windows, exclude only when the non-empty direct child list contains only `AXMenu` roles | Cascade maintainers | Implemented |
| Respect the existing collector budget before every added child/role read; preserve inclusion on missing or failed reads | Cascade maintainers | Implemented |
| Add `testMenuHostWindowExclusion` and pure qualification/child-role helpers | Cascade maintainers | Implemented, passing |
| Record the evidence and design contract | Cascade maintainers | Implemented |
| Re-run the live Telegram context-menu probe after the next accessibility/Telegram window-shape change | Cascade maintainers | Follow-up due after a Telegram update |

## Prevention guidance

- Do not infer that an `AXWindow` is a content window from `AXSubrole = AXStandardWindow` alone. Inspect
  its title and, for untitled candidates, its direct children before admitting it to a layout.
- Keep app-specific names out of the selection rule. The reusable signal here is a menu-only child set.
- Validate a window-shape fix with raw `kAXWindowsAttribute` and the filtered enumeration at the same
  moment; the raw list should still contain the discarded surface.

## Follow-up validation

`testMenuHostWindowExclusion` covers the menu host, ordinary titled window, minimized window, mixed
children, duplicate menu children and invalid role values. The live signed probe returned one Telegram
window after the change while raw accessibility still listed the two windows. Full-suite status is green.

## Timeline

- 2026-12-19 22:32: Issue received: "Contextual menu on Telegram is detected as a window!"
- 2026-12-19 22:34: Raw AX probe captured the blank `AXStandardWindow` with one `AXMenu` child.
- 2026-12-19 22:35: Pre-fix enumeration reproduced two Telegram windows.
- 2026-12-19 22:36: Fixed signed probe returned one window and the test suite passed.
