import AppKit
import ApplicationServices
import Combine
import CoreGraphics

enum ThumbnailSizePreset: String, CaseIterable, Identifiable {
    case small = "small"
    case medium = "medium"
    case large = "large"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .small: return L10n.t("Small", "小")
        case .medium: return L10n.t("Medium", "中")
        case .large: return L10n.t("Large", "大")
        }
    }

    var size: CGSize {
        switch self {
        case .small: return CGSize(width: 170, height: 110)
        case .medium: return CGSize(width: 210, height: 136)
        case .large: return CGSize(width: 256, height: 166)
        }
    }
}

struct PinnedAppEntry: Identifiable, Equatable {
    let bundleID: String
    let name: String
    var id: String { bundleID }
}

@MainActor
final class StageController: ObservableObject {
    @Published var isEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "OrbitStage.isEnabled")
            if isEnabled {
                start()
            } else {
                stop()
            }
        }
    }

    @Published var zenMode: Bool = false {
        didSet {
            applyZenMode(animated: true)
        }
    }

    @Published var hideOtherApps: Bool = true {
        didSet {
            UserDefaults.standard.set(hideOtherApps, forKey: "OrbitStage.hideOtherApps")
            if !hideOtherApps {
                unhideAllHiddenApps()
            }
            syncLayout(animated: true)
        }
    }

    @Published var centerOnClick: Bool = true {
        didSet {
            UserDefaults.standard.set(centerOnClick, forKey: "OrbitStage.centerOnClick")
        }
    }

    @Published var rememberAppSizes: Bool = true {
        didSet {
            UserDefaults.standard.set(rememberAppSizes, forKey: "OrbitStage.rememberAppSizes")
        }
    }

    @Published var enable3DPerspective: Bool = true {
        didSet {
            UserDefaults.standard.set(enable3DPerspective, forKey: "OrbitStage.enable3DPerspective")
            for panel in panels.values {
                panel.model.enable3DPerspective = enable3DPerspective
            }
        }
    }

    @Published var sizePreset: ThumbnailSizePreset = .medium {
        didSet {
            UserDefaults.standard.set(sizePreset.rawValue, forKey: "OrbitStage.sizePreset")
            layoutEngine.reset()
            syncLayout(animated: true)
        }
    }

    @Published var appLanguage: AppLanguage = L10n.selectedLanguage {
        didSet {
            L10n.selectedLanguage = appLanguage
            objectWillChange.send()
        }
    }

    @Published var activeClearance: Double = 16 {
        didSet {
            UserDefaults.standard.set(activeClearance, forKey: "OrbitStage.activeClearance")
            syncLayout(animated: true)
        }
    }

    @Published private(set) var pinnedVisibleBundleIDs: Set<String> = []
    @Published private(set) var ignoredBundleIDs: Set<String> = []
    @Published private(set) var trackedWindowCount: Int = 0
    @Published private(set) var activeAppName: String = ""
    @Published private(set) var activeBundleID: String?

    let permissions = PermissionsManager()
    let launchAtLogin = LaunchAtLoginManager()
    let captureService = ThumbnailCaptureService()

    private let discoveryService = WindowDiscoveryService()
    private let actionService = WindowActionService()
    private let badgeService = DockBadgeService()
    private let layoutEngine = OrbitLayoutEngine()
    private let hotKeyManager = GlobalHotKeyManager()

    private var panels: [CGWindowID: ThumbnailPanel] = [:]
    private var knownWindows: [CGWindowID: WindowInfo] = [:]
    private var badgeByPID: [pid_t: String] = [:]
    private var hiddenPIDs: Set<pid_t> = []
    private var pendingHidePIDs: Set<pid_t> = []
    private var coStageWindowIDs: Set<CGWindowID> = []
    private var rememberedSizes: [String: CGSize] = [:]
    private var pinnedAppNames: [String: String] = [:]
    private var ignoredAppNames: [String: String] = [:]

    private var lastActiveWindow: WindowInfo?
    private var hoveredWindowID: CGWindowID?
    private var draggedWindowID: CGWindowID?
    private var isSwitchingWindow: Bool = false

    private var syncTimer: Timer?
    private var badgeTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var appObservers: [NSObjectProtocol] = []
    private var lastAXGeometrySync: CFAbsoluteTime = 0

    // AXObserver for real-time drag/resize tracking of the active window
    private var axObserver: AXObserver?
    private var observedPID: pid_t?

    init() {
        loadPreferences()

        hotKeyManager.registerAll { [weak self] hotKey in
            Task { @MainActor in
                self?.handleHotKey(hotKey)
            }
        }

        if isEnabled {
            start()
        }
    }

    private func loadPreferences() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "OrbitStage.isEnabled") != nil {
            self.isEnabled = defaults.bool(forKey: "OrbitStage.isEnabled")
        }
        if defaults.object(forKey: "OrbitStage.hideOtherApps") != nil {
            self.hideOtherApps = defaults.bool(forKey: "OrbitStage.hideOtherApps")
        }
        if defaults.object(forKey: "OrbitStage.centerOnClick") != nil {
            self.centerOnClick = defaults.bool(forKey: "OrbitStage.centerOnClick")
        }
        if defaults.object(forKey: "OrbitStage.rememberAppSizes") != nil {
            self.rememberAppSizes = defaults.bool(forKey: "OrbitStage.rememberAppSizes")
        }
        if defaults.object(forKey: "OrbitStage.enable3DPerspective") != nil {
            self.enable3DPerspective = defaults.bool(forKey: "OrbitStage.enable3DPerspective")
        }
        if let rawSize = defaults.string(forKey: "OrbitStage.sizePreset"),
           let preset = ThumbnailSizePreset(rawValue: rawSize) {
            self.sizePreset = preset
        }
        if defaults.object(forKey: "OrbitStage.activeClearance") != nil {
            self.activeClearance = defaults.double(forKey: "OrbitStage.activeClearance")
        }
        if let savedPins = defaults.stringArray(forKey: "OrbitStage.pinnedVisibleBundleIDs") {
            self.pinnedVisibleBundleIDs = Set(savedPins)
        }
        if let savedPinNames = defaults.dictionary(forKey: "OrbitStage.pinnedAppNames") as? [String: String] {
            self.pinnedAppNames = savedPinNames
        }
        if let savedIgnored = defaults.stringArray(forKey: "OrbitStage.ignoredBundleIDs") {
            self.ignoredBundleIDs = Set(savedIgnored)
        }
        if let savedIgnoredNames = defaults.dictionary(forKey: "OrbitStage.ignoredAppNames") as? [String: String] {
            self.ignoredAppNames = savedIgnoredNames
        }
        if let rawSizes = defaults.dictionary(forKey: "OrbitStage.rememberedSizes") as? [String: [Double]] {
            for (bundleID, dims) in rawSizes where dims.count == 2 {
                rememberedSizes[bundleID] = CGSize(width: dims[0], height: dims[1])
            }
        }
    }

    private func savePinnedApps() {
        UserDefaults.standard.set(Array(pinnedVisibleBundleIDs), forKey: "OrbitStage.pinnedVisibleBundleIDs")
        UserDefaults.standard.set(pinnedAppNames, forKey: "OrbitStage.pinnedAppNames")
    }

    private func saveRememberedSizes() {
        var encoded: [String: [Double]] = [:]
        for (k, v) in rememberedSizes {
            encoded[k] = [Double(v.width), Double(v.height)]
        }
        UserDefaults.standard.set(encoded, forKey: "OrbitStage.rememberedSizes")
    }

    var pinnedAppEntries: [PinnedAppEntry] {
        pinnedVisibleBundleIDs
            .map { PinnedAppEntry(bundleID: $0, name: pinnedAppNames[$0] ?? $0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func togglePinVisible(bundleID: String, appName: String) {
        if pinnedVisibleBundleIDs.contains(bundleID) {
            pinnedVisibleBundleIDs.remove(bundleID)
        } else {
            pinnedVisibleBundleIDs.insert(bundleID)
            pinnedAppNames[bundleID] = appName
            // Immediately unhide if currently hidden
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) where app.isHidden {
                app.unhide()
                hiddenPIDs.remove(app.processIdentifier)
            }
        }
        savePinnedApps()
        syncLayout(animated: true)
    }

    func removePinnedVisible(bundleID: String) {
        pinnedVisibleBundleIDs.remove(bundleID)
        savePinnedApps()
        syncLayout(animated: true)
    }

    var ignoredAppEntries: [PinnedAppEntry] {
        ignoredBundleIDs
            .map { PinnedAppEntry(bundleID: $0, name: ignoredAppNames[$0] ?? $0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func ignoreApp(bundleID: String, appName: String) {
        ignoredBundleIDs.insert(bundleID)
        ignoredAppNames[bundleID] = appName
        UserDefaults.standard.set(Array(ignoredBundleIDs), forKey: "OrbitStage.ignoredBundleIDs")
        UserDefaults.standard.set(ignoredAppNames, forKey: "OrbitStage.ignoredAppNames")

        // Immediately unhide if hidden & remove from knownWindows/panels
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) where app.isHidden {
            app.unhide()
            hiddenPIDs.remove(app.processIdentifier)
        }
        knownWindows = knownWindows.filter { $0.value.bundleID != bundleID }
        syncLayout(animated: true)
    }

    func removeIgnoredApp(bundleID: String) {
        ignoredBundleIDs.remove(bundleID)
        UserDefaults.standard.set(Array(ignoredBundleIDs), forKey: "OrbitStage.ignoredBundleIDs")
        syncLayout(animated: true)
    }

    func toggleEnabled() {
        isEnabled.toggle()
    }

    func toggleZenMode() {
        guard isEnabled else { return }
        zenMode.toggle()
    }

    func centerCurrentWindowNow() {
        actionService.centerFrontmostWindow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.syncLayout(animated: true)
        }
    }

    private func handleHotKey(_ hotKey: OrbitHotKey) {
        switch hotKey {
        case .toggleStage:
            toggleEnabled()
        case .toggleZen:
            toggleZenMode()
        case .focusLeft:
            focusWindow(on: .left)
        case .focusRight:
            focusWindow(on: .right)
        case .focusTop:
            focusWindow(on: .top)
        case .focusBottom:
            focusWindow(on: .bottom)
        }
    }

    private func focusWindow(on edge: DockEdge) {
        guard isEnabled else { return }
        let candidates = layoutEngine.windowIDs(on: edge)
        guard let targetID = candidates.first else { return }
        handleSelect(windowID: targetID, isShiftHeld: false)
    }

    private func applyZenMode(animated: Bool) {
        for panel in panels.values {
            panel.setZenHidden(zenMode, animated: animated)
        }
    }

    func start() {
        stopTimersAndObservers()
        permissions.refresh()
        launchAtLogin.refresh()
        installWorkspaceObservers()
        syncLayout(animated: false)
        captureMissingThumbnails()
        refreshDockBadges()

        // Low-frequency fallback sync (real-time changes are driven by NSWorkspace + AXObserver)
        let sync = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.syncLayout(animated: true)
            }
        }
        sync.tolerance = 0.4
        syncTimer = sync

        // Calm periodic Dock badge & permission check (zero ScreenCaptureKit polling while idle!)
        let badge = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.permissions.refresh()
                self.refreshDockBadges()
                if !self.hideOtherApps {
                    self.captureVisibleThumbnailsIfNeeded()
                }
            }
        }
        badge.tolerance = 1.0
        badgeTimer = badge
    }

    func stop() {
        stopTimersAndObservers()
        unhideAllHiddenApps()
        for panel in panels.values {
            panel.orderOut(nil)
            panel.close()
        }
        panels.removeAll()
        knownWindows.removeAll()
        pendingHidePIDs.removeAll()
        coStageWindowIDs.removeAll()
        hoveredWindowID = nil
        trackedWindowCount = 0
    }

    private func unhideAllHiddenApps() {
        for pid in hiddenPIDs {
            if let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated {
                app.unhide()
            }
        }
        hiddenPIDs.removeAll()
    }

    private func stopTimersAndObservers() {
        syncTimer?.invalidate()
        syncTimer = nil
        badgeTimer?.invalidate()
        badgeTimer = nil

        let nc = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers {
            nc.removeObserver(token)
        }
        workspaceObservers.removeAll()

        let defaultNC = NotificationCenter.default
        for token in appObservers {
            defaultNC.removeObserver(token)
        }
        appObservers.removeAll()

        detachAXObserver()
    }

    private func scheduleFollowUpSyncs() {
        for delay in [0.25, 0.65] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.isEnabled, !self.isSwitchingWindow else { return }
                self.syncLayout(animated: true)
                self.captureMissingThumbnails()
            }
        }
    }

    private func installWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        let appActivate = nc.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isSwitchingWindow else { return }
                self.syncLayout(animated: true)
                self.captureMissingThumbnails()
                self.scheduleFollowUpSyncs()
            }
        }

        let appLaunch = nc.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.syncLayout(animated: true)
                self.scheduleFollowUpSyncs()
            }
        }

        let appUnhide = nc.addObserver(
            forName: NSWorkspace.didUnhideApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isSwitchingWindow else { return }
                self.syncLayout(animated: true)
                self.scheduleFollowUpSyncs()
            }
        }

        let appTerminate = nc.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.syncLayout(animated: true)
            }
        }

        let spaceChange = nc.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.syncLayout(animated: false)
                self?.captureMissingThumbnails()
            }
        }

        workspaceObservers = [appActivate, appLaunch, appUnhide, appTerminate, spaceChange]

        let screenChange = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.layoutEngine.reset()
                self.syncLayout(animated: false)
                if self.centerOnClick {
                    self.actionService.centerFrontmostWindow()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    self.syncLayout(animated: true)
                }
            }
        }
        appObservers = [screenChange]
    }

    private func currentLayoutConfig() -> OrbitLayoutConfig {
        var config = OrbitLayoutConfig()
        config.cardSize = sizePreset.size
        config.activeClearance = CGFloat(activeClearance)
        return config
    }

    func syncLayout(animated: Bool) {
        guard isEnabled else { return }

        let (active, onScreenOthers) = discoveryService.fetchWindows(
            lastActiveWindowID: lastActiveWindow?.id,
            ignoredBundleIDs: ignoredBundleIDs
        )
        let aliveIDs = discoveryService.fetchAllAliveWindowIDs()

        if let active {
            knownWindows[active.id] = active
            hiddenPIDs.remove(active.pid)

            // Record user's preferred window size for this app (only when not in Co-Stage split)
            if rememberAppSizes, coStageWindowIDs.isEmpty, let bundleID = active.bundleID {
                let currentSize = active.frame.size
                if let prev = rememberedSizes[bundleID] {
                    if abs(prev.width - currentSize.width) > 4 || abs(prev.height - currentSize.height) > 4 {
                        rememberedSizes[bundleID] = currentSize
                        saveRememberedSizes()
                    }
                } else {
                    rememberedSizes[bundleID] = currentSize
                    saveRememberedSizes()
                }
            }
        }
        for w in onScreenOthers {
            knownWindows[w.id] = w
        }

        // Prune closed windows, terminated apps, or phantom windows of currently visible apps
        var visibleValidIDsByPID: [pid_t: Set<CGWindowID>] = [:]
        if let active {
            visibleValidIDsByPID[active.pid, default: []].insert(active.id)
        }
        for w in onScreenOthers {
            visibleValidIDsByPID[w.pid, default: []].insert(w.id)
        }

        knownWindows = knownWindows.filter { id, info in
            guard aliveIDs.contains(id) else { return false }
            guard let app = NSRunningApplication(processIdentifier: info.pid), !app.isTerminated else {
                return false
            }
            // If this app is currently visible (not hidden), drop any stale/phantom window IDs not in AXStandardWindows
            if !app.isHidden, let validSet = visibleValidIDsByPID[info.pid], !validSet.contains(id) {
                return false
            }
            return true
        }
        coStageWindowIDs = coStageWindowIDs.filter { knownWindows[$0] != nil }
        if coStageWindowIDs.count < 2 {
            coStageWindowIDs.removeAll()
        }

        lastActiveWindow = active
        activeAppName = active?.appName ?? ""
        activeBundleID = active?.bundleID

        if let activePID = active?.pid {
            attachAXObserverIfNeeded(for: activePID)
        }

        // Determine protected PIDs that must NOT be hidden:
        // active window, co-stage partner windows, and user's pinned-visible whitelist apps
        var protectedPIDs = Set<pid_t>()
        if let active { protectedPIDs.insert(active.pid) }
        for wid in coStageWindowIDs {
            if let pid = knownWindows[wid]?.pid {
                protectedPIDs.insert(pid)
            }
        }
        for w in onScreenOthers {
            if let bid = w.bundleID, pinnedVisibleBundleIDs.contains(bid) {
                protectedPIDs.insert(w.pid)
            }
        }

        // Hide other visible apps (capture their thumbnails BEFORE hiding)
        if hideOtherApps, !isSwitchingWindow, active != nil {
            let pidsToHide = Set(onScreenOthers.map(\.pid))
                .subtracting(protectedPIDs)
                .subtracting(pendingHidePIDs)

            if !pidsToHide.isEmpty {
                let windowsToCaptureFirst = onScreenOthers
                    .filter { pidsToHide.contains($0.pid) && !captureService.hasCachedImage(for: $0.id) }
                    .map(\.id)

                if !windowsToCaptureFirst.isEmpty && CGPreflightScreenCaptureAccess() {
                    pendingHidePIDs.formUnion(pidsToHide)
                    let cardSize = sizePreset.size
                    Task { @MainActor in
                        let updated = await self.captureService.captureImmediately(
                            windowIDs: windowsToCaptureFirst,
                            targetSize: cardSize
                        )
                        for (id, panel) in self.panels {
                            if let img = updated[id] {
                                panel.model.thumbnail = img
                            }
                        }
                        self.pendingHidePIDs.subtract(pidsToHide)
                        if self.isEnabled && self.hideOtherApps {
                            self.hideApps(pidsToHide, excluding: protectedPIDs)
                        }
                    }
                } else {
                    hideApps(pidsToHide, excluding: protectedPIDs)
                }
            }
        }

        guard let targetScreen = screenFor(activeWindow: active) else { return }

        // Compute anchor frame: active window alone, or union of Co-Stage windows
        var anchorFrame = active?.frame
        if !coStageWindowIDs.isEmpty {
            var unionRect: NSRect? = active?.frame
            for wid in coStageWindowIDs {
                if let f = knownWindows[wid]?.frame {
                    unionRect = unionRect?.union(f) ?? f
                }
            }
            anchorFrame = unionRect
        }

        // Build list of orbit windows (exclude active window and Co-Stage partner windows)
        var excludedWindowIDs = coStageWindowIDs
        if let active { excludedWindowIDs.insert(active.id) }

        let allOthers = knownWindows.values
            .filter { !excludedWindowIDs.contains($0.id) }
            .sorted { $0.id < $1.id }

        let screenWindows = allOthers.filter { window in
            if NSScreen.screens.count <= 1 { return true }
            let center = NSPoint(x: window.frame.midX, y: window.frame.midY)
            return targetScreen.frame.contains(center)
        }

        trackedWindowCount = screenWindows.count

        let allKnownIDs = Set(knownWindows.keys)
        let placements = layoutEngine.computePlacements(
            for: screenWindows,
            allAliveWindowIDs: allKnownIDs,
            activeFrame: anchorFrame,
            hoveredWindowID: hoveredWindowID,
            draggedWindowID: draggedWindowID,
            on: targetScreen,
            config: currentLayoutConfig()
        )

        let windowByID = Dictionary(uniqueKeysWithValues: screenWindows.map { ($0.id, $0) })
        let validIDs = Set(placements.map(\.windowID))

        for (id, panel) in panels where !validIDs.contains(id) {
            panel.orderOut(nil)
            panel.close()
            panels.removeValue(forKey: id)
            if hoveredWindowID == id {
                hoveredWindowID = nil
            }
        }

        var hasNewPanels = false

        for placement in placements {
            guard let info = windowByID[placement.windowID] else { continue }
            let cachedThumb = captureService.cachedImage(for: info.id)
            let appIcon = discoveryService.icon(for: info.pid)
            let badge = badgeByPID[info.pid]
            let isPinned = info.bundleID.map { pinnedVisibleBundleIDs.contains($0) } ?? false

            if let existing = panels[info.id] {
                existing.update(
                    windowInfo: info,
                    thumbnail: cachedThumb,
                    appIcon: appIcon,
                    edge: placement.edge,
                    enable3DPerspective: enable3DPerspective,
                    isPinnedVisible: isPinned,
                    badgeLabel: badge,
                    isPushedOut: placement.isPushedOut
                )
                if draggedWindowID != info.id {
                    existing.moveTo(placement.frame, animated: animated)
                }
                if !existing.isVisible {
                    existing.orderFrontRegardless()
                }
                existing.setZenHidden(zenMode, animated: false)
            } else {
                hasNewPanels = true
                let callbacks = ThumbnailCardCallbacks(
                    onSelect: { [weak self] isShift in
                        self?.handleSelect(windowID: info.id, isShiftHeld: isShift)
                    },
                    onCoStage: { [weak self] in
                        self?.handleCoStage(with: info.id)
                    },
                    onTogglePinVisible: { [weak self] in
                        if let bid = info.bundleID {
                            self?.togglePinVisible(bundleID: bid, appName: info.appName)
                        }
                    },
                    onIgnoreApp: { [weak self] in
                        if let bid = info.bundleID {
                            self?.ignoreApp(bundleID: bid, appName: info.appName)
                        }
                    },
                    onCloseWindow: { [weak self] in
                        self?.handleCloseWindow(windowID: info.id)
                    },
                    onHoverChanged: { [weak self] isHovering in
                        self?.handleHover(windowID: info.id, isHovering: isHovering)
                    },
                    onSpringLoad: { [weak self] in
                        self?.handleSpringLoad(windowID: info.id)
                    },
                    onDragChanged: { [weak self] center in
                        self?.handleDragChanged(windowID: info.id, screenCenter: center)
                    },
                    onDragEnded: { [weak self] center in
                        self?.handleDragEnded(windowID: info.id, screenCenter: center)
                    }
                )
                let panel = ThumbnailPanel(
                    windowInfo: info,
                    thumbnail: cachedThumb,
                    appIcon: appIcon,
                    edge: placement.edge,
                    enable3DPerspective: enable3DPerspective,
                    isPinnedVisible: isPinned,
                    initialFrame: placement.frame,
                    callbacks: callbacks
                )
                panel.model.badgeLabel = badge
                panel.model.isPushedOut = placement.isPushedOut
                panel.setZenHidden(zenMode, animated: false)
                panel.orderFrontRegardless()
                panels[info.id] = panel
            }
        }

        if hasNewPanels {
            captureMissingThumbnails()
        }
    }

    private func hideApps(_ pids: Set<pid_t>, excluding protectedPIDs: Set<pid_t>) {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for pid in pids {
            if pid == ownPID || protectedPIDs.contains(pid) { continue }
            if let app = NSRunningApplication(processIdentifier: pid), !app.isHidden, !app.isTerminated {
                if let bid = app.bundleIdentifier,
                   pinnedVisibleBundleIDs.contains(bid)
                    || ignoredBundleIDs.contains(bid)
                    || WindowDiscoveryService.builtInIgnoredBundleIDs.contains(bid) {
                    continue
                }
                app.hide()
                hiddenPIDs.insert(pid)
            }
        }
    }

    private func handleSelect(windowID: CGWindowID, isShiftHeld: Bool) {
        if isShiftHeld {
            handleCoStage(with: windowID)
            return
        }

        guard let targetWindow = knownWindows[windowID] else { return }
        let previousActive = lastActiveWindow
        let previousCoStage = coStageWindowIDs
        let targetScreen = screenFor(activeWindow: previousActive) ?? NSScreen.main ?? NSScreen.screens.first

        coStageWindowIDs.removeAll()
        hoveredWindowID = nil
        isSwitchingWindow = true

        let cardSize = sizePreset.size
        let shouldHideOld = hideOtherApps
        let preferredSize = rememberAppSizes ? targetWindow.bundleID.flatMap { rememberedSizes[$0] } : nil

        Task { @MainActor in
            var outgoingIDs: [CGWindowID] = []
            if let prev = previousActive, prev.id != targetWindow.id {
                outgoingIDs.append(prev.id)
            }
            for wid in previousCoStage where wid != targetWindow.id && !outgoingIDs.contains(wid) {
                outgoingIDs.append(wid)
            }

            if !outgoingIDs.isEmpty {
                let updated = await captureService.captureImmediately(windowIDs: outgoingIDs, targetSize: cardSize)
                for (id, img) in updated {
                    panels[id]?.model.thumbnail = img
                }
            }

            hiddenPIDs.remove(targetWindow.pid)
            actionService.focusAndOptionallyCenter(
                window: targetWindow,
                shouldCenter: centerOnClick,
                preferredSize: preferredSize,
                targetScreen: targetScreen
            )

            if shouldHideOld {
                var pidsToHide = Set<pid_t>()
                if let prev = previousActive, prev.pid != targetWindow.pid {
                    pidsToHide.insert(prev.pid)
                }
                for wid in previousCoStage {
                    if let pid = knownWindows[wid]?.pid, pid != targetWindow.pid {
                        pidsToHide.insert(pid)
                    }
                }
                hideApps(pidsToHide, excluding: [targetWindow.pid])
            }

            try? await Task.sleep(nanoseconds: 140_000_000)
            self.isSwitchingWindow = false
            self.syncLayout(animated: true)
            self.captureMissingThumbnails()
        }
    }

    /// Shift + Click or Context Menu: place active window and clicked window side-by-side in the center!
    private func handleCoStage(with windowID: CGWindowID) {
        guard let partnerWindow = knownWindows[windowID] else { return }
        guard let activeWindow = lastActiveWindow, activeWindow.id != partnerWindow.id else {
            handleSelect(windowID: windowID, isShiftHeld: false)
            return
        }
        guard let targetScreen = screenFor(activeWindow: activeWindow) else { return }

        hoveredWindowID = nil
        isSwitchingWindow = true
        coStageWindowIDs = [activeWindow.id, partnerWindow.id]

        Task { @MainActor in
            hiddenPIDs.remove(partnerWindow.pid)
            actionService.arrangeSideBySide(leftWindow: activeWindow, rightWindow: partnerWindow, on: targetScreen)

            try? await Task.sleep(nanoseconds: 140_000_000)
            self.isSwitchingWindow = false
            self.syncLayout(animated: true)
            self.captureMissingThumbnails()
        }
    }

    /// Spring-loaded drag hover: surface the hovered thumbnail's window without hiding the source window mid-drag.
    private func handleSpringLoad(windowID: CGWindowID) {
        guard let targetWindow = knownWindows[windowID] else { return }
        let targetScreen = screenFor(activeWindow: lastActiveWindow)
        isSwitchingWindow = true

        Task { @MainActor in
            hiddenPIDs.remove(targetWindow.pid)
            let preferredSize = rememberAppSizes ? targetWindow.bundleID.flatMap { rememberedSizes[$0] } : nil
            actionService.focusAndOptionallyCenter(
                window: targetWindow,
                shouldCenter: centerOnClick,
                preferredSize: preferredSize,
                targetScreen: targetScreen
            )
            try? await Task.sleep(nanoseconds: 400_000_000)
            self.isSwitchingWindow = false
            self.syncLayout(animated: true)
        }
    }

    private func handleCloseWindow(windowID: CGWindowID) {
        guard let window = knownWindows[windowID] else { return }
        _ = actionService.closeWindow(window)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.syncLayout(animated: true)
        }
    }

    private func handleDragChanged(windowID: CGWindowID, screenCenter: NSPoint) {
        draggedWindowID = windowID
        guard let screen = screenFor(activeWindow: lastActiveWindow) else { return }
        let changed = layoutEngine.moveWindow(
            windowID,
            toNearestSlotFor: screenCenter,
            activeFrame: lastActiveWindow?.frame,
            on: screen,
            config: currentLayoutConfig()
        )
        if changed {
            syncLayout(animated: true)
        }
    }

    private func handleDragEnded(windowID: CGWindowID, screenCenter: NSPoint) {
        if let screen = screenFor(activeWindow: lastActiveWindow) {
            layoutEngine.moveWindow(
                windowID,
                toNearestSlotFor: screenCenter,
                activeFrame: lastActiveWindow?.frame,
                on: screen,
                config: currentLayoutConfig()
            )
        }
        draggedWindowID = nil
        syncLayout(animated: true)
    }

    private func handleHover(windowID: CGWindowID, isHovering: Bool) {
        if isHovering {
            hoveredWindowID = windowID
        } else if hoveredWindowID == windowID {
            hoveredWindowID = nil
        }
        syncLayout(animated: true)
    }

    private func refreshDockBadges() {
        guard isEnabled else { return }
        let pids = Set(knownWindows.values.map(\.pid))
        let latest = badgeService.fetchBadges(for: pids)
        let previous = badgeByPID
        badgeByPID = latest

        for panel in panels.values {
            let pid = panel.model.windowInfo.pid
            let newBadge = latest[pid]
            let oldBadge = previous[pid]

            if panel.model.badgeLabel != newBadge {
                panel.model.badgeLabel = newBadge
                if shouldPulse(old: oldBadge, new: newBadge) {
                    panel.model.triggerPulse()
                }
            }
        }
    }

    private func shouldPulse(old: String?, new: String?) -> Bool {
        guard let new, !new.isEmpty else { return false }
        guard let old, !old.isEmpty else { return true }
        let oldNum = Int(old.filter(\.isNumber)) ?? 0
        let newNum = Int(new.filter(\.isNumber)) ?? 0
        return newNum > oldNum
    }

    /// Only captures panels that don't have a cached thumbnail yet (zero redundant ScreenCaptureKit work).
    private func captureMissingThumbnails() {
        guard isEnabled else { return }
        let missingIDs = panels.keys.filter { !captureService.hasCachedImage(for: $0) }
        let keepIDs = Set(knownWindows.keys)
        captureService.pruneCache(keeping: keepIDs)
        guard !missingIDs.isEmpty else { return }
        let cardSize = sizePreset.size

        Task { @MainActor in
            let updated = await captureService.refreshBackground(windowIDs: missingIDs, targetSize: cardSize)
            for (id, panel) in panels {
                if let img = updated[id] {
                    panel.model.thumbnail = img
                }
            }
        }
    }

    /// Used only when `hideOtherApps == false` to occasionally refresh visible orbit windows.
    private func captureVisibleThumbnailsIfNeeded() {
        guard isEnabled, !hideOtherApps else { return }
        let ids = Array(panels.keys)
        guard !ids.isEmpty else { return }
        let cardSize = sizePreset.size
        let keepIDs = Set(knownWindows.keys)

        Task { @MainActor in
            let updated = await captureService.refreshBackground(windowIDs: ids, targetSize: cardSize)
            captureService.pruneCache(keeping: keepIDs)
            for (id, panel) in panels {
                if let img = updated[id] {
                    panel.model.thumbnail = img
                }
            }
        }
    }

    private func screenFor(activeWindow: WindowInfo?) -> NSScreen? {
        if let frame = activeWindow?.frame {
            let center = NSPoint(x: frame.midX, y: frame.midY)
            if let match = NSScreen.screens.first(where: { $0.frame.contains(center) }) {
                return match
            }
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    // MARK: - AXObserver for real-time drag/resize reaction

    private func attachAXObserverIfNeeded(for pid: pid_t) {
        guard AXIsProcessTrusted() else { return }
        guard observedPID != pid else { return }

        detachAXObserver()

        var observer: AXObserver?
        let callback: AXObserverCallback = { _, _, notification, refcon in
            guard let refcon else { return }
            let notifName = notification as String
            let isContinuousDrag = (notifName == kAXMovedNotification || notifName == kAXResizedNotification)
            let controller = Unmanaged<StageController>.fromOpaque(refcon).takeUnretainedValue()
            DispatchQueue.main.async {
                if isContinuousDrag {
                    let now = CFAbsoluteTimeGetCurrent()
                    guard now - controller.lastAXGeometrySync >= 0.045 else { return }
                    controller.lastAXGeometrySync = now
                }
                controller.syncLayout(animated: true)
            }
        }

        let err = AXObserverCreate(pid, callback, &observer)
        guard err == .success, let observer else { return }

        let appElement = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        let notifications: [String] = [
            kAXMovedNotification,
            kAXResizedNotification,
            kAXFocusedWindowChangedNotification,
            kAXWindowCreatedNotification,
            kAXUIElementDestroyedNotification
        ]

        for notif in notifications {
            AXObserverAddNotification(observer, appElement, notif as CFString, refcon)
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        self.axObserver = observer
        self.observedPID = pid
    }

    private func detachAXObserver() {
        if let observer = axObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
            axObserver = nil
        }
        observedPID = nil
    }
}
