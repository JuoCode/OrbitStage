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

private struct PersistedWindowRecord: Codable, Equatable {
    let id: UInt32
    let pid: Int32
    let bundleID: String?
    let appName: String
    let title: String
    let x: Double
    let y: Double
    let width: Double
    let height: Double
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

    @Published var enableTopBottomSlots: Bool = false {
        didSet {
            UserDefaults.standard.set(enableTopBottomSlots, forKey: "OrbitStage.enableTopBottomSlots")
            if enableTopBottomSlots {
                layoutEngine.reset()
            }
            syncLayout(animated: true)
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
    @Published private(set) var windowCloseMessage: String?

    let permissions = PermissionsManager()
    let launchAtLogin = LaunchAtLoginManager()
    let captureService = ThumbnailCaptureService()

    private let discoveryService = WindowDiscoveryService()
    private let actionService = WindowActionService()
    private let badgeService = DockBadgeService()
    private let notificationMonitor = NotificationBannerMonitor()
    private let layoutEngine = OrbitLayoutEngine()
    private let hotKeyManager = GlobalHotKeyManager()

    private var panels: [CGWindowID: ThumbnailPanel] = [:]
    private var knownWindows: [CGWindowID: WindowInfo] = [:]
    private var lastPersistedWindowRecords: [PersistedWindowRecord] = []
    private var badgeByPID: [pid_t: String] = [:]
    private var notificationUnreadByPID: [pid_t: Int] = [:]
    private var hiddenPIDs: Set<pid_t> = []
    private var pendingHidePIDs: Set<pid_t> = []
    private var closingWindowIDs: Set<CGWindowID> = []
    private var coStageWindowIDs: Set<CGWindowID> = []
    private var rememberedSizes: [String: CGSize] = [:]
    private var pinnedAppNames: [String: String] = [:]
    private var ignoredAppNames: [String: String] = [:]

    private var lastActiveWindow: WindowInfo?
    private var hoveredWindowID: CGWindowID?
    private var expandedStackPID: pid_t?
    private var stackCollapseWorkItem: DispatchWorkItem?
    private var draggedWindowID: CGWindowID?
    private var isSwitchingWindow: Bool = false
    private var switchID = UUID()
    private var stageSession = UUID()
    private var centerTarget: NSRunningApplication?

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
        if defaults.object(forKey: "OrbitStage.enableTopBottomSlots") != nil {
            self.enableTopBottomSlots = defaults.bool(forKey: "OrbitStage.enableTopBottomSlots")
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

    private func restorePersistedWindows() {
        guard let data = UserDefaults.standard.data(forKey: "OrbitStage.persistedWindows"),
              let records = try? JSONDecoder().decode([PersistedWindowRecord].self, from: data) else {
            return
        }
        lastPersistedWindowRecords = records
        let aliveIDs = discoveryService.fetchAllAliveWindowIDs()
        for rec in records {
            let wid = CGWindowID(rec.id)
            let pid = pid_t(rec.pid)
            guard aliveIDs.contains(wid),
                  let app = NSRunningApplication(processIdentifier: pid),
                  !app.isTerminated else {
                continue
            }
            if let bid = rec.bundleID,
               ignoredBundleIDs.contains(bid) || WindowDiscoveryService.builtInIgnoredBundleIDs.contains(bid) {
                continue
            }
            if knownWindows[wid] == nil {
                knownWindows[wid] = WindowInfo(
                    id: wid,
                    pid: pid,
                    bundleID: rec.bundleID ?? app.bundleIdentifier,
                    appName: rec.appName,
                    title: rec.title,
                    frame: NSRect(x: rec.x, y: rec.y, width: rec.width, height: rec.height),
                    isActive: false
                )
            }
            if app.isHidden {
                hiddenPIDs.insert(pid)
            }
        }
    }

    private func persistKnownWindowsIfChanged() {
        guard !knownWindows.isEmpty else { return }
        let records = knownWindows.values
            .sorted { $0.id < $1.id }
            .map { w in
                PersistedWindowRecord(
                    id: UInt32(w.id),
                    pid: Int32(w.pid),
                    bundleID: w.bundleID,
                    appName: w.appName,
                    title: w.title,
                    x: Double(w.frame.origin.x),
                    y: Double(w.frame.origin.y),
                    width: Double(w.frame.size.width),
                    height: Double(w.frame.size.height)
                )
            }
        guard records != lastPersistedWindowRecords else { return }
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: "OrbitStage.persistedWindows")
            lastPersistedWindowRecords = records
        }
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

    func captureCenterTarget() {
        if let app = NSWorkspace.shared.frontmostApplication,
           app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            centerTarget = app
        }
    }

    func centerCurrentWindowNow() {
        actionService.centerFrontmostWindow(in: centerTarget)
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
        guard let targetID = candidates.first(where: { panels[$0] != nil }) else { return }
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
        restorePersistedWindows()
        installWorkspaceObservers()
        notificationMonitor.start { [weak self] tokens in
            self?.handleNotificationBanner(tokens: tokens)
        }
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
                self.notificationMonitor.attachIfNeeded()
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
        stageSession = UUID()
        switchID = UUID()
        isSwitchingWindow = false
        stopTimersAndObservers()
        notificationMonitor.stop()
        unhideAllHiddenApps()
        for panel in panels.values {
            panel.orderOut(nil)
            panel.close()
        }
        panels.removeAll()
        knownWindows.removeAll()
        notificationUnreadByPID.removeAll()
        closingWindowIDs.removeAll()
        coStageWindowIDs.removeAll()
        hoveredWindowID = nil
        expandedStackPID = nil
        stackCollapseWorkItem?.cancel()
        stackCollapseWorkItem = nil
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
                guard let self else { return }
                if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier {
                    self.notificationUnreadByPID.removeValue(forKey: frontPID)
                }
                guard !self.isSwitchingWindow else { return }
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
                self.notificationMonitor.attachIfNeeded()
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
        config.enableTopBottomSlots = enableTopBottomSlots
        return config
    }

    func syncLayout(animated: Bool) {
        guard isEnabled else { return }

        let (active, onScreenOthers) = discoveryService.fetchWindows(
            lastActiveWindowID: lastActiveWindow?.id,
            ignoredBundleIDs: ignoredBundleIDs
        )
        let aliveIDs = discoveryService.fetchAllAliveWindowIDs()

        if let active, !closingWindowIDs.contains(active.id) {
            knownWindows[active.id] = active
            hiddenPIDs.remove(active.pid)
            notificationUnreadByPID.removeValue(forKey: active.pid)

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
        for w in onScreenOthers where !closingWindowIDs.contains(w.id) {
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
            // If this app is currently visible (not hidden), drop any stale/phantom/closed window IDs not in AXStandardWindows
            if !app.isHidden {
                let validSet = visibleValidIDsByPID[info.pid] ?? []
                if !validSet.contains(id) {
                    return false
                }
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

        let allKnownIDs = Set(knownWindows.keys)
        let allKnownPIDs = Set(knownWindows.values.map(\.pid))
        notificationUnreadByPID = notificationUnreadByPID.filter { allKnownPIDs.contains($0.key) }
        if let expandedPID = expandedStackPID,
           screenWindows.filter({ $0.pid == expandedPID }).count <= 1 {
            expandedStackPID = nil
        }
        let placements = layoutEngine.computePlacements(
            for: screenWindows,
            allAliveWindowIDs: allKnownIDs,
            allAlivePIDs: allKnownPIDs,
            activeFrame: anchorFrame,
            hoveredWindowID: hoveredWindowID,
            expandedStackPID: expandedStackPID,
            draggedWindowID: draggedWindowID,
            on: targetScreen,
            config: currentLayoutConfig()
        )

        var metaByPID: [pid_t: (bundleID: String?, appName: String)] = [:]
        for info in knownWindows.values where metaByPID[info.pid] == nil {
            metaByPID[info.pid] = (info.bundleID, info.appName)
        }
        layoutEngine.persistCurrentLayout(metaByPID: metaByPID)
        persistKnownWindowsIfChanged()

        let windowByID = Dictionary(uniqueKeysWithValues: screenWindows.map { ($0.id, $0) })
        let validIDs = Set(placements.map(\.windowID))
        trackedWindowCount = validIDs.count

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
            let badge = effectiveBadge(for: info.pid)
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
                    isPushedOut: placement.isPushedOut,
                    stackIndex: placement.stackIndex,
                    stackCount: placement.stackCount,
                    isStackExpanded: placement.isStackExpanded
                )
                existing.setStackElevated(placement.isStackExpanded)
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
                    stackIndex: placement.stackIndex,
                    stackCount: placement.stackCount,
                    isStackExpanded: placement.isStackExpanded,
                    callbacks: callbacks
                )
                panel.model.badgeLabel = badge
                panel.model.isPushedOut = placement.isPushedOut
                panel.setStackElevated(placement.isStackExpanded)
                panel.setZenHidden(zenMode, animated: false)
                panel.orderFrontRegardless()
                panels[info.id] = panel
            }
        }

        // Enforce front-to-back z-ordering for multi-window stacks (stackIndex 0 always on top)
        for placement in placements where placement.stackCount > 1 {
            if placement.stackIndex == 0, let frontPanel = panels[placement.windowID] {
                let peers = placements
                    .filter { $0.pid == placement.pid && $0.stackIndex > 0 }
                    .sorted { $0.stackIndex > $1.stackIndex }
                for peer in peers {
                    panels[peer.windowID]?.orderFrontRegardless()
                }
                frontPanel.orderFrontRegardless()
            }
        }

        syncHiddenApps(visibleWindows: onScreenOthers)
        if hasNewPanels {
            captureMissingThumbnails()
        }
    }

