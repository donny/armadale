import ArmadaleCore
import Observation
import SwiftUI

/// Places inside a settings tab that a search result scrolls to.
enum SettingsAnchor: Hashable, Sendable {
    case notifications, closing, updates, theme, font, cursor, renderer
}

/// One setting as Settings' search and the command palette list it.
struct SettingsEntry: Identifiable, Hashable, Sendable {
    typealias Tab = SettingsWindowController.Tab

    /// A short name for it; its control may be labelled at more length.
    let title: String
    let tab: Tab
    var anchor: SettingsAnchor?
    /// Further words that find it.
    var keywords: [String] = []

    var id: String { "\(tab.rawValue).\(title)" }

    static let all: [SettingsEntry] = [
        .init(title: "Notifications", tab: .general, anchor: .notifications, keywords: ["attention", "alert", "agent"]),
        .init(title: "Notification Sound", tab: .general, anchor: .notifications, keywords: ["play sound", "bell"]),
        .init(title: "Ask Before Closing", tab: .general, anchor: .closing, keywords: ["confirm", "running process"]),
        .init(title: "Quitting with Running Sessions", tab: .general, anchor: .closing,
              keywords: ["menu bar", "background", "keep running"]),
        .init(title: "Updates", tab: .general, anchor: .updates, keywords: ["check automatically", "version"]),
        .init(title: "Theme", tab: .appearance, anchor: .theme, keywords: ["colors", "colours", "dark", "light"]),
        .init(title: "Import Ghostty Theme", tab: .appearance, anchor: .theme, keywords: ["colors", "colours"]),
        .init(title: "Font", tab: .appearance, anchor: .font, keywords: ["typeface", "monospaced"]),
        .init(title: "Font Size", tab: .appearance, anchor: .font, keywords: ["text size", "bigger", "smaller"]),
        .init(title: "Cursor", tab: .appearance, anchor: .cursor, keywords: ["block", "underline", "bar", "blink"]),
        .init(title: "Renderer", tab: .appearance, anchor: .renderer, keywords: ["drawing", "engine"]),
        .init(title: "Launch Profiles", tab: .profiles, keywords: ["program", "arguments", "environment", "command", "shell"]),
        .init(title: "Agent Completion Signals", tab: .profiles, keywords: ["claude", "codex", "hook", "attention"]),
        .init(title: "SSH Hosts", tab: .hosts, keywords: ["remote", "server", "destination", "port", "identity file"]),
        .init(title: "Test Connection", tab: .hosts, keywords: ["ssh", "deploy", "remote"]),
    ]

    /// The settings `query` finds, best first.
    static func matching(_ query: String) -> [SettingsEntry] {
        FuzzyRanking.rank(query, in: all.map { ($0.title, [$0.tab.title] + $0.keywords) }).map { all[$0.index] }
    }
}

/// What the Settings window shows and what is typed in its search field.
@MainActor
@Observable
final class SettingsNavigation {
    /// A row of the sidebar: a tab, or while searching a setting.
    enum Row: Hashable {
        case tab(SettingsWindowController.Tab)
        case entry(SettingsEntry.ID)
    }

    var query = "" {
        didSet { if query != oldValue { entryID = nil } }
    }
    private(set) var tab: SettingsWindowController.Tab
    /// The part of the tab to scroll to, until the tab has done it.
    var target: SettingsAnchor?
    private var entryID: SettingsEntry.ID?
    @ObservationIgnored var onSelectTab: (SettingsWindowController.Tab) -> Void = { _ in }

    init(tab: SettingsWindowController.Tab) {
        self.tab = tab
    }

    var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    var results: [SettingsEntry] {
        SettingsEntry.matching(query.trimmingCharacters(in: .whitespaces))
    }

    var row: Row? {
        get { isSearching ? entryID.map(Row.entry) : .tab(tab) }
        set {
            switch newValue {
            case .tab(let tab): show(tab)
            case .entry(let id): SettingsEntry.all.first { $0.id == id }.map(open)
            case nil: break
            }
        }
    }

    func show(_ tab: SettingsWindowController.Tab, at anchor: SettingsAnchor? = nil) {
        target = anchor
        guard tab != self.tab else { return }
        self.tab = tab
        onSelectTab(tab)
    }

    func open(_ entry: SettingsEntry) {
        entryID = entry.id
        show(entry.tab, at: entry.anchor)
    }

    /// Return in the search field.
    func openFirstResult() {
        if let first = results.first { open(first) }
    }
}

/// The Settings window's sidebar: a search field over the tabs, or over the
/// settings that match.
struct SettingsSidebar: View {
    @Bindable var navigation: SettingsNavigation
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search Settings", text: $navigation.query, prompt: Text("Search"))
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Search Settings")
                    .focused($isSearchFocused)
                    .onSubmit { navigation.openFirstResult() }
                    .onExitCommand { navigation.query = "" }
                if !navigation.query.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { navigation.query = "" }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(.quaternary.opacity(0.6), in: .capsule)
            .padding(.horizontal, 10)
            list
        }
        .padding(.top, 4)
        .background {
            // ⌘F, which no menu item has.
            Button("Search Settings") { isSearchFocused = true }
                .keyboardShortcut("f")
                .hidden()
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var list: some View {
        let results = navigation.isSearching ? navigation.results : []
        List(selection: $navigation.row) {
            if navigation.isSearching {
                ForEach(results) { entry in
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.title)
                            Text(entry.tab.title).font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: entry.tab.symbol)
                    }
                    .tag(SettingsNavigation.Row.entry(entry.id))
                }
            } else {
                ForEach(SettingsWindowController.Tab.allCases, id: \.self) { tab in
                    Label(tab.title, systemImage: tab.symbol)
                        .tag(SettingsNavigation.Row.tab(tab))
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if navigation.isSearching, results.isEmpty {
                Text("No matches").foregroundStyle(.secondary)
            }
        }
    }
}

/// Scrolls a settings tab to ``SettingsNavigation/target``.
struct SettingsScroll: ViewModifier {
    let navigation: SettingsNavigation?
    /// The tab this is in: the others keep their views too.
    let tab: SettingsWindowController.Tab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content.onChange(of: navigation?.target, initial: true) { _, target in
                guard let target, navigation?.tab == tab else { return }
                // After the tab, if it was just switched to, is laid out.
                Task { @MainActor in
                    withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(target, anchor: .top) }
                    navigation?.target = nil
                }
            }
        }
    }
}
