// rubis-verify.swift — checks the latest published release of Rubis Music
// (com.dikairos.escapement) without trusting the update feed, the GitHub account
// that hosts it, or the app itself. Foundation + CryptoKit only, one file.
//
// Build (production) — compile, then sign with the hardened runtime, which makes dyld ignore
// DYLD_INSERT_LIBRARIES and the like (a plain swiftc build is only linker-signed and loads them;
// verify-releases.sh --rubis refuses such a helper). Ad-hoc identity here; a shipped copy
// carries a Developer ID:
//   swiftc -O -o rubis-verify/rubis-verify rubis-verify/rubis-verify.swift
//   codesign -f -s - -o runtime rubis-verify/rubis-verify
// Build (tests only — NEVER ship this one):
//   swiftc -O -D RUBIS_VERIFY_TESTING -o <somewhere>/rubis-verify-test rubis-verify/rubis-verify.swift
//
// It reports three separate results, each "verified", "mismatch" or "could not verify",
// with the date of the check, the version (when known) and the reason:
//   signature — the disk image is exactly the bytes the pinned Rubis key signed; Apple
//               accepts the image and the app inside as notarized Developer ID code of
//               team TA24A89R8H; the app is com.dikairos.escapement.
//   version   — the signed feed's top release is its highest build, and the app inside
//               the image carries exactly that CFBundleVersion and CFBundleShortVersionString.
//   freshness — whether that release is the newest one. Always "could not verify" in this
//               version: there is no trusted, time-limited statement of the latest
//               release, and a correctly signed OLD feed can be replayed forever.
// Exit code: 0 every result verified, 1 anything did not match, 2 the check is incomplete.
// Because freshness is never verified here, the exit code is never 0 in this version.
//
// What it never does: run anything from the image, mount an image whose bytes did not
// pass the Ed25519 check and Apple's checks, read the feed's XML before its signature
// verified, take the key from the feed, the app or the environment (production build).
//
// Not defended: a process that controls the environment of the bash wrapper
// verify-releases.sh (BASH_ENV, exported functions) — run this binary directly when that
// environment is not trusted; and any process running as the same user, which can swap the
// image in the work directory between the checks or replace this helper.

import CryptoKit
import Foundation

// MARK: - Pinned trust anchors (production)

// Sparkle EdDSA public key of Rubis — the SUPublicEDKey of Rubis/project.yml, pinned here
// independently so a changed feed or app cannot bring its own key.
let pinnedKeyBase64 = "B9ET1V4F1uNjHOjG+kJROT8Z1oajNxBbAX9UNrQ/sjg="
// SHA-256 of the 32 raw key bytes; checked at start so a typo in the key above fails loudly.
let pinnedKeyFingerprint = "dd37bb3a1d2a5e51c6273f45e54fa8c6e7dd1ec9b995a58b3a826b9e7cc9671b"
// SHA-256 fingerprints (hex) of revoked keys. A copy of this program built before a
// revocation does not know about it — revocation reaches only updated copies.
let revokedKeyFingerprints: [String] = []
let teamID = "TA24A89R8H"
let bundleID = "com.dikairos.escapement"
let appName = "Rubis Music.app"
let feedURLString = "https://raw.githubusercontent.com/Di-kairos/rubis-releases/main/appcast.xml"
// The only image URL accepted for version V: <dmgPrefix>v<V>/RubisMusic-<V>.dmg
let dmgPrefix = "https://github.com/Di-kairos/rubis-releases/releases/download/"
let pinnedFeedHosts: Set<String> = ["raw.githubusercontent.com"]
// GitHub answers a release download with a redirect to its asset storage.
let pinnedDMGHosts: Set<String> = ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]
// True since the first signed feed (Rubis 0.11.11, checked live on 2026-12-22): an unsigned
// feed is a signature MISMATCH (exit 1); why the signature is missing (removed on the way,
// or a publishing mistake) is not known and is not claimed.
let feedSigningRequired = true
let sparkleNS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
let maxFeedBytes = 2 << 20      // the live feed with 41 releases is ~44 KB
let maxDMGBytes = 512 << 20     // the 0.11.10 image is ~13 MB
// Developer ID Application certificate issued by Apple to team TA24A89R8H.
let developerIDRequirement = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
    + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
    + " and certificate leaf[subject.OU] = \"\(teamID)\""
// stapler is looked up at fixed paths only: /usr/bin/stapler is an xcrun shim that pops
// an installer dialog on a Mac without developer tools.
let staplerPaths = ["/Library/Developer/CommandLineTools/usr/bin/stapler",
                    "/Applications/Xcode.app/Contents/Developer/usr/bin/stapler"]

// MARK: - Language (as verify-releases.sh: PT_LANG → ST_LANG → LC_ALL → LANG)

let env = ProcessInfo.processInfo.environment
let isRU: Bool = {
    let v = ["PT_LANG", "ST_LANG", "LC_ALL", "LANG"].lazy.compactMap { env[$0] }.first { !$0.isEmpty } ?? ""
    return v.hasPrefix("ru")
}()
struct Msg {
    let en: String, ru: String
    var text: String { isRU ? ru : en }
}

// MARK: - Configuration: production values, overridable ONLY in the test build

struct Config {
    var key = Data(base64Encoded: pinnedKeyBase64) ?? Data()
    var revoked = revokedKeyFingerprints
    var feedURL = URL(string: feedURLString)!
    var feedHosts = pinnedFeedHosts
    var dmgHosts = pinnedDMGHosts
    var dmgBase = dmgPrefix          // where the image for an accepted URL is fetched from
    var requireSignedFeed = feedSigningRequired
    var tools: [String: String?] = [
        "codesign": "/usr/bin/codesign",
        "spctl": "/usr/sbin/spctl",
        "hdiutil": "/usr/bin/hdiutil",
        "stapler": staplerPaths.first { FileManager.default.isExecutableFile(atPath: $0) },
    ]
    // Child processes get a fixed, minimal environment in production.
    var childEnv = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
    var testLog: String?
}

var cfg = Config()

