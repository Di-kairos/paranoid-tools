// Notifications and the global panic hotkey — ported from ParanoidBar so the window app can replace it.
import Carbon.HIToolbox
import Foundation
import UserNotifications

// --- notifications. Rules as ParanoidBar (spec §2): TTL < 120 s → ttlWarn; TTL == 0 while open → ttlExpired;
// open > 30 min with NO vaultwatch session → longOpen. Each fires once per episode; closing the vault resets.
struct NotifyState: Equatable {
    var ttlWarned = false
    var ttlExpiredWarned = false
    var longOpenWarned = false
    /// Start of the current "vault open" episode = the first poll that saw it open.
    var openSince: Date?
}

enum NotifyEvent: Equatable { case ttlWarn, ttlExpired, longOpen }

/// R6-unknown-is-not-an-alarm: an unknown read raises nothing — and resets nothing either: one unreadable poll
/// must not restart the 30-minute "left open" clock of a vault that is in fact still open.
/// TTL counts only over a really open vault: an orphaned session file must not count down over a closed one.
func notificationsFor(verdict: VaultVerdict, ttl: Int?, guarded: Bool, now: Date,
                      state: NotifyState) -> ([NotifyEvent], NotifyState) {
    guard verdict != .unknown else { return ([], state) }
    let open = verdict == .open
    return decideNotifications(open: open, ttl: open ? ttl : nil, guarded: guarded, now: now, state: state)
}

func decideNotifications(open: Bool, ttl: Int?, guarded: Bool, now: Date, state: NotifyState) -> ([NotifyEvent], NotifyState) {
    var s = state
    guard open else { return ([], NotifyState()) }
    if s.openSince == nil { s.openSince = now }
    var events: [NotifyEvent] = []
    if let t = ttl, t >= 120 { s.ttlWarned = false; s.ttlExpiredWarned = false }   // new or extended session → re-arm
    if let t = ttl {
        if t > 0 && t < 120 && !s.ttlWarned { events.append(.ttlWarn); s.ttlWarned = true }
        if t == 0 && !s.ttlExpiredWarned { events.append(.ttlExpired); s.ttlExpiredWarned = true }
    }
    if !guarded, let since = s.openSince, now.timeIntervalSince(since) > 1800, !s.longOpenWarned {
        events.append(.longOpen); s.longOpenWarned = true
    }
    return (events, s)
}

// --- update check: the rules shared with the launcher (paranoid _update_consent), ParanoidBar and the
// Windows tray. The app never goes online itself: the launcher's `_update-check` does, with consent.
/// PARANOID_UPDATE_CHECK=1/0 beats the saved answer; otherwise the file's "on"/"off"; anything else is "" —
/// never asked, and the check stays off.
func updateConsent(env: String?, file: String?) -> String {
    if env == "1" { return "on" }
    if env == "0" { return "off" }
    let v = (file ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return (v == "on" || v == "off") ? v : ""
}

/// The launcher's cache is a day old (or missing) → time to start its check again.
func updateCacheStale(mtime: Date?, now: Date) -> Bool {
    guard let m = mtime else { return true }
    return now.timeIntervalSince(m) >= 86400
}

/// One notification per new set of versions: the last one announced is kept on disk.
func shouldAnnounceUpdate(summary: String, lastAnnounced: String) -> Bool {
    !summary.isEmpty && summary != lastAnnounced.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Status poll interval, seconds: unset or under 5 → 15 (ParanoidBar's default); capped at an hour, or TTL
/// warnings come too late to help. Mirrors ParanoidBar and the Windows tray.
func pollSeconds(_ stored: Double) -> Int {
    stored >= 5 ? Int(min(stored, 3600)) : 15
}

/// Native notifications under this app's own name. ParanoidBar used osascript `display notification`
/// because a bare binary cannot; that route posts as Script Editor and is dropped silently when Script Editor
/// has no notification permission (Antigravity research, s70). No secrets in the text — state only.
/// Until the person answers the permission prompt, notices are not sent (they would be lost). After a yes the
/// episode is reset and re-decided from the live state, so only what is true now is announced — never a text
/// queued for a session that has since ended.
@MainActor private var permissionAnswered = false
/// A "no" answers the prompt too, but nothing posted then reaches the person.
@MainActor private var permissionGranted = false

@MainActor
func requestNotificationPermission() {
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
        Task { @MainActor in
            permissionAnswered = true
            permissionGranted = granted
            if granted { AppModel.shared.reannounce() }
        }
    }
}

/// A "no" can turn into a yes later, in System Settings: re-read on every poll, and on that change announce
/// what is true now. Before the prompt is answered nothing is read — the prompt's own answer comes first.
@MainActor
func recheckNotificationPermission() {
    guard permissionAnswered else { return }
    UNUserNotificationCenter.current().getNotificationSettings { settings in
        let ok = [.authorized, .provisional].contains(settings.authorizationStatus)
        Task { @MainActor in
            let becameAllowed = ok && !permissionGranted
            permissionGranted = ok
            if becameAllowed { AppModel.shared.reannounce() }
        }
    }
}

/// false = not sent (no answer to the permission prompt yet, or a "no"). `done` learns whether macOS took the
/// notice: a once-only notice is marked as said there, never before.
@MainActor @discardableResult
func notify(_ text: String, done: (@MainActor @Sendable (Bool) -> Void)? = nil) -> Bool {
    guard permissionAnswered, permissionGranted else { return false }
    let content = UNMutableNotificationContent()
    content.title = "Paranoid Tools"
    content.body = text
    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content,
                                                                 trigger: nil)) { error in
        let ok = error == nil
        Task { @MainActor in done?(ok) }
    }
    return true
}

