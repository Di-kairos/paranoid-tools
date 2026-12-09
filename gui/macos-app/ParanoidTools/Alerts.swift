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

/// Native notifications under this app's own name. ParanoidBar used osascript `display notification`
/// because a bare binary cannot; that route posts as Script Editor and is dropped silently when Script Editor
/// has no notification permission (Antigravity research, s70). No secrets in the text — state only.
/// Until the person answers the permission prompt, notices wait here instead of being lost: on first launch
/// a short guard TTL could otherwise warn into the void. Delivered once the answer is yes.
@MainActor private var pendingNotices: [(text: String, mount: String?)]? = []

@MainActor
func requestNotificationPermission() {
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
        Task { @MainActor in
            let waiting = pendingNotices ?? []
            pendingNotices = nil
            // Only the newest notice, and only if the vault is still open: a warning queued before the answer
            // may describe a vault that has closed since.
            if granted, let last = waiting.last, let s = AppModel.shared.snapshot, s.vault == .open, s.mountPoint == last.mount {
                post(last.text)
            }
        }
    }
}

@MainActor
func notify(_ text: String) {
    if pendingNotices != nil { pendingNotices?.append((text, AppModel.shared.snapshot?.mountPoint)); return }
    post(text)
}

private func post(_ text: String) {
    let content = UNMutableNotificationContent()
    content.title = "Paranoid Tools"
    content.body = text
    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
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