    private func pidsWithCompleteThumbnailCoverage() -> Set<pid_t> {
        let windowsByPID = Dictionary(grouping: knownWindows.values, by: \.pid)
        return Set(windowsByPID.compactMap { pid, windows in
            windows.allSatisfy { panels[$0.id] != nil } ? pid : nil
        })
    }

    private func syncHiddenApps(visibleWindows: [WindowInfo]) {
        guard hideOtherApps, !isSwitchingWindow else { return }

        let coveredPIDs = pidsWithCompleteThumbnailCoverage()
        for pid in hiddenPIDs.subtracting(coveredPIDs) {
            NSRunningApplication(processIdentifier: pid)?.unhide()
            hiddenPIDs.remove(pid)
        }
        guard lastActiveWindow != nil else { return }

        let candidates = Set(visibleWindows.map(\.pid))
            .intersection(coveredPIDs)
            .subtracting(pendingHidePIDs)
        guard !candidates.isEmpty else { return }
        let missing = visibleWindows.filter {
            candidates.contains($0.pid) && !captureService.hasCachedImage(for: $0.id)
        }
        guard !missing.isEmpty, CGPreflightScreenCaptureAccess() else {
            hideCoveredApps(candidates)
            return
        }

        let capturingPIDs = Set(missing.map(\.pid))
        hideCoveredApps(candidates.subtracting(capturingPIDs))
        pendingHidePIDs.formUnion(capturingPIDs)
        let cardSize = sizePreset.size
        let session = stageSession
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        Task { @MainActor in
            let images = await captureService.captureImmediately(windowIDs: missing.map(\.id), targetSize: cardSize)
            pendingHidePIDs.subtract(capturingPIDs)
            guard stageSession == session,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmostPID else { return }
            for (id, image) in images {
                panels[id]?.model.thumbnail = image
            }
            hideCoveredApps(capturingPIDs)
        }
    }

