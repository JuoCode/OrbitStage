import AppKit
import SwiftUI

@MainActor
final class ThumbnailCardModel: ObservableObject {
    @Published var windowInfo: WindowInfo
    @Published var thumbnail: NSImage?
    @Published var appIcon: NSImage?
    @Published var badgeLabel: String?
    @Published var edge: DockEdge
    @Published var enable3DPerspective: Bool
    @Published var isPinnedVisible: Bool
    @Published var isHovered: Bool = false
    @Published var isDragging: Bool = false
    @Published var isDragTargeted: Bool = false
    @Published var isPushedOut: Bool = false
    @Published var isPulsing: Bool = false
    @Published var pulseNonce: Int = 0
    @Published var cardHeight: CGFloat
    @Published var stackIndex: Int = 0
    @Published var stackCount: Int = 1
    @Published var isStackExpanded: Bool = false

    init(
        windowInfo: WindowInfo,
        thumbnail: NSImage?,
        appIcon: NSImage?,
        edge: DockEdge,
        enable3DPerspective: Bool,
        isPinnedVisible: Bool,
        cardHeight: CGFloat = 136,
        stackIndex: Int = 0,
        stackCount: Int = 1,
        isStackExpanded: Bool = false,
        badgeLabel: String? = nil
    ) {
        self.windowInfo = windowInfo
        self.thumbnail = thumbnail
        self.appIcon = appIcon
        self.edge = edge
        self.enable3DPerspective = enable3DPerspective
        self.isPinnedVisible = isPinnedVisible
        self.cardHeight = cardHeight
        self.stackIndex = stackIndex
        self.stackCount = stackCount
        self.isStackExpanded = isStackExpanded
        self.badgeLabel = badgeLabel
    }

    func triggerPulse() {
        pulseNonce += 1
        isPulsing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) { [weak self] in
            self?.isPulsing = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.68) { [weak self] in
            self?.isPulsing = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.05) { [weak self] in
            self?.isPulsing = false
        }
    }
}

struct ThumbnailCardCallbacks {
    let onSelect: (_ isShiftHeld: Bool) -> Void
    let onCoStage: () -> Void
    let onTogglePinVisible: () -> Void
    let onIgnoreApp: () -> Void
    let onCloseWindow: () -> Void
    let onHoverChanged: (Bool) -> Void
    let onSpringLoad: () -> Void
    let onDragChanged: (_ screenCenter: NSPoint) -> Void
    let onDragEnded: (_ screenCenter: NSPoint) -> Void
}

/// Transparent AppKit click catcher that always accepts first mouse in non-activating panels,
/// ensuring clicks on the hover close button never get swallowed by SwiftUI tap/drag gestures.
struct FirstMouseClickOverlay: NSViewRepresentable {
    let onClick: () -> Void
    let onHoverChanged: (Bool) -> Void

    func makeNSView(context: Context) -> FirstMouseClickNSView {
        let view = FirstMouseClickNSView()
        view.onClick = onClick
        view.onHoverChanged = onHoverChanged
        return view
    }

    func updateNSView(_ nsView: FirstMouseClickNSView, context: Context) {
        nsView.onClick = onClick
        nsView.onHoverChanged = onHoverChanged
    }
}

final class FirstMouseClickNSView: NSView {
    var onClick: (() -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }

