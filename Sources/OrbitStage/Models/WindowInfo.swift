import AppKit
import CoreGraphics

enum DockEdge: Int, CaseIterable, Hashable {
    case left = 0
    case right = 1
    case top = 2
    case bottom = 3
}

struct SlotKey: Hashable {
    let edge: DockEdge
    let index: Int
}

struct WindowInfo: Identifiable, Equatable {
    let id: CGWindowID
    let pid: pid_t
    let bundleID: String?
    let appName: String
    let title: String
    let frame: NSRect // AppKit screen coordinates (bottom-left origin)
    let isActive: Bool

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? appName : trimmed
    }

    static func == (lhs: WindowInfo, rhs: WindowInfo) -> Bool {
        lhs.id == rhs.id &&
        lhs.pid == rhs.pid &&
        lhs.bundleID == rhs.bundleID &&
        lhs.appName == rhs.appName &&
        lhs.title == rhs.title &&
        lhs.frame == rhs.frame &&
        lhs.isActive == rhs.isActive
    }
}

enum CoordinateConverter {
    static var primaryScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 0
    }

    static func cgToAppKit(_ cgRect: CGRect) -> NSRect {
        let h = primaryScreenHeight
        return NSRect(
            x: cgRect.origin.x,
            y: h - cgRect.origin.y - cgRect.height,
            width: cgRect.width,
            height: cgRect.height
        )
    }

    static func appKitToCG(_ appKitRect: NSRect) -> CGRect {
        let h = primaryScreenHeight
        return CGRect(
            x: appKitRect.origin.x,
            y: h - appKitRect.origin.y - appKitRect.height,
            width: appKitRect.width,
            height: appKitRect.height
        )
    }
}