    private func hideCoveredApps(_ candidates: Set<pid_t>) {
        guard isEnabled, hideOtherApps, !isSwitchingWindow else { return }
        let closingPIDs = Set(closingWindowIDs.compactMap { knownWindows[$0]?.pid })
        for pid in candidates.intersection(pidsWithCompleteThumbnailCoverage()).subtracting(closingPIDs) {
            guard pid != ProcessInfo.processInfo.processIdentifier,
                  pid != NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  pid != lastActiveWindow?.pid,
                  let app = NSRunningApplication(processIdentifier: pid),
                  !app.isHidden, !app.isTerminated else { continue }
            if let bid = app.bundleIdentifier,
               pinnedVisibleBundleIDs.contains(bid) || ignoredBundleIDs.contains(bid)
                || WindowDiscoveryService.builtInIgnoredBundleIDs.contains(bid) {
                continue
            }
            if app.hide() {
                hiddenPIDs.insert(pid)
            }
        }
    }

    private func handleSelect(windowID: CGWindowID, isShiftHeld: Bool) {
        if isShiftHeld {
            handleCoStage(with: windowID)
            return
        }

        guard isEnabled, let targetWindow = knownWindows[windowID] else { return }
        let previousActive = lastActiveWindow
        let previousCoStage = coStageWindowIDs
        let targetScreen = screenFor(activeWindow: previousActive) ?? NSScreen.main ?? NSScreen.screens.first

        coStageWindowIDs.removeAll()
        hoveredWindowID = nil
        expandedStackPID = nil
        stackCollapseWorkItem?.cancel()
        stackCollapseWorkItem = nil
        let requestID = beginSwitch()
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

        let cardSize = sizePreset.size
        let preferredSize = rememberAppSizes ? targetWindow.bundleID.flatMap { rememberedSizes[$0] } : nil

        Task { @MainActor in
            guard switchID == requestID else { return }
            var outgoingIDs: [CGWindowID] = []
            if let prev = previousActive, prev.id != targetWindow.id {
                outgoingIDs.append(prev.id)
            }
            for wid in previousCoStage where wid != targetWindow.id && !outgoingIDs.contains(wid) {
                outgoingIDs.append(wid)
            }

            if hideOtherApps, !outgoingIDs.isEmpty {
                let updated = await captureService.captureImmediately(windowIDs: outgoingIDs, targetSize: cardSize)
                guard switchID == requestID else { return }
                for (id, img) in updated {
                    panels[id]?.model.thumbnail = img
                }
            }

            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmostPID,
                  knownWindows[windowID] != nil else {
                finishSwitch(requestID)
                return
            }
            actionService.focusAndOptionallyCenter(
                window: targetWindow,
                shouldCenter: centerOnClick,
                preferredSize: preferredSize,
                targetScreen: targetScreen
            ) { [weak self] in
                self?.switchID == requestID
            }

            try? await Task.sleep(nanoseconds: 140_000_000)
            finishSwitch(requestID)
        }
    }

