import AppKit
import ApplicationServices
import CoreGraphics

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: inout CGWindowID) -> AXError

final class WindowActionService {
    func computeCenteredFrame(
        for window: WindowInfo,
        preferredSize: CGSize?,
        on screen: NSScreen
    ) -> NSRect {
        let baseSize = preferredSize ?? window.frame.size
        let visible = screen.visibleFrame
        let maxW = max(320, visible.width - 40)
        let maxH = max(240, visible.height - 40)

        let finalW = min(max(320, baseSize.width), maxW)
        let finalH = min(max(240, baseSize.height), maxH)

        return NSRect(
            x: round(visible.midX - finalW / 2.0),
            y: round(visible.midY - finalH / 2.0),
            width: round(finalW),
            height: round(finalH)
        )
    }

    func focusAndOptionallyCenter(
        window: WindowInfo,
        shouldCenter: Bool,
        preferredSize: CGSize? = nil,
        targetScreen: NSScreen? = nil
    ) {
        var wasHidden = false
        let runningApp = NSRunningApplication(processIdentifier: window.pid)
        if let app = runningApp {
            if app.isHidden {
                wasHidden = true
                app.unhide()
            }
            // macOS 14+ requires yieldActivation from accessory/menu-bar apps so WindowServer honors activation
            NSApp.yieldActivation(to: app)
            app.activate()

            // For hidden apps or stubborn Qt/Tencent apps (WeChat, QQ), also send a real LaunchServices
            // reopen+activate event (identical to clicking the app's Dock icon) so the main window always surfaces.
            let bid = app.bundleIdentifier ?? ""
            let isStubbornApp = bid.contains("tencent") || bid.contains("wechat") || bid.contains("WeChat")
            if (wasHidden || isStubbornApp), let bundleURL = app.bundleURL {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                config.hidesOthers = false
                NSWorkspace.shared.openApplication(at: bundleURL, configuration: config)
            }
        }

        guard AXIsProcessTrusted() else { return }

        let screen = targetScreen ?? NSScreen.main ?? NSScreen.screens.first
        var didTryReopen = false

        let applyFocusAndPosition = { [weak self] in
            guard let self else { return }
            guard let axWindow = self.findAXWindow(for: window) else {
                // Stubborn apps like WeChat/Qt may close/hide their main window even when running;
                // trigger a Dock-click equivalent reopen once to force their main window back.
                if !didTryReopen, let bundleURL = runningApp?.bundleURL {
                    didTryReopen = true
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    NSWorkspace.shared.openApplication(at: bundleURL, configuration: config)
                }
                return
            }

            // Un-minimize if the app minimized its window
            AXUIElementSetAttributeValue(axWindow, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            AXUIElementPerformAction(axWindow, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(axWindow, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(axWindow, kAXFocusedAttribute as CFString, kCFBooleanTrue)

            if shouldCenter, let screen {
                self.center(axWindow: axWindow, on: screen, preferredSize: preferredSize)
            }
        }

        applyFocusAndPosition()

        // Re-assert centered position to handle async unhide / Qt / Electron window restoration
        if shouldCenter {
            let delays: [TimeInterval] = wasHidden ? [0.07, 0.18, 0.34] : [0.04, 0.14]
            for delay in delays {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    applyFocusAndPosition()
                }
            }
        }
    }

    /// Places two windows cleanly side-by-side in the center of the screen (Co-Stage split).
    func arrangeSideBySide(leftWindow: WindowInfo, rightWindow: WindowInfo, on screen: NSScreen) {
        guard AXIsProcessTrusted() else { return }

        for win in [leftWindow, rightWindow] {
            if let app = NSRunningApplication(processIdentifier: win.pid) {
                if app.isHidden { app.unhide() }
                app.activate()
            }
        }

        let visible = screen.visibleFrame
        let marginX: CGFloat = min(90, visible.width * 0.06)
        let marginY: CGFloat = min(56, visible.height * 0.06)
        let gap: CGFloat = 12

        let totalW = max(640, visible.width - 2 * marginX)
        let eachW = floor((totalW - gap) / 2.0)
        let eachH = max(360, visible.height - 2 * marginY)

        let leftRect = NSRect(
            x: visible.midX - totalW / 2.0,
            y: visible.midY - eachH / 2.0,
            width: eachW,
            height: eachH
        )
        let rightRect = NSRect(
            x: leftRect.maxX + gap,
            y: leftRect.minY,
            width: eachW,
            height: eachH
        )

        if let leftAX = findAXWindow(for: leftWindow) {
            setFrame(leftRect, on: leftAX)
            AXUIElementPerformAction(leftAX, kAXRaiseAction as CFString)
        }
        if let rightAX = findAXWindow(for: rightWindow) {
            setFrame(rightRect, on: rightAX)
            AXUIElementPerformAction(rightAX, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(rightAX, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
    }

    /// Closes a specific window via its AXCloseButton without needing to focus it.
    func closeWindow(_ window: WindowInfo) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        guard let axWindow = findAXWindow(for: window) else { return false }

        var closeBtnRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axWindow, kAXCloseButtonAttribute as CFString, &closeBtnRef) == .success,
           let closeBtnRef {
            let closeBtn = closeBtnRef as! AXUIElement
            return AXUIElementPerformAction(closeBtn, kAXPressAction as CFString) == .success
        }
        return false
    }

    func centerFrontmostWindow() {
        guard AXIsProcessTrusted() else { return }
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              frontApp.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            return
        }

        let appElement = AXUIElementCreateApplication(frontApp.processIdentifier)
        var focusedRef: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedRef)
        guard result == .success, let focusedRef else { return }
        let axWindow = focusedRef as! AXUIElement

        let screen = NSScreen.main ?? NSScreen.screens.first
        if let screen {
            center(axWindow: axWindow, on: screen, preferredSize: nil)
        }
    }

    private func center(axWindow: AXUIElement, on screen: NSScreen, preferredSize: CGSize?) {
        let currentCGSize = getSize(of: axWindow) ?? CGSize(width: 960, height: 680)
        let baseSize = preferredSize ?? currentCGSize
        let visible = screen.visibleFrame
        let maxW = max(320, visible.width - 40)
        let maxH = max(240, visible.height - 40)

        let targetW = round(min(max(320, baseSize.width), maxW))
        let targetH = round(min(max(240, baseSize.height), maxH))

        // 1. Apply desired size first if it differs from current size
        if abs(targetW - currentCGSize.width) > 1 || abs(targetH - currentCGSize.height) > 1 {
            var desiredSize = CGSize(width: targetW, height: targetH)
            if let sizeValue = AXValueCreate(.cgSize, &desiredSize) {
                AXUIElementSetAttributeValue(axWindow, kAXSizeAttribute as CFString, sizeValue)
            }
        }

        // 2. Read back the ACTUAL size the app accepted (accounts for min-width, line-height snapping, etc.)
        let actualSize = getSize(of: axWindow) ?? CGSize(width: targetW, height: targetH)

        // 3. Place dead-center on `visible` using actualSize
        let centeredAppKitRect = NSRect(
            x: round(visible.midX - actualSize.width / 2.0),
            y: round(visible.midY - actualSize.height / 2.0),
            width: actualSize.width,
            height: actualSize.height
        )
        let centeredCG = CoordinateConverter.appKitToCG(centeredAppKitRect)
        var origin = centeredCG.origin
        if let posValue = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(axWindow, kAXPositionAttribute as CFString, posValue)
        }
    }

