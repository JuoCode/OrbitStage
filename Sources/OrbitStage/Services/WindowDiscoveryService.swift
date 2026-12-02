import AppKit
import ApplicationServices
import CoreGraphics

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: inout CGWindowID) -> AXError

final class WindowDiscoveryService {
    static let builtInIgnoredBundleIDs: Set<String> = [
        "cc.ffitch.shottr",                // Shottr
        "pl.maketheweb.cleanshotx",        // CleanShot X
        "com.Snipaste",                    // Snipaste
        "com.raycast.macos",               // Raycast
        "com.runningwithcrayons.Alfred",   // Alfred
        "com.wiheads.paste",               // Paste
        "com.pilotmoon.popclip",           // PopClip
        "com.apple.PIPAgent"               // Picture in Picture
    ]

    private static let excludedOwners: Set<String> = [
        "Window Server",
        "Dock",
        "Control Center",
        "Notification Center",
        "SystemUIServer",
        "Wallpaper",
        "Spotlight",
        "TextInputMenuAgent",
        "TextInputSwitcher",
        "loginwindow",
        "universalAccessAuthWarn",
        "OrbitStage",
        "Shottr",
        "CleanShot X",
        "Snipaste",
        "Raycast",
        "Alfred",
        "PIPAgent"
    ]

    private var iconCache: [pid_t: NSImage] = [:]

    func icon(for pid: pid_t) -> NSImage? {
        if let cached = iconCache[pid] {
            return cached
        }
        if let app = NSRunningApplication(processIdentifier: pid), let icon = app.icon {
            iconCache[pid] = icon
            return icon
        }
        return nil
    }

