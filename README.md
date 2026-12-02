<div align="center">

# OrbitStage

**A spatial, Stage-Manager-inspired native window manager for macOS.**

Keep your active window freely resizable in the center while every other open window orbits around it as live, fixed-slot thumbnails.

[Live Interactive Demo](https://juocode.github.io/OrbitStage/) · [中文文档](./README.zh-CN.md) · [Report Bug](https://github.com/JuoCode/OrbitStage/issues/new?template=bug_report.md) · [Request Feature](https://github.com/JuoCode/OrbitStage/issues/new?template=feature_request.md)

[![macOS 14+](https://img.shields.io/badge/macOS-14.0%2B-000000?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Swift 5.10+](https://img.shields.io/badge/Swift-5.10%2B-F05138?logo=swift&logoColor=white)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](./LICENSE)
[![CI](https://github.com/JuoCode/OrbitStage/actions/workflows/ci.yml/badge.svg)](https://github.com/JuoCode/OrbitStage/actions/workflows/ci.yml)

</div>

---

## Why OrbitStage?

Apple's built-in Stage Manager stacks windows along a single left strip and shifts them around unpredictably. **OrbitStage** reimagines the stage around your active window:

- **Center Focus, Zero Clutter** — Your active window stays dead-center and freely resizable. Other apps are automatically hidden until you click their orbiting thumbnail.
- **Permanent Non-Swapping Slots** — Every window keeps its own fixed home slot on the left, right, top, or bottom edge. Clicking a window into the center reserves its slot so it always returns to the exact same place—never swapping positions with another window.
- **Drag to Reorder & Move Across Edges** — Grab any thumbnail to reorder vertically or drag it from left to right (or top/bottom) with smooth, damped glide animations.
- **Smart Outward Yield** — Expand your center window and nearby thumbnails smoothly glide outward to stay out of your way, leaving a subtle edge peek that slides back on hover.
- **Live Dock Notification Badges** — Mirrors unread counts and red dots (`AXStatusLabel`) from the macOS Dock directly onto the top-right corner of each thumbnail, with a gentle pulse when new messages arrive.
- **Co-Stage Side by Side (`⇧ + Click`)** — Hold `Shift` and click any thumbnail to pair it side-by-side with your active window.
- **Spring-Loaded Drag & Drop** — Drag files, images, or text over any thumbnail for `0.4s` to surface and center that window mid-drag.
- **Zen Mode (`⌥⌘Z`)** — Instantly fade out all orbiting thumbnails for distraction-free writing or private screen sharing.
- **Smart Filtering & Whitelists** — Filters out phantom Qt/Electron helper windows, automatically ignores floating utilities (Shottr, CleanShot X, Snipaste, Raycast, Alfred, PiP), and lets you pin always-visible apps or remember per-app center sizes.

---

## Keyboard Shortcuts & Gestures

| Shortcut / Gesture | Action |
| --- | --- |
| `⌥⌘O` | Toggle OrbitStage On / Off |
| `⌥⌘Z` | Toggle Zen Mode (hide/show orbiting thumbnails) |
| `⌃⌥ + ← / → / ↑ / ↓` | Switch to the window on the left / right / top / bottom edge |
| `⇧ + Click` thumbnail | Co-Stage side-by-side with the active window |
| Drag thumbnail | Reorder vertically or move across left / right / top / bottom edges |
| Drag file over thumbnail (`0.4s`) | Spring-load and surface the target window |
| Right-click thumbnail | Switch, Co-Stage, Pin Always Visible, Ignore App, or Close Window |

---

## Build & Install

### Requirements
- macOS 14.0 (Sonoma) or later
- Xcode / Swift 5.10+

### Quick Start

```bash
git clone https://github.com/JuoCode/OrbitStage.git
cd OrbitStage
./build_app.sh
open /Applications/OrbitStage.app
```

> **Code Signing Note:** `build_app.sh` automatically signs with your first local `Apple Development` certificate (preserving macOS Privacy permissions across rebuilds), or falls back to ad-hoc signing if none is found. You can override the identity with `ORBITSTAGE_SIGN_IDENTITY`.

### Required macOS Permissions

Because OrbitStage manages windows across applications and renders live previews, it runs outside the App Sandbox and requires two standard macOS Privacy permissions (guided directly from the menu bar popover):

1. **Accessibility** — Center windows, track real-time resize/move, filter standard windows, close windows, and read Dock badges.
2. **Screen Recording** — Capture crisp Retina window thumbnails via `ScreenCaptureKit`.

No network requests are ever made. Everything stays 100% local on your Mac.

---

## Architecture

```text
Sources/OrbitStage/
├── OrbitStageApp.swift             # AppKit menu-bar application entry point
├── Localization/
│   └── L10n.swift                  # System-aware localization (English / Simplified Chinese)
├── Models/
│   └── WindowInfo.swift            # Window metadata & CoreGraphics <-> AppKit coordinate math
├── Layout/
│   └── OrbitLayoutEngine.swift     # Permanent slot allocation, outward push & drag reordering
├── Services/
│   ├── WindowDiscoveryService.swift # CGWindowList + AXStandardWindow filtering & utility ignore list
│   ├── WindowActionService.swift    # LaunchServices reopen, yieldActivation, centering & Co-Stage
│   ├── ThumbnailCaptureService.swift# ScreenCaptureKit high-DPI window snapshot cache
│   ├── DockBadgeService.swift       # Dock AXStatusLabel badge reader
│   ├── GlobalHotKeyManager.swift    # Carbon global hotkeys
│   ├── PermissionsManager.swift     # Accessibility & Screen Recording status/deep-links
│   └── LaunchAtLoginManager.swift   # SMAppService login item integration
└── UI/
    ├── StageController.swift        # Central state coordinator & AXObserver real-time tracking
    ├── ThumbnailPanel.swift         # Non-activating floating NSPanel, 60fps glide & spring-load drop
    ├── MenuBarController.swift      # NSStatusItem + popover controller
    └── SettingsPopoverView.swift    # SwiftUI menu-bar settings interface
```

---

## Contributing

Contributions, bug reports, and feature ideas are welcome! Please read [CONTRIBUTING.md](./CONTRIBUTING.md) before opening a pull request.

## License

Released under the [MIT License](./LICENSE).
