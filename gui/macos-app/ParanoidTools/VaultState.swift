// Read-only status of the machine, the same evidence ParanoidBar reads (gui/macos/ParanoidBar.swift).
// HONESTY: the app holds no secrets and adds no crypto. It reads the volume table, `fdesetup status`
// and vaultwatch's session files; everything that changes state runs in the CLI, in Terminal.
import Foundation

/// Answer to "is the vault open?" — the table in test/state-contract.json (R1–R6).
enum VaultVerdict: String, Sendable {
    case open, closed, none, unknown
}

/// R1-mounted / R2-path-exists-not-mounted / R3-table-unreadable. No table, or an empty one (`/` is always
/// mounted, so empty means the read failed) → unknown, NEVER closed: a calm "closed" over an open vault is the
/// worst lie this screen could tell.
func vaultVerdict(mountedVolumes: [String]?, mountPoint: String) -> VaultVerdict {
    guard let vols = mountedVolumes, !vols.isEmpty else { return .unknown }
    return vols.contains { sameMount($0, mountPoint) } ? .open : .closed
}

/// Compared by `.path`, not by URL: URLs keep a trailing slash, so "/Volumes/X/" ≠ "/Volumes/X" — and a vault
/// set with a trailing slash would read as closed while open.
func sameMount(_ a: String, _ b: String) -> Bool {
    URL(fileURLWithPath: a).standardizedFileURL.path == URL(fileURLWithPath: b).standardizedFileURL.path
}

/// R4-no-container: nothing to open is a different answer from closed. `containerExists == nil` (the path could
/// not be checked — no permission, say) is unknown: "not created" would invite creating a second vault.
func vaultLabelState(verdict: VaultVerdict, containerExists: Bool?) -> VaultVerdict {
    guard verdict == .closed else { return verdict }
    switch containerExists {
    case true?: return .closed
    case false?: return .none
    case nil: return .unknown
    }
}

/// A vault path the window can stand behind: absolute (GUI and Terminal resolve relative paths from different
/// folders) and free of control characters (a newline would end the command early).
func isUsablePath(_ p: String) -> Bool { p.hasPrefix("/") && !hasControlCharacters(p) }

struct GuardSession: Equatable, Sendable {
    let mount: String
    /// nil → guarded without a TTL.
    let remaining: Int?
}

/// vaultwatch session file: key=value lines (mount / started / ttl_secs), as the CLI writes them — it always
/// writes all three, so a file missing one is damaged, not "guarded forever". Numbers are bounded before any
/// arithmetic: a damaged file must not overflow and take the app (and the panic hotkey) down with it.
/// `started` is a Unix time (bounded far past 2038), `ttl_secs` a duration.
func parseGuardSession(_ text: String, now: Int) -> GuardSession? {
    let maxTime = 100_000_000_000, maxTTL = Int(Int32.max)
    var mount = "", started = -1, ttl = -1
    for line in text.split(separator: "\n") {
        guard let eq = line.firstIndex(of: "=") else { continue }
        let v = String(line[line.index(after: eq)...])
        switch line[..<eq] {
        case "mount": mount = v
        case "started": started = Int(v) ?? -1
        case "ttl_secs": ttl = Int(v) ?? -1
        default: break
        }
    }
    guard !mount.isEmpty, (0...maxTime).contains(started), (0...maxTTL).contains(ttl) else { return nil }
    return GuardSession(mount: mount, remaining: ttl > 0 ? max(0, started + ttl - now) : nil)
}

/// Several sessions for one vault: guarded if any is; the countdown is the NEAREST finite deadline
/// (ParanoidBar's rule) — a no-limit session must not hide one that closes in 45 seconds.
func mergeGuardSessions(_ sessions: [GuardSession], mountPoint: String) -> GuardSession? {
    let mine = sessions.filter { sameMount($0.mount, mountPoint) }
    guard !mine.isEmpty else { return nil }
    return GuardSession(mount: mountPoint, remaining: mine.compactMap(\.remaining).min())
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
    /// The session folder could not be read in full: the guard state is unknown, never a calm "Off".
    var guardUnknown = false
    /// vaultwatch's session folder as the window read it — sent with every command, so a guard started from
    /// here is recorded where the window looks.
    var stateDir = ""
    /// Absolute path of each CLI found. Commands run THIS file, not whatever the Terminal shell resolves
    /// the bare name to (an alias or another copy could stand in for panic or seedsplit).
    var cliPaths: [String: String] = [:]
    var installed: [String: Bool] { cliPaths.mapValues { _ in true } }
}