    /// Shift + Click or Context Menu: place active window and clicked window side-by-side in the center!
    private func handleCoStage(with windowID: CGWindowID) {
        guard isEnabled, let partnerWindow = knownWindows[windowID] else { return }
        guard let activeWindow = lastActiveWindow, activeWindow.id != partnerWindow.id else {
            handleSelect(windowID: windowID, isShiftHeld: false)
            return
        }
        guard let targetScreen = screenFor(activeWindow: activeWindow) else { return }

        hoveredWindowID = nil
        let requestID = beginSwitch()
        coStageWindowIDs = [activeWindow.id, partnerWindow.id]

        Task { @MainActor in
            guard switchID == requestID else { return }
            actionService.arrangeSideBySide(leftWindow: activeWindow, rightWindow: partnerWindow, on: targetScreen)

            try? await Task.sleep(nanoseconds: 140_000_000)
            finishSwitch(requestID)
        }
    }

    /// Spring-loaded drag hover: surface the hovered thumbnail's window without hiding the source window mid-drag.
    private func handleSpringLoad(windowID: CGWindowID) {
        guard isEnabled, let targetWindow = knownWindows[windowID] else { return }
        let targetScreen = screenFor(activeWindow: lastActiveWindow)
        let requestID = beginSwitch()

        Task { @MainActor in
            guard switchID == requestID else { return }
            let preferredSize = rememberAppSizes ? targetWindow.bundleID.flatMap { rememberedSizes[$0] } : nil
            actionService.focusAndOptionallyCenter(
                window: targetWindow,
                shouldCenter: centerOnClick,
                preferredSize: preferredSize,
                targetScreen: targetScreen
            ) { [weak self] in
                self?.switchID == requestID
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
            finishSwitch(requestID)
        }
    }

    private func beginSwitch() -> UUID {
        switchID = UUID()
        isSwitchingWindow = true
        return switchID
    }

    private func finishSwitch(_ requestID: UUID) {
        guard switchID == requestID else { return }
        isSwitchingWindow = false
        syncLayout(animated: true)
        captureMissingThumbnails()
    }

    private func isWindowStillOpen(_ window: WindowInfo) -> Bool {
        if let existsInAX = actionService.windowExistsInAX(window) {
            return existsInAX
        }
        return discoveryService.fetchAllAliveWindowIDs().contains(window.id)
    }

    private func handleCloseWindow(windowID: CGWindowID) {
        guard isEnabled, let window = knownWindows[windowID],
              closingWindowIDs.insert(windowID).inserted else { return }
        windowCloseMessage = nil
        let session = stageSession
        let previousFrontApp = NSWorkspace.shared.frontmostApplication

        Task { @MainActor in
            guard stageSession == session else { return }
            let targetApp = NSRunningApplication(processIdentifier: window.pid)
            let wasHidden = targetApp?.isHidden ?? false

            var result = actionService.closeWindow(window)
            if result == .permissionRequired {
                permissions.refresh()
                windowCloseMessage = L10n.t("Allow Accessibility to close windows from thumbnails.", "请授予辅助功能权限，以便从缩略图关闭窗口。")
                closingWindowIDs.remove(windowID)
                return
            }

            // If the target app is hidden and AX close failed/unavailable, unhide briefly and retry AX close
            if result != .requested, let app = targetApp, app.isHidden, !app.isTerminated {
                _ = app.unhide()
                for _ in 0..<4 where result != .requested {
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    guard stageSession == session else { return }
                    result = actionService.closeWindow(window)
                }
            }

            if result == .requested {
                try? await Task.sleep(nanoseconds: 220_000_000)
                guard stageSession == session else { return }
            }

            var stillExists = isWindowStillOpen(window)

            // Fallback for custom-chrome / Qt / WeChat / Electron windows that ignore background AXPress:
            // suppress auto-hide observers while briefly surfacing the exact window, waiting for macOS activation,
            // retrying AX close / posting Cmd+W, then restoring previous frontmost app.
            if stillExists {
                let wasSwitching = isSwitchingWindow
                isSwitchingWindow = true
                if actionService.surfaceWindowForClose(window) {
                    try? await Task.sleep(nanoseconds: 180_000_000)
                    guard stageSession == session else {
                        isSwitchingWindow = wasSwitching
                        return
                    }
                    if actionService.sendCmdWIfFrontmost(for: window) {
                        try? await Task.sleep(nanoseconds: 240_000_000)
                        guard stageSession == session else {
                            isSwitchingWindow = wasSwitching
                            return
                        }
                        stillExists = isWindowStillOpen(window)
                    }
                }
                if let prev = previousFrontApp,
                   !prev.isTerminated,
                   prev.processIdentifier != window.pid,
                   prev.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    NSApp.yieldActivation(to: prev)
                    prev.activate()
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                isSwitchingWindow = wasSwitching
            }

            if !stillExists {
                knownWindows.removeValue(forKey: windowID)
                if wasHidden, hideOtherApps, let app = targetApp, !app.isTerminated,
                   app.processIdentifier != previousFrontApp?.processIdentifier {
                    if app.hide() {
                        hiddenPIDs.insert(window.pid)
                    }
                }
            } else {
                windowCloseMessage = L10n.t("Could not close this window. Open it and close it in its app.", "无法关闭此窗口。请切换到该窗口，再从原 App 关闭。")
            }

            closingWindowIDs.remove(windowID)
            syncLayout(animated: true)
        }
    }

    private func handleDragChanged(windowID: CGWindowID, screenCenter: NSPoint) {
        draggedWindowID = windowID
        expandedStackPID = nil
        stackCollapseWorkItem?.cancel()
        stackCollapseWorkItem = nil
        guard let window = knownWindows[windowID],
              let screen = screenFor(activeWindow: lastActiveWindow) else { return }
        let changed = layoutEngine.moveWindow(
            windowID,
            pid: window.pid,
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
        if let window = knownWindows[windowID],
           let screen = screenFor(activeWindow: lastActiveWindow) {
            layoutEngine.moveWindow(
                windowID,
                pid: window.pid,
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
        let hoveredPID = knownWindows[windowID]?.pid

        if isHovering {
            hoveredWindowID = windowID
            stackCollapseWorkItem?.cancel()
            stackCollapseWorkItem = nil

            if let pid = hoveredPID {
                let stackPanelCount = panels.values.filter { $0.model.windowInfo.pid == pid }.count
                if stackPanelCount > 1 {
                    expandedStackPID = pid
                } else {
                    expandedStackPID = nil
                }
            }
            syncLayout(animated: true)
        } else {
            if hoveredWindowID == windowID {
                hoveredWindowID = nil
            }
            if let pid = hoveredPID, expandedStackPID == pid {
                // Grace delay so moving the cursor across the small gap between expanded cards keeps the fan open
                stackCollapseWorkItem?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    if let currentHovered = self.hoveredWindowID,
                       self.knownWindows[currentHovered]?.pid == pid {
                        return
                    }
                    if self.expandedStackPID == pid {
                        self.expandedStackPID = nil
                        self.syncLayout(animated: true)
                    }
                }
                stackCollapseWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
            } else {
                syncLayout(animated: true)
            }
        }
    }

    private func effectiveBadge(for pid: pid_t) -> String? {
        if let dockBadge = badgeByPID[pid], !dockBadge.isEmpty {
            return dockBadge
        }
        if let unread = notificationUnreadByPID[pid], unread > 0 {
            return unread > 99 ? "99+" : "\(unread)"
        }
        return nil
    }

    private func handleNotificationBanner(tokens: [String]) {
        guard isEnabled, !tokens.isEmpty else { return }

        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let activePID = lastActiveWindow?.pid

        // Build candidate app names for each tracked background PID
        var namesByPID: [pid_t: [String]] = [:]
        for info in knownWindows.values {
            let pid = info.pid
            guard pid != frontmostPID, pid != activePID else { continue }
            var names = namesByPID[pid] ?? []
            if !info.appName.isEmpty && !names.contains(info.appName) {
                names.append(info.appName)
            }
            if let app = NSRunningApplication(processIdentifier: pid) {
                if let loc = app.localizedName, !loc.isEmpty, !names.contains(loc) {
                    names.append(loc)
                }
                if let bundleName = app.bundleURL?.deletingPathExtension().lastPathComponent,
                   !bundleName.isEmpty, !names.contains(bundleName) {
                    names.append(bundleName)
                }
            }
            namesByPID[pid] = names
        }

        // Match longest app name first so short names don't falsely collide
        let candidates: [(pid: pid_t, name: String)] = namesByPID
            .flatMap { pid, names in names.map { (pid: pid, name: $0) } }
            .sorted { $0.name.count > $1.name.count }

        let loweredTokens = tokens.map { $0.lowercased() }
        var matchedPID: pid_t?

        // Pass 1: exact token match (e.g. AXStaticText "Claude" / "Antigravity" / "Codex")
        for candidate in candidates {
            let needle = candidate.name.lowercased()
            if loweredTokens.contains(needle) {
                matchedPID = candidate.pid
                break
            }
        }

        // Pass 2: prefix match with word/punctuation boundary (e.g. "Claude, Task finished")
        if matchedPID == nil {
            let boundaries: [String] = [",", "，", " ", ":", "：", "—", "-", "|", "通知", "notification"]
            outer: for candidate in candidates {
                let needle = candidate.name.lowercased()
                guard needle.count >= 2 else { continue }
                for token in loweredTokens where token.hasPrefix(needle) {
                    let remainder = String(token.dropFirst(needle.count))
                    if remainder.isEmpty || boundaries.contains(where: { remainder.hasPrefix($0) }) {
                        matchedPID = candidate.pid
                        break outer
                    }
                }
            }
        }

        guard let pid = matchedPID else { return }
        notificationUnreadByPID[pid, default: 0] += 1
        let updatedBadge = effectiveBadge(for: pid)

        for panel in panels.values where panel.model.windowInfo.pid == pid {
            panel.model.badgeLabel = updatedBadge
            panel.model.triggerPulse()
        }
    }

    private func refreshDockBadges() {
        guard isEnabled else { return }
        let pids = Set(knownWindows.values.map(\.pid))
        let latest = badgeService.fetchBadges(for: pids)
        let previous = badgeByPID
        badgeByPID = latest

        for panel in panels.values {
            let pid = panel.model.windowInfo.pid
            let newBadge = effectiveBadge(for: pid)
            let oldDockBadge = previous[pid]

            if panel.model.badgeLabel != newBadge {
                panel.model.badgeLabel = newBadge
                if shouldPulse(old: oldDockBadge, new: latest[pid]) {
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