// --- global panic hotkey (Carbon RegisterEventHotKey: no Accessibility permission needed). Presets are
// ParanoidBar's: ⌃⌥⇧P, ⌃⌥⇧L, off. Double press within 2 s → `panic now --hard`; the second press is the
// confirmation. A single press arms.
enum HotkeyPreset: String, CaseIterable, Sendable {
    case ctrlOptShiftP = "ctrl-opt-shift-p", ctrlOptShiftL = "ctrl-opt-shift-l", off

    var keyCode: UInt32? {
        switch self {
        case .ctrlOptShiftP: UInt32(kVK_ANSI_P)
        case .ctrlOptShiftL: UInt32(kVK_ANSI_L)
        case .off: nil
        }
    }

    var symbol: String {
        switch self {
        case .ctrlOptShiftP: "⌃⌥⇧P"
        case .ctrlOptShiftL: "⌃⌥⇧L"
        case .off: ""
        }
    }
}

func panicShouldFire(now: Date, armedAt: Date?, window: TimeInterval = 2.0) -> Bool {
    guard let a = armedAt else { return false }
    let d = now.timeIntervalSince(a)   // < 0 → the clock went back; not a second press in the window
    return d >= 0 && d <= window
}

private let hotkeySignature = OSType(0x50544F4C)   // 'PTOL'

/// A Carbon C callback cannot capture context → the action lives in a global, touched on the main thread only.
nonisolated(unsafe) private var hotkeyAction: (() -> Void)?
nonisolated(unsafe) private var hotkeyRef: EventHotKeyRef?
nonisolated(unsafe) private var handlerInstalled = false
/// Each registration gets its own id: an event queued by an old one (P before a switch to L) is ignored.
nonisolated(unsafe) private var currentHotkeyID: UInt32 = 0

/// true = the hotkey is in the requested state (registered, or deliberately off); false = a real failure,
/// e.g. the combination is taken by another app (ParanoidBar running at the same time holds the same one).
@MainActor
func setPanicHotkey(_ preset: HotkeyPreset, action: @escaping () -> Void) -> Bool {
    // Disarm FIRST: whatever happens to the old registration, its presses no longer match an id or an action.
    hotkeyAction = nil
    currentHotkeyID &+= 1
    let myID = currentHotkeyID
    if let ref = hotkeyRef {
        // A failed unregister leaves the combination registered (but disarmed): keep the ref to retry next time,
        // report a failure, and do not stack a second registration on top.
        guard UnregisterEventHotKey(ref) == noErr else { return false }
        hotkeyRef = nil
    }
    guard let key = preset.keyCode else { return true }
    if !handlerInstalled {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let st = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            // Only our own hotkey: any other kEventHotKeyPressed on this target is not a panic.
            var id = EventHotKeyID()
            let got = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                        nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard got == noErr, id.signature == hotkeySignature, id.id == currentHotkeyID else { return OSStatus(eventNotHandledErr) }
            let pressed = id.id
            DispatchQueue.main.async { if pressed == currentHotkeyID { hotkeyAction?() } }
            return noErr
        }, 1, &spec, nil, nil)
        guard st == noErr else { return false }
        handlerInstalled = true
    }
    let st = RegisterEventHotKey(key, UInt32(controlKey | optionKey | shiftKey), EventHotKeyID(signature: hotkeySignature, id: myID),
                                 GetApplicationEventTarget(), 0, &hotkeyRef)
    if st != noErr { hotkeyRef = nil; return false }
    hotkeyAction = action
    return true
}
