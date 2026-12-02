import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var stageController: StageController?
    private var menuBarController: MenuBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let stage = StageController()
        let menuBar = MenuBarController(controller: stage)

        self.stageController = stage
        self.menuBarController = menuBar
    }

    func applicationWillTerminate(_ notification: Notification) {
        stageController?.stop()
    }
}

@main
struct OrbitStageMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
