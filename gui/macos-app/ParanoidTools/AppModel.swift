// One read of the machine shared by every screen: polled, and re-read when the window comes back
// to the front — the usual moment is right after the person finished something in Terminal.
import AppKit
import Observation

@MainActor @Observable
final class AppModel {
    var snapshot: Snapshot?
    var readAt = Date()

    func refresh() async {
        let s = await Task.detached { readSnapshot() }.value
        snapshot = s
        readAt = Date()
    }

    func run() async {
        // ponytail: fixed 15 s poll, as ParanoidBar's default; a setting when someone needs another pace.
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(15))
        }
    }
}