/// Settings path → absolute path. Only `~` and `~/…` are expanded (`~alice` is left alone); the value itself is
/// kept as typed — spaces can be part of a real name.
func expandTilde(_ v: String, home: String) -> String {
    if v == "~" { return home }
    if v.hasPrefix("~/") { return home + v.dropFirst() }
    return v
}

/// Where the vault lives: Settings → the CLIs' own environment overrides → the CLIs' defaults.
/// Whatever is picked here travels to Terminal with every command, so window and tool look at one vault.
func vaultLocation(defaults: UserDefaults = .standard, env: [String: String] = ProcessInfo.processInfo.environment,
                   home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> (mount: String, container: String) {
    func pick(_ key: String, _ envKey: String, _ fallback: String) -> String {
        // `~` is expanded here: the CLI receives the path single-quoted, where no shell would expand it.
        if let v = defaults.string(forKey: key), !v.trimmingCharacters(in: .whitespaces).isEmpty {
            return expandTilde(v, home: home)
        }
        if let v = env[envKey], !v.isEmpty { return v }
        return fallback
    }
    return (pick(SettingsKey.vaultVolume, "ST_VAULT_VOLUME", "/Volumes/SecretVault"),
            pick(SettingsKey.vaultPath, "ST_VAULT_PATH", home + "/SecureVault.sparsebundle"))
}

enum SettingsKey {
    static let vaultVolume = "vaultVolume"
    static let vaultPath = "vaultPath"
    static let panicHotkey = "panicHotkey"
    static let pollSeconds = "pollSeconds"
}

/// One read of the machine. Paths: `vaultLocation()`; vaultwatch sessions honor VW_STATE_DIR like the CLI.
func readSnapshot() -> Snapshot {
    let env = ProcessInfo.processInfo.environment
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser.path
    var s = Snapshot()
    (s.mountPoint, s.containerPath) = vaultLocation()
    s.stateDir = effectiveStateDir(env: env, home: home)
    // The TTL clock is read BEFORE the volume table: "still open after the deadline" must mean the volume was
    // seen open after it, not a little before.
    let now = Int(Date().timeIntervalSince1970)
    s.cliPaths = findCLIs(env: env, home: home)
    // A path the window cannot stand behind gives no verdict at all.
    guard isUsablePath(s.mountPoint), isUsablePath(s.containerPath), isUsablePath(s.stateDir) else {
        s.guardUnknown = true
        return s
    }

    // Hidden volumes too: `ST_VAULT_HIDDEN=1` mounts the vault -nobrowse, and skipping hidden volumes
    // would then call an open vault closed (Codex review, s70).
    let vols = fm.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [])
    s.vault = vaultLabelState(verdict: vaultVerdict(mountedVolumes: vols?.map(\.path), mountPoint: s.mountPoint),
                              containerExists: pathExists(s.containerPath))

    let fv = capture("/usr/bin/fdesetup", ["status"])
    s.fileVaultOn = fv.contains("FileVault is On") ? true : fv.contains("FileVault is Off") ? false : nil

    switch readGuardSessions(dir: s.stateDir, now: now) {
    case .some(let sessions):
        // Only this vault's sessions: a stale file of another volume must not show this one as guarded.
        s.guardSession = mergeGuardSessions(sessions, mountPoint: s.mountPoint)
    case .none:
        s.guardUnknown = true
    }
    return s
}

/// true / false when known; nil when the path could not be checked (permission, I/O) — not the same as absent.
func pathExists(_ path: String) -> Bool? {
    do {
        _ = try FileManager.default.attributesOfItem(atPath: path)
        return true
    } catch let e as NSError where e.domain == NSCocoaErrorDomain && e.code == NSFileReadNoSuchFileError {
        return false
    } catch {
        return nil
    }
}

/// Every session in vaultwatch's folder, or nil when the folder could not be read in full (then the guard
/// state is unknown). A missing folder is a known answer: no sessions.
func readGuardSessions(dir: String, now: Int) -> [GuardSession]? {
    let fm = FileManager.default
    guard let exists = pathExists(dir) else { return nil }
    guard exists else { return [] }
    guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return nil }
    var out: [GuardSession] = []
    // vaultwatch names its files from the mount point with [^a-zA-Z0-9] → "_": anything else in the folder
    // (.DS_Store, a "…bak" copy, a README) is not a session — neither "guarded" nor "damaged".
    for name in names where isSessionFileName(name) {
        guard let text = readSmallRegularFile(dir + "/" + name, limit: 4096),
              let session = parseGuardSession(text, now: now) else { return nil }
        // A copy under another name ("_Volumes_V_copy") is not the live session for /Volumes/V.
        guard name == sessionFileName(forMount: session.mount) else { continue }
        out.append(session)
    }
    return out
}

