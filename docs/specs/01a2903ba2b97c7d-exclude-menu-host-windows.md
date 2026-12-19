---
date: 2026-12-19
title: Exclude Menu-Host Windows from Enumeration and Watcher Events Specification
---

# Exclude Menu-Host Windows from Enumeration and Watcher Events Specification

## Problem and Goal

Telegram creates a separate accessibility window while its contextual menu is open. That surface reports
`AXRole = AXWindow`, `AXSubrole = AXStandardWindow`, `AXTitle = ""`, a normal large frame
(1512 x 982 in the live case), and one child with `AXRole = AXMenu`. It therefore passed Cascade's
standard-window filter (`AXStandardWindow`, not minimized, width and height above 100) and was treated as
a second Telegram window. A live probe before the first fix returned two Telegram windows: the blank menu
host with zRank 1000 and the real `Telegram @ Soona` window with zRank 1001.

Excluding that window from enumeration was necessary but not sufficient. The watcher still registers
`kAXWindowCreatedNotification` on the application element, and the notification element for this menu
host was the host window itself (`AXWindow`, `AXStandardWindow`, blank title). Its debounce therefore
still called `windowWatcherDidDetectChange`, which recalculated layout. When the menu closed, 11
`kAXUIElementDestroyedNotification` events arrived with invalid elements and also re-armed the debounce.
In the installed v0.29.4 build, opening the menu still changed the Telegram window frame from
`{1786, 70, 1546, 1330}` to `{1392, 1473, 1512, 949}`, even though the filtered enumeration now returned
only one window.

The goal is to exclude menu-host surfaces from the window set and ignore their watcher lifecycle
notifications, without suppressing ordinary window creation or destruction.

See the [Telegram menu-host failure story](../stories/01a2903ba2b9725e-telegram-menu-host-window.md) for
the captured live evidence.

## Scope

In scope:

- The standard-window qualification in `windowsForProcess:appName:zRanks:collector:deadline:`.
- Watcher notification handling in `WindowWatcher`.
- Accessibility classification helpers in `src/WindowAccessibility.{h,m}`.
- Regression tests for the menu-host enumeration decision and a live watcher probe for notification
  suppression.

Out of scope:

- Changing the system menu implementation or requiring Telegram-specific app-name rules.
- Changing ordinary window ordering, z-ranks or target-frame arithmetic.
- Suppressing real window creation, move, resize, minimize, restore or destruction notifications.

## Design

### Diagram: Menu-host window qualification

![Menu-host window qualification](./diagrams/01a2903ba2b97c7d/menu-host-exclusion.svg)

This diagram shows where menu-host classification sits after the snapshot and before a window joins the
cascade set. Read it when changing window selection or adding another accessibility attribute probe.

- Main entities: `CascadeWindowSnapshot` holds the five batched window fields; the window element supplies
  its direct children; `CascadeChildRolesAreMenuOnly` decides whether that child set is a menu host.
- Flow: 1. Take the existing standard-window snapshot. 2. Keep the existing qualification rules.
  3. Only for an untitled qualifying window, read `kAXChildrenAttribute`. 4. Read each child's
  `kAXRoleAttribute` under the same collector budget. 5. Exclude the window only when there is at least
  one child and every child is `AXMenu`.
- Failure/edge paths: a missing child attribute, a failed role read, a non-string role, or an exhausted
  read budget means "not classified as a menu host", so the existing qualification result is preserved.
  Mixed children (`AXMenu` plus anything else) are not excluded.
- References: [WindowEngine.m](../../src/WindowEngine.m), [WindowAccessibility.m](../../src/WindowAccessibility.m),
  [test_engine.m](../../tests/test_engine.m).

### Qualification sequence

1. The existing five-field snapshot is still taken with one
   `AXUIElementCopyMultipleAttributeValues` call. `CascadeWindowSnapshotQualifiesForCascade(snapshot, NO)`
   exactly preserves the old predicate: `AXStandardWindow`, not minimized, width and height greater than
   100.
2. A non-qualifying window stops there. A qualifying window with a non-empty title also stops and is
   included; titled windows do not pay the extra child probe.
3. For an untitled qualifying window, read `kAXChildrenAttribute`. If there are no children, skip the
   child-role reads and include the window. Before every extra accessibility call, check the same
   `CascadeAccessibilityCollector` deadline predicate used by the other enumeration reads.
4. Read the `AXRole` of each direct child. If the non-empty child list consists solely of `AXMenu`
   roles, call `CascadeWindowSnapshotQualifiesForCascade(snapshot, YES)` and exclude the window.
   Otherwise include it.
5. A menu host is only an exclusion; it never changes `winIdx`, `zRank` assignment for the remaining
   windows, app grouping, or layout arithmetic.

The pure parts are unit-tested without Accessibility:

- `CascadeChildRolesAreMenuOnly` requires a non-empty array of string roles that are all `AXMenu`.
- `CascadeWindowSnapshotQualifiesForCascade(snapshot, isMenuHost)` returns NO for a menu host and
  otherwise applies the unchanged standard-window predicate.

### Diagram: Menu-host watcher notification filter

![Menu-host watcher notification filter](./diagrams/01a2903ba2b97c7d/menu-host-watcher-filter.svg)

This diagram follows an accessibility notification from the observer callback through the menu-host
filter. Read it before changing watcher debounce or lifecycle handling.

