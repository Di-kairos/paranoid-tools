// The other tools' screens. Same shape everywhere: what the tool does, what it does NOT promise, and buttons
// that open the real command in Terminal. Secrets are typed into the CLI there, never into this window.
import SwiftUI

/// Buttons for one tool, or an honest line if it is not installed.
struct ToolActions<Content: View>: View {
    let tool: String
    @ViewBuilder var content: Content
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.snapshot?.installed[tool] == true {
            HStack(spacing: 12) { content; Spacer() }.padding(.vertical, 6)
        } else {
            Note(verbatim: Text("\(tool) is not installed. Install Paranoid Tools from the README first."))
        }
    }
}

struct GuardView: View {
    @Environment(AppModel.self) private var model
    @State private var ttl = "1h"
    private let ttls: [(String, LocalizedStringKey)] = [("30m", "30 minutes"), ("1h", "1 hour"), ("2h", "2 hours"),
                                                       ("4h", "4 hours"), ("", "No timer — until I close it")]

    var body: some View {
        Page(title: AppSection.guardian.title, subtitle: AppSection.guardian.subtitle) {
            if let s = model.snapshot {
                PageSection("State") {
                    LeaderRow(title: Text("Vault")) { VaultStateText(verdict: s.vault) }
                    LeaderRow(title: Text("Guard")) { GuardStateText(snapshot: s, readAt: model.readAt) }
                }
                PageSection("Actions") {
                    ToolActions(tool: "vaultwatch") {
                        if s.guardUnknown {
                            // Start/Stop over an unknown guard state could stack a second session: ask instead.
                            Button("Guard status") { runInTerminal("vaultwatch", ["status"], snapshot: s) }.buttonStyle(OutlineButtonStyle())
                        } else if s.vault != .open {
                            Text("Open the vault first — only an open vault can be guarded.").foregroundStyle(Theme.textSecondary)
                        } else if s.guardSession != nil {
                            Button("Stop guarding") { runInTerminal("vaultwatch", ["stop", s.mountPoint], snapshot: s) }.buttonStyle(OutlineButtonStyle())
                        } else {
                            Picker("Close after", selection: $ttl) {
                                ForEach(ttls, id: \.0) { Text($0.1).tag($0.0) }
                            }
                            .fixedSize()
                            Button("Guard the vault") {
                                runInTerminal("vaultwatch", ["start"] + (ttl.isEmpty ? [] : ["--ttl", ttl]) + [s.mountPoint], snapshot: s)
                            }
                            .buttonStyle(OutlineButtonStyle())
                        }
                    }
                }
                PageSection("What it does") {
                    Note("While the vault is guarded, Spotlight does not index it, Time Machine skips it, and cloud sync is checked. When the time is up, the guard tries to close the vault; files still open in it can keep it open. Stopping restores everything and prints a report.")
                }
            }
        }
    }
}

/// Guard state with a live countdown from the time of the last read.
struct GuardStateText: View {
    let snapshot: Snapshot
    let readAt: Date
    var body: some View {
        // R6: over an unknown vault the guard is unknown too — never a calm "Off".
        if snapshot.vault == .unknown || snapshot.guardUnknown {
            Text("Unknown").foregroundStyle(Theme.warning)
        } else if let g = snapshot.guardSession, snapshot.vault == .open {
            if let r = g.remaining {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let left = max(0, r - Int(ctx.date.timeIntervalSince(readAt)))
                    // vaultwatch tries to close without --force: open files can keep the vault open past its time.
                    // "Still open" only on a read taken AFTER the deadline (r == 0); a local countdown that just
                    // reached zero has not seen the result yet.
                    if r == 0 { Text("Time is up — the vault is still open").foregroundStyle(Theme.danger) }
                    else if left == 0 { Text("Time is up — checking…") }
                    else { Text("Tries to close in \(formatDuration(left))") }
                }
            } else {
                Text("On, no time limit")
            }
        } else {
            Text("Off")
        }
    }
}

struct DraftView: View {
    var body: some View {
        Page(title: AppSection.draft.title, subtitle: AppSection.draft.subtitle) {
            PageSection("Actions") {
                ToolActions(tool: "ghostdraft") {
                    Button("Write a note") { runInTerminal("ghostdraft", ["new"]) }.buttonStyle(OutlineButtonStyle())
                    Button("Look at pasted text") { runInTerminal("ghostdraft", ["pipe"]) }.buttonStyle(.link)
                }
            }
            PageSection("What it does") {
                Note("The note lives in the open vault or in a RAM disk. When you close the editor, the file is shredded and the editor history is cleaned. Pasted text is shown in Terminal and written nowhere.")
            }
            PageSection("What it does not promise") {
                Note("macOS may still keep a copy in swap or in Terminal's scrollback. ghostdraft names these places instead of promising zero traces.")
            }
        }
    }
}

