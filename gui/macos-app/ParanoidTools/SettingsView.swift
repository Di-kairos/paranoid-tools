// Settings: where the vault lives, the panic hotkey, opening at login, the status pace, the update check.
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsKey.vaultVolume) private var volume = ""
    @AppStorage(SettingsKey.vaultPath) private var path = ""
    @AppStorage(SettingsKey.panicHotkey) private var hotkey = HotkeyPreset.ctrlOptShiftP.rawValue
    @AppStorage(SettingsKey.pollSeconds) private var poll = 15.0
    @State private var updateCheck = AppModel.shared.updateCheckOn
    @State private var updateError = false
    private let pollPresets: [Double] = [5, 15, 30, 60, 300]
    /// .requiresApproval counts as "on": the person asked for it, macOS is waiting for their approval.
    @State private var atLogin = [.enabled, .requiresApproval].contains(SMAppService.mainApp.status)
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                TextField("Mount point", text: $volume, prompt: Text(verbatim: "/Volumes/SecretVault"))
                TextField("Container", text: $path, prompt: Text(verbatim: "~/SecureVault.sparsebundle"))
                Text("Leave empty for the securetrash defaults. Every command gets these paths, so the window and the tools look at one vault.")
                    .font(Theme.Font.caption).foregroundStyle(Theme.textSecondary)
            } header: { Text("Vault") }
            Section {
                Picker("Panic hotkey (press twice)", selection: $hotkey) {
                    Text(verbatim: "⌃⌥⇧P").tag(HotkeyPreset.ctrlOptShiftP.rawValue)
                    Text(verbatim: "⌃⌥⇧L").tag(HotkeyPreset.ctrlOptShiftL.rawValue)
                    Text("Off").tag(HotkeyPreset.off.rawValue)
                }
                if model.hotkeyRegistered == false {
                    Text("Taken by another app — is ParanoidBar still running?").foregroundStyle(Theme.warning)
                }
                Toggle("Open at login", isOn: $atLogin)
                if let e = loginError { Text(verbatim: e).foregroundStyle(Theme.warning) }
                // macOS may hold the login item until the person approves it in System Settings.
                if atLogin && SMAppService.mainApp.status == .requiresApproval {
                    HStack {
                        Text("macOS is waiting for your approval in Login Items.").foregroundStyle(Theme.warning)
                        Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                Picker("Refresh the status every", selection: $poll) {
                    Text("5 seconds").tag(5.0)
                    Text("15 seconds").tag(15.0)
                    Text("30 seconds").tag(30.0)
                    Text("1 minute").tag(60.0)
                    Text("5 minutes").tag(300.0)
                    // A value brought over from ParanoidBar (any 5…3600) stays visible and selected.
                    if !pollPresets.contains(poll) { Text("\(pollSeconds(poll)) seconds").tag(poll) }
                }
            } header: { Text("Background") }
            Section {
                Toggle("Check for updates once a day", isOn: $updateCheck)
                    .disabled(model.updateCheckForcedByEnv)
                if model.updateCheckForcedByEnv {
                    Text("Set by PARANOID_UPDATE_CHECK in the environment.").foregroundStyle(Theme.warning)
                }
                if updateError { Text("Could not save the answer.").foregroundStyle(Theme.warning) }
                Text("One request to github.com, made by the paranoid launcher. Off until you turn it on.")
                    .font(Theme.Font.caption).foregroundStyle(Theme.textSecondary)
            } header: { Text("Updates") }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .onChange(of: volume) { Task { await model.refresh() } }
        .onChange(of: path) { Task { await model.refresh() } }
        .onChange(of: hotkey) { model.applyHotkey() }
        .onChange(of: poll) { model.restartPolling() }
        .onChange(of: updateCheck) { _, on in
            guard on != model.updateCheckOn else { return }   // already so (or the revert below)
            updateError = !model.setUpdateCheck(on)
            if updateError { updateCheck = model.updateCheckOn }
        }
        .onChange(of: atLogin) { _, on in
            do {
                if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                loginError = nil
            } catch {
                loginError = error.localizedDescription
                atLogin = [.enabled, .requiresApproval].contains(SMAppService.mainApp.status)
            }
        }
    }
}
