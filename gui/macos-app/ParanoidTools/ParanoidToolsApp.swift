import SwiftUI

@main
struct ParanoidToolsApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Paranoid Tools", id: "main") {
            RootView()
                .environment(model)
                .task { await model.run() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    Task { await model.refresh() }
                }
        }
        .defaultSize(width: 860, height: 620)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// `-appearance dark|light` in the launch arguments — screenshots of both themes; otherwise follows macOS.
    func applicationWillFinishLaunching(_ notification: Notification) {
        switch UserDefaults.standard.string(forKey: "appearance") {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
    }
}
