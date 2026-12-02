import AppKit
import CoreGraphics

struct ThumbnailPlacement {
    let windowID: CGWindowID
    let pid: pid_t
    let edge: DockEdge
    let baseFrame: NSRect
    let frame: NSRect
    let isPushedOut: Bool
    /// 0 = frontmost window in this app's stack, 1+ = stacked behind
    let stackIndex: Int
    /// Total visible orbiting windows belonging to this app
    let stackCount: Int
    /// True while this app's multi-window stack is fanned out on hover
    let isStackExpanded: Bool
}

struct OrbitLayoutConfig {
    var cardSize: CGSize = CGSize(width: 210, height: 136)
    var edgeInset: CGFloat = 12
    var spacing: CGFloat = 14
    var activeClearance: CGFloat = 16
    var minPeek: CGFloat = 34
    var enableTopBottomSlots: Bool = false
}

struct PersistedEdgeSlot: Codable, Equatable {
    let edgeRawValue: Int
    let pid: Int32
    let bundleID: String?
    let appName: String
    let windowIDs: [UInt32]
}

final class OrbitLayoutEngine {
    private static let persistedSlotsKey = "OrbitStage.persistedEdgeSlots"

    /// Ordered list of alive app PIDs per edge.
    /// An app stays at its original edge & index even while its window is active in center,
    /// so it returns to its exact original position when another window gains focus —
    /// while active windows are omitted from visible layout so no blank gap is left behind.
    private var edgeAppLists: [DockEdge: [pid_t]] = [
        .left: [],
        .right: [],
        .top: [],
        .bottom: []
    ]

    /// Preserved window order within each app (index 0 = frontmost card in the stack).
    private var windowOrderByPID: [pid_t: [CGWindowID]] = [:]

    /// Last set of PIDs that had at least one visible orbiting window (used for drag reordering).
    private var lastVisiblePIDs: Set<pid_t> = []

    /// Loaded saved slots from previous session, consumed as matching apps/windows are discovered.
    private var pendingSavedSlots: [(rank: Int, slot: PersistedEdgeSlot)] = []
    private var restoredRankByPID: [pid_t: Int] = [:]
    private var lastSavedSnapshot: [PersistedEdgeSlot] = []

    init() {
        loadPersistedSlots()
    }

    func reset() {
        for edge in DockEdge.allCases {
            edgeAppLists[edge] = []
        }
        windowOrderByPID.removeAll()
        lastVisiblePIDs.removeAll()
        pendingSavedSlots.removeAll()
        restoredRankByPID.removeAll()
    }

    private func loadPersistedSlots() {
        guard let data = UserDefaults.standard.data(forKey: Self.persistedSlotsKey),
              let decoded = try? JSONDecoder().decode([PersistedEdgeSlot].self, from: data) else {
            return
        }
        lastSavedSnapshot = decoded
        pendingSavedSlots = decoded.enumerated().map { (rank: $0.offset, slot: $0.element) }
    }