    override func mouseDown(with event: NSEvent) {
        // Consume mouseDown so parent card tap/drag gestures never see it
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onClick?()
        }
    }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct ThumbnailCardView: View {
    @ObservedObject var model: ThumbnailCardModel
    let callbacks: ThumbnailCardCallbacks
    let onPanelDragMoved: (_ screenPoint: NSPoint, _ isStart: Bool) -> NSPoint
    let onPanelDragFinished: () -> NSPoint

    @State private var didBeginDrag = false
    @State private var isCloseHovered = false

    private var tiltAngle: Double {
        guard model.enable3DPerspective, !model.isHovered, !model.isDragTargeted, !model.isDragging else { return 0 }
        switch model.edge {
        case .left: return 8
        case .right: return -8
        case .top: return -5
        case .bottom: return 5
        }
    }

    private var tiltAxis: (x: CGFloat, y: CGFloat, z: CGFloat) {
        switch model.edge {
        case .left, .right: return (0, 1, 0)
        case .top, .bottom: return (1, 0, 0)
        }
    }

    private var borderColor: Color {
        if model.isDragTargeted {
            return Color.accentColor
        }
        if model.isPulsing {
            return Color(nsColor: .systemRed).opacity(0.95)
        }
        if model.isHovered {
            return Color.accentColor.opacity(0.95)
        }
        return Color.white.opacity(0.24)
    }

    private var borderWidth: CGFloat {
        if model.isDragTargeted || model.isPulsing { return 2.5 }
        return model.isHovered ? 2.0 : 1.0
    }

    private var compactScale: CGFloat {
        min(1.0, max(0.62, model.cardHeight / 112.0))
    }

    private var titleIconSize: CGFloat {
        round(28 * compactScale)
    }

    private var titleFontSize: CGFloat {
        model.cardHeight < 86 ? 10.0 : 11.5
    }

    private var isCollapsedBehindCard: Bool {
        model.stackCount > 1 && !model.isStackExpanded && model.stackIndex > 0
    }

    private var cardScale: CGFloat {
        if model.isDragging || model.isDragTargeted { return 1.06 }
        if model.isPulsing { return 1.05 }
        if model.isHovered { return 1.03 }
        if isCollapsedBehindCard {
            let depth = CGFloat(min(model.stackIndex, 3))
            return max(0.88, 1.0 - 0.04 * depth)
        }
        return 1.0
    }

    private var cardOpacity: Double {
        if model.isHovered || model.isDragTargeted || model.isDragging { return 1.0 }
        var alpha = model.isPushedOut ? 0.82 : 1.0
        if isCollapsedBehindCard {
            let depth = Double(min(model.stackIndex, 3))
            alpha *= max(0.76, 1.0 - 0.08 * depth)
        }
        return alpha
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            // Card background & live preview
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.ultraThinMaterial)

                if let image = model.thumbnail {
                    Color.clear
                        .overlay(
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fill),
                            alignment: .top
                        )
                        .clipped()
                } else {
                    VStack(spacing: 6) {
                        if let icon = model.appIcon {
                            Image(nsImage: icon)
                                .resizable()
                                .frame(width: round(34 * compactScale), height: round(34 * compactScale))
                        }
                        Text(model.windowInfo.appName)
                            .font(.system(size: titleFontSize, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.bottom, 14)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            // Bottom title bar with app icon scaled cleanly for compact cards
            HStack(spacing: model.cardHeight < 86 ? 5 : 7) {
                if let icon = model.appIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: titleIconSize, height: titleIconSize)
                        .shadow(color: Color.black.opacity(0.35), radius: 2, x: 0, y: 1)
                }
                Text(model.windowInfo.displayTitle)
                    .font(.system(size: titleFontSize, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .shadow(color: Color.black.opacity(0.45), radius: 1, x: 0, y: 1)
                Spacer(minLength: 0)
                if model.stackCount > 1 && !model.isStackExpanded && model.stackIndex == 0 {
                    Text("\(model.stackCount)")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.white.opacity(0.24)))
                }
            }
            .padding(.horizontal, model.cardHeight < 86 ? 6 : 8)
            .padding(.vertical, model.cardHeight < 86 ? 4 : 6)
            .background(
                LinearGradient(
                    colors: [Color.black.opacity(0.0), Color.black.opacity(0.72)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .clipShape(
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 12,
                    bottomTrailingRadius: 12,
                    topTrailingRadius: 0,
                    style: .continuous
                )
            )
        }
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(borderColor, lineWidth: borderWidth)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard !model.isDragging else { return }
            let isShift = NSEvent.modifierFlags.contains(.shift)
            callbacks.onSelect(isShift)
        }
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { _ in
                    let mouse = NSEvent.mouseLocation
                    let isStart = !didBeginDrag
                    if isStart {
                        didBeginDrag = true
                        model.isDragging = true
                    }
                    let panelCenter = onPanelDragMoved(mouse, isStart)
                    callbacks.onDragChanged(panelCenter)
                }
                .onEnded { _ in
                    didBeginDrag = false
                    model.isDragging = false
                    let finalCenter = onPanelDragFinished()
                    callbacks.onDragEnded(finalCenter)
                }
        )
        // Top-left hover close button (AppKit first-mouse catcher so clicks are never swallowed by card tap/drag)
        .overlay(alignment: .topLeading) {
            if model.isHovered && !isCollapsedBehindCard {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(
                        Circle().fill(
                            isCloseHovered
                                ? Color(nsColor: .systemRed).opacity(0.92)
                                : Color.black.opacity(0.72)
                        )
                    )
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.4), lineWidth: 1))
                    .overlay(
                        FirstMouseClickOverlay(
                            onClick: {
                                callbacks.onCloseWindow()
                            },
                            onHoverChanged: { hovering in
                                isCloseHovered = hovering
                            }
                        )
                    )
                    .padding(.top, 6)
                    .padding(.leading, 6)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        // Top-right Dock notification badge
        .overlay(alignment: .topTrailing) {
            if let badge = model.badgeLabel, !badge.isEmpty {
                badgeView(text: badge)
                    .offset(x: 6, y: -6)
                    .allowsHitTesting(false)
            }
        }
        .shadow(
            color: model.isPulsing
                ? Color(nsColor: .systemRed).opacity(0.48)
                : Color.black.opacity(model.isHovered || model.isDragTargeted ? 0.38 : 0.24),
            radius: model.isHovered || model.isPulsing || model.isDragTargeted ? 11 : 6,
            x: 0,
            y: model.isHovered ? 5 : 3
        )
        .rotation3DEffect(.degrees(tiltAngle), axis: tiltAxis, perspective: 0.45)
        .scaleEffect(cardScale)
        .opacity(cardOpacity)
        .padding(10) // Room for shadow, 3D tilt, badge & pulse scale
        .contentShape(Rectangle())
        .onHover { hovering in
            if !hovering {
                isCloseHovered = false
            }
            if model.isHovered != hovering {
                model.isHovered = hovering
                callbacks.onHoverChanged(hovering)
            }
        }
        .contextMenu {
            Button(L10n.t("Switch to Window", "切换到此窗口")) {
                callbacks.onSelect(false)
            }
            Button(L10n.t("Co-Stage Side by Side (⇧ + Click)", "同台并排打开（⇧ + 点击）")) {
                callbacks.onCoStage()
            }
            Divider()
            Button(model.isPinnedVisible
                   ? L10n.t("Unpin Always Visible", "取消保持显示")
                   : L10n.t("Keep Always Visible (Don't Auto-Hide)", "保持显示（不自动隐藏此 App）")) {
                callbacks.onTogglePinVisible()
            }
            Button(L10n.t("Ignore App (Floating Utility)", "忽略此 App（浮窗/工具，不参与 Stage）")) {
                callbacks.onIgnoreApp()
            }
            Divider()
            Button(L10n.t("Close Window", "关闭此窗口"), role: .destructive) {
                callbacks.onCloseWindow()
            }
        }
        .animation(.easeOut(duration: 0.16), value: model.isHovered)
        .animation(.easeOut(duration: 0.18), value: model.isPushedOut)
        .animation(.spring(response: 0.28, dampingFraction: 0.65), value: model.isPulsing)
        .animation(.easeOut(duration: 0.16), value: model.isDragTargeted)
        .animation(.easeOut(duration: 0.20), value: model.enable3DPerspective)
        .animation(.easeOut(duration: 0.18), value: model.isStackExpanded)
        .animation(.easeOut(duration: 0.18), value: model.stackIndex)
    }

    @ViewBuilder
    private func badgeView(text: String) -> some View {
        let isDotOnly = (text == "•" || text == ".")
        if isDotOnly {
            Circle()
                .fill(Color(nsColor: .systemRed))
                .frame(width: 14, height: 14)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5))
                .shadow(color: Color.black.opacity(0.35), radius: 3, x: 0, y: 1)
        } else {
            Text(text)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, text.count <= 1 ? 0 : 6)
                .frame(minWidth: 20, minHeight: 20)
                .background(Capsule().fill(Color(nsColor: .systemRed)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5))
                .shadow(color: Color.black.opacity(0.35), radius: 3, x: 0, y: 1)
        }
    }
}

