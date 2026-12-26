import AppKit
import ArmadaleCore
import ArmadaleSessions
import Testing

/// View › Command Palette… (DESIGN §8).
@Suite("Command palette")
@MainActor
struct CommandPaletteTests {
    private func item(_ title: String, _ section: PaletteItem.Section = .command, detail: String = "") -> PaletteItem {
        PaletteItem(id: "\(section.rawValue).\(title)", section: section, title: title, detail: detail, symbol: "command", perform: {})
    }

    private func makeCatalog() -> (AppModel, PaletteCatalog, WorkspaceActions, AppSettings) {
        let model = AppModel()
        let workspace = model.newWorkspace(name: "Storefront")
        let settings = AppSettings.forTesting()
        let registry = SessionRegistry(
            model: model,
            runtime: SessionRuntimeSetup(
                backend: InertBackend(), makeOutputFilter: { IdentityOutputFilter() }, isPersistent: false),
            restoredSessionIDs: [], settings: settings)
        let actions = WorkspaceActions(model: model, registry: registry, workspaceID: workspace)
        return (model, PaletteCatalog(model: model, registry: registry, workspaceID: workspace), actions, settings)
    }

    // MARK: The list

    @Test func withoutAQueryItListsSectionsWithTheRecentChoicesFirst() {
        let model = PaletteModel(
            items: [item("Shell", .session), item("Main", .tabGroup), item("New Tab"), item("Split Right")],
            recents: ["\(PaletteItem.Section.command.rawValue).Split Right", "gone"])
        #expect(model.rows.map(\.item.title) == ["Split Right", "Shell", "New Tab", "Split Right"])
        #expect(model.rows.map(\.heading) == ["Recent", "Sessions", "Commands", nil])
        #expect(Set(model.rows.map(\.id)).count == 4)
    }

    @Test func typingSearchesEverySectionAndSelectsTheBestHit() {
        let model = PaletteModel(
            items: [item("Shell", .session, detail: "API"), item("API", .workspace), item("New Tab")], recents: [])
        model.moveSelection(by: 1)
        model.query = "api"
        #expect(model.selection == 0)
        #expect(model.rows.map(\.item.title) == ["API", "Shell"])
        #expect(model.rows.first?.matched == [0, 1, 2])
        #expect(model.rows.allSatisfy { $0.heading == nil })
        model.query = "qqq"
        #expect(model.rows.isEmpty)
        #expect(model.selectedRow == nil)
        model.chooseSelected()
        model.moveSelection(by: 1)
    }

    @Test func theSelectionGoesRoundAndPagesStopAtTheEnds() {
        let model = PaletteModel(items: (1...12).map { item("Item \($0)") }, recents: [])
        model.moveSelection(by: -1)
        #expect(model.selection == 11)
        model.moveSelection(by: 1)
        #expect(model.selection == 0)
        model.pageSelection(by: 8)
        model.pageSelection(by: 8)
        #expect(model.selection == 11)
        model.pageSelection(by: -20)
        #expect(model.selection == 0)
    }

    @Test func recentChoicesAreKeptOnceNewestFirst() {
        #expect(PaletteModel.recents(["a", "b"], adding: "b") == ["b", "a"])
        #expect(PaletteModel.recents((0..<50).map(String.init), adding: "x").count == PaletteModel.recentLimit * 4)
    }

    @Test func theFieldLeavesOnlyTheListsKeys() {
        #expect(PalettePanel.command(forKey: 125, modifiers: [.function, .numericPad]) == .move(1))
        #expect(PalettePanel.command(forKey: 126, modifiers: []) == .move(-1))
        #expect(PalettePanel.command(forKey: 45, modifiers: .control) == .move(1))
        #expect(PalettePanel.command(forKey: 36, modifiers: []) == .choose)
        #expect(PalettePanel.command(forKey: 53, modifiers: []) == .close)
        #expect(PalettePanel.command(forKey: 45, modifiers: []) == nil)
        #expect(PalettePanel.command(forKey: 125, modifiers: .command) == nil)
    }

    // MARK: What is in it

