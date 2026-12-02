import AppKit
import CoreGraphics

struct ThumbnailPlacement {
    let windowID: CGWindowID
    let edge: DockEdge
    let baseFrame: NSRect
    let frame: NSRect
    let isPushedOut: Bool
}

struct OrbitLayoutConfig {
    var cardSize: CGSize = CGSize(width: 210, height: 136)
    var edgeInset: CGFloat = 12
    var spacing: CGFloat = 14
    var activeClearance: CGFloat = 16
    var minPeek: CGFloat = 34
}

final class OrbitLayoutEngine {
    /// Permanent home slot for each alive window (kept reserved even while that window is active in center,
    /// so returning from center always goes back to its own fixed slot — never swapping with another window).
    private var assignments: [CGWindowID: SlotKey] = [:]

    func reset() {
        assignments.removeAll()
    }

    /// Returns the window IDs currently assigned to a given edge, ordered top-to-bottom / left-to-right.
    func windowIDs(on edge: DockEdge) -> [CGWindowID] {
        let onEdge = assignments.filter { $0.value.edge == edge }
        return onEdge.sorted { $0.value.index < $1.value.index }.map(\.key)
    }

    private func capacities(for screen: NSScreen, config: OrbitLayoutConfig) -> (vertical: Int, horizontal: Int) {
        let visible = screen.visibleFrame
        let cardW = config.cardSize.width
        let cardH = config.cardSize.height

        let rawVerticalCap = max(1, Int((visible.height - 2 * config.edgeInset + config.spacing) / (cardH + config.spacing)))
        let verticalCapacity = min(5, rawVerticalCap % 2 == 0 ? max(1, rawVerticalCap - 1) : rawVerticalCap)

        let rawHorizontalCap = max(1, Int((visible.width - 2 * config.edgeInset + config.spacing) / (cardW + config.spacing)))
        let horizontalCapacity = min(5, rawHorizontalCap % 2 == 0 ? max(1, rawHorizontalCap - 1) : rawHorizontalCap)

        return (verticalCapacity, horizontalCapacity)
    }

    private func orderedAllSlots(verticalCapacity: Int, horizontalCapacity: Int) -> [SlotKey] {
        let verticalOrder = centerOutwardOrder(count: verticalCapacity)
        let horizontalOrder = centerOutwardOrder(count: horizontalCapacity)

        var orderedSlots: [SlotKey] = []
        for idx in verticalOrder {
            orderedSlots.append(SlotKey(edge: .left, index: idx))
            orderedSlots.append(SlotKey(edge: .right, index: idx))
        }
        for idx in horizontalOrder {
            orderedSlots.append(SlotKey(edge: .top, index: idx))
            orderedSlots.append(SlotKey(edge: .bottom, index: idx))
        }
        return orderedSlots
    }

    private func anchorRect(activeFrame: NSRect?, visible: NSRect) -> NSRect {
        activeFrame ?? NSRect(
            x: visible.midX - 360,
            y: visible.midY - 240,
            width: 720,
            height: 480
        )
    }

