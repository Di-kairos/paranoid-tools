// One read of the machine shared by every screen and the menu bar: polled, and re-read when the window
// comes back to the front — the usual moment is right after the person finished something in Terminal.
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
    private var notifyState = NotifyState()
    private var panicArmedAt: Date?
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        applyHotkey()
        Task {
            // ponytail: fixed 15 s poll, as ParanoidBar's default; a setting when someone needs another pace.
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    func refresh() async {
        let s = await Task.detached { readSnapshot() }.value
        snapshot = s
        readAt = Date()
        let open = s.vault == .open
        // TTL only over a really open vault: an orphaned session file must not count down over a closed one.
        let ttl = open ? s.guardSession?.remaining : nil
        let (events, next) = decideNotifications(open: open, ttl: ttl, guarded: s.guardSession != nil,
                                                 now: Date(), state: notifyState)
        notifyState = next
        for e in events {
            switch e {
            case .ttlWarn: notify(String(localized: "The vault closes on its own in \(formatDuration(ttl ?? 0))"))
            case .ttlExpired: notify(String(localized: "The guard's time is up, but the vault is still OPEN"))
            case .longOpen: notify(String(localized: "The vault has been open for over 30 minutes"))
            }
        }
    }

    var hotkeyEnabled: Bool { UserDefaults.standard.object(forKey: SettingsKey.panicHotkey) as? Bool ?? true }

    func applyHotkey() {
        let on = hotkeyEnabled
        let ok = setPanicHotkey(enabled: on) { [weak self] in self?.hotkeyPressed() }
        hotkeyRegistered = on ? ok : nil
        // A failed registration is said out loud, never swallowed.
        if on && !ok { notify(String(localized: "The panic hotkey ⌃⌥⇧P is taken by another app")) }
    }

    private func hotkeyPressed() {
        let now = Date()
        if panicShouldFire(now: now, armedAt: panicArmedAt) {
            panicArmedAt = nil
            runInTerminal("panic now --hard")
        } else {
            panicArmedAt = now
            notify(String(localized: "Press ⌃⌥⇧P again within 2 seconds to panic"))
        }
    }
}
