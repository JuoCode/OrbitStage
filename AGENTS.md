# AGENTS.md — Engineering Guidelines for OrbitStage

## Build & Local Deployment
- Always build and deploy via `./build_app.sh` (do not run raw `swift build` alone when testing the app).
- `build_app.sh` signs the bundle with the first available local `Apple Development` certificate (preserving macOS Accessibility and Screen Recording TCC permissions across rebuilds) and syncs it directly to `/Applications/OrbitStage.app`.
- Launch `/Applications/OrbitStage.app` (not `build/OrbitStage.app`) so System Settings privacy grants and the running instance always stay in sync.

## UX & Product Invariants
- **Permanent non-swapping slots**: Every open window keeps its own reserved home slot on the left, right, top, or bottom edge even while active in the center. Switching away returns it to its original slot—never swap slots between windows.
- **Crisp instant switching**: Keep window switching clean and direct; do not reintroduce flying/morphing ghost window transition overlays.
- **Smooth thumbnail motion**: Surrounding thumbnails should glide smoothly via damped interpolation (`ThumbnailPanel.moveTo`) when the active window resizes or changes, rather than snapping abruptly.
- **Strict centering**: When centering an active window, apply desired size first, read back the actual accepted size via `AXUIElement`, then compute exact `visibleFrame` center coordinates (with post-`unhide` re-verification).
- **Menu bar popover anchoring**: Always keep `hostingController.sizingOptions = [.preferredContentSize]` and update `popover.contentSize` before `popover.show(...)` so the popover never overflows above the top of the screen.

## macOS Compatibility Guardrails
- **Filter phantom windows**: Cross-check `CGWindowList` windows against `AXUIElement` (`kAXRoleAttribute == AXWindow` and `kAXSubroleAttribute == AXStandardWindow`) to exclude Qt/WeChat phantom backing windows, popovers, sheets, and toolbars.
- **Stubborn apps (WeChat / Qt)**: Always call `NSApp.yieldActivation(to: app)` before `app.activate()`, and issue a LaunchServices reopen (`NSWorkspace.shared.openApplication`) when surfacing hidden or Tencent/Qt apps.
- **Floating utilities**: Keep Shottr (`cc.ffitch.shottr`), CleanShot X, Snipaste, Raycast, Alfred, Paste, PopClip, and PiP ignored so clicking them neither creates thumbnails nor steals center stage.

## Performance Guardrails
- **No idle `ScreenCaptureKit` polling**: Only capture window thumbnails when a window first appears without a cached image, or right before hiding an outgoing active window (target idle budget: `< 1% CPU`, `< 25 MB` physical footprint).
- **Event-driven updates**: Rely on `NSWorkspace` notifications (`didActivate`, `didLaunch`, `didUnhide`, `didTerminate`, `activeSpaceDidChange`), `didChangeScreenParametersNotification`, and `AXObserver` (unthrottled for window create/destroy/focus; throttled only for continuous move/resize). Keep fallback timers low-frequency with non-zero `tolerance`.

## Localization
- All user-facing UI strings must be localized via `L10n.t("English", "简体中文")`.
