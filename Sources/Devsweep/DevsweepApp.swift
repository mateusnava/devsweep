import AppKit
import DevsweepCore
import SwiftUI

@main
struct DevsweepApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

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
    func applicationDidFinishLaunching(_ notification: Notification) {
        // No Dock icon, also when started with `swift run` outside the app bundle
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationWillTerminate(_ notification: Notification) {
        Docker.shared.cleanupNow()
    }
}
