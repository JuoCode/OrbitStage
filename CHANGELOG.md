# Changelog

All notable changes to **OrbitStage** will be documented in this file.

## [0.2.0] - 2026-12-02

### Added
- Internationalization (`L10n`) with automatic system language detection (English & Simplified Chinese) and in-app language switcher.
- Permanent non-swapping home slots for every open window.
- Drag-and-drop thumbnail reordering (vertical reordering and cross-edge dragging).
- Smooth 60fps damped glide animation when surrounding thumbnails reposition.
- Live Dock notification badges (`AXStatusLabel`) with subtle new-message pulse animation.
- Co-Stage side-by-side split (`Shift + Click` or context menu).
- Spring-loaded file/text drag-and-drop window switching (`0.4s` hover).
- Directional keyboard switching (`⌃⌥ + Arrow Keys`), Zen Mode (`⌥⌘Z`), and Launch at Login (`SMAppService`).
- Always-visible app whitelist, per-app remembered center sizes, 3D arc perspective toggle, hover close button, and built-in + custom floating utility ignore list (Shottr, CleanShot X, Snipaste, Raycast, etc.).
- Strict `AXStandardWindow` filtering and LaunchServices reopen for stubborn Qt/Electron apps (e.g. WeChat).
- Interactive GitHub Pages landing site and macOS CI workflow.

## [0.1.0] - 2026-12-02

### Added
- Initial native macOS prototype with `ScreenCaptureKit` thumbnails, orbiting layout engine, and menu-bar controls.