func sha256Hex(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

#if RUBIS_VERIFY_TESTING
// Test seams. They exist only when compiled with -D RUBIS_VERIFY_TESTING; the
// production build contains none of this code and none of these variable names.
let testBanner = "!!! TEST BUILD (RUBIS_VERIFY_TESTING): trust anchors come from the environment — this result proves NOTHING about real Rubis releases !!!"
print(testBanner)
FileHandle.standardError.write(Data((testBanner + "\n").utf8))
if let k = env["RV_TEST_PUBKEY"], let d = Data(base64Encoded: k) { cfg.key = d }
if let r = env["RV_TEST_REVOKED"] { cfg.revoked.append(r) }
if let f = env["RV_TEST_FEED_URL"], let u = URL(string: f) { cfg.feedURL = u; cfg.feedHosts = [u.host ?? ""] }
if let b = env["RV_TEST_DMG_BASE"] {
    cfg.dmgBase = b
    if let h = URL(string: b)?.host, !h.isEmpty { cfg.dmgHosts = [h] }   // the tests' loopback server
}
// One more allowed host (for both downloads), to show that an allowed host is still refused over http.
if let h = env["RV_TEST_EXTRA_HOST"] { cfg.feedHosts.insert(h); cfg.dmgHosts.insert(h) }
if let v = env["RV_TEST_FEED_SIGNING_REQUIRED"] { cfg.requireSignedFeed = v == "1" }
if let dir = env["RV_TEST_TOOLS_DIR"] {
    for name in ["codesign", "spctl", "hdiutil", "stapler"] { cfg.tools[name] = dir + "/" + name }
}
cfg.childEnv = env
cfg.testLog = env["RV_TEST_LOG"]
#else
// The production key must be the one whose fingerprint is published.
guard cfg.key.count == 32, sha256Hex(cfg.key) == pinnedKeyFingerprint else {
    print("internal error: the pinned Rubis key does not match its pinned fingerprint")
    exit(2)
}
#endif

func testLog(_ line: String) {
    guard let path = cfg.testLog, let h = FileHandle(forWritingAtPath: path) else { return }
    h.seekToEndOfFile(); h.write(Data((line + "\n").utf8)); h.closeFile()
}

// MARK: - Results and output

enum State { case verified, mismatch, couldNotVerify }
struct Outcome { var state: State; var reason: Msg }

let checkDate: String = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "yyyy-MM-dd HH:mm 'UTC'"
    return f.string(from: Date())
}()
let tty = isatty(1) == 1
func color(_ code: String, _ s: String) -> String { tty ? "\u{1B}[\(code)m\(s)\u{1B}[0m" : s }

var signature = Outcome(state: .couldNotVerify, reason: Msg(en: "not checked", ru: "не проверялась"))
var version = Outcome(state: .couldNotVerify, reason: Msg(en: "not checked", ru: "не проверялась"))
let freshness = Outcome(state: .couldNotVerify, reason: Msg(
    en: "there is no trusted, time-limited statement of the latest release; a correctly signed old feed can be replayed, so \"this is the newest release\" cannot be established",
    ru: "нет доверенного источника актуальной версии с ограниченным сроком действия; старую подписанную ленту можно подсовывать снова, поэтому «это последний выпуск» подтвердить нельзя"))
var releaseVersion: String?   // "0.11.11 (42)" once read from a feed whose signature verified

var mountPoint: String?
var workDir: String?

/// A volume is mounted at p when p sits on another device than its parent directory.
func isMounted(_ p: String) -> Bool {
    var a = stat(), b = stat()
    return stat(p, &a) == 0 && stat(p + "/..", &b) == 0 && a.st_dev != b.st_dev
}

func cleanup() {
    if let m = mountPoint {
        mountPoint = nil
        // Always detached — a second, forced attempt if the first one is refused.
        // isMounted: if hdiutil could not even attach, there is nothing left to report.
        if run("hdiutil", ["detach", m]).status != 0 && run("hdiutil", ["detach", "-force", m]).status != 0 && isMounted(m) {
            // Still mounted: the work directory is kept too (it holds the mount point).
            workDir = nil
            print(isRU ? "Внимание: образ остался подключён в \(m); отключите: hdiutil detach -force \"\(m)\""
                       : "Note: the disk image is still mounted at \(m); detach it with: hdiutil detach -force \"\(m)\"")
        }
    }
    if let w = workDir {
        workDir = nil
        if (try? FileManager.default.removeItem(atPath: w)) == nil {
            print(isRU ? "Внимание: рабочий каталог не удалён: \(w)" : "Note: the work directory was not removed: \(w)")
        }
    }
}

func finish() -> Never {
    cleanup()
    let names = [Msg(en: "signature", ru: "подпись"), Msg(en: "version", ru: "версия"), Msg(en: "freshness", ru: "свежесть")]
    let results = [signature, version, freshness]
    print(isRU ? "Rubis Music — проверка выпуска" : "Rubis Music — release check")
    for (name, r) in zip(names, results) {
        let (mark, word): (String, Msg) = {
            switch r.state {
            case .verified: return (color("32", "✓"), Msg(en: "verified", ru: "проверено"))
            case .mismatch: return (color("31", "✗"), Msg(en: "MISMATCH", ru: "НЕ СОВПАЛО"))
            case .couldNotVerify: return (color("33", "?"), Msg(en: "could not verify", ru: "не удалось проверить"))
            }
        }()
        let ver = releaseVersion.map { (isRU ? "версия " : "version ") + $0 } ?? (isRU ? "версия неизвестна" : "version unknown")
        print("\(mark) \(name.text): \(word.text) — \(checkDate), \(ver)")
        print("    \(r.reason.text)")
    }
    let ok = zip(names, results).filter { $0.1.state == .verified }.map { $0.0.text }
    let bad = zip(names, results).filter { $0.1.state == .mismatch }.map { $0.0.text }
    let open = zip(names, results).filter { $0.1.state == .couldNotVerify }.map { $0.0.text }
    var summary: [String] = []
    if !bad.isEmpty {
        summary.append(isRU ? "Не совпало: \(bad.joined(separator: ", ")) — этому выпуску доверять нельзя."
                            : "Did NOT match: \(bad.joined(separator: ", ")) — do not trust this release.")
    }
    if !ok.isEmpty {
        summary.append(isRU ? "Подтверждено: \(ok.joined(separator: ", "))." : "Established: \(ok.joined(separator: ", ")).")
    }
    if !open.isEmpty {
        summary.append(isRU ? "Не подтверждено: \(open.joined(separator: ", "))." : "Not established: \(open.joined(separator: ", ")).")
    }
    print(summary.joined(separator: " "))
    exit(!bad.isEmpty ? 1 : (open.isEmpty ? 0 : 2))
}