/// Reads a file only if it is a small regular file, checked on the SAME descriptor that is read (no window
/// between the check and the read): no symlink is followed (O_NOFOLLOW), a FIFO cannot block (O_NONBLOCK),
/// and more than `limit` bytes is refused rather than loaded.
func readSmallRegularFile(_ path: String, limit: Int) -> String? {
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
    let cap = limit + 1
    var buf = [UInt8](repeating: 0, count: cap)
    var total = 0
    while total < cap {
        let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress! + total, cap - total) }
        if n < 0 { return nil }
        if n == 0 { break }
        total += n
    }
    guard total <= limit else { return nil }
    // Strict: damaged UTF-8 is refused, not patched with U+FFFD into a mount point that matches nothing.
    return String(bytes: buf[..<total], encoding: .utf8)
}

/// The CLI's rule, byte for byte: `tr -c 'a-zA-Z0-9' '_'` over the mount point.
func sessionFileName(forMount m: String) -> String {
    String(m.utf8.map { b -> Character in
        let c = Character(UnicodeScalar(b))
        return b < 0x80 && (c.isLetter || c.isNumber) ? c : "_"
    })
}

func isSessionFileName(_ n: String) -> Bool {
    // A mount point is absolute, so its name starts with "_" ("/" → "_"): a plain README is not a session.
    n.hasPrefix("_") && n.unicodeScalars.allSatisfy { ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "_" }
}

/// vaultwatch's session folder: VW_STATE_DIR if set and non-empty, else its default — one rule for the read
/// and for the command, so the hotkey before the first poll and after it send the same folder.
func effectiveStateDir(env: [String: String] = ProcessInfo.processInfo.environment,
                       home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String {
    env["VW_STATE_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.vaultwatch/sessions"
}

/// Absolute path of each CLI: only absolute PATH entries count — a relative one would mean one file to the
/// window and another to Terminal. Also used at the moment of a click before the first poll has landed.
func findCLIs(env: [String: String] = ProcessInfo.processInfo.environment,
              home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> [String: String] {
    let fm = FileManager.default
    let dirs = cliSearchDirs(path: env["PATH"], home: home).filter { $0.hasPrefix("/") }
    var out: [String: String] = [:]
    for name in ecosystemCLIs {
        if let found = dirs.map({ $0 + "/" + name }).first(where: fm.isExecutableFile(atPath:)) { out[name] = found }
    }
    return out
}

/// stdout of a short command; arguments as an array → no shell in between. Killed after `timeout`: a hung
/// child must not freeze the status for good.
func capture(_ launchPath: String, _ args: [String], timeout: TimeInterval = 5) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: launchPath)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice   // an unread stderr pipe can fill up and hang the child
    do { try p.run() } catch { return "" }
    let pid = p.processIdentifier
    let killer = DispatchWorkItem {
        guard p.isRunning else { return }
        p.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { if p.isRunning { kill(pid, SIGKILL) } }
    }
    // Not cancelled on return: a child that closed stdout and then hung is still killed (the item checks isRunning).
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
    // Read on this thread with poll() and one deadline: a grandchild holding stdout open cannot hang the poll,
    // and no reader thread or descriptor is left behind. Over the cap = unknown output, not a truncated one.
    let handle = out.fileHandleForReading
    defer { try? handle.close() }
    let fd = handle.fileDescriptor
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    // Monotonic: a wall-clock change mid-read must not stretch the wait.
    let deadline = DispatchTime.now().uptimeNanoseconds + UInt64((timeout + 1) * 1e9)
    var data = Data()
    var chunk = [UInt8](repeating: 0, count: 4096)
    while true {
        let now = DispatchTime.now().uptimeNanoseconds
        let left = now < deadline ? Int32(min((deadline - now) / 1_000_000, UInt64(Int32.max))) : 0
        guard left > 0 else { return "" }
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let r = poll(&pfd, 1, left)
        if r < 0 { if errno == EINTR { continue }; return "" }
        if r == 0 { return "" }
        let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress!, 4096) }
        if n == 0 { break }
        if n < 0 { if errno == EAGAIN || errno == EINTR { continue }; return "" }
        data.append(contentsOf: chunk[..<n])
        if data.count > 65_536 { return "" }
    }
    return String(data: data, encoding: .utf8) ?? ""
}

