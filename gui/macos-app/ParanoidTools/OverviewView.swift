// Overview: what is protected right now. Read-only — every change happens in the CLI, in Terminal.
import SwiftUI

struct OverviewView: View {
    @State private var snapshot: Snapshot?
    @State private var readAt = Date()

    var body: some View {
        Page(title: "Overview", subtitle: "What is protected right now") {
            if let s = snapshot {
                PageSection("Vault") {
                    LeaderRow(title: Text("State")) { vaultText(s.vault) }
                    LeaderRow(title: Text("Mount point")) { Text(verbatim: s.mountPoint) }
                    LeaderRow(title: Text("Container")) { Text(verbatim: abbreviated(s.containerPath)) }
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
                    LeaderRow(title: Text(verbatim: "vaultwatch")) {
                        if let g = s.guardSession {
                            if let r = g.remaining {
                                // Ticks between reads: the countdown runs from the time of the last read.
                                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                                    let left = max(0, r - Int(ctx.date.timeIntervalSince(readAt)))
                                    Text("Closes in \(formatDuration(left))")
                                }
                            } else {
                                Text("On, no time limit")
                            }
                        } else {
                            Text("Off")
                        }
                    }
                }
                PageSection("Installed") {
                    ForEach(ecosystemCLIs, id: \.self) { name in
                        LeaderRow(title: Text(verbatim: name)) {
                            if s.installed[name] == true { Text("Installed") }
                            else { Text("Not found").foregroundStyle(Theme.warning) }
                        }
                    }
                }
                Note("This window only shows the state. Passwords and anything that changes your files are handled by the tools themselves, in Terminal.")
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task {
            // ponytail: fixed 15 s poll, as ParanoidBar's default; a setting when someone needs another pace.
            while !Task.isCancelled {
                let s = await Task.detached { readSnapshot() }.value
                snapshot = s
                readAt = Date()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    @ViewBuilder private func vaultText(_ v: VaultVerdict) -> some View {
        switch v {
        case .open: Text("Open — data is reachable").foregroundStyle(Theme.danger)
        case .closed: Text("Closed")
        case .none: Text("Not created")
        // R6: unknown is not an alarm, but it is named — never passed off as closed.
        case .unknown: Text("Unknown — the volume list could not be read").foregroundStyle(Theme.warning)
        }
    }

    private func abbreviated(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}
