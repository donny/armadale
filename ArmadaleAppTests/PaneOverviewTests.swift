import AppKit
import ArmadaleCore
import ArmadaleSessions
import TerminalSurface
import Testing

/// The Pane Overview (DESIGN §8): its grid, its keys, what it lists and how
/// it takes the place of the panes.
@Suite("Pane Overview")
@MainActor
struct PaneOverviewTests {
    private struct Fixture {
        var model: AppModel
        var registry: SessionRegistry
        var attention: AttentionCenter
        var workspace: WorkspaceID
        var sessions: [SessionID]
    }

    /// A workspace "main" with `sessions` tabs of one pane each, never started.
    private func fixture(sessions count: Int, settings: AppSettings) throws -> Fixture {
        _ = NSApplication.shared
        let model = AppModel(defaultWorkingDirectory: "/")
        let workspace = model.newWorkspace(name: "main")
        let group = try #require(model.workspace(workspace)?.selectedTabGroupID)
        for _ in 1..<count { model.newTab(in: group) }
        model.fillEmptyPanes()
        let registry = SessionRegistry(
            model: model,
            runtime: SessionRuntimeSetup(
                backend: InertBackend(), makeOutputFilter: { IdentityOutputFilter() }, isPersistent: false),
            restoredSessionIDs: [], settings: settings)
        let attention = AttentionCenter(model: model, preferences: settings.preferences, notifications: nil)
        registry.attention = attention
        return Fixture(
            model: model, registry: registry, attention: attention, workspace: workspace, sessions: model.sessionOrder)
    }

    // MARK: Grid

    @Test func theCardsAreAsLargeAsFits() {
        let size = CGSize(width: 900, height: 640)
        var last = CGFloat.infinity
        for count in 1...8 {
            let layout = PaneOverviewLayout.fitting(size, counts: [count], hasHeadings: false)
            #expect(layout.height(counts: [count], hasHeadings: false) <= size.height, "\(count)")
            #expect(layout.card.width <= last && layout.card.width >= PaneOverviewLayout.minimumCardWidth)
            let row = CGFloat(layout.columns) * layout.card.width + CGFloat(layout.columns - 1) * PaneOverviewLayout.spacing
            #expect(row <= size.width - 2 * PaneOverviewLayout.margin)
            last = layout.card.width
        }
        // More than fits scrolls.
        let many = PaneOverviewLayout.fitting(size, counts: [80], hasHeadings: false)
        #expect(many.columns == 3 && many.height(counts: [80], hasHeadings: false) > size.height)
        #expect(PaneOverviewLayout.fitting(.zero, counts: [], hasHeadings: false).columns == 1)
    }

    @Test func theArrowsGoThroughEverySection() {
        // 0 1 2 / 3 4 // 5
        func moved(_ index: Int, _ direction: Direction) -> Int {
            PaneOverviewLayout.moved(from: index, direction, counts: [5, 1], columns: 3)
        }
        #expect(moved(0, .left) == 0 && moved(0, .up) == 0)
        #expect(moved(2, .right) == 3 && moved(4, .right) == 5 && moved(5, .right) == 5)
        #expect(moved(1, .down) == 4)
        #expect(moved(2, .down) == 4, "a shorter row: its last card")
        #expect(moved(4, .down) == 5 && moved(5, .down) == 5)
        #expect(moved(5, .up) == 3 && moved(4, .up) == 1)
    }

    @Test func plainArrowsReturnAndEscapeAreItsKeys() {
        #expect(PaneOverviewContainer.command(forKey: 123, modifiers: [.function, .numericPad]) == .move(.left))
        #expect(PaneOverviewContainer.command(forKey: 36, modifiers: []) == .choose)
        #expect(PaneOverviewContainer.command(forKey: 53, modifiers: []) == .close)
        #expect(PaneOverviewContainer.command(forKey: 123, modifiers: .command) == nil)
        #expect(PaneOverviewContainer.command(forKey: 0, modifiers: []) == nil)
    }

    // MARK: Contents

