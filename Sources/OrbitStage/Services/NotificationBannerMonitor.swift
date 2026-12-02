import AppKit
import ApplicationServices

/// Event-driven monitor that attaches an `AXObserver` to macOS `NotificationCenter`
/// (`com.apple.notificationcenterui`) with zero idle polling. Whenever a notification
/// banner appears, it extracts the banner's accessibility text tokens and reports them
/// so OrbitStage can badge & pulse the corresponding orbiting app thumbnail.
@MainActor
final class NotificationBannerMonitor {
    private static let notificationCenterBundleID = "com.apple.notificationcenterui"

    private var axObserver: AXObserver?
    private var observedPID: pid_t?
    private var onBannerDetected: (([String]) -> Void)?

    /// Recent banner fingerprints -> timestamp, to avoid double-counting the same banner
    /// across layout/animation events while it stays on screen.
    private var recentFingerprints: [String: CFAbsoluteTime] = [:]
    private let dedupWindowSeconds: CFAbsoluteTime = 8.0

    func start(onBannerDetected: @escaping ([String]) -> Void) {
        self.onBannerDetected = onBannerDetected
        attachIfNeeded()
    }

    func stop() {
        detach()
        onBannerDetected = nil
        recentFingerprints.removeAll()
    }

    func attachIfNeeded() {
        guard AXIsProcessTrusted() else {
            detach()
            return
        }
        guard let ncApp = NSRunningApplication.runningApplications(
            withBundleIdentifier: Self.notificationCenterBundleID
        ).first, !ncApp.isTerminated else {
            detach()
            return
        }

        let pid = ncApp.processIdentifier
        if observedPID == pid, axObserver != nil {
            return
        }

        detach()

        var observer: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, refcon in
            guard let refcon else { return }
            let monitor = Unmanaged<NotificationBannerMonitor>.fromOpaque(refcon).takeUnretainedValue()
            let notifName = notification as String
            // Extract tokens immediately on the AX callback thread while the element is valid,
            // or hop to MainActor safely (CFRunLoopGetMain delivers callbacks on main thread!).
            Task { @MainActor in
                monitor.handleAXEvent(element: element, notification: notifName)
            }
        }

        guard AXObserverCreate(pid, callback, &observer) == .success, let observer else {
            return
        }

        let appElement = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        let notifications: [String] = [
            kAXWindowCreatedNotification,
            kAXLayoutChangedNotification
        ]
        for notif in notifications {
            AXObserverAddNotification(observer, appElement, notif as CFString, refcon)
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        self.axObserver = observer
        self.observedPID = pid
    }

    private func detach() {
        if let observer = axObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
            axObserver = nil
        }
        observedPID = nil
    }

    private func handleAXEvent(element: AXUIElement, notification: String) {
        guard let onBannerDetected else { return }

        // Collect visible banner elements from the notified element (or NotificationCenter windows)
        var bannerRoots: [AXUIElement] = []
        collectBannerRoots(from: element, depth: 0, maxDepth: 6, into: &bannerRoots)

        if bannerRoots.isEmpty, notification == kAXWindowCreatedNotification {
            // Some macOS versions deliver the banner window itself without the specific subrole yet;
            // fall back to inspecting the window directly.
            bannerRoots.append(element)
        }

        let now = CFAbsoluteTimeGetCurrent()
        pruneFingerprints(now: now)

        for banner in bannerRoots {
            let tokens = extractTextTokens(from: banner, maxDepth: 6, maxNodes: 64)
            guard !tokens.isEmpty else { continue }

            let fingerprint = tokens.prefix(4).joined(separator: "|")
            if let lastSeen = recentFingerprints[fingerprint], now - lastSeen < dedupWindowSeconds {
                continue
            }
            recentFingerprints[fingerprint] = now
            onBannerDetected(tokens)
        }
    }

    private func pruneFingerprints(now: CFAbsoluteTime) {
        if recentFingerprints.count > 40 {
            recentFingerprints = recentFingerprints.filter { now - $0.value < dedupWindowSeconds }
        }
    }

    private func collectBannerRoots(
        from element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        into results: inout [AXUIElement]
    ) {
        guard depth <= maxDepth, results.count < 8 else { return }

        var subroleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleRef)
        if let subrole = subroleRef as? String,
           subrole == "AXNotificationCenterBanner" || subrole == "AXNotificationCenterAlert" {
            results.append(element)
            return
        }

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return
        }

        for child in children.prefix(16) {
            collectBannerRoots(from: child, depth: depth + 1, maxDepth: maxDepth, into: &results)
        }
    }

    private func extractTextTokens(from root: AXUIElement, maxDepth: Int, maxNodes: Int) -> [String] {
        var tokens: [String] = []
        var seen = Set<String>()
        var visitedCount = 0

        func addToken(_ raw: Any?) {
            guard let s = raw as? String else { return }
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 240, seen.insert(trimmed).inserted else { return }
            tokens.append(trimmed)
        }

        func walk(_ element: AXUIElement, depth: Int) {
            guard depth <= maxDepth, visitedCount < maxNodes else { return }
            visitedCount += 1

            var descRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXDescriptionAttribute as CFString, &descRef) == .success {
                addToken(descRef)
            }

            var titleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &titleRef) == .success {
                addToken(titleRef)
            }

            var roleRef: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef)
            if (roleRef as? String) == kAXStaticTextRole {
                var valueRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success {
                    addToken(valueRef)
                }
            }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children.prefix(16) {
                    walk(child, depth: depth + 1)
                }
            }
        }

        walk(root, depth: 0)
        return tokens
    }
}
