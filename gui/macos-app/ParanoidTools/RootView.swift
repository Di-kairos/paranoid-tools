// One window: sections on the left, content on the right — the Rubis / Offline Kit sidebar (ark-hub D-006).
import SwiftUI

enum AppSection: String, CaseIterable, Identifiable {
    case overview, vault, guardian, draft, shares, panic, verify
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .overview: "Overview"
        case .vault: "Vault"
        case .guardian: "Guard"
        case .draft: "Draft"
        case .shares: "Shares"
        case .panic: "Panic"
        case .verify: "Verify"
        }
    }

    /// Screen subtitle and sidebar tooltip; the sidebar itself keeps one word (Apple HIG).
    var subtitle: LocalizedStringKey {
        switch self {
        case .overview: "What is protected right now"
        case .vault: "An encrypted disk image for files that must not leak"
        case .guardian: "Close the vault on its own after a set time"
        case .draft: "Write a secret where nothing keeps a copy"
        case .shares: "Split a secret so no single place holds all of it"
        case .panic: "Hide everything and lock the screen in one move"
        case .verify: "Check that the tools are the ones that were signed"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .vault: "lock"
        case .guardian: "timer"
        case .draft: "square.and.pencil"
        case .shares: "square.split.2x2"
        case .panic: "exclamationmark.octagon"
        case .verify: "checkmark.seal"
        }
    }
}

struct RootView: View {
    /// Start screen: `-section vault` in the launch arguments (screenshots, checks), otherwise Overview.
    @State private var selection: AppSection = AppSection(rawValue: UserDefaults.standard.string(forKey: "section") ?? "") ?? .overview

    var body: some View {
        NavigationSplitView {
            // Rubis sidebar: own column instead of List — the system selection paints accent under white text.
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    row(.overview).padding(.bottom, 16)
                    SectionLabel("Tools").padding(.horizontal, 12).padding(.vertical, 4)
                    ForEach([AppSection.vault, .guardian, .draft, .shares, .panic]) { row($0) }
                    SectionLabel("Trust").padding(.horizontal, 12).padding(.vertical, 4).padding(.top, 16)
                    row(.verify)
                }
                .padding(.top, 8)
            }
            .background(Theme.bgRaised)
            .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } detail: {
            Group {
                switch selection {
                case .overview: OverviewView()
                case .vault: VaultView()
                default:
                    // ponytail: placeholder until each tool gets its screen (next packs); the launcher covers them today.
                    Page(title: selection.title, subtitle: selection.subtitle) {
                        Note("This screen comes next. Until then, the same commands are in the paranoid launcher in Terminal.")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bgBase)
        }
        .tint(Theme.accent)
    }

    /// Rubis row: 2 pt gold thread on the left, haze, 28 pt. Keyboard: ⌘1…⌘7.
    private func row(_ s: AppSection) -> some View {
        let on = selection == s
        let n = AppSection.allCases.firstIndex(of: s)! + 1
        return Button { selection = s } label: {
            HStack(spacing: 8) {
                Rectangle().fill(on ? Theme.accent : .clear).frame(width: 2)
                Image(systemName: s.symbol).font(.system(size: 12))
                    .foregroundStyle(on ? Theme.accent : Theme.textTertiary).frame(width: 16)
                    .accessibilityHidden(true)
                Text(s.title).font(Theme.Font.body).foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
                Spacer()
            }
            .padding(.trailing, 12)
            .frame(height: 28)
            .background(on ? Theme.bgSelected : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: .command)
        .help(s.subtitle)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }
}
