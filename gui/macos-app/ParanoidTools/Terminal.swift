// Every action runs in Terminal.app: the person sees the tool's real output and types the password into the
// CLI itself — never into this window. Ported from ParanoidBar's runInTerminal.
import Foundation

/// Shell single-quote: inner `'` become `'\''`.
func shellQuote(_ s: String) -> String {
    "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

/// Terminal starts a fresh shell that does not inherit this app's environment. Both variables are needed:
/// without ST_VAULT_PATH, open/create/delete would hit the default container while the window shows another.
func terminalCommand(_ command: String, volume: String, path: String) -> String {
    "ST_VAULT_VOLUME=\(shellQuote(volume)) ST_VAULT_PATH=\(shellQuote(path)) " + command
}

/// AppleScript for `do script`: backslashes escaped BEFORE quotes (shellQuote can introduce a `\`).
func terminalScript(_ full: String) -> String {
    let escaped = full.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    return "tell application \"Terminal\"\n  activate\n  do script \"\(escaped)\"\nend tell"
}

func runInTerminal(_ command: String, snapshot: Snapshot) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", terminalScript(terminalCommand(command, volume: snapshot.mountPoint, path: snapshot.containerPath))]
    try? p.run()
}