    func fetchAllAliveWindowIDs() -> Set<CGWindowID> {
        guard let rawList = CGWindowListCopyWindowInfo(
            [.excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        var ids = Set<CGWindowID>()
        for entry in rawList {
            if let windowID = entry[kCGWindowNumber as String] as? CGWindowID,
               let layer = entry[kCGWindowLayer as String] as? Int,
               layer == 0 {
                ids.insert(windowID)
            }
        }
        return ids
    }

    /// Queries Accessibility API for the given PID to find genuine standard windows (`AXStandardWindow`),
    /// filtering out Qt/WeChat phantom backing windows, tooltips, popovers, sheets, and floating toolbars.
    /// Returns `nil` if AX is unavailable or failed for this PID (so caller can fall back safely).
    private func fetchValidAXStandardWindows(for pid: pid_t) -> [CGWindowID: String]? {
        guard AXIsProcessTrusted() else { return nil }
        let axApp = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef)
        guard status == .success, let axWindows = windowsRef as? [AXUIElement] else {
            return nil
        }

        var valid: [CGWindowID: String] = [:]
        for axWin in axWindows {
            var wid: CGWindowID = 0
            guard _AXUIElementGetWindow(axWin, &wid) == .success, wid != 0 else { continue }

            var roleRef: CFTypeRef?
            AXUIElementCopyAttributeValue(axWin, kAXRoleAttribute as CFString, &roleRef)
            let role = roleRef as? String ?? ""
            guard role == kAXWindowRole else { continue }

            var subroleRef: CFTypeRef?
            AXUIElementCopyAttributeValue(axWin, kAXSubroleAttribute as CFString, &subroleRef)
            let subrole = subroleRef as? String ?? ""
            // Only accept standard document/app windows; reject dialogs, floating panels, popovers, unknown phantom windows
            guard subrole == kAXStandardWindowSubrole else { continue }

            var minRef: CFTypeRef?
            AXUIElementCopyAttributeValue(axWin, kAXMinimizedAttribute as CFString, &minRef)
            if (minRef as? Bool) == true { continue }

            var titleRef: CFTypeRef?
            AXUIElementCopyAttributeValue(axWin, kAXTitleAttribute as CFString, &titleRef)
            let title = (titleRef as? String) ?? ""
            valid[wid] = title
        }
        return valid
    }

    func fetchWindows(
        lastActiveWindowID: CGWindowID?,
        ignoredBundleIDs: Set<String> = []
    ) -> (active: WindowInfo?, others: [WindowInfo]) {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let frontmostApp = NSWorkspace.shared.frontmostApplication
        let frontmostPID = frontmostApp?.processIdentifier
        let allIgnoredBundleIDs = Self.builtInIgnoredBundleIDs.union(ignoredBundleIDs)

        // If the frontmost app is an ignored floating utility (like Shottr), keep the previous main window as active
        let frontmostIsIgnored: Bool = {
            guard let app = frontmostApp else { return false }
            if app.processIdentifier == ownPID { return true }
            if app.activationPolicy != .regular { return true }
            if let bid = app.bundleIdentifier, allIgnoredBundleIDs.contains(bid) { return true }
            return false
        }()

        guard let rawList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return (nil, [])
        }

        var regularPolicyCache: [pid_t: Bool] = [:]
        var axStandardCache: [pid_t: [CGWindowID: String]?] = [:]
        var discovered: [WindowInfo] = []

        for entry in rawList {
            guard
                let windowID = entry[kCGWindowNumber as String] as? CGWindowID,
                let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                let layer = entry[kCGWindowLayer as String] as? Int,
                let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                let cgBounds = CGRect(dictionaryRepresentation: boundsDict)
            else {
                continue
            }

            if pid == ownPID || layer != 0 {
                continue
            }

            let alpha = (entry[kCGWindowAlpha as String] as? Double) ?? 1.0
            if alpha <= 0.05 {
                continue
            }

            // Skip small utility/popup/toolbar windows
            if cgBounds.width < 260 || cgBounds.height < 180 {
                continue
            }

            let ownerName = (entry[kCGWindowOwnerName as String] as? String) ?? "App"
            if Self.excludedOwners.contains(ownerName) {
                continue
            }

            // Only include standard user-facing apps
            let isRegular: Bool
            if let cached = regularPolicyCache[pid] {
                isRegular = cached
            } else {
                let policy = NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
                regularPolicyCache[pid] = policy
                isRegular = policy
            }
            if !isRegular {
                continue
            }

            // Cross-check against Accessibility API: reject phantom/non-standard windows
            let axValidMap: [CGWindowID: String]?
            if let cached = axStandardCache[pid] {
                axValidMap = cached
            } else {
                let fetched = fetchValidAXStandardWindows(for: pid)
                axStandardCache[pid] = fetched
                axValidMap = fetched
            }

            var resolvedTitle = (entry[kCGWindowName as String] as? String) ?? ""
            if let axValidMap {
                // AX succeeded for this app: ONLY allow windows confirmed as AXStandardWindow!
                guard let axTitle = axValidMap[windowID] else {
                    continue
                }
                if !axTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    resolvedTitle = axTitle
                }
            }

            let appKitFrame = CoordinateConverter.cgToAppKit(cgBounds)
            let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            if let bundleID, allIgnoredBundleIDs.contains(bundleID) {
                continue
            }

            discovered.append(
                WindowInfo(
                    id: windowID,
                    pid: pid,
                    bundleID: bundleID,
                    appName: ownerName,
                    title: resolvedTitle,
                    frame: appKitFrame,
                    isActive: false
                )
            )
        }

        // Determine active window:
        var activeID: CGWindowID?
        if !frontmostIsIgnored, let frontPID = frontmostPID, frontPID != ownPID {
            activeID = discovered.first(where: { $0.pid == frontPID })?.id
        } else if let lastID = lastActiveWindowID, discovered.contains(where: { $0.id == lastID }) {
            activeID = lastID
        }
        if activeID == nil {
            activeID = discovered.first?.id
        }

        var activeWindow: WindowInfo?
        var otherWindows: [WindowInfo] = []

        for w in discovered {
            if w.id == activeID {
                activeWindow = WindowInfo(
                    id: w.id,
                    pid: w.pid,
                    bundleID: w.bundleID,
                    appName: w.appName,
                    title: w.title,
                    frame: w.frame,
                    isActive: true
                )
            } else {
                otherWindows.append(w)
            }
        }

        return (activeWindow, otherWindows)
    }
}