// The image is gone or unusable: nothing about the release itself could be checked.
func stopIncomplete(_ m: Msg) -> Never {
    signature = Outcome(state: .couldNotVerify, reason: m)
    version = Outcome(state: .couldNotVerify, reason: Msg(en: "not checked: \(m.en)", ru: "не проверялась: \(m.ru)"))
    finish()
}
func signatureMismatch(_ m: Msg) -> Never {
    signature = Outcome(state: .mismatch, reason: m)
    version = Outcome(state: .couldNotVerify, reason: Msg(
        en: "not checked: the release did not pass the signature check", ru: "не проверялась: выпуск не прошёл проверку подписи"))
    finish()
}
// The feed is authentic (its signature verified) but breaks the pinned format — the
// announcement itself is wrong, so the image is not even downloaded.
func feedFormatMismatch(_ m: Msg) -> Never {
    signature = Outcome(state: .couldNotVerify, reason: Msg(
        en: "the feed signature verified, but the image was not checked because the feed breaks the pinned format",
        ru: "подпись ленты верна, но образ не проверялся: лента нарушает закреплённый формат"))
    version = Outcome(state: .mismatch, reason: m)
    finish()
}

// Interrupted mid-check: still detach the image and remove the work directory.
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGINT, SIGTERM, SIGHUP] {
    signal(sig, SIG_IGN)
    let s = DispatchSource.makeSignalSource(signal: sig, queue: .global())
    s.setEventHandler { cleanup(); exit(2) }
    s.resume()
    signalSources.append(s)
}

// MARK: - Child processes (Apple's tools only, by absolute path, never via PATH)

func run(_ tool: String, _ args: [String]) -> (status: Int32, output: String) {
    guard let path = cfg.tools[tool] ?? nil else { return (-1, "\(tool) not found") }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.environment = cfg.childEnv
    let pipe = Pipe()
    p.standardOutput = pipe; p.standardError = pipe
    p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return (-1, "\(tool): \(error.localizedDescription)") }
    let out = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    // A tool killed by a signal has terminationStatus = the signal number (SIGQUIT = 3 would
    // read as spctl's "denied"): it gave no verdict, so it is reported like a failed launch.
    guard p.terminationReason == .exit else { return (-1, "\(tool) was killed by signal \(p.terminationStatus)") }
    return (p.terminationStatus, String(decoding: out, as: UTF8.self))
}
/// run() for a verification step: a tool that is missing, cannot be launched or was killed by
/// a signal (status -1) is an incomplete check, never a mismatch. A tool that exited and said no is the caller's.
func check(_ tool: String, _ args: [String]) -> (status: Int32, output: String) {
    let r = run(tool, args)
    if r.status == -1 {
        stopIncomplete(Msg(en: "could not run the system tool \(tool): \(r.output)",
                           ru: "не удалось запустить системную программу \(tool): \(r.output)"))
    }
    return r
}
/// spctl(8): exit 0 accepted, 3 denied; 1, 2 and 4 mean the assessment itself did not
/// happen (operation failed, bad arguments, deprecated) — an incomplete check, not a verdict.
func gatekeeper(_ args: [String]) -> (status: Int32, output: String) {
    let r = check("spctl", args)
    if r.status != 0 && r.status != 3 {
        stopIncomplete(Msg(en: "Gatekeeper (spctl) could not assess, exit \(r.status): \(lastLine(r.output))",
                           ru: "Gatekeeper (spctl) не смог оценить, код \(r.status): \(lastLine(r.output))"))
    }
    return r
}
/// codesign(1): exit 0 valid, 1 verification failed, 3 requirement not satisfied; 2 (bad
/// arguments) and anything else gave no verdict — an incomplete check, as in verify-releases.sh --gui.
func codesign(_ args: [String]) -> (status: Int32, output: String) {
    let r = check("codesign", args)
    if r.status != 0 && r.status != 1 && r.status != 3 {
        stopIncomplete(Msg(en: "codesign could not check, exit \(r.status): \(lastLine(r.output))",
                           ru: "codesign не смог проверить, код \(r.status): \(lastLine(r.output))"))
    }
    return r
}
func lastLine(_ s: String) -> String {
    s.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
}

// MARK: - Download with a size limit and a redirect host allow-list

final class Fetcher: NSObject, URLSessionDataDelegate {
    let limit: Int, hosts: Set<String>
    var data = Data(), failure: String?, redirects = 0
    var tooLong = false   // the body exceeded the limit (or the server announced more): not a transport error
    let done = DispatchSemaphore(value: 0)
    init(limit: Int, hosts: Set<String>) { self.limit = limit; self.hosts = hosts }

    func allowed(_ u: URL?) -> Bool {
        guard let u, let host = u.host, hosts.contains(host) else { return false }
        #if RUBIS_VERIFY_TESTING
        // Test build only: plain http to the tests' loopback server (by address or by name; the
        // host must still be on the list), so the real download code runs in the tests.
        // The production build has no such branch.
        if u.absoluteString.hasPrefix("http://127.0.0.1:") || u.absoluteString.hasPrefix("http://localhost:") { return true }
        #endif
        return u.scheme == "https"
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse,
                    newRequest req: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        redirects += 1
        guard redirects <= 5, allowed(req.url) else {
            failure = "redirect to \(req.url?.host ?? "?") refused (only HTTPS to \(hosts.sorted().joined(separator: ", ")))"
            completionHandler(nil); task.cancel(); return
        }
        completionHandler(req)
    }
    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive r: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        if code != 200 { failure = "HTTP \(code)" } else if r.expectedContentLength > Int64(limit) {
            failure = "the server announces \(r.expectedContentLength) bytes, more than the \(limit) allowed"; tooLong = true
        }
        completionHandler(failure == nil ? .allow : .cancel)
    }
    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive d: Data) {
        data.append(d)
        if data.count > limit { failure = "more than \(limit) bytes"; tooLong = true; dataTask.cancel() }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
        if failure == nil, let e { failure = e.localizedDescription }
        if failure == nil, !allowed(task.response?.url) { failure = "the download ended outside the allowed hosts" }
        done.signal()
    }
}

