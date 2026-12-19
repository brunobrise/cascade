# Cascade

<p align="center">
  <img src="resources/brand/brand-primary.svg" width="128" height="128" alt="Cascade Icon" />
</p>

<p align="center">
  <a href="https://apple.com/macos"><img src="https://img.shields.io/badge/platform-macOS%2011.0%2B-blue.svg" alt="macOS" /></a>
  <a href="https://opensource.org/licenses/MIT"><img src="https://img.shields.io/badge/License-MIT-yellow.svg" alt="License: MIT" /></a>
  <a href="VERSION"><img src="https://img.shields.io/badge/version-0.29.4-brightgreen.svg" alt="Version" /></a>
</p>

Native macOS window manager that maximizes application window size while guaranteeing every window remains clickable with the mouse pointer at all times.

## Features

- **Maximizes Window Area:** Applications occupy 75% to 98% of your display—no rigid tiling or tiny split panes.
- **Three Geometric Layout Styles:**
  - **Fractal (Golden Ratio):** Recursive space subdivision along a golden spiral ($\phi \approx 0.618$) with manual window position memory and resolution-independent persistence.
  - **Quad-Edge (Perimeter):** Cycles windows along Top, Right, Bottom, and Left screen borders for maximum screen coverage (94%+ display area) and full-edge click strips.
  - **Diagonal Cascade:** Staggers windows diagonally with guaranteed unoccluded top-right and bottom-left click tabs.
- **Fractal Area Selection Zoom:** Drag-select any region of the screen (`⌥⌘Z`) to zoom in on a subset of windows, scaling them proportionally to fill the workspace, with instant toggle restore.
- **Recursive Edge Docking:** Dock the active window to half the screen (`left`, `right`, `top`, `bottom`) while recursively cascading and nesting remaining windows in residual space.
- **Resolution-Independent Focus Zoom:** Instant toggle (`⌥⌘Space` or `--zoom`) between macro fractal overview and 100% native monitor resolution for deep work with zero latency.
- **Ultrawide & Multi-Monitor Splits:** Partition displays or split ultrawide monitors into 1, 2, 3, or 4 virtual columns with independent cascades and automatic window rebalancing.
- **Flexible Window Ordering:** Most Recently Used (MRU), Spatial (left-to-right), Alphabetical, or custom Preferred Application Order, with guaranteed contiguous application grouping across all modes.
- **Application Ignore List:** Exclude background utilities, menu bar apps, or specific tools from layouts.
- **Reliable Window Discovery:** Resolves stale application process identities from on-screen window owners and excludes menu-only host surfaces from enumeration and watcher events, so self-updated Electron apps such as Discord remain part of layouts while Telegram context menus do not.
- **Fast, Bounded Accessibility Pipeline:** Reads each window's accessibility snapshot in one batched public AX call instead of five, bounds enumeration tails with a per-application read budget and a bounded collector join, skips redundant size read-backs, overlaps frame writes across independent applications (serial within each app), and guards Chromium/Electron writes by temporarily clearing `AXEnhancedUserInterface` only when it was already set.
- **Menu Bar App & CLI:** Native macOS status bar item with global hotkeys (`⌥⌘C`, `⌥⌘Space`), native Settings panel, and scriptable CLI (`cascade`).
- **Persistent Code-Signing:** Zero permission invalidation across rebuilds via persistent local keychain certificates.
- **Seamless 1-Click Updates:** In-app atomic update installation with pre-flight DMG verification and automatic TCC code-signing preservation.

## Quick Start

### 1. One-Line Install (Apple Silicon & Intel)

```bash
curl -fsSL https://raw.githubusercontent.com/brunobrise/cascade/main/install.sh | bash
```
*Automatically detects CPU architecture, downloads the matching pre-built release, and installs both `cascade` CLI and `Cascade.app`.*

### 2. Download Pre-built Installers (.dmg)

