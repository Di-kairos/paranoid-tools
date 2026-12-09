// One read of the machine shared by every screen and the menu bar: polled, and re-read when the window comes
// back to the front — the usual moment is right after the person finished something in Terminal.
// Also owns what ParanoidBar did in the background: notifications and the panic hotkey.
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
    private var notifyState = NotifyState()
    private var panicArmedAt: Date?
    private var started = false
    /// Reads overlap (poll, window activation, a Settings edit per keystroke). Only the newest one may land:
    /// a slow read started before the vault opened must not paint "closed" over a fresher "open".
    private var generation = 0

    func start() {
        guard !started else { return }
        started = true
        requestNotificationPermission()
        Self.migrateHotkeySetting()
        applyHotkey()
        Task {
            // ponytail: fixed 15 s poll, as ParanoidBar's default; a setting when someone needs another pace.
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(15))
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
        // R6: unknown raises nothing — and resets nothing either: one unreadable poll must not restart the
        // 30-minute "left open" clock of a vault that is in fact still open.
        guard s.vault != .unknown else { return }
        let open = s.vault == .open
        // TTL only over a really open vault: an orphaned session file must not count down over a closed one.
        let ttl = open ? s.guardSession?.remaining : nil
        let (events, next) = decideNotifications(open: open, ttl: ttl, guarded: s.guardSession != nil,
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

    func reportActionError(_ text: String) {
        actionError = text
        notify(text)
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
