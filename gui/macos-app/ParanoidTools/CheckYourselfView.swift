// Экран «Check It Yourself» (бывший Verify): четыре блока контракта честности v1 по порядку — проверь сам,
// куда ходим в сеть, чего не обещаем, кто подписал. Только токены Theme; техника — под раскрытием «(for experts)».
import AppKit
import SwiftUI

/// Запуск проверки: скрипт из бандла, в Terminal. Скрипта в бандле нет — об этом говорим вслух, а не молчим.
@MainActor
func runReleaseCheck(_ check: ReleaseCheck) {
    guard let script = Bundle.main.path(forResource: "verify-releases", ofType: "sh") else {
        AppModel.shared.reportActionError(String(localized: "The check script is missing from this app."))
        return
    }
    runInTerminal("/bin/bash", [script] + check.arguments)
}

struct VerifyView: View {
    @Environment(AppModel.self) private var model
    @State private var versions: [String: String] = [:]
    private let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "…"

    var body: some View {
        Page(title: "Check It Yourself", subtitle: AppSection.verify.subtitle) {
            checkSection
            onlineSection
            limitsSection
            signedSection
        }
        .task {
            let found = await Task.detached { installedVersions() }.value
            versions = found
        }
    }

    // MARK: 1 · Проверь сам

    private var checkSection: some View {
        PageSection("1 · Check it yourself") {
            Note("Do not take our word for it: check the signatures yourself. Each check shows its result in plain text.")
            Note("Press each button once: the first checks the five tools, the second checks the published download of this app. A window with plain text opens — that is the Terminal app, and it is supposed to look like that. Do not type anything; just read the result. You can close it when you are done.")
            Note("Installed on this Mac:")
            LeaderRow(title: Text("This app")) { Text(verbatim: appVersion) }
            ForEach(ecosystemCLIs, id: \.self) { name in
                LeaderRow(title: Text(verbatim: name)) {
                    if let v = versions[name] { Text(verbatim: v) }
                    else if model.snapshot?.installed[name] == true { Text(verbatim: "…") }
                    else { Text("Not found").foregroundStyle(Theme.warning) }
                }
            }
            Note("The buttons below check the published downloads, not these installed copies.")
            Sub("Check the five tools")
            Note("A good result: every line starts with ✓ and the total says 5 ✓ and 0 ✗.")
            checkButton("Check the five tools", .tools)
            Note("If you see ✗, do not install that tool. If the line says “download failed”, check your connection and try once more. If it says “does NOT match the manifest” or “signature did NOT verify”, do not keep trying until it passes: tell the project (its address is on its GitHub page).")
            Expert("Details of the five-tools check (for experts)") {
                Note("What it checks: the files of the published releases of securetrash, vaultwatch, panic, ghostdraft and seedsplit on GitHub. It does not look at the copies installed on this Mac.")
                Note("Compared with: the project's signing key, built into this app. The project publishes the same key in its own repository (SECURITY.md and install.sh). There is no second, independent source for it yet.")
                Note("What you should see: for each tool a ✓ and “4/4” (all four signed files match), and at the end a total of 5 ✓ and 0 ✗. A ✗ means a file did not match or did not download. Do not install that tool.")
                Note("What it does not prove: that the code is good or safe — only that the files are the ones the project signed. Nor that these are the newest versions: the list of versions is fixed inside this app.")
            }
            Sub("Check this app's release")
            Note("This button checks the download of version 0.2.2 on GitHub. It does not look at the copy installed on this Mac. Versions 0.2.1 and older were published without our signature, so this check cannot cover them; they carry only Apple's.")
            Note("A good result: the first two lines — signature and version — start with ✓ and say “verified”. The third line, freshness, starts with ? and always says “could not verify”: this check cannot yet confirm which release is the newest. That alone does not mean something is wrong. A ? on the signature or version line is not a good result.")
            checkButton("Check this app's release", .app)
            Note("If signature or version says “could not verify”, check your connection and try once more. If it says “MISMATCH”, do not install that download and do not keep trying until it passes: tell the project (its address is on its GitHub page).")
            Expert("Details of the app-release check (for experts)") {
                Note("What it checks: the disk image of this app, version 0.2.2, on GitHub — its signature and checksum. On a Mac also Apple's signature and notarization (Apple's check for known harmful software) of the image and of the app inside, and that the app inside is Paranoid Tools, version 0.2.2.")
                Note("Compared with: the same signing key, and Apple's records for developer team TA24A89R8H, which macOS itself checks.")
                Note("What you should see: three results — signature, version, freshness — each “verified”, “MISMATCH” or “could not verify”, with the date. Signature and version should say “verified”. Freshness says “could not verify” for now: there is no trusted statement of which release is the newest. That is expected.")
                Note("What it does not prove: anything about the copy installed on this Mac — only about the published image. And not that it is the newest release.")
            }
            Expert("More about the checks (for experts)") {
                Note("Exit codes: the five-tools check ends with 0 when every tool passes and with 1 otherwise. The app-release check never ends with 0 today, because freshness cannot be verified: a good run ends with 2, and 1 means a mismatch. 2 is also used when the check could not be finished, so read the lines, not only the code.")
                Note("Rubis Music has its own check. It needs a small helper that this app does not contain, so there is no button here. Run it from a copy of the repository:")
                Code(CheckYourselfContent.rubisCommand)
            }
        }
    }