struct SharesView: View {
    var body: some View {
        Page(title: AppSection.shares.title, subtitle: AppSection.shares.subtitle) {
            PageSection("Actions") {
                ToolActions(tool: "seedsplit") {
                    Button("Split a secret") { runInTerminal("seedsplit", ["split"]) }.buttonStyle(OutlineButtonStyle())
                    Button("Combine shares") { runInTerminal("seedsplit", ["combine"]) }.buttonStyle(.link)
                    Button("Recovery drill") { runInTerminal("seedsplit", ["verify"]) }.buttonStyle(.link)
                        .help("Checks that your shares still rebuild the secret, without showing it")
                }
            }
            PageSection("What it does") {
                Note("By default the secret becomes 3 shares, and any 2 of them rebuild it. Keep them in different places: one share alone reveals nothing. The recovery drill checks that your shares still work, without printing the secret.")
            }
            PageSection("What it does not promise") {
                Note("Shares are only as safe as the places you keep them. seedsplit does not work with SLIP-39 or hardware wallets yet.")
            }
        }
    }
}

struct PanicView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page(title: AppSection.panic.title, subtitle: AppSection.panic.subtitle) {
            PageSection("Actions") {
                ToolActions(tool: "panic") {
                    Button("PANIC NOW") { runInTerminal("panic", ["now", "--hard"]) }
                        .buttonStyle(OutlineButtonStyle(color: Theme.danger))
                    Button("What would happen") { runInTerminal("panic", ["status"]) }.buttonStyle(.link)
                }
            }
            PageSection("Hotkey") {
                LeaderRow(title: model.hotkeyPreset == .off ? Text("Panic hotkey") : Text(verbatim: model.hotkeyPreset.symbol + " ×2")) {
                    switch model.hotkeyRegistered {
                    case true?: Text("On")
                    case false?: Text("Taken by another app").foregroundStyle(Theme.warning)
                    case nil: Text("Off")
                    }
                }
                Note("Press it twice within 2 seconds: the second press is the confirmation. It works from any app. Turn it off in Settings.")
                // macOS lets two apps register the same combination: with ParanoidBar running too, one double press
                // would start panic twice. Seen live in s70.
                if paranoidBarRunning() {
                    Note("ParanoidBar is running and may listen for the same key. Quit ParanoidBar: this app replaces it.")
                }
            }
            PageSection("What it does") {
                Note("Detaches the vault and other disk images, clears the clipboard, stops cloud sync and locks the screen.")
            }
            PageSection("What it does not promise") {
                Note("panic hides and locks — it destroys nothing. Files left open in the vault may be damaged by the forced detach: that is the price of speed.")
            }
        }
    }
}

struct VerifyView: View {
    @Environment(AppModel.self) private var model
    @State private var versions: [String: String] = [:]

    var body: some View {
        Page(title: AppSection.verify.title, subtitle: AppSection.verify.subtitle) {
            PageSection("Installed") {
                ForEach(ecosystemCLIs, id: \.self) { name in
                    LeaderRow(title: Text(verbatim: name)) {
                        if let v = versions[name] { Text(verbatim: v) }
                        else if model.snapshot?.installed[name] == true { Text(verbatim: "…") }
                        else { Text("Not found").foregroundStyle(Theme.warning) }
                    }
                }
            }
            PageSection("Actions") {
                HStack {
                    Button("Check the published releases") {
                        if let script = Bundle.main.path(forResource: "verify-releases", ofType: "sh") {
                            runInTerminal("/bin/bash", [script])
                        }
                    }
                    .buttonStyle(OutlineButtonStyle())
                    Spacer()
                }
                .padding(.vertical, 6)
                Note("Downloads each tool's release from github.com and checks its Ed25519 signature and checksums in Terminal. This is the only action here that goes online, and only when you press it. install.sh checks the same signature when it installs the tools.")
            }
        }
        .task {
            let found = await Task.detached { installedVersions() }.value
            versions = found
        }
    }
}

/// `<tool> version` → "0.5.12" (the tool's own answer, last word of the first line). Read-only.
func installedVersions() -> [String: String] {
    let fm = FileManager.default
    let dirs = cliSearchDirs(path: ProcessInfo.processInfo.environment["PATH"], home: fm.homeDirectoryForCurrentUser.path)
    var out: [String: String] = [:]
    for name in ecosystemCLIs {
        guard let bin = dirs.map({ $0 + "/" + name }).first(where: fm.isExecutableFile(atPath:)) else { continue }
        let arg = name == "paranoid" ? "--version" : "version"
        if let v = parseVersion(capture(bin, [arg])) { out[name] = v }
    }
    return out
}

func parseVersion(_ output: String) -> String? {
    guard let first = output.split(separator: "\n").first, let last = first.split(separator: " ").last,
          last.first?.isNumber == true else { return nil }
    return String(last)
}

/// The menu-bar app this window replaces (bundle id from gui/macos/build.sh).
func paranoidBarRunning() -> Bool {
    !NSRunningApplication.runningApplications(withBundleIdentifier: "com.di-kairos.paranoidbar").isEmpty
}
