// Every action runs in Terminal.app: the person sees the tool's real output and types the password into the
// CLI itself — never into this window. Ported from ParanoidBar's runInTerminal, hardened after the s70 review.
import Foundation

/// Shell single-quote: inner `'` become `'\''`.
func shellQuote(_ s: String) -> String {
    "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

/// A path with a control character (a newline above all) cannot be handed to an interactive shell safely:
/// refuse it rather than hope the quoting holds.
func hasControlCharacters(_ s: String) -> Bool {
    s.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
}

/// Terminal starts a fresh shell that does not inherit this app's environment, so the vault paths travel with
/// the command — both of them: without ST_VAULT_PATH, open/create/delete would hit the default container while
/// the window shows another. VW_STATE_DIR travels too when set, or a guard would be recorded where the window
/// does not look.
func terminalCommand(executable: String, args: [String], volume: String, path: String, vwStateDir: String? = nil) -> String {
    var env = "ST_VAULT_VOLUME=\(shellQuote(volume)) ST_VAULT_PATH=\(shellQuote(path)) "
    if let d = vwStateDir { env += "VW_STATE_DIR=\(shellQuote(d)) " }
    return env + ([executable] + args).map(shellQuote).joined(separator: " ")
}

/// AppleScript for `do script`: backslashes escaped BEFORE quotes (shellQuote can introduce a `\`).
func terminalScript(_ full: String) -> String {
    let escaped = full.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    return "tell application \"Terminal\"\n  activate\n  do script \"\(escaped)\"\nend tell"
}

/// The moment of the click travels with a panic command: panic's own stopwatch starts only after Terminal,
/// the shell and the script are up, and would flatter us (audit 2026-09-07, §16.4). Wall-clock ms.
func withPanicTrigger(tool: String, args: [String], now: Date = Date()) -> [String] {
    guard tool == "panic", args.first == "now", !args.contains("--trigger-ms") else { return args }
    return args + ["--trigger-ms", String(Int(now.timeIntervalSince1970 * 1000))]
}

/// Runs `tool args…` in Terminal against the vault the window is SHOWING: the snapshot the button was drawn
/// from (or the latest one), so a button always acts on what is on screen. `tool` is an ecosystem CLI name (run
/// by its absolute path) or an absolute executable path. Any failure to hand the command over is said out loud
/// — a PANIC that silently did not start is the worst outcome here.
@MainActor
func runInTerminal(_ tool: String, _ args: [String] = [], snapshot: Snapshot? = nil) {
    let model = AppModel.shared
    let snap = snapshot ?? model.snapshot
    let (volume, path) = snap.map { ($0.mountPoint, $0.containerPath) } ?? vaultLocation()
    let stateDir = snap?.stateDir ?? effectiveStateDir()
    // A button drawn for vault A, clicked after the window switched to vault B (a Settings change): refuse and
    // let the person look again, rather than act on a vault that is no longer on screen.
    let live = vaultLocation()
    if let shown = snapshot,
       shown.mountPoint != live.mount || shown.containerPath != live.container
        || (model.snapshot.map { $0.mountPoint != shown.mountPoint || $0.containerPath != shown.containerPath } ?? false) {
        model.reportActionError(String(localized: "The vault in Settings changed. Check the screen and press again."))
        return
    }
    // Before the first poll lands (a hotkey pressed right after login), look the tool up now.
    let executable = tool.hasPrefix("/") ? tool : (snap?.cliPaths[tool] ?? findCLIs()[tool])
    guard let executable else {
        model.reportActionError(String(localized: "\(tool) is not installed. Install Paranoid Tools from the README first."))
        return
    }
    let finalArgs = withPanicTrigger(tool: tool, args: args)
    guard [volume, path, stateDir, executable].allSatisfy(isUsablePath), !finalArgs.contains(where: hasControlCharacters) else {
        model.reportActionError(String(localized: "A vault path in Settings is not a full path (starting with /) or contains a control character. Fix it in Settings."))
        return
    }
    let full = terminalCommand(executable: executable, args: finalArgs, volume: volume, path: path, vwStateDir: stateDir)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", terminalScript(full)]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    // Exit status is checked off the main thread. Non-zero = Terminal did not take the command (most often:
    // Automation permission for Terminal was refused in System Settings).
    p.terminationHandler = { proc in
        guard proc.terminationStatus != 0 else { return }
        Task { @MainActor in
            AppModel.shared.reportActionError(String(localized: "Terminal did not accept the command. Allow Paranoid Tools to control Terminal in System Settings → Privacy & Security → Automation."))
        }
    }
    do { try p.run() } catch {
        model.reportActionError(String(localized: "Terminal did not accept the command. Allow Paranoid Tools to control Terminal in System Settings → Privacy & Security → Automation."))
    }
}
