import SwiftUI

@main
struct ParanoidToolsApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("Paranoid Tools", id: "main") {
            RootView()
                .environment(model)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    Task { await model.refresh() }
                }
        }
        .defaultSize(width: 860, height: 620)

        // The menu bar half of ark-hub D-006: state at a glance and PANIC without opening the window.
        MenuBarExtra {
            MenuBarContent().environment(model)
        } label: {
            MenuBarLabel(snapshot: model.snapshot)
        }

        Settings {
            SettingsView().environment(model)
        }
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

    @MainActor func applicationDidFinishLaunching(_ notification: Notification) {
        // As a unit-test host the app must not grab the hotkey or send notifications.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        AppModel.shared.start()
    }

    /// Closing the window keeps the menu bar icon, the hotkey and the notifications alive.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
