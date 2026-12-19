// rubis-sign.swift — fixture signer for test/verify-rubis.bats. Throwaway keys only.
// Key files use Sparkle's --ed-key-file format (Base64 of the 32-byte seed), so the same
// key also drives the real Sparkle sign_update in the cross-check.
//   keygen <seed-file>               write a new seed, print the Base64 public key
//   sign-feed <seed-file> <file>     append the Sparkle 2.9.6 signature block (common_cli/Signing.swift)
//   sign-file <seed-file> <file>     print the Base64 Ed25519 signature of every byte
import CryptoKit
import Foundation

let a = CommandLine.arguments
func key(_ path: String) -> Curve25519.Signing.PrivateKey {
    let s = try! String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    return try! Curve25519.Signing.PrivateKey(rawRepresentation: Data(base64Encoded: s)!)
}
switch a.count > 1 ? a[1] : "" {
case "keygen":
    let k = Curve25519.Signing.PrivateKey()
    try! k.rawRepresentation.base64EncodedString().write(toFile: a[2], atomically: true, encoding: .utf8)
    print(k.publicKey.rawRepresentation.base64EncodedString())
case "sign-feed":
    let content = try! Data(contentsOf: URL(fileURLWithPath: a[3]))
    let sig = try! key(a[2]).signature(for: content).base64EncodedString()
    var out = content
    out.append(Data("<!-- sparkle-signatures:\nedSignature: \(sig)\nlength: \(content.count)\n-->\n".utf8))
    try! out.write(to: URL(fileURLWithPath: a[3]))
case "sign-file":
    print(try! key(a[2]).signature(for: Data(contentsOf: URL(fileURLWithPath: a[3]))).base64EncodedString())
default:
    FileHandle.standardError.write(Data("usage: rubis-sign keygen|sign-feed|sign-file …\n".utf8)); exit(64)
}
