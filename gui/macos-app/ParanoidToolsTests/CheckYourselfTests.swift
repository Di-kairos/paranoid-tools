// Экран «Check It Yourself» не должен разойтись со скриптом, который лежит в бандле: ключ, команда, версия, хосты.
import CryptoKit
import XCTest
@testable import ParanoidTools

final class CheckYourselfTests: XCTestCase {
    private func script() throws -> String {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "verify-releases", ofType: "sh"), "script is not in the bundle")
        return try String(contentsOfFile: path, encoding: .utf8)
    }

    func testButtonsHandOverTheRightArguments() {
        XCTAssertEqual(ReleaseCheck.tools.arguments, [])          // обычный режим не меняется
        XCTAssertEqual(ReleaseCheck.app.arguments, ["--gui"])
    }

    func testPinnedValuesMatchTheBundledScript() throws {
        let s = try script()
        XCTAssertTrue(s.contains("PUB=\"${PT_VERIFY_PUBKEY:-\(CheckYourselfContent.pinnedKey)}\""))
        XCTAssertTrue(s.contains("GUI_TEAM=\"\(CheckYourselfContent.teamID)\""))
        XCTAssertTrue(s.contains("GUI_BUNDLE=\"\(CheckYourselfContent.bundleID)\""))
        XCTAssertTrue(s.contains("GUI_VERSION=\"\(CheckYourselfContent.pinnedAppVersion)\""))
    }

    func testFingerprintIsOfThePinnedKey() throws {
        let blob = try XCTUnwrap(Data(base64Encoded: String(CheckYourselfContent.pinnedKey.split(separator: " ")[1])))
        let b64 = Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
        XCTAssertEqual("SHA256:" + b64, CheckYourselfContent.pinnedFingerprint)
    }

    /// Каждый https-адрес в скрипте — хост из списка соединений экрана.
    func testEveryHostInTheScriptIsListed() throws {
        let s = try script()
        let hosts = try NSRegularExpression(pattern: "https://([A-Za-z0-9.-]+)")
            .matches(in: s, range: NSRange(s.startIndex..., in: s))
            .map { String(s[Range($0.range(at: 1), in: s)!]) }
        XCTAssertFalse(hosts.isEmpty)
        for h in Set(hosts) { XCTAssertTrue(ConnectionHosts.all.contains(h), "\(h) is not on the Where-it-goes-online list") }
        XCTAssertEqual(Set(CheckYourselfContent.connections.map(\.host)), Set(ConnectionHosts.all))
    }
}
