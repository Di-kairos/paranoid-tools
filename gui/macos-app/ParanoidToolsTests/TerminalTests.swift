// The path from a button to Terminal: quoting must survive odd vault paths, or the command hits another vault.
import XCTest
@testable import ParanoidTools

final class TerminalTests: XCTestCase {
    func testShellQuote() {
        XCTAssertEqual(shellQuote("/Volumes/My Vault"), "'/Volumes/My Vault'")
        XCTAssertEqual(shellQuote("it's"), "'it'\\''s'")
    }

    func testBothVaultVariablesTravel() {
        let c = terminalCommand("securetrash vault open", volume: "/Volumes/V", path: "/Users/x/V.sparsebundle")
        XCTAssertEqual(c, "ST_VAULT_VOLUME='/Volumes/V' ST_VAULT_PATH='/Users/x/V.sparsebundle' securetrash vault open")
    }

    func testAppleScriptEscaping() {
        let s = terminalScript(terminalCommand("x", volume: "/V\"q", path: "/it's"))
        // the quote inside the path is escaped for AppleScript; the backslash from shellQuote is doubled first
        XCTAssertTrue(s.contains("ST_VAULT_VOLUME='/V\\\"q'"), s)
        XCTAssertTrue(s.contains("'/it'\\\\''s'"), s)
        XCTAssertTrue(s.hasPrefix("tell application \"Terminal\""))
    }
}