    /// Persists the current edge & window order to UserDefaults (only when changed).
    func persistCurrentLayout(metaByPID: [pid_t: (bundleID: String?, appName: String)]) {
        var snapshot: [PersistedEdgeSlot] = []
        for edge in DockEdge.allCases {
            for pid in (edgeAppLists[edge] ?? []) {
                let meta = metaByPID[pid]
                let app = NSRunningApplication(processIdentifier: pid)
                let bundleID = meta?.bundleID ?? app?.bundleIdentifier
                let appName = meta?.appName ?? app?.localizedName ?? ""
                let wids = (windowOrderByPID[pid] ?? []).map { UInt32($0) }
                snapshot.append(
                    PersistedEdgeSlot(
                        edgeRawValue: edge.rawValue,
                        pid: Int32(pid),
                        bundleID: bundleID,
                        appName: appName,
                        windowIDs: wids
                    )
                )
            }
        }
        guard !snapshot.isEmpty, snapshot != lastSavedSnapshot else { return }
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: Self.persistedSlotsKey)
            lastSavedSnapshot = snapshot
        }
    }

    /// Attempts to match a newly discovered app against saved slots from the previous session.
    private func consumeSavedSlot(
        for pid: pid_t,
        bundleID: String?,
        appName: String
    ) -> (rank: Int, slot: PersistedEdgeSlot)? {
        guard !pendingSavedSlots.isEmpty else { return nil }

        // 1. Exact PID match (same running app across OrbitStage restart)
        if let idx = pendingSavedSlots.firstIndex(where: { $0.slot.pid == Int32(pid) }) {
            return pendingSavedSlots.remove(at: idx)
        }
        // 2. Bundle ID match (even if the app itself was restarted)
        if let bundleID, !bundleID.isEmpty,
           let idx = pendingSavedSlots.firstIndex(where: { $0.slot.bundleID == bundleID }) {
            return pendingSavedSlots.remove(at: idx)
        }
        // 3. App name fallback
        if !appName.isEmpty,
           let idx = pendingSavedSlots.firstIndex(where: { $0.slot.appName == appName }) {
            return pendingSavedSlots.remove(at: idx)
        }
        return nil
    }

    private func insertRestoredPID(_ pid: pid_t, rank: Int, on edge: DockEdge) {
        restoredRankByPID[pid] = rank
        var list = edgeAppLists[edge] ?? []
        if let insertIdx = list.firstIndex(where: { otherPID in
            guard let otherRank = restoredRankByPID[otherPID] else {
                // Place restored apps ahead of brand-new unranked apps
                return true
            }
            return otherRank > rank
        }) {
            list.insert(pid, at: insertIdx)
        } else {
            list.append(pid)
        }
        edgeAppLists[edge] = list
    }

    /// Returns the window IDs currently assigned to a given edge, ordered top-to-bottom / left-to-right.
    func windowIDs(on edge: DockEdge) -> [CGWindowID] {
        (edgeAppLists[edge] ?? []).flatMap { windowOrderByPID[$0] ?? [] }
    }

    private func allowedEdges(config: OrbitLayoutConfig) -> [DockEdge] {
        config.enableTopBottomSlots ? [.left, .right, .top, .bottom] : [.left, .right]
    }

    private func anchorRect(activeFrame: NSRect?, visible: NSRect) -> NSRect {
        activeFrame ?? NSRect(
            x: visible.midX - 360,
            y: visible.midY - 240,
            width: 720,
            height: 480
        )
    }

    /// Picks the target edge for a newly seen app.
    private func nextEdgeForNewApp(on screen: NSScreen, config: OrbitLayoutConfig) -> DockEdge {
        let leftCount = edgeAppLists[.left]?.count ?? 0
        let rightCount = edgeAppLists[.right]?.count ?? 0

        guard config.enableTopBottomSlots else {
            return leftCount <= rightCount ? .left : .right
        }

        let visible = screen.visibleFrame
        let rawVerticalCap = Int((visible.height - 2 * config.edgeInset + config.spacing) / (config.cardSize.height + config.spacing))
        let comfortableVerticalCap = max(2, min(4, rawVerticalCap))

        if leftCount < comfortableVerticalCap || rightCount < comfortableVerticalCap {
            return leftCount <= rightCount ? .left : .right
        }

        let topCount = edgeAppLists[.top]?.count ?? 0
        let bottomCount = edgeAppLists[.bottom]?.count ?? 0
        let rawHorizontalCap = Int((visible.width - 2 * config.edgeInset + config.spacing) / (config.cardSize.width + config.spacing))
        let comfortableHorizontalCap = max(2, min(4, rawHorizontalCap))

        if topCount < comfortableHorizontalCap || bottomCount < comfortableHorizontalCap {
            return topCount <= bottomCount ? .top : .bottom
        }

        let candidates: [(DockEdge, Int)] = [
            (.left, leftCount),
            (.right, rightCount),
            (.top, topCount),
            (.bottom, bottomCount)
        ]
        return candidates.min(by: { $0.1 < $1.1 })?.0 ?? .left
    }

    /// Computes dynamic thumbnail card size and spacing based on visible slot count and screen bounds.
    private func resolvedMetrics(
        totalSlotCount: Int,
        maxVerticalCount: Int,
        maxHorizontalCount: Int,
        visible: NSRect,
        config: OrbitLayoutConfig
    ) -> (cardSize: CGSize, spacing: CGFloat) {
        let baseW = config.cardSize.width
        let baseH = config.cardSize.height
        let aspect = baseW / max(1, baseH)

        let countScale: CGFloat
        if !config.enableTopBottomSlots {
            let perSide = max(1, (totalSlotCount + 1) / 2)
            switch perSide {
            case 1: countScale = 1.08
            case 2: countScale = 1.00
            case 3: countScale = 0.90
            case 4: countScale = 0.80
            case 5: countScale = 0.72
            default:
                countScale = max(0.45, 0.72 - 0.06 * CGFloat(perSide - 5))
            }
        } else {
            switch totalSlotCount {
            case ...2: countScale = 1.08
            case 3...4: countScale = 1.00
            case 5...6: countScale = 0.93
            case 7...10: countScale = 0.85
            case 11...14: countScale = 0.78
            case 15...18: countScale = 0.70
            default:
                let extraGroups = (totalSlotCount - 18 + 3) / 4
                countScale = max(0.45, 0.70 - 0.03 * CGFloat(extraGroups))
            }
        }

        var spacing = max(6, round(config.spacing * min(1.0, countScale)))
        var desiredH = baseH * countScale

        if maxVerticalCount > 0 {
            let availH = max(100, visible.height - 2 * config.edgeInset)
            let fitAtSpacing = (availH - CGFloat(max(0, maxVerticalCount - 1)) * spacing) / CGFloat(maxVerticalCount)
            if desiredH > fitAtSpacing {
                spacing = max(6, min(spacing, 8))
                let fitAtCompactSpacing = (availH - CGFloat(max(0, maxVerticalCount - 1)) * spacing) / CGFloat(maxVerticalCount)
                desiredH = min(desiredH, fitAtCompactSpacing)
            }
        }

        if config.enableTopBottomSlots && maxHorizontalCount > 0 {
            let availW = max(160, visible.width - 2 * config.edgeInset)
            let fitW = (availW - CGFloat(max(0, maxHorizontalCount - 1)) * spacing) / CGFloat(maxHorizontalCount)
            let fitHFromW = fitW / aspect
            if desiredH > fitHFromW {
                spacing = max(6, min(spacing, 8))
                let fitWCompact = (availW - CGFloat(max(0, maxHorizontalCount - 1)) * spacing) / CGFloat(maxHorizontalCount)
                desiredH = min(desiredH, fitWCompact / aspect)
            }
        }

        let finalH = max(36, round(desiredH))
        let finalW = round(finalH * aspect)
        return (CGSize(width: finalW, height: finalH), spacing)
    }

    /// Reassigns the app containing `windowID` to the slot nearest to `dragCenter`.
    /// Returns `true` if the edge or order changed.
    @discardableResult
    func moveWindow(
        _ windowID: CGWindowID,
        pid: pid_t,
        toNearestSlotFor dragCenter: NSPoint,
        activeFrame: NSRect?,
        on screen: NSScreen,
        config: OrbitLayoutConfig
    ) -> Bool {
        let visible = screen.visibleFrame
        let anchor = anchorRect(activeFrame: activeFrame, visible: visible)
        let edges = allowedEdges(config: config)

        let visiblePIDs = lastVisiblePIDs.union([pid])
        let maxV = max(
            (edgeAppLists[.left] ?? []).filter { visiblePIDs.contains($0) }.count,
            (edgeAppLists[.right] ?? []).filter { visiblePIDs.contains($0) }.count
        )
        let maxH = config.enableTopBottomSlots ? max(
            (edgeAppLists[.top] ?? []).filter { visiblePIDs.contains($0) }.count,
            (edgeAppLists[.bottom] ?? []).filter { visiblePIDs.contains($0) }.count
        ) : 0
        let (cardSize, spacing) = resolvedMetrics(
            totalSlotCount: max(1, visiblePIDs.count),
            maxVerticalCount: max(1, maxV),
            maxHorizontalCount: maxH,
            visible: visible,
            config: config
        )

        var bestTarget: (edge: DockEdge, visibleInsertIndex: Int)?
        var bestDistSq: CGFloat = .greatestFiniteMagnitude

        for edge in edges {
            let visibleWithoutSelf = (edgeAppLists[edge] ?? []).filter {
                $0 != pid && visiblePIDs.contains($0)
            }
            let hypotheticalCount = visibleWithoutSelf.count + 1

            for insertIdx in 0..<hypotheticalCount {
                let raw = compactOrbitFrame(
                    edge: edge,
                    compactIndex: insertIdx,
                    visibleCount: hypotheticalCount,
                    anchor: anchor,
                    visible: visible,
                    cardSize: cardSize,
                    spacing: spacing,
                    config: config
                )
                let (clamped, _) = clampToScreenEdge(
                    rawFrame: raw,
                    edge: edge,
                    visible: visible,
                    isHovered: false,
                    config: config
                )
                let dx = clamped.midX - dragCenter.x
                let dy = clamped.midY - dragCenter.y
                let distSq = dx * dx + dy * dy
                if distSq < bestDistSq {
                    bestDistSq = distSq
                    bestTarget = (edge, insertIdx)
                }
            }
        }

        guard let target = bestTarget else { return false }

        let oldEdge = DockEdge.allCases.first { (edgeAppLists[$0] ?? []).contains(pid) }
        if let oldEdge, oldEdge == target.edge {
            let currentVisible = (edgeAppLists[oldEdge] ?? []).filter { visiblePIDs.contains($0) }
            if currentVisible.firstIndex(of: pid) == target.visibleInsertIndex {
                return false
            }
        }

        if let oldEdge {
            edgeAppLists[oldEdge]?.removeAll { $0 == pid }
        }

        var targetList = edgeAppLists[target.edge] ?? []
        let targetVisiblePIDs = targetList.filter { visiblePIDs.contains($0) }
        if target.visibleInsertIndex < targetVisiblePIDs.count {
            let anchorPID = targetVisiblePIDs[target.visibleInsertIndex]
            if let rawIdx = targetList.firstIndex(of: anchorPID) {
                targetList.insert(pid, at: rawIdx)
            } else {
                targetList.append(pid)
            }
        } else {
            targetList.append(pid)
        }
        edgeAppLists[target.edge] = targetList
        return true
    }

    func computePlacements(
        for orbitWindows: [WindowInfo],
        allAliveWindowIDs: Set<CGWindowID>,
        allAlivePIDs: Set<pid_t>,
        activeFrame: NSRect?,
        hoveredWindowID: CGWindowID?,
        expandedStackPID: pid_t?,
        draggedWindowID: CGWindowID?,
        on screen: NSScreen,
        config: OrbitLayoutConfig
    ) -> [ThumbnailPlacement] {
        let visible = screen.visibleFrame

        // 1. Prune ONLY closed windows and terminated apps (keep active window's app slot & order reserved!)
        for edge in DockEdge.allCases {
            edgeAppLists[edge] = (edgeAppLists[edge] ?? []).filter { allAlivePIDs.contains($0) }
        }
        for pid in Array(windowOrderByPID.keys) {
            if !allAlivePIDs.contains(pid) {
                windowOrderByPID.removeValue(forKey: pid)
            } else {
                windowOrderByPID[pid] = (windowOrderByPID[pid] ?? []).filter { allAliveWindowIDs.contains($0) }
            }
        }

        // 2. If top/bottom slots are disabled, migrate any top/bottom apps to left/right
        if !config.enableTopBottomSlots {
            let displaced = (edgeAppLists[.top] ?? []) + (edgeAppLists[.bottom] ?? [])
            edgeAppLists[.top] = []
            edgeAppLists[.bottom] = []
            for pid in displaced {
                let targetEdge = nextEdgeForNewApp(on: screen, config: config)
                edgeAppLists[targetEdge, default: []].append(pid)
            }
        }

        // 3. Group orbiting windows by PID and assign new apps / append newly seen windows (largest first)
        let orbitByPID = Dictionary(grouping: orbitWindows, by: \.pid)
        var assignedPIDs = Set(edgeAppLists.values.flatMap { $0 })

        let orderedNewPIDs = orbitByPID.keys.sorted { lhs, rhs in
            let lMin = orbitByPID[lhs]?.map(\.id).min() ?? 0
            let rMin = orbitByPID[rhs]?.map(\.id).min() ?? 0
            return lMin < rMin
        }

        for pid in orderedNewPIDs {
            let pidWindows = orbitByPID[pid] ?? []
            let sample = pidWindows.first
            var savedWindowIDs: [CGWindowID] = []

            if !assignedPIDs.contains(pid) {
                if let restored = consumeSavedSlot(
                    for: pid,
                    bundleID: sample?.bundleID,
                    appName: sample?.appName ?? ""
                ) {
                    let savedEdge = DockEdge(rawValue: restored.slot.edgeRawValue) ?? .left
                    let allowed = allowedEdges(config: config)
                    let targetEdge = allowed.contains(savedEdge)
                        ? savedEdge
                        : nextEdgeForNewApp(on: screen, config: config)
                    insertRestoredPID(pid, rank: restored.rank, on: targetEdge)
                    savedWindowIDs = restored.slot.windowIDs.map { CGWindowID($0) }
                } else {
                    let targetEdge = nextEdgeForNewApp(on: screen, config: config)
                    edgeAppLists[targetEdge, default: []].append(pid)
                }
                assignedPIDs.insert(pid)
            }

            // Append newly seen windows for this app (saved order first, then largest window first)
            var order = windowOrderByPID[pid] ?? []
            if !savedWindowIDs.isEmpty {
                let aliveOrbitForPID = Set(pidWindows.map(\.id))
                for savedWID in savedWindowIDs where aliveOrbitForPID.contains(savedWID) && !order.contains(savedWID) {
                    order.append(savedWID)
                }
            }
            let existing = Set(order)
            let newOnes = pidWindows
                .filter { !existing.contains($0.id) }
                .sorted { ($0.frame.width * $0.frame.height) > ($1.frame.width * $1.frame.height) }
            for w in newOnes {
                order.append(w.id)
            }
            windowOrderByPID[pid] = order
        }

        // 4. Filter each edge down to apps that currently have >= 1 visible orbiting window
        let orbitIDSet = Set(orbitWindows.map(\.id))
        let visiblePIDSet = Set(orbitByPID.keys)
        lastVisiblePIDs = visiblePIDSet

        var visibleAppsByEdge: [DockEdge: [pid_t]] = [:]
        for edge in allowedEdges(config: config) {
            visibleAppsByEdge[edge] = (edgeAppLists[edge] ?? []).filter { visiblePIDSet.contains($0) }
        }

        // 5. Compute dynamic card size & spacing from visible app slot counts
        let totalVisibleSlots = visibleAppsByEdge.values.reduce(0) { $0 + $1.count }
        let maxVerticalCount = max(visibleAppsByEdge[.left]?.count ?? 0, visibleAppsByEdge[.right]?.count ?? 0)
        let maxHorizontalCount = config.enableTopBottomSlots
            ? max(visibleAppsByEdge[.top]?.count ?? 0, visibleAppsByEdge[.bottom]?.count ?? 0)
            : 0
        let (cardSize, spacing) = resolvedMetrics(
            totalSlotCount: totalVisibleSlots,
            maxVerticalCount: maxVerticalCount,
            maxHorizontalCount: maxHorizontalCount,
            visible: visible,
            config: config
        )

        let anchor = anchorRect(activeFrame: activeFrame, visible: visible)

        var results: [ThumbnailPlacement] = []
        results.reserveCapacity(orbitWindows.count)

        for edge in allowedEdges(config: config) {
            let apps = visibleAppsByEdge[edge] ?? []
            let slotCount = apps.count

            for (compactIndex, pid) in apps.enumerated() {
                let slotBaseFrame = compactOrbitFrame(
                    edge: edge,
                    compactIndex: compactIndex,
                    visibleCount: slotCount,
                    anchor: anchor,
                    visible: visible,
                    cardSize: cardSize,
                    spacing: spacing,
                    config: config
                )

                let visibleWindowIDs = (windowOrderByPID[pid] ?? []).filter { orbitIDSet.contains($0) }
                let stackCount = visibleWindowIDs.count
                guard stackCount > 0 else { continue }

                let isExpanded = (stackCount > 1) && (expandedStackPID == pid)
                let isAnyHovered = isExpanded || visibleWindowIDs.contains { $0 == hoveredWindowID || $0 == draggedWindowID }

                let (anchorCardFrame, isPushed) = clampToScreenEdge(
                    rawFrame: slotBaseFrame,
                    edge: edge,
                    visible: visible,
                    isHovered: isAnyHovered,
                    config: config
                )

                for (stackIndex, wid) in visibleWindowIDs.enumerated() {
                    let finalFrame: NSRect
                    if stackCount == 1 {
                        finalFrame = anchorCardFrame
                    } else if isExpanded {
                        finalFrame = expandedStackFrame(
                            anchorCardFrame: anchorCardFrame,
                            edge: edge,
                            stackIndex: stackIndex,
                            stackCount: stackCount,
                            visible: visible
                        )
                    } else {
                        finalFrame = staggeredStackFrame(
                            anchorCardFrame: anchorCardFrame,
                            edge: edge,
                            stackIndex: stackIndex
                        )
                    }

                    results.append(
                        ThumbnailPlacement(
                            windowID: wid,
                            pid: pid,
                            edge: edge,
                            baseFrame: slotBaseFrame,
                            frame: finalFrame,
                            isPushedOut: isPushed,
                            stackIndex: stackIndex,
                            stackCount: stackCount,
                            isStackExpanded: isExpanded
                        )
                    )
                }
            }
        }

        return results
    }

    /// Subtle staggered deck offset for collapsed multi-window same-app stacks.
    private func staggeredStackFrame(
        anchorCardFrame: NSRect,
        edge: DockEdge,
        stackIndex: Int
    ) -> NSRect {
        let depth = CGFloat(min(stackIndex, 3))
        var frame = anchorCardFrame
        switch edge {
        case .left:
            frame.origin.x += round(10 * depth)
            frame.origin.y += round(6 * depth)
        case .right:
            frame.origin.x -= round(10 * depth)
            frame.origin.y += round(6 * depth)
        case .top:
            frame.origin.x += round(6 * depth)
            frame.origin.y -= round(10 * depth)
        case .bottom:
            frame.origin.x += round(6 * depth)
            frame.origin.y += round(10 * depth)
        }
        return frame
    }

    /// Directional inward fan-out when hovering a multi-window same-app stack.
    private func expandedStackFrame(
        anchorCardFrame: NSRect,
        edge: DockEdge,
        stackIndex: Int,
        stackCount: Int,
        visible: NSRect
    ) -> NSRect {
        guard stackIndex > 0, stackCount > 1 else { return anchorCardFrame }
        let fanGap: CGFloat = 10
        let margin: CGFloat = 8
        var frame = anchorCardFrame

        switch edge {
        case .left:
            let idealStep = frame.width + fanGap
            let maxSpan = max(frame.width, (visible.maxX - margin) - anchorCardFrame.minX - frame.width)
            let step = min(idealStep, maxSpan / CGFloat(stackCount - 1))
            frame.origin.x = round(anchorCardFrame.minX + CGFloat(stackIndex) * step)

        case .right:
            let idealStep = frame.width + fanGap
            let maxSpan = max(frame.width, anchorCardFrame.maxX - (visible.minX + margin) - frame.width)
            let step = min(idealStep, maxSpan / CGFloat(stackCount - 1))
            frame.origin.x = round(anchorCardFrame.minX - CGFloat(stackIndex) * step)

        case .top:
            let idealStep = frame.height + fanGap
            let maxSpan = max(frame.height, anchorCardFrame.maxY - (visible.minY + margin) - frame.height)
            let step = min(idealStep, maxSpan / CGFloat(stackCount - 1))
            frame.origin.y = round(anchorCardFrame.minY - CGFloat(stackIndex) * step)

        case .bottom:
            let idealStep = frame.height + fanGap
            let maxSpan = max(frame.height, (visible.maxY - margin) - anchorCardFrame.minY - frame.height)
            let step = min(idealStep, maxSpan / CGFloat(stackCount - 1))
            frame.origin.y = round(anchorCardFrame.minY + CGFloat(stackIndex) * step)
        }

        return frame
    }

    private func compactOrbitFrame(
        edge: DockEdge,
        compactIndex: Int,
        visibleCount: Int,
        anchor: NSRect,
        visible: NSRect,
        cardSize: CGSize,
        spacing: CGFloat,
        config: OrbitLayoutConfig
    ) -> NSRect {
        let cardW = cardSize.width
        let cardH = cardSize.height
        let gap = config.activeClearance

        switch edge {
        case .left, .right:
            let stepY = cardH + spacing
            let totalHeight = CGFloat(visibleCount) * cardH + CGFloat(max(0, visibleCount - 1)) * spacing
            let minBottomY = visible.minY + config.edgeInset
            let maxTopY = visible.maxY - config.edgeInset
            let stackBottomY = min(
                max(anchor.midY - totalHeight / 2.0, minBottomY),
                max(minBottomY, maxTopY - totalHeight)
            )
            let stackTopY = stackBottomY + totalHeight
            let y = stackTopY - cardH - CGFloat(compactIndex) * stepY

            let x = (edge == .left)
                ? (anchor.minX - gap - cardW)
                : (anchor.maxX + gap)

            return NSRect(x: round(x), y: round(y), width: cardW, height: cardH)

        case .top, .bottom:
            let stepX = cardW + spacing
            let totalWidth = CGFloat(visibleCount) * cardW + CGFloat(max(0, visibleCount - 1)) * spacing
            let minLeftX = visible.minX + config.edgeInset
            let maxRightX = visible.maxX - config.edgeInset
            let stackLeftX = min(
                max(anchor.midX - totalWidth / 2.0, minLeftX),
                max(minLeftX, maxRightX - totalWidth)
            )
            let x = stackLeftX + CGFloat(compactIndex) * stepX

            let y = (edge == .top)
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