/// AppKit container view that detects dragged files/text hovering over a thumbnail
/// and triggers spring-loaded window switching after a short dwell (0.42s).
final class SpringLoadedDropView: NSView {
    var onDragStateChanged: ((Bool) -> Void)?
    var onSpringLoad: (() -> Void)?

    private var dwellWorkItem: DispatchWorkItem?
    private var didTriggerForCurrentDrag = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, .string, .URL, .tiff, .png])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        didTriggerForCurrentDrag = false
        onDragStateChanged?(true)

        dwellWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.didTriggerForCurrentDrag else { return }
            self.didTriggerForCurrentDrag = true
            self.onSpringLoad?()
        }
        dwellWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.42, execute: item)
        return .generic
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dwellWorkItem?.cancel()
        dwellWorkItem = nil
        onDragStateChanged?(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        dwellWorkItem?.cancel()
        dwellWorkItem = nil
        onDragStateChanged?(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dwellWorkItem?.cancel()
        dwellWorkItem = nil
        onDragStateChanged?(false)
        if !didTriggerForCurrentDrag {
            onSpringLoad?()
        }
        return false
    }
}

@MainActor
final class ThumbnailPanel: NSPanel {
    let windowID: CGWindowID
    let model: ThumbnailCardModel
    private let paddingOffset: CGFloat = 10
    private var lastTargetFrame: NSRect = .zero
    private var glideTimer: Timer?
    private var currentAnimatedFrame: NSRect = .zero
    private var dragStartMouse: NSPoint = .zero
    private var dragStartFrameOrigin: NSPoint = .zero