Download native drag-and-drop installers and standalone CLI binaries from [GitHub Releases](https://github.com/brunobrise/cascade/releases/latest):
- **Universal Installer (.dmg):** Works natively on all modern Macs (Apple Silicon & Intel)
- **Architecture-Specific (.dmg & .tar.gz):** `arm64` (M1–M4) and `x86_64` (Intel)

### 3. Build from Source

Requires macOS 11.0+ and Xcode Command Line Tools (`xcode-select --install`).

```bash
make cert       # Provision persistent self-signed certificate (one-time setup)
make install    # Build and install CLI (~/.local/bin) and App (~/Applications)
make dist       # Build all dual-arch binaries, DMGs, and release packages
```

Launch the menu bar app: `open -a ~/Applications/Cascade.app` (or `make run`).

## Usage

### Menu Bar & Shortcut

- **Cascade Windows:** Press `Option + Command + C` (`⌥⌘C`) to cascade the monitor under your mouse cursor.
- **Focus Zoom:** Press `Option + Command + Space` (`⌥⌘Space`) to toggle between fractal overview and 100% full-screen focus.
- **Area Selection Zoom:** Press `Option + Command + Z` (`⌥⌘Z`) to drag a marquee selection over windows to zoom in on them; press again to restore.
- **Menu Bar Icon:** Click to cascade current display, cascade all displays, toggle **Focus Zoom**, select **Area Zoom**, save/reset **Fractal Positions**, dock active window (**Dock Left / Right / Top / Bottom**), toggle **Auto-Rearrange**, or open **Settings** (`⌘,`).
- **Settings Modal:** Configure Layout Style (**Diagonal / Quad-Edge / Fractal**), Window Order, Column Splits, Margin (Delta), Ignore List, Launch at Login, and Software Updates.

### Command-Line Interface (`cascade`)

| Task | Command |
| :--- | :--- |
| **Apply layout** | `cascade --apply` *(add `--plan` for dry run)* |
| **Fractal layout** | `cascade --layout fractal --apply` *(manual golden-spiral partitioning, max depth 4)* |
| **Save positions** | `cascade --save-positions` *(remember current window positions in Fractal mode)* |
| **Reset positions** | `cascade --reset-positions` *(restore default algorithmic fractal layout)* |
| **Area zoom** | `cascade --zoom-area 100,100,1200,800` *(zoom in on windows in area)* |
| **Reset zoom** | `cascade --zoom-reset` *(restore pre-zoom window layout)* |
| **Layout style** | `cascade --layout quad-edge --apply` *(or `diagonal`, `fractal`)* |
| **Edge docking** | `cascade --dock left --apply` *(tiles active window cleanly to edge half, leaving other windows untouched)* |
| **Focus zoom** | `cascade --zoom` *(toggle 100% monitor resolution on active window)* |
| **Display targeting** | `cascade --screen all --apply` *(or `--screen active`, `--screen "Display Name"`)* |
| **Ultrawide splits** | `cascade --split 3 --apply` *(splits screen into 3 virtual columns)* |
| **Window order** | `cascade --order preferred --apply` *(or `mru`, `spatial`, `alpha`)* |
| **Application filter** | `cascade --only "Cursor,Google Chrome" --apply` |
| **Ignore list** | `cascade --set-ignore "Slack,Spotify"` *(or `--get-ignore`)* |
| **Watch mode** | `cascade --watch` *(continuous auto-rearrange on window open/close)* |
| **Check for updates** | `cascade --check-update` |
| **Save defaults** | `cascade --set-layout fractal && cascade --set-split 2` |
| **View preferences** | `cascade --get-preferences` |

*Run `cascade --help` for the full list of options, or `make help` for developer build targets.*

## Documentation

For technical specifications, architectural proofs, and project stories:

- [Documentation Index](docs/index.md) — Comprehensive index of all 20+ feature stories and specs.
- [Window Cascade Engine Spec](docs/specs/01a0f7ec7c122619-window-cascade-engine.md) — Mathematical proofs and geometry invariants.
- [Multi-Screen & Splits Spec](docs/specs/ab844179246d4c2d-multi-screen-support.md) — Display partitioning and coordinate spaces.
- [Persistent Code Signing Spec](docs/specs/01a0fc7ed70771c2-persistent-code-signing-and-tcc.md) — TCC and Designated Requirement anchoring.
- [Brand & Identity Spec](docs/specs/01a0fc49a5197278-minimalist-identity-and-icon-system.md) — Vector identity and [interactive showcase](resources/brand/brand-preview.html).

## License

MIT License. See [LICENSE](LICENSE) for details.
