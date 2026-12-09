// Overview: what is protected right now. Read-only — every change happens in the CLI, in Terminal.
import SwiftUI

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page(title: "Overview", subtitle: "What is protected right now") {
            if let s = model.snapshot {
                PageSection("Vault") {
                    LeaderRow(title: Text("State")) { VaultStateText(verdict: s.vault) }
                    LeaderRow(title: Text("Mount point")) { Text(verbatim: s.mountPoint) }
                    LeaderRow(title: Text("Container")) { Text(verbatim: abbreviatedPath(s.containerPath)) }
                }
                PageSection("Disk encryption") {
                    LeaderRow(title: Text(verbatim: "FileVault")) {
                        switch s.fileVaultOn {
                        case true?: Text("On")
                        case false?: Text("Off").foregroundStyle(Theme.danger)
                        case nil: Text("Unknown").foregroundStyle(Theme.warning)
                        }
                    }
                }
                PageSection("Guard") {
                    LeaderRow(title: Text(verbatim: "vaultwatch")) { GuardStateText(snapshot: s, readAt: model.readAt) }
                }
                PageSection("Installed") {
                    ForEach(ecosystemCLIs, id: \.self) { name in
                        LeaderRow(title: Text(verbatim: name)) {
                            if s.installed[name] == true { Text("Installed") }
                            else { Text("Not found").foregroundStyle(Theme.warning) }
                        }
                    }
                }
                HStack(spacing: 12) {
                    Button("Full audit") { runInTerminal("securetrash", ["check"]) }.buttonStyle(OutlineButtonStyle())
                        .disabled(s.cliPaths["securetrash"] == nil)
                    Button("Open the launcher") { runInTerminal("paranoid") }.buttonStyle(.link)
                        .disabled(s.cliPaths["paranoid"] == nil)
                    Spacer()
                }
                Note("This window only shows the state. Passwords and anything that changes your files are handled by the tools themselves, in Terminal.")
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }
}
