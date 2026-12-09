// Design system shared with Rubis and Offline Kit (ark-hub D-006, offline-kit-app D-017): tokens and fonts copied
// one-to-one from Rubis `DESIGN.md` §2–§5 and offline-kit-app `OfflineKit/Theme.swift`, so the ecosystem's apps look
// and read the same. A copy, not a shared package: cheaper than a dependency across repos.
// Rubis rule: gold only as thin lines, the selection thread and outline buttons; never gold fills.
// Colors and fonts come from here only, never inline.
import AppKit
import SwiftUI

enum Theme {
    static let bgBase = dynamic(light: 0xFAF8F5, dark: 0x100D10)
    static let bgRaised = dynamic(light: 0xFDFBF7, dark: 0x181419)
    static let bgOverlay = dynamic(light: 0xFFFFFF, dark: 0x211B22)
    /// Выбранное — золотая дымка, а не серая заливка (Rubis D-007).
    static let bgSelected = dynamic(light: 0x8A6C2E, dark: 0xC9A76A, lightAlpha: 0.12, darkAlpha: 0.14)
    static let strokeHairline = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.08, darkAlpha: 0.07)
    static let strokeStrong = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.16, darkAlpha: 0.14)
    static let textPrimary = dynamic(light: 0x1A1917, dark: 0xF2F0EC)
    static let textSecondary = dynamic(light: 0x6B6862, dark: 0x96948E)
    /// Номера, годы, счётчики — ≥ 4.5:1.
    static let textMuted = dynamic(light: 0x726F6A, dark: 0x827F79)
    /// Декор и неактивные значки — не для текста (2.7:1).
    static let textTertiary = dynamic(light: 0x9A968E, dark: 0x5A5854)
    /// Приглушённое золото: вторая доля полос места (модель ШІ) рядом с основной.
    static let accentMuted = dynamic(light: 0xB5A47E, dark: 0x7A6739)
    /// Шампанское золото: нить выбора, контурные кнопки, дуги прогресса, акцентный курсив.
    static let accent = dynamic(light: 0x8A6C2E, dark: 0xC9A76A)
    /// Rubis `DESIGN.md` §2: `warning` — degraded but not lost; `danger` — data at risk right now.
    static let warning = dynamic(light: 0xA25E2B, dark: 0xC87F4A)
    static let danger = dynamic(light: 0x96382F, dark: 0xB4534A)
    /// Эмблема-пластинка: шампанское на графитовом диске в обеих темах — читается золотом (D-015).
    static let champagne = dynamic(light: 0xC9A76A, dark: 0xC9A76A)
    static let emblemDisc = dynamic(light: 0x1A1917, dark: 0x100D10)

    /// Шрифты Rubis `DESIGN.md` §3: только системные, антиква — New York.
    enum Font {
        static let display = SwiftUI.Font.system(size: 28, weight: .semibold, design: .serif)
        static let displayItalic = SwiftUI.Font.system(size: 17, weight: .regular, design: .serif).italic()
        static let title = SwiftUI.Font.system(size: 20, weight: .medium, design: .serif)
        static let headline = SwiftUI.Font.system(size: 14, weight: .semibold)
        static let body = SwiftUI.Font.system(size: 13)
        static let caption = SwiftUI.Font.system(size: 11)
        static let label = SwiftUI.Font.system(size: 10, weight: .medium)
        /// Годы, номера, ГБ — табличные, не прыгают.
        static let numeric = SwiftUI.Font.system(size: 12).monospacedDigit()   // моно — только цифры, слова пропорциональные
    }

    private static func dynamic(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }
}

/// Эмблема ковчега: концентрические круги пластинки на графитовом диске.
struct ArkEmblem: View {
    var size: CGFloat = 28
    var body: some View {
        ZStack {
            Circle().fill(Theme.emblemDisc).frame(width: size * 1.18, height: size * 1.18)
            ForEach(0..<4) { i in
                Circle().stroke(Theme.champagne, lineWidth: i == 0 ? 1.6 : 0.9)
                    .frame(width: size * (1 - CGFloat(i) * 0.22), height: size * (1 - CGFloat(i) * 0.22))
            }
            Circle().fill(Theme.champagne).frame(width: size * 0.14, height: size * 0.14)
        }
        .frame(width: size * 1.18, height: size * 1.18)
        .accessibilityHidden(true)
    }
}

