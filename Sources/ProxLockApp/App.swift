import SwiftUI

@main
struct ProxLockApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // An App needs one scene. The real Settings window is an AppKit window owned by AppModel
        // (see openSettings); a hidden extra keeps SwiftUI from restoring an empty "Settings" window.
        MenuBarExtra("BLEProxLock", systemImage: "circle", isInserted: .constant(false)) { EmptyView() }
    }
}

/// Owns the model and the AppKit status item. The menu bar item is AppKit, not `MenuBarExtra`:
/// a `.menu`-style MenuBarExtra re-evaluates its SwiftUI content on every published change and
/// never releases the observation-tracking records, which grew the footprint without bound.
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var statusItemController: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItemController = StatusItemController(model: model)
        model.updater.start()
    }
}
