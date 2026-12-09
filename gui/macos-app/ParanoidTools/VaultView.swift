// Vault (securetrash): its state and the one action that fits it. Every button opens the command in
// Terminal — the password is typed there, and the delete confirmation is the CLI's own.
import SwiftUI

struct VaultView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page(title: "Vault", subtitle: "An encrypted disk image for files that must not leak") {
            if let s = model.snapshot {
                let ready = s.installed["securetrash"] == true
                PageSection("State") {
                    LeaderRow(title: Text("State")) { VaultStateText(verdict: s.vault) }
                    LeaderRow(title: Text("Mount point")) { Text(verbatim: s.mountPoint) }
                    LeaderRow(title: Text("Container")) { Text(verbatim: abbreviatedPath(s.containerPath)) }
                }
                PageSection("Actions") {
                    HStack(spacing: 12) {
                        let (title, command) = mainAction(s.vault)
                        Button(title) { runInTerminal(command, snapshot: s) }
                            .buttonStyle(OutlineButtonStyle())
                        Button("Full status") { runInTerminal("securetrash vault status", snapshot: s) }
                            .buttonStyle(.link)
                        Spacer()
                        // Deleting over an unknown state is not ours to offer — the launcher refuses it too.
                        if s.vault == .open || s.vault == .closed {
                            Button("Delete the vault…") { runInTerminal("paranoid delete-vault", snapshot: s) }
                                .buttonStyle(.link).foregroundStyle(Theme.danger)
                                .disabled(s.installed["paranoid"] != true)
                        }
                    }
                    .disabled(!ready)
                    .padding(.vertical, 6)
                    if ready {
                        Note("Each button opens Terminal. The password is typed there, never in this window.")
                    } else {
                        Note("securetrash is not installed. Install Paranoid Tools from the README first.")
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    /// The one action that fits the state. Unknown → ask the tool instead of guessing.
    private func mainAction(_ v: VaultVerdict) -> (LocalizedStringKey, String) {
        switch v {
        case .open: ("Close the vault", "securetrash vault close")
        case .closed: ("Open the vault", "securetrash vault open")
        // --open: someone who presses "Create" is asking for a disk, not for a container file (s55).
        case .none: ("Create a vault", "securetrash vault create --open")
        case .unknown: ("Ask securetrash", "securetrash vault status")
        }
    }
}

/// Vault verdict in words. R6: unknown is not an alarm, but it is named — never passed off as closed.
struct VaultStateText: View {
    let verdict: VaultVerdict
    var body: some View {
        switch verdict {
        case .open: Text("Open — data is reachable").foregroundStyle(Theme.danger)
        case .closed: Text("Closed")
        case .none: Text("Not created")
        case .unknown: Text("Unknown — the volume list could not be read").foregroundStyle(Theme.warning)
        }
    }
}

func abbreviatedPath(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
}