    private func checkButton(_ title: LocalizedStringKey, _ check: ReleaseCheck) -> some View {
        HStack {
            Button(title) { runReleaseCheck(check) }.buttonStyle(OutlineButtonStyle())
            Spacer()
        }
        .padding(.vertical, 6)
    }

    // MARK: 2 · Куда ходим в сеть

    private var onlineSection: some View {
        PageSection("2 · Where the app goes online") {
            Note("This app itself never connects to the internet: nothing in its code goes online. Only the programs it starts do. Below are the connections started from this window and by its check script; the tools you start from other screens are not listed here. The checks only download files; they send none of yours.")
            ForEach(Array(CheckYourselfContent.connections.enumerated()), id: \.offset) { _, c in
                VStack(alignment: .leading, spacing: 4) {
                    Sub(c.title)
                    Note(verbatim: Text("Address: \(c.host) (a download may be passed on to another GitHub server)"))
                    Note(c.when)
                    Note(c.avoid)
                    if let extra = c.extra { Note(extra) }
                }
            }
            HStack {
                SettingsLink { Text("Open Settings") }.buttonStyle(OutlineButtonStyle())
                Spacer()
            }
            .padding(.vertical, 6)
            Expert("What exactly is requested (for experts)") {
                Note("GitHub can pass a download on to another of its own servers; the script follows that. This app keeps no log of these connections.")
                ForEach(Array(CheckYourselfContent.connections.enumerated()), id: \.offset) { _, c in
                    VStack(alignment: .leading, spacing: 4) {
                        Sub(c.title)
                        Note(c.why)
                        Note(c.sent)
                    }
                }
            }
        }
    }

    // MARK: 3 · Чего не обещаем

    private var limitsSection: some View {
        PageSection("3 · What we don't promise") {
            Note("This app makes no backups and cannot undo anything. PANIC detaches the vault by force, and files left open in it can be damaged. A ghostdraft note is shredded when you close it. On a modern Mac disk, deleting or overwriting a file may not really erase it.")
            Note("The checks show that the files are the ones signed with the project's key, not that the software is safe. “Signed” does not mean “independently reviewed”: one person maintains the project.")
            Note("They cannot show that a release is the newest: a correctly signed old release can be shown to you again.")
            Expert("What this window stores, and a stronger check (for experts)") {
                Note("This window only shows what the tools report and starts them in Terminal. It does not check them itself. The state is refreshed every 15 seconds unless you change it in Settings, so it can be a few seconds old.")
                Note("It stores only its settings, in this app's own macOS preferences: where your vault is, the panic hotkey and how often to refresh. Once, it copies the same settings from the older ParanoidBar app if you had it. It stores no passwords, keys or vault contents, and does not use the Keychain (macOS's protected storage). Passwords are typed in Terminal; this window never sees them.")
                Note("If you turn on the update notice, it also keeps three small text files in the folder .cache/paranoid-tools in your home folder: your answer, the last result and what it already told you.")
                Note("A check started from inside this app uses the copy of the script that is inside this app. If this app were not genuine, its script could say anything. A check from a copy of the script you got separately proves more. Here is how:")
                Note("Paste these lines into the Terminal app. They need git, which macOS offers to install the first time.")
                Code(CheckYourselfContent.ownCopyCommand)
                CopyButton(title: "Copy Commands", value: CheckYourselfContent.ownCopyCommand)
            }
        }
    }

