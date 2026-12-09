// One read of the machine shared by every screen and the menu bar: polled, and re-read when the window comes
// back to the front — the usual moment is right after the person finished something in Terminal.
// Also owns what ParanoidBar did in the background: notifications, the panic hotkey and the update check.
import AppKit
import Observation

@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    var snapshot: Snapshot?
    var readAt = Date()
    /// nil → hotkey off in Settings; false → registration failed (taken by another app).
    var hotkeyRegistered: Bool?
    /// The last action that could not be handed to Terminal — shown in the window too, since notifications
    /// may be switched off.
    var actionError: String?
    /// What the launcher's update check found, e.g. "panic 0.1.19→0.1.20"; "" = nothing new, or the check is off.
    var updateSummary = ""
    /// The effective answer (saved file or PARANOID_UPDATE_CHECK), re-read on every poll: the launcher may flip it.
    var updateCheckEnabled = false
    private var notifyState = NotifyState()
    private var panicArmedAt: Date?
    private var started = false
    /// Reads overlap (poll, window activation, a Settings edit per keystroke). Only the newest one may land:
    /// a slow read started before the vault opened must not paint "closed" over a fresher "open".
    private var generation = 0
    private var pollTask: Task<Void, Never>?
    private var updateCheckStartedAt: Date?
    private var updateCheckProcess: Process?
    /// The summary whose notice is on its way to macOS: not sent again meanwhile.
    private var updateNoticeInFlight: String?
    /// The last summary macOS took — kept in memory too, so a failed write of update-notified does not repeat it
    /// every poll.
    private var updateNoticeShown: String?

    func start() {
        guard !started else { return }
        started = true
        requestNotificationPermission()
        Self.importParanoidBarSettings()
        Self.migrateHotkeySetting()
        applyHotkey()
        restartPolling()
    }

    /// (Re)start the status poll; called again when the interval changes in Settings, so a shorter one
    /// takes effect now rather than after the old, longer sleep.
    func restartPolling() {
        pollTask?.cancel()
        pollTask = Task {
            while !Task.isCancelled {
                await refresh()
                let secs = pollSeconds(UserDefaults.standard.double(forKey: SettingsKey.pollSeconds))
                try? await Task.sleep(for: .seconds(secs))
            }
        }
    }

    /// Forget what was announced and decide again from the next read (after notification permission arrives).
    func reannounce() {
        generation += 1   // a read started before the answer must not land and announce an old session
        // Only the "already said" marks go: the 30-minute clock of a vault open all along keeps running.
        notifyState = NotifyState(openSince: notifyState.openSince)
        Task { await refresh() }
    }

    func refresh() async {
        generation += 1
        let mine = generation
        let s = await Task.detached { readSnapshot() }.value
        guard mine == generation else { return }   // a newer read was started meanwhile — it wins
        // Another vault picked in Settings → a new episode: one vault must not inherit the other's timers.
        if let old = snapshot, old.mountPoint != s.mountPoint || old.containerPath != s.containerPath {
            notifyState = NotifyState()
        }
        snapshot = s
        readAt = Date()
        checkForUpdates(launcher: s.cliPaths["paranoid"])
        let ttl = s.vault == .open ? s.guardSession?.remaining : nil
        let (events, next) = notificationsFor(verdict: s.vault, ttl: ttl, guarded: s.guardSession != nil,
                                              now: Date(), state: notifyState)
        notifyState = next
        for e in events {
            switch e {
            case .ttlWarn: notify(String(localized: "The guard will try to close the vault in \(formatDuration(ttl ?? 0))"))
            case .ttlExpired: notify(String(localized: "The guard's time is up, but the vault is still OPEN"))
            case .longOpen: notify(String(localized: "The vault has been open for over 30 minutes"))
            }
        }
    }

    // --- update check: the launcher's own files in ~/.cache/paranoid-tools (XDG_CACHE_HOME), as ParanoidBar.
    // This app never goes online: with consent, a day-old cache starts `paranoid _update-check` in the
    // background (at most once an hour, so a dead network is not retried every poll); its result shows up
    // on a later read.
    var updateCheckOn: Bool {
        updateConsent(env: ProcessInfo.processInfo.environment["PARANOID_UPDATE_CHECK"],
                      file: readUpdateState("update-consent")) == "on"
    }

    /// PARANOID_UPDATE_CHECK=1/0 beats the saved answer: Settings then shows it and does not offer a switch
    /// that would change nothing.
    var updateCheckForcedByEnv: Bool { ["0", "1"].contains(ProcessInfo.processInfo.environment["PARANOID_UPDATE_CHECK"]) }

    /// false = the answer could not be saved; the check stays as it was.
    func setUpdateCheck(_ on: Bool) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(atPath: updateStateDir, withIntermediateDirectories: true)
            try (on ? "on" : "off").write(toFile: updateStateDir + "/update-consent", atomically: true, encoding: .utf8)
        } catch { return false }
        // The cached summary was computed under the previous answer.
        try? fm.removeItem(atPath: updateStateDir + "/update-check")
        updateSummary = ""
        updateCheckEnabled = updateCheckOn
        if !updateCheckEnabled, let p = updateCheckProcess, p.isRunning { p.terminate() }
        Task { await refresh() }
        return true
    }

    private var updateStateDir: String {
        (ProcessInfo.processInfo.environment["XDG_CACHE_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? FileManager.default.homeDirectoryForCurrentUser.path + "/.cache") + "/paranoid-tools"
    }

    private func readUpdateState(_ name: String) -> String? {
        readSmallRegularFile(updateStateDir + "/" + name, limit: 4096)
    }

    private func checkForUpdates(launcher: String?) {
        recheckNotificationPermission()
        updateCheckEnabled = updateCheckOn
        guard updateCheckEnabled else {
            updateSummary = ""
            if let p = updateCheckProcess, p.isRunning { p.terminate() }
            return
        }
        let cache = updateStateDir + "/update-check"
        let mtime = (try? FileManager.default.attributesOfItem(atPath: cache))?[.modificationDate] as? Date
        let stale = updateCacheStale(mtime: mtime, now: Date())
        // Shown and announced only from a fresh cache: a day-old one may name a version installed by hand since.
        updateSummary = stale ? "" : (readUpdateState("update-check") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if stale, updateCheckStartedAt.map({ Date().timeIntervalSince($0) >= 3600 }) ?? true, let launcher {
            startUpdateCheck(launcher)
        }
        let summary = updateSummary
        // One notice on its way at a time; the next poll decides again from the then-current summary.
        guard updateNoticeInFlight == nil,
              shouldAnnounceUpdate(summary: summary,
                                   lastAnnounced: updateNoticeShown ?? readUpdateState("update-notified") ?? "") else { return }
        let dir = updateStateDir
        let sent = notify(String(localized: "Update available: \(summary). Install it from the menu bar.")) { [weak self] ok in
            self?.updateNoticeInFlight = nil
            guard ok else { return }
            self?.updateNoticeShown = summary
            try? summary.write(toFile: dir + "/update-notified", atomically: true, encoding: .utf8)
        }
        if sent { updateNoticeInFlight = summary }
    }

    /// The launcher's check, in the background: no Terminal window, nothing waits for it. PATH is set so the
    /// launcher finds the five tools the way a login shell would.
    /// One run at a time. A run still going an hour later is hung (a tool that never answers `version`): it is
    /// stopped by its own timer, and the next one starts only after it has ended.
    // ponytail: SIGTERM reaches the launcher (bash, which exits on it), not a child it left hanging; curl in it
    // has its own timeouts. A launcher that outlives SIGTERM would block later checks until the app restarts.
    private func startUpdateCheck(_ launcher: String) {
        if let old = updateCheckProcess, old.isRunning { return }
        let env = ProcessInfo.processInfo.environment
        let p = Process()
        p.executableURL = URL(fileURLWithPath: launcher)
        p.arguments = ["_update-check"]
        var childEnv = env
        childEnv["PATH"] = (cliSearchDirs(path: env["PATH"], home: FileManager.default.homeDirectoryForCurrentUser.path)
                            + ["/usr/bin", "/bin"]).joined(separator: ":")
        p.environment = childEnv
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return }
        updateCheckStartedAt = Date()   // the hourly retry counts from a run that really started
        updateCheckProcess = p
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3600))
            if self?.updateCheckProcess === p, p.isRunning { p.terminate() }
        }
    }

    func reportActionError(_ text: String) {
        actionError = text
        notify(text)
    }

    /// This app replaces ParanoidBar: its vault mount point, panic hotkey and poll interval come along, once —
    /// a key this app already has is never overwritten. Same key names and values; each one is validated.
    static func importParanoidBarSettings(_ d: UserDefaults = .standard,
                                          from old: UserDefaults? = UserDefaults(suiteName: "com.di-kairos.paranoidbar")) {
        guard let old else { return }
        if d.object(forKey: SettingsKey.vaultVolume) == nil,
           let v = old.string(forKey: "vaultVolume"), isUsablePath(v) {
            d.set(v, forKey: SettingsKey.vaultVolume)
        }
        if d.object(forKey: SettingsKey.panicHotkey) == nil,
           let v = old.string(forKey: "panicHotkey"), HotkeyPreset(rawValue: v) != nil {
            d.set(v, forKey: SettingsKey.panicHotkey)
        }
        if d.object(forKey: SettingsKey.pollSeconds) == nil,
           let v = (old.object(forKey: "pollSeconds") as? NSNumber)?.doubleValue, v >= 5 {
            d.set(Double(pollSeconds(v)), forKey: SettingsKey.pollSeconds)
        }
    }

    /// An early build of this app stored the hotkey as a Bool under the same key. Read as a preset it would
    /// silently turn a deliberately disabled panic hotkey back on — so it is migrated, once, before first use.
    static func migrateHotkeySetting(_ d: UserDefaults = .standard) {
        // A stored Bool comes back as NSNumber; the presets are strings.
        guard d.object(forKey: SettingsKey.panicHotkey) is NSNumber else { return }
        let on = d.bool(forKey: SettingsKey.panicHotkey)
        d.set(on ? HotkeyPreset.ctrlOptShiftP.rawValue : HotkeyPreset.off.rawValue, forKey: SettingsKey.panicHotkey)
    }

    var hotkeyPreset: HotkeyPreset {
        HotkeyPreset(rawValue: UserDefaults.standard.string(forKey: SettingsKey.panicHotkey) ?? "") ?? .ctrlOptShiftP
    }

    func applyHotkey() {
        let preset = hotkeyPreset
        panicArmedAt = nil   // a re-registered or disabled hotkey does not inherit a half-made double press
        let ok = setPanicHotkey(preset) { [weak self] in self?.hotkeyPressed() }
        hotkeyRegistered = preset == .off ? nil : ok
        // A failed registration is said out loud, never swallowed.
        if preset != .off && !ok { notify(String(localized: "The panic hotkey is taken by another app")) }
    }

    private func hotkeyPressed() {
        let now = Date()
        if panicShouldFire(now: now, armedAt: panicArmedAt) {
            panicArmedAt = nil
            runInTerminal("panic", ["now", "--hard"])
        } else {
            panicArmedAt = now
            notify(String(localized: "Press the panic hotkey again within 2 seconds"))
        }
    }
}