/// Returns the body, or nil and a reason; tooLong when the body is over the limit.
/// HTTPS only, hosts from the allow-list only.
func fetch(_ url: URL, limit: Int, hosts: Set<String>) -> (Data?, String, tooLong: Bool) {
    testLog("fetch \(url.absoluteString)")
    #if RUBIS_VERIFY_TESTING
    if url.isFileURL {
        guard let d = try? Data(contentsOf: url) else { return (nil, "cannot read \(url.path)", false) }
        return d.count > limit ? (nil, "more than \(limit) bytes", true) : (d, "", false)
    }
    #endif
    let f = Fetcher(limit: limit, hosts: hosts)
    guard f.allowed(url) else { return (nil, "\(url.absoluteString) is not an allowed HTTPS address", false) }
    let conf = URLSessionConfiguration.ephemeral
    conf.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    conf.urlCache = nil; conf.httpCookieStorage = nil
    conf.timeoutIntervalForRequest = 30; conf.timeoutIntervalForResource = 600
    let session = URLSession(configuration: conf, delegate: f, delegateQueue: nil)
    session.dataTask(with: url).resume()
    f.done.wait()
    session.invalidateAndCancel()
    return f.failure == nil ? (f.data, "", false) : (nil, f.failure!, f.tooLong)
}

// MARK: - Step 1. The feed signature, over the exact bytes, before any XML parsing

// Sparkle 2.9.6 (SPUExtractSignedFeed.m, common_cli/Signing.swift, commit ac2def2): the
// signed content is every byte before the LAST occurrence of "<!-- sparkle-signatures:\n";
// sign_update appends exactly
//   "<!-- sparkle-signatures:\nedSignature: <base64 of 64 bytes>\nlength: <content byte count>\n-->\n".
// Sparkle itself tolerates more (it only reads the two lines it knows); here the bytes from
// that last prefix to the end of the file must be exactly that block, with the true length
// and canonical Base64. Earlier occurrences belong to the signed content (release notes may
// mention the word, or even quote a whole block) and are covered by the signature.
enum FeedSignature { case unsigned, malformed(Msg), signed(content: Data, signature: Data) }

func extractSignedFeed(_ feed: Data) -> FeedSignature {
    let marker = Data("sparkle-signatures".utf8)
    let prefix = Data("<!-- sparkle-signatures:\n".utf8)
    if feed.range(of: marker) == nil { return .unsigned }
    guard let p = feed.range(of: prefix, options: .backwards) else {
        return .malformed(Msg(en: "the signature block does not start with the exact Sparkle marker (changed line endings?)",
                              ru: "блок подписи не начинается точной отметкой Sparkle (изменены переводы строк?)"))
    }
    let content = feed[feed.startIndex..<p.lowerBound]
    let tail = feed[p.lowerBound...]
    let head = "<!-- sparkle-signatures:\nedSignature: "
    guard tail.count == head.utf8.count + 88 + "\nlength: \(content.count)\n-->\n".utf8.count,
          let tailText = String(data: tail, encoding: .ascii), tailText.hasPrefix(head) else {
        return .malformed(Msg(en: "the signature block is not exactly one Sparkle block at the very end of the feed, with the true length",
                              ru: "блок подписи — не ровно один блок Sparkle в самом конце ленты с верной длиной"))
    }
    let sigText = String(tailText.dropFirst(head.count).prefix(88))
    guard let sig = canonicalSignature(sigText) else {
        return .malformed(Msg(en: "the feed signature is not canonical Base64 of 64 bytes",
                              ru: "подпись ленты — не канонический Base64 из 64 байт"))
    }
    guard tailText == head + sigText + "\nlength: \(content.count)\n-->\n" else {
        return .malformed(Msg(en: "the signature block's length field is not the size of the signed content, or bytes follow the block",
                              ru: "поле length блока подписи не равно размеру подписанного содержимого, либо после блока есть байты"))
    }
    return .signed(content: Data(content), signature: sig)
}

/// Exactly 64 bytes in canonical Base64 (88 characters, "==" padding, no other spelling).
func canonicalSignature(_ s: String) -> Data? {
    guard s.utf8.count == 88, let d = Data(base64Encoded: s), d.count == 64, d.base64EncodedString() == s else { return nil }
    return d
}

func ed25519Valid(_ sig: Data, _ message: Data) -> Bool {
    guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: cfg.key) else { return false }
    return key.isValidSignature(sig, for: message)
}

// MARK: - Step 2. Strict XML of the verified bytes

struct Item {
    var counts: [String: Int] = [:]
    var build: String?, short: String?
    var url: String?, length: String?, edSignature: String?
}

final class FeedParser: NSObject, XMLParserDelegate {
    var items: [Item] = []
    var stack: [String] = []              // "uri|local" of open elements
    var prefixes: [String: [String]] = [:]
    var text = ""
    var failure: String?
    var elements = 0, channels = 0
    // Item children Sparkle reads and the Rubis feed uses (as pinned in Rubis/Tools/sign-appcast.sh).
    let itemChildren: Set<String> = ["|title", "|pubDate", "|description", "|enclosure",
                                     "\(sparkleNS)|version", "\(sparkleNS)|shortVersionString",
                                     "\(sparkleNS)|minimumSystemVersion"]
    let enclosureAttrs: Set<String> = ["|url", "|length", "|type", "\(sparkleNS)|edSignature"]

