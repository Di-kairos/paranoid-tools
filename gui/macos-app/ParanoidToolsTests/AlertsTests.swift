// Notification rules, the double-press panic, and where commands send the vault — the background half of the app.
import XCTest
@testable import ParanoidTools

final class AlertsTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testClosedVaultResetsEverything() {
        var st = NotifyState(); st.ttlWarned = true; st.openSince = t0
        let (ev, next) = decideNotifications(open: false, ttl: nil, guarded: false, now: t0, state: st)
        XCTAssertEqual(ev, []); XCTAssertEqual(next, NotifyState())
    }

    func testTtlWarnFiresOncePerEpisode() {
        let (e1, s1) = decideNotifications(open: true, ttl: 100, guarded: true, now: t0, state: NotifyState())
        XCTAssertEqual(e1, [.ttlWarn])
        let (e2, s2) = decideNotifications(open: true, ttl: 85, guarded: true, now: t0, state: s1)
        XCTAssertEqual(e2, [])
        let (e3, _) = decideNotifications(open: true, ttl: 0, guarded: true, now: t0, state: s2)
        XCTAssertEqual(e3, [.ttlExpired])
    }

    func testExtendedSessionRearms() {
        let (_, s1) = decideNotifications(open: true, ttl: 100, guarded: true, now: t0, state: NotifyState())
        let (_, s2) = decideNotifications(open: true, ttl: 3600, guarded: true, now: t0, state: s1)
        let (e3, _) = decideNotifications(open: true, ttl: 90, guarded: true, now: t0, state: s2)
        XCTAssertEqual(e3, [.ttlWarn])
    }

    func testLongOpenOnlyWithoutGuard() {
        let (_, s1) = decideNotifications(open: true, ttl: nil, guarded: false, now: t0, state: NotifyState())
        let (e2, _) = decideNotifications(open: true, ttl: nil, guarded: false, now: t0.addingTimeInterval(1801), state: s1)
        XCTAssertEqual(e2, [.longOpen])
        let (e3, _) = decideNotifications(open: true, ttl: nil, guarded: true, now: t0.addingTimeInterval(1801), state: s1)
        XCTAssertEqual(e3, [], "a guarded vault is not 'forgotten open'")
    }

    func testPanicDoublePress() {
        XCTAssertFalse(panicShouldFire(now: t0, armedAt: nil))
        XCTAssertTrue(panicShouldFire(now: t0.addingTimeInterval(1.5), armedAt: t0))
        XCTAssertFalse(panicShouldFire(now: t0.addingTimeInterval(2.5), armedAt: t0))
        XCTAssertFalse(panicShouldFire(now: t0.addingTimeInterval(-1), armedAt: t0), "clock set back")
    }

    func testVaultLocationPriority() {
        let d = UserDefaults(suiteName: "pt-tests-\(UUID())")!
        let env = ["ST_VAULT_VOLUME": "/Volumes/Env", "ST_VAULT_PATH": "/env.sparsebundle"]
        XCTAssertEqual(vaultLocation(defaults: d, env: [:], home: "/Users/x").mount, "/Volumes/SecretVault")
        XCTAssertEqual(vaultLocation(defaults: d, env: [:], home: "/Users/x").container, "/Users/x/SecureVault.sparsebundle")
        XCTAssertEqual(vaultLocation(defaults: d, env: env, home: "/Users/x").mount, "/Volumes/Env")
        d.set("/Volumes/Mine", forKey: SettingsKey.vaultVolume)
        d.set("~/Mine.sparsebundle", forKey: SettingsKey.vaultPath)
        let l = vaultLocation(defaults: d, env: env, home: "/Users/x")
        XCTAssertEqual(l.mount, "/Volumes/Mine", "Settings beat the environment")
        XCTAssertEqual(l.container, "/Users/x/Mine.sparsebundle", "~ expanded: the CLI gets it single-quoted")
        d.set("~alice/V", forKey: SettingsKey.vaultPath)
        XCTAssertEqual(vaultLocation(defaults: d, env: env, home: "/Users/x").container, "~alice/V", "only ~ and ~/ expand")
        d.set("/Volumes/Trailing ", forKey: SettingsKey.vaultVolume)
        XCTAssertEqual(vaultLocation(defaults: d, env: env, home: "/Users/x").mount, "/Volumes/Trailing ", "spaces kept")
        d.set("   ", forKey: SettingsKey.vaultVolume)
        XCTAssertEqual(vaultLocation(defaults: d, env: env, home: "/Users/x").mount, "/Volumes/Env", "blank setting = unset")
    }

    func testParseVersion() {
        XCTAssertEqual(parseVersion("securetrash 0.5.12\n"), "0.5.12")
        XCTAssertNil(parseVersion("✗ unknown command"))
        XCTAssertNil(parseVersion(""))
    }

    // Same cases as ParanoidBar's --selftest: the two apps and the launcher must agree on consent.
    func testUpdateConsent() {
        XCTAssertEqual(updateConsent(env: nil, file: nil), "")
        XCTAssertEqual(updateConsent(env: nil, file: "on\n"), "on")
        XCTAssertEqual(updateConsent(env: nil, file: "maybe"), "")
        XCTAssertEqual(updateConsent(env: "0", file: "on"), "off")
        XCTAssertEqual(updateConsent(env: "1", file: "off"), "on")
    }

    func testUpdateCacheStaleAndAnnounceOnce() {
        XCTAssertTrue(updateCacheStale(mtime: nil, now: t0))
        XCTAssertFalse(updateCacheStale(mtime: t0.addingTimeInterval(-3600), now: t0))
        XCTAssertTrue(updateCacheStale(mtime: t0.addingTimeInterval(-86400), now: t0))
        XCTAssertFalse(shouldAnnounceUpdate(summary: "", lastAnnounced: ""))
        XCTAssertTrue(shouldAnnounceUpdate(summary: "panic 0.1.19→0.1.20", lastAnnounced: ""))
        XCTAssertFalse(shouldAnnounceUpdate(summary: "panic 0.1.19→0.1.20", lastAnnounced: "panic 0.1.19→0.1.20\n"))
        XCTAssertTrue(shouldAnnounceUpdate(summary: "panic 0.1.19→0.1.21", lastAnnounced: "panic 0.1.19→0.1.20"))
    }

    func testPollSecondsClamped() {
        XCTAssertEqual(pollSeconds(0), 15)        // never set
        XCTAssertEqual(pollSeconds(4), 15)
        XCTAssertEqual(pollSeconds(5), 5)
        XCTAssertEqual(pollSeconds(300), 300)
        XCTAssertEqual(pollSeconds(1e12), 3600)
        XCTAssertEqual(pollSeconds(.infinity), 3600)
        XCTAssertEqual(pollSeconds(.nan), 15)
    }
}