    @Test func everyPaneWithASessionIsListedThisWorkspaceFirst() throws {
        let settings = AppSettings.forTesting()
        defer { settings.removeTestDefaults() }
        let f = try fixture(sessions: 2, settings: settings)
        let other = f.model.newWorkspace(name: "other")
        f.model.fillEmptyPanes()
        f.model.newTab(in: try #require(f.model.workspace(other)?.selectedTabGroupID)) // an empty pane, which has no picture
        let theirs = f.model.sessionOrder.filter { !f.sessions.contains($0) }

        let here = PaneOverviewModel(model: f.model, registry: f.registry, workspaceID: f.workspace)
        #expect(here.sections.map(\.name) == ["main", "other"])
        #expect(here.sections.map { $0.entries.map(\.id) } == [f.sessions, theirs])
        #expect(here.selection == f.model.focusedSessionID(in: f.workspace))
        let there = PaneOverviewModel(model: f.model, registry: f.registry, workspaceID: other)
        #expect(there.sections.map(\.name) == ["other", "main"])
        #expect(there.selection == theirs.first, "the focused pane is empty: the first one")
    }

    @Test func aPictureIsDrawnAgainOnlyWhenThePaneChanged() throws {
        let settings = AppSettings.forTesting()
        defer { settings.removeTestDefaults() }
        let f = try fixture(sessions: 2, settings: settings)
        let pane = try #require(f.registry.paneView(for: f.sessions[0]))
        let overview = PaneOverviewModel(model: f.model, registry: f.registry, workspaceID: f.workspace)
        #expect(!overview.refresh(f.sessions[0]), "nothing before there is room")
        overview.show(room: CGSize(width: 300, height: 200), backingScale: 2, isDark: true)
        defer { overview.stop() }

        #expect(overview.refresh(f.sessions[0]))
        #expect(!overview.refresh(f.sessions[0]), "nothing changed")
        let image = try #require(overview.pictures[f.sessions[0]]?.image)
        #expect(image.width <= 602 && image.height <= 402)
        pane.controller.surface.feed(Array("hello".utf8)[...])
        #expect(overview.refresh(f.sessions[0]))
        f.model.setTheme("builtin.dracula", forPane: try #require(f.model.pane(showing: f.sessions[0])?.id))
        #expect(overview.refresh(f.sessions[0]))

        #expect(!overview.refresh(f.sessions[1]), "no terminal is made for a picture")
        #expect(f.registry.controllers[f.sessions[1]]?.hasSurface != true)
    }

    // MARK: In the window

    private func open(_ f: Fixture) throws -> (WorkspaceWindowController, ContentViewController) {
        let controller = WorkspaceWindowController(model: f.model, workspaceID: f.workspace, registry: f.registry)
        let split = try #require(controller.window?.contentViewController as? NSSplitViewController)
        let content = try #require(split.splitViewItems.last?.viewController as? ContentViewController)
        content.loadViewIfNeeded()
        controller.togglePaneOverview(nil)
        return (controller, content)
    }

    @Test func itTakesThePlaceOfThePanesAndGivesItBack() throws {
        let settings = AppSettings.forTesting()
        defer { settings.removeTestDefaults() }
        let f = try fixture(sessions: 2, settings: settings)
        let (controller, content) = try open(f)
        defer { controller.close() }
        let overview = try #require(content.overview)
        #expect(controller.window?.firstResponder === overview)
        #expect(content.view.subviews.filter { !$0.isHidden } == [overview])

        let zoom = NSMenuItem(title: "", action: #selector(WorkspaceWindowController.splitRight(_:)), keyEquivalent: "")
        #expect(!controller.validateMenuItem(zoom), "a hidden pane is not split")
        let toggle = NSMenuItem(
            title: "", action: #selector(WorkspaceWindowController.togglePaneOverview(_:)), keyEquivalent: "")
        #expect(controller.validateMenuItem(toggle) && toggle.state == .on)

        // ⌘W reaches the overview first.
        overview.closePane(nil)
        #expect(content.overview == nil && overview.superview == nil)
        #expect(content.view.subviews.allSatisfy { !$0.isHidden })
        #expect(f.model.sessionOrder == f.sessions, "no pane was closed")
        #expect(controller.validateMenuItem(zoom) && controller.validateMenuItem(toggle) && toggle.state == .off)
    }

    // MARK: The animation (DESIGN §8)

    @Test func aFlyingPanesTerminalLandsOnItsPicture() {
        let room = CGRect(x: 100, y: 50, width: 300, height: 192)
        let card = PaneOverviewLayout.thumbnail(of: CGSize(width: 800, height: 400), in: room)
        #expect(card.midX == room.midX && card.midY == room.midY && card.width == 300)
        #expect(abs(card.height - (292 * 0.5 + 8)) < 0.001)

        let pane = CGSize(width: 820, height: 450)
        let terminal = CGRect(x: 10, y: 10, width: 800, height: 400)
        let flight = PaneFlight.thumbnail(card, paneSize: pane, terminal: terminal, pictureWidth: 800)
        let scale = 292.0 / 800
        #expect(abs(flight.content.minX + terminal.minX * scale - 4) < 0.001)
        #expect(abs(flight.content.minY + terminal.maxY * scale - (card.height - 4)) < 0.001)
        #expect(abs(flight.content.width - pane.width * scale) < 0.001)
        #expect(PaneFlight.pane(room).content == CGRect(origin: .zero, size: room.size))
    }

    private func flying(in content: ContentViewController) -> PaneOverviewTransition? {
        content.view.subviews.compactMap { $0 as? PaneOverviewTransition }.first
    }

    /// `session`'s picture started at its card, not where it ends.
    private func expectItGrows(_ session: SessionID, in content: ContentViewController) throws {
        let start = try #require(flying(in: content)?.origins[session]).card
        let pane = try #require(content.focusedPaneView).bounds
        #expect(start.width < pane.width - 20 && start.height < pane.height - 20, "\(start) \(pane)")
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<120 where !done() { try await Task.sleep(for: .milliseconds(25)) }
        #expect(done())
    }

    @Test func thePanesFlyToTheirCardsAndBack() async throws {
        let settings = AppSettings.forTesting()
        defer { settings.removeTestDefaults() }
        let f = try fixture(sessions: 1, settings: settings)
        let controller = WorkspaceWindowController(model: f.model, workspaceID: f.workspace, registry: f.registry)
        defer { controller.close() }
        let split = try #require(controller.window?.contentViewController as? NSSplitViewController)
        let content = try #require(split.splitViewItems.last?.viewController as? ContentViewController)
        controller.window?.layoutIfNeeded()
        try await wait { content.focusedPaneView != nil }
        let pane = try #require(content.focusedPaneView)
        let session = f.sessions[0]

        content.isOverviewAnimated = { $0 != nil }
        controller.togglePaneOverview(nil)
        let overview = try #require(content.overview)
        #expect(controller.window?.firstResponder === overview, "the keyboard does not wait")
        try await wait { flying(in: content)?.flights[session] != nil }
        #expect(pane.alphaValue == 0 && overview.overview.inFlight == [session])

        // Back before it has arrived, and there again.
        controller.togglePaneOverview(nil)
        #expect(content.overview == nil && overview.superview != nil)
        #expect(overview.hitTest(.zero) == nil)
        #expect(controller.window?.firstResponder !== overview)
        #expect(flying(in: content)?.flights[session] != nil)
        controller.togglePaneOverview(nil)
        #expect(content.overview === overview, "the one that was leaving")
        try await wait { flying(in: content) == nil }
        #expect(content.view.subviews.filter { !$0.isHidden } == [overview])
        #expect(overview.alphaValue == 1 && overview.overview.inFlight.isEmpty && pane.alphaValue == 1)

        controller.togglePaneOverview(nil)
        #expect(flying(in: content)?.flights[session] != nil)
        try await wait { flying(in: content) == nil }
        #expect(overview.superview == nil && pane.alphaValue == 1)
        #expect(content.view.subviews.allSatisfy { !$0.isHidden && $0.alphaValue == 1 })

        // Gone at once with the window.
        controller.togglePaneOverview(nil)
        content.stop()
        #expect(content.overview == nil && flying(in: content) == nil && pane.alphaValue == 1)
    }

    @Test func returnGoesToTheSelectedPane() throws {
        let settings = AppSettings.forTesting()
        defer { settings.removeTestDefaults() }
        let f = try fixture(sessions: 3, settings: settings)
        let (controller, content) = try open(f)
        defer { controller.close() }
        let overview = try #require(content.overview)
        let start = try #require(overview.overview.selection)
        let target = try #require(f.sessions.first { $0 != start })
        overview.overview.selection = target
        overview.perform(.choose)
        #expect(content.overview == nil)
        #expect(f.model.focusedSessionID(in: f.workspace) == target)
        #expect(content.focusedPaneView?.controller.session.id == target, "shown at once")
    }

    @Test func thePaneAPictureLeadsToFliesHome() async throws {
        let settings = AppSettings.forTesting()
        defer { settings.removeTestDefaults() }
        let f = try fixture(sessions: 2, settings: settings)
        let controller = WorkspaceWindowController(model: f.model, workspaceID: f.workspace, registry: f.registry)
        defer { controller.close() }
        let split = try #require(controller.window?.contentViewController as? NSSplitViewController)
        let content = try #require(split.splitViewItems.last?.viewController as? ContentViewController)
        controller.window?.layoutIfNeeded()
        try await wait { content.focusedPaneView != nil }
        let start = try #require(content.focusedPaneView?.controller.session.id)
        let target = try #require(f.sessions.first { $0 != start })
        _ = try #require(f.registry.paneView(for: target)?.controller.surface)

        content.isOverviewAnimated = { $0 != nil }
        controller.togglePaneOverview(nil)
        try await wait { flying(in: content) == nil }
        let overview = try #require(content.overview)
        overview.overview.selection = target
        overview.perform(.choose)
        #expect(flying(in: content)?.flights.keys.map { $0 } == [target], "not the tab that was left")
        #expect(content.focusedPaneView?.controller.session.id == target)
        try expectItGrows(target, in: content)
        try await wait { flying(in: content) == nil }
        #expect(content.focusedPaneView?.alphaValue == 1)
    }

    /// A click on another tab in the sidebar closes the overview first and
    /// selects the tab after.
    @Test func aTabSelectedAsItClosesFliesInstead() async throws {
        let settings = AppSettings.forTesting()
        defer { settings.removeTestDefaults() }
        let f = try fixture(sessions: 2, settings: settings)
        let controller = WorkspaceWindowController(model: f.model, workspaceID: f.workspace, registry: f.registry)
        defer { controller.close() }
        let split = try #require(controller.window?.contentViewController as? NSSplitViewController)
        let content = try #require(split.splitViewItems.last?.viewController as? ContentViewController)
        controller.window?.layoutIfNeeded()
        try await wait { content.focusedPaneView != nil }
        let start = try #require(content.focusedPaneView)
        let target = try #require(f.sessions.first { $0 != start.controller.session.id })
        _ = try #require(f.registry.paneView(for: target)?.controller.surface)

        content.isOverviewAnimated = { $0 != nil }
        controller.togglePaneOverview(nil)
        try await wait { flying(in: content) == nil }
        let overview = try #require(content.overview)
        content.closeOverview()
        #expect(flying(in: content)?.flights.keys.map { $0 } == [start.controller.session.id])
        f.model.selectAdjacentTab(offset: 1, in: f.workspace)
        content.leaveOverview()
        try await wait { flying(in: content)?.flights.keys.map { $0 } == [target] }
        try expectItGrows(target, in: content)
        #expect(start.alphaValue == 1)
        try await wait { flying(in: content) == nil }
        #expect(overview.superview == nil && content.focusedPaneView?.alphaValue == 1)

        // Closed before it was on view: nothing flies.
        controller.togglePaneOverview(nil)
        content.closeOverview()
        #expect(flying(in: content) == nil && content.overview == nil)

        // A window resized meanwhile ends it.
        controller.togglePaneOverview(nil)
        try await wait { flying(in: content)?.flights.isEmpty == false }
        controller.window?.setContentSize(NSSize(width: 900, height: 700))
        controller.window?.layoutIfNeeded()
        try await wait { flying(in: content) == nil }
        #expect(content.overview != nil && content.focusedPaneView?.alphaValue == 1)
    }

    /// SwiftTerm draws a copy of the screen that stands still while the
    /// pane is hidden.
    @Test func aPanesPictureIsOfItsScreenNow() throws {
        let settings = AppSettings.forTesting()
        defer { settings.removeTestDefaults() }
        let f = try fixture(sessions: 1, settings: settings)
        let pane = try #require(f.registry.paneView(for: f.sessions[0]))
        let before = try #require(pane.picture()?.dataProvider?.data)
        pane.controller.surface.feed(Array("hello".utf8)[...])
        #expect(try #require(pane.picture()?.dataProvider?.data) != before)
    }

    /// As the app delegate connects them.
    private func connect(_ f: Fixture, _ controllers: [WorkspaceWindowController]) {
        f.attention.showWorkspace = { id in controllers.first { $0.workspaceID == id }?.leaveOverview() }
    }

    @Test func goingToThePaneAlreadyFocusedClosesIt() throws {
        let settings = AppSettings.forTesting()
        defer { settings.removeTestDefaults() }
        let f = try fixture(sessions: 1, settings: settings)
        let other = f.model.newWorkspace(name: "other")
        f.model.fillEmptyPanes()
        let theirs = try #require(f.model.focusedSessionID(in: other))
        let (here, content) = try open(f)
        defer { here.close() }
        var g = f
        g.workspace = other
        let (there, otherContent) = try open(g)
        defer { there.close() }
        connect(f, [here, there])

        let overview = try #require(content.overview)
        overview.overview.selection = theirs
        overview.perform(.choose)
        #expect(content.overview == nil)
        #expect(otherContent.overview == nil, "the window gone to shows its panes")
    }

    @Test func aPaneBehindAZoomedOneIsShown() throws {
        let settings = AppSettings.forTesting()
        defer { settings.removeTestDefaults() }
        let f = try fixture(sessions: 1, settings: settings)
        let first = try #require(f.model.selectedTab(in: f.workspace)?.focusedPaneID)
        _ = try #require(f.model.splitPane(first, axis: .horizontal))
        f.model.fillEmptyPanes()
        f.model.toggleZoom(in: f.workspace)
        #expect(f.model.selectedTab(in: f.workspace)?.zoomedPaneID != nil)
        let (controller, content) = try open(f)
        defer { controller.close() }
        let overview = try #require(content.overview)
        overview.overview.selection = f.sessions[0]
        overview.perform(.choose)
        #expect(content.focusedPaneView?.controller.session.id == f.sessions[0])
        #expect(f.model.selectedTab(in: f.workspace)?.zoomedPaneID == nil)
    }

    @Test func theSelectionMovesOnWhenItsPaneGoes() throws {
        let settings = AppSettings.forTesting()
        defer { settings.removeTestDefaults() }
        let f = try fixture(sessions: 3, settings: settings)
        let overview = PaneOverviewModel(model: f.model, registry: f.registry, workspaceID: f.workspace)
        overview.repairSelection()
        overview.selection = f.sessions[1]
        f.model.closePane(try #require(f.model.pane(showing: f.sessions[1])?.id))
        overview.repairSelection()
        #expect(overview.selection == f.sessions[2])
    }

    @Test func closingTheWindowEndsIt() throws {
        let settings = AppSettings.forTesting()
        defer { settings.removeTestDefaults() }
        let f = try fixture(sessions: 1, settings: settings)
        let (controller, content) = try open(f)
        weak let overview = content.overview?.overview
        #expect(overview != nil)
        controller.close()
        #expect(content.overview == nil)
    }

    @Test func goingToAnotherTabClosesIt() async throws {
        let settings = AppSettings.forTesting()
        defer { settings.removeTestDefaults() }
        let f = try fixture(sessions: 2, settings: settings)
        let (controller, content) = try open(f)
        defer { controller.close() }
        // Lets the content view show the present tab first.
        try await Task.sleep(for: .milliseconds(100))
        if content.overview == nil { controller.togglePaneOverview(nil) }
        #expect(content.overview != nil)
        f.model.selectAdjacentTab(offset: 1, in: f.workspace)
        for _ in 0..<80 where content.overview != nil { try await Task.sleep(for: .milliseconds(25)) }
        #expect(content.overview == nil)
    }
}