    private func setFrame(_ appKitRect: NSRect, on axWindow: AXUIElement, forceSize: Bool = true) {
        let cgRect = CoordinateConverter.appKitToCG(appKitRect)

        // Apply size FIRST so shrinking from an older larger resolution doesn't get clamped off-center
        if forceSize {
            var size = cgRect.size
            if let sizeValue = AXValueCreate(.cgSize, &size) {
                AXUIElementSetAttributeValue(axWindow, kAXSizeAttribute as CFString, sizeValue)
            }
        }

        var origin = cgRect.origin
        if let posValue = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(axWindow, kAXPositionAttribute as CFString, posValue)
        }

        // Re-apply size & position if the app constrained its bounds on first pass
        if forceSize {
            var size = cgRect.size
            if let sizeValue = AXValueCreate(.cgSize, &size) {
                AXUIElementSetAttributeValue(axWindow, kAXSizeAttribute as CFString, sizeValue)
            }
            if let posValue = AXValueCreate(.cgPoint, &origin) {
                AXUIElementSetAttributeValue(axWindow, kAXPositionAttribute as CFString, posValue)
            }
        }
    }

    private func findAXWindow(for window: WindowInfo) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(window.pid)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let axWindows = windowsRef as? [AXUIElement] else {
            return nil
        }

        // Filter down to standard windows first so we never accidentally raise/center a phantom Qt/WeChat popup
        let standardWindows = axWindows.filter { candidate in
            var subRef: CFTypeRef?
            AXUIElementCopyAttributeValue(candidate, kAXSubroleAttribute as CFString, &subRef)
            return (subRef as? String) == kAXStandardWindowSubrole
        }
        let pool = standardWindows.isEmpty ? axWindows : standardWindows

        for candidate in pool {
            var candidateID: CGWindowID = 0
            if _AXUIElementGetWindow(candidate, &candidateID) == .success, candidateID == window.id {
                return candidate
            }
        }

        for candidate in pool {
            var titleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(candidate, kAXTitleAttribute as CFString, &titleRef) == .success,
               let title = titleRef as? String,
               !window.title.isEmpty,
               title == window.title {
                return candidate
            }
        }

        // Fall back to the largest standard window (e.g. WeChat main chat window)
        return pool.max { a, b in
            let sa = getSize(of: a) ?? .zero
            let sb = getSize(of: b) ?? .zero
            return (sa.width * sa.height) < (sb.width * sb.height)
        }
    }

    private func getSize(of axWindow: AXUIElement) -> CGSize? {
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axWindow, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let sizeRef else {
            return nil
        }
        var size = CGSize.zero
        if AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) {
            return size
        }
        return nil
    }

    private func screenContaining(rect: NSRect) -> NSScreen? {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        return NSScreen.screens.first(where: { $0.frame.contains(center) })
    }
}