    /// Reassigns `windowID` to the slot nearest to `dragCenter` (supports vertical reordering and cross-edge dragging).
    /// Returns `true` if the slot assignment changed.
    @discardableResult
    func moveWindow(
        _ windowID: CGWindowID,
        toNearestSlotFor dragCenter: NSPoint,
        activeFrame: NSRect?,
        on screen: NSScreen,
        config: OrbitLayoutConfig
    ) -> Bool {
        let visible = screen.visibleFrame
        let (verticalCap, horizontalCap) = capacities(for: screen, config: config)
        let allSlots = orderedAllSlots(verticalCapacity: verticalCap, horizontalCapacity: horizontalCap)
        let anchor = anchorRect(activeFrame: activeFrame, visible: visible)

        var bestSlot: SlotKey?
        var bestDistSq: CGFloat = .greatestFiniteMagnitude

        for slot in allSlots {
            let raw = orbitFrameAroundAnchor(
                slot: slot,
                anchor: anchor,
                visible: visible,
                verticalCapacity: verticalCap,
                horizontalCapacity: horizontalCap,
                config: config
            )
            let (clamped, _) = clampToScreenEdge(
                rawFrame: raw,
                edge: slot.edge,
                visible: visible,
                isHovered: false,
                config: config
            )
            let dx = clamped.midX - dragCenter.x
            let dy = clamped.midY - dragCenter.y
            let distSq = dx * dx + dy * dy
            if distSq < bestDistSq {
                bestDistSq = distSq
                bestSlot = slot
            }
        }

        guard let targetSlot = bestSlot else { return false }
        let oldSlot = assignments[windowID]
        if oldSlot == targetSlot { return false }

        // If another window currently owns `targetSlot`, relocate it cleanly
        if let occupantID = assignments.first(where: { $0.value == targetSlot && $0.key != windowID })?.key {
            let usedSlots = Set(assignments.values)
            if let oldSlot, oldSlot.edge == targetSlot.edge {
                // Reordering along the same edge: shift occupant into oldSlot
                assignments[occupantID] = oldSlot
            } else if let freeSameEdge = allSlots.first(where: { $0.edge == targetSlot.edge && !usedSlots.contains($0) }) {
                // Dragging into another edge that still has space: nudge occupant to a free slot on that edge
                assignments[occupantID] = freeSameEdge
            } else if let oldSlot {
                // Target edge is full: place occupant in the vacated oldSlot
                assignments[occupantID] = oldSlot
            } else if let anyFree = allSlots.first(where: { !usedSlots.contains($0) }) {
                assignments[occupantID] = anyFree
            }
        }

        assignments[windowID] = targetSlot
        return true
    }

    func computePlacements(
        for orbitWindows: [WindowInfo],
        allAliveWindowIDs: Set<CGWindowID>,
        activeFrame: NSRect?,
        hoveredWindowID: CGWindowID?,
        draggedWindowID: CGWindowID?,
        on screen: NSScreen,
        config: OrbitLayoutConfig
    ) -> [ThumbnailPlacement] {
        let visible = screen.visibleFrame
        let (verticalCapacity, horizontalCapacity) = capacities(for: screen, config: config)
        let orderedSlots = orderedAllSlots(verticalCapacity: verticalCapacity, horizontalCapacity: horizontalCapacity)
        let validSlotSet = Set(orderedSlots)

        // ONLY prune windows that were actually closed (keep active window's slot reserved!)
        assignments = assignments.filter { key, slot in
            allAliveWindowIDs.contains(key) && validSlotSet.contains(slot)
        }

        var usedSlots = Set(assignments.values)

        // Assign permanent home slots to any newly-seen orbit windows
        for window in orbitWindows where assignments[window.id] == nil {
            if let freeSlot = orderedSlots.first(where: { !usedSlots.contains($0) }) {
                assignments[window.id] = freeSlot
                usedSlots.insert(freeSlot)
            }
        }

        let anchor = anchorRect(activeFrame: activeFrame, visible: visible)

        var results: [ThumbnailPlacement] = []
        results.reserveCapacity(orbitWindows.count)

        for window in orbitWindows {
            guard let slot = assignments[window.id] else { continue }
            let rawFrame = orbitFrameAroundAnchor(
                slot: slot,
                anchor: anchor,
                visible: visible,
                verticalCapacity: verticalCapacity,
                horizontalCapacity: horizontalCapacity,
                config: config
            )

            let isHovered = (hoveredWindowID == window.id) || (draggedWindowID == window.id)
            let (finalFrame, isPushed) = clampToScreenEdge(
                rawFrame: rawFrame,
                edge: slot.edge,
                visible: visible,
                isHovered: isHovered,
                config: config
            )

            results.append(
                ThumbnailPlacement(
                    windowID: window.id,
                    edge: slot.edge,
                    baseFrame: rawFrame,
                    frame: finalFrame,
                    isPushedOut: isPushed
                )
            )
        }

        return results
    }

