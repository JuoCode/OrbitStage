import AppKit
import SwiftUI

@MainActor
final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private let hostingController: NSHostingController<SettingsPopoverView>
    private let controller: StageController

    init(controller: StageController) {
        self.controller = controller
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        self.hostingController = NSHostingController(
            rootView: SettingsPopoverView(
                controller: controller,
                permissions: controller.permissions,
                launchAtLogin: controller.launchAtLogin
            )
        )
        super.init()

        hostingController.sizingOptions = [.preferredContentSize]

        if let button = statusItem.button {
            button.image = NSImage(
                systemSymbolName: "square.grid.3x3.middle.filled",
                accessibilityDescription: "OrbitStage"
            )
            button.image?.isTemplate = true
            button.action = #selector(togglePopover(_:))
            button.target = self
        }

        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = hostingController
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            controller.captureCenterTarget()
            controller.permissions.refresh()
            controller.launchAtLogin.refresh()
            hostingController.view.layoutSubtreeIfNeeded()
            let fitting = hostingController.view.fittingSize
            if fitting.width > 0 && fitting.height > 0 {
                popover.contentSize = fitting
            }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
