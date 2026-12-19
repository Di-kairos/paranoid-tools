// Данные экрана «Check It Yourself» (контракт честности v1, ark-hub docs/ECOSYSTEM.md): отдельно от вёрстки,
// чтобы тесты видели их, не поднимая окно. Каждая константа здесь сверяется тестом с verify-releases.sh,
// который лежит в бандле: экран не может разойтись с тем, что скрипт проверяет на самом деле.
import SwiftUI

/// Хосты, куда ходит приложение или его скрипт. Новое соединение без строки здесь — дефект: тест ищет
/// каждый https-адрес в verify-releases.sh среди этих хостов.
enum ConnectionHosts {
    static let github = "github.com"
    static let all = [github]
}

/// Какую проверку отдаём скрипту: пять утилит (по умолчанию) или образ самого окна (`--gui`).
enum ReleaseCheck {
    case tools, app

    /// Аргументы после пути скрипта. `--gui` — отдельный явный режим, обычный не меняется.
    var arguments: [String] { self == .app ? ["--gui"] : [] }
}

/// Соединение, которое делает приложение или его скрипт (раздел 2 экрана).
struct AppConnection {
    let title: LocalizedStringKey
    let why: LocalizedStringKey
    let host: String
    let sent: LocalizedStringKey
    let when: LocalizedStringKey
    let avoid: LocalizedStringKey
    /// Строка, которая должна быть на виду, а не под раскрытием (то, что делает сама macOS).
    var extra: LocalizedStringKey? = nil
}

enum CheckYourselfContent {
    /// Закреплено в verify-releases.sh (PUB, GUI_TEAM, GUI_BUNDLE, GUI_VERSION) — тест сверяет.
    static let pinnedKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIH9DVd0vNOwa5hyr9gShaCWoNOVnUsrdHVO/WE0wCZkT"
    /// `ssh-keygen -lf` от строки выше; тест пересчитывает.
    static let pinnedFingerprint = "SHA256:rTzQ4loEpdy9/i06HtsV4wuQU8iMpprFFGuY+r4IPxk"
    static let teamID = "TA24A89R8H"
    static let bundleID = "com.dikairos.paranoidtools"
    static let pinnedAppVersion = "0.2.2"

    static let repoURL = "https://github.com/Di-kairos/paranoid-tools"
    static let ownCopyCommand = "git clone \(repoURL)\nbash paranoid-tools/verify-releases.sh\nbash paranoid-tools/verify-releases.sh --gui"
    static let rubisCommand = "bash paranoid-tools/verify-releases.sh --rubis"
    static let fingerprintCommand = "ssh-keygen -lf key.pub"

    static var connections: [AppConnection] { [
        AppConnection(
            title: "Update notice — only if you turn it on",
            why: "Why: to tell you that a new release exists. A helper part of the tools does it in the background.",
            host: ConnectionHosts.github,
            sent: "What is sent: an ordinary request for the public list of releases. GitHub sees your IP address, as on any visit. Nothing else.",
            when: "When: never by itself. Only after you turn it on, and then at most once a day. Switch it on or off in Settings, under Updates.",
            avoid: "How to avoid it: leave the switch off. It is off until you turn it on."),
        AppConnection(
            title: "Button “Check the five tools”",
            why: "Why: to download the published releases of the five tools and compare them with their signature.",
            host: ConnectionHosts.github,
            sent: "What is sent: plain download requests for the files of the published releases. GitHub sees which files and your IP address. The script requests nothing more. The files are removed when the check ends.",
            when: "When: only when you press the button.",
            avoid: "How to avoid it: do not press it."),
        AppConnection(
            title: "Button “Check this app's release”",
            why: "Why: to download the disk image of this app, version 0.2.2, and its signed list. On a Mac the script also runs Apple's own tools: Gatekeeper (spctl) and the check of the stapled notarization ticket (stapler).",
            host: ConnectionHosts.github,
            sent: "What is sent: plain download requests for three files (SHA256SUMS, SHA256SUMS.sig and the image, at most 512 MiB). GitHub sees which files and your IP address. The script requests nothing more.",
            when: "When: only when you press the button.",
            avoid: "How to avoid it: do not press it.",
            extra: "On a Mac the script also runs Apple's own safety checks. macOS may also ask Apple's servers to confirm that Apple checked this app. That request is made by macOS, not by this app or the script. We do not know which Apple servers it uses."),
    ] }
}