/// Кольцо «собрано N из M».
struct ProgressRing: View {
    let done: Int, total: Int
    var size: CGFloat = 26
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let p = total == 0 ? 0 : CGFloat(done) / CGFloat(total)
        ZStack {
            Circle().stroke(Theme.strokeHairline, lineWidth: 2)
            Circle().trim(from: 0, to: p).stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: p)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Точечный лидер между названием и значением — как трек-лист на конверте пластинки (Rubis DSDottedLeader).
struct DottedLeader: View {
    var body: some View {
        GeometryReader { g in
            Path { $0.move(to: CGPoint(x: 0, y: g.size.height / 2)); $0.addLine(to: CGPoint(x: g.size.width, y: g.size.height / 2)) }
                .stroke(Theme.strokeStrong, style: StrokeStyle(lineWidth: 1, dash: [1, 3]))
        }
        .frame(height: 1)
        .accessibilityHidden(true)
    }
}

/// Заголовок группы: прописные 10 pt (Rubis DSSectionHeader).
struct SectionLabel: View {
    let title: LocalizedStringKey
    init(_ title: LocalizedStringKey) { self.title = title }
    var body: some View {
        Text(title).font(Theme.Font.label).tracking(0.8).textCase(.uppercase).foregroundStyle(Theme.textMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Главное действие — контур золотом, не заливка (Rubis «Play»: заливные кнопки грубые).
struct OutlineButtonStyle: ButtonStyle {
    /// Paranoid Tools: `Theme.danger` for the one irreversible-feeling action (PANIC); gold everywhere else.
    var color: Color = Theme.accent
    func makeBody(configuration: Configuration) -> some View { OutlineLabel(configuration: configuration, tint: color) }

    /// Отдельная View: `isEnabled` из окружения доступен только во View, не в самом стиле.
    private struct OutlineLabel: View {
        let configuration: Configuration
        let tint: Color
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let color = isEnabled ? tint : Theme.textTertiary
            configuration.label
                .font(Theme.Font.headline).foregroundStyle(color)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .overlay(Capsule().strokeBorder(color, lineWidth: 1))
                .contentShape(Capsule())
                .opacity(configuration.isPressed ? 0.6 : 1)
        }
    }
}

/// Экран Rubis: заголовок New York, курсив-пояснение золотом, колонка не шире 720 (Rubis contentMeasure).
struct Page<Content: View>: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(Theme.Font.display).tracking(-0.4).foregroundStyle(Theme.textPrimary)
                        .accessibilityAddTraits(.isHeader).accessibilityHeading(.h1)
                    Text(subtitle).font(Theme.Font.displayItalic).foregroundStyle(Theme.accent)
                }
                content
            }
            .padding(32)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

/// Группа на экране: метка прописными и волосяная линия, без карточки вокруг.
struct PageSection<Content: View>: View {
    let label: Text
    @ViewBuilder var content: Content

    init(_ label: LocalizedStringKey, @ViewBuilder content: () -> Content) { self.label = Text(label); self.content = content() }
    init(verbatimLabel: Text, @ViewBuilder content: () -> Content) { self.label = verbatimLabel; self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            label.font(Theme.Font.label).tracking(0.8).textCase(.uppercase).foregroundStyle(Theme.textMuted)
                .accessibilityAddTraits(.isHeader).accessibilityHeading(.h2)
            Rectangle().fill(Theme.strokeHairline).frame(height: 1)
            content.font(Theme.Font.body).foregroundStyle(Theme.textPrimary)
        }
    }
}

/// Строка «название · лидер · значение» — как трек и длительность в Rubis.
struct LeaderRow<Value: View>: View {
    let title: Text
    @ViewBuilder var value: Value

    var body: some View {
        HStack(spacing: 8) {
            title.font(Theme.Font.body).foregroundStyle(Theme.textPrimary)
            DottedLeader().frame(minWidth: 16)
            value.font(Theme.Font.numeric).foregroundStyle(Theme.textMuted)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// Пояснение под строкой: приглушённое, переносится.
struct Note: View {
    let text: Text
    init(_ key: LocalizedStringKey) { text = Text(key) }
    init(verbatim: Text) { text = verbatim }
    var body: some View {
        text.font(Theme.Font.body).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
    }
}
