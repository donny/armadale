import AppKit
import ArmadaleCore
import ArmadaleSessions
import TerminalSurface
import Testing

/// View › Activity and the progress it is built on (DESIGN §8, §10).
@Suite("Activity")
@MainActor
struct ActivityTests {
    private struct Fixture {
        var model: AppModel
        var registry: SessionRegistry
        var attention: AttentionCenter
        var settings: AppSettings
        var sessions: [SessionID]
    }

    /// One workspace with `count` sessions, each in a tab of its own.
    private func fixture(sessions count: Int = 3) throws -> Fixture {
        _ = NSApplication.shared
        let model = AppModel(defaultWorkingDirectory: "/Users/me")
        let workspace = model.newWorkspace(name: "Storefront")
        let group = try #require(model.workspace(workspace)?.selectedTabGroupID)
        for _ in 1..<count { model.newTab(in: group) }
        model.fillEmptyPanes(workingDirectory: "/repo")
        let settings = AppSettings.forTesting()
        let registry = SessionRegistry(
            model: model,
            runtime: SessionRuntimeSetup(
                backend: InertBackend(), makeOutputFilter: { IdentityOutputFilter() }, isPersistent: false),
            restoredSessionIDs: [], settings: settings)
        let attention = AttentionCenter(model: model, preferences: settings.preferences, notifications: nil)
        registry.attention = attention
        return Fixture(
            model: model, registry: registry, attention: attention, settings: settings, sessions: model.sessionOrder)
    }

    @Test func aSessionsGroupFollowsWhatIsKnownOfIt() {
        func group(_ status: SessionStatus, exit: ProgramExit? = nil, progress: TerminalProgress.State? = nil) -> ActivityGroup {
            .of(status: status, exit: exit, progress: progress)
        }
        #expect(group(.attention, progress: .working) == .attention)
        #expect(group(.disconnected) == .failed)
        #expect(group(.unavailable) == .failed)
        #expect(group(.ended, exit: 1) == .failed)
        #expect(group(.ended, exit: .signaled(9)) == .failed)
        #expect(group(.ended, exit: 0) == .ended)
        #expect(group(.ended) == .ended, "an unknown end is not called a failure")
        #expect(group(.running) == .running, "nothing is guessed about a program that reports nothing")
        #expect(group(.working, progress: .working) == .working)
        #expect(group(.running, progress: .paused) == .working)
        #expect(group(.running, progress: .failed) == .failed)
        #expect(group(.pending) == .running)
    }

    @Test func theNoteSaysWhatIsKnown() {
        func note(_ status: SessionStatus, exit: ProgramExit? = nil, progress: TerminalProgress? = nil) -> String {
            ActivityList.note(status: status, exit: exit, progress: progress, attention: "Approve?")
        }
        #expect(note(.attention) == "Approve?")
        #expect(note(.ended, exit: 2) == "Exited with status 2")
        #expect(note(.ended, exit: .signaled(15)) == "Ended by signal 15")
        #expect(note(.running) == "")
        #expect(note(.working, progress: .init(state: .working, percent: 42)) == "42%")
        #expect(note(.running, progress: .init(state: .paused, percent: 10)) == "Paused at 10%")
        #expect(note(.running, progress: .init(state: .failed)) == "Reported an error")
    }

