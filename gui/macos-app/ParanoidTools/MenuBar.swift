// Menu bar: a monochrome lock (template, follows the menu bar's colors) plus the guard countdown or ⚠.
import SwiftUI

struct MenuBarLabel: View {
    let snapshot: Snapshot?

    var body: some View {
        let open = snapshot?.vault == .open
        // TTL only over a really open vault (ParanoidBar P2-10).
        let ttl = open ? snapshot?.guardSession?.remaining : nil
        HStack(spacing: 2) {
            Image(systemName: open ? "lock.open.fill" : "lock.fill")
                .accessibilityLabel(open ? Text("Vault open") : Text("Vault closed"))
            if let t = ttl { Text(verbatim: t == 0 ? "⚠" : formatDuration(t)) }
            else if open { Text(verbatim: "⚠") }
        }
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let s = model.snapshot {
            Text("Vault: \(Text(verdictWord(s.vault)))")
            if let g = s.guardSession, s.vault == .open {
                if let r = g.remaining { Text("Guard: closes in \(formatDuration(r))") } else { Text("Guard: on, no time limit") }
            }
            Divider()
            if s.installed["securetrash"] == true {
                let (title, command) = vaultAction(s.vault)
                Button(title) { runInTerminal(command) }
            }
        }
        Button("PANIC NOW — hide and lock") { runInTerminal("panic now --hard") }
            .disabled(model.snapshot?.installed["panic"] != true)
        Divider()
        Button("Open Paranoid Tools") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        SettingsLink { Text("Settings…") }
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
