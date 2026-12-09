// The state contract (test/state-contract.json) driven through this app's copy of the rules.
import XCTest
@testable import ParanoidTools

final class VaultStateTests: XCTestCase {
    let mp = "/Volumes/SecretVault"

    func testR1Mounted() {
        XCTAssertEqual(vaultVerdict(mountedVolumes: [mp, "/"], mountPoint: mp), .open)
        XCTAssertEqual(vaultVerdict(mountedVolumes: [mp + "/"], mountPoint: mp), .open, "trailing slash is the same volume")
        XCTAssertEqual(vaultVerdict(mountedVolumes: [mp], mountPoint: mp + "/"), .open, "and the other way round")
    }

    func testR2PathExistsNotMounted() {
        XCTAssertEqual(vaultVerdict(mountedVolumes: ["/"], mountPoint: mp), .closed)
    }

    func testR3TableUnreadable() {
        XCTAssertEqual(vaultVerdict(mountedVolumes: nil, mountPoint: mp), .unknown)
    }

    func testR4NoContainer() {
        XCTAssertEqual(vaultLabelState(verdict: .closed, containerExists: false), VaultVerdict.none)
        XCTAssertEqual(vaultLabelState(verdict: .closed, containerExists: true), .closed)
    }

    func testR5AttachedNotUsable() {
        XCTAssertNotEqual(vaultVerdict(mountedVolumes: ["/Volumes/Other"], mountPoint: mp), .open)
    }

    func testR6UnknownIsNotAnAlarm() {
        XCTAssertEqual(vaultLabelState(verdict: .unknown, containerExists: true), .unknown)
        XCTAssertEqual(vaultLabelState(verdict: .unknown, containerExists: false), .unknown, "unknown never becomes 'none'")
    }

    func testGuardSession() {
        let s = parseGuardSession("mount=/Volumes/SecretVault\nstarted=1000\nttl_secs=600\n", now: 1100)
        XCTAssertEqual(s, GuardSession(mount: mp, remaining: 500))
        XCTAssertEqual(parseGuardSession("mount=/V\nstarted=1000\nttl_secs=0", now: 5000)?.remaining, nil)
        XCTAssertEqual(parseGuardSession("mount=/V\nstarted=1000\nttl_secs=10", now: 5000)?.remaining, 0, "expired clamps at 0")
        XCTAssertNil(parseGuardSession("started=1\n", now: 2), "no mount → no session")
    }

    func testFormatDuration() {
        XCTAssertEqual(formatDuration(309), "5m 9s")
        XCTAssertEqual(formatDuration(3909), "1h 5m 9s")
    }
}