    private func centerOutwardOrder(count: Int) -> [Int] {
        guard count > 0 else { return [] }
        var order: [Int] = []
        let midLeft = (count - 1) / 2
        let midRight = count / 2

        if midLeft == midRight {
            order.append(midLeft)
            var offset = 1
            while order.count < count {
                if midLeft - offset >= 0 { order.append(midLeft - offset) }
                if midLeft + offset < count { order.append(midLeft + offset) }
                offset += 1
            }
        } else {
            var offset = 0
            while order.count < count {
                if midLeft - offset >= 0 { order.append(midLeft - offset) }
                if midRight + offset < count { order.append(midRight + offset) }
                offset += 1
            }
        }
        return order
    }

    private func orbitFrameAroundAnchor(
        slot: SlotKey,
        anchor: NSRect,
        visible: NSRect,
        verticalCapacity: Int,
        horizontalCapacity: Int,
        config: OrbitLayoutConfig
    ) -> NSRect {
        let cardW = config.cardSize.width
        let cardH = config.cardSize.height
        let gap = config.activeClearance

        switch slot.edge {
        case .left, .right:
            let midIndex = CGFloat(verticalCapacity - 1) / 2.0
            let stepY = cardH + config.spacing
            var y = anchor.midY - cardH / 2.0 + (midIndex - CGFloat(slot.index)) * stepY
            y = min(max(y, visible.minY + config.edgeInset), visible.maxY - config.edgeInset - cardH)

            let x = (slot.edge == .left)
                ? (anchor.minX - gap - cardW)
                : (anchor.maxX + gap)

            return NSRect(x: round(x), y: round(y), width: cardW, height: cardH)

        case .top, .bottom:
            let midIndex = CGFloat(horizontalCapacity - 1) / 2.0
            let stepX = cardW + config.spacing
            var x = anchor.midX - cardW / 2.0 + (CGFloat(slot.index) - midIndex) * stepX
            x = min(max(x, visible.minX + config.edgeInset), visible.maxX - config.edgeInset - cardW)

            let y = (slot.edge == .top)
                ? (anchor.maxY + gap)
                : (anchor.minY - gap - cardH)

            return NSRect(x: round(x), y: round(y), width: cardW, height: cardH)
        }
    }

    private func clampToScreenEdge(
        rawFrame: NSRect,
        edge: DockEdge,
        visible: NSRect,
        isHovered: Bool,
        config: OrbitLayoutConfig
    ) -> (NSRect, Bool) {
        var frame = rawFrame
        var pushedOut = false

        switch edge {
        case .left:
            if frame.minX < visible.minX + 4 {
                pushedOut = true
                if isHovered {
                    frame.origin.x = visible.minX + 8
                    pushedOut = false
                } else {
                    let minAllowedX = visible.minX - (frame.width - config.minPeek)
                    frame.origin.x = max(frame.origin.x, minAllowedX)
                }
            }

        case .right:
            if frame.maxX > visible.maxX - 4 {
                pushedOut = true
                if isHovered {
                    frame.origin.x = visible.maxX - frame.width - 8
                    pushedOut = false
                } else {
                    let maxAllowedX = visible.maxX - config.minPeek
                    frame.origin.x = min(frame.origin.x, maxAllowedX)
                }
            }

        case .top:
            if frame.maxY > visible.maxY - 4 {
                pushedOut = true
                if isHovered {
                    frame.origin.y = visible.maxY - frame.height - 8
                    pushedOut = false
                } else {
                    let maxAllowedY = visible.maxY - config.minPeek
                    frame.origin.y = min(frame.origin.y, maxAllowedY)
                }
            }

        case .bottom:
            if frame.minY < visible.minY + 4 {
                pushedOut = true
                if isHovered {
                    frame.origin.y = visible.minY + 8
                    pushedOut = false
                } else {
                    let minAllowedY = visible.minY - (frame.height - config.minPeek)
                    frame.origin.y = max(frame.origin.y, minAllowedY)
                }
            }
        }

        frame.origin.x = round(frame.origin.x)
        frame.origin.y = round(frame.origin.y)
        return (frame, pushedOut)
    }
}