    @Test func placesComeFromTheModel() throws {
        let (model, catalog, _, settings) = makeCatalog()
        defer { settings.removeTestDefaults() }
        let workspace = try #require(catalog.workspaceID)
        #expect(catalog.sessions().isEmpty)
        #expect(catalog.tabs().map(\.title) == ["New Session"])
        let pane = try #require(model.selectedTab(in: workspace)?.focusedPaneID)
        let request = SessionRequest(location: .local, profileID: Profile.shell.id, workingDirectory: "~/Code")
        let session = try #require(model.startSession(in: pane, request: request))
        model.setTitle("Dev server", for: session)
        let listed = try #require(catalog.sessions().first)
        #expect(listed.title == "Dev server")
        #expect(listed.detail.hasPrefix("Storefront › "))
        #expect(catalog.tabs().isEmpty, "a tab that only repeats its session is not listed")
        let tab = try #require(model.selectedTab(in: workspace)?.id)
        model.renameTab(tab, to: "Checkout")
        #expect(catalog.tabs().map(\.title) == ["Checkout"])
        #expect(catalog.workspaces().isEmpty, "the workspace in front is not somewhere to go")
        _ = model.newWorkspace(name: "API")
        #expect(catalog.workspaces().map(\.title) == ["API"])
        #expect(catalog.settings().count == SettingsWindowController.Tab.allCases.count + SettingsEntry.all.count)
        var themed = catalog
        themed.themes = ThemeCatalog.builtIns
        #expect(themed.settings().contains { $0.title == "Use Nord Theme" })
        #expect(Set(themed.settings().map(\.id)).count == themed.settings().count)
    }

    @Test func aFavoriteStartsInTheEmptyPaneElseInANewTab() throws {
        let (model, catalog, actions, settings) = makeCatalog()
        defer { settings.removeTestDefaults() }
        let workspace = actions.workspaceID
        let favorite = model.addFavorite(Favorite(
            name: "Shell here", request: SessionRequest(location: .local, profileID: Profile.shell.id, workingDirectory: "~")))
        let broken = model.addFavorite(Favorite(
            name: "Broken", request: SessionRequest(location: .local, profileID: ProfileID(raw: "gone"), workingDirectory: "~")))
        #expect(catalog.favorites().map(\.title) == ["Shell here"])
        #expect(actions.startFavorite(favorite) != nil)
        #expect(model.workspace(workspace)?.selectedTabGroup?.tabs.count == 1)
        #expect(actions.startFavorite(favorite) != nil)
        #expect(model.workspace(workspace)?.selectedTabGroup?.tabs.count == 2)
        #expect(actions.startFavorite(broken) == nil)
        #expect(model.workspace(workspace)?.selectedTabGroup?.tabs.count == 2)
    }

    @Test func everyProfileCanBeStarted() throws {
        let (model, made, actions, settings) = makeCatalog()
        defer { settings.removeTestDefaults() }
        var catalog = made
        catalog.startProfile = { actions.startSession(profile: $0) }
        #expect(catalog.profiles().allSatisfy { $0.detail.isEmpty }, "no window to say where")
        catalog.proposedDirectory = "~/work"
        let items = catalog.profiles()
        #expect(items.map(\.title) == model.profiles.map { "New \($0.name) Session" })
        #expect(items.first?.detail == "~/work")
        try #require(items.last).perform()
        let session = try #require(model.focusedSessionID(in: actions.workspaceID).flatMap { model.session($0) })
        #expect(session.profileID == model.profiles.last?.id)
    }

    @Test func commandsAreTheEnabledItemsOfTheMenuBar() throws {
        _ = NSApplication.shared
        let (_, catalog, _, settings) = makeCatalog()
        defer { settings.removeTestDefaults() }
        let menu = MainMenu.make(installsSpecialMenus: false)
        for top in menu.items { top.submenu?.autoenablesItems = false }
        let pane = try #require(menu.items.first { $0.title == "Pane" }?.submenu)
        try #require(pane.items.first { $0.title == "Zoom Pane" }).isEnabled = false
        let commands = catalog.commands(in: menu)
        #expect(commands.first { $0.title == "Split Right" }?.shortcut == "⌘D")
        #expect(commands.first { $0.title == "Split Right" }?.detail == "Pane")
        #expect(!commands.contains { $0.title == "Zoom Pane" }, "disabled")
        for title in ["Copy", "Paste", "Undo", "Command Palette…", "Show Tab 1", "Services"] {
            #expect(!commands.contains { $0.title == title })
        }
        #expect(Set(commands.map(\.id)).count == commands.count)
        #expect(commands.first?.detail == "File")
        #expect(commands.last?.detail == menu.items[0].title, "the application menu's come last")
    }
}