    init(
        windowInfo: WindowInfo,
        thumbnail: NSImage?,
        appIcon: NSImage?,
        edge: DockEdge,
        enable3DPerspective: Bool,
        isPinnedVisible: Bool,
        initialFrame: NSRect,
        stackIndex: Int = 0,
        stackCount: Int = 1,
        isStackExpanded: Bool = false,
        callbacks: ThumbnailCardCallbacks
    ) {
        self.windowID = windowInfo.id
        self.model = ThumbnailCardModel(
            windowInfo: windowInfo,
            thumbnail: thumbnail,
            appIcon: appIcon,
            edge: edge,
            enable3DPerspective: enable3DPerspective,
            isPinnedVisible: isPinnedVisible,
            cardHeight: initialFrame.height,
            stackIndex: stackIndex,
            stackCount: stackCount,
            isStackExpanded: isStackExpanded
        )

        let padded = initialFrame.insetBy(dx: -10, dy: -10)
        self.lastTargetFrame = padded
        self.currentAnimatedFrame = padded

        super.init(
            contentRect: padded,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.isFloatingPanel = true
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.hidesOnDeactivate = false
        self.ignoresMouseEvents = false
        self.acceptsMouseMovedEvents = true
        self.isMovableByWindowBackground = false

        let dropContainer = SpringLoadedDropView(frame: NSRect(origin: .zero, size: padded.size))
        dropContainer.autoresizingMask = [.width, .height]
        dropContainer.onDragStateChanged = { [weak self] isTargeted in
            Task { @MainActor in
                self?.model.isDragTargeted = isTargeted
                callbacks.onHoverChanged(isTargeted)
            }
        }
        dropContainer.onSpringLoad = {
            Task { @MainActor in
                callbacks.onSpringLoad()
            }
        }

        let rootView = ThumbnailCardView(
            model: model,
            callbacks: callbacks,
            onPanelDragMoved: { [weak self] mouseScreenPoint, isStart in
                guard let self else { return mouseScreenPoint }
                if isStart {
                    self.stopGlide()
                    self.dragStartMouse = mouseScreenPoint
                    self.dragStartFrameOrigin = self.frame.origin
                    self.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
                }
                let newOrigin = NSPoint(
                    x: round(self.dragStartFrameOrigin.x + (mouseScreenPoint.x - self.dragStartMouse.x)),
                    y: round(self.dragStartFrameOrigin.y + (mouseScreenPoint.y - self.dragStartMouse.y))
                )
                self.setFrameOrigin(newOrigin)
                self.currentAnimatedFrame = self.frame
                self.lastTargetFrame = self.frame
                return NSPoint(x: self.frame.midX, y: self.frame.midY)
            },
            onPanelDragFinished: { [weak self] in
                guard let self else { return .zero }
                self.level = .floating
                self.currentAnimatedFrame = self.frame
                return NSPoint(x: self.frame.midX, y: self.frame.midY)
            }
        )
        let hostingView = FirstMouseHostingView(rootView: rootView)
        hostingView.frame = dropContainer.bounds
        hostingView.autoresizingMask = [.width, .height]
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor

        dropContainer.addSubview(hostingView)
        self.contentView = dropContainer
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func update(
        windowInfo: WindowInfo,
        thumbnail: NSImage?,
        appIcon: NSImage?,
        edge: DockEdge,
        enable3DPerspective: Bool,
        isPinnedVisible: Bool,
        badgeLabel: String?,
        isPushedOut: Bool,
        stackIndex: Int,
        stackCount: Int,
        isStackExpanded: Bool
    ) {
        if model.windowInfo != windowInfo { model.windowInfo = windowInfo }
        if let thumbnail { model.thumbnail = thumbnail }
        if model.appIcon == nil, let appIcon { model.appIcon = appIcon }
        if model.edge != edge { model.edge = edge }
        if model.enable3DPerspective != enable3DPerspective { model.enable3DPerspective = enable3DPerspective }
        if model.isPinnedVisible != isPinnedVisible { model.isPinnedVisible = isPinnedVisible }
        if model.badgeLabel != badgeLabel { model.badgeLabel = badgeLabel }
        if model.isPushedOut != isPushedOut { model.isPushedOut = isPushedOut }
        if model.stackIndex != stackIndex { model.stackIndex = stackIndex }
        if model.stackCount != stackCount { model.stackCount = stackCount }
        if model.isStackExpanded != isStackExpanded { model.isStackExpanded = isStackExpanded }
    }

    func setStackElevated(_ elevated: Bool) {
        guard !model.isDragging else { return }
        let desiredLevel: NSWindow.Level = elevated
            ? NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
            : .floating
        if self.level != desiredLevel {
            self.level = desiredLevel
        }
    }

    func setZenHidden(_ hidden: Bool, animated: Bool) {
        let targetAlpha: CGFloat = hidden ? 0.0 : 1.0
        ignoresMouseEvents = hidden
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                self.animator().alphaValue = targetAlpha
            }
        } else {
            self.alphaValue = targetAlpha
        }
    }

