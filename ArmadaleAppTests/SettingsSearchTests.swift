import AppKit
import ArmadaleCore
import Testing
@testable import Armadale

/// Settings' search and its theme browser (DESIGN §8, "Settings").
@Suite("Settings search and themes")
@MainActor
struct SettingsSearchTests {
    @Test func settingsAreFoundByTheirNameTheirTabAndOtherWords() {
        #expect(SettingsEntry.matching("font size").first?.title == "Font Size")
        #expect(SettingsEntry.matching("blink").first?.title == "Cursor")
        #expect(SettingsEntry.matching("claude").first?.tab == .profiles)
        #expect(SettingsEntry.matching("ssh").allSatisfy { $0.tab == .hosts })
        #expect(SettingsEntry.matching("qqq").isEmpty)
        #expect(Set(SettingsEntry.all.map(\.id)).count == SettingsEntry.all.count)
        #expect(Set(SettingsEntry.all.map(\.tab)) == Set(SettingsWindowController.Tab.allCases))
    }

    @Test func aResultOpensItsTabAtItsPlace() {
        let navigation = SettingsNavigation(tab: .hosts)
        var opened: [SettingsWindowController.Tab] = []
        navigation.onSelectTab = { opened.append($0) }
        #expect(navigation.row == .tab(.hosts))
        navigation.query = "renderer"
        #expect(navigation.row == nil, "nothing is chosen while typing")
        navigation.openFirstResult()
        #expect(navigation.tab == .appearance)
        #expect(navigation.target == .renderer)
        #expect(navigation.row == .entry("appearance.Renderer"))
        navigation.query = ""
        #expect(navigation.row == .tab(.appearance), "clearing the search stays on the tab")
        navigation.row = .tab(.general)
        #expect(navigation.target == nil)
        #expect(opened == [.appearance, .general])
    }

    @Test func themesMadeForTheAppearanceComeFirst() {
        let all = ThemeCatalog.builtIns
        let light = ThemeBrowser.listed(all, filter: "", isDark: false)
        #expect(light.count == all.count)
        #expect(light.prefix(2).map(\.name) == ["Armadale Light", "Solarized Light"])
        #expect(ThemeBrowser.listed(all, filter: " solar ", isDark: true).map(\.name) == ["Solarized Dark", "Solarized Light"])
    }

    @Test func aThemeIsSetForTheAppearanceItIsChosenFor() {
        let settings = AppSettings.forTesting()
        defer { settings.removeTestDefaults() }
        let preferences = settings.preferences
        preferences.followsSystemAppearance = true
        preferences.setTheme("builtin.nord", isDark: true)
        preferences.setTheme("builtin.solarized-light", isDark: false)
        #expect(preferences.darkThemeID == "builtin.nord")
        #expect(preferences.lightThemeID == "builtin.solarized-light")
        preferences.followsSystemAppearance = false
        preferences.setTheme("builtin.dracula", isDark: false)
        #expect(preferences.themeID(isDark: true) == "builtin.dracula")
        #expect(preferences.darkThemeID == "builtin.nord")
    }

    @Test func aSavedPlaceNearTheScreensEdgeIsMovedIn() {
        let area = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = SettingsWindowController.contentSize
        func place(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            SettingsWindowController.topLeft(NSPoint(x: x, y: y), size: size, in: area)
        }
        #expect(place(100, 800) == NSPoint(x: 100, y: 800))
        #expect(place(1200, 300) == NSPoint(x: 1440 - size.width, y: size.height))
    }

    /// Going to another tab and back must not lose what was selected or
    /// under way.
    @Test func aTabKeepsItsViewWhileAnotherIsShown() throws {
        _ = NSApplication.shared
        let settings = AppSettings.forTesting()
        defer { settings.removeTestDefaults() }
        let controller = SettingsWindowController(model: AppModel(defaultWorkingDirectory: "/"), settings: settings)
        let split = try #require(controller.window?.contentViewController as? NSSplitViewController)
        let tabs = try #require(split.splitViewItems.last?.viewController as? NSTabViewController)
        controller.navigation.show(.profiles)
        let profiles = tabs.tabViewItems[tabs.selectedTabViewItemIndex].viewController?.view
        controller.navigation.show(.hosts)
        #expect(tabs.selectedTabViewItemIndex == 3)
        controller.navigation.show(.profiles)
        #expect(tabs.selectedTabViewItemIndex == 2)
        #expect(profiles != nil && tabs.tabViewItems[2].viewController?.view === profiles)
        controller.window?.close()
    }
}
