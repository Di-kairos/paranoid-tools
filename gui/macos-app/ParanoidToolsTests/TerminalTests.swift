// The path from a button to Terminal: quoting must survive odd vault paths, or the command hits another vault.
import XCTest
@testable import ParanoidTools

final class TerminalTests: XCTestCase {
    func testShellQuote() {
        XCTAssertEqual(shellQuote("/Volumes/My Vault"), "'/Volumes/My Vault'")
        XCTAssertEqual(shellQuote("it's"), "'it'\\''s'")
    }

    func testBothVaultVariablesTravelAndEveryWordIsQuoted() {
        let c = terminalCommand(executable: "/Users/x/.local/bin/securetrash", args: ["vault", "open"],
                                volume: "/Volumes/V", path: "/Users/x/V.sparsebundle")
        XCTAssertEqual(c, "ST_VAULT_VOLUME='/Volumes/V' ST_VAULT_PATH='/Users/x/V.sparsebundle' '/Users/x/.local/bin/securetrash' 'vault' 'open'")
    }

    func testVwStateDirTravelsWhenSet() {
        let c = terminalCommand(executable: "/b/vaultwatch", args: ["status"], volume: "/V", path: "/p", vwStateDir: "/s d")
        XCTAssertTrue(c.contains("VW_STATE_DIR='/s d' "), c)
    }

    func testMountPointIsOneArgument() {
        // A mount point with spaces and a quote stays ONE argument for vaultwatch.
        let c = terminalCommand(executable: "/b/vaultwatch", args: ["stop", "/Volumes/Bob's Vault"], volume: "/V", path: "/p")
        XCTAssertTrue(c.hasSuffix("'stop' '/Volumes/Bob'\\''s Vault'"), c)
    }

    func testAppleScriptEscaping() {
        let s = terminalScript(terminalCommand(executable: "/b/x", args: [], volume: "/V\"q", path: "/it's"))
        XCTAssertTrue(s.contains("ST_VAULT_VOLUME='/V\\\"q'"), s)
        XCTAssertTrue(s.contains("'/it'\\\\''s'"), s)
        XCTAssertTrue(s.hasPrefix("tell application \"Terminal\""))
    }

    func testControlCharactersAreRefused() {
        XCTAssertTrue(hasControlCharacters("/Volumes/A\nrm -rf ~"))
        XCTAssertTrue(hasControlCharacters("/Volumes/A\r"))
        XCTAssertFalse(hasControlCharacters("/Volumes/Мой сейф 'x'"))
    }

    func testPanicTriggerTravels() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(withPanicTrigger(tool: "panic", args: ["now", "--hard"], now: t0), ["now", "--hard", "--trigger-ms", "1800000000000"])
        XCTAssertEqual(withPanicTrigger(tool: "panic", args: ["status"], now: t0), ["status"])
        XCTAssertEqual(withPanicTrigger(tool: "seedsplit", args: ["now"], now: t0), ["now"])
    }
}