    // MARK: 4 · Кто подписал

    private var signedSection: some View {
        PageSection("4 · Who signed") {
            Note("This app: signed by us with an Apple Developer ID certificate, and checked by Apple for known harmful software (Apple calls this notarization). The second check above verifies this for the published download of version 0.2.2, not for the copy on your Mac.")
            Note("The five tools, and from version 0.2.2 the signed list of files of this app's release: signed with one key. It belongs to one person, the project's maintainer.")
            Note("If the key is stolen, there is no automatic cancellation: until you update, files signed with the stolen key would still pass these checks. The project says it would announce it at the top of its README and SECURITY.md.")
            Note("Versions 0.2.1 and older of this app have no signature of ours, only Apple's. The check here does not cover them.")
            Expert("The plan, the key and the identifiers (for experts)") {
                Note(verbatim: Text("Developer team \(CheckYourselfContent.teamID), app identifier \(CheckYourselfContent.bundleID)."))
                Note("The key is an Ed25519 key named releases@paranoid-tools. Its secret half is kept in the project's GitHub settings: whoever can publish a release tag there can make a valid signature.")
                Note("The plan in SECURITY.md: announce it at the top of SECURITY.md and README, make a new key, sign and publish the releases again, change the key built into the installers and this script, and keep the old fingerprint published as cancelled. Until you update, a stolen key still passes the check. This is a plan, not something already tried.")
                Note("The public key, as built into this app and into the script:")
                Code(CheckYourselfContent.pinnedKey, mono: true)
                Note("Its fingerprint (SHA-256):")
                Code(CheckYourselfContent.pinnedFingerprint, mono: true)
                Note("To see the fingerprint yourself, save the key line to a file named key.pub and run:")
                Code(CheckYourselfContent.fingerprintCommand)
                CopyButton(title: "Copy Key", value: CheckYourselfContent.pinnedKey)
            }
        }
    }
}

/// Раскрывающийся блок «для знатоков»: закрыт по умолчанию, внутри — те же Note/Code.
private struct Expert<Content: View>: View {
    let label: LocalizedStringKey
    @ViewBuilder var content: Content
    @State private var open = false
    init(_ label: LocalizedStringKey, @ViewBuilder content: () -> Content) { self.label = label; self.content = content() }
    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 10) { content }.padding(.top, 6)
        } label: { Text(label).font(Theme.Font.headline) }
    }
}

/// Подзаголовок внутри блока.
private struct Sub: View {
    let text: Text
    init(_ key: LocalizedStringKey) { text = Text(key) }
    var body: some View {
        text.font(Theme.Font.headline).foregroundStyle(Theme.textPrimary).padding(.top, 8)
            .accessibilityAddTraits(.isHeader).accessibilityHeading(.h3)
    }
}

/// Команда или ключ: выделяемые, переносятся; шрифт — токен numeric (моно там только цифры).
private struct Code: View {
    let value: String
    let mono: Bool
    init(_ value: String, mono: Bool = false) { self.value = value; self.mono = mono }
    var body: some View {
        // ASSUMPTION: Theme has no monospaced-letters token; key material gets .monospaced() so I, l and 1 differ. Owner decides.
        Text(verbatim: value).font(mono ? Theme.Font.numeric.monospaced() : Theme.Font.numeric).foregroundStyle(Theme.textSecondary)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}

/// Копирование: подпись на две секунды сменяется словом «Copied», и VoiceOver это произносит.
private struct CopyButton: View {
    let title: LocalizedStringKey
    let value: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            copied = true
            AccessibilityNotification.Announcement(String(localized: "Copied")).post()
            Task { try? await Task.sleep(for: .seconds(2)); copied = false }
        } label: { copied ? Text("Copied") : Text(title) }
        .buttonStyle(OutlineButtonStyle())
    }
}
