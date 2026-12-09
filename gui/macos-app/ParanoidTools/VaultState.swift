// Read-only status of the machine, the same evidence ParanoidBar reads (gui/macos/ParanoidBar.swift).
// HONESTY: the app holds no secrets and adds no crypto. It reads the volume table, `fdesetup status`
// and vaultwatch's session files; everything that changes state runs in the CLI, in Terminal.
import Foundation

/// Answer to "is the vault open?" — the table in test/state-contract.json (R1–R6).
enum VaultVerdict: String, Sendable {
    case open, closed, none, unknown
}

/// R1-mounted / R2-path-exists-not-mounted / R3-table-unreadable. `nil` table → unknown, NEVER closed:
/// a calm "closed" over an open vault is the worst lie this screen could tell.
func vaultVerdict(mountedVolumes: [String]?, mountPoint: String) -> VaultVerdict {
    guard let vols = mountedVolumes else { return .unknown }
    return vols.contains { sameMount($0, mountPoint) } ? .open : .closed
}

/// Compared by `.path`, not by URL: URLs keep a trailing slash, so "/Volumes/X/" ≠ "/Volumes/X" — and a vault
/// set with a trailing slash would read as closed while open.
func sameMount(_ a: String, _ b: String) -> Bool {
    URL(fileURLWithPath: a).standardizedFileURL.path == URL(fileURLWithPath: b).standardizedFileURL.path
}

/// R4-no-container: nothing to open is a different answer from closed.
func vaultLabelState(verdict: VaultVerdict, containerExists: Bool) -> VaultVerdict {
    verdict == .closed && !containerExists ? .none : verdict
}

struct GuardSession: Equatable, Sendable {
    let mount: String
    /// nil → guarded without a TTL.
    let remaining: Int?
}

/// vaultwatch session file: key=value lines (mount / started / ttl_secs), as the CLI writes them.
func parseGuardSession(_ text: String, now: Int) -> GuardSession? {
    var mount = "", started = 0, ttl = 0
    for line in text.split(separator: "\n") {
        guard let eq = line.firstIndex(of: "=") else { continue }
        let v = String(line[line.index(after: eq)...])
        switch line[..<eq] {
        case "mount": mount = v
        case "started": started = Int(v) ?? 0
        case "ttl_secs": ttl = Int(v) ?? 0
        default: break
        }
    }
    guard !mount.isEmpty else { return nil }
    return GuardSession(mount: mount, remaining: ttl > 0 ? max(0, started + ttl - now) : nil)
}

/// Same format as the vaultwatch CLI: "1h 5m 9s" / "5m 9s".
func formatDuration(_ s: Int) -> String {
    let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
    return h > 0 ? "\(h)h \(m)m \(sec)s" : "\(m)m \(sec)s"
}

let ecosystemCLIs = ["securetrash", "vaultwatch", "panic", "ghostdraft", "seedsplit", "paranoid"]

/// A Finder-launched app gets launchd's short PATH: look where install.sh and Homebrew put the CLIs too.
func cliSearchDirs(path: String?, home: String) -> [String] {
    (path ?? "").split(separator: ":").map(String.init) + [home + "/.local/bin", "/usr/local/bin", "/opt/homebrew/bin"]
}

struct Snapshot: Equatable, Sendable {
    var vault: VaultVerdict = .unknown
    var mountPoint = ""
    var containerPath = ""
    var fileVaultOn: Bool?
    var guardSession: GuardSession?
    var installed: [String: Bool] = [:]
}

/// One read of the machine. Paths honor the same overrides as the CLIs (ST_VAULT_VOLUME, ST_VAULT_PATH, VW_STATE_DIR).
// ASSUMPTION: no settings screen yet — a vault at a custom path is seen only through the environment.
func readSnapshot() -> Snapshot {
    let env = ProcessInfo.processInfo.environment
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser.path
    var s = Snapshot()
    s.mountPoint = env["ST_VAULT_VOLUME"].flatMap { $0.isEmpty ? nil : $0 } ?? "/Volumes/SecretVault"
    s.containerPath = env["ST_VAULT_PATH"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/SecureVault.sparsebundle"

    let vols = fm.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes])
    s.vault = vaultLabelState(verdict: vaultVerdict(mountedVolumes: vols?.map(\.path), mountPoint: s.mountPoint),
                              containerExists: fm.fileExists(atPath: s.containerPath))

    let fv = capture("/usr/bin/fdesetup", ["status"])
    s.fileVaultOn = fv.isEmpty ? nil : fv.contains("FileVault is On")

    let dir = env["VW_STATE_DIR"] ?? home + "/.vaultwatch/sessions"
    let now = Int(Date().timeIntervalSince1970)
    let sessions = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted().compactMap {
        (try? String(contentsOfFile: dir + "/" + $0, encoding: .utf8)).flatMap { parseGuardSession($0, now: now) }
    }
    // Only this vault's session: a stale file of another volume must not show this one as guarded.
    s.guardSession = sessions.first { sameMount($0.mount, s.mountPoint) }

    let dirs = cliSearchDirs(path: env["PATH"], home: home)
    for name in ecosystemCLIs {
        s.installed[name] = dirs.contains { fm.isExecutableFile(atPath: $0 + "/" + name) }
    }
    return s
}

/// stdout of a short command; arguments as an array → no shell in between.
private func capture(_ launchPath: String, _ args: [String]) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: launchPath)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = Pipe()
    do { try p.run() } catch { return "" }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(data: data, encoding: .utf8) ?? ""
}
