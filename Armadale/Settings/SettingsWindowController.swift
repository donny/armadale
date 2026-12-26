import AppKit
import ArmadaleCore
import SwiftUI
import TerminalSurface

/// Armadale › Settings… (⌘,): one window, with a sidebar of the settings
/// tabs (General, Appearance, Profiles, Hosts) under a search field
/// (``SettingsSidebar``), each tab a SwiftUI view. The app keeps a single
/// instance; the window remembers where it was
/// and which tab was shown (in ``Preferences``; a saved tab that no longer
/// exists opens General: "shortcuts", which moved to Help › Keyboard
/// Shortcuts, and "favorites", whose favorites are managed in the New
/// Session chooser).
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    enum Tab: String, CaseIterable {
        case general, appearance, profiles, hosts

        var title: String {
            switch self {
            case .general: "General"
            case .appearance: "Appearance"
            case .profiles: "Profiles"
            case .hosts: "Hosts"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .appearance: "paintpalette"
            case .profiles: "terminal"
            case .hosts: "network"
            }
        }
    }

    /// The window's content, the same for every tab.
    static let contentSize = NSSize(width: 940, height: 640)
    static let sidebarWidth: CGFloat = 200

    private let settings: AppSettings
    let navigation: SettingsNavigation
    /// Called when the window closes (in menu bar mode the app delegate
    /// then gives up being the active app).
    var onClose: (() -> Void)?

    init(
        model: AppModel, settings: AppSettings, hostTools: HostTools = .unavailable,
        updates: UpdateSettings = UpdateSettings(), frontPane: @escaping @MainActor () -> ScreenCapture? = { nil }
    ) {
        self.settings = settings
        let preferences = settings.preferences
        let navigation = SettingsNavigation(tab: preferences.settingsTab.flatMap(Tab.init(rawValue:)) ?? .general)
        self.navigation = navigation

        let sidebar = NSHostingController(rootView: SettingsSidebar(navigation: navigation))
        sidebar.sizingOptions = []
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = Self.sidebarWidth
        sidebarItem.maximumThickness = Self.sidebarWidth
        sidebarItem.canCollapse = false
        // A tab view controller keeps each tab's view, and with it what was
        // selected or under way there, while another tab is shown.
        let detail = NSTabViewController()
        detail.tabStyle = .unspecified
        detail.transitionOptions = []
        detail.canPropagateSelectedChildViewControllerTitle = false
        for tab in Tab.allCases {
            let root: AnyView = switch tab {
            case .general:
                AnyView(GeneralSettingsView(preferences: preferences, updates: updates, navigation: navigation))
            case .appearance:
                AnyView(AppearanceSettingsView(settings: settings, model: model, navigation: navigation, frontPane: frontPane))
            case .profiles: AnyView(ProfilesSettingsView(model: model))
            case .hosts: AnyView(HostsSettingsView(model: model, tools: hostTools))
            }
            let hosting = NSHostingController(rootView: root.frame(maxWidth: .infinity, maxHeight: .infinity))
            hosting.sizingOptions = []
            detail.addTabViewItem(NSTabViewItem(viewController: hosting))
        }
        detail.selectedTabViewItemIndex = Tab.allCases.firstIndex(of: navigation.tab) ?? 0
        navigation.onSelectTab = { [weak detail] tab in
            preferences.settingsTab = tab.rawValue
            detail?.selectedTabViewItemIndex = Tab.allCases.firstIndex(of: tab) ?? 0
        }
        let split = NSSplitViewController()
        split.addSplitViewItem(sidebarItem)
        let detailItem = NSSplitViewItem(viewController: detail)
        // The automatic line spans only what scrolls, so it would stop at
        // the lists of Profiles and Hosts.
        detailItem.titlebarSeparatorStyle = .none
        split.addSplitViewItem(detailItem)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.contentSize),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: true)
        window.contentViewController = split
        window.setContentSize(Self.contentSize)
        window.title = "Settings"
        window.toolbar = NSToolbar(identifier: "Settings")
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("settings")
        super.init(window: window)
        window.delegate = self
        placeWindow()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The tab shown.
    var selectedTab: Tab { navigation.tab }

    /// Shows the window, on `tab` (scrolled to `anchor`) or the last one.
    func show(_ tab: Tab? = nil, at anchor: SettingsAnchor? = nil) {
        if let tab {
            navigation.query = ""
            navigation.show(tab, at: anchor)
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Where the window was last time, if that is still on a screen; else centred.
    private func placeWindow() {
        guard let window else { return }
        if let topLeft = settings.preferences.settingsWindowTopLeft,
           let screen = NSScreen.screens.first(where: { $0.visibleFrame.insetBy(dx: -1, dy: -1).contains(topLeft) }) {
            window.setFrameTopLeftPoint(Self.topLeft(topLeft, size: window.frame.size, in: screen.visibleFrame))
        } else {
            window.center()
        }
    }

    /// `topLeft` moved as little as keeps a window of `size` wholly in
    /// `area`: the window cannot be made smaller to reach its far side.
    static func topLeft(_ topLeft: NSPoint, size: NSSize, in area: NSRect) -> NSPoint {
        NSPoint(
            x: max(min(topLeft.x, area.maxX - size.width), area.minX),
            y: min(max(topLeft.y, area.minY + size.height), area.maxY))
    }

    /// ⌘W is bound to File › Close Pane, which only workspace windows
    /// handle; here it closes Settings.
    @objc func closePane(_ sender: Any?) {
        window?.performClose(sender)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(closePane(_:)) {
            menuItem.title = "Close Settings"
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    func windowDidMove(_ notification: Notification) {
        guard let frame = window?.frame else { return }
        settings.preferences.settingsWindowTopLeft = NSPoint(x: frame.minX, y: frame.maxY)
    }
}
