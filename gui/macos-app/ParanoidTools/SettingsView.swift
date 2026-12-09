// Settings: where the vault lives, the panic hotkey, opening at login.
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsKey.vaultVolume) private var volume = ""
    @AppStorage(SettingsKey.vaultPath) private var path = ""
    @AppStorage(SettingsKey.panicHotkey) private var hotkey = HotkeyPreset.ctrlOptShiftP.rawValue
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
            } header: { Text("Background") }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .onChange(of: volume) { Task { await model.refresh() } }
        .onChange(of: path) { Task { await model.refresh() } }
        .onChange(of: hotkey) { model.applyHotkey() }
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
