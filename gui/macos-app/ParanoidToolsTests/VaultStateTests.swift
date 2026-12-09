// The state contract (test/state-contract.json) driven through this app's copy of the rules.
import XCTest
@testable import ParanoidTools

final class VaultStateTests: XCTestCase {
    let mp = "/Volumes/SecretVault"

    func testR1Mounted() {
        XCTAssertEqual(vaultVerdict(mountedVolumes: [mp, "/"], mountPoint: mp), .open, "R1-mounted")
        XCTAssertEqual(vaultVerdict(mountedVolumes: [mp + "/"], mountPoint: mp), .open, "trailing slash is the same volume")
        XCTAssertEqual(vaultVerdict(mountedVolumes: [mp], mountPoint: mp + "/"), .open, "and the other way round")
    }

    func testR2PathExistsNotMounted() {
        XCTAssertEqual(vaultVerdict(mountedVolumes: ["/"], mountPoint: mp), .closed, "R2-path-exists-not-mounted")
    }

    func testR3TableUnreadable() {
        XCTAssertEqual(vaultVerdict(mountedVolumes: nil, mountPoint: mp), .unknown, "R3-table-unreadable")
        XCTAssertEqual(vaultVerdict(mountedVolumes: [], mountPoint: mp), .unknown, "empty output is unreadable, not closed")
    }

    func testR4NoContainer() {
        XCTAssertEqual(vaultLabelState(verdict: .closed, containerExists: false), VaultVerdict.none, "R4-no-container")
        XCTAssertEqual(vaultLabelState(verdict: .closed, containerExists: true), .closed)
    }

    func testR5AttachedNotUsable() {
        XCTAssertNotEqual(vaultVerdict(mountedVolumes: ["/Volumes/Other"], mountPoint: mp), .open, "R5-attached-not-usable")
    }

    func testR6UnknownIsNotAnAlarm() {
        XCTAssertEqual(vaultLabelState(verdict: .unknown, containerExists: true), .unknown, "R6-unknown-is-not-an-alarm")
        XCTAssertEqual(vaultLabelState(verdict: .unknown, containerExists: false), .unknown, "unknown never becomes 'none'")
    }

    func testGuardSession() {
        let s = parseGuardSession("mount=/Volumes/SecretVault\nstarted=1000\nttl_secs=600\n", now: 1100)
        XCTAssertEqual(s, GuardSession(mount: mp, remaining: 500))
        XCTAssertEqual(parseGuardSession("mount=/V\nstarted=1000\nttl_secs=0", now: 5000)?.remaining, nil)
        XCTAssertEqual(parseGuardSession("mount=/V\nstarted=1000\nttl_secs=10", now: 5000)?.remaining, 0, "expired clamps at 0")
        XCTAssertNil(parseGuardSession("started=1\n", now: 2), "no mount → no session")
    }

    func testDamagedSessionFileCannotCrash() {
        XCTAssertNil(parseGuardSession("mount=/V\nstarted=9223372036854775807\nttl_secs=9223372036854775807", now: 0))
        XCTAssertNil(parseGuardSession("mount=/V\nstarted=abc\nttl_secs=60", now: 0), "garbage is not a session")
        XCTAssertNil(parseGuardSession("mount=/V\nstarted=1\nttl_secs=-5", now: 0))
    }

    func testNearestDeadlineWins() {
        let open = GuardSession(mount: mp, remaining: nil)
        let soon = GuardSession(mount: mp + "/", remaining: 45)
        let later = GuardSession(mount: mp, remaining: 900)
        let other = GuardSession(mount: "/Volumes/Other", remaining: 5)
        XCTAssertEqual(mergeGuardSessions([open, later, soon, other], mountPoint: mp)?.remaining, 45)
        XCTAssertEqual(mergeGuardSessions([open], mountPoint: mp), GuardSession(mount: mp, remaining: nil))
        XCTAssertNil(mergeGuardSessions([other], mountPoint: mp), "another volume's session does not guard this one")
    }

    func testFormatDuration() {
        XCTAssertEqual(formatDuration(309), "5m 9s")
        XCTAssertEqual(formatDuration(3909), "1h 5m 9s")
    }
}
