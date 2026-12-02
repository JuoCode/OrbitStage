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
        targetScreen: NSScreen? = nil,
        isCurrent: @escaping () -> Bool = { true }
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
            guard let self, isCurrent() else { return }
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

    enum CloseResult {
        case requested
        case permissionRequired
        case windowUnavailable
        case rejected
    }

    func windowExistsInAX(_ window: WindowInfo) -> Bool? {
        guard AXIsProcessTrusted() else { return nil }
        let appElement = AXUIElementCreateApplication(window.pid)
        var windowsRef: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef)
        guard status == .success, let axWindows = windowsRef as? [AXUIElement] else {
            return nil
        }
        for candidate in axWindows {
            var candidateID: CGWindowID = 0
            if _AXUIElementGetWindow(candidate, &candidateID) == .success, candidateID == window.id {
                return true
            }
        }
        return false
    }

    func closeWindow(_ window: WindowInfo) -> CloseResult {
        guard AXIsProcessTrusted() else {
            NSLog("[OrbitStage] closeWindow(\(window.appName) id=\(window.id)): AXIsProcessTrusted == false")
            return .permissionRequired
        }
        guard let axWindow = findAXWindowForClose(window) else {
            NSLog("[OrbitStage] closeWindow(\(window.appName) id=\(window.id)): windowUnavailable in AX")
            return .windowUnavailable
        }

        // Strategy 1: Standard kAXCloseButtonAttribute or nested AXCloseButton -> kAXPressAction
        if pressCloseButton(on: axWindow) {
            NSLog("[OrbitStage] closeWindow(\(window.appName) id=\(window.id)): pressed AXCloseButton")
            return .requested
        }

        // Strategy 2: Direct "AXClose" action on the window itself (supported by some custom/Qt windows)
        if AXUIElementPerformAction(axWindow, "AXClose" as CFString) == .success {
            NSLog("[OrbitStage] closeWindow(\(window.appName) id=\(window.id)): performed AXClose")
            return .requested
        }

        NSLog("[OrbitStage] closeWindow(\(window.appName) id=\(window.id)): AX close rejected")
        return .rejected
    }

    /// Surfaces and focuses the exact target window so the caller can await activation
    /// before retrying AX close or posting Cmd+W.
    func surfaceWindowForClose(_ window: WindowInfo) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        guard let app = NSRunningApplication(processIdentifier: window.pid), !app.isTerminated else {
            return false
        }
        if app.isHidden {
            app.unhide()
        }
        NSApp.yieldActivation(to: app)
        app.activate()
        if let axWindow = findAXWindowForClose(window) {
            AXUIElementPerformAction(axWindow, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(axWindow, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(axWindow, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        }
        return true
    }

    /// Posts Cmd+W after confirming `window` is frontmost & focused (works for Qt/WeChat/Electron).
    func sendCmdWIfFrontmost(for window: WindowInfo) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        if let axWindow = findAXWindowForClose(window) {
            AXUIElementPerformAction(axWindow, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(axWindow, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(axWindow, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            if pressCloseButton(on: axWindow) {
                NSLog("[OrbitStage] closeWindow(\(window.appName) id=\(window.id)): pressed AXCloseButton after surface")
                return true
            }
        }

        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid else {
            NSLog("[OrbitStage] closeWindow(\(window.appName) id=\(window.id)): target app not frontmost, skipping Cmd+W")
            return false
        }

        let source = CGEventSource(stateID: .hidSystemState)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 13, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 13, keyDown: false) else {
            return false
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cgAnnotatedSessionEventTap)
        keyUp.post(tap: .cgAnnotatedSessionEventTap)
        NSLog("[OrbitStage] closeWindow(\(window.appName) id=\(window.id)): posted Cmd+W to frontmost app")
        return true
    }

    private func findAXWindowForClose(_ window: WindowInfo) -> AXUIElement? {
        if let exact = findAXWindow(for: window, requireExactID: true) {
            return exact
        }
        // Fallback: if exact ID didn't match (e.g. Qt/Electron window ID remapping),
        // match by unique non-empty title or if the app only has 1 AX window.
        let appElement = AXUIElementCreateApplication(window.pid)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let axWindows = windowsRef as? [AXUIElement], !axWindows.isEmpty else {
            return nil
        }
        if !window.title.isEmpty {
            let titleMatches = axWindows.filter { candidate in
                var titleRef: CFTypeRef?
                AXUIElementCopyAttributeValue(candidate, kAXTitleAttribute as CFString, &titleRef)
                return (titleRef as? String) == window.title
            }
            if titleMatches.count == 1 {
                return titleMatches[0]
            }
        }
        if axWindows.count == 1 {
            return axWindows[0]
        }
        return nil
    }

    private func pressCloseButton(on axWindow: AXUIElement) -> Bool {
        var closeBtnRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axWindow, kAXCloseButtonAttribute as CFString, &closeBtnRef) == .success,
           let closeBtnRef {
            let closeBtn = closeBtnRef as! AXUIElement
            if AXUIElementPerformAction(closeBtn, kAXPressAction as CFString) == .success {
                return true
            }
        }

        // Search children up to 2 levels deep (handles custom titlebar AXGroup -> AXCloseButton)
        return pressNestedCloseButton(in: axWindow, depth: 2)
    }

    private func pressNestedCloseButton(in element: AXUIElement, depth: Int) -> Bool {
        guard depth > 0 else { return false }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return false
        }
        for child in children {
            var subroleRef: CFTypeRef?
            AXUIElementCopyAttributeValue(child, kAXSubroleAttribute as CFString, &subroleRef)
            if (subroleRef as? String) == kAXCloseButtonSubrole {
                if AXUIElementPerformAction(child, kAXPressAction as CFString) == .success {
                    return true
                }
            }
            if depth > 1 && pressNestedCloseButton(in: child, depth: depth - 1) {
                return true
            }
        }
        return false
    }

    func centerFrontmostWindow(in app: NSRunningApplication? = NSWorkspace.shared.frontmostApplication) {
        guard AXIsProcessTrusted() else { return }
        guard let frontApp = app, !frontApp.isTerminated,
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

    private func findAXWindow(for window: WindowInfo, requireExactID: Bool = false) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(window.pid)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let axWindows = windowsRef as? [AXUIElement] else {
            return nil
        }

        // Exact CGWindowID match across ALL AX windows first (so non-standard subrole dialogs/settings match reliably)
        for candidate in axWindows {
            var candidateID: CGWindowID = 0
            if _AXUIElementGetWindow(candidate, &candidateID) == .success, candidateID == window.id {
                return candidate
            }
        }

        if requireExactID { return nil }

        // Filter down to standard windows for fuzzy fallback so we never raise/center a phantom Qt/WeChat popup
        let standardWindows = axWindows.filter { candidate in
            var subRef: CFTypeRef?
            AXUIElementCopyAttributeValue(candidate, kAXSubroleAttribute as CFString, &subRef)
            return (subRef as? String) == kAXStandardWindowSubrole
        }
        let pool = standardWindows.isEmpty ? axWindows : standardWindows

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
