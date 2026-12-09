// Notifications and the global panic hotkey — ported from ParanoidBar so the window app can replace it.
import Carbon.HIToolbox
import Foundation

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

/// osascript `display notification`: no permission prompt, no secrets in the text — state only.
func notify(_ text: String) {
    let esc = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", "display notification \"\(esc)\" with title \"Paranoid Tools\""]
    try? p.run()
}

// --- global panic hotkey ⌃⌥⇧P (Carbon RegisterEventHotKey: no Accessibility permission needed).
// Double press within 2 s → `panic now --hard`; the double press is the confirmation. A single press arms.
func panicShouldFire(now: Date, armedAt: Date?, window: TimeInterval = 2.0) -> Bool {
    guard let a = armedAt else { return false }
    let d = now.timeIntervalSince(a)   // < 0 → the clock went back; not a second press in the window
    return d >= 0 && d <= window
}

/// A Carbon C callback cannot capture context → the action lives in a global, touched on the main thread only.
nonisolated(unsafe) private var hotkeyAction: (() -> Void)?
nonisolated(unsafe) private var hotkeyRef: EventHotKeyRef?
nonisolated(unsafe) private var handlerInstalled = false

/// true = the hotkey is in the requested state (registered, or deliberately off); false = a real failure,
/// e.g. the combination is taken by another app (ParanoidBar running at the same time holds the same one).
@MainActor
func setPanicHotkey(enabled: Bool, action: @escaping () -> Void) -> Bool {
    if let ref = hotkeyRef { UnregisterEventHotKey(ref); hotkeyRef = nil }
    guard enabled else { return true }
    hotkeyAction = action
    if !handlerInstalled {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let st = InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { hotkeyAction?() }
            return noErr
        }, 1, &spec, nil, nil)
        guard st == noErr else { return false }
        handlerInstalled = true
    }
    let id = EventHotKeyID(signature: OSType(0x50544F4C), id: 1)   // 'PTOL'
    let st = RegisterEventHotKey(UInt32(kVK_ANSI_P), UInt32(controlKey | optionKey | shiftKey), id,
                                 GetApplicationEventTarget(), 0, &hotkeyRef)
    if st != noErr { hotkeyRef = nil; return false }
    return true
}