    func fail(_ p: XMLParser, _ m: String) { if failure == nil { failure = m }; p.abortParsing() }
    /// True while the open elements start with /rss/channel/item.
    var inItem: Bool { stack.count >= 3 && Array(stack[0..<3]) == ["|rss", "|channel", "|item"] }

    func parser(_ p: XMLParser, didStartMappingPrefix prefix: String, toURI uri: String) {
        prefixes[prefix, default: []].append(uri)
    }
    func parser(_ p: XMLParser, didEndMappingPrefix prefix: String) { _ = prefixes[prefix]?.popLast() }

    func parser(_ p: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String]) {
        elements += 1
        guard elements <= 100_000, stack.count < 32 else { return fail(p, "too many or too deeply nested elements") }
        let key = (namespaceURI ?? "") + "|" + name
        // Attributes by namespace URI: an unprefixed attribute has no namespace.
        var attrs: [String: String] = [:]
        for (qname, value) in attributes {
            let parts = qname.split(separator: ":", maxSplits: 1).map(String.init)
            let akey: String
            if parts.count == 2 {
                guard let uri = prefixes[parts[0]]?.last else { return fail(p, "unbound attribute prefix \(parts[0])") }
                akey = uri + "|" + parts[1]
            } else { akey = "|" + qname }
            guard attrs.updateValue(value, forKey: akey) == nil else { return fail(p, "duplicate attribute \(akey)") }
        }
        if stack.isEmpty && key != "|rss" { return fail(p, "the root element is not <rss>") }
        if stack == ["|rss"] && key == "|channel" {
            channels += 1
            guard channels == 1 else { return fail(p, "more than one <channel>") }
        }
        if stack == ["|rss", "|channel"] && key == "|item" {
            guard attrs.isEmpty else { return fail(p, "an <item> carries attributes") }
            items.append(Item())
        }
        if inItem && stack.count > 3 { return fail(p, "an item has nested elements") }
        if inItem {   // a direct child of /rss/channel/item
            guard itemChildren.contains(key) else { return fail(p, "an item has an element outside the pinned format: \(key)") }
            items[items.count - 1].counts[key, default: 0] += 1
            if key == "|enclosure" {
                guard Set(attrs.keys).isSubset(of: enclosureAttrs) else {
                    return fail(p, "an enclosure has an attribute outside the pinned format")
                }
                items[items.count - 1].url = attrs["|url"]
                items[items.count - 1].length = attrs["|length"]
                items[items.count - 1].edSignature = attrs["\(sparkleNS)|edSignature"]
            } else if !attrs.isEmpty {
                return fail(p, "an item element other than enclosure carries attributes")
            }
        }
        stack.append(key)
        text = ""
    }
    func parser(_ p: XMLParser, foundCharacters s: String) { collect(p, s) }
    func parser(_ p: XMLParser, foundCDATA d: Data) { collect(p, String(decoding: d, as: UTF8.self)) }
    func collect(_ p: XMLParser, _ s: String) {
        guard inItem && stack.count == 4 else { return }
        text += s
        if text.utf8.count > 64 * 1024 { fail(p, "an item field is too long") }
    }
    func parser(_ p: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if inItem && stack.count == 4 {
            if stack[3] == "\(sparkleNS)|version" { items[items.count - 1].build = text }
            if stack[3] == "\(sparkleNS)|shortVersionString" { items[items.count - 1].short = text }
        }
        stack.removeLast()
    }
    // Any DTD content is refused (the bytes are also scanned for it before parsing).
    func parser(_ p: XMLParser, foundElementDeclarationWithName n: String, model: String) { fail(p, "DTD declarations are not allowed") }
    func parser(_ p: XMLParser, foundAttributeDeclarationWithName n: String, forElement e: String, type: String?, defaultValue: String?) { fail(p, "DTD declarations are not allowed") }
    func parser(_ p: XMLParser, foundInternalEntityDeclarationWithName n: String, value: String?) { fail(p, "entity declarations are not allowed") }
    func parser(_ p: XMLParser, foundExternalEntityDeclarationWithName n: String, publicID: String?, systemID: String?) { fail(p, "entity declarations are not allowed") }
    func parser(_ p: XMLParser, foundUnparsedEntityDeclarationWithName n: String, publicID: String?, systemID: String?, notationName: String?) { fail(p, "entity declarations are not allowed") }
    func parser(_ p: XMLParser, foundNotationDeclarationWithName n: String, publicID: String?, systemID: String?) { fail(p, "DTD declarations are not allowed") }
    func parser(_ p: XMLParser, resolveExternalEntityName n: String, systemID: String?) -> Data? { fail(p, "external entities are not allowed"); return nil }
    func parser(_ p: XMLParser, parseErrorOccurred e: Error) { if failure == nil { failure = "not well-formed XML (\((e as NSError).code))" } }
}

