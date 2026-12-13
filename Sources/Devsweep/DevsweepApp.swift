import AppKit
import DevsweepCore
import SwiftUI

@main
struct DevsweepApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            ContentView().environmentObject(model)
        } label: {
            Image(systemName: "internaldrive")
            if model.showFreeInMenuBar && !model.menuTitle.isEmpty {
                Text(model.menuTitle)
            }
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // No Dock icon, also when started with `swift run` outside the app bundle
        NSApp.setActivationPolicy(.accessory)
    }

    // Opening the app again shows its window: the menu bar icon can be
    // hidden behind the notch when the menu bar is full.
    @MainActor
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if window == nil {
            let view = ContentView().environmentObject(AppModel.shared)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Devsweep"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        Docker.shared.cleanupNow()
    }
}