    func moveTo(_ cardFrame: NSRect, animated: Bool) {
        if abs(model.cardHeight - cardFrame.height) > 2 {
            model.cardHeight = cardFrame.height
        }
        let padded = cardFrame.insetBy(dx: -paddingOffset, dy: -paddingOffset)

        let dx = abs(padded.origin.x - lastTargetFrame.origin.x)
        let dy = abs(padded.origin.y - lastTargetFrame.origin.y)
        let dw = abs(padded.size.width - lastTargetFrame.size.width)
        let dh = abs(padded.size.height - lastTargetFrame.size.height)
        guard dx > 1.5 || dy > 1.5 || dw > 1.5 || dh > 1.5 else { return }

        lastTargetFrame = padded

        if !animated {
            stopGlide()
            currentAnimatedFrame = padded
            self.setFrame(padded, display: true)
            return
        }

        if currentAnimatedFrame == .zero {
            currentAnimatedFrame = self.frame
        }
        startGlideIfNeeded()
    }

    private func startGlideIfNeeded() {
        guard glideTimer == nil else { return }
        glideTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.stepGlide()
            }
        }
        if let glideTimer {
            RunLoop.main.add(glideTimer, forMode: .common)
        }
    }

    private func stepGlide() {
        // Smooth ease-out exponential glide (~0.28s settle, zero stutter even if target updates mid-flight)
        let factor: CGFloat = 0.19
        let target = lastTargetFrame

        let nx = currentAnimatedFrame.origin.x + (target.origin.x - currentAnimatedFrame.origin.x) * factor
        let ny = currentAnimatedFrame.origin.y + (target.origin.y - currentAnimatedFrame.origin.y) * factor
        let nw = currentAnimatedFrame.size.width + (target.size.width - currentAnimatedFrame.size.width) * factor
        let nh = currentAnimatedFrame.size.height + (target.size.height - currentAnimatedFrame.size.height) * factor

        let remaining =
            abs(target.origin.x - nx) +
            abs(target.origin.y - ny) +
            abs(target.size.width - nw) +
            abs(target.size.height - nh)

        if remaining < 0.8 {
            currentAnimatedFrame = target
            self.setFrame(target, display: true)
            stopGlide()
        } else {
            let next = NSRect(x: nx, y: ny, width: nw, height: nh)
            currentAnimatedFrame = next
            self.setFrame(next, display: true)
        }
    }

    private func stopGlide() {
        glideTimer?.invalidate()
        glideTimer = nil
    }

    override func close() {
        stopGlide()
        super.close()
    }
}