/// The top release of the feed: (short version, build, length, image signature).
/// Any violation ends the check here with version = mismatch.
func parseFeed(_ content: Data) -> (short: String, build: String, length: Int, signature: Data) {
    func bad(_ en: String, _ ru: String) -> Never { feedFormatMismatch(Msg(en: en, ru: ru)) }
    // Encoding is pinned to UTF-8 and there must be no DTD at all: a DOCTYPE is how
    // entity expansion (XXE, "billion laughs") gets in. UTF-8 with no NUL bytes means the
    // byte scan below sees what the parser sees.
    guard content.starts(with: Data("<?xml ".utf8)), !content.contains(0),
          let declEnd = content.range(of: Data("?>".utf8)),
          let decl = String(data: content[..<declEnd.lowerBound], encoding: .utf8)?.lowercased(),
          !decl.contains("encoding") || decl.contains("encoding=\"utf-8\"") || decl.contains("encoding='utf-8'") else {
        bad("the feed is not a UTF-8 XML document", "лента — не XML-документ в UTF-8")
    }
    if content.range(of: Data("<!DOCTYPE".utf8)) != nil || content.range(of: Data("<!ENTITY".utf8)) != nil {
        bad("the feed contains a DOCTYPE or ENTITY declaration", "в ленте есть объявление DOCTYPE или ENTITY")
    }
    let parser = XMLParser(data: content)
    parser.shouldProcessNamespaces = true
    parser.shouldReportNamespacePrefixes = true
    parser.shouldResolveExternalEntities = false
    parser.externalEntityResolvingPolicy = .never
    let d = FeedParser()
    parser.delegate = d
    let ok = parser.parse()
    if let f = d.failure ?? (ok ? nil : "not well-formed XML") { bad("the feed breaks the pinned format: \(f)", "лента нарушает закреплённый формат: \(f)") }
    guard d.channels == 1, !d.items.isEmpty else { bad("the feed has no releases", "в ленте нет выпусков") }

    var builds: [UInt64] = []
    for (i, item) in d.items.enumerated() {
        for k in ["\(sparkleNS)|version", "\(sparkleNS)|shortVersionString", "|enclosure"] where item.counts[k] != 1 {
            bad("release #\(i + 1) does not have exactly one \(k.split(separator: "|").last!)",
                "у выпуска №\(i + 1) не ровно один \(k.split(separator: "|").last!)")
        }
        // Sparkle trims surrounding whitespace from <sparkle:version> and <sparkle:shortVersionString>.
        // Deliberately stricter here: only the exact pinned Rubis format is accepted (the text is
        // the bare number, no surrounding spaces or newlines), so " 42\n" is a version mismatch.
        guard let b = item.build, b.range(of: #"^(0|[1-9][0-9]{0,17})\z"#, options: .regularExpression) != nil,
              let n = UInt64(b) else {
            bad("release #\(i + 1) has a build that is not a plain number below 10^18: \"\(item.build ?? "")\"",
                "у выпуска №\(i + 1) build — не простое число меньше 10^18: «\(item.build ?? "")»")
        }
        builds.append(n)
    }
    guard Set(builds).count == builds.count else { bad("two releases share a build number", "у двух выпусков одинаковый build") }
    guard builds.dropFirst().allSatisfy({ $0 < builds[0] }) else {
        bad("the top release (build \(builds[0])) is not the highest build in the feed",
            "верхний выпуск (build \(builds[0])) — не наибольший build в ленте")
    }
    let top = d.items[0]
    guard let short = top.short, short.range(of: #"^[0-9]{1,9}(\.[0-9]{1,9}){0,3}\z"#, options: .regularExpression) != nil else {
        bad("the top release's version is not a plain version number", "версия верхнего выпуска — не простой номер версии")
    }
    let expected = dmgPrefix + "v\(short)/RubisMusic-\(short).dmg"
    guard top.url == expected else {
        bad("the top release's image URL is not exactly \(expected)", "адрес образа верхнего выпуска — не ровно \(expected)")
    }
    guard let ls = top.length, ls.range(of: #"^[1-9][0-9]{0,11}\z"#, options: .regularExpression) != nil,
          let length = Int(ls), length <= maxDMGBytes else {
        bad("the top release's length is not a plain number up to \(maxDMGBytes) bytes",
            "length верхнего выпуска — не простое число до \(maxDMGBytes) байт")
    }
    guard let sigText = top.edSignature, let sig = canonicalSignature(sigText) else {
        bad("the top release's image signature is not canonical Base64 of 64 bytes",
            "подпись образа верхнего выпуска — не канонический Base64 из 64 байт")
    }
    return (short, String(builds[0]), length, sig)
}

// MARK: - Step 3. The app inside the image: no symlinks on the way to Info.plist

/// false if any path component of the app's Contents/Info.plist at the mount point is missing,
/// a symlink or not the expected file type (a symlink could point outside the image). Any other
/// lstat failure (EIO, EACCES, …) says nothing about the image: stops with "could not verify".
func plainInfoPlist(_ mount: String) -> Bool {
    let app = mount + "/" + appName
    for (path, kind) in [(app, S_IFDIR), (app + "/Contents", S_IFDIR), (app + "/Contents/Info.plist", S_IFREG)] {
        var st = stat()
        if lstat(path, &st) != 0 {
            let e = errno
            if e == ENOENT || e == ENOTDIR { return false }
            stopIncomplete(Msg(en: "could not examine \(path): \(String(cString: strerror(e))) (errno \(e))",
                               ru: "не удалось проверить \(path): \(String(cString: strerror(e))) (errno \(e))"))
        }
        guard st.st_mode & S_IFMT == kind else { return false }
    }
    return true
}
/// Reads Contents/Info.plist of the app at the mount point, after plainInfoPlist() accepted the
/// path (O_NOFOLLOW still refuses a symlink); nil if it could not be opened, read (1 MiB cap) or parsed.
func readInfoPlist(_ mount: String) -> [String: Any]? {
    let app = mount + "/" + appName
    let fd = open(app + "/Contents/Info.plist", O_RDONLY | O_NOFOLLOW)
    guard fd >= 0 else { return nil }
    let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    guard let data = try? h.read(upToCount: 1 << 20), data.count < 1 << 20,
          let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
    return plist
}

// MARK: - The check, in order. Each step runs only if every earlier step passed.

// 1. Feed over HTTPS from the pinned address, size-limited.
// A feed over the limit is "could not verify", like any failed download.
let (feedData, feedErr, _) = fetch(cfg.feedURL, limit: maxFeedBytes, hosts: cfg.feedHosts)
guard let feed = feedData else {
    stopIncomplete(Msg(en: "could not download the update feed from \(cfg.feedURL.host ?? cfg.feedURL.path): \(feedErr)",
                       ru: "не удалось скачать ленту обновлений с \(cfg.feedURL.host ?? cfg.feedURL.path): \(feedErr)"))
}

// 2. Feed signature over the exact bytes, with the pinned key — before reading any XML.
//    Proves: the pinned key signed this announcement. Does not prove: that it is the newest.
let (content, feedSig): (Data, Data)
switch extractSignedFeed(feed) {
case .unsigned:
    // Nothing in the feed is authenticated, so none of it is used — not even to pick the
    // image to download. Feeds are signed since Rubis 0.11.11, so this is a mismatch; the
    // softer "could not verify" below is the state before that and is reachable only when
    // the requirement is explicitly switched off, which only the test build allows.
    if cfg.requireSignedFeed {
        signatureMismatch(Msg(
            en: "the update feed carries no signature, but Rubis feeds must be signed; why it is missing is not known (removed on the way, or a publishing mistake); nothing in it can be trusted; the disk image was not downloaded",
            ru: "в ленте обновлений нет подписи, а ленты Rubis должны быть подписаны; почему её нет — неизвестно (удалили по дороге или ошибка публикации); ничему в ней верить нельзя; образ не скачивался"))
    }
    signature = Outcome(state: .couldNotVerify, reason: Msg(
        en: "the update feed carries no signature — either it is not signed yet (true until Rubis 0.11.11) or the signature was removed on the way; nothing in it can be trusted; the disk image was not downloaded",
        ru: "в ленте обновлений нет подписи — либо она ещё не подписана (так до Rubis 0.11.11), либо подпись удалили по дороге; ничему в ней верить нельзя; образ не скачивался"))
    version = Outcome(state: .couldNotVerify, reason: Msg(
        en: "the update feed carries no signature — either it is not signed yet (true until Rubis 0.11.11) or the signature was removed on the way: there is no authenticated announcement of a release; the disk image was not downloaded",
        ru: "в ленте обновлений нет подписи — либо она ещё не подписана (так до Rubis 0.11.11), либо подпись удалили по дороге: подтверждённого объявления выпуска нет; образ не скачивался"))
    finish()
case .malformed(let m):
    signatureMismatch(m)
case .signed(let c, let s):
    (content, feedSig) = (c, s)
}
let keyFingerprint = sha256Hex(cfg.key)
if cfg.revoked.contains(keyFingerprint) {
    signatureMismatch(Msg(en: "the key this check trusts (\(keyFingerprint)) is on the revoked list",
                          ru: "ключ, которому доверяет проверка (\(keyFingerprint)), в списке отозванных"))
}
guard ed25519Valid(feedSig, content) else {
    signatureMismatch(Msg(en: "the update feed's signature does NOT match the pinned Rubis key \(keyFingerprint)",
                          ru: "подпись ленты обновлений НЕ совпала с закреплённым ключом Rubis \(keyFingerprint)"))
}

// 3. Strict XML; the top release must be the highest build; exact image URL.
let top = parseFeed(content)
releaseVersion = "\(top.short) (\(top.build))"

// 4. Download the image, at most the length the signed feed announced. An image served
//    longer (or announced longer by the server) is a length mismatch, not a failed download.
let imageURL = dmgPrefix + "v\(top.short)/RubisMusic-\(top.short).dmg"
let fetchURL = URL(string: cfg.dmgBase + imageURL.dropFirst(dmgPrefix.count))!
let (dmgData, dmgErr, dmgTooLong) = fetch(fetchURL, limit: top.length, hosts: cfg.dmgHosts)
if dmgTooLong {
    signatureMismatch(Msg(en: "the server sends or announces more than \(top.length) bytes for the disk image, the signed feed says \(top.length)",
                          ru: "сервер отдаёт или объявляет для образа больше \(top.length) байт, подписанная лента говорит \(top.length)"))
}
guard let dmg = dmgData else {
    stopIncomplete(Msg(en: "could not download the disk image: \(dmgErr)", ru: "не удалось скачать образ: \(dmgErr)"))
}

// 5. Length and Ed25519 over every byte of the image, with the pinned key.
//    Proves: these are the bytes the key holder signed. Does not prove: the version inside.
guard dmg.count == top.length else {
    signatureMismatch(Msg(en: "the disk image is \(dmg.count) bytes, the signed feed says \(top.length)",
                          ru: "образ — \(dmg.count) байт, подписанная лента говорит \(top.length)"))
}
guard ed25519Valid(top.signature, dmg) else {
    signatureMismatch(Msg(en: "the disk image's bytes do NOT match their signature in the feed",
                          ru: "байты образа НЕ совпали с их подписью в ленте"))
}

// The verified bytes go to a private directory (0700); every later step reads this copy.
// Its parent is the per-user temporary directory from confstr — never TMPDIR, which whoever
// starts this program can point anywhere — and it must be ours and not writable by others.
func darwinUserTempDir() -> String? {
    let n = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
    guard n > 0 else { return nil }
    var buf = [CChar](repeating: 0, count: n)
    guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, n) == n else { return nil }
    return String(cString: buf)
}
var workParent = darwinUserTempDir()
#if RUBIS_VERIFY_TESTING
if let p = env["RV_TEST_WORK_PARENT"] { workParent = p }
#endif
var parentStat = stat()
guard let parent = workParent, lstat(parent, &parentStat) == 0, parentStat.st_mode & S_IFMT == S_IFDIR,
      parentStat.st_uid == getuid(), parentStat.st_mode & 0o022 == 0 else {
    stopIncomplete(Msg(en: "the per-user temporary directory (\(workParent ?? "unknown")) is not a directory owned by this user and not writable by others",
                       ru: "личный временный каталог (\(workParent ?? "неизвестен")) — не каталог этого пользователя, недоступный другим для записи"))
}
let work = (parent.hasSuffix("/") ? parent : parent + "/") + "rubis-verify.XXXXXX"
var template = Array(work.utf8CString)
guard mkdtemp(&template) != nil else { stopIncomplete(Msg(en: "cannot create a private work directory", ru: "не удалось создать рабочий каталог")) }
workDir = String(cString: template)
let imagePath = workDir! + "/RubisMusic-\(top.short).dmg"
guard FileManager.default.createFile(atPath: imagePath, contents: dmg, attributes: [.posixPermissions: 0o400]) else {
    stopIncomplete(Msg(en: "cannot write the disk image to the work directory", ru: "не удалось записать образ в рабочий каталог"))
}

// 6. Apple's checks of the image itself: Developer ID of the team, notarization, staple.
// "-R =<text>": the leading "=" makes codesign read the requirement as text, not as a file path.
let dmgSign = codesign(["--verify", "--strict", "-R", "=" + developerIDRequirement, imagePath])
guard dmgSign.status == 0 else {
    signatureMismatch(Msg(en: "the disk image is not signed with team \(teamID)'s Developer ID: \(lastLine(dmgSign.output))",
                          ru: "образ не подписан Developer ID команды \(teamID): \(lastLine(dmgSign.output))"))
}
let dmgGate = gatekeeper(["--assess", "--type", "open", "--context", "context:primary-signature", "-vv", imagePath])
guard dmgGate.status == 0, dmgGate.output.contains("source=Notarized Developer ID") else {
    signatureMismatch(Msg(en: "Gatekeeper does not accept the disk image as notarized: \(lastLine(dmgGate.output))",
                          ru: "Gatekeeper не принимает образ как нотаризованный: \(lastLine(dmgGate.output))"))
}
var stapleNote = Msg(en: "", ru: "")
if (cfg.tools["stapler"] ?? nil) == nil {
    // ASSUMPTION: without developer tools there is no stapler; spctl above has already
    // required Apple's notarization, so only "the ticket is stapled" stays unchecked — said in the result.
    stapleNote = Msg(en: "; the stapled ticket was not checked (stapler is part of the Xcode command line tools)",
                     ru: "; приложенный билет нотаризации не проверялся (stapler входит в Xcode command line tools)")
} else {
    // stapler(1) DIAGNOSTICS: 65 EX_DATAERR "the ticket data is invalid" and 77 EX_NOPERM "the ticket
    // has been revoked" are verdicts; anything else (66 EX_NOINPUT is ambiguous, 68 EX_NOHOST is the
    // ticketing service) gave none — "could not verify". Same rule as verify-releases.sh --gui.
    let staple = check("stapler", ["validate", imagePath])
    if staple.status == 65 {
        signatureMismatch(Msg(en: "the stapled notarization ticket is invalid (stapler exit 65): \(lastLine(staple.output))",
                              ru: "приложенный билет нотаризации недействителен (stapler, код 65): \(lastLine(staple.output))"))
    }
    if staple.status == 77 {
        signatureMismatch(Msg(en: "the notarization ticket has been revoked by Apple (stapler exit 77): \(lastLine(staple.output))",
                              ru: "билет нотаризации отозван Apple (stapler, код 77): \(lastLine(staple.output))"))
    }
    guard staple.status == 0 else {
        stopIncomplete(Msg(en: "the stapled ticket could not be validated: exit \(staple.status): \(lastLine(staple.output))",
                           ru: "приложенный билет нотаризации не удалось подтвердить: код \(staple.status): \(lastLine(staple.output))"))
    }
}

// 7. Mount read-only, not browsable, no auto-open, at our own private mount point.
let mnt = workDir! + "/mnt"
guard mkdir(mnt, 0o700) == 0 else { stopIncomplete(Msg(en: "cannot create the mount point", ru: "не удалось создать точку монтирования")) }
mountPoint = mnt   // set before attaching: cleanup() detaches whatever got mounted, even on a signal
let attach = check("hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mnt, imagePath])
guard attach.status == 0 else {
    stopIncomplete(Msg(en: "could not mount the disk image read-only: \(lastLine(attach.output))",
                       ru: "не удалось подключить образ только для чтения: \(lastLine(attach.output))"))
}

// 8. The app: no symlink tricks, signed by the team, and it is com.dikairos.escapement.
guard plainInfoPlist(mnt) else {
    signatureMismatch(Msg(en: "the image has no plain \(appName)/Contents/Info.plist (missing, or a symlink)",
                          ru: "в образе нет обычного файла \(appName)/Contents/Info.plist (нет его, или это ссылка)"))
}
let app = mnt + "/" + appName
let appSign = codesign(["--verify", "--deep", "--strict", "-R",
                               "=" + developerIDRequirement + " and identifier \"\(bundleID)\"", app])
guard appSign.status == 0 else {
    signatureMismatch(Msg(en: "the app in the image is not \(bundleID) signed by team \(teamID): \(lastLine(appSign.output))",
                          ru: "приложение в образе — не \(bundleID) с подписью команды \(teamID): \(lastLine(appSign.output))"))
}
let appGate = gatekeeper(["--assess", "--type", "execute", "-vv", app])
guard appGate.status == 0, appGate.output.contains("source=Notarized Developer ID") else {
    signatureMismatch(Msg(en: "Gatekeeper does not accept the app as notarized: \(lastLine(appGate.output))",
                          ru: "Gatekeeper не принимает приложение как нотаризованное: \(lastLine(appGate.output))"))
}
signature = Outcome(state: .verified, reason: Msg(
    en: "the image is byte for byte what the pinned Rubis key signed; Apple accepts the image and the app as notarized Developer ID code of team \(teamID); the app is \(bundleID)" + stapleNote.en,
    ru: "образ байт в байт подписан закреплённым ключом Rubis; Apple принимает образ и приложение как нотаризованный код Developer ID команды \(teamID); приложение — \(bundleID)" + stapleNote.ru))

// 9. The version inside, string for string (both must be strings, as Sparkle reads them).
//    A plist that could not be read or parsed is no verdict on the version (as plutil in --gui).
guard let plist = readInfoPlist(mnt) else {
    version = Outcome(state: .couldNotVerify, reason: Msg(
        en: "could not read the Info.plist of the app inside the image (open, read or parse failed)",
        ru: "не удалось прочитать Info.plist приложения в образе (не открылся, не прочитался или не разобрался)"))
    finish()
}
let innerBuild = plist["CFBundleVersion"] as? String
let innerShort = plist["CFBundleShortVersionString"] as? String
if innerBuild == top.build && innerShort == top.short {
    version = Outcome(state: .verified, reason: Msg(
        en: "the app inside the image is \(top.short) (\(top.build)), exactly the top release of the signed feed",
        ru: "приложение в образе — \(top.short) (\(top.build)), ровно верхний выпуск подписанной ленты"))
} else {
    let inner = "\(innerShort ?? "?") (\(innerBuild ?? "?"))"
    version = Outcome(state: .mismatch, reason: Msg(
        en: "the signed feed announces \(top.short) (\(top.build)), the app inside the image is \(inner)",
        ru: "подписанная лента объявляет \(top.short) (\(top.build)), а приложение в образе — \(inner)"))
}
finish()
