import AppKit
import ArmadaleCore
import SwiftUI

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
        updates: UpdateSettings = UpdateSettings()
    ) {
        self.settings = settings
        let preferences = settings.preferences
        let navigation = SettingsNavigation(tab: preferences.settingsTab.flatMap(Tab.init(rawValue:)) ?? .general)
        navigation.onSelectTab = { preferences.settingsTab = $0.rawValue }
        self.navigation = navigation

        let sidebar = NSHostingController(rootView: SettingsSidebar(navigation: navigation))
        sidebar.sizingOptions = []
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = Self.sidebarWidth
        sidebarItem.maximumThickness = Self.sidebarWidth
        sidebarItem.canCollapse = false
        let detail = NSHostingController(rootView: SettingsDetail(
            navigation: navigation, settings: settings, model: model, hostTools: hostTools, updates: updates))
        detail.sizingOptions = []
        let split = NSSplitViewController()
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(NSSplitViewItem(viewController: detail))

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
           NSScreen.screens.contains(where: { $0.visibleFrame.insetBy(dx: -1, dy: -1).contains(topLeft) }) {
            window.setFrameTopLeftPoint(topLeft)
        } else {
            window.center()
        }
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

/// The selected settings tab.
private struct SettingsDetail: View {
    let navigation: SettingsNavigation
    let settings: AppSettings
    let model: AppModel
    let hostTools: HostTools
    let updates: UpdateSettings

    var body: some View {
        Group {
            switch navigation.tab {
            case .general:
                GeneralSettingsView(preferences: settings.preferences, updates: updates, navigation: navigation)
            case .appearance:
                AppearanceSettingsView(settings: settings, model: model, navigation: navigation)
            case .profiles:
                ProfilesSettingsView(model: model)
            case .hosts:
                HostsSettingsView(model: model, tools: hostTools)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
