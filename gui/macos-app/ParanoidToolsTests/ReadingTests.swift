// Reading the machine without lying: unknown stays unknown, damaged or hostile files never become "guarded"
// or "off", and the window only stands behind full paths.
import XCTest
@testable import ParanoidTools

final class ReadingTests: XCTestCase {
    var dir: String!

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "pt-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: dir) }

    func testUncheckableContainerIsUnknownNotNone() {
        XCTAssertEqual(vaultLabelState(verdict: .closed, containerExists: nil), .unknown, "would invite a second vault")
        XCTAssertEqual(pathExists(dir + "/nope"), false)
        XCTAssertEqual(pathExists(dir), true)
    }

    func testSessionMissingAFieldIsDamaged() {
        XCTAssertNil(parseGuardSession("mount=/V", now: 0), "one line is not 'guarded forever'")
        XCTAssertNil(parseGuardSession("mount=/V\nstarted=10", now: 0))
    }

    func testAfter2038StillParses() {
        let t2040 = 2_208_988_800
        XCTAssertEqual(parseGuardSession("mount=/V\nstarted=\(t2040)\nttl_secs=600", now: t2040 + 100)?.remaining, 500)
    }

    func testOnlySmallRegularFilesAreRead() throws {
        let ok = dir + "/ok", big = dir + "/big", link = dir + "/link", fifo = dir + "/fifo"
        try "mount=/V\nstarted=1\nttl_secs=0\n".write(toFile: ok, atomically: true, encoding: .utf8)
        try String(repeating: "x", count: 5000).write(toFile: big, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: ok)
        XCTAssertEqual(mkfifo(fifo, 0o600), 0)
        XCTAssertNotNil(readSmallRegularFile(ok, limit: 4096))
        XCTAssertNil(readSmallRegularFile(big, limit: 4096), "too big is refused, not truncated")
        XCTAssertNil(readSmallRegularFile(link, limit: 4096), "symlinks are not followed")
        XCTAssertNil(readSmallRegularFile(fifo, limit: 4096), "a FIFO neither blocks nor counts")
    }

    func testSessionFolder() throws {
        XCTAssertEqual(readGuardSessions(dir: dir + "/missing", now: 0)?.count, 0, "no folder = known: no sessions")
        try "mount=/V\nstarted=1\nttl_secs=0\n".write(toFile: dir + "/_V", atomically: true, encoding: .utf8)
        try "junk".write(toFile: dir + "/.DS_Store", atomically: true, encoding: .utf8)
        XCTAssertEqual(readGuardSessions(dir: dir, now: 5)?.count, 1, "dotfiles are not sessions")
        try "mount=/W".write(toFile: dir + "/_W", atomically: true, encoding: .utf8)
        XCTAssertNil(readGuardSessions(dir: dir, now: 5), "one damaged session → the guard state is unknown")
    }

    func testRelativePathEntriesAreIgnored() throws {
        let bin = dir + "/bin"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: bin + "/panic", contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        XCTAssertEqual(findCLIs(env: ["PATH": bin], home: "/nonexistent")["panic"], bin + "/panic")
        let cwd = FileManager.default.currentDirectoryPath
        FileManager.default.changeCurrentDirectoryPath(dir)
        defer { FileManager.default.changeCurrentDirectoryPath(cwd) }
        XCTAssertNil(findCLIs(env: ["PATH": "bin"], home: "/nonexistent")["panic"], "a relative PATH entry is not trusted")
    }

    func testOnlyCLINamedFilesAreSessions() throws {
        XCTAssertTrue(isSessionFileName("_Volumes_SecretVault"))
        XCTAssertFalse(isSessionFileName("_Volumes_V.bak"), "a stray copy must not keep the vault 'guarded'")
        XCTAssertFalse(isSessionFileName("README.txt"))
        try "mount=/V\nstarted=1\nttl_secs=0\n".write(toFile: dir + "/_V", atomically: true, encoding: .utf8)
        try "anything".write(toFile: dir + "/notes.txt", atomically: true, encoding: .utf8)
        try "anything".write(toFile: dir + "/README", atomically: true, encoding: .utf8)
        try "mount=/V\nstarted=1\nttl_secs=0\n".write(toFile: dir + "/_V_copy", atomically: true, encoding: .utf8)
        XCTAssertEqual(readGuardSessions(dir: dir, now: 5)?.count, 1, "foreign files and copies are skipped, not 'damaged'")
        XCTAssertEqual(sessionFileName(forMount: "/Volumes/Сейф 1"), "_Volumes_" + String(repeating: "_", count: 9) + "1")
    }

    func testDamagedUTF8IsRefused() {
        let p = dir + "/bad"
        FileManager.default.createFile(atPath: p, contents: Data([0x6D, 0x3D, 0xFF, 0xFE, 0x0A]))
        XCTAssertNil(readSmallRegularFile(p, limit: 4096))
    }

    func testCaptureDoesNotHangOnAnInheritedStdout() {
        // The child exits at once, its background grandchild keeps stdout open for 30 s.
        let t = Date()
        XCTAssertEqual(capture("/bin/sh", ["-c", "echo hi; sleep 30 &"], timeout: 1), "")
        XCTAssertLessThan(Date().timeIntervalSince(t), 5)
        XCTAssertEqual(capture("/bin/echo", ["ok"]), "ok\n")
    }

    func testStateDirOneRule() {
        XCTAssertEqual(effectiveStateDir(env: ["VW_STATE_DIR": ""], home: "/Users/x"), "/Users/x/.vaultwatch/sessions")
        XCTAssertEqual(effectiveStateDir(env: ["VW_STATE_DIR": "/s"], home: "/Users/x"), "/s")
    }

    func testUsablePaths() {
        XCTAssertTrue(isUsablePath("/Volumes/My Vault"))
        XCTAssertFalse(isUsablePath("~alice/V"))
        XCTAssertFalse(isUsablePath("Vault"))
        XCTAssertFalse(isUsablePath("/Volumes/A\nB"))
    }

    @MainActor
    func testOldBoolHotkeySettingIsMigrated() {
        let d = UserDefaults(suiteName: "pt-hk-\(UUID())")!
        d.set(false, forKey: SettingsKey.panicHotkey)
        AppModel.migrateHotkeySetting(d)
        XCTAssertEqual(d.string(forKey: SettingsKey.panicHotkey), HotkeyPreset.off.rawValue, "off stays off")
        d.set(true, forKey: SettingsKey.panicHotkey)
        AppModel.migrateHotkeySetting(d)
        XCTAssertEqual(d.string(forKey: SettingsKey.panicHotkey), HotkeyPreset.ctrlOptShiftP.rawValue)
        d.set(HotkeyPreset.ctrlOptShiftL.rawValue, forKey: SettingsKey.panicHotkey)
        AppModel.migrateHotkeySetting(d)
        XCTAssertEqual(d.string(forKey: SettingsKey.panicHotkey), HotkeyPreset.ctrlOptShiftL.rawValue, "presets untouched")
    }
}
