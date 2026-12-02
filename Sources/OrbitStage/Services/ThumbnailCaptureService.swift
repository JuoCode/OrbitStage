import AppKit
import CoreGraphics
import ScreenCaptureKit

@MainActor
final class ThumbnailCaptureService: ObservableObject {
    private var cache: [CGWindowID: NSImage] = [:]
    private var isBackgroundRefreshing = false
    @Published private(set) var lastError: String?

    func hasCachedImage(for windowID: CGWindowID) -> Bool {
        cache[windowID] != nil
    }

    func cachedImage(for windowID: CGWindowID) -> NSImage? {
        cache[windowID]
    }

    func pruneCache(keeping validIDs: Set<CGWindowID>) {
        cache = cache.filter { validIDs.contains($0.key) }
    }

    /// Always executes capture without dropping (used right before hiding a window).
    func captureImmediately(windowIDs: [CGWindowID], targetSize: CGSize) async -> [CGWindowID: NSImage] {
        await performCapture(windowIDs: windowIDs, targetSize: targetSize)
    }

    /// Throttled periodic refresh for visible windows.
    func refreshBackground(windowIDs: [CGWindowID], targetSize: CGSize) async -> [CGWindowID: NSImage] {
        guard !isBackgroundRefreshing else { return cache }
        isBackgroundRefreshing = true
        defer { isBackgroundRefreshing = false }
        return await performCapture(windowIDs: windowIDs, targetSize: targetSize)
    }

    private func performCapture(windowIDs: [CGWindowID], targetSize: CGSize) async -> [CGWindowID: NSImage] {
        guard !windowIDs.isEmpty else { return cache }
        guard CGPreflightScreenCaptureAccess() else { return cache }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let wanted = Set(windowIDs)
            let scWindows = content.windows.filter { wanted.contains($0.windowID) }

            let scale: CGFloat = 2.0
            let maxPixelW = max(320, min(460, Int(targetSize.width * scale)))
            let maxPixelH = max(200, min(300, Int(targetSize.height * scale)))

            for scWindow in scWindows {
                let filter = SCContentFilter(desktopIndependentWindow: scWindow)
                let config = SCStreamConfiguration()
                config.showsCursor = false
                config.scalesToFit = true
                config.backgroundColor = .clear
                config.ignoreShadowsSingleWindow = true

                let winW = max(1, scWindow.frame.width)
                let winH = max(1, scWindow.frame.height)
                let aspect = winW / winH

                if CGFloat(maxPixelW) / CGFloat(maxPixelH) > aspect {
                    config.height = maxPixelH
                    config.width = max(1, Int(CGFloat(maxPixelH) * aspect))
                } else {
                    config.width = maxPixelW
                    config.height = max(1, Int(CGFloat(maxPixelW) / aspect))
                }

                do {
                    let cgImage = try await SCScreenshotManager.captureImage(
                        contentFilter: filter,
                        configuration: config
                    )
                    let nsImage = NSImage(
                        cgImage: cgImage,
                        size: NSSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
                    )
                    cache[scWindow.windowID] = nsImage
                    lastError = nil
                } catch {
                    lastError = error.localizedDescription
                }
            }
        } catch {
            lastError = error.localizedDescription
        }

        return cache
    }
}