    @Test func agesAreShort() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        func age(_ seconds: TimeInterval) -> String { ActivityList.age(of: now - seconds, at: now) }
        #expect(age(-5) == "now")
        #expect(age(59) == "now")
        #expect(age(60) == "1m")
        #expect(age(59 * 60) == "59m")
        #expect(age(60 * 60) == "1h")
        #expect(age(49 * 3600) == "2d")
    }

    @Test func theArrowKeysGoRound() {
        let ids = (1...3).map { SessionID(raw: "s\($0)") }
        #expect(ActivityList.moved(from: nil, by: 1, in: ids) == ids[0])
        #expect(ActivityList.moved(from: nil, by: -1, in: ids) == ids[2])
        #expect(ActivityList.moved(from: ids[2], by: 1, in: ids) == ids[0])
        #expect(ActivityList.moved(from: SessionID(raw: "gone"), by: 1, in: ids) == ids[0])
        #expect(ActivityList.moved(from: nil, by: 1, in: []) == nil)
    }

    @Test func sessionsAreGroupedWithTheLongestWaitingFirst() async throws {
        let f = try fixture()
        defer { f.settings.removeTestDefaults() }
        #expect(ActivityList.sections(model: f.model, registry: f.registry).map(\.group) == [.running])
        f.attention.signal(.notification(title: "Claude", body: "Approve the edit?"), from: f.sessions[2])
        try await Task.sleep(for: .milliseconds(5))
        f.attention.signal(.bell, from: f.sessions[0])
        let sections = ActivityList.sections(model: f.model, registry: f.registry)
        #expect(sections.map(\.group) == [.attention, .running])
        #expect(sections[0].entries.map(\.id) == [f.sessions[2], f.sessions[0]])
        #expect(sections[0].entries.map(\.note) == ["Claude: Approve the edit?", "Rang the bell"])
        #expect(sections[0].entries[0].place.hasPrefix("Storefront › "))
        f.attention.clearAll()
        #expect(f.attention.note(of: f.sessions[2]) == nil)
        #expect(ActivityList.sections(model: f.model, registry: f.registry).map(\.group) == [.running])
    }

    // MARK: Progress

    @Test func progressCountsUntilItIsFinishedOrTooOld() throws {
        let f = try fixture()
        defer { f.settings.removeTestDefaults() }
        var now = ContinuousClock.now
        f.registry.progressNow = { now }
        let (first, second) = (f.sessions[0], f.sessions[1])
        f.registry.reportProgress(.progress(.init(state: .working, percent: 5)), from: first)
        f.registry.reportProgress(.progress(.init(state: .working)), from: second)
        #expect(f.registry.progress(of: first) == .init(state: .working, percent: 5))
        #expect(f.registry.progress(of: second)?.percent == nil)
        f.registry.reportProgress(.finished, from: second)
        #expect(f.registry.progress(of: second) == nil)

        now += .seconds(10)
        f.registry.reportProgress(.progress(.init(state: .working, percent: 6)), from: first)
        now += .seconds(10)
        f.registry.expireProgress()
        #expect(f.registry.progress(of: first)?.percent == 6, "a new report starts the time again")
        now += .seconds(5)
        f.registry.expireProgress()
        #expect(f.registry.progress(of: first) == nil)
        f.registry.reportProgress(.progress(.init(state: .working)), from: SessionID(raw: "gone"))
        #expect(f.registry.progressStates.isEmpty)
        f.registry.progressTask?.cancel()
    }

    @Test func workingIsShownBelowAttentionAndAboveRunning() {
        #expect(SessionStatus.summary(of: [.running, .working]) == .working)
        #expect(SessionStatus.summary(of: [.working, .attention]) == .attention)
        #expect(SessionStatus.working.withAttention(true) == .attention)
        #expect(CloseRisk.mayBeRunning(.init(status: .working, mayExist: true)))
    }

    /// Without a window behind it the button's popover has nowhere to go,
    /// so only its place in the toolbar is checked here.
    @Test func theToolbarEndsInSearchAndActivity() throws {
        let f = try fixture()
        defer { f.settings.removeTestDefaults() }
        let workspace = try #require(f.model.workspaces.first?.id)
        let controller = WorkspaceWindowController(model: f.model, workspaceID: workspace, registry: f.registry)
        let items = try #require(controller.window?.toolbar?.items)
        #expect(items.suffix(2).map(\.itemIdentifier) == [.commandPalette, .activity])
        controller.window?.close()
    }

    @Test func aSidebarRowSpeaksOnlyWhenThereIsSomethingToSay() throws {
        let f = try fixture(sessions: 2)
        defer { f.settings.removeTestDefaults() }
        #expect(ActivityList.tabNote(of: f.sessions, registry: f.registry) == nil, "starting is not worth a line")
        f.attention.signal(.notification(title: "Claude", body: "Approve the edit?"), from: f.sessions[1])
        let note = ActivityList.tabNote(of: f.sessions, registry: f.registry)
        #expect(note?.status == .attention)
        #expect(note?.text == "Claude: Approve the edit?", "from the pane whose status the row shows")
        #expect(ActivityList.tabNote(of: [f.sessions[0]], registry: f.registry) == nil)
        #expect(ActivityList.tabNote(of: [], registry: f.registry) == nil)
    }

    @Test func aRepeatedSignalKeepsItsPlaceAndABellKeepsTheText() async throws {
        let f = try fixture()
        defer { f.settings.removeTestDefaults() }
        f.attention.signal(.notification(title: "", body: "Approve the edit?"), from: f.sessions[0])
        try await Task.sleep(for: .milliseconds(5))
        f.attention.signal(.bell, from: f.sessions[1])
        let since = f.attention.note(of: f.sessions[0])?.date
        try await Task.sleep(for: .milliseconds(5))
        f.attention.signal(.bell, from: f.sessions[0])
        #expect(f.attention.note(of: f.sessions[0])?.text == "Approve the edit?")
        f.attention.signal(.notification(title: "", body: "Still waiting"), from: f.sessions[0])
        #expect(f.attention.note(of: f.sessions[0]) == .init(text: "Still waiting", date: try #require(since)))
        let sections = ActivityList.sections(model: f.model, registry: f.registry)
        #expect(sections[0].entries.map(\.id) == [f.sessions[0], f.sessions[1]])
        f.attention.clearAll()
        f.attention.signal(.bell, from: f.sessions[0])
        #expect(f.attention.note(of: f.sessions[0])?.text == "Rang the bell", "a new wait starts afresh")
    }

    @Test func aProgramsTextIsOneShortLine() throws {
        let f = try fixture()
        defer { f.settings.removeTestDefaults() }
        f.attention.signal(
            .notification(title: "Title\n\n", body: "one\n\ttwo" + String(repeating: " word", count: 1000)), from: f.sessions[0])
        let text = try #require(f.attention.note(of: f.sessions[0])?.text)
        #expect(text.hasPrefix("Title: one two word word"))
        #expect(text.count <= AttentionCenter.maximumNoteLength)
    }

    @Test func aPointerAtRestSelectsNothing() {
        let selection = ActivitySelection()
        let row = SessionID(raw: "a")
        selection.begin(pointerAt: NSPoint(x: 5, y: 5))
        selection.pointer(at: NSPoint(x: 5, y: 5), over: row)
        #expect(selection.session == nil)
        selection.pointer(at: NSPoint(x: 6, y: 5), over: row)
        #expect(selection.session == row)
    }

    /// ⌘W is File › Close Pane, which goes up from the key window: both
    /// must take it before the workspace window behind them does.
    @Test func theListAndThePaletteTakeClosePane() throws {
        let f = try fixture()
        defer { f.settings.removeTestDefaults() }
        let list = ActivityHostingView(model: f.model, registry: f.registry)
        var closed = 0
        list.close = { closed += 1 }
        let controller = ActivityViewController(list: list)
        let close = #selector(WorkspaceWindowController.closePane(_:))
        #expect(!list.responds(to: close), "the hosting view would have the menu item disabled")
        #expect(list.nextResponder === controller)
        #expect(list.tryToPerform(close, with: nil))
        #expect(closed == 1)
        let panel = PalettePanel(palette: PaletteModel(items: [], recents: [])) { closed += 1 }
        #expect(panel.tryToPerform(close, with: nil))
        // AppKit asks the target whether the item is enabled.
        let item = NSMenuItem(title: "", action: close, keyEquivalent: "")
        for target in [controller, panel] as [NSResponder] {
            #expect((target as? any NSMenuItemValidation)?.validateMenuItem(item) ?? true)
            #expect((target as? any NSUserInterfaceValidations)?.validateUserInterfaceItem(item) ?? true)
        }
        #expect(closed == 2)
    }

    @Test func aLostConnectionIsSaidWithWhatWasAsked() {
        func note(_ status: SessionStatus, _ attention: String?) -> String {
            ActivityList.note(status: status, exit: nil, progress: nil, attention: attention)
        }
        #expect(note(.disconnected, "Approve the edit?") == "Disconnected: Approve the edit?")
        #expect(note(.unavailable, "Approve the edit?") == "Can’t be reached: Approve the edit?")
        #expect(note(.disconnected, AttentionCenter.bellText) == note(.disconnected, nil))
        #expect(note(.disconnected, AttentionCenter.noText) == note(.disconnected, nil), "it may not have finished")
    }
}
