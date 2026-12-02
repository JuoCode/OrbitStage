import AppKit
import ApplicationServices

final class DockBadgeService {
    /// Reads current Dock badge labels (`AXStatusLabel`) for running apps.
    /// Returns a map from `pid_t` to badge string (e.g. "3", "99+", "•").
    func fetchBadges(for pids: Set<pid_t>) -> [pid_t: String] {
        guard AXIsProcessTrusted(), !pids.isEmpty else { return [:] }
        guard let dockApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return [:]
        }

        let dockElement = AXUIElementCreateApplication(dockApp.processIdentifier)
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(dockElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return [:]
        }

        // Collect all AXDockItem badges keyed by standardized bundle URL and by title
        var badgeByURL: [String: String] = [:]
        var badgeByTitle: [String: String] = [:]

        for child in children {
            var roleRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &roleRef) == .success,
                  let role = roleRef as? String,
                  role == kAXListRole else {
                continue
            }

            var itemsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(child, kAXChildrenAttribute as CFString, &itemsRef) == .success,
                  let items = itemsRef as? [AXUIElement] else {
                continue
            }

            for item in items {
                var statusRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(item, "AXStatusLabel" as CFString, &statusRef) == .success,
                      let rawLabel = statusRef as? String else {
                    continue
                }

                let label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !label.isEmpty else { continue }

                var urlRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(item, kAXURLAttribute as CFString, &urlRef) == .success,
                   let url = urlRef as? URL {
                    badgeByURL[url.standardizedFileURL.path] = label
                }

                var titleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &titleRef) == .success,
                   let title = titleRef as? String, !title.isEmpty {
                    badgeByTitle[title] = label
                }
            }
        }

        guard !badgeByURL.isEmpty || !badgeByTitle.isEmpty else { return [:] }

        var result: [pid_t: String] = [:]
        for pid in pids {
            guard let app = NSRunningApplication(processIdentifier: pid) else { continue }
            if let path = app.bundleURL?.standardizedFileURL.path, let badge = badgeByURL[path] {
                result[pid] = badge
            } else if let name = app.localizedName, let badge = badgeByTitle[name] {
                result[pid] = badge
            }
        }
        return result
    }
}
