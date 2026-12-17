// Menu bar: the app's key mark (template, follows the menu bar's colors) plus the guard countdown or ⚠.
import SwiftUI

struct MenuBarLabel: View {
    let snapshot: Snapshot?

    var body: some View {
        let v = snapshot?.vault
        let open = v == .open
        // TTL only over a really open vault (ParanoidBar P2-10).
        let ttl = open ? snapshot?.guardSession?.remaining : nil
        HStack(spacing: 2) {
            // R6: unknown (and "not read yet") gets a neutral glyph — no alarm, but never the closed lock.
            switch v {
            case .open?: Image(nsImage: KeyGlyph.image(.outline)).accessibilityLabel(Text("Vault open"))
            case .closed?: Image(nsImage: KeyGlyph.image(.solid)).accessibilityLabel(Text("Vault closed"))
            case .none?: Image(nsImage: KeyGlyph.image(.struck)).accessibilityLabel(Text("No vault"))
            case .unknown?, nil:
                Image(nsImage: KeyGlyph.image(.outline)).accessibilityLabel(Text("Vault state unknown"))
                Text(verbatim: "?").accessibilityHidden(true)
            }
            if let t = ttl { Text(verbatim: t == 0 ? "⚠" : formatDuration(t)) }
            else if open { Text(verbatim: "⚠") }
        }
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if let s = model.snapshot {
            Text("Vault: \(Text(verdictWord(s.vault)))")
            if let g = s.guardSession, s.vault == .open {
                if let r = g.remaining { Text("Guard: tries to close in \(formatDuration(r))") } else { Text("Guard: on, no time limit") }
            }
            Divider()
            if s.installed["securetrash"] == true {
                let (title, args) = vaultAction(s.vault)
                Button(title) { runInTerminal("securetrash", args, snapshot: s) }
            }
        }
        Button("PANIC NOW — hide and lock") { runInTerminal("panic", ["now", "--hard"]) }
            .disabled(model.snapshot?.cliPaths["panic"] == nil)
        Button("Open the launcher") { runInTerminal("paranoid") }
            .disabled(model.snapshot?.cliPaths["paranoid"] == nil)
        if !model.updateSummary.isEmpty {
            Button("Update available: \(model.updateSummary)") { runInTerminal("paranoid", ["update"]) }
                .disabled(model.snapshot?.cliPaths["paranoid"] == nil)
        }
        Divider()
        // A menu bar click does not activate the app (cooperative activation, macOS 14+): activate first,
        // or the window opens behind the frontmost app. SettingsLink is unreliable inside MenuBarExtra.
        Button("Open Paranoid Tools") {
            NSApp.activate()
            openWindow(id: "main")
            // Cooperative activation may leave another app in front; the window is raised regardless (seen in s70).
            DispatchQueue.main.async {
                for w in NSApp.windows where w.isVisible && (w.identifier?.rawValue.hasPrefix("main") ?? false) {
                    w.makeKeyAndOrderFront(nil); w.orderFrontRegardless()
                }
            }
        }
        Button("Settings…") {
            NSApp.activate()
            openSettings()
        }
        Divider()
        Button("Quit Paranoid Tools") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    private func verdictWord(_ v: VaultVerdict) -> LocalizedStringKey {
        switch v {
        case .open: "open"
        case .closed: "closed"
        case .none: "not created"
        case .unknown: "unknown"
        }
    }
}