- Main entities: the AX observer callback (dispatched to the main queue) delivers a notification name,
  retained element and pid; `CascadeElementIsMenuHostWindow` classifies the element;
  `CascadeApplicationHasMenuHostWindow` checks the pid's current windows on destruction; the watcher
  remembers active menu-host pids and a short post-close destroyed-event cooldown.
- Flow: 1. `AXWindowCreated` delivers the menu-host window; the helper recognizes an untitled
  `AXStandardWindow` with only `AXMenu` children. 2. The watcher records the pid and drops the
  notification without arming the debounce. 3. While that pid is active, other window notifications whose
  element is the menu host are dropped as well. 4. `AXUIElementDestroyed` resolves the pid even for an
  invalid element; if the application still has a menu host, it is dropped. 5. When the host is gone, the
  active state is cleared, a 0.5 s destroyed-event cooldown starts, and the closing event is dropped.
- Failure/edge paths: a failed element classification leaves the existing schedule behavior intact.
  Ordinary window events from the real window still arm the debounce. State is read and written only on
  the main queue and is cleared by `stopWatching`.
- References: [WindowAccessibility.m](../../src/WindowAccessibility.m),
  [WindowWatcher.m](../../src/WindowWatcher.m), [test_watcher.m](../../tests/test_watcher.m).

### Watcher filtering sequence

1. `axObserverCallback` copies the notification name, retains the element and resolves its pid with
   `AXUIElementGetPid` before dispatching to the main queue. Destroyed elements may have no readable
   attributes, but their pid is still available.
2. On `kAXWindowCreatedNotification`, the watcher calls `CascadeElementIsMenuHostWindow` on the element.
   A menu host requires `AXRole = AXWindow`, `AXSubrole = AXStandardWindow`, an empty title, and a
   non-empty direct-child list containing only `AXMenu` roles. When true, the pid is recorded in
   `menuHostPIDs` and the notification is dropped; otherwise scheduling is unchanged.
3. While a pid is active in `menuHostPIDs`, window-event elements are classified before scheduling.
   Events whose element is the same menu host are dropped; events from a real window still schedule.
4. On `kAXUIElementDestroyedNotification`, an active pid is checked with
   `CascadeApplicationHasMenuHostWindow`. If the menu host remains, the event is dropped. If it is gone,
   the active state is removed, the pid receives a 0.5 s cooldown in `menuHostDestroyedIgnoreUntil`, and
   the current event is dropped.
5. Other destroyed notifications for that pid within the cooldown are dropped. After it expires the
   cooldown entry is removed and normal destroyed-window scheduling resumes. `stopWatching` clears both
   collections.
6. No app name is consulted. The decision uses only the accessibility window shape and its pid-bound
   lifecycle state.

## Acceptance Criteria

1. A standard window with a non-empty title, not minimized and larger than 100 x 100 remains eligible.
2. An untitled eligible window whose direct children are all `AXMenu` is excluded before it receives a
   z-rank and joins the cascade plan.
3. An untitled eligible window with non-menu or mixed children remains eligible.
4. Child reads never start at or after the per-application read deadline or after collector abandonment.
5. Read failures preserve the old inclusion result instead of guessing.
6. A creation notification whose element is a menu host, and its matching destroyed notifications while
   the menu is open or during the 0.5 s close cooldown, do not arm `scheduleDebouncedChange`.
   Notifications for ordinary windows still do.
7. Unit tests and the full existing suite pass, and the live Telegram probe returns one window titled
   `Telegram @ Soona` while raw accessibility still lists the menu host.
8. A live `WindowWatcher` probe receives zero delegate calls for opening and closing the Telegram context
   menu.

## Test Plan

- Add `testMenuHostWindowExclusion` in `tests/test_engine.m` for the menu snapshot, titled snapshot,
  minimized snapshot, empty/mixed/non-string child roles and nil snapshot.
- Add `testMenuHostDestroyedCooldown` in `tests/test_watcher.m` for the active-pid clear, the 0.5 s
  destroyed-event cooldown, and the unfiltered normal-notification path.
- Run the focused test and `make test`.
- Live verification with a signed Accessibility-trusted probe while Telegram's contextual menu is open:
  record raw `kAXWindowsAttribute` (two standard windows, one empty-title window with one `AXMenu` child)
  and the filtered `collectStandardWindowsWithOnly:@[@"Telegram"]` result (one titled main window).
- Run a signed `WindowWatcher` delegate probe across opening and closing the menu; verify its callback
  list remains empty. Before the filter, the same notification sequence called the delegate after the
  debounce.

## Risks

- The classification intentionally applies to the observed untitled menu-host shape. A menu-host window
  that carries a title, or wraps its menu in another AX role, is not classified by this rule and remains
  eligible. The rule is conservative to avoid dropping ordinary windows.
- An untitled real window whose entire direct child list is an `AXMenu` is indistinguishable from a
  menu host at this layer and would be excluded too; no such window was present in the live case.
- A genuine window-destroyed notification from the same app inside the 0.5 s cooldown after the menu
  closes is dropped. The cooldown is intentionally short and only follows a menu-host lifecycle.
- If the destroyed notifications for a menu host are not delivered, the active entry remains until the
  next destroyed notification for that pid, which is then dropped once while clearing the state.
- The extra child probe adds one or more accessibility calls only for untitled qualifying windows. The
  shared read budget and deadline gate still bound those calls.
